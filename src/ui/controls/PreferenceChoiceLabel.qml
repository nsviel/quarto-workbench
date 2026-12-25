import QtQuick

Text {
    id: label
    property string dotColor: ""
    leftPadding: dotColor ? 12 : 0
    elide: Text.ElideRight
    verticalAlignment: Text.AlignVCenter

    Rectangle {
        visible: label.dotColor !== ""
        width: 7
        height: width
        radius: width / 2
        anchors.verticalCenter: parent.verticalCenter
        color: label.dotColor || "transparent"
    }
}
