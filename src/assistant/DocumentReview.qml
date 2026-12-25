pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: root

    required property var service
    required property var requester
    required property string file
    required property bool spreadsheet
    property var prepared: null
    property string preparedKey: ""
    property string requestedKey: ""
    property string error: ""
    readonly property bool busy: service?.inspectingDocument === true && service.owner === requester
    readonly property string selectionKey: JSON.stringify(selection())
    readonly property bool current: preparedKey === selectionKey
    readonly property var page: current ? prepared?.pages?.[pagePicker.currentIndex] : null
    readonly property var sheet: current ? prepared?.document?.sheets?.[pagePicker.currentIndex] : null
    signal selected(var selection)

    title: spreadsheet ? "Review spreadsheet" : "Review PDF"
    modal: true

    function selection() {
        if (spreadsheet)
            return {ranges: sheetRanges.text.trim()};
        return {pages: pages.text.trim(), images: includeText.checked ? imagePages.text.trim() : "", text: includeText.checked, auto: automaticImages.checked};
    }

    function clear() {
        prepared = null;
        preparedKey = "";
        error = "";
        requestedKey = "";
    }

    function refresh() {
        error = "";
        requestedKey = selectionKey;
        if (!service.inspectDocument(requester, file, selection()))
            error = "Another assistant request is in progress.";
    }

    function review(options) {
        sheetRanges.text = options.ranges || "";
        pages.text = options.pages || "";
        imagePages.text = options.images || "";
        includeText.checked = options.text !== false;
        automaticImages.checked = options.auto !== false;
        open();
        if (!current)
            refresh();
    }

    onClosed: if (busy) service.cancel(requester)

    Connections {
        target: root.service
        ignoreUnknownSignals: true
        function onDocumentInspected(owner, result, error) {
            if (owner !== root.requester || !root.visible)
                return;
            root.error = error;
            if (result) {
                root.prepared = result;
                root.preparedKey = root.requestedKey;
                pagePicker.currentIndex = 0;
            }
        }
    }

    contentItem: ColumnLayout {
        Label {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            visible: !root.spreadsheet
            text: root.prepared?.total
                ? root.prepared.total + " pages · up to " + root.prepared.limit + " per selection"
                : "Choose up to 12 pages for this selection."
        }

        RowLayout {
            Layout.fillWidth: true
            visible: root.spreadsheet && sheetPicker.count > 0

            ComboBox {
                id: sheetPicker
                Layout.fillWidth: true
                model: (root.prepared?.inventory || []).map(sheet => sheet.sheet + " · " + sheet.name
                    + (sheet.hidden ? " (hidden)" : ""))
                Accessible.name: "Available sheets"
            }

            Button {
                text: "Add sheet"
                enabled: !root.busy && sheetPicker.currentIndex >= 0
                onClicked: {
                    const number = String(root.prepared.inventory[sheetPicker.currentIndex].sheet);
                    sheetRanges.text = sheetRanges.text.trim()
                        ? sheetRanges.text.trim() + "; " + number : number;
                }
            }
        }

        TextField {
            id: sheetRanges
            Layout.fillWidth: true
            visible: root.spreadsheet
            enabled: !root.busy
            maximumLength: 400
            placeholderText: "Sheets and ranges, e.g. 1!A1:G20; 2 (optional)"
            Accessible.name: "Sheets and cell ranges"
        }

        TextField {
            id: pages
            visible: !root.spreadsheet
            Layout.fillWidth: true
            enabled: !root.busy
            maximumLength: 160
            placeholderText: "Pages, e.g. 2,4-6"
            Accessible.name: "Page ranges"
        }

        TextField {
            id: imagePages
            visible: !root.spreadsheet
            Layout.fillWidth: true
            enabled: !root.busy && includeText.checked
            maximumLength: 160
            placeholderText: "Pages to include as images (optional)"
            Accessible.name: "Image pages"
        }

        CheckBox {
            id: includeText
            visible: !root.spreadsheet
            checked: true
            enabled: !root.busy
            text: "Include extracted text"
        }

        CheckBox {
            id: automaticImages
            visible: !root.spreadsheet
            checked: true
            enabled: !root.busy && includeText.checked
            text: "Keep images for spatial layouts"
        }

        Label {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            text: root.busy ? "Extracting locally…" : root.error
                || (root.spreadsheet && root.current ? root.prepared?.notice || "" : "")
                || (!root.spreadsheet && root.current && root.prepared && !root.prepared.pages
                    ? "Enter a page range, then refresh the preview." : "")
            visible: text.length > 0
        }

        ComboBox {
            id: pagePicker
            Accessible.name: root.spreadsheet ? "Previewed sheet" : "Previewed page"
            Layout.fillWidth: true
            visible: count > 0
            model: !root.current ? [] : root.spreadsheet
                ? (root.prepared?.document?.sheets || []).map(sheet => sheet.sheet + " · " + sheet.name)
                : (root.prepared?.pages || []).map(page => "Page " + page.page)
        }

        ScrollView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: availableWidth
            clip: true

            ColumnLayout {
                width: parent.width

                Image {
                    Layout.fillWidth: true
                    Layout.preferredHeight: visible ? 210 : 0
                    visible: source.toString().length > 0
                    cache: false
                    fillMode: Image.PreserveAspectFit
                    source: root.page ? root.prepared.images?.[root.page.page] || "" : ""
                }

                TextEdit {
                    Layout.fillWidth: true
                    readOnly: true
                    selectByMouse: true
                    color: root.palette.text
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    text: root.spreadsheet ? (root.sheet ? JSON.stringify(root.sheet, null, 2) : "")
                        : !root.page ? "" : [
                        root.page.imageReason === "layout" ? "Image included to preserve the layout." : "",
                        root.page.imageReason === "extractionFallback" ? "Image included because local extraction was incomplete." : "",
                        root.page.nativeText ? "Native text\n" + root.page.nativeText : "",
                        root.page.ocrText ? "OCR (French + English)\n" + root.page.ocrText : "",
                        root.page.notice || ""
                    ].filter(Boolean).join("\n\n")
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true

            Button {
                text: "Cancel"
                onClicked: root.reject()
            }

            Button {
                text: "Refresh"
                enabled: !root.busy
                onClicked: root.refresh()
            }

            Item { Layout.fillWidth: true }

            Button {
                text: "Use selection"
                enabled: !root.busy && !root.error && root.current && !!root.prepared?.digest
                onClicked: {
                    root.selected(Object.assign(root.selection(), {review: root.prepared.digest}));
                    root.accept();
                }
            }
        }
    }
}
