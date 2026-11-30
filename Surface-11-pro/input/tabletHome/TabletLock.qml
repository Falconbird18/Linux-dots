pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Services.Pam
import Quickshell.Io
import Quickshell.Wayland
import qs.Common
import qs.DCommon.Widgets

WlSessionLock {
    id: lock

    signal authenticated

    property bool showCredentials: false
    property string credential: ""
    property string status: ""
    property bool passwordMode: false
    property bool shifted: false
    property bool pinConfigured: false
    property int pinLength: 0
    readonly property bool busy: authentication.active || pinStatus.running || verifyPin.running || retryDelay.running

    onLockedChanged: {
        if (locked) {
            showCredentials = false;
            pinStatus.running = true;
        }
    }

    readonly property string pinHelper: decodeURIComponent(Qt.resolvedUrl("pin.py").toString().replace(/^file:\/\//, ""))

    property Process pinStatusProcess: Process {
        id: pinStatus
        command: ["python3", lock.pinHelper, "length"]
        stdout: StdioCollector { id: enrolledLength }
        onExited: code => {
            lock.pinConfigured = code === 0;
            lock.pinLength = lock.pinConfigured ? Number(enrolledLength.text.trim()) : 0;
            lock.passwordMode = !lock.pinConfigured;
        }
    }

    function submit() {
        if (!secure || busy || credential.length === 0)
            return;
        status = qsTr("Checking…");
        if (!passwordMode) {
            verifyPin.running = true;
            return;
        }
        if (!authentication.start()) {
            complete(false);
        }
    }

    function appendInput(text) {
        if (busy)
            return;
        if (passwordMode) {
            credential += text;
            return;
        }
        if (!/^[0-9]$/.test(text) || credential.length >= (pinLength || 12))
            return;
        credential += text;
        if (credential.length >= (pinLength || 6))
            submit();
    }

    function showCover() {
        if (busy)
            return;
        credential = "";
        status = "";
        shifted = false;
        passwordMode = !pinConfigured;
        showCredentials = false;
    }

    function complete(success) {
        credential = "";
        if (success && secure) {
            locked = false;
            authenticated();
            passwordMode = false;
            shifted = false;
            status = "";
        } else {
            status = qsTr("Couldn’t unlock. Try again.");
            retryDelay.restart();
        }
    }

    property Process pinProcess: Process {
        id: verifyPin
        stdinEnabled: true
        command: ["python3", lock.pinHelper, "verify"]
        onStarted: {
            write(lock.credential + "\n");
        }
        onExited: (code, exitStatus) => {
            if (code === 1 && exitStatus === 0 && !lock.pinLength && lock.credential.length < 12) {
                lock.status = qsTr("Add another digit or delete to retry.");
                retryDelay.restart();
            } else {
                lock.complete(code === 0 && exitStatus === 0);
            }
        }
    }

    property Timer retryTimer: Timer {
        id: retryDelay
        interval: 1500
    }

    property PamContext pam: PamContext {
        id: authentication
        config: "login"

        onPamMessage: {
            if (!responseRequired)
                return;
            if (responseVisible || lock.credential.length === 0) {
                abort();
                return;
            }
            respond(lock.credential);
            lock.credential = "";
        }

        onCompleted: result => lock.complete(result === PamResult.Success)
    }

    WlSessionLockSurface {
        id: surface
        color: Theme.surface

        Item {
            id: view
            anchors.fill: parent
            focus: true
            readonly property string wallpaper: surface.screen ? SessionData.getMonitorWallpaperImage(surface.screen.name) : ""
            readonly property real keySize: Math.max(42, Math.min(94, (height - 180) / 4.4, width * 0.22))
            property real progress: 0
            property real transitionVelocity: NaN
            Component.onCompleted: progress = lock.showCredentials ? 1 : 0

            function settle(velocity = NaN) {
                settleSwipe.settle(progress, lock.showCredentials ? 1 : 0, velocity);
            }

            Connections {
                target: lock
                function onShowCredentialsChanged() {
                    view.settle(view.transitionVelocity);
                    view.transitionVelocity = NaN;
                }
            }

            TabletBackdrop {
                anchors.fill: parent
                wallpaper: view.wallpaper
            }

            Rectangle {
                anchors.fill: parent
                color: "#500b1420"
            }

            TabletLockCover {
                anchors.fill: parent
                wallpaper: view.wallpaper
                z: 1
                visible: view.progress < 1
                transform: Translate { y: -view.height * view.progress }
            }

            DragHandler {
                id: swipe
                target: null
                enabled: !lock.showCredentials
                xAxis.enabled: false
                property real startProgress: 0
                property real releaseVelocity: 0
                property double lastMovement: 0

                onTranslationChanged: {
                    if (!active || view.height <= 0)
                        return;
                    const travel = centroid.scenePressPosition.y - centroid.scenePosition.y;
                    view.progress = Math.max(0, Math.min(1, startProgress + travel / view.height));
                    releaseVelocity = -centroid.velocity.y / view.height;
                    lastMovement = Date.now();
                }
                onGrabChanged: transition => {
                    if (transition === PointerDevice.GrabExclusive) {
                        settleSwipe.stop();
                        startProgress = view.progress;
                        releaseVelocity = 0;
                        lastMovement = 0;
                    } else if (transition === PointerDevice.UngrabExclusive) {
                        const velocity = Date.now() - lastMovement < 100 ? releaseVelocity : 0;
                        if (view.progress >= 0.98 || settleSwipe.project(view.progress, velocity) >= 0.30) {
                            view.transitionVelocity = velocity;
                            lock.showCredentials = true;
                        } else {
                            view.settle(velocity);
                        }
                    } else if (transition === PointerDevice.CancelGrabExclusive) {
                        view.settle();
                    }
                }
            }

            TabletMotion {
                id: settleSwipe
                target: view
                property: "progress"
            }

            Keys.onPressed: event => {
                if (lock.busy)
                    return;
                if (!lock.showCredentials) {
                    const typing = event.text && (lock.passwordMode || /^[0-9]$/.test(event.text));
                    if (typing || [Qt.Key_Return, Qt.Key_Enter, Qt.Key_Up, Qt.Key_Space].includes(event.key)) {
                        lock.showCredentials = true;
                        if (typing && event.key !== Qt.Key_Space)
                            lock.appendInput(event.text);
                        event.accepted = true;
                    }
                    return;
                }
                if (event.key === Qt.Key_Escape) {
                    lock.showCover();
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    if (lock.passwordMode)
                        lock.submit();
                } else if (event.key === Qt.Key_Backspace) {
                    lock.credential = lock.credential.slice(0, -1);
                } else if (event.text && (lock.passwordMode || /^[0-9]$/.test(event.text))) {
                    lock.appendInput(event.text);
                } else {
                    return;
                }
                event.accepted = true;
            }

            ColumnLayout {
                anchors.centerIn: parent
                spacing: 8
                visible: view.progress > 0
                enabled: lock.showCredentials && view.progress >= 1

                TabletGlyph {
                    Layout.alignment: Qt.AlignHCenter
                    glyph: "lock"
                    color: Theme.surfaceText
                    font.pixelSize: 24
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: lock.passwordMode ? qsTr("Enter account password") : qsTr("Enter PIN")
                    color: Theme.surfaceText
                    font.pixelSize: 26
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: lock.passwordMode ? 5 : Math.max(5, Math.min(13, (view.width - 240) / 12))
                    Layout.preferredHeight: 26
                    Accessible.name: qsTr("Hidden input")

                    Repeater {
                        model: lock.passwordMode ? Math.min(lock.credential.length, 20)
                            : (lock.pinLength || Math.max(6, lock.credential.length))
                        Item {
                            id: dot
                            required property int index
                            readonly property bool filled: index < lock.credential.length
                            Layout.preferredWidth: lock.passwordMode ? 12 : 18
                            Layout.preferredHeight: Layout.preferredWidth

                            Rectangle {
                                anchors.centerIn: parent
                                width: parent.width - 4
                                height: width
                                radius: width / 2
                                color: "transparent"
                                border.color: Theme.surfaceVariantText
                                visible: !dot.filled
                            }

                            DMaterialShape {
                                anchors.fill: parent
                                shape: ["circle", "cookie4", "pill", "flower", "circle", "cookie6"][dot.index % 6]
                                respectThemeShape: false
                                color: Theme.primary
                                scale: dot.filled ? 1 : 0.55
                                opacity: dot.filled ? 1 : 0
                                Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutBack } }
                                Behavior on opacity { NumberAnimation { duration: 95 } }
                            }
                        }
                    }
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: lock.status
                    color: Theme.surfaceVariantText
                    Layout.preferredHeight: 24
                }

                GridLayout {
                    Layout.alignment: Qt.AlignHCenter
                    visible: !lock.passwordMode
                    columns: 3
                    rowSpacing: 9
                    columnSpacing: 13
                    enabled: !lock.busy

                    Repeater {
                        model: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "⌫", "0"]
                        KeyButton {
                            required property string modelData
                            text: modelData
                            Accessible.name: text === "⌫" ? qsTr("Delete") : text
                            implicitWidth: view.keySize
                            implicitHeight: width
                            expandOnPress: true
                            onClicked: {
                                if (text === "⌫")
                                    lock.credential = lock.credential.slice(0, -1);
                                else
                                    lock.appendInput(text);
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.alignment: Qt.AlignHCenter
                    visible: lock.passwordMode
                    enabled: !lock.busy
                    spacing: 4

                    Repeater {
                        model: lock.shifted
                            ? ["!@#$%^&*()", "QWERTYUIOP", "ASDFGHJKL", "ZXCVBNM_+\"|~", "{}:<>?"]
                            : ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm-='\\`", "[];,./"]

                        RowLayout {
                            id: row
                            required property string modelData
                            Layout.alignment: Qt.AlignHCenter
                            spacing: 4

                            Repeater {
                                model: row.modelData.split("")
                                KeyButton {
                                    required property string modelData
                                    text: modelData
                                    implicitWidth: Math.min(46, (view.width - 60) / 12)
                                    implicitHeight: 36
                                    onClicked: lock.credential += text
                                }
                            }
                        }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        KeyButton {
                            text: lock.shifted ? qsTr("Lowercase") : qsTr("Shift")
                            onClicked: lock.shifted = !lock.shifted
                        }
                        KeyButton {
                            text: qsTr("Space")
                            onClicked: lock.credential += " "
                        }
                        KeyButton {
                            text: qsTr("Delete")
                            onClicked: lock.credential = lock.credential.slice(0, -1)
                        }
                        KeyButton {
                            text: qsTr("Unlock")
                            onClicked: lock.submit()
                        }
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 3 * view.keySize + 26

                    TextButton {
                        text: qsTr("Cancel")
                        focusPolicy: Qt.NoFocus
                        enabled: !lock.busy
                        onClicked: lock.showCover()
                    }

                    Item { Layout.fillWidth: true }

                    TextButton {
                        visible: lock.pinConfigured
                        focusPolicy: Qt.NoFocus
                        enabled: !lock.busy
                        text: lock.passwordMode ? qsTr("Use PIN") : qsTr("Use password")
                        onClicked: {
                            lock.credential = "";
                            lock.status = "";
                            lock.passwordMode = !lock.passwordMode;
                        }
                    }
                }
            }
        }
    }

    component TextButton: Button {
        id: action
        background: Item {}
        contentItem: Label {
            text: action.text
            color: Theme.surfaceText
            opacity: !action.enabled ? 0.5 : action.down ? 0.7 : 1
            font.pixelSize: 15
        }
    }

    component KeyButton: Button {
        id: key
        property bool expandOnPress: false
        scale: expandOnPress && down ? 1.12 : 1
        Behavior on scale { TabletMotion { duration: 145 } }
        focusPolicy: Qt.NoFocus
        contentItem: Label {
            text: key.text
            color: Theme.surfaceText
            font.pixelSize: key.expandOnPress ? Math.max(23, key.height * 0.36) : 15
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: height / 2
            color: key.down ? Theme.primaryContainer : Theme.withAlpha(Theme.surfaceContainerHigh, 0.86)
        }
    }
}
