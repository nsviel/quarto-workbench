import QtQuick
import Quickshell.Io
import "FileTypes.js" as Types
import "../../ui" as Shared
import ".."

// Shows one file in the room it is given: images with their ratio kept, the first page of a PDF,
// the start of a text file, else the icon of its type. A discreet line below describes it.
Item {
    id: viewer

    property string path: ""
    property string name: ""
    property bool directory: false
    property real size: -1
    property real stamp: 0      // Changes when the file does, to read it again.

    readonly property string type: Types.typeOf(name, "", directory ? "folder" : "file")
    readonly property string suffix: name.includes(".") ? name.slice(name.lastIndexOf(".") + 1).toLowerCase() : ""
    readonly property bool pictured: !directory && path !== "" && (type === "pdf"
        || ["png", "jpg", "jpeg", "gif", "bmp", "webp", "svg", "avif", "ico", "tif", "tiff"].includes(suffix))
    readonly property bool textual: !directory && path !== "" && size >= 0 && size <= 262144
        && (["code", "quarto", "latex", "csv"].includes(type) || ["txt", "md", "markdown", "log", "rst", "org"].includes(suffix))
    readonly property string url: path ? "file://" + path.split("/").map(encodeURIComponent).join("/") : ""
    readonly property string key: path + ":" + stamp + ":" + size
    // One tile, two squares of each grey. Mid greys: dark and light strokes both stand out.
    readonly property string checkerboard: "data:image/svg+xml," + encodeURIComponent(
        '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">'
        + '<path fill="' + Shared.Config.textDim + '" d="M0 0h16v16H0z"/>'
        + '<path fill="' + Shared.Config.textMuted + '" d="M0 0h8v8H0zM8 8h8v8H8z"/></svg>')
    readonly property var picture: loader.item
    readonly property bool shown: pictured && picture !== null && picture.ready
    // Pixels of a raster image, or the size an SVG declares.
    readonly property string dimensions: shown && type !== "pdf" && picture.natural.width > 0
        ? Number(picture.natural.width.toFixed(2)) + " × " + Number(picture.natural.height.toFixed(2))
        : ""
    readonly property string details: path === "" ? "" : directory ? "Folder"
        : [dimensions, suffix.toUpperCase(), size >= 0 ? Types.formatSize(size) : ""].filter(Boolean).join(" · ")

    // A new file, or new content, gets a new image: nothing stays from the previous one.
    // Rebuilt once every property describes the same file.
    onKeyChanged: {
        loader.active = false;
        Qt.callLater(() => loader.active = Qt.binding(() => viewer.pictured));
    }

    Item {
        id: area
        anchors.fill: parent
        anchors.bottomMargin: caption.visible ? caption.height + Shared.Config.compactSpacing : 0
        clip: true

        Loader {
            id: loader
            anchors.fill: parent
            active: viewer.pictured
            sourceComponent: Item {
                id: picture
                property string file: ""        // Read once: this item shows one file.
                Component.onCompleted: file = viewer.url
                readonly property bool vector: viewer.suffix === "svg"
                readonly property bool moving: viewer.suffix === "gif" || viewer.suffix === "webp"
                readonly property Item image: content.item
                readonly property bool ready: image !== null && image.status === Image.Ready
                readonly property bool failed: image !== null && image.status === Image.Error
                readonly property size natural: vector
                    ? Qt.size(probe.implicitWidth, probe.implicitHeight)
                    : image ? Qt.size(image.implicitWidth, image.implicitHeight) : Qt.size(0, 0)

                // Under the picture alone: a checkerboard shows through what is transparent; a page
                // of a PDF is paper.
                Rectangle {
                    visible: picture.ready && viewer.type === "pdf"
                    anchors.centerIn: parent
                    width: picture.image?.paintedWidth ?? 0
                    height: picture.image?.paintedHeight ?? 0
                    color: Shared.Config.paper
                }
                Image {
                    visible: picture.ready && viewer.type !== "pdf"
                    anchors.centerIn: parent
                    width: picture.image?.paintedWidth ?? 0
                    height: picture.image?.paintedHeight ?? 0
                    fillMode: Image.Tile
                    horizontalAlignment: Image.AlignLeft
                    verticalAlignment: Image.AlignTop
                    source: viewer.checkerboard
                }
                Image {
                    id: probe
                    visible: false
                    cache: false
                    source: picture.vector ? picture.file : ""
                }
                Loader {
                    id: content
                    anchors.fill: parent
                    sourceComponent: picture.moving ? animated : still
                }
                Component {
                    id: still
                    Image {
                        source: picture.file
                        asynchronous: true
                        cache: false
                        mipmap: true
                        fillMode: Image.PreserveAspectFit
                        // A drawing is rasterised for the room it has; pixels are read as they are.
                        sourceSize: picture.vector || viewer.type === "pdf"
                            ? Qt.size(Math.ceil(picture.width / 64) * 64, Math.ceil(picture.height / 64) * 64)
                            : undefined
                    }
                }
                Component {
                    id: animated
                    AnimatedImage {
                        source: picture.file
                        asynchronous: true
                        cache: false
                        fillMode: Image.PreserveAspectFit
                    }
                }
            }
        }

        Loader {
            anchors.fill: parent
            active: viewer.textual
            sourceComponent: Flickable {
                id: page
                clip: true
                interactive: false
                contentWidth: width
                contentHeight: body.implicitHeight
                objectName: "viewerText"
                readonly property alias text: body.text

                FileView {
                    id: file
                    path: viewer.path
                    printErrors: false
                    watchChanges: true
                    onFileChanged: reload()
                }
                Text {
                    id: body
                    width: page.width
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAnywhere
                    color: Shared.Config.textSecondary
                    font.family: ["code", "quarto", "latex", "csv"].includes(viewer.type) || viewer.suffix === "log"
                        ? Shared.Config.codeFontFamily : Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontSecondary
                    text: file.text().split("\n", 200).join("\n")
                }
                // Not a WheelHandler, which leaves some pointing devices out.
                MouseArea {
                    parent: page
                    anchors.fill: parent
                    acceptedButtons: Qt.NoButton
                    onWheel: event => page.contentY = Math.max(0, Math.min(
                        Math.max(0, page.contentHeight - page.height),
                        page.contentY - (event.pixelDelta.y || event.angleDelta.y * 0.65)))
                }
            }
        }

        // What cannot be shown says what it is.
        FileIcon {
            anchors.centerIn: parent
            visible: viewer.path !== "" && !viewer.textual && (!viewer.pictured || viewer.picture?.failed === true)
            iconSize: 48
            name: viewer.name
            kind: viewer.directory ? "folder" : "file"
        }
        Text {
            anchors.centerIn: parent
            visible: viewer.path === ""
            textFormat: Text.PlainText
            text: "No selection"
            color: Shared.Config.textMuted
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontSecondary
        }
    }

    Text {
        id: caption
        anchors.bottom: parent.bottom
        width: parent.width
        visible: viewer.path !== ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        horizontalAlignment: Text.AlignHCenter
        text: viewer.details
        color: Shared.Config.textMuted
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }
}
