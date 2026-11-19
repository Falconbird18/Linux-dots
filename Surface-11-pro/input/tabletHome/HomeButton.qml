import QtQuick
import QtQuick.Controls
import qs.Common

Button {
    id: control

    property bool emphasized: false

    implicitHeight: 54
    implicitWidth: Math.max(54, label.implicitWidth + 40)
    opacity: enabled ? 1 : 0.46

    contentItem: Text {
        id: label
        text: control.text
        font.pixelSize: 16
        font.weight: Font.DemiBold
        color: control.emphasized ? Theme.primaryText : Theme.surfaceText
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }

    background: Rectangle {
        radius: control.down ? 16 : height / 2
        color: control.emphasized ? Theme.primary
                                  : control.down ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh
        border.width: control.visualFocus ? 2 : 0
        border.color: control.emphasized ? Theme.primaryText : Theme.primary
        Behavior on radius { NumberAnimation { duration: 120 } }
    }
}
