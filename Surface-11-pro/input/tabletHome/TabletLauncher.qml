pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Common

ColumnLayout {
    id: launcher
    required property Item home
    signal dismissRequested()

    function focusSearch() {
        drawerSearch.forceActiveFocus();
    }
    readonly property int iconsPerRow: Math.max(3, Math.min(6, Math.floor(width / 98)))
    visible: home.panel === "launcher"
    Layout.alignment: Qt.AlignHCenter
    Layout.fillHeight: true
    spacing: 8

    TextField {
        id: drawerSearch
        Layout.fillWidth: true
        Layout.preferredHeight: 56
        text: home.query
        placeholderText: qsTr("Search apps")
        Accessible.name: placeholderText
        color: Theme.surfaceText
        placeholderTextColor: Theme.surfaceVariantText
        leftPadding: 52
        rightPadding: 22
        onTextEdited: home.query = text
        onAccepted: {
            if (home.query.trim() && home.libraryApps.length) {
                home.dismissPanel();
                home.launch(home.libraryApps[0]);
            }
        }
        Keys.onEscapePressed: launcher.dismissRequested()

        background: Rectangle {
            radius: height / 2
            color: Theme.surfaceContainerHigh
        }

        TabletGlyph {
            anchors { left: parent.left; leftMargin: 16; verticalCenter: parent.verticalCenter }
            glyph: "search"
            color: Theme.surfaceVariantText
        }
    }

    Repeater {
        model: 2

        RowLayout {
            id: recentRow
            required property int index
            readonly property int start: index * launcher.iconsPerRow
            visible: !home.query.trim() && home.recentApps.length > start
            Layout.alignment: Qt.AlignHCenter
            spacing: 7

            Repeater {
                model: recentRow.visible
                    ? home.recentApps.slice(recentRow.start, recentRow.start + launcher.iconsPerRow) : []

                TabletAppTile {
                    id: recentTile
                    required property var modelData
                    Layout.preferredWidth: Math.floor(launcher.width / launcher.iconsPerRow) - 7
                    Layout.preferredHeight: 96
                    app: modelData
                    onClicked: {
                        const origin = home.iconBounds(recentTile.iconBadge);
                        home.dismissPanel();
                        home.launch(modelData, origin);
                    }
                }
            }
        }
    }

    Item {
        visible: !home.query.trim()
        Layout.fillHeight: true
    }

    ListView {
        id: searchResults
        visible: !!home.query.trim()
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        spacing: 4
        model: visible ? home.libraryApps : []
        onModelChanged: positionViewAtBeginning()

        delegate: Button {
            id: result
            required property var modelData
            width: searchResults.width
            height: 54
            Accessible.name: modelData.name

            background: Rectangle {
                radius: 14
                color: result.down || result.visualFocus ? Theme.surfaceContainerHighest : Theme.surfaceContainer
            }

            contentItem: RowLayout {
                spacing: 12
                Image {
                    id: resultIcon
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                    fillMode: Image.PreserveAspectFit
                    source: Paths.getAppIcon(result.modelData.id, result.modelData)
                }
                Text {
                    Layout.fillWidth: true
                    text: result.modelData.name
                    color: Theme.surfaceText
                    elide: Text.ElideRight
                    font.pixelSize: 17
                }
            }

            onClicked: {
                const origin = home.iconBounds(resultIcon);
                home.dismissPanel();
                home.launch(modelData, origin);
            }
        }

        Text {
            anchors.centerIn: parent
            visible: searchResults.count === 0
            text: qsTr("No matching apps")
            color: Theme.surfaceText
        }
    }
}
