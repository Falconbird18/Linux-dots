pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Common

Item {
    id: root

    required property var targetScreen
    required property string eligibilityPath
    required property bool unlocked

    readonly property bool eligible: unlocked && targetScreen !== null &&
        eligibility.loaded && eligibility.text().trim() === "1"
    property bool fieldActive: false
    property int generation: 0
    property int purpose: 0
    property int shift: 0
    property bool symbols: false
    readonly property bool numeric: [2, 3, 4, 9].includes(purpose)
    readonly property bool address: purpose === 5 || purpose === 6
    readonly property real rowHeight: Math.round(Math.max(36, Math.min(62, (targetScreen?.height ?? 720) * 0.071)))
    readonly property string enterLabel: purpose === 5 ? qsTr("Go") : qsTr("Enter")

    function key(label, action, weight = 1, role = "letter") {
        return {label, action, weight, role};
    }

    function characters(values) {
        return Array.from(values, char => {
            const text = shift && !symbols && !numeric ? char.toUpperCase() : char;
            return key(text, "t" + text);
        });
    }

    readonly property var rows: {
        const backspace = key("⌫", "kbackspace", 1.42, "control");
        const enter = key(enterLabel, "kenter", 1.75, "primary");
        const left = key("←", "kleft", 1, "control");
        const right = key("→", "kright", 1, "control");
        const space = key(qsTr("Space"), "t ", 5.6, "space");
        const layer = key(symbols ? "ABC" : "?123", "symbols", 1.45, "control");
        const shiftKey = key(shift === 2 ? "⇪" : "⇧", "shift", 1.5, shift ? "selected" : "control");
        if (numeric) {
            const extras = purpose === 4 ? "*0#" : purpose === 3 ? "−0." : "0";
            return [characters("123"), characters("456"), characters("789"),
                    characters(extras).map(item => item.label === "−" ? key("−", "t-") : item),
                    [left, backspace, enter, right]];
        }
        if (symbols) {
            return [characters("1234567890").concat(backspace),
                    characters("@#$%&-+()="),
                    characters("[]{}<>/\\|"),
                    characters("~`^*_:;!?"),
                    [layer, left, key(",", "t,"), space, key(".", "t."), right, enter]];
        }
        return [
            characters("1234567890").concat(backspace),
            characters("qwertyuiop"),
            characters("asdfghjkl").concat(key("’", "t'")),
            [shiftKey].concat(characters("zxcvbnm"), key(",", "t,"), key(".", "t.")),
            [layer, key("⇥", "ktab", 1, "control"), left,
             key(address ? "@" : ",", address ? "t@" : "t,"), space,
             key(purpose === 5 ? ".com" : ".", purpose === 5 ? "t.com" : "t."),
             right, enter]
        ];
    }

    function press(action) {
        if (!panel.visible)
            return;
        if (action === "shift") {
            shift = (shift + 1) % 3;
        } else if (action === "symbols") {
            symbols = !symbols;
            shift = 0;
        } else {
            backend.write(generation + " " + action + "\n");
            if (action.startsWith("t") && shift === 1)
                shift = 0;
        }
    }

    function accessibleLabel(spec) {
        switch (spec.action) {
        case "kbackspace": return qsTr("Backspace");
        case "kleft": return qsTr("Move cursor left");
        case "kright": return qsTr("Move cursor right");
        case "ktab": return qsTr("Tab");
        case "shift": return shift === 2 ? qsTr("Caps lock") : qsTr("Shift");
        case "symbols": return symbols ? qsTr("Letters") : qsTr("Numbers and symbols");
        default: return spec.action === "t'" ? qsTr("Apostrophe") : spec.label;
        }
    }

    FileView {
        id: eligibility
        path: root.eligibilityPath
        preload: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.eligibilityPath !== "" && !eligibility.loaded
        onTriggered: eligibility.reload()
    }

    onEligibleChanged: {
        if (eligible)
            backend.running = true;
        else {
            fieldActive = false;
            backend.running = false;
            retry.stop();
        }
    }

    Component.onCompleted: {
        if (eligible)
            backend.running = true;
    }

    Timer {
        id: retry
        interval: 3000
        onTriggered: {
            if (root.eligible)
                backend.running = true;
        }
    }

    Process {
        id: backend
        command: [Quickshell.env("HOME") + "/.local/lib/surface11/keyboard/wayland-keyboard"]
        stdinEnabled: true
        onRunningChanged: {
            if (!running) {
                root.fieldActive = false;
                if (root.eligible)
                    retry.restart();
            }
        }
        stdout: SplitParser {
            onRead: line => {
                const match = /^(0|1) (\d+) (\d+)$/.exec(line);
                if (!match || !root.eligible)
                    return;
                const nextGeneration = Number(match[2]);
                if (nextGeneration !== root.generation) {
                    root.symbols = false;
                    root.shift = 0;
                }
                root.generation = nextGeneration;
                root.purpose = Number(match[3]);
                root.fieldActive = match[1] === "1";
            }
        }
        stderr: SplitParser {
            onRead: line => console.warn("Surface keyboard:", line)
        }
    }

    PanelWindow {
        id: panel
        screen: root.targetScreen
        visible: root.eligible && root.fieldActive && backend.running
        anchors { left: true; right: true; bottom: true }
        implicitHeight: keys.implicitHeight + 20
        exclusiveZone: implicitHeight
        color: "transparent"
        WlrLayershell.namespace: "surface11-tablet-keyboard"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Rectangle {
            anchors.fill: parent
            radius: 26
            bottomLeftRadius: 0
            bottomRightRadius: 0
            color: Theme.surfaceContainer
        }

        ColumnLayout {
            id: keys
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: 10
            width: Math.max(0, Math.min(parent.width - 20, root.numeric ? 530 : 1240))
            spacing: 5

            Repeater {
                model: root.rows
                delegate: RowLayout {
                    required property var modelData
                    id: keyRow
                    Layout.fillWidth: true
                    spacing: 5
                    Repeater {
                        model: keyRow.modelData
                        delegate: Button {
                            id: cap
                            required property var modelData
                            readonly property bool accent: modelData.role === "primary" || modelData.role === "selected"
                            property bool repeated: false
                            property int pressedGeneration: -1
                            readonly property bool sameField: pressedGeneration === root.generation
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            Layout.preferredWidth: modelData.weight * 44
                            Layout.preferredHeight: root.rowHeight
                            horizontalPadding: 2
                            text: modelData.label
                            focusPolicy: Qt.NoFocus
                            Accessible.name: root.accessibleLabel(modelData)

                            onPressed: {
                                pressedGeneration = root.generation;
                                repeated = false;
                            }
                            onClicked: {
                                if (!repeated && sameField)
                                    root.press(modelData.action);
                            }

                            Timer {
                                id: hold
                                interval: 430
                                running: cap.down && cap.sameField && panel.visible && cap.modelData.action === "kbackspace"
                                onTriggered: {
                                    cap.repeated = true;
                                    root.press(cap.modelData.action);
                                }
                            }
                            Timer {
                                interval: 65
                                repeat: true
                                running: cap.repeated && cap.down && cap.sameField && panel.visible
                                onTriggered: root.press(cap.modelData.action)
                            }

                            background: Rectangle {
                                radius: cap.down ? 9 : (cap.modelData.role === "space" ? 24 : 15)
                                color: cap.accent ? Theme.primary
                                    : cap.down ? Theme.surfaceContainerHighest
                                    : cap.modelData.role === "control" ? Theme.surfaceContainerHigh : Theme.surface
                                opacity: cap.down && cap.accent ? 0.82 : 1
                                Behavior on radius { NumberAnimation { duration: 110 } }
                                Behavior on color { ColorAnimation { duration: 110 } }
                            }
                            contentItem: Text {
                                text: cap.text
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                color: cap.accent ? Theme.primaryText : Theme.surfaceText
                                font.pixelSize: cap.text.length > 2 ? 14 : 23
                                font.weight: cap.accent ? Font.DemiBold : Font.Medium
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 10
                            }
                        }
                    }
                }
            }
        }
    }
}
