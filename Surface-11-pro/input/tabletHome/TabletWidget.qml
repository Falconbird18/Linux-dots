pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
import qs.Common

Rectangle {
    id: widget

    property color tint: Theme.surfaceContainer
    property color foreground: Theme.surfaceText
    property string iconName
    property string headline
    property string detail
    property url picture
    property int headlineSize: 32

    Layout.fillWidth: true
    Layout.fillHeight: true
    Layout.minimumWidth: 0
    Layout.preferredWidth: 1
    color: tint
    radius: 31
    border.color: Theme.withAlpha(foreground, 0.16)
    clip: true

    ClippingRectangle {
        anchors.fill: parent
        radius: widget.radius
        color: "transparent"
        visible: photo.status === Image.Ready

        Image {
            id: photo
            anchors.fill: parent
            source: widget.picture
            sourceSize.width: Math.ceil(widget.width * 2)
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 16
        spacing: 4
        visible: photo.status !== Image.Ready

        TabletGlyph {
            glyph: widget.iconName
            color: widget.foreground
        }

        Item { Layout.fillHeight: true }

        Text {
            Layout.fillWidth: true
            text: widget.headline
            color: widget.foreground
            font.pixelSize: widget.headlineSize
            font.weight: Font.DemiBold
            elide: Text.ElideRight
        }

        Text {
            Layout.fillWidth: true
            visible: text !== ""
            text: widget.detail
            color: widget.foreground
            opacity: 0.82
            font.pixelSize: 13
            elide: Text.ElideRight
        }
    }
}
