pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Common
import qs.DCommon.Common as Dux

Item {
    id: cover

    property string wallpaper

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
        enabled: cover.visible
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.surface
    }

    Image {
        anchors.fill: parent
        source: cover.wallpaper ? Paths.toFileUrl(cover.wallpaper) : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0; color: "#6b0b1420" }
            GradientStop { position: 0.53; color: "transparent" }
            GradientStop { position: 1; color: "#570b1420" }
        }
    }

    ColumnLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(28, cover.height * 0.075)
        spacing: 7

        TabletGlyph {
            Layout.alignment: Qt.AlignHCenter
            glyph: "lock"
            color: "white"
            font.pixelSize: 21
        }

        Text {
            Layout.alignment: Qt.AlignHCenter
            text: Qt.locale().toString(clock.date, "ddd, MMM d")
            color: "white"
            font.pixelSize: 19
            font.weight: Font.Medium
            style: Text.Outline
            styleColor: "#510a1120"
        }

        Text {
            Layout.alignment: Qt.AlignHCenter
            text: Qt.formatTime(clock.date, SettingsData.use24HourClock ? "HH:mm" : "h:mm")
            color: "#eeffffff"
            font.pixelSize: Math.max(58, Math.min(168, cover.height * 0.19, cover.width * 0.21))
            font.family: Dux.Fonts.sans
            font.variableAxes: ({ "ROND": 100, "wght": 600 })
            font.letterSpacing: -3
            style: Text.Outline
            styleColor: "#340a1120"
        }
    }

    Rectangle {
        anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 12 }
        width: 114
        height: 4
        radius: 2
        color: "#eeffffff"
    }
}
