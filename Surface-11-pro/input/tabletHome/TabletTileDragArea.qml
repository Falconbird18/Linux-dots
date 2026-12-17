pragma ComponentBehavior: Bound

import QtQuick

MouseArea {
    id: pointer
    required property var controller
    required property string source
    required property int index
    required property var app
    signal tapped
    property bool held: false
    property bool suppressTap: false
    pressAndHoldInterval: 340
    preventStealing: held

    onPressed: {
        held = false;
        suppressTap = false;
    }
    onPressAndHold: mouse => {
        if (!app)
            return;
        held = true;
        suppressTap = true;
        controller.beginDrag(source, index, app, pointer, mouse.x, mouse.y);
    }
    onPositionChanged: mouse => {
        if (held)
            controller.updateDrag(pointer, mouse.x, mouse.y);
    }
    onReleased: mouse => {
        if (held) {
            controller.updateDrag(pointer, mouse.x, mouse.y);
            held = false;
            Qt.callLater(controller.finishDrag, true);
        }
    }
    onClicked: {
        if (!suppressTap)
            tapped();
    }
    onCanceled: {
        const wasHeld = held;
        held = false;
        if (wasHeld)
            controller.finishDrag(false);
    }
}
