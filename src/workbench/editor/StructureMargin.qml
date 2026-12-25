pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Shapes
import "../../ui" as Shared

// The structures of the source as brackets in the margin, over the line numbers and a few lanes.
// Pointing at one tints its lines and names it after its first line, where nothing is hidden; a click
// on the guide or the name selects or deselects it, a right click lists what to do with it. A guide
// that can fold starts from a triangle on its first line, pointing down when open and right when
// folded; the triangle folds, the line under it selects. Folded, the triangle stands alone and the
// count of hidden lines after the header selects in place of the guide.
// Paragraphs only show under the pointer. The text itself is left to the editor.
Item {
    id: root

    required property var editor        // the EditorPane
    required property var view          // its Flickable
    required property var field         // its TextEdit
    required property real lanesX       // where the lanes start, after the line numbers
    property var boxes: []              // {first, last, kind, label, node, top, bottom, lane, endX, endY, endHeight}
    property var hovered: null
    // What has a delegate: the guides of the lines on screen and of a screen around them.
    readonly property var drawn: {
        const top = view.contentY - view.height;
        const bottom = view.contentY + 2 * view.height;
        return boxes.filter(box => !box.away && box.bottom > top && box.top < bottom
            && (box.kind !== "paragraph" || box === hovered
                || painted?.first === box.first && painted?.last === box.last));
    }
    readonly property int laneWidth: 6
    readonly property int lanes: 5
    readonly property var painted: editor.structureBox

    width: lanesX + lanes * laneWidth

    function colour(kind) {
        return ({block: Shared.Config.structureBlock, slide: Shared.Config.syntaxTitle,
            section: Shared.Config.syntaxTitle, div: Shared.Config.syntaxAttribute,
            code: Shared.Config.syntaxKeyword, comment: Shared.Config.syntaxComment,
            front: Shared.Config.syntaxPunctuation})[kind] ?? Shared.Config.textMuted;
    }

    // Positions in the text of the TextEdit; they only move when the text or its width does.
    function update() {
        const starts = editor.lineStarts;
        const first = editor.startLine;
        // The slide, block or section shown as a whole needs no bracket: it is the panel itself.
        const lines = field.text.split("\n");
        // Lanes: the structures that hold each one. Outer ones come first, so only the open ones count.
        let open = [];
        const depth = new Map();
        const top = first + lines.findIndex(line => line.trim() !== "");
        let last = lines.length - 1;
        while (last > 0 && lines[last].trim() === "")
            last--;
        const list = editor.structures.filter(item => item.first >= first && item.last - first < starts.length
            && !((item.node !== "" || item.kind === "front") && item.first <= top && item.last >= first + last));
        for (const item of list.slice().sort((a, b) => a.first - b.first || b.last - a.last)) {
            open = open.filter(outer => outer.last >= item.first);
            depth.set(item, open.filter(outer => outer.last >= item.last).length);
            if (item.kind !== "paragraph")
                open.push(item);
        }
        const folding = editor.folding;
        const rect = offset => field.positionToRectangle(folding.shown(offset));
        boxes = list.map(item => {
            const head = rect(starts[item.first - first]);
            const after = item.first - first + 1;
            const end = rect(after < starts.length ? starts[after] - 1 : field.length);
            const next = item.last - first + 1;
            // A slide goes on over the room to write after it.
            const tail = item.kind === "slide" || item.kind === "section"
                ? rect(starts[editor.roomEnd(item.last) - first])
                : rect(next < starts.length ? starts[next] - 1 : field.length);
            return Object.assign({top: head.y, bottom: tail.y + tail.height, endX: end.x, endY: end.y,
                endHeight: end.height, headHeight: head.height, away: folding.hides(item.first - first),
                foldable: folding.foldable(item), folded: !!folding.folded(item),
                lane: Math.min(lanes - 1, depth.get(item))}, item);
        });
        hovered = null;
    }

    // Where the guide of a lane stands, and its triangle with it.
    function guideX(box) {
        return lanesX + box.lane * laneWidth + 1;
    }

    // The structure whose triangle is at that point. The zone is wider than what is drawn: the first
    // line, from just before the guide to past it, where no other guide runs. Those of the structures
    // around it, to the left, keep their click.
    function arrowAt(x, y) {
        const line = y + view.contentY;
        return boxes.find(box => box.foldable && !box.away && line >= box.top
            && line < box.top + box.headHeight
            && x >= guideX(box) - 3 && x < guideX(box) + 8) ?? null;
    }

    // Under the pointer: a triangle, the guide of the lane, else the paragraph, else the innermost
    // structure.
    function at(x, y) {
        const arrow = arrowAt(x, y);
        if (arrow)
            return arrow;
        const line = y + view.contentY;
        const here = boxes.filter(box => !box.away && box.top <= line && line < box.bottom)
            .sort((a, b) => (a.last - a.first) - (b.last - b.first));
        const lane = Math.floor((x - lanesX) / laneWidth);
        return (x >= lanesX ? here.find(box => box.kind !== "paragraph" && box.lane === lane) : null)
            ?? here.find(box => box.kind === "paragraph") ?? here[0] ?? null;
    }

    // The folded structure whose header starts at an offset, for what stands for its lines.
    function foldedAt(offset) {
        return boxes.find(box => box.folded && editor.lineStarts[box.first - editor.startLine] === offset) ?? null;
    }

    // Pointed at from outside the margin, and left.
    function point(box) {
        leave.stop();
        hovered = box;
    }

    function release() {
        leave.restart();
    }

    // Going along the first line towards the name keeps it there.
    function travel(y) {
        if (!hovered)
            return;
        const line = y + view.contentY;
        if (line >= hovered.endY - 4 && line < hovered.endY + hovered.endHeight + 4)
            leave.stop();
        else if (!leave.running)
            leave.start();
    }

    // A click selects the structure, a second one leaves it. A right click keeps it selected for
    // the menu to act on.
    function act(box, button, item, x, y) {
        if (!box)
            return;
        if (button === Qt.LeftButton && editor.isSelectedStructure(box)) {
            editor.forgetSelection();
            return;
        }
        editor.selectStructure(box);
        if (button === Qt.RightButton)
            menu.openAt(item, x, y);
    }

    // Guides scrolled out of the editor stay out of the header.
    Item {
        anchors.fill: parent
        clip: true

        Repeater {
            // A count: scrolling hands the same delegates other structures.
            model: root.drawn.length
            delegate: Item {
                id: guide
                required property int index
                readonly property var modelData: root.drawn[index]
                    ?? ({first: -1, last: -1, kind: "paragraph", top: 0, bottom: 0, lane: 0, away: true,
                        foldable: false, folded: false})
                readonly property bool current: root.hovered === modelData
                    || root.painted?.first === modelData.first && root.painted?.last === modelData.last
                // The line is thicker on the structure selected or pointed at. It starts a few pixels
                // under the triangle.
                readonly property int thickness: current ? 2 : 1
                readonly property int start: modelData.foldable ? 12 : 0
                visible: !modelData.away && (current || modelData.kind !== "paragraph")
                x: root.guideX(modelData)
                // Whole pixels, so that the lines stay sharp while scrolling.
                y: Math.round(modelData.top - root.view.contentY) + 2
                width: 4
                height: Math.round(modelData.bottom - modelData.top) - 4

                component Stroke: Rectangle {
                    color: root.colour(guide.modelData.kind)
                    opacity: guide.current ? 1 : 0.4
                }
                Stroke {
                    visible: !guide.modelData.folded
                    y: guide.start
                    width: guide.thickness
                    height: parent.height - guide.start
                }
                Stroke { visible: !guide.modelData.foldable; width: parent.width; height: 1 }
                Stroke {
                    visible: !guide.modelData.folded
                    width: parent.width
                    height: 1
                    anchors.bottom: parent.bottom
                }

                Shape {
                    id: triangle
                    objectName: "foldArrow:" + guide.modelData.first
                    visible: guide.modelData.foldable
                    // Centred on the axis of the line: one pixel wider with a thicker one, so that
                    // its edges stay on whole pixels.
                    x: (guide.thickness - width) / 2
                    y: guide.modelData.folded ? 2 : 3
                    width: (guide.modelData.folded ? 5 : 7) + guide.thickness - 1
                    height: guide.modelData.folded ? 7 : 5
                    opacity: guide.current ? 1 : guide.modelData.folded ? 0.9 : 0.65
                    preferredRendererType: Shape.CurveRenderer

                    ShapePath {
                        strokeWidth: -1
                        fillColor: root.colour(guide.modelData.kind)
                        startX: 0
                        startY: 0
                        PathLine {
                            x: triangle.width
                            y: guide.modelData.folded ? 3.5 : 0
                        }
                        PathLine {
                            x: guide.modelData.folded ? 0 : triangle.width / 2
                            y: guide.modelData.folded ? 7 : 5
                        }
                    }
                }
            }
        }
    }

    Timer {
        id: leave
        interval: 300
        onTriggered: root.hovered = null
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: root.hovered ? Qt.PointingHandCursor : Qt.ArrowCursor
        onPositionChanged: mouse => {
            leave.stop();
            root.hovered = root.at(mouse.x, mouse.y);
        }
        onExited: leave.restart()
        onClicked: mouse => {
            const arrow = root.arrowAt(mouse.x, mouse.y);
            if (arrow && mouse.button === Qt.LeftButton) {
                root.editor.folding.toggle(arrow);
                root.hovered = root.at(mouse.x, mouse.y);
            } else {
                root.act(root.at(mouse.x, mouse.y), mouse.button, this, mouse.x, mouse.y);
            }
        }
        onWheel: wheel => {
            const step = wheel.pixelDelta.y || wheel.angleDelta.y / 2;
            root.view.contentY = Math.max(0, Math.min(root.view.contentHeight - root.view.height,
                root.view.contentY - step));
            root.hovered = root.at(wheel.x, wheel.y);
        }
    }

    // The name, after the first line of the structure, only while it is pointed at.
    Rectangle {
        id: chip
        objectName: "structureLabel"
        visible: root.hovered !== null
        x: root.width + (root.hovered ? Math.max(0, Math.min(root.hovered.endX + (root.hovered.folded ? 90 : 12),
            root.view.width - width - 12)) : 0)
        y: root.hovered ? Math.max(0, root.hovered.endY - root.view.contentY) : 0
        width: name.implicitWidth + 10
        height: name.implicitHeight + 2
        radius: Shared.Config.controlRadius
        color: Shared.Config.surfaceRaised
        border.color: root.hovered ? root.colour(root.hovered.kind) : "transparent"

        Shared.Caption {
            id: name
            anchors.centerIn: parent
            text: root.hovered?.label ?? ""
            color: Shared.Config.textSecondary
            font.pixelSize: Shared.Config.popupFontMini
        }
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            onEntered: leave.stop()
            onExited: leave.restart()
            onClicked: mouse => root.act(root.hovered, mouse.button, this, mouse.x, mouse.y)
        }
    }

    Shared.ActionMenu {
        id: menu
        parent: root.editor
        implicitWidth: 220
        entries: [
            {text: "Copy", glyph: "󰆏", shortcut: "Ctrl+C", run: () => root.editor.copySelection()},
            {text: "Duplicate", glyph: "󰆑", shortcut: "Ctrl+D", run: () => root.editor.duplicateSelection()},
            {text: "Delete", glyph: "󰩹", shortcut: "Del", danger: true, run: () => root.editor.deleteSelection()},
            {separator: true},
            {text: "Ask the assistant", glyph: "󰚩", run: () => root.editor.app.askAssistant()}
        ]
    }
}
