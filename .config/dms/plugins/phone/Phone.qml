import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets

Item {
    id: root

    property string pluginId
    property var pluginService

    readonly property string helper: decodeURIComponent(Qt.resolvedUrl("phone.py").toString().replace(/^file:\/\//, ""))
    property var kde: ({ devices: [] })
    property var android: ({ devices: [], services: [] })
    property string status: ""
    property bool waitingForKde: false
    property bool stoppingMirror: false
    property bool manualPairAddress: false
    property string step: ""
    property string pairHost: ""

    readonly property var phone: kde.devices.find(device => device.id === preferences.phoneId)
    readonly property bool canShare: !!phone && phone.paired && phone.reachable
    readonly property var devices: android.devices.filter(device => device.state === "device")
    readonly property var pairingServices: android.services.filter(service => service.kind === "_adb-tls-pairing._tcp")
    readonly property string automaticAddress: !manualPairAddress && pairingServices.length === 1 ? pairingServices[0].address : ""
    readonly property string remembered: JSON.parse(preferences.mirrorPreferences)[preferences.phoneId] || ""
    readonly property string serial: devices.some(device => device.id === remembered) ? remembered
        : !remembered && devices.length === 1 && kde.devices.length <= 1 ? devices[0].id : ""
    readonly property bool needsApproval: android.devices.some(device => device.state === "unauthorized")

    function refresh() {
        if (!kdeScan.running)
            kdeScan.running = true;
        if (!adbScan.running)
            adbScan.running = true;
    }

    function run(kind, args, secret = "") {
        if (operation.running)
            return;
        operation.kind = kind;
        operation.secret = secret;
        status = "";
        operation.exec(["python3", helper, kind, ...args]);
    }

    function remember(id) {
        const links = JSON.parse(preferences.mirrorPreferences);
        links[preferences.phoneId] = id;
        preferences.mirrorPreferences = JSON.stringify(links);
    }

    function startMirror(id) {
        if (mirror.running)
            return;
        remember(id);
        step = "";
        status = "Opening phone screen…";
        const height = Math.round(Math.min(panel.displayHeight * 0.86, panel.displayHeight - 72));
        mirror.exec(["python3", helper, "mirror", id, String(height), String(panel.displayScale)]);
    }

    function showMirror() {
        if (mirror.running) {
            Quickshell.execDetached(["hyprctl", "dispatch",
                'hl.dsp.focus({ window = "pid:' + mirror.processId + '" })']);
        } else if (serial) {
            startMirror(serial);
        } else {
            status = "";
            manualPairAddress = false;
            step = devices.length > 0 ? "select" : "pair";
        }
    }

    Settings {
        id: preferences
        // Preserve selections from the original standalone Phone release.
        location: "file:" + (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/quickshell/phone/preferences.ini"
        property string phoneId: ""
        property string mirrorPreferences: "{}"
    }

    IpcHandler {
        target: "phone"
        function open(): string {
            panel.show();
            panel.requestActivate();
            root.refresh();
            return "ok";
        }
    }

    Timer {
        interval: root.step === "pair" ? 1400 : 3500
        repeat: true
        running: panel.visible
        onTriggered: root.refresh()
    }

    component Scan: Process {
        required property string source
        signal received(var data)
        command: ["python3", root.helper, source]
        stdout: StdioCollector { id: output }
        stderr: StdioCollector { id: diagnostic }
        onExited: code => received(code === 0 ? JSON.parse(output.text)
            : { devices: [], services: [], error: diagnostic.text.trim() || "Device discovery failed." })
    }

    Scan {
        id: kdeScan
        source: "kde"
        onReceived: data => {
            root.kde = data;
            if ((!preferences.phoneId || !root.phone) && data.devices.length === 1)
                preferences.phoneId = data.devices[0].id;
            if (root.canShare && root.waitingForKde) {
                root.waitingForKde = false;
                root.status = "Phone connected.";
            }
        }
    }

    Scan {
        id: adbScan
        source: "adb"
        onReceived: data => {
            root.android = data;
            if (root.step === "connect" && root.pairHost) {
                const device = root.devices.find(item => item.id.startsWith(root.pairHost + ":"));
                if (device && !operation.running)
                    root.startMirror(device.id);
            }
        }
    }

    Process {
        id: operation
        property string kind
        property string secret
        stdinEnabled: true
        stdout: StdioCollector { id: result }
        stderr: StdioCollector { id: actionError }
        onStarted: {
            if (secret) {
                write(secret + "\n");
                secret = "";
            }
        }
        onExited: code => {
            if (code !== 0) {
                root.status = actionError.text.trim() || "The connection could not be completed.";
            } else if (kind === "pair-adb" || kind === "connect-adb") {
                const connection = JSON.parse(result.text);
                if (connection.serial) {
                    root.startMirror(connection.serial);
                } else {
                    root.pairHost = connection.host || "";
                    connectionAddress.text = root.pairHost ? root.pairHost + ":" : "";
                    root.step = "connect";
                    root.status = "Android is paired. Enter the connection port to start mirroring.";
                }
            } else {
                root.status = result.text.trim();
                if (kind === "pair")
                    root.waitingForKde = true;
            }
            root.refresh();
        }
    }

    Process {
        id: mirror
        stdout: StdioCollector { id: mirrorLog }
        stderr: StdioCollector { id: mirrorError }
        onStarted: root.status = ""
        onExited: code => {
            root.status = code === 0 || root.stoppingMirror ? "Mirroring ended."
                : (mirrorError.text.trim() || mirrorLog.text.trim() || "The mirror closed unexpectedly.");
            root.stoppingMirror = false;
            root.refresh();
        }
    }

    component Detail: StyledText {
        Layout.fillWidth: true
        color: Theme.surfaceVariantText
        font.pixelSize: 13
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
    }

    component PhoneButton: DButton {
        property bool primary: false
        backgroundColor: primary ? Theme.primary : Theme.surfaceContainerHighest
        textColor: primary ? Theme.primaryText : Theme.surfaceText
        enabled: !operation.running
    }

    ApplicationWindow {
        id: panel
        readonly property int displayHeight: Screen.height > 0 ? Screen.height : 850
        readonly property real displayScale: Screen.devicePixelRatio || 1
        title: "Phone"
        visible: false
        width: 464
        height: 400
        minimumHeight: 400
        maximumHeight: 400
        minimumWidth: 390
        color: Theme.surface
        onClosing: event => {
            event.accepted = false;
            panel.hide();
        }

        FileDialog {
            id: picker
            property string destination
            title: "Send files to " + (root.phone?.name || "phone")
            fileMode: FileDialog.OpenFiles
            onAccepted: root.run("send", [destination, ...selectedFiles.map(url => url.toString())])
        }

        ScrollView {
            anchors.fill: parent
            anchors.margins: 24
            contentWidth: availableWidth
            contentHeight: body.implicitHeight

            ColumnLayout {
                id: body
                width: panel.width - 48
                spacing: 14

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 14
                    Rectangle {
                        width: 52
                        height: 52
                        radius: 18
                        color: Theme.primaryContainer
                        DIcon {
                            anchors.centerIn: parent
                            name: "smartphone"
                            size: 26
                            color: Theme.onPrimaryContainer
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        StyledText {
                            Layout.fillWidth: true
                            color: Theme.surfaceText
                            font.pixelSize: 24
                            font.weight: Font.DemiBold
                            text: root.phone?.name || "Phone"
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                        }
                        Detail {
                            text: root.canShare ? "Connected with KDE Connect"
                                : root.phone?.paired ? "KDE Connect is offline" : "Connect your Android phone"
                        }
                    }

                    PhoneButton {
                        text: "Refresh"
                        onClicked: root.run("refresh", [])
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    visible: root.step === ""
                    implicitHeight: sharing.implicitHeight + 32
                    radius: 20
                    color: Theme.surfaceContainer

                    ColumnLayout {
                        id: sharing
                        anchors.fill: parent
                        anchors.margins: 16
                        spacing: 8

                        ComboBox {
                            Layout.fillWidth: true
                            visible: root.kde.devices.length > 1
                            model: root.kde.devices
                            textRole: "name"
                            currentIndex: root.kde.devices.findIndex(device => device.id === preferences.phoneId)
                            displayText: currentIndex < 0 ? "Choose your phone" : currentText
                            onActivated: index => {
                                preferences.phoneId = root.kde.devices[index].id;
                                root.waitingForKde = false;
                                root.status = "";
                            }
                        }

                        Detail {
                            visible: !root.canShare
                            text: root.kde.error || (root.waitingForKde ? "Accept the request in KDE Connect on your phone."
                                : root.phone?.reachable ? "Pair to send files and share your clipboard."
                                : "Open KDE Connect on your phone. Both devices need to be on the same network.")
                        }

                        RowLayout {
                            visible: root.canShare
                            Layout.fillWidth: true
                            PhoneButton {
                                text: "Send files"
                                onClicked: {
                                    picker.destination = preferences.phoneId;
                                    picker.open();
                                }
                            }
                            PhoneButton {
                                text: "Send clipboard"
                                onClicked: root.run("send-clipboard", [preferences.phoneId])
                            }
                            PhoneButton {
                                text: "Ring"
                                onClicked: root.run("ring", [preferences.phoneId])
                            }
                        }

                        PhoneButton {
                            visible: !!root.phone && !root.phone.paired && root.phone.reachable
                            text: root.waitingForKde ? "Request again" : "Pair with phone"
                            primary: true
                            onClicked: root.run("pair", [preferences.phoneId])
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: screenCard.implicitHeight + 36
                    radius: 20
                    color: Theme.surfaceContainer

                    ColumnLayout {
                        id: screenCard
                        anchors.fill: parent
                        anchors.margins: 18
                        spacing: 10

                        StyledText {
                            text: "Screen mirroring"
                            color: Theme.surfaceText
                            font.pixelSize: 17
                            font.weight: Font.DemiBold
                        }

                        Detail {
                            text: root.android.error || (root.mirrorAvailableMessage()
                                || (mirror.running ? "Close the mirror window to end the session."
                                    : root.needsApproval ? "Approve the debugging request on Android."
                                    : root.serial ? "Ready to mirror." : "Set up Wireless debugging once, then mirror with one click."))
                            visible: root.step === ""
                        }

                        RowLayout {
                            visible: root.step === ""
                            PhoneButton {
                                primary: true
                                text: mirror.running ? "Focus mirror" : root.serial ? "Mirror screen" : "Set up mirroring"
                                enabled: !operation.running && root.android.mirrorAvailable === true
                                onClicked: root.showMirror()
                            }
                            PhoneButton {
                                visible: mirror.running
                                text: "End mirroring"
                                onClicked: {
                                    root.stoppingMirror = true;
                                    mirror.signal(15);
                                }
                            }
                        }

                        Detail {
                            visible: root.step === "pair"
                            text: "On Android, open Developer options → Wireless debugging → Pair device with pairing code. USB debugging also works with a cable."
                        }

                        Detail {
                            visible: root.step === "pair" && !!root.automaticAddress
                            text: "Pairing screen found. Enter the six-digit code shown on your phone."
                        }

                        DTextField {
                            id: pairAddress
                            outlined: true
                            Layout.fillWidth: true
                            visible: root.step === "pair" && !root.automaticAddress
                            placeholderText: "Pairing IP address and port"
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            visible: root.step === "pair"
                            DTextField {
                                id: codeField
                                outlined: true
                                Layout.fillWidth: true
                                placeholderText: "Six-digit code"
                                echoMode: TextInput.Password
                                validator: RegularExpressionValidator { regularExpression: /[0-9]{0,6}/ }
                                maximumLength: 6
                                onAccepted: if (pairButton.enabled) pairButton.submit()
                            }
                            PhoneButton {
                                id: pairButton
                                primary: true
                                text: "Pair & mirror"
                                enabled: !operation.running && /^[0-9]{6}$/.test(codeField.text)
                                    && !!(root.automaticAddress || pairAddress.text.trim())
                                function submit() {
                                    root.run("pair-adb", [root.automaticAddress || pairAddress.text.trim()], codeField.text);
                                    codeField.clear();
                                }
                                onClicked: submit()
                            }
                        }

                        Detail {
                            visible: root.step === "connect"
                            text: "On Android, go back to the main Wireless debugging screen. Enter the IP address and port shown there."
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            visible: root.step === "connect"
                            DTextField {
                                id: connectionAddress
                                outlined: true
                                Layout.fillWidth: true
                                placeholderText: "Connection IP address and port"
                                onAccepted: if (connectButton.enabled) connectButton.submit()
                            }
                            PhoneButton {
                                id: connectButton
                                primary: true
                                text: "Connect & mirror"
                                enabled: !operation.running && /:\d+$/.test(connectionAddress.text.trim())
                                function submit() {
                                    root.run("connect-adb", [connectionAddress.text.trim()]);
                                }
                                onClicked: submit()
                            }
                        }

                        Repeater {
                            model: root.step && root.devices.length > 0 ? root.devices : []
                            PhoneButton {
                                required property var modelData
                                Layout.fillWidth: true
                                text: "Mirror " + modelData.name + (root.devices.length > 1 ? " · " + modelData.id : "")
                                onClicked: root.startMirror(modelData.id)
                            }
                        }

                        RowLayout {
                            visible: root.step !== ""
                            spacing: 8
                            PhoneButton {
                                text: "Back"
                                onClicked: {
                                    root.step = "";
                                    root.pairHost = "";
                                    codeField.clear();
                                    root.status = "";
                                }
                            }
                            PhoneButton {
                                visible: root.step === "pair" && !!root.automaticAddress
                                text: "Enter address"
                                onClicked: root.manualPairAddress = true
                            }
                            PhoneButton {
                                visible: root.step !== "connect"
                                text: "Already paired?"
                                onClicked: {
                                    root.step = "connect";
                                    root.status = "";
                                }
                            }
                        }
                    }
                }

                Detail {
                    text: operation.running ? "Connecting…" : root.status
                    visible: text !== ""
                }
            }
        }
    }

    function mirrorAvailableMessage() {
        return android.mirrorAvailable === false ? "Install scrcpy to enable mirroring." : "";
    }
}
