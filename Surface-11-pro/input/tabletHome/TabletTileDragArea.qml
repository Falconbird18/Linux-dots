pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls

MouseArea {
    id: pointer
    required property var controller
    required property string source
    required property int index
    required property var app
    signal tapped
    property bool held: false
    property bool suppressTap: false
    property bool mouseDrag: false
    property point pressPoint

    containmentMask: QtObject {
        function contains(point) {
            return typeof pointer.parent.containsBadge === "function"
                && pointer.parent.containsBadge(pointer.mapToItem(pointer.parent, point.x, point.y));
        }
    }

    acceptedButtons: Qt.LeftButton | Qt.RightButton
    pressAndHoldInterval: 340
    preventStealing: held || mouseDrag

    function startDrag(mouse) {
        suppressTap = true;
        if (!app) {
            controller.startEditing();
            return;
        }
        const touch = mouse.source !== Qt.MouseEventNotSynthesized;
        const grab = touch ? Qt.point(mouse.x, mouse.y) : pressPoint;
        held = controller.beginDrag(source, index, app, pointer, grab.x, grab.y, touch);
    }

    onPressed: mouse => {
        held = false;
        suppressTap = false;
        pressPoint = Qt.point(mouse.x, mouse.y);
        mouseDrag = mouse.button === Qt.LeftButton && mouse.source === Qt.MouseEventNotSynthesized
            && controller.editing && !!app;
    }
    onPressAndHold: mouse => {
        if (mouse.button === Qt.LeftButton && (app || !controller.editing))
            startDrag(mouse);
    }
    onPositionChanged: mouse => {
        if (!held && mouseDrag && Math.hypot(mouse.x - pressPoint.x, mouse.y - pressPoint.y) >= 8)
            startDrag(mouse);
        if (held)
            controller.updateDrag(pointer, mouse.x, mouse.y);
    }
    onReleased: mouse => {
        if (held) {
            controller.updateDrag(pointer, mouse.x, mouse.y);
            held = false;
            controller.finishDrag(true);
        }
        mouseDrag = false;
    }
    onClicked: mouse => {
        if (mouse.button === Qt.RightButton && !controller.editing) {
            menuLoader.active = true;
            (menuLoader.item as Menu)?.popup();
        } else if (mouse.button === Qt.LeftButton && !suppressTap)
            tapped();
    }
    onCanceled: {
        const wasHeld = held;
        held = false;
        mouseDrag = false;
        if (wasHeld)
            controller.finishDrag(false);
    }

    Loader {
        id: menuLoader
        active: false
        sourceComponent: Menu {
            MenuItem {
                text: qsTr("Edit home screen")
                onTriggered: pointer.controller.startEditing()
            }
        }
    }

}
