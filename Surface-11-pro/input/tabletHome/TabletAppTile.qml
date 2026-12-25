pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import qs.Common

Button {
    id: tile

    readonly property alias iconBadge: badge

    property var app
    property bool allowEmptyInput: false
    property bool emptyTarget: false
    property bool selected: false
    property bool compact: false
    property bool dimmed: false
    property bool displaced: false
    property bool wiggle: false
    property bool showRemove: false
    property bool removeFromDock: false
    signal removeRequested
    property int wigglePhase: 0
    property real slideX: 0
    property real slideY: 0

    function pulseMinimize() {
        minimizePulse.restart();
    }

    SequentialAnimation {
        id: minimizePulse
        NumberAnimation {
            target: badge
            property: "minimizeScale"
            from: 1; to: 1.16; duration: 95
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: badge
            property: "minimizeScale"
            to: 1; duration: 220
            easing.type: Easing.OutBack
        }
    }

    function slideFrom(x, y) {
        settle.stop();
        slideX = x;
        slideY = y;
        settle.start();
    }

    ParallelAnimation {
        id: settle
        NumberAnimation { target: tile; property: "slideX"; to: 0; duration: 200; easing.type: Easing.OutCubic }
        NumberAnimation { target: tile; property: "slideY"; to: 0; duration: 200; easing.type: Easing.OutCubic }
    }

    text: app?.name ?? ""
    padding: 0
    leftPadding: 0
    rightPadding: 0
    topPadding: 0
    bottomPadding: 0
    leftInset: 0
    rightInset: 0
    topInset: 0
    bottomInset: 0
    enabled: (!!app || emptyTarget || allowEmptyInput) && !dimmed
    opacity: displaced ? 0.22 : dimmed ? 0.48 : 1
    Behavior on opacity { NumberAnimation { duration: 130 } }
    Accessible.name: app?.name ?? qsTr("Add app to this slot")

    function containsBadge(point) {
        if (!badge.visible)
            return false;
        const local = badge.mapFromItem(tile, point.x, point.y);
        const r = badge.radius;
        const dx = Math.max(r - local.x, 0, local.x - (badge.width - r));
        const dy = Math.max(r - local.y, 0, local.y - (badge.height - r));
        return dx * dx + dy * dy <= r * r;
    }

    containmentMask: QtObject {
        function contains(point) {
            if (tile.containsBadge(point))
                return true;
            if (!removeButton.visible)
                return false;
            const local = removeButton.mapFromItem(tile, point.x, point.y);
            return removeButton.contains(local);
        }
    }

    background: Item {}

    TabletIconButton {
        id: removeButton
        visible: tile.showRemove
        z: 5
        x: Math.max(0, (tile.width - badge.width) / 2 - width / 3)
        y: Math.max(0, (tile.height - badge.height) / 2 + badge.anchors.verticalCenterOffset - height / 3)
        width: Math.min(40, tile.width * 0.55, tile.height * 0.55)
        height: width
        emphasized: true
        iconName: "close"
        Accessible.name: tile.removeFromDock ? qsTr("Remove %1 from dock").arg(tile.text)
            : qsTr("Remove %1 from home").arg(tile.text)
        onClicked: tile.removeRequested()
    }

    contentItem: Item {
        transform: Translate { x: tile.slideX; y: tile.slideY }
        Rectangle {
            id: badge

            anchors.centerIn: parent
            anchors.verticalCenterOffset: tile.compact ? 0 : -10
            width: Math.max(32, Math.min(tile.compact ? 49 : 72, tile.width - 10,
                                         tile.height - (tile.compact ? 4 : 29)))
            height: width
            radius: tile.down ? 13 : tile.compact ? 16 : 24
            visible: !!tile.app || tile.emptyTarget
            color: tile.selected ? Theme.primary
                                 : tile.app ? Theme.withAlpha(Theme.surfaceContainerHigh, 0.93)
                                            : Theme.withAlpha(Theme.surfaceContainer, 0.54)
            border.width: tile.selected || !tile.app ? 2 : 0
            border.color: Theme.outline
            property real minimizeScale: 1
            property real pressScale: tile.down ? 0.92 : 1
            scale: pressScale * minimizeScale
            Behavior on pressScale { NumberAnimation { duration: 185; easing.type: Easing.OutCubic } }
            Behavior on color { ColorAnimation { duration: 130 } }

            SequentialAnimation on rotation {
                running: tile.wiggle
                loops: Animation.Infinite
                onStopped: badge.rotation = 0
                NumberAnimation { to: tile.wigglePhase === 1 ? -2.2 : 2.2; duration: 145 + tile.wigglePhase * 17; easing.type: Easing.InOutSine }
                NumberAnimation { to: tile.wigglePhase === 1 ? 2.2 : -2.2; duration: 145 + tile.wigglePhase * 17; easing.type: Easing.InOutSine }
            }

            Image {
                id: icon

                anchors.centerIn: parent
                width: parent.width * 0.74
                height: width
                sourceSize { width: 72; height: 72 }
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                source: tile.app ? Paths.getAppIcon(tile.app.id, tile.app) : ""
            }

            Text {
                anchors.centerIn: parent
                visible: icon.status !== Image.Ready
                text: tile.app ? tile.text.slice(0, 1).toUpperCase() : "+"
                color: tile.selected ? Theme.primaryText : Theme.surfaceText
                font.pixelSize: 24
                font.weight: Font.DemiBold
            }
        }

        Text {
            anchors { horizontalCenter: parent.horizontalCenter; top: badge.bottom; topMargin: 5 }
            width: parent.width - 8
            visible: !!tile.app && !tile.compact
            text: tile.text
            color: "white"
            style: Text.Outline
            styleColor: "#b3000000"
            font.pixelSize: 14
            font.weight: Font.DemiBold
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
        }
    }
}
