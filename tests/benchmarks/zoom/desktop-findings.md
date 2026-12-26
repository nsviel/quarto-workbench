# Big Data desktop zoom trace

Capture `desktop-i91awjwj.csv` and its worker and Qt companions. Times below are seconds after native probe attachment at monotonic 82564.512544964 s. The capture has a flushed prefix and no shutdown marker. The analysis retains that prefix and recovers event timing from legacy CSV lines with decimal commas. Ambiguous numeric values are omitted.

## Unresponsive and fluid intervals

| Window | Ctrl+wheel arrivals | Timeline handler entries for those inputs | Scale changes | Longest GUI heartbeat interval |
|---|---:|---:|---:|---:|
| 23.000–29.000 s | 34 | 0 | 0 | 18.676 ms |
| 41.800–53.100 s | 52 | 0 | 0 | 17.550 ms |
| 58.639–59.250 s | 43 | 42 | 42 | 19.995 ms |

- From 23 to 29 s, Qt produced 522 swaps, Chromium finished 46 captures, and the scheduler admitted 54 thumbnails. No Ctrl+wheel event entered Timeline.
- Qt swapped at 44.682933 s. Ctrl+wheel input 226 arrived at 45.776915 s and input 240 arrived at 45.904617 s. All 15 inputs in this burst reached the window with Ctrl set. There were no Timeline handler entries, scale changes, or scene graph synchronization starts during the burst. At 47.404928 s synchronization began and a swap followed at 47.405972 s. The 2.723 s inter-swap interval mostly preceded the next frame's synchronization. GUI heartbeats continued throughout.
- From 48.884 to 51.434 s, 84 further wheel events had no Timeline handler entry and all arrived without Ctrl. This is a separate input burst and provides no evidence of missing Ctrl+wheel handling.
- Input 501 reached the window at 58.639629 s. Its handler began at 58.639682 s, scale changed at 58.640006 s, the handler ended at 58.644339 s, synchronization started at 58.644623 s, and Qt swapped at 58.646473 s. The next input arrived while the render thread was still working on that frame. Across 42 applied zoom changes, arrival-to-handler peaked at 0.082 ms, handler elapsed time and CPU peaked at 8.365 and 8.275 ms respectively, and changed-input-to-swap peaked at 13.135 ms. The batch created 177 delegates and had zero Chromium capture completions and thumbnail admissions inside the selected window.

| Fluid zoom, ms | p50 | p95 | p99 | Max |
|---|---:|---:|---:|---:|
| Handler elapsed | 3.060 | 6.012 | 8.365 | 8.365 |
| Handler thread CPU | 3.019 | 5.976 | 8.275 | 8.275 |
| Geometry elapsed | 3.034 | 5.912 | 8.329 | 8.329 |
| Geometry thread CPU | 2.993 | 5.877 | 8.240 | 8.240 |
| Synchronization | 0.477 | 0.764 | 1.088 | 1.088 |
| Rendering | 0.674 | 1.267 | 1.684 | 1.684 |
| Changed input to Qt swap | 5.937 | 11.062 | 13.135 | 13.135 |

The isolated offscreen Big Data Time runs had maximum handler latency of 7.17–9.55 ms and maximum input-to-swap latency of 18.41–18.45 ms across cache states. Desktop handler execution was in the same range once events reached Timeline. Qt swap is a submission-side observation. Actual display presentation was outside both measurements.

## Attribution and remaining evidence

The captured zoom failures occurred after delivery to the Qt window and before the Timeline wheel handler. This accounts for the absence of scale updates and explains why responsiveness returned when events began reaching that handler. The capture omitted pointer coordinates, component bounds and other wheel consumers, so it cannot identify the reason the routing changed. Candidate explanations include a pointer over another pane, the ruler outside Timeline's wheel area, or an overlapping input control. Application behavior is unchanged.

The 41.8–53.1 s window had zero thumbnail admissions, texture log records and Chromium captures. When Qt prepared a frame during that interval, its reported GUI sync wait peaked at 1 ms; measured sync and render scopes peaked at 0.213 and 4.014 ms. The session's 76 ms GUI sync wait occurred during startup, about 23 seconds before the first unhandled Ctrl+wheel burst. The session recorded four GUI heartbeat intervals over 33 ms and zero over 50 ms, with a 49.492 ms maximum outside the unresponsive input windows above. Thread CPU clocks measure execution inside instrumented scopes. They do not measure run-queue delay or identify a wait owner. Kernel scheduler tracepoints were unavailable to the unprivileged process in this environment.

Qt logged 113 texture messages with invalid negative timing values. Their event timestamps remain useful as queue markers. GPU execution, residency, fences and compositor presentation require driver and compositor telemetry. The captured lack of Timeline activity precedes those stages, so routing is the next measurement. A future trace showing timely scale changes yet delayed display updates would warrant correlating actual presentation feedback and compositor or driver waits with the affected swaps.

The updated trace logs Qt platform input timestamps, wheel coordinates, phases, modifier transitions, overlapping Timeline/Timeline body/duration handle, Contact Sheet, Overview and preview bounds, and delivery to the Contact Sheet wheel handler. The bounds identify hit candidates. They can overlap and do not alone identify the consumer. Compare the same gesture with the cursor held over the Timeline slide body before and after the freeze, and retain the CSV and sidecars.

## Follow-up capture and routing correction

The second capture, `desktop-1fm6ok6b.csv`, recorded 476 Ctrl+wheel events. The trace predates the dedicated scrollbar marker. The reported scrollbar burst (inputs 629–850, roughly 35–41 s) stayed at Timeline-local y≈702–708 near the bottom edge. All 222 events reached the Timeline handler and changed scale. Inside the body away from that burst, 22 of 234 events reached the handler. Twenty more fell on the ruler above the old RowPointer and produced no zoom. Every Ctrl+wheel event recorded Qt phase `NoScrollPhase` and source `MouseEventNotSynthesized`. No missed event hit the duration handle or Contact Sheet. Timeline uses clipped Items and a RowPointer, with no Flickable or WheelHandler in the content hierarchy.

A native QtTest wheel event reproduced the failure over the first slide after its hover tooltip opened. The test verified that the pointer lay inside the popup item. One Ctrl+wheel notch left the scale at 100. Making only the Timeline hover tooltip input-transparent restored delivery in the same test. The tooltip anchor sits eight pixels below the mouse, so placement above that anchor can overlap the pointer. The popup lives in Qt Quick's overlay and can accept wheel events ahead of the Timeline's RowPointer. The scrollbar has no corresponding row tooltip at its wheel point. The capture did not directly record tooltip bounds, so individual missed events cannot all be attributed to the popup from the trace alone. [Qt Quick popup wheel handling](https://codebrowser.dev/qt6/qtdeclarative/src/quicktemplates/qquickpopup.cpp.html#3274)

The correction makes Timeline's local tooltips input-transparent and routes Ctrl+wheel through one wheel-only MouseArea covering the viewport. The RowPointer continues to scroll on ordinary wheel and Shift+wheel. The existing scale and anchor calculation remains in use. The next desktop trace can identify the scrollbar explicitly. Native regression coverage exercises the tooltip overlap over slide and block content, empty track area, scrollbar and ruler.

## Offscreen timing bounds

The largest concurrent offscreen delays overlapped across independent processes in different pipeline stages, including with minimal instrumentation. In one batch eleven processes had heartbeat gaps above 700 ms with roughly 925 ms of shared overlap. The isolated repeat across cold, memory-warm and disk-warm states had no GUI heartbeat or input-to-swap sample above 33 ms. The shared cause remains unresolved. Use single-session controls and correlate timestamps across processes before attributing elapsed gaps to a particular Workbench stage.
