"""Synthetic PDF integration tests and opt-in comparison with native subscriptions."""

import argparse
from datetime import datetime, timedelta, timezone
import io
import importlib.util
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str((Path(__file__).resolve().parents[1] / "src/assistant/assistant_request.py").resolve().parent))

import assistant_request as assistant
from document_pdf import PdfTools, PreparedPdf, page_selection, pdf_batches, prepare_pdf, spatial_text

NATIVE = "NATIVE CODE 41837"
SCAN = "SCAN CODE 69254"
GRID_EVENTS = {
    "Algebra": ("2027-01-11T09:00", "2027-01-11T10:30"),
    "Studio": ("2027-01-11T10:00", "2027-01-11T11:00"),
    "Physics": ("2027-01-12T09:30", "2027-01-12T11:30"),
    "History": ("2027-01-13T11:00", "2027-01-13T11:30"),
}


def fixture(kind, pages=1, *, grid_labels=None):
    if kind in ("scan", "mixed"):
        from PIL import Image, ImageDraw, ImageFont

        bitmap = Image.new("RGB", (1100, 420), "white")
        font = ImageFont.truetype("DejaVuSans.ttf", 62)
        ImageDraw.Draw(bitmap).text((65, 110), SCAN, fill="black", font=font)
        output = io.BytesIO()
        bitmap.save(output, "JPEG", quality=94)
        jpeg = output.getvalue()

    def stream(data, options=b""):
        return b"<< /Length %d %s >>\nstream\n" % (len(data), options) + data + b"\nendstream"

    form = b" /AcroForm << /Fields [6 0 R] >>" if kind == "form" else b""
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R" + form + b" >>",
        f"<< /Type /Pages /Count {pages} /Kids [{' '.join(f'{5+i} 0 R' for i in range(pages))}] >>".encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    content = b""
    if kind == "grid":
        content = timetable()
    elif kind == "columns":
        content = (b"BT /F1 14 Tf 50 710 Td (West group) Tj 0 -18 Td (Monday shifts) Tj ET "
                   b"BT /F1 14 Tf 360 710 Td (East group) Tj 0 -18 Td (Tuesday shifts) Tj ET")
    elif kind == "equation":
        content = b"BT /F1 16 Tf 50 710 Td (Energy: E = mc) Tj 8 Ts (2) Tj ET"
    elif kind == "table":
        content = (b"50 700 400 50 re S 50 725 m 450 725 l S 250 700 m 250 750 l S "
                   b"BT /F1 14 Tf 65 732 Td (Category) Tj 205 0 Td (Value) Tj ET")
    elif kind != "scan":
        content = f"BT /F1 23 Tf 55 720 Td ({NATIVE}) Tj ET\n".encode()
    if kind in ("scan", "mixed"):
        content += b"q 500 0 0 191 50 350 cm /Scan Do Q\n"
    objects.append(stream(content))
    image_reference = f"/XObject << /Scan {5 + pages} 0 R >>" if kind in ("scan", "mixed") else ""
    annotations = "/Annots [6 0 R]" if kind == "form" else ""
    first_content = len(objects) + pages + 1
    objects.extend(
        f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents {first_content + index if grid_labels else 4} 0 R "
        f"/Resources << /Font << /F1 3 0 R >> {image_reference} >> {annotations} >>".encode()
        for index in range(pages)
    )
    if grid_labels:
        objects.extend(stream(content.replace(b"(Algebra)", f"({label})".encode()))
                       for label in grid_labels)
    if kind == "form":
        objects.append(b"<< /Type /Annot /Subtype /Widget /Rect [45 600 340 625] /FT /Tx "
                       b"/T (Synthetic field) /V (Data) /F 4 /P 5 0 R /DA (/F1 14 Tf 0 g) >>")
    if kind in ("scan", "mixed"):
        objects.append(stream(jpeg, b"/Type /XObject /Subtype /Image /Width 1100 /Height 420 "
                                    b"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"))
    pdf = bytearray(b"%PDF-1.4\n")
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf.extend(f"{number} 0 obj\n".encode() + body + b"\nendobj\n")
    index = len(pdf)
    pdf.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        pdf.extend(f"{offset:010d} 00000 n \n".encode())
    pdf.extend(f"trailer << /Size {len(objects)+1} /Root 1 0 R >>\nstartxref\n{index}\n%%EOF\n".encode())
    return bytes(pdf)


def timetable():
    def label(text, x, y, size=13):
        return f"BT /F1 {size} Tf {x} {y} Td ({text}) Tj ET\n"

    content = label("Timetable / 11-13 January 2027 / UTC+01:00", 48, 746, 18)
    for x, name in [(111, "Monday 11"), (271, "Tuesday 12"), (431, "Wednesday 13")]:
        content += label(name, x, 695)
    content += "0.68 0.68 0.68 RG 0.8 w\n"
    for x in (93, 253, 413, 573):
        content += f"{x} 676 m {x} 276 l S\n"
    for row in range(9):
        y = 676 - row * 50
        content += f"93 {y} m 573 {y} l S\n" + label(f"{9 + row // 2:02d}:{row % 2 * 30:02d}", 45, y - 4)
    for x, y, width, height, rgb, title in [
        (94, 526, 77, 150, ".73 .86 .98", "Algebra"),
        (173, 476, 79, 100, ".98 .85 .64", "Studio"),
        (254, 426, 158, 200, ".77 .93 .73", "Physics"),
        (414, 426, 158, 50, ".92 .77 .91", "History"),
    ]:
        content += f"{rgb} rg {x} {y} {width} {height} re f 0 .2 .3 RG {x} {y} {width} {height} re S 0 g\n"
        content += label(title, x + 7, y + height / 2)
    return content.encode()


class SelectionTests(unittest.TestCase):
    def test_ranges_are_sorted_deduplicated_and_bounded(self):
        self.assertEqual(page_selection("12, 4-6,5", 18, 12), [4, 5, 6, 12])
        for bad in ("0", "7-2", "1-18", "19", "1,", "-1", "x", None):
            with self.subTest(bad=bad), self.assertRaises(assistant.RequestError):
                page_selection(bad, 18, 12)


    def test_aligned_columns_and_equations_need_visuals(self):
        self.assertTrue(spatial_text([[(.1, .2, .2, .25)], [(.6, .2, .8, .25)]], ""))
        self.assertTrue(spatial_text([], "E = mc²"))
        self.assertFalse(spatial_text([[(.1, .2, .2, .25)]], "Example"))


class AutomaticPdfTests(unittest.TestCase):
    def test_batches_preserve_original_pages_and_visuals(self):
        def page(_tools, _data, number, **_kwargs):
            return {"page": number, "nativeText": f"Page {number}"}, "layout"

        with patch("document_pdf.inspect_pdf", return_value=(PdfTools.__new__(PdfTools), 30, False)), \
                patch("document_pdf.page_content", side_effect=page), \
                patch("document_pdf.render_image", return_value=b"synthetic"):
            batches = list(pdf_batches(b""))
        self.assertEqual([list(batch.images) for batch in batches],
                         [list(range(first, first + 6)) for first in range(1, 31, 6)])
        self.assertEqual([page["page"] for batch in batches for page in batch.pages], list(range(1, 31)))

    def test_aggregation_and_midstream_failure(self):
        batches = [PreparedPdf([{"page": index, "nativeText": "Geometry"}], {}, "")
                   for index in (1, 30)]
        request = {"file": "file:///synthetic.pdf", "instruction": "Import Geometry", "instructions": "",
                   "context": {"slides": ["Synthetic"]}, "schema": {}}
        with tempfile.TemporaryDirectory() as work, patch.object(assistant, "read_document", return_value=b"%PDF-"), \
                patch.object(assistant, "pdf_batches", side_effect=lambda _: iter(batches)), \
                patch.object(assistant, "emit"), patch.object(assistant, "provider_turn") as turn:
            turn.side_effect = [{"findings": ["Geometry on page 1"]}, {"findings": ["Geometry on page 30"]},
                                {"answer": "Geometry"}]
            result = assistant.provider_request(assistant.codex_adapter, request, Path(work), None)
            self.assertEqual(result, {"answer": "Geometry"})
            self.assertEqual(turn.call_args_list[1].args[1]["searchMatches"], ["page 30"])
            synthesis = turn.call_args.args[1]
            self.assertEqual(synthesis["evidence"], ["Geometry on page 1", "Geometry on page 30"])
            self.assertEqual(synthesis["context"], request["context"])
            self.assertFalse(synthesis["file"])
            turn.reset_mock()
            turn.side_effect = [{"findings": ["page 1"]}, assistant.RequestError("batch failed")]
            with self.assertRaisesRegex(assistant.RequestError, "batch failed"):
                assistant.provider_request(assistant.codex_adapter, request, Path(work), None)
            self.assertEqual(turn.call_count, 2)
            self.assertEqual(list(Path(work).iterdir()), [])


class PipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        probe = subprocess.run(assistant.isolation() + ["--ro-bind", "/usr/bin/true", "/true"]
                               + assistant.runtime_libraries(["/usr/bin/true"]) + ["--", "/true"],
                               capture_output=True)
        if probe.returncode:
            raise unittest.SkipTest("Bubblewrap namespace unavailable in this execution environment")

    @unittest.skipUnless(importlib.util.find_spec("PIL"), "Pillow is needed to generate raster fixtures")
    def test_numeric_scan_and_mixed_provenance(self):
        for kind in ("native", "scan", "mixed"):
            with self.subTest(kind=kind):
                result = prepare_pdf(fixture(kind))
                self.assertEqual(result.images, {})
                row = result.pages[0]
                self.assertEqual(row["page"], 1)
                self.assertEqual(row["nativeText"], "" if kind == "scan" else NATIVE)
                self.assertEqual(row.get("ocrText", ""), "" if kind == "native" else SCAN)

    def test_grid_is_visual_automatically(self):
        pdf = fixture("grid")
        review = prepare_pdf(pdf, preview=True)
        self.assertEqual(list(review["images"]), [1])
        result = prepare_pdf(pdf)
        self.assertEqual(result.pages[0]["imageReason"], "layout")
        self.assertEqual(list(result.images), [1])
        for title in GRID_EVENTS:
            self.assertIn(title, result.pages[0]["nativeText"])
        self.assertEqual(prepare_pdf(pdf, {"auto": False}).images, {})

    def test_structured_pages_conserve_visuals(self):
        for kind in ("columns", "equation", "table", "form"):
            with self.subTest(kind=kind):
                result = prepare_pdf(fixture(kind))
                self.assertEqual(result.pages[0]["imageReason"], "layout")
                self.assertIn(1, result.images)

    def test_long_document_selection_and_review(self):
        pdf = fixture("native", 20)
        self.assertEqual(prepare_pdf(pdf, preview=True), {"total": 20, "limit": 12})
        with self.assertRaisesRegex(assistant.RequestError, "20 pages"):
            prepare_pdf(pdf)
        selected = {"pages": "7,19-20", "images": "19"}
        review = prepare_pdf(pdf, selected, preview=True)
        result = prepare_pdf(pdf, selected)
        self.assertEqual([row["page"] for row in result.pages], [7, 19, 20])
        self.assertEqual(list(result.images), [19])
        self.assertEqual(result.digest, review["digest"])
        self.assertTrue(review["images"][19].startswith("data:image/jpeg;base64,"))
        with tempfile.TemporaryDirectory() as work:
            document = Path(work) / "changed.pdf"
            document.write_bytes(pdf + b"\n")
            with self.assertRaisesRegex(assistant.RequestError, "changed since review"):
                assistant.attachment({"file": document.as_uri(),
                                      "pdf": selected | {"review": review["digest"]}}, Path(work))

    def test_local_preview_request_works_without_a_provider(self):
        with tempfile.TemporaryDirectory() as work:
            source = Path(work) / "grid.pdf"
            source.write_bytes(fixture("grid"))
            request = {"version": 1, "previewPdf": True, "file": source.as_uri()}
            reply = subprocess.check_output([sys.executable, "-B", assistant.__file__],
                                            input=json.dumps(request).encode() + b"\n", timeout=15)
            result = json.loads(reply)["result"]
            self.assertEqual(result["pages"][0]["imageReason"], "layout")
            self.assertIn("1", result["images"])

    def test_extraction_failure_keeps_visual_with_notice(self):
        pdf = fixture("native")
        run = PdfTools.run

        def failing_extract(tools, name, *args, **kwargs):
            if name == "pdftotext":
                raise assistant.RequestError("Synthetic extraction failure")
            return run(tools, name, *args, **kwargs)

        with patch.object(PdfTools, "run", failing_extract):
            result = prepare_pdf(pdf)
            self.assertEqual(result.pages[0]["imageReason"], "extractionFallback")
            self.assertIn(1, result.images)
            with self.assertRaisesRegex(assistant.RequestError, "Synthetic extraction failure"):
                prepare_pdf(pdf, {"auto": False})

    def test_visual_only_and_invalid_selections(self):
        pdf = fixture("native")
        result = prepare_pdf(pdf, {"images": "1", "text": False})
        self.assertEqual(result.pages, [{"page": 1, "imageReason": "selected"}])
        self.assertIn(1, result.images)
        self.assertIn(1, prepare_pdf(pdf, {"text": False}).images)
        with self.assertRaisesRegex(assistant.RequestError, "images-only"):
            prepare_pdf(fixture("native", 7), {"text": False})
        with self.assertRaisesRegex(assistant.RequestError, "valid PDF"):
            prepare_pdf(b"garbage")


if __name__ == "__main__":
    unittest.main()
