pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell.Widgets
import qs.Common
import qs.Services
import qs.Modules.Plugins
import "../tabletHome" as Tablet

DesktopPluginComponent {
    id: root
    minWidth: 160
    minHeight: 110
    implicitWidth: 280
    implicitHeight: 180

    readonly property var weather: WeatherService.weather

    Component.onCompleted: WeatherService.addRef()
    Component.onDestruction: WeatherService.removeRef()

    Tablet.TabletWidget {
        anchors.fill: parent
        tint: Theme.surfaceContainerHigh
        iconName: root.weather.available ? WeatherService.getWeatherIcon(root.weather.wCode, root.weather.isDay) : "cloud"
        headline: root.weather.available ? WeatherService.currentTempText() : qsTr("Weather")
        detail: root.weather.available ? WeatherService.getWeatherCondition(root.weather.wCode) : qsTr("Unavailable")
    }
}
