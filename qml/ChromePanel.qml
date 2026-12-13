import QtQuick
import Turin

// A floating panel on the overlay: popovers, the timeline dock, dialogs and the card. It
// takes the clicks that land on it, so they never reach the preview underneath.
ChromeBox {
    radius: 11
    fill: theme.surface
    border: "panel"
    borderWidth: theme.outline

    Rectangle {
        z: -1
        visible: theme.shadowOffset > 0
        x: theme.shadowOffset
        y: theme.shadowOffset
        width: parent.width
        height: parent.height
        radius: parent.radius
        color: theme.shadow
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onWheel: (wheel) => wheel.accepted = true
    }

}
