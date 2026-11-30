pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Common

ClippingRectangle {
    id: thumbnail
    required property Item home
    required property var window
    readonly property var savedPreview: thumbnail.home.windowPreviewCache[window?.address] ?? null
    readonly property bool offWorkspace: window?.workspace?.id !== window?.monitor?.activeWorkspace?.id
    readonly property bool showSaved: savedImage.status === Image.Ready && !capture.hasContent
    readonly property bool hasContent: capture.hasContent || showSaved
    readonly property size captureSize: showSaved ? savedPreview.size : capture.sourceSize
    property bool crop: false
    color: Theme.surfaceContainerHigh
    radius: 10
    antialiasing: true

    ScreencopyView {
        id: capture
        anchors.centerIn: parent
        readonly property real cropScale: thumbnail.crop && sourceSize.width > 0 && sourceSize.height > 0
            ? Math.max(thumbnail.width / sourceSize.width, thumbnail.height / sourceSize.height) : 0
        width: cropScale ? sourceSize.width * cropScale : thumbnail.width
        height: cropScale ? sourceSize.height * cropScale : thumbnail.height
        opacity: thumbnail.showSaved ? 0.001 : 1
        captureSource: thumbnail.home.canCaptureOverviewWindows ? thumbnail.window?.wayland ?? null : null
        live: !thumbnail.offWorkspace

        onHasContentChanged: {
            if (hasContent && thumbnail.crop)
                thumbnail.home.rememberWindowPreview(thumbnail.window, capture, false);
        }
    }

    Image {
        id: savedImage
        anchors.fill: parent
        fillMode: thumbnail.crop ? Image.PreserveAspectCrop : Image.PreserveAspectFit
        source: thumbnail.savedPreview?.image?.source ?? ""
        visible: thumbnail.showSaved
    }

    Image {
        anchors.centerIn: parent
        width: Math.min(64, parent.width / 3)
        height: width
        fillMode: Image.PreserveAspectFit
        source: visible ? thumbnail.home.windowIcon(thumbnail.window) : ""
        visible: !thumbnail.hasContent
    }
}
