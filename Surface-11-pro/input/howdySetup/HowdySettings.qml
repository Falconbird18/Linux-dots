import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins
import qs.Widgets

PluginSettings {
    id: root
    pluginId: "howdySetup"

    readonly property string helper: decodeURIComponent(Qt.resolvedUrl("setup.py").toString().replace(/^file:\/\//, ""))
    property string status: "Looking for cameras…"
    property var cameraList: []
    property var camera: null

    function launch(action) {
        if (!camera || launcher.running)
            return;
        status = "Opening Howdy setup…";
        launcher.command = ["python3", helper, "launch", action, camera.device];
        launcher.running = true;
    }

    Process {
        id: scan
        command: ["python3", root.helper, "scan"]
        running: true

        stdout: StdioCollector {
            id: scanOutput
        }

        onExited: (code, exitStatus) => {
            if (code !== 0) {
                root.cameraList = [];
                root.camera = null;
                root.status = "Camera detection failed. Check that Python and v4l-utils are installed.";
                return;
            }

            const result = JSON.parse(scanOutput.text);
            root.cameraList = result.cameras;
            root.camera = result.cameras.find(device => device.infrared) ?? null;
            root.status = result.message;
        }
    }

    Process {
        id: launcher

        stderr: StdioCollector {
            id: launchError
        }

        onExited: (code, exitStatus) => {
            root.status = code === 0 ? "Approve the Dux authentication prompt, then follow any enrollment prompts in the terminal." : launchError.text.trim();
        }
    }

    StyledText {
        width: parent.width
        text: "Howdy face recognition"
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Bold
        color: Theme.surfaceText
    }

    StyledText {
        width: parent.width
        text: root.status
        wrapMode: Text.WordWrap
        color: Theme.surfaceVariantText
    }

    DDropdown {
        width: parent.width
        text: "Infrared camera"
        currentValue: root.camera?.label ?? "Select your infrared camera"
        enabled: !scan.running && root.cameraList.length > 0
        options: root.cameraList.map(device => device.label)
        onValueChanged: label => {
            root.camera = root.cameraList.find(device => device.label === label) ?? null;
        }
    }

    Row {
        spacing: 8

        DButton {
            text: "Preview / test"
            backgroundColor: Theme.primary
            textColor: Theme.primaryText
            enabled: !!root.camera && !scan.running && !launcher.running
            onClicked: root.launch("test")
        }

        DButton {
            text: "Enroll face"
            backgroundColor: Theme.surfaceContainerHigh
            textColor: Theme.surfaceText
            enabled: !!root.camera && !scan.running && !launcher.running
            onClicked: root.launch("add")
        }

        DButton {
            text: "Refresh cameras"
            backgroundColor: Theme.surfaceContainerHigh
            textColor: Theme.surfaceText
            enabled: !scan.running
            onClicked: {
                root.status = "Looking for cameras…";
                scan.running = true;
            }
        }
    }

    StyledText {
        width: parent.width
        text: "Preview the IR image first, then enroll and test again. Sign-in is configured separately."
        wrapMode: Text.WordWrap
        color: Theme.surfaceVariantText
    }
}
