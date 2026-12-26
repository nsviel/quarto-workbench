# Timestamped Overview benchmarks

Run from the Workbench checkout with Qt development tools, Quickshell,
Chromium and the existing Workbench native plugins. The probe compiles into
the output directory. The harness instruments a copy of the application
sources, uses disposable courses and takes no screenshots.

```sh
python -B tests/benchmarks/zoom/run.py /tmp/qwb-zoom-run \
  --project "$temporary_big_data_copy" --plugins "$workbench_qml_imports" --jobs 1
python -B tests/benchmarks/zoom/analyze.py /tmp/qwb-zoom-run --out /tmp/qwb-zoom-report
```

The import path consists of the existing plugin build's `terminal-resources`
and `qml` directories separated by a colon. Use `--courses`, `--axes` and
`--scenarios` to select cases. Use `--control` for the same driver with detailed
instrumentation disabled. The control retains dispatch timestamps, the GUI
heartbeat and swap signal timestamps. Run one case at a time for attribution.
Parallel jobs exercise the same cases but share system resources.

The horizontal driver schedules QtTest wheel events on a 40 ms grid. Slow
ticks record missed slots instead of issuing a catch-up burst. The vertical
scenario holds and drags the real Overview splitter. The combined scenario
interleaves splitter drags and Ctrl+wheel events. The scroll scenario
interleaves Shift+wheel. The loading scenario leaves regular settling
intervals so the thumbnail scheduler can admit images. Cold starts use a new
thumbnail cache. Memory-warm repeats reuse the same process, and disk-warm
repeats reopen the same temporary course in a fresh process with its cache.
The first-input scenario opens Overview by shortcut and injects its first
wheel event at the first scheduled tick after the view is available.

## Real graphical capture

Close Workbench. Set `temporary_course` to a disposable course copy and run:

```sh
python -B tests/benchmarks/zoom/desktop.py "$temporary_course" --output /tmp/qwb-desktop-zoom
```

Open Overview and zoom immediately. Try a sustained direction, rapid
reversals, and zoom while dragging the splitter or scrolling. Pause briefly
and repeat after thumbnails load. Close the window to flush the trace.
The command prints the CSV path. Keep its `.csv.worker`, `.csv.qt.jsonl`
and `.log` companions if present. Reuse the output directory on a second launch
to keep the disk cache. Hand the analyzer the printed CSV path in place of
a benchmark directory to summarize the flushed capture. The summary records
whether the shutdown marker was present.

For the desktop input-routing investigation, keep the pointer over the
Timeline slide body and repeat the same Ctrl+wheel gesture during the
unresponsive and fluid phases. The probe records window coordinates,
platform event time and scroll phase, Ctrl transitions, and candidate
regions under the pointer. Candidate regions can overlap. Timeline and
Contact Sheet handler records show actual delivery to those handlers.
See [the Big Data desktop trace findings](desktop-findings.md).

## Trace format

Each native CSV row records Linux monotonic nanoseconds, native thread ID,
input sequence, event and two event-specific values. Current builds also
record thread CPU nanoseconds. Earlier matrix traces have six columns.
The worker sidecar uses the same monotonic clock, with sequence zero for
independently scheduled jobs. Qt scene graph category output in desktop
captures carries the same monotonic clock and thread IDs in its JSONL sidecar.

- `dispatch` stores the scheduled monotonic time in milliseconds and the wheel
  delta or splitter pointer coordinate. `input_kind` marks wheel zoom (1),
  splitter drag (2) or Shift+wheel scroll (3) in the driver.
- A Qt window event filter records arrival. The QML handler, zoom/anchor
  update, track layout, visible range calculation, and pool size changes
  have separate markers. Pool rows carry previous and new counts.
- Image source and status changes are GUI observations. Status 1 is Ready,
  2 is Loading, 3 is Error. Loading to Ready includes queueing and delivery.
  The probe does not time the Qt image decoder internally.
- The swap carries the latest input sequence observed at scene graph
  synchronization. Several inputs can share a frame. Swap intervals include
  periods when the scene did not need a new frame. The offscreen software
  backend exposes no GPU uploads or physical presentation time.
- QML markers reference the latest input sequence. Deferred callbacks and
  independent thumbnail activity near that input need separate attribution.

The report includes the maximum events per 33 ms and preserves the
surrounding ordered events for the three largest stalls in each measured
stage and pass. These are elapsed-time observations. Scheduler delay and
probe logging can extend a measured scope.
