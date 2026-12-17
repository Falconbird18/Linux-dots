pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Widgets
import qs.Common
import qs.Services
import qs.Modules.Plugins
import "../tabletHome" as Tablet

DesktopPluginComponent {
    id: root
    minWidth: 160
    minHeight: 110
    implicitWidth: 280
    implicitHeight: 180

    readonly property var media: MprisController.activePlayer

    Tablet.TabletWidget {
        anchors.fill: parent
        visible: !root.media?.trackTitle
        tint: Theme.secondaryContainer
        foreground: Theme.onSecondaryContainer
        iconName: BatteryService.isCharging ? "battery_charging_full" : "battery_full"
        headline: BatteryService.batteryAvailable ? BatteryService.displayBatteryLevelText + "%" : qsTr("Media")
        detail: BatteryService.batteryAvailable ? BatteryService.batteryStatus : ""
    }

    Rectangle {
        id: nowPlaying
        visible: !!root.media?.trackTitle
        anchors.fill: parent
        radius: 31
        color: Theme.secondaryContainer
        property real elapsed: 0

        function updateProgress() { elapsed = root.media?.position ?? 0; }
        onVisibleChanged: updateProgress()
        Connections {
            target: root.media
            function onPositionChanged() { nowPlaying.updateProgress(); }
            function onTrackTitleChanged() { nowPlaying.updateProgress(); }
        }
        Timer {
            interval: 1000
            repeat: true
            running: nowPlaying.visible && !!root.media?.isPlaying
            onTriggered: nowPlaying.updateProgress()
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: nowPlaying.height < 150 ? 10 : 15
            spacing: 5

            RowLayout {
                Layout.fillWidth: true
                spacing: 9
                ClippingRectangle {
                    Layout.preferredWidth: 46
                    Layout.preferredHeight: 46
                    radius: 13
                    color: Theme.surfaceContainerHigh
                    Tablet.TabletGlyph {
                        anchors.centerIn: parent
                        glyph: "graphic_eq"
                        color: Theme.surfaceText
                    }
                    Image {
                        anchors.fill: parent
                        asynchronous: true
                        source: root.media?.trackArtUrl ?? ""
                        fillMode: Image.PreserveAspectCrop
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Text {
                        Layout.fillWidth: true
                        text: root.media?.trackTitle ?? ""
                        elide: Text.ElideRight
                        color: Theme.onSecondaryContainer
                        font.pixelSize: 17
                        font.weight: Font.DemiBold
                    }
                    Text {
                        Layout.fillWidth: true
                        text: root.media?.trackArtist ?? ""
                        elide: Text.ElideRight
                        color: Theme.onSecondaryContainer
                        opacity: 0.8
                        font.pixelSize: 13
                    }
                }
            }

            Item { Layout.fillHeight: true }
            Rectangle {
                visible: (root.media?.length ?? 0) > 0
                Layout.fillWidth: true
                Layout.preferredHeight: 4
                radius: 2
                color: Theme.withAlpha(Theme.onSecondaryContainer, 0.25)
                Rectangle {
                    height: parent.height
                    width: parent.width * Math.max(0, Math.min(1, nowPlaying.elapsed / Math.max(1, root.media?.length ?? 0)))
                    radius: 2
                    color: Theme.onSecondaryContainer
                }
            }
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: 6
                Tablet.TabletIconButton {
                    Layout.preferredWidth: 42
                    Layout.preferredHeight: 38
                    iconName: "skip_previous"
                    Accessible.name: qsTr("Previous track")
                    enabled: !!root.media?.canGoPrevious
                    onClicked: root.media?.previous()
                }
                Tablet.TabletIconButton {
                    Layout.preferredWidth: 55
                    Layout.preferredHeight: 38
                    emphasized: true
                    iconName: root.media?.isPlaying ? "pause" : "play_arrow"
                    Accessible.name: root.media?.isPlaying ? qsTr("Pause") : qsTr("Play")
                    enabled: !!root.media?.canTogglePlaying
                    onClicked: root.media?.togglePlaying()
                }
                Tablet.TabletIconButton {
                    Layout.preferredWidth: 42
                    Layout.preferredHeight: 38
                    iconName: "skip_next"
                    Accessible.name: qsTr("Next track")
                    enabled: !!root.media?.canGoNext
                    onClicked: root.media?.next()
                }
            }
        }
    }
}
