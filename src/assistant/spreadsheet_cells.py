"""Coordinates, selections and bounded payload for workbook readers."""

from datetime import datetime, timedelta
from itertools import chain
import json
import re

from assistant_protocol import RequestError
from document_common import TEXT_BYTES

MAX_CELLS = 2400
MAX_SHEETS = 6
MAX_ROWS = 1_048_576
MAX_COLUMNS = 16_384
ADDRESS = r"([A-Z]{1,3})([1-9][0-9]{0,6})"
BUDGET_ERROR = (f"Select up to {MAX_CELLS:,} populated or formatted cells across "
                f"{MAX_SHEETS} sheets and 48 kB of data per message.")


class SelectionRequired(RequestError):
    pass


def column_name(value):
    name = ""
    while value:
        value, remainder = divmod(value - 1, 26)
        name = chr(65 + remainder) + name
    return name


def address(row, column):
    return f"{column_name(column)}{row}"


def coordinate(value):
    match = re.fullmatch(ADDRESS, value.upper())
    if not match:
        raise ValueError("Invalid A1 address")
    col = 0
    for letter in match[1]:
        col = col * 26 + ord(letter) - 64
    row = int(match[2])
    if row > MAX_ROWS or col > MAX_COLUMNS:
        raise ValueError("Address beyond spreadsheet limits")
    return row, col


def rectangle(value):
    first, separator, last = value.partition(":")
    top, left = coordinate(first)
    bottom, right = coordinate(last if separator else first)
    if top > bottom or left > right:
        raise ValueError("Reversed range")
    return top, left, bottom, right


class Ranges:
    def __init__(self, expression):
        self.label = expression or "all cells"
        try:
            self.boxes = [rectangle(piece.strip()) for piece in expression.split(",")] if expression else [
                (1, 1, MAX_ROWS, MAX_COLUMNS)]
        except ValueError:
            raise RequestError("Use A1 ranges such as A1:G20 or A1:G20,J2:J12.") from None
        self.last_row = max(box[2] for box in self.boxes)
        self.last_column = max(box[3] for box in self.boxes)

    def contains(self, row, column):
        return any(top <= row <= bottom and left <= column <= right for top, left, bottom, right in self.boxes)

    def intersects(self, top, left, bottom, right):
        return any(top <= d and a <= bottom and left <= e and b <= right for a, b, d, e in self.boxes)

    def intervals(self, start, end, offset, leading=0):
        intervals = sorted((max(start, box[offset] - leading), min(end, box[offset + 2])) for box in self.boxes)
        next_start = start
        for first, last in intervals:
            first = max(first, next_start)
            if first <= last:
                yield first, last
                next_start = last + 1

    def axis(self, start, end, offset, leading=0):
        for first, last in self.intervals(start, end, offset, leading):
            yield from range(first, last + 1)

    def rows(self, start, end, leading=0):
        return self.axis(start, end, 0, leading)

    def columns(self, start, end, leading=0):
        return self.axis(start, end, 1, leading)


def selection(options, total, hidden=(), *, automatic=False):
    value = options.get("ranges", "")
    if not isinstance(value, str) or len(value) > 400:
        raise RequestError("Use sheet numbers and optional ranges, for example 1!A1:G20; 2!B2:D8.")
    if not value.strip():
        visible = [index for index in range(total) if index not in hidden]
        if not visible:
            raise SelectionRequired("Select a sheet explicitly. The workbook contains only hidden sheets.")
        if not automatic and len(visible) > MAX_SHEETS:
            raise SelectionRequired(BUDGET_ERROR)
        return [(index, Ranges("")) for index in visible]
    mapping = {}
    pieces = value.split(";")
    if len(pieces) > 16:
        raise RequestError("Use up to 16 range groups separated by semicolons.")
    for piece in pieces:
        match = re.fullmatch(r"\s*([1-9][0-9]{0,2})(?:\s*!\s*([A-Za-z0-9:, ]+))?\s*", piece)
        if not match or int(match[1]) > total:
            raise RequestError(f"Choose sheet numbers 1 to {total} and optional ranges, e.g. 1!A1:G20; 2.")
        index = int(match[1]) - 1
        ranges = (match[2] or "").strip()
        if index in mapping:
            mapping[index] = ",".join((mapping[index], ranges)) if mapping[index] and ranges else ""
        else:
            mapping[index] = ranges
    if not automatic and len(mapping) > MAX_SHEETS:
        raise SelectionRequired(BUDGET_ERROR)
    return [(index, Ranges(value)) for index, value in sorted(mapping.items())]


class Budget:
    def __init__(self, *, automatic=False):
        self.automatic = automatic
        self.bytes = 64 * 1024 * 1024 if automatic else TEXT_BYTES - 1024
        self.cells = 500_000 if automatic else MAX_CELLS

    def add(self, item, *, cell=False):
        self.bytes -= len(json.dumps(item, ensure_ascii=False).encode()) + 2
        self.cells -= cell
        if self.bytes < 0 or self.cells < 0:
            if self.automatic:
                raise RequestError("The workbook exceeds the local extraction limit.")
            raise SelectionRequired(BUDGET_ERROR)


# Built-in Excel formats whose interpretation requires the workbook's epoch.
DATE_FORMATS = set(chain(range(14, 18), range(27, 37), range(50, 59)))
TIME_FORMATS = {18, 19, 20, 21, 45, 47}


def excel_value(kind, raw, style, epoch1904):
    if kind != "n":
        return {"b": "boolean", "d": "date", "e": "error", "str": "text"}.get(kind, kind), raw, None
    fmt = style.get("numberFormat")
    if isinstance(fmt, int):
        date = fmt in DATE_FORMATS or fmt == 22
        clock = fmt in TIME_FORMATS or fmt == 22
        duration = fmt == 46
    else:
        fmt = re.sub(r'"[^"]*"|\\.|\[(?!(?:h+|m+|s+)\])[^\]]+\]', "", fmt.lower()) if isinstance(fmt, str) else ""
        duration = bool(re.search(r"\[(?:h+|m+|s+)\]", fmt))
        clock = any(token in fmt for token in ("h", "s", "am/pm"))
        date = any(token in fmt for token in ("y", "d")) or ("m" in fmt and not clock and not duration)
    if not (date or clock or duration):
        return "number", raw, None
    try:
        serial = float(raw)
        if duration:
            return "duration", raw, str(timedelta(days=serial))
        if date:
            if not epoch1904 and 60 <= serial < 61:
                # Excel's fictitious leap day has no ISO date.
                return "excelDateSerial", raw, None
            epoch = datetime(1904, 1, 1) if epoch1904 else datetime(1899, 12, 31)
            value = epoch + timedelta(days=serial - (not epoch1904 and serial >= 61))
            return ("datetime", raw, value.isoformat()) if clock else ("date", raw, value.date().isoformat())
        value = datetime(2000, 1, 1) + timedelta(days=serial % 1)
        return "time", raw, value.time().isoformat()
    except (ValueError, OverflowError):
        return "excelDateSerial", raw, None


class Sheet:
    coordinate = staticmethod(coordinate)

    def __init__(self, index, name, ranges, budget):
        self.meta = {"sheet": index + 1, "name": name, "selection": ranges.label, "cells": []}
        self.ranges = ranges
        self.budget = budget
        self.budget.add(self.meta)
        self.merges = set()

    def notice(self, value):
        notices = self.meta.setdefault("notices", [])
        if value not in notices:
            self.budget.add(value)
            notices.append(value)

    def cell(self, row, col, record):
        if record:
            record = {"cell": address(row, col), **record}
            self.budget.add(record, cell=True)
            self.meta["cells"].append(record)

    def value(self, record, kind, value, *, epoch1904=False):
        kind, value, display = excel_value(kind, value, record, epoch1904)
        record.update(type=kind, value=value)
        if display:
            record["display"] = display

    def merge_address(self, value):
        self.merge(*rectangle(value))

    def merge(self, top, left, bottom, right):
        if self.ranges.intersects(top, left, bottom, right):
            first, last = address(top, left), address(bottom, right)
            name = f"{first}:{last}"
            if name not in self.merges:
                item = {"range": name, "anchorSelected": self.ranges.contains(top, left)}
                self.budget.add(item)
                self.meta.setdefault("merged", []).append(item)
                self.merges.add(name)

    def axis(self, dimension, first, last, node, keys):
        offset = 0 if dimension == "rows" else 1
        values = {key: node.get(key) for key in keys if node.get(key) is not None}
        if not values:
            return
        # Clip axis metadata to the selection, without filling gaps between ranges.
        label = column_name if offset else int
        for start, end in self.ranges.intervals(first, last, offset):
            item = {"index": label(start), **values}
            if start != end:
                item["through"] = label(end)
            self.budget.add(item)
            self.meta.setdefault(dimension, []).append(item)
