import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Io
import qs.Common
import qs.Modules.Plugins

PluginSettings {
    id: settings
    pluginId: "tabletHome"

    readonly property string pinHelper: decodeURIComponent(Qt.resolvedUrl("pin.py").toString().replace(/^file:\/\//, ""))
    property string pinAction: "status"
    property bool pinConfigured: false
    property string pinMessage: ""

    Process {
        id: pinCommand
        command: ["python3", settings.pinHelper, settings.pinAction]
        stdinEnabled: settings.pinAction === "set"
        running: true
        onStarted: {
            if (settings.pinAction === "set")
                write(pinInput.text + "\n");
            pinInput.clear();
            confirmation.clear();
        }
        onExited: code => {
            if (settings.pinAction === "status") {
                settings.pinConfigured = code === 0;
            } else if (code === 0) {
                settings.pinConfigured = settings.pinAction === "set";
                settings.pinMessage = settings.pinConfigured ? qsTr("Tablet PIN saved.") : qsTr("Tablet PIN removed.");
            } else {
                settings.pinMessage = qsTr("Could not update the tablet PIN.");
            }
        }
    }

    ColumnLayout {
        width: parent.width

        function loadValue() {
            const legacyMode = settings.loadValue("alwaysShowTabletHome", false) ? "tablet-bar" : "tablet-only";
            const mode = settings.loadValue("tabletHomeMode", legacyMode);
            homeMode.currentIndex = Math.max(0, homeMode.indexOfValue(mode));
        }

        Component.onCompleted: loadValue()

        Label {
            text: qsTr("Show Tablet Home")
            color: Theme.surfaceText
        }

        ComboBox {
            id: homeMode
            Layout.fillWidth: true
            Accessible.name: qsTr("Show Tablet Home")
            textRole: "label"
            valueRole: "mode"
            model: [
                { label: qsTr("Only in tablet mode"), mode: "tablet-only" },
                { label: qsTr("Always, with the tablet bar"), mode: "tablet-bar" },
                { label: qsTr("Always, with the desktop bar"), mode: "desktop-bar" }
            ]
            onActivated: settings.saveValue("tabletHomeMode", currentValue)
        }
    }

    ToggleSetting {
        settingKey: "showAppGrid"
        label: qsTr("Show app grid")
        description: qsTr("Show app icons on Tablet Home.")
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "autoHideNavigation"
        label: qsTr("Fade the navigation bar")
        description: qsTr("Fade the bottom gesture bar after four seconds of inactivity.")
        defaultValue: true
    }

    ColumnLayout {
        width: parent.width
        spacing: 8

        Label {
            text: qsTr("Tablet lock PIN")
            font.bold: true
            color: Theme.surfaceText
        }
        Label {
            Layout.fillWidth: true
            text: qsTr("Choose 6–12 digits. You can still unlock with your Linux account password.")
            color: Theme.surfaceVariantText
            wrapMode: Text.WordWrap
        }
        TextField {
            id: pinInput
            Layout.fillWidth: true
            placeholderText: settings.pinConfigured ? qsTr("New PIN") : qsTr("PIN")
            Accessible.name: placeholderText
            echoMode: TextInput.Password
            inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhSensitiveData
            maximumLength: 12
            validator: RegularExpressionValidator { regularExpression: /[0-9]{6,12}/ }
        }
        TextField {
            id: confirmation
            Layout.fillWidth: true
            placeholderText: qsTr("Confirm PIN")
            Accessible.name: placeholderText
            echoMode: TextInput.Password
            inputMethodHints: Qt.ImhDigitsOnly | Qt.ImhSensitiveData
            maximumLength: 12
            validator: RegularExpressionValidator { regularExpression: /[0-9]{6,12}/ }
        }
        RowLayout {
            Button {
                text: qsTr("Save PIN")
                enabled: !pinCommand.running && pinInput.acceptableInput && pinInput.text === confirmation.text
                onClicked: {
                    settings.pinAction = "set";
                    pinCommand.running = true;
                }
            }
            Button {
                text: qsTr("Remove PIN")
                visible: settings.pinConfigured
                enabled: !pinCommand.running
                onClicked: {
                    settings.pinAction = "clear";
                    pinCommand.running = true;
                }
            }
        }
        Label {
            visible: text !== ""
            text: settings.pinMessage
            color: Theme.surfaceText
        }
    }
}
