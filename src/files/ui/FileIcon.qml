import QtQuick
import "FileTypes.js" as Types
import "../../ui" as Shared

// The icon of a file, folder or storage place, in a box of fixed size so that rows and grids
// align whatever the glyph. It knows no provider and reads nothing from disk.
Item {
    id: icon

    property string name: ""
    property string mimeType: ""            // Optional; the extension of `name` otherwise.
    property string kind: "file"            // "file", "folder", or a place: see FileTypes.js.
    property string link: ""                // "", "link" or "broken".
    property int iconSize: Shared.Config.iconSize
    property var color: undefined           // Replaces the color of the type.

    readonly property string type: link === "broken" ? "broken" : Types.typeOf(name, mimeType, kind)
    readonly property var style: Types.styles[type]
    readonly property color paint: color ?? Shared.Config[style[1]]

    implicitWidth: iconSize + 4
    implicitHeight: iconSize + 4

    // Nerd Font glyphs are drawn wider than they advance: what goes on the sheet is centred
    // on the drawing.
    readonly property real sheetCenter: metrics.tightBoundingRect.x + metrics.tightBoundingRect.width / 2

    TextMetrics {
        id: metrics
        font: glyph.font
        text: glyph.text
    }
    Text {
        id: glyph
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: icon.style[0]
        color: icon.paint
        font.family: Shared.Config.iconFontFamily
        font.pixelSize: icon.iconSize
    }
    // Zipper teeth, in the color of the background.
    Column {
        visible: icon.style[2] === "zipper"
        x: Math.round(icon.sheetCenter - width / 2)
        anchors.verticalCenter: parent.verticalCenter
        Repeater {
            model: 4
            Rectangle {
                required property int index
                width: Math.max(1, Math.round(icon.iconSize * 0.11))
                height: width
                x: index % 2 ? width : 0
                color: Shared.Config.surface
            }
        }
    }
    Text {
        visible: icon.style[2] === "PDF"
        x: Math.round(icon.sheetCenter - width / 2)
        anchors.verticalCenter: parent.verticalCenter
        anchors.verticalCenterOffset: Math.round(icon.iconSize * 0.12)
        text: "PDF"
        color: Shared.Config.surface
        font.family: Shared.Config.iconFontFamily
        font.bold: true
        font.pixelSize: Math.max(5, Math.round(icon.iconSize * 0.27))
    }
    // A link keeps the icon of what it points to, with a small arrow.
    Text {
        visible: icon.link === "link"
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        text: Types.linkBadge
        color: Shared.Config.textPrimary
        style: Text.Outline
        styleColor: Shared.Config.surface
        font.family: Shared.Config.iconFontFamily
        font.pixelSize: Math.round(icon.iconSize * 0.55)
    }
}
