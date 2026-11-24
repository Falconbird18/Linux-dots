pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import qs.Common

Button {
    id: iconButton
    property string iconName
    property bool emphasized: false
    implicitWidth: 54
    implicitHeight: 54
    padding: 0
    leftPadding: 0
    rightPadding: 0
    topPadding: 0
    bottomPadding: 0
    leftInset: 0
    rightInset: 0
    topInset: 0
    bottomInset: 0
    opacity: enabled ? 1 : 0.42

    contentItem: Item {
        TabletGlyph {
            anchors.centerIn: parent
            glyph: iconButton.iconName
            color: iconButton.emphasized ? Theme.primaryText : Theme.surfaceText
        }
    }

    background: Rectangle {
        radius: iconButton.down ? 16 : Math.min(width, height) / 2
        color: iconButton.emphasized ? Theme.primary
            : iconButton.down ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh
        border.width: iconButton.visualFocus ? 2 : 0
        border.color: iconButton.emphasized ? Theme.primaryText : Theme.primary
        Behavior on radius { NumberAnimation { duration: 120 } }
        Behavior on color { ColorAnimation { duration: 145 } }
    }
}
