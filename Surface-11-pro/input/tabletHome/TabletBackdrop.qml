pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import qs.Common

Item {
    id: backdrop

    property string wallpaper
    readonly property alias status: wallpaperImage.status

    Image {
        id: wallpaperImage
        anchors.fill: parent
        visible: false
        source: backdrop.wallpaper ? Paths.toFileUrl(backdrop.wallpaper) : ""
        sourceSize.width: 1000
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
    }

    MultiEffect {
        anchors.fill: parent
        source: wallpaperImage
        blurEnabled: true
        blur: 0.64
        blurMax: 42
        autoPaddingEnabled: false
        visible: wallpaperImage.status === Image.Ready
    }

    Rectangle {
        anchors.fill: parent
        color: wallpaperImage.status === Image.Ready ? "#24ffffff" : Theme.surface
        visible: wallpaperImage.status !== Image.Loading
    }
}
