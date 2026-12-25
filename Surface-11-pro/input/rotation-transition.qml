pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: scene

    readonly property string folder: Quickshell.env("SURFACE_ROTATION_FOLDER")
    readonly property int angle: Number(Quickshell.env("SURFACE_ROTATION_ANGLE"))
    readonly property bool quarterTurn: Math.abs(angle) === 90
    readonly property var targetScreen: Quickshell.screens.find(output =>
        output.name === Quickshell.env("SURFACE_ROTATION_PANEL")) ?? null
    property bool committed: false

    FileView {
        id: readyMarker
        path: scene.folder + "/ready"
        printErrors: false
    }

    FileView {
        path: scene.folder + "/state"
        preload: true
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            if (!scene.committed && text().trim() === "rotated") {
                scene.committed = true;
                if (!scene.quarterTurn || overlay.axisChanged)
                    sweep.start();
                else
                    configureDeadline.start();
            }
        }
    }

    Timer {
        id: configureDeadline
        interval: 450
        onTriggered: sweep.start()
    }

    Timer {
        interval: 1900
        running: true
        onTriggered: Qt.quit()
    }

    PanelWindow {
        id: overlay

        screen: scene.targetScreen
        visible: scene.targetScreen !== null && snapshot.status === Image.Ready
        focusable: false
        anchors { top: true; right: true; bottom: true; left: true }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-rotation"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}
        color: "transparent"

        property int originalWidth: 0
        property int originalHeight: 0
        property real progress: 0
        readonly property bool axisChanged: originalWidth > 0 && ((width > height) !== (originalWidth > originalHeight))
        onAxisChangedChanged: {
            if (axisChanged && scene.committed && configureDeadline.running) {
                configureDeadline.stop();
                sweep.start();
            }
        }

        Item {
            id: frame
            anchors.fill: parent
            clip: true

            Image {
                id: snapshot
                anchors.centerIn: parent
                width: overlay.originalWidth || overlay.width
                height: overlay.originalHeight || overlay.height
                source: "file://" + scene.folder + "/screen.png"
                fillMode: Image.Stretch
                smooth: true
                readonly property bool rotated: scene.quarterTurn ? overlay.axisChanged : scene.committed
                rotation: rotated ? scene.angle * (1 - overlay.progress) : 0
                scale: {
                    if (!rotated || width < 1 || height < 1)
                        return 1;
                    const radians = rotation * Math.PI / 180;
                    const cosine = Math.abs(Math.cos(radians));
                    const sine = Math.abs(Math.sin(radians));
                    const viewportWidth = overlay.width + 2;
                    const viewportHeight = overlay.height + 2;
                    return Math.max((viewportWidth * cosine + viewportHeight * sine) / width,
                                    (viewportWidth * sine + viewportHeight * cosine) / height);
                }
            }
        }

        FrameAnimation {
            running: snapshot.status === Image.Ready && overlay.visible && overlay.originalWidth === 0
            onTriggered: {
                if (currentFrame < 3 || overlay.width < 1 || overlay.height < 1)
                    return;
                overlay.originalHeight = overlay.height;
                overlay.originalWidth = overlay.width;
                readyMarker.setText("ready");
            }
        }

        NumberAnimation {
            id: reveal
            target: frame
            property: "opacity"
            to: 0
            duration: 125
            onFinished: Qt.quit()
        }

        TabletMotion {
            id: sweep
            target: overlay
            property: "progress"
            from: 0
            to: 1
            duration: 270
            onFinished: reveal.start()
        }
    }
}
