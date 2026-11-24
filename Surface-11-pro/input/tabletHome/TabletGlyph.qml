pragma ComponentBehavior: Bound

import QtQuick
import qs.DCommon.Common as Dux

Item {
    id: symbol
    property string glyph
    property alias font: ink.font
    property alias color: ink.color
    implicitWidth: ink.font.pixelSize
    implicitHeight: implicitWidth

    Text {
        id: ink
        x: (symbol.width - width) / 2
        y: (symbol.height - height) / 2
        width: implicitWidth
        height: implicitHeight
        text: symbol.glyph
        textFormat: Text.PlainText
        font.family: Dux.Fonts.icons
        font.pixelSize: 24
        wrapMode: Text.NoWrap
        renderType: Text.QtRendering
    }
}
