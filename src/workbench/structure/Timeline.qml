pragma ComponentBehavior: Bound

import QtQuick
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
    readonly property int barHeight: 20
    readonly property int pad: 4
    readonly property real minimumUnit: 3
    readonly property real maximumUnit: 240
    readonly property real pictureUnit: 48     // the width from which a slide shows its picture

    readonly property real unit: Math.max(minimumUnit, Math.min(maximumUnit, app.timelineZoom))
    readonly property bool pictured: unit >= pictureUnit
    readonly property var tracks: Logic.tracks(pane.rows)
    readonly property int longest: tracks.reduce((most, track) => Math.max(most, track.cells.length), 0)

    readonly property real laneWidth: Math.max(1, width - headerWidth)
    readonly property real bodyHeight: Math.max(1, height - rulerHeight)
    // Room past the longest track, where a drop appends.
    readonly property real contentWidth: longest * unit + 48
    readonly property var layout: {
        const result = [];
        let y = 0;
        for (const track of tracks) {
            const ratio = pane.ratios[track.doc] ?? 16 / 9;
            const bars = Math.max(1, track.levels) * barHeight;
            const slide = pictured ? Math.round((unit - 2) / ratio) + 2 : 22;
            const height = Math.max(52, pad + bars + 2 + slide + pad);
            result.push({y, height, slideY: pad + bars + 2, slideHeight: slide});
            y += height + 1;
        }
        return result;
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
    onScrollXChanged: app.prioritize()
    onScrollYChanged: app.prioritize()
    onUnitChanged: app.prioritize()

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
        const track = tracks[trackOf(index)];
        if (!row || !track || row.column)
            return null;
        if (row.group) {
            const block = track.blocks.find(item => item.index === index);
            return block ? {from: block.from, to: Math.max(block.to, block.from + 1)} : null;
        }
        return {from: row.number - 1, to: row.number};
    }

    function segmentWidth(block) {
        return Math.max(6, (block.to - block.from) * unit - 1);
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
        if (x < 0 || x >= width || y < rulerHeight || y >= height)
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
            const block = track.blocks.find(item => item.level === level && along >= item.from * unit
                && along < item.from * unit + segmentWidth(item));
            if (block)
                return block.index;
        }
        return track.cells[Math.floor(along / unit)] ?? -1;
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
        return {index, ratio: (x - headerWidth + scrollX - span.from * unit) / ((span.to - span.from) * unit)};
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

    // The slides whose pictures are on screen or about to be; none below the scale that shows them.
    function visibleRows() {
        if (!pictured)
            return [];
        const result = [];
        const from = Math.max(0, Math.floor(scrollX / unit) - 1);
        const to = Math.ceil((scrollX + laneWidth) / unit) + 1;
        tracks.forEach((track, number) => {
            if (inView(number))
                result.push(...track.cells.slice(from, to).filter(index => index !== undefined));
        });
        return result;
    }

    // The slide at the same place on the track above or under, else its last one.
    function neighbour(index, direction) {
        const number = trackOf(index);
        const other = tracks[number + direction];
        if (!other || !other.cells.length)
            return -1;
        return other.cells[Math.min(placeOf(index)?.from ?? 0, other.cells.length - 1)] ?? -1;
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
        const selected = span ? headerWidth + (span.from + 0.5) * unit - scrollX : -1;
        const anchor = selected >= headerWidth && selected <= width ? selected
            : x !== undefined && x >= headerWidth ? x : headerWidth + laneWidth / 2;
        const place = (anchor - headerWidth + scrollX) / unit;
        app.timelineZoom = next;
        scrollX = clampX(place * next - (anchor - headerWidth));
    }

    // The longest presentation as a whole.
    function fit() {
        app.timelineZoom = Math.max(minimumUnit, Math.min(maximumUnit, (laneWidth - 48) / Math.max(1, longest)));
        scrollX = 0;
    }

    function wheel(event) {
        const delta = event.angleDelta.y || event.angleDelta.x;
        if (event.modifiers & Qt.ControlModifier) {
            zoomTo(unit * Math.pow(1.2, delta / 120), event.x);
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

    function tint(row) {
        return row?.tint === undefined ? Shared.Config.textMuted : pane.tints[row.tint % pane.tints.length];
    }

    Item {
        id: keys
        anchors.fill: parent
        Keys.onPressed: event => root.pane.handleKey(event)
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
        readonly property int step: Logic.rulerStep(root.unit, 36)
        readonly property int from: Math.floor(root.scrollX / root.unit / step)

        Repeater {
            model: Math.ceil(ruler.width / (ruler.step * root.unit)) + 2
            delegate: Item {
                id: mark
                required property int index
                // Marks at 1, then at the multiples of the step: with a step of one, 1 is one of them.
                readonly property int rank: ruler.from + index
                readonly property int number: Math.max(1, rank * ruler.step)
                visible: number <= root.longest && (rank > 0 || ruler.step > 1)
                x: (number - 1) * root.unit - root.scrollX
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
                    text: mark.number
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
            // A count, so that the tracks outlive a rebuild of the rows.
            model: root.tracks.length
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
                readonly property int firstPlace: Math.max(0, Math.floor(root.scrollX / root.unit) - 1)
                readonly property int cellCount: near
                    ? Math.min(entry.cells.length, Math.ceil(root.laneWidth / root.unit) + 3) : 0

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

                    Item {
                        x: -root.scrollX

                        // Slides in no block.
                        Repeater {
                            model: track.entry.loose.length
                            delegate: Rectangle {
                                required property int index
                                readonly property var run: track.entry.loose[index] ?? ({from: 0, to: 0})
                                objectName: "looseSegment"
                                x: run.from * root.unit
                                y: root.pad
                                width: Math.max(1, (run.to - run.from) * root.unit - 1)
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
                                readonly property bool target: root.pane.dragging && root.pane.dropIndex === at
                                    && !root.pane.dropProblem
                                x: block.from * root.unit
                                y: root.pad + block.level * root.barHeight
                                width: root.segmentWidth(block)
                                height: root.barHeight - 2

                                // Down to the slides it holds, under them.
                                Rectangle {
                                    y: parent.height
                                    width: parent.width
                                    height: track.place.height - segment.y - segment.height - root.pad + 2
                                    color: Qt.alpha(root.tint(segment.row), 0.14)
                                }
                                Rectangle {
                                    anchors.fill: parent
                                    color: segment.selected ? Shared.Config.accentSurface
                                        : segment.target ? Shared.Config.buttonHover
                                        : Qt.alpha(root.tint(segment.row),
                                            root.pane.hoverIndex === segment.at ? 0.5 : 0.32)
                                }
                                Rectangle {
                                    width: Math.min(3, parent.width)
                                    height: parent.height
                                    color: root.tint(segment.row)
                                }
                                // The title stays in sight while its block is.
                                Item {
                                    id: label
                                    x: Math.max(6, Math.min(root.scrollX - segment.x + 4, segment.width - 80))
                                    width: segment.width - x - 2
                                    height: parent.height
                                    visible: width > 14
                                    clip: true
                                    Shared.Caption {
                                        id: segmentTitle
                                        height: parent.height
                                        width: Math.min(implicitWidth, parent.width
                                            - (segmentCount.visible ? segmentCount.implicitWidth + 8 : 0))
                                        text: segment.row?.title ?? ""
                                        font.bold: true
                                        font.pixelSize: Shared.Config.popupFontCaption
                                        color: Shared.Config.structureBlock
                                    }
                                    Shared.Caption {
                                        id: segmentCount
                                        objectName: "segmentCount"
                                        visible: label.width > 60
                                        x: segmentTitle.width + 8
                                        height: parent.height
                                        text: segment.row?.count === undefined ? "" : segment.row.hidden
                                            ? segment.row.count + " · " + segment.row.hidden + " hidden" : segment.row.count
                                        color: Shared.Config.textSecondary
                                        font.pixelSize: Shared.Config.popupFontMini
                                    }
                                    Shared.Caption {
                                        objectName: "segmentAbout"
                                        x: segmentCount.x + segmentCount.width + 10
                                        width: Math.max(0, parent.width - x - 22)
                                        visible: width > 60
                                        height: parent.height
                                        text: (segment.row?.node?.description ?? "").replace(/\s*\n\s*/g, " ")
                                        color: Shared.Config.textSecondary
                                        font.pixelSize: Shared.Config.popupFontMini
                                    }
                                }
                                Shared.Caption {
                                    objectName: "editDescription"
                                    visible: segment.width > 90
                                    // At the end of what is in sight of it.
                                    x: Math.min(segment.width, root.scrollX + root.laneWidth - segment.x) - 18
                                    height: parent.height
                                    text: "󰦨"
                                    color: segment.row?.node?.description ? Shared.Config.textPrimary
                                        : Shared.Config.textDim
                                }
                                Rectangle {
                                    objectName: "insertionLine"
                                    visible: root.pane.dragging && root.pane.lineIndex === segment.at
                                        && !root.pane.dropProblem && root.pane.dropWhere !== "inside"
                                    x: root.pane.lineBelow ? parent.width - width : 0
                                    width: 2
                                    height: track.place.height - segment.y - root.pad
                                    color: Shared.Config.accent
                                }
                            }
                        }

                        Repeater {
                            id: cells
                            model: track.cellCount
                            delegate: SlideCell {
                                id: cell
                                required property int index
                                // The slot shows the place in sight that is `index` modulo the count.
                                readonly property int spot: track.firstPlace
                                    + ((index - track.firstPlace) % track.cellCount + track.cellCount)
                                        % track.cellCount
                                objectName: "timelineCell"
                                pane: root.pane
                                at: track.entry.cells[spot] ?? -1
                                visible: !!row
                                pictured: root.pictured
                                onScreen: track.near
                                ground: pictured ? Shared.Config.surfaceRaised
                                    : row?.within !== "" ? Qt.alpha(root.tint(row), 0.4)
                                    : Shared.Config.surfaceControl
                                x: spot * root.unit
                                y: track.place.slideY
                                width: Math.max(1, root.unit - (root.unit >= 8 ? 2 : 1))
                                height: track.place.slideHeight
                                border.width: selected || covered ? 2 : root.unit >= 8 ? 1 : 0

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
                                    visible: root.unit >= 22 && !!cell.row
                                    x: 2
                                    y: parent.height - height - 2
                                    width: placeLabel.implicitWidth + 6
                                    height: placeLabel.implicitHeight
                                    color: root.pictured ? Qt.alpha(Shared.Config.surface, 0.85) : "transparent"
                                    Shared.Caption {
                                        id: placeLabel
                                        objectName: "slidePlace"
                                        x: 3
                                        text: (cell.row?.number ?? "") + (cell.row?.node?.quiz ? " ?" : "")
                                        font.pixelSize: Shared.Config.popupFontMicro
                                    }
                                }
                                Rectangle {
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
                        : root.pane.dragging && root.pane.dropIndex === track.entry.head && !root.pane.dropProblem
                            ? Shared.Config.buttonHover
                        : root.pane.hoverIndex === track.entry.head ? Shared.Config.surfaceHover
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
                        text: track.headRow?.slides === null || track.headRow?.slides === undefined ? ""
                            : Logic.slidesText(track.headRow.slides, track.headRow.hiddenSlides)
                                + (track.headRow.summary ? " · " + track.headRow.summary : "")
                        color: Shared.Config.textMuted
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
            root.app.describeBlock(row.doc, row.id);
            return true;
        }
        onWheel: wheel => root.wheel(wheel)
    }

    // What the pointer is on, told in full.
    Item {
        id: hotspot
        readonly property var row: pointer.containsMouse ? root.pane.rows[root.pane.hoverIndex] ?? null : null
        x: pointer.mouseX
        y: pointer.mouseY + root.rulerHeight + 8
        width: 1
        height: 1
        Shared.StatusTooltip {
            visible: !!hotspot.row && !root.pane.dragging && text !== ""
            text: {
                const row = hotspot.row;
                if (!row)
                    return "";
                if (row.column)
                    return root.app.documentPath(row.doc);
                if (row.group)
                    return [row.title + " · " + Logic.slidesText(row.count, row.hidden), row.node.description]
                        .filter(line => line).join("\n");
                return row.number + " · " + row.title + (row.node?.hidden ? " (hidden)" : "");
            }
        }
    }

    ScrollBar {
        id: along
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
}
