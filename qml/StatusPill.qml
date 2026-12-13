import QtQuick

// Omasnap's status pill: one line saying what is happening or what to do next. Narrower
// than its text, the text is elided.
ChromePanel {
    property alias text: label.text

    visible: label.text !== ""
    implicitWidth: label.implicitWidth + 28
    height: 30
    radius: 10

    Text {
        id: label

        anchors.centerIn: parent
        width: Math.min(implicitWidth, parent.width - 28)
        elide: Text.ElideRight
        font: theme.font(13)
        color: theme.foreground
    }

}
