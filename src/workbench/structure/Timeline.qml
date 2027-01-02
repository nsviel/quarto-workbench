pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import QtQuick.Controls
import "../../ui" as Shared
import "../Logic.js" as Logic

// The Timeline of a StructurePane: one horizontal track per presentation, every slide at its place
// in the source on one scale and one scroll, the blocks as segments over their slides. It offers the
// pane what a ContactSheet does; the pane keeps the model, the selection, the drag and the
// operations. Only the slides on screen exist.
Item {
    id: root

    required property var pane
    readonly property var app: pane.app
    // What the pane asks of any of its views; this one holds every row and has no header of its own.
    readonly property int first: 0
    readonly property int count: pane.rows.length
    readonly property int head: -1
    readonly property bool onScreen: true
    readonly property alias view: keys

    readonly property int headerWidth: 184
    readonly property int rulerHeight: 20
    readonly property int barHeight: 32
    readonly property int pad: 4
    readonly property real minimumUnit: 3
    readonly property real maximumUnit: 240
    readonly property real pictureUnit: 48     // the width from which a slide shows its picture

    readonly property bool timed: app.timelineTime ?? plans.some(plan => plan.configured)
    readonly property real unit: Math.max(minimumUnit, Math.min(maximumUnit,
        timed ? app.timelineTimeZoom : app.timelineZoom))
    readonly property var tracks: Logic.tracks(pane.rows)
    property var resizeDraft: null
    readonly property int selectedIndex: pane.indexOfSelection()

    property real zoomDensityUnit: unit
    readonly property real densityUnit: zoomSettle.running ? zoomDensityUnit : unit
    readonly property int boundaryHit: 5

    function detailed(number, spot) {
        const axis = timed ? timeAxes[number] : null;
        return (timed ? (axis?.ends[spot] ?? 0) - (axis?.edges[spot] ?? 0) : 1)
            * densityUnit >= pictureUnit;
    }

    function canResizeSlide(index) {
        const row = pane.rows[index];
        return !!row?.slide?.id && !row.slide.hidden && detailed(trackOf(index), row.number - 1);
    }

    function blockColor(row) {
        const palette = Shared.Config.timelineBlockHeaders;
        return palette[(row?.tint ?? 0) % palette.length];
    }

    function blockBoundaryAt(x, y) {
        if (!timed || pane.dragging || x < headerWidth || x >= width
                || y < rulerHeight || y >= rulerHeight + bodyHeight)
            return -1;
        const at = y - rulerHeight + scrollY;
        const number = layout.findIndex(place => at >= place.y && at < place.y + place.height - pad);
        if (number < 0)
            return -1;
        const track = tracks[number];
        let candidate = -1;
        let bestDistance = boundaryHit;
        let bestLevel = -1;
        for (const block of track.blocks) {
            const top = layout[number].y + pad + block.level * barHeight;
            if (at < top)
                continue;
            // Header boundaries are always available. In compact lanes, extend their
            // hit area down over the cells, where there are no slide handles.
            if (at >= top + barHeight && detailed(number, block.to - 1))
                continue;
            const span = segmentSpan(number, block);
            const distance = Math.abs(headerWidth + span.from * unit
                + segmentWidth(number, block) - scrollX - x);
            if (distance > bestDistance || (distance === bestDistance && block.level <= bestLevel))
                continue;
            candidate = block.index;
            bestDistance = distance;
            bestLevel = block.level;
        }
        return candidate;
    }

    function planText(plan) {
        return Logic.clock(plan?.total ?? 0) + " planned"
            + (plan?.target == null ? "" : " / " + Logic.clock(plan.target));
    }

    function budgetText(plan) {
        if (!plan?.configured)
            return "";
        const left = plan.target == null ? "" : plan.target >= plan.total
            ? Logic.clock(plan.target - plan.total) + " left"
            : Logic.clock(plan.total - plan.target) + " over";
        const unresolved = plan.unresolved ? plan.unresolved + " unplanned" : "";
        return [left, unresolved, plan.issues.length ? "⚠" : ""].filter(Boolean).join(" · ");
    }

    readonly property var plans: {
        const trees = pane.backend.trees;
        return tracks.map(track => Logic.timePlan(trees[track.doc]?.tree));
    }
    readonly property int draftTrack: resizeDraft ? tracks.findIndex(track => track.doc === resizeDraft.doc) : -1
    readonly property var draftPlan: draftTrack < 0 ? null
        : Logic.timePlan(pane.backend.trees[tracks[draftTrack].doc]?.tree, resizeDraft)

    function planOf(number) {
        return number === draftTrack ? draftPlan : plans[number];
    }

    // Timed positions are independent of zoom, the viewport and which axis is selected.
    function timeAxis(track, plan, rows) {
        const edges = [];
        const ends = [];
        const blocks = {};
        const drawn = [];
        const open = [];
        let seconds = 0;
        let spot = 0;
        let group = 0;
        // Merge block headers and cells in source order. Closing a block reserves
        // its unused time before the next row, even if it contains no cells.
        const close = depth => {
            while (open.length > depth) {
                const block = open.pop();
                seconds += plan.blocks[rows[block.index].id]?.slack ?? 0;
                blocks[block.index].to = seconds / 60;
            }
        };
        while (spot < track.cells.length || group < track.blocks.length) {
            const block = track.blocks[group];
            const cell = track.cells[spot];
            if (block && (cell === undefined || block.index < cell)) {
                close(block.level);
                blocks[block.index] = {from: seconds / 60, to: seconds / 60};
                open.push(block);
                ++group;
                continue;
            }
            const row = rows[cell];
            close(row.blocks.length);
            const from = seconds / 60;
            seconds += plan.slides[row.slide.id]?.seconds ?? 0;
            const to = seconds / 60;
            edges.push(from);
            ends.push(to);
            if (from !== to || drawn[drawn.length - 1]?.from !== from)
                drawn.push({spot, from, to});
            ++spot;
        }
        close(0);
        edges.push(seconds / 60);
        return {edges, ends, blocks, drawn};
    }

    readonly property var timeAxes: {
        const rows = pane.rows;
        return tracks.map((track, number) => timeAxis(track, plans[number], rows));
    }
    readonly property var draftAxis: draftTrack < 0 ? null
        : timeAxis(tracks[draftTrack], draftPlan, pane.rows)

    function axisOf(number) {
        return number === draftTrack ? draftAxis : timeAxes[number];
    }

    readonly property real longest: tracks.reduce((most, track, number) =>
        Math.max(most, timed ? edge(number, track.cells.length) : track.cells.length), 0)

    readonly property real laneWidth: Math.max(1, width - headerWidth)
    readonly property real bodyHeight: Math.max(1, height - rulerHeight - along.height)
    // Room past the longest track, where a drop appends.
    readonly property real contentWidth: longest * unit + 48
    readonly property var layout: {
        const slideTops = tracks.map(track => pad + Math.max(1, track.levels) * barHeight);
        const minimums = slideTops.map(top => Math.max(84, top + pad + 34));
        // Reserve minimum heights for deep block stacks, then share the rest among the tracks.
        let available = bodyHeight - tracks.length;
        let count = tracks.length;
        const heights = [];
        for (const deepest of minimums.map((_, i) => i).sort((a, b) => minimums[b] - minimums[a])) {
            if (minimums[deepest] <= available / count)
                break;
            heights[deepest] = minimums[deepest];
            available -= heights[deepest];
            --count;
        }
        let y = 0;
        return tracks.map((track, i) => {
            const slideY = slideTops[i];
            const base = heights[i] ?? Math.max(minimums[i], available / count);
            const height = Math.max(84, slideY + pad + (base - slideY - pad) * app.timelineTrackZoom);
            const place = {y, height, slideY, slideHeight: height - slideY - pad};
            y += height + 1;
            return place;
        });
    }
    readonly property real contentHeight: layout.length
        ? layout[layout.length - 1].y + layout[layout.length - 1].height + 1 : 0
    property real scrollX: 0
    property real scrollY: 0

    function clampX(x) {
        return Math.max(0, Math.min(x, contentWidth - laneWidth));
    }
    function clampY(y) {
        return Math.max(0, Math.min(y, contentHeight - bodyHeight));
    }
    function bound() {
        scrollX = clampX(scrollX);
        scrollY = clampY(scrollY);
    }
    onContentWidthChanged: Qt.callLater(bound)
    onContentHeightChanged: Qt.callLater(bound)
    onLaneWidthChanged: Qt.callLater(bound)
    onBodyHeightChanged: Qt.callLater(bound)
    onScrollXChanged: if (!zoomSettle.running) app.prioritize()
    onScrollYChanged: if (!zoomSettle.running) app.prioritize()
    onUnitChanged: if (!zoomSettle.running) app.prioritize()
    onTimedChanged: {
        resizeDraft = null;
        scrollX = 0;
        Qt.callLater(() => {
            show(pane.indexOfSelection());
            app.prioritize();
        });
    }

    // Changing a Repeater's integer model replaces every delegate. Adjust the tail of a model
    // instead so a change of viewport capacity keeps the items in the overlapping slots.
    function resizePool(pool, size) {
        if (pool.count > size)
            pool.remove(size, pool.count - size);
        while (pool.count < size)
            pool.append({});
    }

    function edge(number, spot) {
        return timed ? axisOf(number)?.edges[spot] ?? 0 : spot;
    }

    // First visible candidate. A predecessor may cross the left edge.
    function lowerBound(items, position) {
        let low = 0;
        let high = items.length;
        while (low < high) {
            const mid = Math.floor((low + high) / 2);
            if (items[mid].from < position)
                low = mid + 1;
            else
                high = mid;
        }
        return low;
    }

    function windowOf(number, axis) {
        if (!timed) {
            const first = Math.max(0, Math.floor(scrollX / unit) - 1);
            const end = Math.min(tracks[number].cells.length, first + Math.ceil(laneWidth / unit) + 3);
            return {first, count: Math.max(0, end - first)};
        }
        const items = axis?.drawn ?? [];
        const first = Math.max(0, lowerBound(items, scrollX / unit) - 2);
        const end = Math.min(items.length, lowerBound(items, (scrollX + laneWidth) / unit) + 2);
        return {first, count: end - first};
    }

    function slideInfo(index) {
        const row = pane.rows[index];
        if (!row?.slide)
            return null;
        const number = trackOf(index);
        const timing = planOf(number)?.slides[row.slide.id];
        return timing ? Object.assign({start: (axisOf(number)?.edges[row.number - 1] ?? 0) * 60}, timing) : null;
    }

    function timeText(info) {
        return Logic.clock(info.start) + " · " + (info.status === "hidden" ? "hidden"
            : info.status === "unresolved" ? "unplanned"
            : (info.status === "estimated" ? "≈" : "") + Logic.clock(info.seconds));
    }

    // --- Where the rows are ---------------------------------------------------------------------

    function trackOf(index) {
        let found = -1;
        for (let i = 0; i < tracks.length && tracks[i].head <= index; ++i)
            found = i;
        return found;
    }

    function inView(track) {
        const place = layout[track];
        return !!place && place.y < scrollY + bodyHeight && place.y + place.height > scrollY;
    }

    // The places [from, to) a row takes on its track, null for the header of a track.
    function placeOf(index) {
        const row = pane.rows[index];
        const number = trackOf(index);
        const track = tracks[number];
        if (!row || !track || row.column)
            return null;
        if (row.group) {
            const block = track.blocks.find(item => item.index === index);
            return block ? (timed ? segmentSpan(number, block)
                : {from: block.from, to: Math.max(block.to, block.from + 1)}) : null;
        }
        return {from: edge(number, row.number - 1),
            to: timed ? axisOf(number)?.ends[row.number - 1] ?? 0 : row.number};
    }

    function segmentSpan(number, block) {
        if (!timed)
            return {from: block.from, to: block.to};
        const axis = axisOf(number);
        return axis?.blocks[block.index] ?? {from: axis?.edges[block.from] ?? 0,
            to: axis?.ends[block.to - 1] ?? 0};
    }

    function segmentWidth(number, block) {
        const span = segmentSpan(number, block);
        const width = (span.to - span.from) * unit;
        return timed ? (width || 3) : Math.max(6, width - 1);
    }

    function show(index) {
        const at = trackOf(index);
        const place = layout[at];
        if (!place)
            return;
        if (place.y < scrollY)
            scrollY = clampY(place.y);
        else if (place.y + place.height > scrollY + bodyHeight)
            scrollY = clampY(Math.min(place.y, place.y + place.height - bodyHeight));
        const span = placeOf(index);
        if (!span)
            return;
        const left = span.from * unit;
        const right = span.to * unit;
        if (left < scrollX)
            scrollX = clampX(left);
        else if (right > scrollX + laneWidth)
            scrollX = clampX(Math.min(left, right - laneWidth));
    }

    function position() {
        return {x: scrollX, y: scrollY};
    }
    function restore(at) {
        scrollX = clampX(at?.x ?? 0);
        scrollY = clampY(at?.y ?? 0);
    }

    // The row under a point, -1 between or after the slides.
    function indexAt(x, y) {
        if (x < 0 || x >= width || y < rulerHeight || y >= rulerHeight + bodyHeight)
            return -1;
        const at = y - rulerHeight + scrollY;
        const number = layout.findIndex(place => at >= place.y && at < place.y + place.height);
        if (number < 0)
            return -1;
        const track = tracks[number];
        if (x < headerWidth)
            return track.head;
        const along = x - headerWidth + scrollX;
        const inside = at - layout[number].y;
        const level = Math.floor((inside - pad) / barHeight);
        if (inside < layout[number].slideY - 2) {
            const block = track.blocks.find(item => item.level === level && along >= segmentSpan(number, item).from * unit
                && along < segmentSpan(number, item).from * unit + segmentWidth(number, item));
            if (block)
                return block.index;
        }
        if (!timed)
            return track.cells[Math.floor(along / unit)] ?? -1;
        const items = axisOf(number).drawn;
        const first = lowerBound(items, along / unit);
        let positive = -1;
        for (let i = Math.max(0, first - 2); i < Math.min(items.length, first + 1); ++i) {
            const span = items[i];
            const length = (span.to - span.from) * unit;
            if (along < span.from * unit || along >= span.from * unit + (length || 3))
                continue;
            if (length)
                positive = track.cells[span.spot] ?? -1;
            else if (inside >= layout[number].height - pad - 10)
                return track.cells[span.spot] ?? -1;
        }
        if (positive >= 0)
            return positive;
        return -1;
    }

    // What a drop at this point aims at: a row and how far across it, or null. The header of a track
    // and the room after its last slide are the presentation.
    function aim(x, y) {
        if (x < 0 || x >= width || y < 0 || y > height || !tracks.length)
            return null;
        const at = Math.max(0, y - rulerHeight + scrollY);
        let number = layout.findIndex(place => at < place.y + place.height + 1);
        if (number < 0)
            number = tracks.length - 1;
        const index = x < headerWidth ? -1 : indexAt(x, y);
        if (index < 0 || index === tracks[number].head)
            return {index: tracks[number].head, ratio: 0.5};
        const span = placeOf(index);
        return {index, ratio: (x - headerWidth + scrollX - span.from * unit) / ((span.to - span.from) * unit || 3)};
    }

    function itemAt(index) {
        const number = trackOf(index);
        const track = trackItems.itemAt(number);
        if (!track)
            return null;
        if (index === tracks[number].head)
            return track.header;
        return track.itemOf(index);
    }

    // The queue contains only live delegates. Keep the existing source when the same
    // slide drops below the picture threshold. Qt owns decoded image sharing and eviction.
    readonly property var pendingThumbnails: new Set()
    property var loadingThumbnail: null
    property double thumbnailStarted: 0
    readonly property bool traceThumbnails: Quickshell.env("QWB_THUMB_TRACE") === "1"

    function queueThumbnail(cell) {
        if (cell.needsThumbnail) {
            pendingThumbnails.add(cell);
            if (!zoomSettle.running && !loadingThumbnail)
                thumbnailPump.start();
        } else {
            pendingThumbnails.delete(cell);
        }
    }

    function forgetThumbnail(cell) {
        pendingThumbnails.delete(cell);
        thumbnailStatus(cell, Image.Null);
    }

    function thumbnailStatus(cell, status) {
        if (cell !== loadingThumbnail || status === Image.Loading)
            return;
        loadingThumbnail = null;
        if (traceThumbnails)
            console.info("qwb-thumb result", Date.now(), status, Date.now() - thumbnailStarted,
                pendingThumbnails.size);
        if (!zoomSettle.running && pendingThumbnails.size)
            thumbnailPump.start();
    }

    Timer {
        id: thumbnailPump
        interval: 16
        repeat: true
        onTriggered: {
            if (zoomSettle.running || root.loadingThumbnail || !root.pendingThumbnails.size) {
                stop();
                return;
            }
            let best = null;
            for (const cell of root.pendingThumbnails) {
                if (!best || (cell.thumbnailPriority < best.thumbnailPriority))
                    best = cell;
                if (best.thumbnailPriority === 0)
                    break;
            }
            root.pendingThumbnails.delete(best);
            if (root.traceThumbnails) {
                root.thumbnailStarted = Date.now();
                console.info("qwb-thumb admit", root.thumbnailStarted, root.pendingThumbnails.size);
            }
            root.loadingThumbnail = best;
            best.admittedThumbnail = best.thumbnailFile;
        }
    }

    // QML samples delivery on the GUI thread. Qt's scene graph logging measures the
    // renderer separately, even if a blocked GUI thread delays frameSwapped delivery.
    Timer {
        id: traceBeat
        interval: 16
        repeat: true
        running: root.traceThumbnails && root.visible
        property double previous: 0
        property double frame: 0
        property double wheel: 0
        onRunningChanged: {
            previous = running ? Date.now() : 0;
            frame = wheel = 0;
        }
        onTriggered: {
            const now = Date.now();
            if (previous && now - previous > 33)
                console.info("qwb-thumb gui-gap", now, now - previous);
            previous = now;
        }
    }

    Connections {
        target: traceBeat.running ? root.Window.window : null
        function onFrameSwapped() {
            const now = Date.now();
            const gap = now - traceBeat.frame;
            if (traceBeat.wheel) {
                console.info("qwb-thumb wheel-frame", now, now - traceBeat.wheel, gap);
                traceBeat.wheel = 0;
            } else if (zoomSettle.running && traceBeat.frame && gap > 33) {
                console.info("qwb-thumb frame-gap", now, gap);
            }
            traceBeat.frame = now;
        }
    }

    Timer {
        id: zoomSettle
        interval: 125
        onTriggered: {
            if (root.traceThumbnails)
                console.info("qwb-thumb settle", Date.now(), root.pendingThumbnails.size);
            if (root.pendingThumbnails.size)
                thumbnailPump.start();
            root.app.prioritize();
        }
    }

    function thumbnailRows() {
        return zoomSettle.running ? [] : visibleRows();
    }

    // The slides whose pictures are on screen or about to be; none below the scale that shows them.
    function visibleRows() {
        const result = [];
        const neighbors = [];
        tracks.forEach((track, number) => {
            if (!inView(number))
                return;
            if (!timed && !detailed(number, 0))
                return;
            const axis = timed ? axisOf(number) : null;
            const range = windowOf(number, axis);
            for (let i = range.first; i < range.first + range.count; ++i) {
                const span = axis?.drawn[i];
                const left = (span?.from ?? i) * unit;
                const right = (span?.to ?? i + 1) * unit;
                if (detailed(number, span?.spot ?? i)) {
                    const list = right > scrollX && left < scrollX + laneWidth ? result : neighbors;
                    list.push(track.cells[span?.spot ?? i]);
                }
            }
        });
        return result.concat(neighbors);
    }

    // The slide at the same place on the track above or under, else its last one.
    function neighbour(index, direction) {
        const number = trackOf(index) + direction;
        const other = tracks[number];
        if (!other?.cells.length)
            return -1;
        const from = placeOf(index)?.from ?? 0;
        if (!timed)
            return other.cells[Math.min(from, other.cells.length - 1)] ?? -1;
        const items = axisOf(number).drawn;
        const at = lowerBound(items, from);
        const span = items[at]?.from === from ? items[at] : items[Math.max(0, at - 1)];
        return other.cells[span.spot] ?? -1;
    }

    // --- Scroll and scale -----------------------------------------------------------------------

    function scrollBy(step) {
        const before = scrollY;
        scrollY = clampY(scrollY + step);
        return scrollY !== before;
    }

    function edgeScroll(x, y) {
        const before = [scrollX, scrollY];
        if (x < headerWidth + 40 && x >= headerWidth)
            scrollX = clampX(scrollX - 14);
        else if (x > width - 40)
            scrollX = clampX(scrollX + 14);
        if (y < rulerHeight + 24 && y >= rulerHeight)
            scrollY = clampY(scrollY - 14);
        else if (y > height - 24)
            scrollY = clampY(scrollY + 14);
        return before[0] !== scrollX || before[1] !== scrollY;
    }

    // The scale changes around the selected slide when it is in sight, else around the pointer, else
    // around the middle.
    function zoomTo(value, x) {
        const next = Math.max(minimumUnit, Math.min(maximumUnit, value));
        const span = placeOf(pane.indexOfSelection());
        const selected = span ? headerWidth + ((span.from + span.to) / 2) * unit - scrollX : -1;
        const anchor = selected >= headerWidth && selected <= width ? selected
            : x !== undefined && x >= headerWidth ? x : headerWidth + laneWidth / 2;
        const place = (anchor - headerWidth + scrollX) / unit;
        if (timed)
            app.timelineTimeZoom = next;
        else
            app.timelineZoom = next;
        scrollX = clampX(place * next - (anchor - headerWidth));
    }

    // Keep the density stable for a burst of interactive zoom, using the existing thumbnail settle timer.
    function deferZoom() {
        if (!zoomSettle.running)
            zoomDensityUnit = unit;
        zoomSettle.restart();
    }

    // The longest presentation as a whole.
    function fit() {
        zoomTo((laneWidth - 48) / Math.max(1, longest));
        scrollX = 0;
    }

    function wheel(event) {
        const delta = event.angleDelta.y || event.angleDelta.x;
        if (event.modifiers & Qt.ControlModifier) {
            const started = traceThumbnails ? Date.now() : 0;
            if (traceThumbnails) {
                console.info("qwb-thumb wheel-enter", started, delta, unit, scrollX);
            }
            const next = Math.max(minimumUnit, Math.min(maximumUnit, unit * Math.pow(1.2, delta / 120)));
            if (next === unit) {
                if (zoomSettle.running)
                    zoomSettle.restart();
                if (traceThumbnails) {
                    console.info("qwb-thumb wheel-limit", Date.now());
                }
                return;
            }
            if (!zoomSettle.running) {
                if (traceThumbnails)
                    console.info("qwb-thumb zoom", Date.now(), pendingThumbnails.size);
                app.prioritize();
            }
            if (traceThumbnails && !traceBeat.wheel)
                traceBeat.wheel = started;
            deferZoom();
            zoomTo(next, event.x);
            if (traceThumbnails)
                console.info("qwb-thumb wheel-geometry", Date.now(), Date.now() - started,
                    unit, scrollX, contentWidth, contentHeight);
            return;
        }
        const across = event.pixelDelta.x || event.angleDelta.x * 0.65;
        const down = event.pixelDelta.y || event.angleDelta.y * 0.65;
        // Without tracks to scroll down to, the wheel goes along them.
        if (event.modifiers & Qt.ShiftModifier || contentHeight <= bodyHeight)
            scrollX = clampX(scrollX - (across || down));
        else {
            scrollX = clampX(scrollX - across);
            scrollY = clampY(scrollY - down);
        }
    }

    // --- Drawing --------------------------------------------------------------------------------

    Item {
        id: keys
        anchors.fill: parent
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Escape && durationHandle.heldIndex >= 0) {
                durationHandle.heldIndex = -1;
                root.resizeDraft = null;
                event.accepted = true;
            } else {
                root.pane.handleKey(event);
            }
        }
        Keys.onReleased: event => {
            if (event.key === Qt.Key_Control && root.pane.dragging)
                root.pane.setCopy(false);
        }
    }

    // Places of the source, the title slide being the first.
    Rectangle {
        width: parent.width
        height: root.rulerHeight
        color: Shared.Config.surfaceHeader
    }
    Item {
        id: ruler
        objectName: "ruler"
        x: root.headerWidth
        width: root.laneWidth
        height: root.rulerHeight
        clip: true
        readonly property int step: root.timed ? Logic.timeRulerStep(root.unit) : Logic.rulerStep(root.unit, 36)
        readonly property real pixelsPerStep: step * root.unit / (root.timed ? 60 : 1)
        readonly property int from: Math.floor(root.scrollX / pixelsPerStep)

        Repeater {
            model: Math.ceil(ruler.width / ruler.pixelsPerStep) + 2
            delegate: Item {
                id: mark
                required property int index
                // Marks at 1, then at the multiples of the step: with a step of one, 1 is one of them.
                readonly property real rank: ruler.from + index
                readonly property real number: root.timed ? rank * ruler.step : Math.max(1, rank * ruler.step)
                visible: root.timed ? number / 60 <= root.longest : number <= root.longest && (rank > 0 || ruler.step > 1)
                x: (root.timed ? number / 60 : number - 1) * root.unit - root.scrollX
                height: ruler.height
                Rectangle {
                    width: 1
                    height: 6
                    anchors.bottom: parent.bottom
                    color: Shared.Config.splitter
                }
                Shared.Caption {
                    objectName: "rulerLabel"
                    x: 3
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.timed ? Logic.clock(mark.number) : mark.number
    Shared.Caption {
        visible: !root.timed
        x: 10
        width: root.headerWidth - x
        height: root.rulerHeight
        text: "Source positions"
        color: Shared.Config.textMuted
        font.pixelSize: Shared.Config.popupFontMicro
    }
                    color: Shared.Config.textMuted
                    font.pixelSize: Shared.Config.popupFontMicro
                }
            }
        }
    }

    Item {
        id: body
        y: root.rulerHeight
        width: parent.width
        height: root.bodyHeight
        clip: true

        Repeater {
            id: trackItems
            readonly property int trackCount: root.tracks.length
            onTrackCountChanged: root.resizePool(trackPool, trackCount)
            Component.onCompleted: root.resizePool(trackPool, trackCount)
            model: ListModel { id: trackPool }
            delegate: Item {
                id: track
                objectName: "track"
                required property int index
                readonly property var entry: root.tracks[index]
                    ?? ({doc: "", head: -1, cells: [], blocks: [], loose: []})
                readonly property var place: root.layout[index] ?? ({y: 0, height: 0, slideY: 0, slideHeight: 0})
                readonly property var headRow: root.pane.rows[entry.head] ?? null
                readonly property bool active: entry.doc !== "" && entry.doc === root.app.doc
                readonly property bool near: root.inView(index)
                readonly property alias header: trackHeader
                y: place.y - root.scrollY
                width: body.width
                height: place.height

                // The slides that exist: those in sight, each keeping its cell while it stays there.
                readonly property var plan: root.planOf(index)
                readonly property var axis: root.timed ? root.axisOf(index) : null
                readonly property var range: near && root.tracks[index]
                    ? root.windowOf(index, axis) : ({first: 0, count: 0})
                // Time intervals vary. Round the pool up so a one-cell change at a viewport
                // edge usually reuses the delegates for all slides that stayed on screen.
                readonly property int cellCount: root.timed
                    ? Math.min(axis?.drawn.length ?? 0, Math.ceil(range.count / 8) * 8)
                    : near ? Math.min(entry.cells.length, Math.ceil(root.laneWidth / root.unit) + 3) : 0

                function itemOf(index) {
                    for (const items of [blocks, cells]) {
                        for (let i = 0; i < items.count; ++i) {
                            const item = items.itemAt(i);
                            if (item && item.visible && item.at === index)
                                return item;
                        }
                    }
                    return null;
                }

                Item {
                    x: root.headerWidth
                    width: root.laneWidth
                    height: parent.height
                    clip: true

                    // A presentation with no rendered cells still has an insertion edge.
                    Rectangle {
                        objectName: "insertionLine"
                        visible: root.pane.dragging && root.pane.lineIndex === track.entry.head
                            && !root.pane.dropProblem
                        y: track.place.slideY
                        width: 2
                        height: track.place.slideHeight
                        color: Shared.Config.accent
                    }

                    Item {
                        x: -root.scrollX

                        // Slides in no block.
                        Repeater {
                            model: track.entry.loose.length
                            delegate: Rectangle {
                                required property int index
                                readonly property var run: track.entry.loose[index] ?? ({from: 0, to: 0})
                                objectName: "looseSegment"
                                x: root.edge(track.index, run.from) * root.unit
                                y: root.pad
                                width: root.segmentWidth(track.index, run)
                                height: root.barHeight - 2
                                color: Shared.Config.surfaceControl
                                opacity: 0.6
                            }
                        }

                        Repeater {
                            id: blocks
                            model: track.entry.blocks.length
                            delegate: Item {
                                id: segment
                                objectName: "timelineBlock"
                                required property int index
                                readonly property var block: track.entry.blocks[index]
                                    ?? ({index: -1, level: 0, from: 0, to: 0})
                                readonly property int at: block.index
                                readonly property var row: root.pane.rows[at] ?? null
                                readonly property bool selected: !!row && root.pane.isSelected(row)
                                readonly property alias title: segmentTitle.text
                                readonly property alias durationLabel: segmentDuration
                                x: root.segmentSpan(track.index, block).from * root.unit
                                y: root.pad + block.level * root.barHeight
                                width: root.segmentWidth(track.index, block)
                                height: root.barHeight - 2

                                z: blockInsertion.visible ? 2 : 1
                                readonly property color headerColor: root.blockColor(row)
                                Rectangle {
                                    objectName: "blockBoundary"
                                    visible: segment.width > width && block.from < block.to
                                    y: parent.height
                                    width: 1
                                    height: Math.max(0, track.place.height - segment.y - y - root.pad)
                                    color: Shared.Config.textDim
                                }
                                Rectangle {
                                    objectName: "blockHeaderFill"
                                    anchors.fill: parent
                                    color: !root.pane.dragging && root.pane.hoverIndex === segment.at
                                        ? Qt.lighter(segment.headerColor, 1.12) : segment.headerColor
                                    border.width: segment.selected ? 2 : 0
                                    border.color: Shared.Config.accent
                                }
                                // The title stays in sight while its block is.
                                Item {
                                    id: label
                                    x: Math.max(6, Math.min(root.scrollX - segment.x + 4, segment.width - 80))
                                    width: (segment.width > 90 ? descriptionButton.x : segment.width) - x - 2
                                    height: parent.height
                                    visible: width > 14
                                    clip: true
                                    Shared.Caption {
                                        id: segmentDuration
                                        objectName: "segmentDuration"
                                        readonly property var timing: track.plan?.blocks[segment.row?.id]
                                        visible: root.timed && label.width >= implicitWidth + 3
                                        x: segmentTitle.width + (segmentTitle.width ? 6 : 0)
                                        height: parent.height
                                        text: Logic.clock(timing?.duration
                                            ?? (root.segmentSpan(track.index, segment.block).to
                                                - root.segmentSpan(track.index, segment.block).from) * 60)
                                        color: Shared.Config.timelineBlockInk
                                        font.pixelSize: Shared.Config.popupFontMini
                                    }
                                    Shared.Caption {
                                        id: segmentTitle
                                        height: parent.height
                                        width: Math.max(0, Math.min(implicitWidth, parent.width
                                            - (segmentDuration.visible ? segmentDuration.implicitWidth + 6 : 0)
                                            - (segmentCount.visible ? segmentCount.implicitWidth + 8 : 0)))
                                        text: segment.row?.title ?? ""
                                        font.bold: true
                                        font.pixelSize: Shared.Config.popupFontCaption
                                        color: Shared.Config.timelineBlockInk
                                    }
                                    Shared.Caption {
                                        id: segmentCount
                                        objectName: "segmentCount"
                                        visible: label.width >= implicitWidth + 28
                                            + (segmentDuration.visible ? segmentDuration.implicitWidth + 6 : 0)
                                        x: (segmentDuration.visible ? segmentDuration.x + segmentDuration.width
                                            : segmentTitle.width) + 8
                                        height: parent.height
                                        text: Logic.blockCount(segment.row?.node, root.app.renderNumbering(segment.row?.doc))
                                        color: Shared.Config.timelineBlockInk
                                        font.pixelSize: Shared.Config.popupFontMini
                                    }
                                    Shared.Caption {
                                        objectName: "segmentAbout"
                                        x: segmentCount.x + segmentCount.width + 10
                                        width: Math.max(0, parent.width - x)
                                        visible: segmentCount.visible && width > 60
                                        height: parent.height
                                        text: (segment.row?.node?.description ?? "").replace(/\s*\n\s*/g, " ")
                                        color: Shared.Config.timelineBlockInk
                                        font.pixelSize: Shared.Config.popupFontMini
                                    }
                                }
                                Shared.Caption {
                                    id: descriptionButton
                                    objectName: "editDescription"
                                    visible: segment.width > 90
                                    // At the end of what is in sight of it.
                                    x: Math.min(segment.width, root.scrollX + root.laneWidth - segment.x) - 18
                                    height: parent.height
                                    text: "󰦨"
                                    color: Shared.Config.timelineBlockInk
                                }
                                DragSourceVeil {
                                    visible: root.pane.dragVeil(segment.row, !!segment.row && root.pane.covered[segment.row.id] === true)
                                }

                                Rectangle {
                                    id: blockInsertion
                                    objectName: "insertionLine"
                                    visible: root.pane.dragging && root.pane.lineIndex === segment.at
                                        && !root.pane.dropProblem
                                    x: root.pane.lineBelow ? parent.width - width : 0
                                    width: 2
                                    height: track.place.height - segment.y - root.pad
                                    color: Shared.Config.accent
                                }
                            }
                        }

                        Repeater {
                            id: cells
                            readonly property int capacity: track.cellCount
                            onCapacityChanged: root.resizePool(cellPool, capacity)
                            Component.onCompleted: root.resizePool(cellPool, capacity)
                            model: ListModel { id: cellPool }
                            delegate: SlideCell {
                                id: cell
                                required property int index
                                readonly property int capacity: Math.max(1, track.cellCount)
                                readonly property int slot: track.range.first
                                    + ((index - track.range.first) % capacity + capacity) % capacity
                                readonly property bool inRange: slot < track.range.first + track.range.count
                                readonly property var span: root.timed && inRange ? track.axis?.drawn[slot] : null
                                readonly property real from: root.timed ? span?.from ?? 0 : slot
                                readonly property real length: root.timed
                                    ? ((span?.to ?? 0) - from) * root.unit : root.unit
                                objectName: "timelineCell"
                                pane: root.pane
                                at: inRange ? track.entry.cells[span?.spot ?? slot] ?? -1 : -1
                                visible: !!row
                                pictured: root.detailed(track.index, span?.spot ?? slot)
                                onScreen: track.near
                                thumbnailScheduler: root
                                readonly property int thumbnailPriority: selected ? 0
                                    : x + width > root.scrollX && x < root.scrollX + root.laneWidth ? 1 : 2
                                ground: !pictured && row?.within
                                    ? Qt.tint(Shared.Config.surfaceRaised, Qt.alpha(root.blockColor(row), 0.22))
                                    : Shared.Config.surfaceRaised
                                border.color: selected ? Shared.Config.accent : covered ? Shared.Config.accentHover
                                    : Shared.Config.textMuted
                                x: (inRange ? from : 0) * root.unit
                                y: track.place.slideY + (root.timed && !length ? track.place.slideHeight - height : 0)
                                // Keep the marker above the adjacent cell when drawing after this one.
                                z: slideInsertion.visible ? 2 : root.timed && !length ? 1 : 0
                                width: root.timed ? (length || 3) : length
                                height: root.timed && !length ? 10 : track.place.slideHeight
                                border.width: length < 8 ? 0 : selected || covered ? 2
                                    : !root.pane.dragging && root.pane.hoverIndex === at ? 1 : 0

                                Rectangle {
                                    objectName: "slideSeparator"
                                    visible: cell.length >= 8 && cell.border.width === 0
                                    x: parent.width - width
                                    width: 1
                                    height: parent.height
                                    color: Shared.Config.surfaceHover
                                }
                                // The title slide of a section.
                                Rectangle {
                                    objectName: "sectionMark"
                                    visible: cell.row?.kind === "section"
                                    width: Math.min(parent.width, 3)
                                    height: parent.height
                                    color: Shared.Config.textPrimary
                                }
                                // Its place in the source, where there is room to read it.
                                Rectangle {
                                    visible: cell.length >= Math.max(22, placeLabel.implicitWidth + 8) && !!cell.row
                                    x: 2
                                    y: parent.height - height - 2
                                    width: placeLabel.implicitWidth + 6
                                    height: placeLabel.implicitHeight
                                    color: cell.pictured ? Qt.alpha(Shared.Config.surface, 0.85) : "transparent"
                                    Shared.Caption {
                                        id: placeLabel
                                        objectName: "slidePlace"
                                        x: 3
                                        text: Logic.slideNumber(cell.row, root.app.renderNumbering(cell.row?.doc))
                                        font.pixelSize: Shared.Config.popupFontMicro
                                    }
                                }
                                Rectangle {
                                    id: slideInsertion
                                    objectName: "insertionLine"
                                    visible: root.pane.dragging && root.pane.lineIndex === cell.at
                                        && !root.pane.dropProblem && !!cell.row
                                    x: root.pane.lineBelow ? parent.width : -2
                                    width: 2
                                    height: parent.height
                                    color: Shared.Config.accent
                                }
                            }
                        }
                    }
                }

                // Fixed while the track scrolls: it stands for the document.
                Rectangle {
                    id: trackHeader
                    objectName: "trackHeader"
                    readonly property bool selected: !!track.headRow && root.pane.isSelected(track.headRow)
                    readonly property alias title: trackTitle.text
                    readonly property alias count: trackCount.text
                    width: root.headerWidth - 1
                    height: parent.height
                    color: selected ? Shared.Config.accentSurface
                        : !root.pane.dragging && root.pane.hoverIndex === track.entry.head ? Shared.Config.surfaceHover
                        : Shared.Config.surfaceHeader

                    Rectangle {
                        objectName: "activeTrack"
                        visible: track.active
                        width: 3
                        height: parent.height
                        color: Shared.Config.accent
                    }
                    Shared.Caption {
                        id: trackTitle
                        x: 10
                        y: 6
                        width: parent.width - x - 8
                        // Without the name of the project, which the toolbar shows.
                        text: root.app.shortNames[track.entry.doc] ?? ""
                        font.bold: true
                        color: track.active ? Shared.Config.accent : Shared.Config.textPrimary
                    }
                    Shared.Caption {
                        id: trackCount
                        objectName: "trackCount"
                        x: 10
                        y: 24
                        width: parent.width - x - 8
                        text: Logic.presentationCount(track.headRow, root.app.renderNumbering(track.entry.doc))
                            + (track.headRow?.summary ? " · " + track.headRow.summary : "")
                        color: Shared.Config.textMuted
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                    Shared.Caption {
                        objectName: "trackPlan"
                        x: 10
                        y: 40
                        width: parent.width - x - 8
                        text: root.planText(track.plan)
                        color: Shared.Config.textMuted
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                    Shared.Caption {
                        objectName: "trackBudget"
                        x: 10
                        y: 54
                        width: parent.width - x - 8
                        text: root.budgetText(track.plan)
                        color: track.plan?.issues.length ? Shared.Config.accent : Shared.Config.textMuted
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                    Shared.Caption {
                        objectName: "selectedSlideTime"
                        x: 10
                        y: 68
                        width: parent.width - x - 8
                        readonly property var info: root.trackOf(root.selectedIndex) === track.index
                            ? root.slideInfo(root.selectedIndex) : null
                        text: info && (root.timed || track.plan?.configured) ? root.timeText(info) : ""
                        color: Shared.Config.textPrimary
                        font.pixelSize: Shared.Config.popupFontMini
                    }
                }
                Rectangle {
                    x: root.headerWidth - 1
                    width: 1
                    height: parent.height
                    color: Shared.Config.splitter
                }
                Rectangle {
                    y: parent.height
                    width: parent.width
                    height: 1
                    color: Shared.Config.border
                }
            }
        }
    }

    RowPointer {
        id: pointer
        anchors.fill: parent
        anchors.topMargin: root.rulerHeight
        pane: root.pane
        keyboard: keys
        itemOf: index => root.itemAt(index)
        indexOf: (x, y) => root.indexAt(x, y + root.rulerHeight)
        control: (row, x, y) => {
            const item = row.group ? root.itemAt(indexOf(x, y)) : null;
            // The button of the description, at the end of the segment in sight.
            if (!item || item.width <= 90)
                return false;
            const local = pointer.mapToItem(item, x, y).x;
            const end = Math.min(item.width, root.scrollX + root.laneWidth - item.x);
            if (local < end - 20 || local > end)
                return false;
            root.app.describeBlock(row.doc, row.id);
            return true;
        }
        activate: (row, x, y) => {
            if (!row.group)
                return false;
            const duration = root.itemAt(indexOf(x, y))?.durationLabel;
            const local = duration ? pointer.mapToItem(duration, x, y) : null;
            if (duration?.visible && local.x >= 0 && local.x < duration.width
                    && local.y >= 0 && local.y < duration.height)
                root.app.editDuration(row.doc, row.id);
            else
                root.app.describeBlock(row.doc, row.id);
            return true;
        }
        onWheel: wheel => {
            if (wheel.modifiers & Qt.ControlModifier)
                wheel.accepted = false;
            else
                root.wheel(wheel);
        }
    }

    HoverHandler {
        id: durationHover
        blocking: false
    }

    MouseArea {
        id: durationHandle
        objectName: "durationHandle"
        z: 2
        property int heldIndex: -1
        property real originX
        property real initialSeconds
        property real pixelsPerMinute
        property string revision
        property string path
        property var generation
        property string nodeId
        property real minimumSeconds
        readonly property int boundary: durationHover.hovered
            ? root.blockBoundaryAt(durationHover.point.position.x, durationHover.point.position.y) : -1
        readonly property int hoveredSlide: durationHover.hovered
            ? root.indexAt(durationHover.point.position.x, durationHover.point.position.y) : -1
        readonly property int candidate: boundary >= 0 ? boundary
            : root.canResizeSlide(hoveredSlide) ? hoveredSlide
            : root.canResizeSlide(root.selectedIndex) ? root.selectedIndex : -1
        readonly property int at: pressed && heldIndex >= 0 ? heldIndex : candidate
        readonly property int track: root.trackOf(at)
        readonly property bool block: !!root.pane.rows[at]?.group
        readonly property var span: root.timed && at >= 0 ? root.placeOf(at) : null
        readonly property var place: span ? root.layout[track] : null
        readonly property real resizeTop: block
            ? root.pad + (root.tracks[track]?.blocks.find(item => item.index === at)?.level ?? 0) * root.barHeight
            : place?.slideY ?? 0
        readonly property real cellY: place ? root.rulerHeight + place.y - root.scrollY + resizeTop : 0
        readonly property real edgeX: span ? root.headerWidth + (block
            ? span.from * root.unit + ((span.to - span.from) * root.unit || 3)
            : span.to * root.unit) - root.scrollX : 0
        x: block ? Math.max(root.headerWidth, edgeX - root.boundaryHit) : edgeX - width
        y: Math.max(root.rulerHeight, cellY)
        width: !span ? 0 : block ? root.boundaryHit * 2 : Math.min(9, (span.to - span.from) * root.unit * 0.4)
        height: place ? Math.max(0, Math.min(root.rulerHeight + root.bodyHeight,
            cellY + place.slideY + place.slideHeight - resizeTop) - y) : 0
        visible: root.timed && (pressed || (!!span && x >= root.headerWidth && edgeX <= root.width
            && height > 0 && !root.pane.dragging))
        cursorShape: Qt.SizeHorCursor
        preventStealing: true

        Rectangle {
            x: durationHandle.block ? Math.max(0, durationHandle.edgeX - parent.x - width / 2) : parent.width - width
            width: Math.min(3, parent.width)
            height: parent.height
            color: Shared.Config.accent
        }
        Shared.StatusTooltip {
            delay: 0
            visible: durationHandle.pressed && !!root.resizeDraft
            text: root.resizeDraft ? Logic.clock(root.resizeDraft.seconds) : ""
        }

        onPressed: mouse => {
            const row = root.pane.rows[candidate];
            if (!row || (!row.group && !root.canResizeSlide(candidate))) {
                mouse.accepted = false;
                return;
            }
            keys.forceActiveFocus();
            heldIndex = candidate;
            originX = mapToItem(root, mouse.x, mouse.y).x;
            initialSeconds = row.group ? (span.to - span.from) * 60 : root.slideInfo(heldIndex)?.seconds ?? 0;
            minimumSeconds = row.group ? Math.max(1, Math.ceil(root.plans[track].blocks[row.id].fixed)) : 1;
            pixelsPerMinute = root.unit;
            path = row.doc;
            nodeId = row.id;
            revision = root.pane.backend.trees[path]?.rev ?? "";
            generation = root.pane.backend.course?.generation;
        }
        onPositionChanged: mouse => {
            if (!pressed || heldIndex < 0 || generation !== root.pane.backend.course?.generation)
                return;
            const delta = mapToItem(root, mouse.x, mouse.y).x - originX;
            if (!root.resizeDraft && Math.abs(delta) < 3)
                return;
            const seconds = Math.max(minimumSeconds, Math.round(initialSeconds + delta * 60 / pixelsPerMinute));
            if (seconds !== (root.resizeDraft?.seconds ?? initialSeconds))
                root.resizeDraft = {doc: path, id: nodeId, seconds};
        }
        onReleased: {
            const draft = root.resizeDraft;
            root.resizeDraft = null;
            heldIndex = -1;
            if (draft && generation === root.pane.backend.course?.generation && draft.seconds !== Math.round(initialSeconds))
                root.app.operate("duration", {doc: path, ids: [nodeId], target: nodeId,
                    value: Logic.clock(draft.seconds), rev: revision});
        }
        onCanceled: {
            root.resizeDraft = null;
            heldIndex = -1;
        }
    }

    // What the pointer is on, told in full.
    Item {
        id: hotspot
        objectName: "timelineHintAnchor"
        readonly property var row: pointer.containsMouse ? root.pane.rows[root.pane.hoverIndex] ?? null : null
        x: pointer.mouseX
        y: pointer.mouseY + root.rulerHeight + 8
        width: 1
        height: 1
        Shared.StatusTooltip {
            visible: !!hotspot.row && durationHandle.boundary < 0 && !durationHandle.pressed
                && !root.pane.dragging && text !== ""
            text: {
                const row = hotspot.row;
                if (!row)
                    return "";
                if (row.column) {
                    const plan = root.planOf(root.trackOf(root.pane.hoverIndex));
                    return [root.app.documentPath(row.doc), root.planText(plan), root.budgetText(plan),
                        ...(plan?.issues ?? [])].filter(Boolean).join("\n");
                }
                if (row.group)
                    return [row.title + " · " + Logic.blockCount(row.node, root.app.renderNumbering(row.doc)), row.node.description]
                        .filter(line => line).join("\n");
                const info = root.slideInfo(root.pane.hoverIndex);
                return Logic.slideNumber(row, root.app.renderNumbering(row.doc)) + " · " + row.title
                    + (root.timed && info ? "\n" + root.timeText(info) : "");
            }
        }
    }

    ScrollBar {
        id: along
        objectName: "timelineHorizontalBar"
        orientation: Qt.Horizontal
        x: root.headerWidth
        y: parent.height - height
        width: root.laneWidth
        policy: root.contentWidth > root.laneWidth ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        size: Math.min(1, root.laneWidth / root.contentWidth)
        onPositionChanged: if (pressed) root.scrollX = root.clampX(position * root.contentWidth)
        Binding on position {
            when: !along.pressed
            value: root.scrollX / root.contentWidth
        }
    }
    ScrollBar {
        id: downward
        orientation: Qt.Vertical
        x: parent.width - width
        y: root.rulerHeight
        height: root.bodyHeight
        policy: root.contentHeight > root.bodyHeight ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
        size: Math.min(1, root.bodyHeight / Math.max(1, root.contentHeight))
        onPositionChanged: if (pressed) root.scrollY = root.clampY(position * root.contentHeight)
        Binding on position {
            when: !downward.pressed
            value: root.scrollY / Math.max(1, root.contentHeight)
        }
    }

    // Own Ctrl+wheel across the ruler, tracks, handles and scrollbars.
    MouseArea {
        anchors.fill: parent
        z: 3
        acceptedButtons: Qt.NoButton
        onWheel: wheel => {
            wheel.accepted = !!(wheel.modifiers & Qt.ControlModifier);
            if (wheel.accepted)
                root.wheel(wheel);
        }
    }
}
