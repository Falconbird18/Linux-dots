pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Common

PanelWindow {
    id: menu

    property bool open: false
    property string wallpaper
    property int outputTransform: 0
    readonly property bool captureRunning: capture.running
    signal lockRequested()

    visible: open
    anchors { top: true; right: true; bottom: true; left: true }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "surface11-tablet-power-menu"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    onOpenChanged: {
        if (open) {
            sheet.entryProgress = 0;
            readOrientation.running = true;
        } else {
            slideIn.stop();
        }
    }

    Process {
        id: readOrientation
        command: ["hyprctl", "-j", "monitors", "all"]
        stdout: StdioCollector { id: monitorJson }
        onExited: code => {
            if (!menu.open)
                return;
            let transform = menu.outputTransform;
            if (code === 0) {
                try {
                    const monitor = JSON.parse(monitorJson.text).find(output => output.name === menu.screen?.name);
                    transform = monitor?.transform ?? transform;
                } catch (error) {
                    console.warn("Tablet power menu: invalid monitor orientation:", error);
                }
            }
            // The physical button is on the top edge of the unrotated panel.
            sheet.powerButtonEdge = transform & 3;
            slideIn.restart();
        }
    }

    Process {
        id: capture
        command: ["python3", decodeURIComponent(Qt.resolvedUrl("screenshot.py").toString().replace(/^file:\/\//, ""))]
        stdout: StdioCollector { id: captured }
        onExited: code => Quickshell.execDetached([
            "notify-send",
            code === 0 ? qsTr("Screenshot saved") : qsTr("Screenshot failed"),
            code === 0 ? captured.text.trim() : qsTr("The screen could not be captured.")
        ])
    }

    TabletBackdrop {
        anchors.fill: parent
        wallpaper: menu.wallpaper
    }

    Rectangle {
        anchors.fill: parent
        color: "#54000000"
        MouseArea {
            anchors.fill: parent
            onClicked: menu.open = false
        }
    }

    Shortcut {
        sequence: "Escape"
        enabled: menu.open
        onActivated: menu.open = false
    }

    Rectangle {
        id: sheet
        anchors.centerIn: parent
        width: Math.min(parent.width - 32, 316)
        height: actions.implicitHeight + 40
        radius: 30
        color: Theme.surfaceContainerHigh
        border.color: Theme.withAlpha(Theme.outline, 0.35)

        property real entryProgress: 1
        property int powerButtonEdge: 0
        readonly property real directionX: powerButtonEdge === 1 ? 1 : powerButtonEdge === 3 ? -1 : 0
        readonly property real directionY: powerButtonEdge === 2 ? 1 : powerButtonEdge === 0 ? -1 : 0
        transform: Translate {
            x: sheet.directionX * (menu.width + sheet.width) / 2 * (1 - sheet.entryProgress)
            y: sheet.directionY * (menu.height + sheet.height) / 2 * (1 - sheet.entryProgress)
        }

        TabletMotion {
            id: slideIn
            target: sheet
            property: "entryProgress"
            from: 0
            to: 1
            duration: 310
        }

        MouseArea { anchors.fill: parent }

        GridLayout {
            id: actions
            anchors { top: parent.top; left: parent.left; right: parent.right; margins: 20 }
            columns: 2
            rowSpacing: 14
            columnSpacing: 12

            MenuButton {
                text: qsTr("Lock screen")
                iconName: "lock"
                onClicked: {
                    menu.open = false;
                    menu.lockRequested();
                }
            }
            MenuButton {
                text: qsTr("Suspend")
                iconName: "bedtime"
                onClicked: menu.runPowerAction("suspend")
            }
            MenuButton {
                text: qsTr("Shut down")
                iconName: "power_settings_new"
                destructive: true
                onClicked: menu.runPowerAction("poweroff")
            }
            MenuButton {
                text: qsTr("Restart")
                iconName: "restart_alt"
                onClicked: menu.runPowerAction("reboot")
            }
            MenuButton {
                text: qsTr("Screenshot")
                iconName: "screenshot_monitor"
                Layout.columnSpan: 2
                onClicked: {
                    menu.open = false;
                    capture.running = true;
                }
            }
        }
    }

    function runPowerAction(action) {
        open = false;
        if (action === "suspend")
            suspendCommand.running = true;
        else
            Quickshell.execDetached(["systemctl", action]);
    }

    Process {
        id: suspendCommand
        command: ["python3", Quickshell.env("HOME") + "/.local/lib/surface11/power-button.py", "suspend"]
        onExited: code => {
            if (code !== 0)
                Quickshell.execDetached(["dms", "ipc", "call", "toast", "errorWith",
                    qsTr("Suspend failed"), qsTr("Check the session lock and try again.")]);
        }
    }

    component MenuButton: Button {
        id: button

        required property string iconName
        property bool destructive: false
        Layout.fillWidth: true
        Layout.preferredWidth: 1
        padding: 0
        background: Item {}

        contentItem: ColumnLayout {
            spacing: 7

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 68
                implicitHeight: 68
                radius: width / 2
                color: button.destructive ? (button.down ? "#991b1b" : "#c62828")
                    : button.down ? Theme.primary : Theme.primaryContainer
                border.width: button.visualFocus ? 2 : 0
                border.color: button.destructive ? "white" : Theme.outline

                TabletGlyph {
                    anchors.centerIn: parent
                    glyph: button.iconName
                    font.pixelSize: 28
                    color: button.destructive ? "white" : button.down ? Theme.primaryText : Theme.onPrimaryContainer
                }
            }

            Label {
                Layout.fillWidth: true
                text: button.text
                color: Theme.surfaceText
                horizontalAlignment: Text.AlignHCenter
                font.pixelSize: 14
            }
        }
    }
}
