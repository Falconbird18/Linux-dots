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

    property var screen: null
    readonly property string wallpaper: screen ? SessionData.getMonitorWallpaperImage(screen.name) : ""

    function openWallpaperChooser() {
        const loader = PopoutService.dankDashPopoutLoader;
        if (!screen || !loader)
            return;
        PopoutService.closeControlCenter();
        PopoutService.closeNotificationCenter();
        loader.active = true;

        const dash = loader.item;
        if (!dash)
            return;
        dash.triggerScreen = screen;
        dash.setTriggerPosition(screen.width / 2 - 24, 42, 48, "center",
                                screen, SettingsData.Position.Top, 0, 8,
                                { useOverlayLayer: true });
        PopoutService.openDankDash("wallpaper");
    }

    Tablet.TabletWidget {
        anchors.fill: parent
        tint: Theme.tertiaryContainer
        foreground: Theme.onTertiaryContainer
        iconName: "image"
        picture: root.wallpaper ? Paths.toFileUrl(root.wallpaper) : ""
        headline: picture.toString() ? "" : qsTr("Wallpaper")

        Button {
            anchors.fill: parent
            Accessible.name: qsTr("Choose wallpaper")
            background: Rectangle {
                color: parent.down ? Theme.withAlpha(Theme.surface, 0.18) : "transparent"
                radius: Theme.cornerRadius
            }
            contentItem: Item {}
            onClicked: root.openWallpaperChooser()
        }
    }
}
