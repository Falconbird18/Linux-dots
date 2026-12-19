pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Common
import qs.Modules.Plugins
import qs.Services

DesktopPluginComponent {
    id: root

    property var screen: null
    property bool exitingEdit: false
    readonly property var controller: PluginService.pluginDaemonInstances[pluginId] ?? null
    readonly property bool tabletView: !lockScreen && !!controller && screen === controller.tabletScreen
        && !DesktopWidgetRegistry.editing
    readonly property bool editingApps: tabletView && controller.editing
    readonly property bool showGrid: !lockScreen && !!controller && controller.available
        && !(tabletView && controller.library)
    readonly property var activeGrid: pages.currentItem?.item?.iconGrid ?? null
    readonly property int requestedPageCount: (editingApps || (tabletView && controller?.dragSource))
        ? controller.editablePages : (controller?.pageCount ?? 0)

    onRequestedPageCountChanged: syncPageCount()

    ListModel { id: appPages }

    function syncPageCount() {
        while (appPages.count < requestedPageCount)
            appPages.append({});
        if (appPages.count > requestedPageCount)
            appPages.remove(requestedPageCount, appPages.count - requestedPageCount);
    }

    readonly property int gridStep: Math.max(1, SessionData.getWidgetGridSetting(false,
        SettingsData.getScreenDisplayName(screen), "size", 40))

    minWidth: 280
    minHeight: 240
    implicitWidth: 840
    implicitHeight: 320

    onTabletViewChanged: {
        if (tabletView)
            controller.registerAppGrid(root);
        else
            controller?.unregisterAppGrid(root);
    }
    Component.onCompleted: {
        syncPageCount();
        if (tabletView)
            controller.registerAppGrid(root);
    }
    Component.onDestruction: controller?.unregisterAppGrid(root)

    function fillWidth() {
        if (!screen || !instanceId || DesktopWidgetRegistry.editing)
            return false;
        const key = instanceConfig.syncPositionAcrossScreens ? "_synced" : SettingsData.getScreenDisplayName(screen);
        SessionData.updateDesktopWidgetInstancePosition(instanceId, key, {
            x: 0, anchorX: undefined, width: Math.max(screen.width, screen.height)
        });
        return true;
    }

    function dropSlot(position) {
        const grid = activeGrid;
        if (pages.contentItem.moving || (tabletView && pages.currentIndex !== controller.homePage))
            return -1;
        if (!grid || !showGrid)
            return -1;
        const local = mapOutputTo(grid, position);
        if (!grid.contains(local))
            return -1;
        const index = Math.floor(local.y / grid.cellHeight) * grid.columns + Math.floor(local.x / grid.cellWidth);
        return index < controller.pageSize ? pages.currentIndex * controller.pageSize + index : -1;
    }

    function outputOrigin() {
        // DMS positions the widget surface with layer-shell margins. Qt's global
        // mapping can omit those margins on Wayland.
        const geometry = parent?.geometry;
        if (geometry)
            return Qt.point(geometry.widgetX, geometry.widgetY);
        const corner = mapToGlobal(0, 0);
        return Qt.point(corner.x - (controller.monitor?.x ?? 0), corner.y - (controller.monitor?.y ?? 0));
    }

    function mapOutputTo(item, position) {
        const origin = outputOrigin();
        return item.mapFromItem(root, position.x - origin.x, position.y - origin.y);
    }

    function mapToOutput(item, x, y) {
        const origin = outputOrigin();
        const local = item.mapToItem(root, x, y);
        return Qt.point(origin.x + local.x, origin.y + local.y);
    }

    function pageAt(position) {
        if (!pageDots.visible)
            return -1;
        const local = mapOutputTo(pageDots, position);
        const dot = pageDots.childAt(local.x, local.y);
        return dot?.index ?? -1;
    }

    function pageDirection(position) {
        if (!screen)
            return 0;
        const { x, y } = position;
        if (x < 0 || x > screen.width || y < 0 || y > screen.height)
            return 0;
        return x < 30 ? -1 : x > screen.width - 30 ? 1 : 0;
    }

    function prepareEditExit(index) {
        exitingEdit = true;
        pages.contentItem.cancelFlick();
        pages.setCurrentIndex(index);
        pages.contentItem.positionViewAtIndex(index, ListView.Beginning);
        controller.homePage = index;
        Qt.callLater(completeEditExit);
    }

    function completeEditExit() {
        if (pages.count > 0) {
            pages.contentItem.forceLayout();
            pages.contentItem.positionViewAtIndex(pages.currentIndex, ListView.Beginning);
        }
        exitingEdit = false;
    }

    function showPageImmediately(index) {
        if (index < 0 || index >= pages.count || index === pages.currentIndex)
            return;
        controller.homePage = index;
        pages.contentItem.cancelFlick();
        pages.contentItem.forceLayout();
        pages.contentItem.positionViewAtIndex(index, ListView.Beginning);
    }

    function syncPage() {
        if (!exitingEdit && tabletView && pages.count > 0)
            pages.currentIndex = Math.min(controller.homePage, pages.count - 1);
    }

    Connections {
        target: root.tabletView ? root.controller : null
        function onHomePageChanged() { root.syncPage(); }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        visible: root.showGrid
        enabled: !DesktopWidgetRegistry.editing

        SwipeView {
            id: pages
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            interactive: !root.exitingEdit && root.controller?.dragSource === "" && !root.controller?.minimizingWindow
                && !root.controller?.restoringWindow
            Binding {
                target: pages.contentItem
                property: "highlightMoveDuration"
                value: 0
                when: root.exitingEdit
            }

            Connections {
                target: pages.contentItem
                function onMovingChanged() {
                    if (!pages.contentItem.moving && root.controller?.dragSource)
                        root.controller.updateDropTarget();
                }
            }
            onCountChanged: Qt.callLater(root.syncPage)
            onCurrentIndexChanged: {
                if (!root.exitingEdit && root.tabletView && currentIndex >= 0 && currentIndex < count)
                    root.controller.homePage = currentIndex;
            }

            Repeater {
                model: appPages

                Loader {
                    id: page
                    required property int index
                    active: SwipeView.isCurrentItem || SwipeView.isNextItem || SwipeView.isPreviousItem
                        || (root.tabletView && root.controller?.dragSource === "home"
                            && Math.floor(root.controller.dragIndex / root.controller.pageSize) === index)

                    sourceComponent: Item {
                        readonly property alias iconGrid: grid

                        Grid {
                            id: grid

                            // Size each icon slot in whole DMS grid tracks while retaining existing page slots.
                            readonly property int rows: root.controller?.gridRows ?? 2
                            columns: root.controller?.gridColumns ?? 6
                            readonly property real cellWidth: trackSize(parent.width, columns)
                            readonly property real cellHeight: trackSize(parent.height, rows)
                            width: columns * cellWidth
                            height: rows * cellHeight
                            x: Math.floor((parent.width - width) / (2 * root.gridStep)) * root.gridStep
                            y: Math.floor((parent.height - height) / (2 * root.gridStep)) * root.gridStep

                            function trackSize(extent, count) {
                                const available = extent / count;
                                const tracks = Math.floor(available / root.gridStep);
                                return tracks > 0 ? tracks * root.gridStep : available;
                            }

                            function tileAt(index) { return homeTiles.itemAt(index); }

                            Repeater {
                                id: homeTiles
                                model: root.controller?.pageSize ?? 0

                                TabletAppTile {
                                    id: tile
                                    required property int index
                                    readonly property int slot: page.index * (root.controller?.pageSize ?? 0) + index
                                    width: grid.cellWidth
                                    height: grid.cellHeight
                                    compact: height < 52
                                    app: root.controller?.byId[root.controller.displaySlots[slot]] ?? null
                                    allowEmptyInput: root.tabletView
                                    emptyTarget: root.editingApps || (root.tabletView && !!root.controller?.dragSource)
                                    selected: root.tabletView && (root.controller?.selected === slot
                                        || root.controller?.dragHomeTarget === slot)
                                    displaced: root.tabletView && !!root.controller?.dragSource
                                        && app?.id === root.controller.dragId
                                    wiggle: root.editingApps && root.controller?.dragSource === "" && !!app
                                    wigglePhase: index % 3
                                    showRemove: wiggle

                                    onAppChanged: {
                                        if (!app || !root.tabletView || !root.controller?.dragSource || displaced)
                                            return;
                                        const previous = root.controller.previousDragSlots.indexOf(app.id)
                                            - page.index * root.controller.pageSize;
                                        if (previous >= 0 && previous < root.controller.pageSize && previous !== index) {
                                            slideFrom((previous % grid.columns - index % grid.columns) * width,
                                                (Math.floor(previous / grid.columns) - Math.floor(index / grid.columns)) * height);
                                        }
                                    }
                                    onRemoveRequested: root.controller?.removeApp("home", slot)
                                    onClicked: root.controller?.tapSlot(slot, tile)

                                    TabletTileDragArea {
                                        anchors.fill: parent
                                        controller: root.controller
                                        enabled: root.tabletView && !!root.controller?.tabletHomeEnabled
                                        source: "home"
                                        index: tile.slot
                                        app: tile.app
                                        onTapped: root.controller?.tapSlot(tile.slot, tile)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Item {
            Layout.fillWidth: true
            // Keep the icon tracks fixed when removing the temporary edit page.
            Layout.preferredHeight: 34

            RowLayout {
                id: pageDots
                anchors.centerIn: parent
                visible: pages.count > 1
                spacing: 0

                Repeater {
                    model: pages.count
                    delegate: Button {
                        id: pageButton
                        required property int index
                        implicitWidth: 32
                        implicitHeight: 34
                        Accessible.name: qsTr("Home page %1").arg(index + 1)
                        background: Rectangle {
                            anchors.centerIn: parent
                            width: pages.currentIndex === pageButton.index ? 20 : 8
                            height: 8
                            radius: height / 2
                            color: (pages.currentIndex === pageButton.index
                                || root.controller?.dragPage === pageButton.index) ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.62)
                            Behavior on width {
                                enabled: !root.exitingEdit
                                NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                            }
                        }
                        onClicked: pages.currentIndex = index
                    }
                }
            }
        }
    }
}
