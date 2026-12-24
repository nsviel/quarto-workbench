"""Legacy BIFF reader. Tokens are decoded as text and cached cell results are left intact."""

import io
import struct

from assistant_protocol import RequestError


class Xls:
    def __init__(self, data):
        try:
            import xlrd
        except ImportError:
            raise RequestError("Install python-xlrd to read legacy XLS workbooks.") from None
        self.xlrd = xlrd
        try:
            self.book = xlrd.open_workbook(file_contents=data, on_demand=True, formatting_info=True,
                                           ragged_rows=True, logfile=io.StringIO())
        except xlrd.biffh.XLRDError as error:
            message = str(error).lower()
            if "encrypt" in message:
                raise RequestError("This XLS workbook is encrypted. Choose an unlocked copy.") from None
            raise RequestError("Could not read the BIFF workbook. Choose a valid XLS file.") from None
        self.names = self.book.sheet_names()
        self.hidden = {index for index, hidden in enumerate(self.book._sheet_visibility) if hidden}

    def formulas(self, index, ranges):
        from xlrd.biffh import XL_ARRAY, XL_FORMULA_OPCODES, XL_SHRFMLA
        from xlrd.formula import FMLA_TYPE_ARRAY, FMLA_TYPE_CELL, FMLA_TYPE_SHARED, decompile_formula

        result, groups = {}, {}
        book = self.book
        get_record = book.get_record_parts

        def observe():
            opcode, size, data = record = get_record()
            if opcode in XL_FORMULA_OPCODES and size >= 22 and book.biff_version >= 50:
                row, col = struct.unpack_from("<HH", data)
                if ranges.contains(row + 1, col + 1):
                    result[(row, col)] = data[22:22 + struct.unpack_from("<H", data, 20)[0]]
            elif opcode in (XL_SHRFMLA, XL_ARRAY):
                start = 10 if opcode == XL_SHRFMLA else 14
                if size >= start:
                    r0, r1, c0, c1 = struct.unpack_from("<HHBB", data)
                    length = struct.unpack_from("<H", data, start - 2)[0]
                    if ranges.intersects(r0 + 1, c0 + 1, r1 + 1, c1 + 1):
                        groups[(r0, c0)] = (data[start:start + length],
                                             FMLA_TYPE_SHARED if opcode == XL_SHRFMLA else FMLA_TYPE_ARRAY)
            return record

        book.get_record_parts = observe
        try:
            sheet = book.sheet_by_index(index)
        finally:
            book.get_record_parts = get_record
        formulas = {}
        for (row, col), tokens in result.items():
            kind = FMLA_TYPE_CELL
            if len(tokens) == 5 and tokens[0] == 1:  # tExp references an array or shared formula.
                tokens, kind = groups.get(struct.unpack_from("<HH", tokens, 1), (b"", kind))
            try:
                text = decompile_formula(book, tokens, len(tokens), kind, browx=row, bcolx=col) if tokens else None
            except (ValueError, IndexError, KeyError, TypeError, ArithmeticError, AssertionError, struct.error,
                    self.xlrd.biffh.XLRDError):
                text = None
            formulas[(row, col)] = {"formula": "=" + text} if text and text != "?" else {"formulaKind": "BIFF tokens unavailable"}
        return sheet, formulas

    def style(self, index):
        book = self.book
        if not 0 <= index < len(book.xf_list):
            return {}
        style = book.xf_list[index]
        record = {}
        if style.format_key:
            fmt = book.format_map.get(style.format_key)
            record["numberFormat"] = style.format_key if style.format_key < 164 else (
                fmt.format_str if fmt else style.format_key)
        fill = style.background
        if fill.fill_pattern:
            record["fill"] = {"pattern": fill.fill_pattern, "color": book.colour_map.get(fill.pattern_colour_index)}
        font = book.font_list[style.font_index]
        effects = {key: getattr(font, key) for key in ("bold", "italic", "underlined", "struck_out") if getattr(font, key)}
        color = book.colour_map.get(font.colour_index)
        if color and color != (0, 0, 0):
            effects["color"] = color
        if effects:
            record["font"] = effects
        border = {side: getattr(style.border, side + "_line_style") for side in ("left", "right", "top", "bottom")
                  if getattr(style.border, side + "_line_style")}
        if border:
            record["border"] = border
        alignment = {key: getattr(style.alignment, key) for key in ("hor_align", "vert_align", "rotation",
                     "text_wrapped", "indent_level") if getattr(style.alignment, key)}
        if alignment and alignment != {"vert_align": 2}:
            record["alignment"] = alignment
        return record

    def sheet(self, index, ranges, out):
        xlrd = self.xlrd
        try:
            sheet, formulas = self.formulas(index, ranges)
        except xlrd.biffh.XLRDError:
            raise RequestError("Could not read the selected BIFF sheet.") from None
        out.meta["dateSystem"] = "1904" if self.book.datemode else "1900"
        if self.book.biff_version < 50:
            out.notice("Formula text is unavailable in this BIFF version.")
        for top, bottom, left, right in sheet.merged_cells:
            out.merge(top + 1, left + 1, bottom, right)
        for row, info in sheet.rowinfo_map.items():
            values = {"heightTwips": info.height} if info.has_default_height == 0 else {}
            if info.hidden:
                values["hidden"] = True
            out.axis("rows", row + 1, row + 1, values, ("heightTwips", "hidden"))
        for col, info in sheet.colinfo_map.items():
            values = {"width256Chars": info.width}
            if info.hidden:
                values["hidden"] = True
            out.axis("columns", col + 1, col + 1, values, ("width256Chars", "hidden"))
        for row in ranges.rows(1, sheet.nrows):
            for col in ranges.columns(1, sheet.row_len(row - 1)):
                if not ranges.contains(row, col):
                    continue
                cell = sheet.cell(row - 1, col - 1)
                if cell.ctype == xlrd.XL_CELL_EMPTY:
                    continue
                record = self.style(cell.xf_index) if cell.xf_index is not None else {}
                if cell.ctype in (xlrd.XL_CELL_NUMBER, xlrd.XL_CELL_DATE):
                    out.value(record, "n", str(cell.value), epoch1904=bool(self.book.datemode))
                elif cell.ctype == xlrd.XL_CELL_BOOLEAN:
                    record.update(type="boolean", value=bool(cell.value))
                elif cell.ctype == xlrd.XL_CELL_ERROR:
                    record.update(type="error", value=xlrd.error_text_from_code.get(cell.value, cell.value))
                elif cell.ctype == xlrd.XL_CELL_TEXT:
                    record.update(type="text", value=cell.value)
                formula = formulas.get((row - 1, col - 1))
                if formula:
                    record.update(formula)
                    if "value" in record:
                        record["cachedResult"] = record.pop("value")
                out.cell(row, col, record)
        self.book.unload_sheet(index)
