import tempfile
import unittest
from pathlib import Path

from analyze import analyze, read, windows


class DesktopTraceTest(unittest.TestCase):
    def test_partial_legacy_trace_preserves_ambiguous_value_markers(self):
        with tempfile.TemporaryDirectory() as folder:
            trace = Path(folder) / "desktop.csv"
            trace.write_text(
                "ns,tid,input,event,a,b,cpu_ns\n"
                "1000000,1,0,pass_begin,0,0,1\n"
                "2000000,1,1,wheel_arrive,-48,67108864,2\n"
                "3000000,1,1,handler_begin,0,0,3\n"
                "4000000,1,1,unit,59,5,198,8,4\n"
                "5000000,1,1,handler_end,59,5,0,5\n"
                "6000000,2,1,swap,0,0,6\n"
            )
            events = read(trace)
            self.assertEqual(events[3][4:6], (59.5, 198.8))
            self.assertEqual(events[4][4:6], (None, None))
            self.assertEqual(list(windows(trace)), [])
            (partial,) = windows(trace, allow_partial=True)
            result, _ = analyze(partial)

        self.assertEqual(result["handler"]["max"], 2)
        self.assertEqual(result["changed_input_to_swap"]["max"], 4)
        self.assertEqual(result["ctrl_wheel"]["timeline_handler"], 1)
        self.assertNotIn("scheduler_lateness", result)

    def test_routes_control_wheel_by_input_sequence(self):
        def event(ns, ident, label, modifiers=0):
            return ns, 1, ident, label, 0, modifiers, ns

        result, _ = analyze([
            event(1, 0, "pass_begin"),
            event(2, 1, "wheel_arrive", 0x04000000),
            event(3, 1, "wheel_region_preview"),
            event(4, 2, "wheel_arrive", 0x04000000),
            event(5, 2, "wheel_region_timeline_body"),
            event(6, 2, "handler_begin"),
            event(7, 2, "unit"),
            event(8, 2, "handler_end"),
            event(9, 2, "swap"),
        ])

        self.assertEqual(result["ctrl_wheel"], {
            "arrived": 2, "timeline_handler": 1, "sheet_handler": 0,
            "scale_changed": 1, "wheel_region_preview": 1, "wheel_region_timeline_body": 1,
        })


if __name__ == "__main__":
    unittest.main()
