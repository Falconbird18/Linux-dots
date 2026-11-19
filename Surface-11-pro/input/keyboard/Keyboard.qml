pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    property bool active: false
    property bool hidden: false
    property bool secure: false
    property bool numeric: false
    property bool symbols: false
    property bool shift: false
    property bool capsLock: false
    property double lastShiftTap: 0
    property string prefix: ""
    property var palette: ({})
    readonly property color surface: palette.surface ?? "#191b23"
    readonly property color keyColor: palette.key ?? "#303340"
    readonly property color ink: palette.ink ?? "#e8e8f3"
    readonly property color accent: palette.accent ?? "#c4c5ff"
    readonly property color accentInk: palette.accentInk ?? "#24245a"
    readonly property var panelScreen: Quickshell.screens.find(screen => screen.name === "eDP-1") ?? null
    readonly property var letterRows: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    readonly property var symbolRows: ["1234567890", "@#$%&-+()", "!?/:;*=_'"]
    readonly property var numberRows: ["123", "456", "789", "-0."]
    readonly property var suggestions: secure || numeric || prefix.length < 2 ? [] : complete(prefix)

    function complete(word) {
        const lower = word.toLowerCase();
        const words = dictionary.words;
        let left = 0;
        let right = words.length;
        while (left < right) {
            const mid = (left + right) >> 1;
            if (words[mid] < lower)
                left = mid + 1;
            else
                right = mid;
        }
        const results = [];
        for (let i = left; i < words.length && words[i].startsWith(lower) && results.length < 3; i++) {
            if (words[i].length > lower.length)
                results.push(word[0] !== lower[0] ? words[i][0].toUpperCase() + words[i].slice(1) : words[i]);
        }
        return results;
    }

    function type(text) {
        backend.write("t " + text + "\n");
        if (!secure)
            prefix = /^[a-z]$/i.test(text) ? (prefix + text).slice(-40) : "";
        if (!capsLock) {
            shift = false;
            lastShiftTap = 0;
        }
    }

    function toggleShift() {
        const now = Date.now();
        if (capsLock) {
            capsLock = false;
            shift = false;
            lastShiftTap = 0;
        } else if (shift && now - lastShiftTap <= 450) {
            capsLock = true;
            lastShiftTap = 0;
        } else {
            shift = !shift;
            lastShiftTap = shift ? now : 0;
        }
    }

    function command(name) {
        backend.write(name + "\n");
        // Cursor moves and deletion can invalidate the prefix stored here.
        prefix = "";
    }

    Process {
        id: backend
        running: true
        stdinEnabled: true
        command: [Quickshell.shellDir + "/keyboard"]
        onExited: Qt.quit()
        stdout: SplitParser {
            onRead: line => {
                const [kind, active, secure, numeric, newField] = line.trim().split(" ");
                if (kind !== "state")
                    return;
                if (newField === "1" || active !== "1") {
                    root.prefix = "";
                    root.hidden = false;
                    root.shift = false;
                    root.capsLock = false;
                    root.lastShiftTap = 0;
                    root.symbols = false;
                }
                root.secure = secure === "1";
                if (root.secure)
                    root.prefix = "";
                root.numeric = numeric === "1";
                root.active = active === "1";
            }
        }
    }

    FileView {
        id: paletteFile
        path: Quickshell.env("XDG_RUNTIME_DIR") + "/surface11-keyboard-palette-" + Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")
        preload: true
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try { root.palette = JSON.parse(text()); }
            catch (error) { console.warn("Tablet keyboard theme could not be read:", error); }
        }
    }

    Timer {
        interval: 1500
        repeat: true
        running: !paletteFile.loaded
        onTriggered: paletteFile.reload()
    }

    FileView {
        id: dictionary
        path: "/usr/share/hunspell/en_US.dic"
        preload: true
        printErrors: false
        readonly property var words: {
            const common = "about above across after again almost already always another around available beautiful because before believe better between birthday browser calendar camera change children choose coffee comfortable coming computer control could different dinner during easier enough evening everyone example favorite finally finish folder forward friend future getting going good great happy having hello helpful home house however important information installed keyboard later library listen little local looking lunch meeting message morning music never nothing number often open other outside people picture place please portrait possible present probably quick really remember return right schedule screen search second settings should simple something sometimes sounds standard start still surface switch tablet thank thanks their there these thing think this those through ticket time today together tomorrow tonight touch trying under update using usually very video volume waiting want weather week welcome where which while window without working workspace world would write yesterday young your".split(" ");
            if (!loaded)
                return common.sort();
            const entries = text().split(/\r?\n/).map(line => line.split(/[\/\s]/, 1)[0].toLowerCase());
            return [...new Set([...common, ...entries.filter(word => /^[a-z]{3,24}$/.test(word))])].sort();
        }
    }

    PanelWindow {
        id: panel
        screen: root.panelScreen
        visible: root.active && !root.hidden && root.panelScreen !== null
        anchors { left: true; right: true; bottom: true }
        implicitHeight: root.panelScreen && root.panelScreen.height < 700 ? 258 : 316
        color: root.surface
        exclusionMode: ExclusionMode.Auto
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-dux-keyboard"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Rectangle {
            // Keep a softly separated edge against both dark and light apps.
            anchors { left: parent.left; right: parent.right; top: parent.top }
            height: 1
            color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.19)
        }

        ColumnLayout {
            anchors { top: parent.top; bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; margins: 11 }
            width: Math.min(parent.width - 24, root.numeric ? 470 : 1050)
            spacing: 7

            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                spacing: 7

                Key {
                    text: "‹"
                    Accessible.name: qsTr("Cursor left")
                    utility: true
                    onClicked: root.command("left")
                }
                Key {
                    text: "›"
                    Accessible.name: qsTr("Cursor right")
                    utility: true
                    onClicked: root.command("right")
                }

                Repeater {
                    model: 3
                    delegate: Key {
                        required property int index
                        readonly property string suggestion: root.suggestions[index] ?? ""
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        Layout.minimumWidth: 0
                        Layout.preferredHeight: 39
                        text: suggestion
                        enabled: suggestion !== ""
                        prediction: true
                        opacity: enabled ? 1 : 0
                        onClicked: root.type(suggestion.slice(root.prefix.length) + " ")
                    }
                }

                Key {
                    text: "⌄"
                    Accessible.name: qsTr("Hide keyboard")
                    utility: true
                    onClicked: {
                        root.prefix = "";
                        root.hidden = true;
                    }
                }
            }

            Repeater {
                model: root.numeric ? root.numberRows : root.symbols ? root.symbolRows : root.letterRows
                RowLayout {
                    id: keyboardRow
                    required property string modelData
                    required property int index
                    readonly property bool hasModifiers: !root.numeric && index === 2

                    Layout.fillHeight: true
                    Layout.fillWidth: true
                    Layout.leftMargin: !root.numeric && !root.symbols && index === 1 ? 24 : 0
                    Layout.rightMargin: Layout.leftMargin
                    spacing: 7

                    Key {
                        visible: keyboardRow.hasModifiers && !root.symbols
                        text: root.capsLock ? "⇪" : "⇧"
                        Accessible.name: root.capsLock ? qsTr("Caps lock on") : qsTr("Shift")
                        Layout.preferredWidth: 68
                        Layout.fillHeight: true
                        utility: true
                        emphasized: root.shift
                        onClicked: root.toggleShift()
                    }

                    Repeater {
                        model: keyboardRow.modelData.split("")
                        Key {
                            required property string modelData
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.minimumWidth: 0
                            Layout.preferredWidth: 1
                            text: root.shift && !root.symbols && !root.numeric ? modelData.toUpperCase() : modelData
                            onClicked: root.type(text)
                        }
                    }

                    Key {
                        visible: keyboardRow.hasModifiers || (root.numeric && keyboardRow.index === 3)
                        text: "⌫"
                        Accessible.name: qsTr("Backspace")
                        Layout.preferredWidth: 68
                        Layout.fillHeight: true
                        utility: true
                        autoRepeat: true
                        onClicked: root.command("backspace")
                    }
                }
            }

            RowLayout {
                Layout.fillHeight: true
                Layout.fillWidth: true
                spacing: 7

                Key {
                    visible: !root.numeric
                    text: root.symbols ? qsTr("ABC") : qsTr("?123")
                    Layout.preferredWidth: 76
                    Layout.fillHeight: true
                    utility: true
                    onClicked: {
                        root.shift = false;
                        root.capsLock = false;
                        root.lastShiftTap = 0;
                        root.symbols = !root.symbols;
                    }
                }
                Key {
                    visible: !root.numeric
                    text: ","
                    Layout.fillHeight: true
                    onClicked: root.type(",")
                }
                Key {
                    visible: !root.numeric
                    text: qsTr("Space")
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    onClicked: root.type(" ")
                }
                Key {
                    visible: !root.numeric
                    text: "."
                    Layout.fillHeight: true
                    onClicked: root.type(".")
                }
                Key {
                    text: "↵"
                    Accessible.name: qsTr("Enter")
                    Layout.fillWidth: root.numeric
                    Layout.preferredWidth: 82
                    Layout.fillHeight: true
                    emphasized: true
                    onClicked: root.command("enter")
                }
            }
        }
    }

    component Key: Button {
        id: key
        property bool emphasized: false
        property bool utility: false
        property bool prediction: false
        implicitWidth: 49
        implicitHeight: 38
        padding: 4
        focusPolicy: Qt.NoFocus
        opacity: enabled ? 1 : 0.36

        contentItem: Text {
            text: key.text
            font.pixelSize: key.prediction ? 15 : 21
            font.weight: Font.DemiBold
            color: key.emphasized || key.down ? root.accentInk : root.ink
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        background: Rectangle {
            radius: key.down ? 10 : key.prediction ? height / 2 : 16
            color: key.emphasized || key.down ? root.accent
                : key.utility ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.19)
                : root.keyColor
            Behavior on radius { NumberAnimation { duration: 100 } }
        }
    }
}
