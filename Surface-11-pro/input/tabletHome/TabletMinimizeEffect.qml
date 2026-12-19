pragma ComponentBehavior: Bound

import QtQuick

ShaderEffect {
    id: effect

    required property Item preview
    required property Item destination
    required property real progress
    property real previewOpacity: 1

    signal arrived
    signal finished

    readonly property vector4d startBounds: Qt.vector4d(preview.x, preview.y, preview.width, preview.height)
    readonly property vector2d endCenter: {
        // Re-map on each animation step while the home grid and dock settle.
        if (progress < 0 || !destination)
            return Qt.vector2d(width / 2, height - 52);
        const center = destination.mapToItem(effect, destination.width / 2, destination.height / 2);
        return Qt.vector2d(center.x, center.y);
    }

    mesh: Qt.size(32, 32)
    vertexShader: Qt.resolvedUrl("tablet-minimize.vert.qsb")
    opacity: previewOpacity * landingOpacity
    property real landingOpacity: 1

    onVisibleChanged: {
        if (visible) {
            landingOpacity = 1;
            frozenPreview.scheduleUpdate();
        } else {
            landingFade.stop();
        }
    }

    onProgressChanged: {
        if (visible && progress >= 1) {
            arrived();
            landingFade.restart();
        }
    }

    NumberAnimation {
        id: landingFade
        target: effect
        property: "landingOpacity"
        from: 1; to: 0; duration: 65
        onFinished: effect.finished()
    }

    property var source: ShaderEffectSource {
        id: frozenPreview
        sourceItem: effect.preview
        hideSource: effect.visible
        live: false
    }
}
