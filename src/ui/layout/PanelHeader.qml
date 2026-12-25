import QtQuick
import ".." as Shared

Item {
    id: header
    required property string title
    required property string glyph
    property string detail: ""          // after the title: what it is about
    property string summary: ""
    property color summaryColor: Shared.Config.textSecondary
    // Icon buttons of the panel or section, right of the summary.
    property alias actions: actionRow.data
    implicitHeight: Math.max(iconLabel.implicitHeight, titleLabel.implicitHeight, summaryLabel.implicitHeight,
        actionRow.implicitHeight)
    height: implicitHeight

    Text {
        id: iconLabel
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: header.glyph
        color: Shared.Config.textPrimary
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontTitle
    }

    Text {
        id: titleLabel
        anchors.left: iconLabel.right
        anchors.leftMargin: Shared.Config.compactSpacing
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, Math.max(0, header.width - x))
        text: header.title
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Shared.Config.textPrimary
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontTitle
        font.bold: true
    }

    Text {
        id: detailLabel
        objectName: "headerDetail"
        visible: text !== ""
        anchors.left: titleLabel.right
        anchors.leftMargin: visible ? Shared.Config.controlSpacing : 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, Math.max(0, header.width - titleLabel.x - titleLabel.width
            - anchors.leftMargin - actionRow.width - Shared.Config.controlSpacing))
        text: header.detail
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: Shared.Config.textSecondary
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }

    Text {
        id: summaryLabel
        anchors.right: actionRow.left
        anchors.rightMargin: actionRow.width > 0 ? Shared.Config.controlSpacing : 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, Math.max(0, header.width - detailLabel.x
            - detailLabel.width - Shared.Config.controlSpacing
            - actionRow.width - anchors.rightMargin))
        text: header.summary
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: header.summaryColor
        font.family: Shared.Config.fontFamily
        font.pixelSize: Shared.Config.popupFontSecondary
    }

    Row {
        id: actionRow
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Shared.Config.compactSpacing
    }
}
