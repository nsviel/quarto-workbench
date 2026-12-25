"""Synthetic workbook contracts and opt-in qualification with native provider CLIs."""

import argparse
from datetime import datetime, timedelta, timezone
from decimal import Decimal
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str((Path(__file__).resolve().parents[1] / "src/assistant/assistant_request.py").resolve().parent))

import assistant_request as assistant
from document_sheet import extract, prepare_sheet, workbook_batches
from spreadsheet_cells import Ranges, selection
from spreadsheet_xml import X, REL, T, O, S, F, P

CT = "http://schemas.openxmlformats.org/package/2006/content-types"
PKG = "http://schemas.openxmlformats.org/package/2006/relationships"


def archive(parts):
    result = io.BytesIO()
    with ZipFile(result, "w") as file:
        for name, value in parts.items():
            file.writestr(name, value)
    return result.getvalue()


def xlsx(*, hidden=False):
    def inline(cell, value, style=0):
        return f'<c r="{cell}" s="{style}" t="inlineStr"><is><t>{value}</t></is></c>'

    def sheet(rows, extra=""):
        return f'<worksheet xmlns="{X[1:-1]}"><sheetData>{rows}</sheetData>{extra}</worksheet>'

    def row(index, *cells):
        return f'<row r="{index}">{"".join(cells)}</row>'

    def timecell(index, value):
        return f'<c r="A{index}" s="1"><v>{value}</v></c>'

    timetable = sheet(row(1, inline("A1", "Heure"), inline("B1", "Lundi A"),
                          inline("C1", "Lundi B"), inline("D1", "Mardi"))
                      + row(2, timecell(2, "0.375"), inline("B2", "Algèbre", 2))
                      + row(3, timecell(3, "0.3958333333333333"), inline("D3", "Physique", 2))
                      + row(4, timecell(4, "0.4166666666666667"), inline("C4", "Atelier", 3))
                      + row(5, timecell(5, "0.4375"))
                      + row(6, timecell(6, "0.4583333333333333"))
                      + row(7, timecell(7, "0.4791666666666667"))
                      + row(8, timecell(8, "0.5")),
                      '<mergeCells count="3"><mergeCell ref="B2:B4"/><mergeCell ref="C4:C5"/>'
                      '<mergeCell ref="D3:D6"/></mergeCells>')
    allocation = sheet(row(1, inline("A1", "Enseignante"), inline("B1", "TD"),
                           inline("C1", "TP"), inline("D1", "Total"))
                       + row(2, inline("A2", "Ada"), '<c r="B2"><v>12</v></c>',
                             '<c r="C2"><v>8</v></c>', '<c r="D2"><f>SUM(B2:C2)</f><v>20</v></c>')
                       + row(3, inline("A3", "Noé"), '<c r="B3"><v>4</v></c>',
                             '<c r="C3"><v>6</v></c>', '<c r="D3"><f>SUM(B3:C3)</f><v>10</v></c>')
                       + row(4, '<c r="D4"><f>SUM(D2:D3)</f><v>30</v></c>')
                       + row(5, '<c r="D5"><f>AVERAGE(D2:D3)</f></c>')
                       + row(8, inline("F8", "PRIVATE-OUTSIDE-RANGE")))
    names = ("Horaires", "Répartition", "Hors périmètre")
    parts = {f"xl/worksheets/sheet{i}.xml": value for i, value in enumerate(
        (timetable, allocation, sheet(row(1, inline("A1", "PRIVATE-OTHER-SHEET")))), 1
    )}
    relationships = "".join(f'<Relationship Id="rId{i}" Type="{REL[1:-1]}/worksheet" '
                            f'Target="worksheets/sheet{i}.xml"/>' for i in range(1, 4))
    sheets = "".join(f'<sheet name="{name}" sheetId="{i}" r:id="rId{i}"'
                     + (' state="hidden"' if i == 3 and hidden else "") + "/>"
                     for i, name in enumerate(names, 1))
    parts.update({
        "[Content_Types].xml": f'<Types xmlns="{CT}"><Default Extension="rels" '
        'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        + "".join(f'<Override PartName="/xl/worksheets/sheet{i}.xml" '
                  'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
                  for i in range(1, 4))
        + '<Override PartName="/xl/styles.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>',
        "_rels/.rels": f'<Relationships xmlns="{PKG}"><Relationship Id="rId1" '
        f'Type="{REL[1:-1]}/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml": f'<workbook xmlns="{X[1:-1]}" xmlns:r="{REL[1:-1]}"><sheets>{sheets}'
        '</sheets></workbook>',
        "xl/_rels/workbook.xml.rels": f'<Relationships xmlns="{PKG}">{relationships}'
        f'<Relationship Id="rId4" Type="{REL[1:-1]}/styles" Target="styles.xml"/>'
        f'<Relationship Id="rId5" Type="{REL[1:-1]}/externalLink" TargetMode="External" '
        'Target="http://127.0.0.1:9/no-external-links"/></Relationships>',
        "xl/styles.xml": f'<styleSheet xmlns="{X[1:-1]}"><fonts count="1"><font><sz val="11"/>'
        '<name val="Liberation Sans"/></font></fonts><fills count="4"><fill><patternFill patternType="none"/>'
        '</fill><fill><patternFill patternType="gray125"/></fill>'
        '<fill><patternFill patternType="solid"><fgColor rgb="FFFF8800"/></patternFill></fill>'
        '<fill><patternFill patternType="solid"><fgColor rgb="FF0088FF"/></patternFill></fill>'
        '</fills><borders count="1"><border/></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
        '<cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
        '<xf numFmtId="20" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
        '<xf numFmtId="0" fontId="0" fillId="2" borderId="0" xfId="0" applyFill="1"/>'
        '<xf numFmtId="0" fontId="0" fillId="3" borderId="0" xfId="0" applyFill="1"/>'
        '</cellXfs></styleSheet>',
    })
    return archive(parts)


def ods():
    xml = f'''<office:document-content xmlns:table="{T[1:-1]}" xmlns:office="{O[1:-1]}"
        xmlns:style="{S[1:-1]}" xmlns:fo="{F[1:-1]}" xmlns:text="{P[1:-1]}">
      <office:automatic-styles><style:style style:name="lecture" style:family="table-cell">
        <style:table-cell-properties fo:background-color="#ff8800"/>
      </style:style></office:automatic-styles>
      <office:body><office:spreadsheet>
      <table:table table:name="Horaires">
        <table:table-row>
          <table:table-cell office:value-type="date" office:date-value="2027-01-11"><text:p>11/01/2027</text:p></table:table-cell>
          <table:table-cell table:style-name="lecture" office:value-type="string" table:number-rows-spanned="2"><text:p>Algèbre</text:p></table:table-cell>
        </table:table-row>
        <table:table-row>
          <table:table-cell office:value-type="time" office:time-value="PT9H30M"><text:p>09:30</text:p></table:table-cell>
          <table:covered-table-cell/>
        </table:table-row>
        <table:table-row table:number-rows-repeated="1000000"><table:table-cell table:number-columns-repeated="16000"/></table:table-row>
      </table:table>
      <table:table table:name="Calcul"><table:table-row><table:table-cell office:value-type="float"
        office:value="20" table:formula="of:=SUM(12;8)"><text:p>20</text:p></table:table-cell></table:table-row></table:table>
      </office:spreadsheet></office:body></office:document-content>'''
    return archive({"mimetype": "application/vnd.oasis.opendocument.spreadsheet", "content.xml": xml})


def records(sheet):
    return {entry["cell"]: entry for entry in sheet["cells"]}


class NativeTests(unittest.TestCase):
    def test_xlsx_grid_selected_formulas_and_provenance(self):
        result = extract(xlsx(), ".xlsx", {"ranges": "1!A1:D8; 2!A1:D5"})
        grid, allocation = result["document"]["sheets"]
        self.assertEqual(len(result["inventory"]), 3)
        self.assertEqual(records(grid)["A3"]["display"], "09:30:00")
        self.assertEqual(records(grid)["B2"]["fill"]["patternFill"]["fgColor"]["rgb"], "FFFF8800")
        self.assertEqual([item["range"] for item in grid["merged"]], ["B2:B4", "C4:C5", "D3:D6"])
        self.assertEqual(records(allocation)["D2"]["formula"], "=SUM(B2:C2)")
        self.assertEqual(records(allocation)["D2"]["cachedResult"], "20")
        self.assertNotIn("cachedResult", records(allocation)["D5"])
        self.assertNotIn("PRIVATE", json.dumps(result))
        partial = extract(xlsx(), ".xlsx", {"ranges": "1!B3"})["document"]["sheets"][0]
        self.assertEqual(partial["cells"], [])
        self.assertEqual(partial["merged"], [{"range": "B2:B4", "anchorSelected": False}])

    def test_hidden_sheets_require_explicit_selection(self):
        result = extract(xlsx(hidden=True), ".xlsx", {})
        self.assertTrue(result["inventory"][2]["hidden"])
        self.assertEqual(len(result["document"]["sheets"]), 2)
        self.assertNotIn("PRIVATE-OTHER-SHEET", json.dumps(result))
        result = extract(xlsx(hidden=True), ".xlsx", {"ranges": "3!A1"})
        sheet = result["document"]["sheets"][0]
        self.assertTrue(sheet["hidden"])
        self.assertEqual(records(sheet)["A1"]["value"], "PRIVATE-OTHER-SHEET")

    def test_ods_dates_styles_repeated_blank_cells_and_formula_cache(self):
        grid, formula = extract(ods(), ".ods", {})["document"]["sheets"]
        self.assertEqual(records(grid)["A1"]["value"], "2027-01-11")
        self.assertEqual(records(grid)["A2"]["value"], "PT9H30M")
        self.assertEqual(records(grid)["B1"]["background-color"], "#ff8800")
        self.assertEqual(records(formula)["A1"]["formula"], "of:=SUM(12;8)")
        self.assertEqual(records(formula)["A1"]["cachedResult"], "20")
        self.assertFalse(extract(ods(), ".ods", {"ranges": "1!B2"})["document"]["sheets"][0]["merged"][0]["anchorSelected"])

    def test_csv_tsv_and_spreadsheet_injection_as_inert_text(self):
        data = 'Nom;Note;Remarque\r\n"Mé de";0012;"texte;sur\ndeux lignes"\r\nX;=WEBSERVICE("http://x");Y\r\n'
        result = extract(data.encode(), ".csv", {"ranges": "1!A2:C2"})["document"]["sheets"][0]
        self.assertEqual(records(result)["B2"]["value"], "0012")
        self.assertEqual(records(result)["C2"]["value"], "texte;sur\ndeux lignes")
        tsv = 'Heure\tCours\n09:00\t=WEBSERVICE("http://x")\n'
        result = extract(tsv.encode("utf-16"), ".tsv", {})["document"]["sheets"][0]
        self.assertEqual(records(result)["B2"], {"cell": "B2", "type": "text", "value": '=WEBSERVICE("http://x")'})

    def test_limits_and_disjoint_ranges(self):
        data = b"abc,more\n" * 2500
        result = extract(data, ".csv", {})
        self.assertIn("Select up to", result["notice"])
        self.assertNotIn("document", result)
        result = extract(data, ".csv", {"ranges": "1!A2400:A2401,B2500"})["document"]["sheets"][0]
        self.assertEqual(list(records(result)), ["A2400", "A2401", "B2500"])
        self.assertEqual(list(Ranges("A1,A1:A3,A3").rows(1, 5)), [1, 2, 3])
        for bad in ("2", "1!A0", "1!B1:A1", "1!ZZZ1", "1!A1;"):
            with self.subTest(bad=bad), self.assertRaises(assistant.RequestError):
                selection({"ranges": bad}, 1)


    def test_xml_dtd_and_invalid_archives(self):
        with self.assertRaisesRegex(assistant.RequestError, "declarations"):
            extract(archive({"content.xml": '<!DOCTYPE workbook SYSTEM "file:///etc/passwd"><workbook/>'}), ".ods", {})


class IsolatedTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            prepare_sheet(b"Data\n", ".csv")
        except assistant.RequestError as error:
            if "sandbox could not start" in str(error):
                raise unittest.SkipTest(str(error)) from error
            raise

    def test_preview_send_and_stale_review(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "timetable.xlsx"
            path.write_bytes(xlsx())
            request = {"version": 1, "previewDocument": True, "file": path.as_uri(),
                       "document": {"ranges": "1!A1:D8; 2!D2:D5"}}
            process = subprocess.run([sys.executable, assistant.__file__], input=json.dumps(request) + "\n",
                                     capture_output=True, text=True, check=True)
            preview = json.loads(process.stdout)["result"]
            request["document"]["review"] = preview["digest"]
            images, document = assistant.attachment(request, path.parent)
            self.assertEqual(images, [])
            self.assertEqual(document, preview["document"])
            self.assertEqual(list(path.parent.iterdir()), [path])
            request["document"]["ranges"] = "2"
            with self.assertRaisesRegex(assistant.RequestError, "changed since review"):
                assistant.attachment(request, path.parent)

    def test_corruption_and_delimited_oversize(self):
        with self.assertRaisesRegex(assistant.RequestError, "valid, unencrypted copy"):
            prepare_sheet(b"not an ods", ".ods")
        with self.assertRaisesRegex(assistant.RequestError, "Select up to"):
            prepare_sheet(b"data\n" * 2500, ".csv")

    def test_automatic_workbook_crosses_worker_output_boundary(self):
        data = b"date,course\n" + b"2027-01-11,Geometry\n" * 2500
        batches = prepare_sheet(data, ".csv", automatic=True)
        self.assertGreater(len(batches), 1)
        self.assertEqual(sum(len(sheet["cells"]) for batch in batches for sheet in batch["sheets"]), 5002)
        self.assertEqual(batches[-1]["sheets"][-1]["cells"][-1]["cell"], "B2501")

    def test_legacy_xls_when_fixture_supplied(self):
        import os

        fixture = os.environ.get("DXLS1_BIFF_FIXTURE")
        if not fixture:
            self.skipTest("DXLS1_BIFF_FIXTURE is a synthetic XLS export of the test workbook")
        result = prepare_sheet(Path(fixture).read_bytes(), ".xls", {"ranges": "1!A1:D8; 2!A1:D5"})
        grid, allocation = result["sheets"]
        self.assertEqual(records(grid)["A3"]["display"], "09:30:00")
        self.assertEqual(records(allocation)["D2"]["formula"], "=SUM(B2:C2)")
        self.assertEqual(float(records(allocation)["D2"]["cachedResult"]), 20)
        self.assertEqual(len(grid["merged"]), 3)


class AutomaticWorkbookTests(unittest.TestCase):
    def test_large_delimited_file_keeps_every_cell(self):
        rows = [f"Course {row},Room {row}" for row in range(1, 1501)]
        result = extract("\n".join(rows).encode(), ".csv", {"automatic": True})
        self.assertGreater(len(result["batches"]), 1)
        fragments = [batch["sheets"][0] for batch in result["batches"]]
        self.assertEqual([cell["cell"] for sheet in fragments for cell in sheet["cells"]],
                         [f"{col}{row}" for row in range(1, 1501) for col in ("A", "B")])
        self.assertEqual(fragments[-1]["firstRowContext"][0]["value"], "Course 1")
        self.assertTrue(all(len(json.dumps(batch, ensure_ascii=False).encode()) <= 48_000
                            for batch in result["batches"]))

    def test_fragments_keep_merge_anchor_and_format(self):
        sheet = {"sheet": 1, "name": "Timetable",
                 "merged": [{"range": "A1:A800", "anchorSelected": True}],
                 "columns": [{"index": "A", "width": "20"}],
                 "cells": [{"cell": "A1", "value": "Geometry", "fill": "#aabbcc"}] +
                          [{"cell": f"B{row}", "value": "x" * 100} for row in range(1, 801)]}
        batches = list(workbook_batches([sheet], ".xlsx"))
        last = batches[-1]["sheets"][0]
        self.assertGreater(len(batches), 1)
        self.assertEqual(last["merged"], sheet["merged"])
        self.assertEqual(last["columns"], sheet["columns"])
        self.assertEqual(last["mergeAnchors"], [sheet["cells"][0]])

    def test_automatic_workbook_preserves_visibility(self):
        automatic = extract(xlsx(hidden=True), ".xlsx", {"automatic": True})
        reviewed = extract(xlsx(hidden=True), ".xlsx", {})["document"]
        self.assertEqual(automatic["batches"], [reviewed])
        sheets = selection({}, 8, {3}, automatic=True)
        self.assertEqual([index for index, _ in sheets], [0, 1, 2, 4, 5, 6, 7])


EXPECTED = ["Algèbre|Lundi A|09:00|10:30|B2:B4", "Atelier|Lundi B|10:00|11:00|C4:C5",
            "Physique|Mardi|09:30|11:30|D3:D6"]
EXPECTED_ALLOCATIONS = ["Ada|12|8|20", "Noé|4|6|10"]
EXPECTED_FORMULAS = ["D2|=SUM(B2:C2)|20", "D3|=SUM(B3:C3)|10", "D4|=SUM(D2:D3)|30"]


if __name__ == "__main__":
    unittest.main()
