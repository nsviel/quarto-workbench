"""Confinement and protocol for spreadsheet selection and preview."""

import importlib.util
import json
from pathlib import Path
import struct
import sys
import xml.etree.ElementTree as ET
from zipfile import BadZipFile

if __name__ == "__main__":
    sys.path.insert(0, "/work")

from assistant_protocol import RequestError
from assistant_sandbox import bounded_command, isolated_python, isolation
from document_common import MAX_DOCUMENT_BYTES, TEXT_BYTES, document_digest, verify_review
from spreadsheet_cells import (MAX_CELLS, MAX_SHEETS, Budget, SelectionRequired, Sheet,
                               coordinate, rectangle, selection)
from spreadsheet_xml import Ods, Xlsx


MAX_BATCH_OUTPUT = 96 * 1024 * 1024


class Delimited:
    names = ["Data"]
    hidden = set()

    def __init__(self, data, suffix):
        import codecs
        import csv
        import io

        encoding = "utf-16" if data.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)) else "utf-8-sig"
        self.text = io.TextIOWrapper(io.BytesIO(data), encoding=encoding, newline="")
        sample = self.text.read(8192)
        self.text.seek(0)
        if "\0" in sample:
            raise RequestError("Choose a UTF-8 or BOM-marked UTF-16 CSV or TSV file.")
        delimiter = "\t" if suffix == ".tsv" else ","
        if suffix == ".csv":
            try:
                delimiter = csv.Sniffer().sniff(sample, delimiters=",;\t").delimiter
            except csv.Error:
                # The sample can end inside a quoted record or have ragged columns.
                first_line = sample.split("\n", 1)[0]
                candidates = [next(csv.reader([first_line], delimiter=char), []) for char in (",", ";", "\t")]
                delimiter = (",", ";", "\t")[max(range(len(candidates)), key=lambda index: len(candidates[index]))]
        self.records = csv.reader(self.text, delimiter=delimiter, strict=True)
        self.delimiter = delimiter

    def sheet(self, index, ranges, out):
        out.meta["delimiter"] = self.delimiter
        for row, fields in enumerate(self.records, 1):
            if row > ranges.last_row:
                break
            for col in ranges.columns(1, len(fields)):
                field = fields[col - 1]
                if field and ranges.contains(row, col):
                    if "\0" in field:
                        raise RequestError("The delimited file contains binary data.")
                    out.cell(row, col, {"type": "text", "value": field})


def sheet_fragments(sheet):
    """Split a sheet on row boundaries when possible, keeping its layout metadata."""
    cells = sheet["cells"]
    metadata = {key: value for key, value in sheet.items() if key != "cells"}
    if not cells or (len(cells) <= MAX_CELLS
                     and len(json.dumps(sheet, ensure_ascii=False).encode()) <= TEXT_BYTES - 128):
        yield sheet
        return
    positions = [coordinate(cell["cell"]) for cell in cells]
    ordered = sorted(zip(positions, cells), key=lambda item: item[0])
    positions, cells = zip(*ordered)
    sizes = [len(json.dumps(cell, ensure_ascii=False).encode()) + 2 for cell in cells]
    merges = [(rectangle(item["range"]), item) for item in metadata.pop("merged", [])]
    axes = {key: metadata.pop(key, []) for key in ("rows", "columns")}
    by_address = {cell["cell"]: cell for cell in cells}
    headings = [cell for (row, _), cell in zip(positions, cells) if row == positions[0][0]][:32]

    def fragment(first, last):
        top, bottom = positions[first][0], positions[last - 1][0]
        part = {**metadata, "cells": cells[first:last]}
        for key, entries in axes.items():
            present = entries if key == "columns" else [
                item for item in entries if item["index"] <= bottom and item.get("through", item["index"]) >= top]
            if present:
                part[key] = present
        intersecting = [(box, item) for box, item in merges if box[0] <= bottom and box[2] >= top]
        if intersecting:
            part["merged"] = [item for _, item in intersecting]
            anchors = {item["range"].split(":")[0] for _, item in intersecting}
            part["mergeAnchors"] = [by_address[key] for key in sorted(anchors) if key in by_address]
        if first and positions[first][0] > positions[0][0]:
            part["firstRowContext"] = headings
        return part

    first = 0
    while first < len(cells):
        last = first
        size = 0
        while last < min(first + MAX_CELLS, len(cells)) and size + sizes[last] < TEXT_BYTES - 1024:
            size += sizes[last]
            last += 1
        last = max(first + 1, last)
        if last < len(cells):
            end_row = positions[last][0]
            boundary = last
            while boundary > first and positions[boundary - 1][0] == end_row:
                boundary -= 1
            last = boundary if boundary > first else last
        part = fragment(first, last)
        while last > first + 1 and len(json.dumps(part, ensure_ascii=False).encode()) > TEXT_BYTES - 512:
            last = first + (last - first) // 2
            part = fragment(first, last)
        yield part
        first = last


def workbook_batches(sheets, suffix):
    batch = []
    size = 128
    for sheet in sheets:
        for fragment in sheet_fragments(sheet):
            length = len(json.dumps(fragment, ensure_ascii=False).encode()) + 2
            if length > TEXT_BYTES - 128:
                raise RequestError(f"A cell or its layout in sheet {sheet['sheet']} exceeds the provider payload limit.")
            if batch and (len(batch) == MAX_SHEETS or size + length > TEXT_BYTES
                          or sum(len(part["cells"]) for part in batch) + len(fragment["cells"]) > MAX_CELLS
                          or batch[-1]["sheet"] == fragment["sheet"]):
                yield {"workbookFormat": suffix[1:], "sheets": batch}
                batch, size = [], 128
            batch.append(fragment)
            size += length
    if batch:
        yield {"workbookFormat": suffix[1:], "sheets": batch}


def extract(data, suffix, options):
    from spreadsheet_biff import Xls

    if suffix in (".csv", ".tsv"):
        workbook = Delimited(data, suffix)
    else:
        workbook = {".xlsx": Xlsx, ".ods": Ods, ".xls": Xls}[suffix](data)
    if not 1 <= len(workbook.names) <= 500:
        raise RequestError("Choose a workbook with 1 to 500 sheets.")
    inventory = [{"sheet": index + 1, "name": name[:128], "hidden": index in workbook.hidden}
                 for index, name in enumerate(workbook.names)]
    try:
        sheets = []
        automatic = options.get("automatic", False)
        budget = Budget(automatic=automatic)
        for index, ranges in selection(options, len(inventory), workbook.hidden, automatic=automatic):
            result = Sheet(index, workbook.names[index], ranges, budget)
            if index in workbook.hidden:
                result.meta["hidden"] = True
            workbook.sheet(index, ranges, result)
            sheets.append(result.meta)
        if automatic:
            batches = []
            remaining = MAX_BATCH_OUTPUT - 1024
            for batch in workbook_batches(sheets, suffix):
                remaining -= len(json.dumps(batch, ensure_ascii=True).encode()) + 2
                if remaining < 0:
                    raise RequestError("The workbook exceeds the local batch output limit.")
                batches.append(batch)
            return {"batches": batches}
        document = {"workbookFormat": suffix[1:], "sheets": sheets}
        budget.add({key: value for key, value in document.items() if key != "sheets"})
        if len(json.dumps(document, ensure_ascii=False).encode()) > TEXT_BYTES:
            raise SelectionRequired("Select fewer cells to fit the 48 kB payload per message.")
        return {"document": document, "inventory": inventory}
    except SelectionRequired as error:
        return {"inventory": inventory, "notice": str(error)}


def prepare_sheet(data, suffix, options=None, *, preview=False, automatic=False):
    options = options or {}
    if not isinstance(options, dict) or set(options) - {"ranges", "review"}:
        raise RequestError("Invalid spreadsheet selection.")
    base = Path(__file__).resolve().parent
    modules = ("assistant_protocol", "assistant_sandbox", "document_common",
               "spreadsheet_cells", "spreadsheet_xml", "spreadsheet_biff")
    command = isolation() + ["--dir", "/work", "--chdir", "/work"]
    script = "/work/document_sheet.py"
    command += isolated_python([], (base / "document_sheet.py", script))
    for module in modules:
        name = f"{module}.py"
        source = base / name if (base / name).is_file() else base.parent / name
        command += ["--ro-bind", str(source), f"/work/{name}"]
    # document_common reads the path conventions, outside this domain.
    command += ["--ro-bind", str((base.parents[1] / "platform/app_paths.py").resolve()), "/work/app_paths.py"]
    if suffix == ".xls":
        spec = importlib.util.find_spec("xlrd")
        if spec is None or not spec.origin:
            raise RequestError("Install python-xlrd to read legacy XLS workbooks.")
        command += ["--ro-bind", str(Path(spec.origin).resolve().parent), "/work/xlrd"]
    request = json.dumps({"suffix": suffix, "ranges": options.get("ranges", ""),
                          "automatic": automatic}).encode() + b"\n"
    raw = bounded_command(
        command + ["--", "/usr/bin/python3", "-ISB", script], request + data,
        cap=MAX_BATCH_OUTPUT if automatic else 768 * 1024, timeout=60 if automatic else 20, label="Local spreadsheet reader",
        recovery="Check the file or select smaller ranges.")
    result = json.loads(raw)
    if "error" in result:
        raise RequestError(result["error"])
    if automatic and "batches" in result:
        return result["batches"]
    document = result.get("document")
    if not document:
        if preview:
            return result
        raise RequestError(result["notice"])
    digest = document_digest(data, document).hexdigest()
    if preview:
        return {**result, "digest": digest}
    verify_review(options, digest, "spreadsheet")
    return document


def worker():
    import csv

    try:
        request = json.loads(sys.stdin.buffer.readline(4096))
        data = sys.stdin.buffer.read(MAX_DOCUMENT_BYTES + 1)
        if len(data) > MAX_DOCUMENT_BYTES:
            raise RequestError("Choose a workbook no larger than 32 MiB.")
        result = extract(data, request["suffix"], request)
    except RequestError as error:
        result = {"error": str(error)}
    except UnicodeError:
        result = {"error": "Choose a UTF-8 or BOM-marked UTF-16 CSV or TSV file."}
    except csv.Error:
        result = {"error": "The CSV or TSV quoting is invalid or a field exceeds the reader limit."}
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, RecursionError,
            ArithmeticError, ET.ParseError, BadZipFile, struct.error, AssertionError, RuntimeError):
        result = {"error": "Could not read the spreadsheet. Choose a valid, unencrypted copy."}
    print(json.dumps(result, ensure_ascii=True))


if __name__ == "__main__":
    worker()
