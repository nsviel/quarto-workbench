"""Summarize monotonic traces and extract chronological stall windows."""
import argparse
from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
import csv
import json
import math
import re
from pathlib import Path

THRESHOLDS = (33, 50, 100, 200)


def read(path):
    events = []
    with path.open() as stream:
        for row in csv.reader(stream):
            if len(row) not in (6, 7, 8, 9):
                continue
            try:
                ns, tid, ident, event, *values = row
                cpu = int(values.pop()) if len(row) >= 7 else None
                if len(values) == 4:
                    # Older probes formatted both values in the desktop locale.
                    a, b = map(float, (".".join(values[:2]), ".".join(values[2:])))
                elif len(values) == 3:
                    # The column with the decimal separator is ambiguous.
                    # Keep clock and input boundaries without guessing the values.
                    a = b = None
                else:
                    a, b = map(float, values)
                events.append((int(ns), int(tid), int(ident), event, a, b, cpu))
            except ValueError:
                continue
    return events


def distribution(values):
    values = sorted(values)
    return dict(n=len(values), **{f"p{int(p * 100)}": round(values[math.ceil(p * len(values)) - 1], 3)
                                for p in (.5, .95, .99) if values},
                max=round(values[-1], 3) if values else None,
                thresholds={f">{ms}": sum(value > ms for value in values) for ms in THRESHOLDS})


def windows(path, *, allow_partial=False):
    events = read(path)
    worker = path.with_suffix(".csv.worker")
    if worker.is_file():
        events += read(worker)
    events.sort(key=lambda e: e[0])
    start = None
    for i, row in enumerate(events):
        if row[3] == "pass_begin":
            start = i
        if row[3] == "end" and start is not None:
            yield events[start:i + 1]
            start = None
    if allow_partial and start is not None:
        yield events[start:]


def analyze(events):
    pass_start = events[0][0]
    opening = next((row[0] for row in events if row[3] == "overview_open"), pass_start)
    first = next((i for i, row in enumerate(events)
                  if row[3] in ("dispatch", "wheel_arrive", "pointer_arrive")), None)
    if first is not None:
        events = events[first:]
    by_type = defaultdict(list)
    by_id = defaultdict(list)
    for row in events:
        by_type[row[3]].append(row)
        if row[2]:
            by_id[row[2]].append(row)
    hist = defaultdict(list)
    spans = defaultdict(list)

    def span(name, a, b):
        if b[0] >= a[0]:
            ms = (b[0] - a[0]) / 1e6
            hist[name].append(ms)
            spans[name].append((ms, a, b))
            if a[1] == b[1] and a[6] is not None and b[6] is not None:
                hist[name + "_thread_cpu"].append((b[6] - a[6]) / 1e6)

    def pairs(name, start, end):
        stacks = defaultdict(list)
        for event in events:
            if event[3] == start:
                stacks[event[1]].append(event)
            elif event[3] == end and stacks[event[1]]:
                span(name, stacks[event[1]].pop(), event)

    for name in ("sync", "render", "handler", "geometry", "layout", "range", "capture", "preview"):
        pairs(name, name + "_begin", name + "_end")
    for kind in ("heartbeat", "swap"):
        for a, b in zip(by_type[kind], by_type[kind][1:]):
            span(kind + "_interval", a, b)

    swaps = by_type["swap"]
    swap_times = [r[0] for r in swaps]
    detailed = bool(by_type["wheel_arrive"] or by_type["pointer_arrive"])
    for ident, group in by_id.items():
        labels = defaultdict(list)
        for row in group:
            labels[row[3]].append(row)
        arrivals = labels["wheel_arrive"] or labels["pointer_arrive"]
        dispatch = labels["dispatch"][0] if labels["dispatch"] else None
        if not arrivals and dispatch is None:
            continue
        if dispatch is not None and dispatch[4] is not None:
            lateness = max(0, dispatch[0] / 1e6 - dispatch[4])
            hist["scheduler_lateness"].append(lateness)
            due = (round(dispatch[4] * 1e6), dispatch[1], ident, "scheduled", 0, 0, None)
            spans["scheduler_lateness"].append((lateness, due, dispatch))
        arrival = arrivals[0] if arrivals else dispatch
        if labels["handler_begin"]:
            span("arrival_to_handler", arrival, labels["handler_begin"][0])
        if dispatch is not None and labels["dispatch_end"]:
            span("dispatch_processing", dispatch, labels["dispatch_end"][0])
        # Applied geometry changes are a subset of delivered events. The swap has
        # synchronized at least that input sequence, and can represent several inputs.
        if (detailed and (labels["unit"] or labels["layout_end"])) or not detailed:
            index = bisect_left(swap_times, arrival[0])
            while index < len(swaps) and swaps[index][2] < ident:
                index += 1
            if index < len(swaps):
                span("changed_input_to_swap" if detailed else "dispatch_to_next_swap", arrival, swaps[index])

    result = {name: distribution(values) for name, values in sorted(hist.items())}
    result["counts"] = dict(Counter(row[3] for row in events))
    result["counts"]["missed_input_slots"] = int(sum(row[4] for row in by_type["missed_slots"]))
    ctrl_wheels = [row for row in by_type["wheel_arrive"]
                   if row[5] is not None and int(row[5]) & 0x04000000]
    if ctrl_wheels:
        routed = Counter()
        for row in ctrl_wheels:
            labels = {event[3] for event in by_id[row[2]]}
            routed["arrived"] += 1
            routed["timeline_handler"] += "handler_begin" in labels
            routed["sheet_handler"] += "sheet_wheel" in labels
            routed["scale_changed"] += "unit" in labels
            routed.update(label for label in labels if label.startswith("wheel_region_"))
        result["ctrl_wheel"] = dict(routed)
    result["counts"]["actual_wheel_changes"] = len(by_type["unit"])
    result["threads"] = {key: sorted({row[1] for row in by_type[key]})
                         for key in ("dispatch", "sync_begin", "render_begin", "swap", "capture_begin")}
    result["first_input_ms"] = ((by_type["dispatch"][0][0] -
                                opening) / 1e6
                                if by_type["dispatch"] else None)
    result["seconds"] = (events[-1][0] - pass_start) / 1e9
    first = by_type["dispatch"][:1]
    if first:
        row = first[0]
        subsequent = [swap for swap in swaps if swap[0] >= row[0] and swap[2] >= row[2]]
        result["first_dispatch_to_swap_ms"] = (subsequent[0][0] - row[0]) / 1e6 if subsequent else None

    # Peaks in a sliding 33 ms window and timestamped windows around the largest gaps.
    for key, names in {
        "pool_resizes": {"pool_resize"}, "delegate_churn": {"delegate_create", "delegate_destroy"},
        "geometry_invalidations": {"layout_begin", "range_begin", "unit"},
    }.items():
        times = [r[0] for r in events if r[3] in names]
        result[key + "_peak_per_33ms"] = max((bisect_right(times, t + 33_000_000) - i
                                               for i, t in enumerate(times)), default=0)
    times = [e[0] for e in events]
    worst = []
    for metric in ("heartbeat_interval", "swap_interval", "changed_input_to_swap",
                   "handler", "geometry", "sync", "render", "scheduler_lateness"):
        for duration, a, b in sorted(spans[metric], key=lambda item: -item[0])[:3]:
            if duration <= 33:
                continue
            sequence = events[bisect_left(times, a[0] - 25_000_000):bisect_right(times, b[0] + 25_000_000)]
            worst.append(dict(metric=metric, ms=round(duration, 3), start_ns=a[0], end_ns=b[0],
                              cpu_ms=(round((b[6] - a[6]) / 1e6, 3)
                                      if a[1] == b[1] and a[6] is not None and b[6] is not None else None),
                              counts=dict(Counter(row[3] for row in sequence)), sequence=sequence))
    return result, worst


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("roots", nargs="+", type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    records, stalls = [], []
    for root in args.roots:
        if root.is_file():
            for events in windows(root, allow_partial=True):
                result, worst = analyze(events)
                descriptor = dict(case=root.stem, cache="manual", complete=events[-1][3] == "end")
                if not any(row[3] == "wheel_position" for row in events):
                    # Legacy manual captures used dispatch as another arrival marker.
                    result.pop("scheduler_lateness", None)
                    worst = [row for row in worst if row["metric"] != "scheduler_lateness"]
                qt_path = root.with_suffix(".csv.qt.jsonl")
                if qt_path.is_file():
                    uploads = []
                    for line in qt_path.read_text().splitlines():
                        try:
                            entry = json.loads(line)
                        except json.JSONDecodeError:
                            continue
                        if entry["category"] != "qt.scenegraph.time.texture" or "upload" not in entry["message"].lower():
                            continue
                        matches = re.findall(r"(-?[0-9.]+)\s*ms\b", entry["message"])
                        if len(matches) == 1 and float(matches[0]) >= 0:
                            duration = float(matches[0])
                            uploads.append(duration)
                            if duration > 33:
                                end = entry["ns"]
                                begin = end - round(duration * 1e6)
                                sequence = [row for row in events if begin - 25_000_000 <= row[0] <= end + 25_000_000]
                                worst.append(dict(metric="texture_log", ms=duration, start_ns=begin,
                                                  end_ns=end, qt=entry, sequence=sequence))
                    if uploads:
                        result["texture_log"] = distribution(uploads)
                records.append(dict(descriptor, **result))
                stalls += [dict(descriptor, **row) for row in worst]
            continue
        for folder in sorted(root.glob("*")):
            metadata = folder / "metadata.json"
            if not metadata.is_file():
                continue
            cache_data = json.loads(metadata.read_text())
            traces = [(cache, events) for path in sorted(folder.glob("process-*.csv"))
                      for cache, events in zip(("cold", "memory") if path.name == "process-0.csv" else ("disk",),
                                               windows(path))]
            for cache, events in traces:
                result, worst = analyze(events)
                descriptor = dict(case=folder.name, cache=cache, thumbnails=cache_data.get(cache))
                records.append(dict(descriptor, **result))
                stalls += [dict(descriptor, **row) for row in worst]
    (args.out / "summary.json").write_text(json.dumps(records, indent=2))
    (args.out / "stalls.json").write_text(json.dumps(sorted(stalls, key=lambda row: -row["ms"]), indent=2))
    with (args.out / "latencies.csv").open("w") as stream:
        writer = csv.writer(stream)
        writer.writerow(["case", "cache", "metric", "n", "p50_ms", "p95_ms", "p99_ms", "max_ms",
                         ">33ms", ">50ms", ">100ms", ">200ms"])
        for record in records:
            for name, metric in record.items():
                if isinstance(metric, dict) and "thresholds" in metric:
                    writer.writerow([record["case"], record["cache"], name, metric["n"],
                                     *(metric.get(key) for key in ("p50", "p95", "p99", "max")),
                                     *metric["thresholds"].values()])
    print(f"{len(records)} passes, {len(stalls)} chronological stall windows")


if __name__ == "__main__":
    main()
