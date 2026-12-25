"""Read selected native workbook parts without opening links or running a spreadsheet engine."""

import io
import posixpath
import re
from functools import lru_cache
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from assistant_protocol import RequestError

XML_BYTES = 48 * 1024 * 1024
X = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
REL = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
T = "{urn:oasis:names:tc:opendocument:xmlns:table:1.0}"
O = "{urn:oasis:names:tc:opendocument:xmlns:office:1.0}"
S = "{urn:oasis:names:tc:opendocument:xmlns:style:1.0}"
F = "{urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0}"
P = "{urn:oasis:names:tc:opendocument:xmlns:text:1.0}"
N = "{urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0}"


class Parts:
    def __init__(self, data):
        self.zip = ZipFile(io.BytesIO(data))
        self.remaining = XML_BYTES
        names = self.zip.namelist()
        if len(names) > 4000 or len(names) != len(set(names)):
            raise RequestError("The workbook has too many or duplicate archive parts.")
        self.names = set(names)

    def xml(self, name):
        info = self.zip.getinfo(name)
        if info.file_size > self.remaining:
            raise RequestError("Workbook XML exceeds the 48 MiB expanded read limit.")
        with self.zip.open(info) as part:
            raw = part.read(info.file_size + 1)
        self.remaining -= len(raw)
        # Standard workbook XML is UTF-8. Reject declarations before parsing, including
        # alternate UTF encodings that could hide a DTD from a byte search.
        if b"\0" in raw or re.search(rb"<!\s*(DOCTYPE|ENTITY)\b", raw, re.I):
            raise RequestError("Workbook XML contains unsupported declarations or encoding.")
        return ET.fromstring(raw)


def excel_style(node, tables):
    result = {}
    number = int(node.get("numFmtId", 0))
    if number:
        result["numberFormat"] = tables["formats"].get(number, number)
    for attribute, kind in (("fillId", "fill"), ("fontId", "font"), ("borderId", "border")):
        index = int(node.get(attribute, 0))
        values = tables[kind]
        if 0 < index < len(values) and values[index]:
            result[kind] = values[index]
    alignment = node.find(X + "alignment")
    if alignment is not None and alignment.attrib:
        result["alignment"] = alignment.attrib
    return result


def describe_xlsx(node):
    allowed = {"patternFill", "fgColor", "bgColor", "color", "b", "i", "u", "strike", "sz",
               "left", "right", "top", "bottom", "diagonal", "gradientFill", "stop"}
    return {child.tag.removeprefix(X): {**child.attrib, **describe_xlsx(child)} or True
            for child in node if child.tag.removeprefix(X) in allowed
            and (child.tag.removeprefix(X) not in {"left", "right", "top", "bottom", "diagonal"}
                 or child.attrib)}


class Xlsx:
    def __init__(self, data):
        self.parts = Parts(data)
        book = self.parts.xml("xl/workbook.xml")
        if book.tag != X + "workbook":
            raise RequestError("This XLSX workbook namespace is unsupported.")
        relationships = self.parts.xml("xl/_rels/workbook.xml.rels")
        self.paths = {}
        for link in relationships:
            if link.get("TargetMode") == "External":
                continue
            target = link.get("Target", "")
            path = posixpath.normpath(target[1:] if target.startswith("/") else "xl/" + target)
            if path.startswith("xl/"):
                self.paths[link.get("Id")] = (link.get("Type", "").rsplit("/", 1)[-1], path)
        self.worksheets = [item for item in book.findall(f"{X}sheets/{X}sheet")
                           if self.paths.get(item.get(REL + "id"), ("",))[0] == "worksheet"]
        self.names = [item.get("name", "") for item in self.worksheets]
        self.hidden = {index for index, item in enumerate(self.worksheets)
                       if item.get("state") in ("hidden", "veryHidden")}
        props = book.find(X + "workbookPr")
        self.epoch1904 = props is not None and props.get("date1904") in ("1", "true")
        self.styles = self.strings = None
        self.theme = []

    def resources(self):
        if self.styles is not None:
            return
        self.styles, self.strings = [], []
        for kind, path in self.paths.values():
            if kind == "sharedStrings":
                root = self.parts.xml(path)
                self.strings = [self.text(item) for item in root.findall(X + "si")]
            if kind == "theme":
                root = self.parts.xml(path)
                scheme = root.find(".//{*}clrScheme")
                if scheme is not None:
                    for key in ("lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3",
                                "accent4", "accent5", "accent6", "hlink", "folHlink"):
                        detail = scheme.find("{*}" + key)
                        color = detail[0] if detail is not None and len(detail) else None
                        self.theme.append(color.get("lastClr", color.get("val")) if color is not None else None)
            if kind == "styles":
                root = self.parts.xml(path)
                tables = {name: [describe_xlsx(item) for item in root.findall(f"{X}{plural}/{X}{name}")]
                          for name, plural in (("fill", "fills"), ("font", "fonts"), ("border", "borders"))}
                tables["formats"] = {int(item.attrib["numFmtId"]): item.attrib["formatCode"]
                                     for item in root.findall(f"{X}numFmts/{X}numFmt")}
                self.styles = [excel_style(item, tables) for item in root.findall(f"{X}cellXfs/{X}xf")]

    @staticmethod
    def text(node):
        return "".join(t.text or "" for t in node.findall(X + "t") + node.findall(f"{X}r/{X}t"))

    def sheet(self, index, ranges, out):
        self.resources()
        worksheet = self.worksheets[index]
        root = self.parts.xml(self.paths[worksheet.attrib[REL + "id"]][1])
        out.meta["dateSystem"] = "1904" if self.epoch1904 else "1900"
        if self.theme:
            out.budget.add(self.theme)
            out.meta["themeColors"] = self.theme
        if root.find(X + "conditionalFormatting") is not None:
            out.notice("Conditional formatting is not evaluated.")
        column_styles = {}
        for column in root.findall(f"{X}cols/{X}col"):
            first, last = int(column.attrib["min"]), int(column.attrib["max"])
            for col in ranges.columns(first, last):
                column_styles[col] = int(column.get("style", 0))
            out.axis("columns", first, last, column, ("width", "hidden"))
        for item in root.findall(f"{X}mergeCells/{X}mergeCell"):
            out.merge_address(item.attrib["ref"])
        shared = {}
        for row in root.findall(f"{X}sheetData/{X}row"):
            for cell in row.findall(X + "c"):
                formula = cell.find(X + "f")
                if formula is not None and formula.get("t") == "shared" and formula.text:
                    shared[formula.attrib["si"]] = cell.attrib["r"], formula.text
        for row in root.findall(f"{X}sheetData/{X}row"):
            row_number = int(row.attrib["r"])
            out.axis("rows", row_number, row_number, row, ("ht", "hidden"))
            for cell in row.findall(X + "c"):
                r, c = out.coordinate(cell.attrib["r"])
                if not ranges.contains(r, c):
                    continue
                style_id = int(cell.get("s", row.get("s", column_styles.get(c, 0))))
                record = {}
                if 0 <= style_id < len(self.styles):
                    record.update(self.styles[style_id])
                datatype = cell.get("t", "n")
                raw = cell.findtext(X + "v")
                if datatype == "s" and raw is not None:
                    record.update(type="text", value=self.strings[int(raw)])
                elif datatype == "inlineStr":
                    inline = cell.find(X + "is")
                    if inline is not None:
                        record.update(type="text", value=self.text(inline))
                elif raw is not None:
                    out.value(record, datatype, raw, epoch1904=self.epoch1904)
                formula = cell.find(X + "f")
                if formula is not None:
                    if formula.text:
                        record["formula"] = "=" + formula.text
                    elif formula.get("t") == "shared":
                        # The base may fall outside the selected ranges. Preserve its
                        # coordinate without transmitting its unselected formula.
                        anchor = shared.get(formula.get("si"))
                        record["formulaSharedWith"] = anchor[0] if anchor else "unknown"
                    else:
                        record["formulaKind"] = formula.get("t", "unknown")
                    if "value" in record:
                        record["cachedResult"] = record.pop("value")
                    if formula.get("ref"):
                        record["formulaRange"] = formula.get("ref")
                out.cell(r, c, record)


def ods_text(node):
    fragments = [node.text or ""]
    for child in node:
        if child.tag == P + "s":
            fragments.append(" " * min(int(child.get(P + "c", 1)), 48_001))
        elif child.tag == P + "tab":
            fragments.append("\t")
        elif child.tag == P + "line-break":
            fragments.append("\n")
        elif child.tag in {P + "span", P + "a"}:
            fragments.append(ods_text(child))
        fragments.append(child.tail or "")
    return "".join(fragments)


class Ods:
    def __init__(self, data):
        parts = Parts(data)
        root = parts.xml("content.xml")
        spreadsheet = root.find(f"{O}body/{O}spreadsheet")
        if spreadsheet is None:
            raise RequestError("The file contains no ODS spreadsheet.")
        self.worksheets = spreadsheet.findall(T + "table")
        self.names = [item.get(T + "name", "") for item in self.worksheets]
        roots = [parts.xml("styles.xml"), root] if "styles.xml" in parts.names else [root]
        self.styles = {}
        self.formats = {}
        for element in roots:
            for node in element.iter():
                if node.tag == S + "style":
                    self.styles[node.get(S + "name")] = node
                if node.tag.startswith(N) and node.tag.endswith("-style"):
                    self.formats[node.get(S + "name")] = [
                        [child.tag.removeprefix(N), child.text or "",
                         {key.removeprefix(N): value for key, value in child.attrib.items()}]
                        for child in node if child.tag.startswith(N)
                    ]

        self.hidden = set()
        for index, sheet in enumerate(self.worksheets):
            style = self.styles.get(sheet.get(T + "style-name"))
            props = style.find(S + "table-properties") if style is not None else None
            if props is not None and props.get(T + "display") == "false":
                self.hidden.add(index)

    @lru_cache(maxsize=256)
    def style(self, name):
        record = {}
        chain = []
        while name in self.styles and len(chain) < 16:
            node = self.styles[name]
            chain.append(node)
            name = node.get(S + "parent-style-name")
        for node in reversed(chain):
            number = node.get(S + "data-style-name")
            if number in self.formats:
                record["numberFormat"] = self.formats[number]
            for child in node:
                if child.tag in {S + "table-cell-properties", S + "paragraph-properties", S + "text-properties"}:
                    for key, value in child.attrib.items():
                        key = key.removeprefix(F).removeprefix(S)
                        if key in {"background-color", "color", "font-weight", "font-style", "text-align",
                                   "vertical-align", "border", "border-top", "border-bottom",
                                   "border-left", "border-right", "rotation-angle", "wrap-option"}:
                            record[key] = value
        return record

    @staticmethod
    def entries(node, leaf, groups):
        for child in node:
            if child.tag == T + leaf:
                yield child
            elif child.tag in groups:
                yield from Ods.entries(child, leaf, groups)

    def axis_properties(self, item, kind, size):
        style = self.styles.get(item.get(T + "style-name"))
        properties = style.find(S + f"table-{kind}-properties") if style is not None else None
        values = {}
        if properties is not None and properties.get(S + size):
            values[size] = properties.get(S + size)
        if item.get(T + "visibility") in ("collapse", "filter"):
            values["hidden"] = True
        return values

    def sheet(self, index, ranges, out):
        sheet = self.worksheets[index]
        column_styles = {}
        column = 1
        for item in self.entries(sheet, "table-column", {T + name for name in
                                 ("table-column-group", "table-columns", "table-header-columns")}):
            last = column + int(item.get(T + "number-columns-repeated", 1)) - 1
            for c in ranges.columns(column, last):
                column_styles[c] = item.get(T + "default-cell-style-name")
            values = self.axis_properties(item, "column", "column-width")
            out.axis("columns", column, last, values, ("column-width", "hidden"))
            column = last + 1
        row = 1
        for item in self.entries(sheet, "table-row", {T + name for name in
                                 ("table-row-group", "table-rows", "table-header-rows")}):
            last = row + int(item.get(T + "number-rows-repeated", 1)) - 1
            if row > ranges.last_row:
                break
            values = self.axis_properties(item, "row", "row-height")
            out.axis("rows", row, last, values, ("row-height", "hidden"))
            column = 1
            for cell in item:
                if cell.tag not in {T + "table-cell", T + "covered-table-cell"}:
                    continue
                right = column + int(cell.get(T + "number-columns-repeated", 1)) - 1
                if column > ranges.last_column:
                    break
                if cell.tag == T + "table-cell" or cell.get(T + "style-name"):
                    self.cells(item, cell, row, last, column, right, ranges, out, column_styles)
                column = right + 1
            row = last + 1

    def cells(self, item, cell, row, last, column, right, ranges, out, column_styles):
        across = int(cell.get(T + "number-columns-spanned", 1))
        down = int(cell.get(T + "number-rows-spanned", 1))
        own_style = cell.get(T + "style-name", item.get(T + "default-cell-style-name"))
        kind = cell.get(O + "value-type")
        display = "\n".join(ods_text(p) for p in cell.findall(P + "p"))
        value_key = {"date": "date-value", "time": "time-value", "boolean": "boolean-value",
                     "string": "string-value"}.get(kind, "value")
        value = cell.get(O + value_key, display)
        base = {}
        if kind and (kind != "void" or display):
            base.update(type=kind, value=value)
            if display and display != value:
                base["display"] = display
        formula = cell.get(T + "formula")
        if formula:
            base["formula"] = formula
            if "value" in base:
                base["cachedResult"] = base.pop("value")
        if base or self.style(own_style) or any(self.style(column_styles.get(c)) for c in ranges.columns(column, right)):
            for r in ranges.rows(row, last):
                for c in ranges.columns(column, right):
                    if ranges.contains(r, c):
                        out.cell(r, c, {**self.style(own_style or column_styles.get(c)), **base})
        if across > 1 or down > 1:
            for r in ranges.rows(row, last, leading=down - 1):
                for c in ranges.columns(column, right, leading=across - 1):
                    out.merge(r, c, r + down - 1, c + across - 1)
