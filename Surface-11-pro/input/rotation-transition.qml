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
        interval: 110
        onTriggered: sweep.start()
    }

    Timer {
        interval: 1450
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
            anchors.fill: parent
            clip: true
            opacity: 1 - Math.max(0, (overlay.progress - 0.50) / 0.50)

            Rectangle {
                anchors.fill: parent
                color: "#151820"
            }

            Image {
                anchors.fill: parent
                source: snapshot.source
                fillMode: Image.PreserveAspectCrop
                opacity: 0.23
                smooth: true
            }

            Image {
                id: snapshot
                anchors.centerIn: parent
                width: overlay.originalWidth || overlay.width
                height: overlay.originalHeight || overlay.height
                source: "file://" + scene.folder + "/screen.png"
                fillMode: Image.Stretch
                smooth: true
                rotation: (overlay.axisChanged || scene.committed ? scene.angle : 0) * (1 - overlay.progress)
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

        TabletMotion {
            id: sweep
            target: overlay
            property: "progress"
            from: 0
            to: 1
            duration: 380
            onFinished: Qt.quit()
        }
    }
}
