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

sys.path.insert(0, str((Path(__file__).resolve().parents[1] / "src/core/ai/assistant_request.py").resolve().parent))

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
        event = {"operation": "create", "title": "Geometry", "start": "2027-01-11T09:00:00+01:00",
                 "end": "2027-01-11T10:30:00+01:00", "source": "page 1"}
        duplicate = dict(event, source="page 30", start="2027-01-11T08:00:00Z")
        request = {"file": "file:///synthetic.pdf", "instruction": "Import Geometry", "instructions": "",
                   "context": {"calendars": ["Synthetic"]}, "schema": {}}
        with tempfile.TemporaryDirectory() as work, patch.object(assistant, "read_document", return_value=b"%PDF-"), \
                patch.object(assistant, "pdf_batches", side_effect=lambda _: iter(batches)), \
                patch.object(assistant, "emit"), patch.object(assistant, "provider_turn") as turn:
            turn.side_effect = [{"findings": ["Geometry on page 1"]}, {"findings": ["Geometry on page 30"]},
                                {"events": [event, duplicate]}]
            result = assistant.provider_request(assistant.codex_adapter, request, Path(work), None)
            self.assertEqual(result["events"], [event])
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


    def test_deduplication_preserves_parallel_groups(self):
        group_one = {"operation": "create", "calendar": "C1", "title": "Algèbre (G1)",
                     "start": "2027-01-11T09:00:00+01:00", "end": "2027-01-11T10:00:00+01:00",
                     "source": "page 1"}
        repeat = dict(group_one, title="Algèbre · G1", start="2027-01-11T08:00:00Z", source="page 5")
        group_two = dict(group_one, title="Algèbre (G2)")
        result = assistant.deduplicate_proposals({"events": [group_one, repeat, group_two]})
        self.assertEqual(result["events"], [group_one, group_two])


    def test_import_batches_reconcile_local_calendar_aliases(self):
        courses = {"name": "Cours", "color": "#5da9e9"}
        exams = {"name": "Examens", "color": "#e95d5d"}
        base = {"answer": "", "calendarUpdates": [], "calendarDeletions": [],
                "bulk": {"operation": ""}, "questions": []}

        def batch(calendars, title, alias):
            return dict(base, calendarCreations=calendars, events=[
                {"operation": "create", "calendar": alias, "title": title,
                 "start": "2031-02-03T09:00:00Z", "end": "2031-02-03T10:00:00Z"}
            ])

        result = assistant.combine_imports([
            batch([courses, exams], "Algèbre", "N1"),
            batch([exams, courses], "Examen", "N1"),
            batch([], "TD", "C1"),
        ])
        self.assertEqual(result["calendarCreations"], [courses, exams])
        self.assertEqual([event["calendar"] for event in result["events"]], ["N1", "N2", "C1"])

    def test_mixed_document_mutations_merge_and_conflicting_targets_stop(self):
        base = {"answer": "", "events": [], "calendarCreations": [], "calendarUpdates": [],
                "calendarDeletions": [], "bulk": {"operation": ""}, "questions": []}
        destination = {"name": "Examens", "color": "#5da9e9"}
        move = {"operation": "move", "target": "E1", "calendar": "N1", "source": "page 1"}
        first = dict(base, calendarCreations=[destination], events=[move],
                     calendarUpdates=[{"calendar": "C1", "name": "Cours", "color": ""}])
        second = dict(base, calendarCreations=[{"name": "Autre", "color": "#123456"}, destination],
                      events=[dict(move, calendar="N2", source="page 2")],
                      calendarUpdates=[{"calendar": "C1", "name": "", "color": "#123456"}])
        result = assistant.combine_imports([first, second])
        self.assertEqual(result["events"], [move])
        self.assertEqual(result["calendarUpdates"], [{"calendar": "C1", "name": "Cours", "color": "#123456"}])
        with self.assertRaisesRegex(assistant.RequestError, "incompatible changes"):
            assistant.combine_imports([first, dict(second, events=[dict(move, operation="delete", calendar="")])])


class TimetableTests(unittest.TestCase):
    def test_explicit_january_intersects_structured_constraints_and_is_verified(self):
        module = assistant.timetable_import
        row = dict(title="Geometry (TD)", group="", location="", source="page 1", type="TD")

        def occurrence(day, begin="09:00", end="10:00", **changes):
            return dict(row, start=f"{day}T{begin}:00+01:00", end=f"{day}T{end}:00+01:00") | changes

        state = {"choices": {}, "occurrences": {}}
        module.register(state["occurrences"], {"occurrences": [
            occurrence("2030-12-30"), occurrence("2031-01-06"), occurrence("2031-01-13"),
            occurrence("2031-01-06", "08:00", "09:00"), occurrence("2031-01-07"),
            occurrence("2031-01-06", title="Physics (TD)"), occurrence("2031-02-03"),
            occurrence("2032-01-05"),
        ]})
        module.apply_choices(state, {"filters": {"calendar": "Cours", "subject": "Geometry",
                                                  "weekdays": "MO", "fromTime": "09:00", "toTime": "10:00"},
                                     "rules": [dict(group="", title="", date="2031-02-03", weekday="",
                                                    destination="", action="include")]},
                             "Importer uniquement ceux de janvier 2031")
        context = {"calendars": [{"calendar": "C1", "name": "Cours"}]}
        result = module.plan(state, context)
        self.assertEqual([draft["start"][:10] for draft in result["events"]], ["2031-01-06", "2031-01-13"])
        self.assertEqual(result["selectionSummary"], "2 occurrences retained, 6 excluded.")
        module.apply_choices(state, {"filters": {"occurrence": "2031-01-13", "title": "Geometry (TD)"}})
        result = module.plan(state, context)
        event, = result["events"]
        self.assertEqual(event["start"][:10], "2031-01-13")
        cache = {"constraintProjection": {"events": [event], "calendarIds": {"C1": "cours"}, "newCalendars": []}}
        draft = dict(event, included=True, calendarId="cours", operationId=event["occurrenceId"])
        module.verify_review(cache, [draft])
        for changes in ({"start": "2031-02-01T09:00:00+01:00"}, {"calendarId": "other"},
                        {"frequency": "weekly"}, {"occurrenceId": "off-filter"}):
            with self.subTest(changes=changes), self.assertRaises(assistant.RequestError):
                module.verify_review(cache, [draft | changes])


    def test_month_without_year_requires_choice_only_across_matching_years(self):
        module = assistant.timetable_import
        state = {"choices": {}, "occurrences": {}}
        base = dict(title="Geometry", group="", location="", source="page 1")
        module.register(state["occurrences"], {"occurrences": [
            dict(base, start=f"{day}T09:00:00+01:00", end=f"{day}T10:00:00+01:00")
            for day in ("2030-12-31", "2031-01-01", "2032-01-01", "2032-02-01")
        ]})
        module.apply_choices(state, {"destination": "Cours"}, "Import January only")
        context = {"calendars": [{"calendar": "C1", "name": "Cours"}]}
        uncertain = module.plan(state, context)
        self.assertIn("Which year", uncertain["questions"][0])
        self.assertFalse(uncertain["events"])
        module.apply_choices(state, {"filters": {"startDate": "2032-01-01", "endDate": "2032-02-01"}})
        self.assertEqual([draft["start"][:10] for draft in module.plan(state, context)["events"]], ["2032-01-01"])
        with self.assertRaises(assistant.RequestError):
            module.apply_choices(state, {"filters": {"endDate": "2031-01-01"}})

    def test_composition_and_exceptions_are_independent_of_batch_order(self):
        module = assistant.timetable_import
        monday = dict(title="Geometry", start="2031-02-03T09:00:00+01:00",
                      end="2031-02-03T10:00:00+01:00", group="G1", location="", source="page 1")
        friday = dict(monday, start="2031-02-07T09:00:00+01:00", end="2031-02-07T10:00:00+01:00", source="page 2")
        other = dict(friday, title="Physics", group="G2")
        excluded = dict(friday, title="Studio")
        empty = dict(group="", title="", date="", weekday="", destination="")
        decisions = {"group": "*", "destination": "Cours", "rules": [
            dict(empty, action="exclude", weekday="FR"),
            dict(empty, action="include", date="2031-02-07", title="Physics"),
            dict(empty, action="route", group="G2", destination="Examens"),
        ], "calendars": [{"name": "Examens", "color": "#5da9e9"}]}
        context = {"calendars": [{"calendar": "C1", "name": "Cours"}]}
        projections = []
        batches = [[monday, friday], [other, excluded, dict(monday, source="page 3")]]
        for order in (batches, batches[::-1], [[*batches[0], *batches[1]]]):
            state = {"choices": {}, "occurrences": {}}
            for batch in order:
                module.register(state["occurrences"], {"occurrences": batch})
            module.apply_choices(state, decisions)
            projections.append(module.plan(state, context))
        self.assertEqual(projections, [projections[0]] * 3)
        result = projections[0]
        self.assertFalse(result["questions"])
        self.assertEqual(result["calendarCreations"], decisions["calendars"])
        self.assertEqual([(event["title"], event["calendar"]) for event in result["events"]],
                         [("Geometry · G1", "C1"), ("Physics · G2", "N1")])
        self.assertEqual(result["events"][0]["source"], "page 1, page 3")

    def test_checkpoint_can_be_loaded_by_a_new_worker_only_for_the_same_account(self):
        cache = {"file": "file:///synthetic.csv", "taskId": "test-task", "timetable": {"processed": 1,
                 "choices": {"destination": "Cours"}, "occurrences": {}}}
        with tempfile.TemporaryDirectory() as work, patch.dict(os.environ, {"XDG_STATE_HOME": work}):
            checkpoint = assistant.agenda_task
            checkpoint.write("account-one", cache)
            self.assertEqual(checkpoint.checkpoint_path().stat().st_mode & 0o777, 0o600)
            def recover(account, operation="load", **fields):
                request = {"operation": operation, "account": account, **fields}
                completed = subprocess.run([sys.executable, "-B", checkpoint.__file__],
                                           input=json.dumps(request) + "\n", text=True,
                                           capture_output=True, check=True)
                return json.loads(completed.stdout)

            review = {"id": "review-id", "turnId": "active-turn", "current": False, "operations": []}
            saved = recover("account-one", "save", task=review)
            restored = recover("account-one")
            self.assertEqual(saved, {"revision": restored["revision"]})
            self.assertIn("changed in another session", recover("account-one", "save", task=review)["error"])
            blocked = recover("account-one", "save", task=dict(review, current=True),
                              revision=restored["revision"], verify=True)
            self.assertIn("superseded", blocked["error"])
            reference = restored["document"]
            self.assertEqual(reference, {"timetableRef": "test-task", "file": cache["file"]})
            self.assertEqual(restored["task"], review)
            checkpoint.write("account-one", dict(cache, extra=True), task_id="review-id", turn_id="active-turn")
            with self.assertRaisesRegex(assistant.RequestError, "was replaced"):
                checkpoint.write("account-one", cache, task_id="review-id", turn_id="previous-turn")
            self.assertEqual(recover("account-one")["task"], review)
            with self.assertRaisesRegex(assistant.RequestError, "no longer active"):
                checkpoint.resolve("account-two", reference)
            self.assertEqual(recover("account-two"), {"task": None, "revision": None})
            recover("account-two", "clear")
            self.assertEqual(checkpoint.read("account-one"), dict(cache, extra=True))
            recover("account-one", "clear", revision=restored["revision"])
            self.assertIsNone(checkpoint.read("account-one"))
            with self.assertRaisesRegex(assistant.RequestError, "was replaced"):
                checkpoint.write("account-one", cache, task_id="review-id")
            with self.assertRaisesRegex(assistant.RequestError, "no longer active"):
                checkpoint.resolve("account-one", reference)

    def test_document_replaced_at_same_path_invalidates_the_registry(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work) / "timetable.csv"
            path.write_text("original")
            cache = {"file": path.as_uri(), "identity": assistant.document_identity(path.as_uri())}
            assistant.agenda_task.verify_document(cache)
            replacement = path.with_suffix(".tmp")
            replacement.write_text("replacement")
            replacement.replace(path)
            with self.assertRaisesRegex(assistant.RequestError, "has changed"):
                assistant.agenda_task.verify_document(cache)


    def test_grouping_respects_overlaps_exclusions_and_missing_type(self):
        module = assistant.timetable_import
        state = {"choices": {}, "occurrences": {}}
        row = dict(title="TD Geometry", group="G1", location="A", source="page 1")
        def slot(begin, end, **changes):
            return dict(row, start=f"2031-02-03T{begin}:00+01:00", end=f"2031-02-03T{end}:00+01:00") | changes

        module.register(state["occurrences"], {"occurrences": [
            slot("08:00", "09:00"), slot("09:05", "10:00"), slot("09:05", "10:05"),
            slot("10:10", "11:00"), slot("11:00", "11:05", title="Geometry (TD)", group=""),
            slot("11:05", "12:00"), slot("13:00", "14:00", title="Unknown"),
            slot("14:00", "15:00", title="Unknown"),
        ]})
        module.apply_choices(state, {"destination": "Cours", "group": "G1", "unlabelledGroup": "G1",
                                     "groupingPause": 15, "rules": []})
        context = {"calendars": [{"calendar": "C1", "name": "Cours"}]}
        self.assertEqual([len(event["memberOccurrences"]) for event in module.plan(state, context)["events"]
                          if "memberOccurrences" in event], [3])
        # Even a five-minute exclusion must break the chain.
        module.apply_choices(state, {"rules": [dict(group="", title="Geometry (TD)", date="", weekday="",
                                                   action="exclude", destination="")]})
        events = module.plan(state, context)["events"]
        self.assertEqual(len(events), 7)
        self.assertFalse(any("memberOccurrences" in event for event in events))

    def test_structured_table_retains_rows_across_fragments(self):
        module = assistant.timetable_import
        header = [{"cell": f"{column}1", "value": name}
                  for column, name in zip("ABCD", ("Titre", "Début", "Fin", "Groupe"))]
        registry = {}
        for number in range(2, 106):
            values = ("Cours", f"2031-02-03T09:{(number - 2) % 60:02d}:00+01:00",
                      "2031-02-03T11:00:00+01:00", str(number))
            cells = [{"cell": f"{column}{number}", "value": value}
                     for column, value in zip("ABCD", values)]
            fragment = {"name": "Planning", "cells": cells, "firstRowContext": header}
            module.register(registry, module.structured_rows({"sheets": [fragment]}))
        self.assertEqual(len(registry), 104)

    def test_registry_and_projection_across_batches(self):
        registry = {}
        row = dict(title="Algèbre", start="2031-02-03T09:00:00+01:00",
                   end="2031-02-03T10:00:00+01:00", group="", location="A", source="page 1")
        assistant.timetable_import.register(registry, {"occurrences": [row, dict(row, title="Calcul")]})
        assistant.timetable_import.register(registry, {"occurrences": [
            dict(row, source="page 2"), dict(row, group="G2", source="page 2")]})
        state = {"choices": {"unlabelledGroup": "G1"}, "occurrences": registry}
        context = {"calendars": [{"calendar": "C1", "name": "Cours"}]}
        self.assertEqual(len(registry), 3)
        self.assertEqual(len(assistant.timetable_import.plan(state, context)["questions"]), 2)
        state["choices"]["destination"] = "Cours"
        self.assertEqual(len(assistant.timetable_import.plan(state, context)["questions"]), 1)
        state["choices"]["group"] = "G1"
        events = assistant.timetable_import.plan(state, context)["events"]
        self.assertEqual({event["title"] for event in events}, {"Algèbre", "Calcul"})
        self.assertEqual({event["source"] for event in events}, {"page 1, page 2", "page 1"})
        self.assertTrue(all(event["occurrenceId"] in registry for event in events))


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
