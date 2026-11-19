pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Common
import qs.DCommon.Common as Dux
import qs.Services

Item {
    id: root

    property string pluginId
    property var pluginService
    property bool editing: false
    property bool library: false
    property string panel: ""
    property string openFolder: ""
    property var hiddenOrigins: ({})
    property var chromeSnapshot: null
    property bool chromeReady: false
    property int selected: -1
    property string selectedPin: ""
    property string query: ""
    property string dragSource: ""
    property string dragId: ""
    property int dragIndex: -1
    property int dragHomeTarget: -1
    property int dragDockTarget: -1
    property point dragPosition: Qt.point(0, 0)
    property var homeGrid: null

    readonly property int pageSize: 12
    readonly property int dockLimit: 6
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR")
    readonly property string session: Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")
    readonly property var tabletScreen: Quickshell.screens.find(screen => screen.name === "eDP-1") ?? null
    readonly property bool tabletMode: modeFile.loaded && modeFile.text().trim() === "1"
    readonly property bool available: tabletMode && tabletScreen !== null && !IdleService.isShellLocked
                                      && !SessionService.locked && !SessionService.lockedHint
    readonly property var monitor: tabletScreen ? Hyprland.monitorFor(tabletScreen) : null
    readonly property var windows: Hyprland.toplevels.values
    readonly property var workspaces: Array.from(Hyprland.workspaces.values)
        .filter(workspace => !workspace.name.startsWith("special") && workspace.monitor?.id === monitor?.id)
        .sort((a, b) => a.id - b.id)
    readonly property var weather: WeatherService.weather
    readonly property var media: MprisController.activePlayer
    readonly property string wallpaper: tabletScreen ? SessionData.getMonitorWallpaperImage(tabletScreen.name) : ""
    readonly property string hiddenWorkspace: "special:tablet-minimized"
    readonly property var defaultPins: installed(["zen", "sonora", "dev.duxlabs.files", "dev.duxlabs.calendar"])

    readonly property var apps: {
        void AppSearchService.cacheVersion;
        return AppSearchService.getVisibleApplications().sort((a, b) => a.name.localeCompare(b.name));
    }
    readonly property var byId: {
        const entries = Object.create(null);
        for (const app of apps)
            entries[app.id] = app;
        return entries;
    }
    readonly property var legacyFavorites: pluginService?.loadPluginData(pluginId, "favorites", []) ?? []
    readonly property var suggestedApps: {
        const defaults = installed(["zen", "sonora", "dev.duxlabs.files", "dev.duxlabs.calendar",
                                    "org.kde.kcalc", "org.kde.gwenview", "org.kde.spectacle",
                                    "dev.duxlabs.shell.notepad", "chatgpt", "systemsettings",
                                    "mpv", "kitty"]);
        return [...new Set([...legacyFavorites.filter(id => byId[id]), ...defaults])];
    }

    property var savedSlots: pluginService?.loadPluginData(pluginId, "homeSlots", null) ?? null
    property var savedPins: pluginService?.loadPluginData(pluginId, "dockPins", null) ?? null
    readonly property var slots: savedSlots ?? suggestedApps.slice(0, pageSize)
    readonly property var pins: savedPins ?? defaultPins
    readonly property var dockApps: pins.map(id => byId[id]).filter(Boolean)
    readonly property var dragApp: byId[dragId] ?? null
    readonly property var displaySlots: dragSource !== "" && dragHomeTarget >= 0
        ? insertSlot(slots, dragId, dragHomeTarget) : slots
    readonly property var displayDockApps: dragSource === "home" && dragDockTarget >= 0
        ? insertPin(pins, dragId, dragDockTarget).map(id => byId[id]).filter(Boolean) : dockApps
    readonly property var selectedApp: byId[selectedPin || slots[selected]] ?? null
    readonly property int pageCount: Math.max(1, Math.ceil(slots.length / pageSize))
    readonly property int editablePages: pageCount + ((editing || dragSource !== "") && slots.length > 0 ? 1 : 0)

    readonly property var libraryApps: {
        const terms = query.toLowerCase().trim().split(/\s+/).filter(Boolean);
        return apps.filter(app => {
            const words = [app.name, app.genericName, ...(app.keywords ?? [])].join(" ").toLowerCase();
            return terms.every(term => words.includes(term));
        });
    }

    readonly property var folders: {
        const groups = [
            { id: "connect", name: qsTr("Internet & chat"), categories: ["Network", "Chat", "Email", "WebBrowser"] },
            { id: "create", name: qsTr("Creative"), categories: ["Graphics", "Photography", "AudioVideoEditing"] },
            { id: "media", name: qsTr("Music & video"), categories: ["AudioVideo", "Audio", "Video", "Music"] },
            { id: "work", name: qsTr("Productivity"), categories: ["Office", "Calendar", "TextEditor"] },
            { id: "develop", name: qsTr("Development"), categories: ["Development", "IDE"] },
            { id: "learn", name: qsTr("Education"), categories: ["Education", "Science"] },
            { id: "games", name: qsTr("Games"), categories: ["Game"] },
            { id: "tools", name: qsTr("Utilities"), categories: ["Settings", "System", "Utility"] },
            { id: "other", name: qsTr("Other"), categories: [] }
        ];
        for (const group of groups)
            group.apps = [];
        for (const app of apps) {
            const categories = app.categories ?? DesktopEntries.byId(app.id)?.categories ?? [];
            const group = groups.find(group => group.categories.some(category => categories.includes(category)));
            (group ?? groups[groups.length - 1]).apps.push(app);
        }
        const pinned = { id: "pinned", name: qsTr("Pinned"), apps: dockApps };
        return [pinned, ...groups].filter(group => group.apps.length);
    }
    readonly property var activeFolder: folders.find(folder => folder.id === openFolder) ?? null
    readonly property bool browsingFolders: panel === "launcher" && !openFolder && !query.trim()
    readonly property bool hasForegroundApp: available && surfaceWindow() !== null
    readonly property var keyboardPalette: ({
        surface: Theme.surface.toString(),
        key: Theme.surfaceContainerHigh.toString(),
        ink: Theme.surfaceText.toString(),
        accent: Theme.primary.toString(),
        accentInk: Theme.primaryText.toString()
    })

    onKeyboardPaletteChanged: {
        if (chromeReady && keyboardPaletteFile.path)
            keyboardPaletteFile.setText(JSON.stringify(keyboardPalette));
    }

    function installed(ids) {
        return ids.map(id => apps.find(app => app.id.toLowerCase().replace(/\.desktop$/, "") === id)?.id)
                  .filter(Boolean);
    }

    function homeWidth(width, height) {
        return Math.min(width - (height > width ? 32 : 72), 1112);
    }

    function windowApp(window) {
        const id = window?.wayland?.appId || window?.lastIpcObject?.class || "";
        return id ? DesktopEntries.heuristicLookup(id) : null;
    }

    function windowIcon(window) {
        const id = window?.wayland?.appId || window?.lastIpcObject?.class || "";
        return Paths.getAppIcon(id, windowApp(window)) || Quickshell.iconPath("application-x-executable");
    }

    function windowName(window) {
        return windowApp(window)?.name || window?.title || window?.wayland?.appId || qsTr("Window");
    }

    function insertSlot(list, id, target) {
        const next = list.slice();
        const source = next.indexOf(id);
        if (source === target)
            return next;
        if (source >= 0)
            next.splice(source, 1);
        while (next.length < target)
            next.push(null);
        if (next[target] === null)
            next[target] = id;
        else
            next.splice(target, 0, id);
        return next;
    }

    function insertPin(list, id, target) {
        const next = list.filter(pin => byId[pin] && pin !== id);
        if (next.length >= dockLimit)
            next.splice(Math.min(target, next.length - 1), 1, id);
        else
            next.splice(Math.min(target, next.length), 0, id);
        return next;
    }

    function beginDrag(source, index, app, item, x, y) {
        if (!app)
            return;
        dragSource = source;
        dragIndex = index;
        dragId = app.id;
        selected = -1;
        selectedPin = "";
        updateDrag(item, x, y);
    }

    function updateDrag(item, x, y) {
        if (dragSource === "")
            return;
        dragPosition = item.mapToItem(layout, x, y);
        updateDropTarget();
    }

    function updateDropTarget() {
        dragHomeTarget = -1;
        dragDockTarget = homeDock.dropIndex(layout, dragPosition);
        if (dragDockTarget !== -1 || !homeGrid)
            return;
        const point = homeGrid.mapFromItem(layout, dragPosition.x, dragPosition.y);
        if (point.x >= 0 && point.x < homeGrid.width && point.y >= 0 && point.y < homeGrid.height) {
            const columns = homeGrid.columns;
            const rows = Math.ceil(pageSize / columns);
            const cell = Math.floor(point.y * rows / homeGrid.height) * columns
                       + Math.floor(point.x * columns / homeGrid.width);
            dragHomeTarget = pages.currentIndex * pageSize + Math.min(cell, pageSize - 1);
        }
    }

    function finishDrag(commit) {
        const source = dragSource;
        const appId = dragId;
        const dockTarget = dragDockTarget;
        const homeTarget = dragHomeTarget;
        // Repeater delegates can be destroyed synchronously when the model changes.
        // End the gesture before changing either model.
        dragSource = "";
        dragId = "";
        dragIndex = dragHomeTarget = dragDockTarget = -1;
        if (!commit || !source || !available)
            return;
        if (dockTarget >= 0) {
            savePins(insertPin(pins, appId, dockTarget));
        } else if (homeTarget >= 0) {
            if (saveSlots(insertSlot(slots, appId, homeTarget)) && source === "dock")
                savePins(pins.filter(id => id !== appId));
            pages.currentIndex = Math.min(pageCount - 1, Math.floor(homeTarget / pageSize));
        }
    }

    Timer {
        readonly property int direction: root.dragPosition.x < 34 ? -1 : root.dragPosition.x > layout.width - 34 ? 1 : 0
        running: root.dragSource !== "" && root.dragDockTarget < 0 && direction !== 0
        repeat: true
        interval: 570
        onTriggered: {
            pages.currentIndex = Math.max(0, Math.min(pages.count - 1, pages.currentIndex + direction));
            Qt.callLater(root.updateDropTarget);
        }
    }

    function applyPreset() {
        const firstPage = suggestedApps.slice(0, pageSize);
        if (!firstPage.length || !pluginService)
            return "No suggested apps available";
        const next = [...firstPage];
        const previous = (savedSlots ?? []).map(id => firstPage.includes(id) ? null : id);
        while (previous.length && !previous.slice(0, pageSize).some(Boolean))
            previous.splice(0, pageSize);
        if (previous.some(Boolean)) {
            while (next.length < pageSize)
                next.push(null);
            next.push(...previous);
        }
        saveSlots(next);
        const preferred = installed(["zen", "sonora"]);
        const remaining = [...new Set([...(savedPins ?? []), ...defaultPins])]
            .filter(id => byId[id] && !preferred.includes(id));
        const nextPins = [...preferred, ...remaining].slice(0, dockLimit);
        if (pluginService.savePluginData(pluginId, "dockPins", nextPins))
            savedPins = nextPins;
        return "Preset applied";
    }

    function workspaceSelector(workspace) {
        if (!workspace)
            return null;
        return workspace.id > 0 ? workspace.id : "name:" + workspace.name;
    }

    function openQuickSettings() {
        const loader = PopoutService.controlCenterLoader;
        if (!loader || !tabletScreen)
            return;
        dismissPanel();
        loader.active = true;
        quickSettingsOpen.restart();
    }

    function presentQuickSettings() {
        const popout = PopoutService.controlCenterLoader?.item;
        if (!popout)
            return;
        popout.triggerScreen = tabletScreen;
        popout.setTriggerPosition(tabletScreen.width - 68, 42, 48, "right",
                                  tabletScreen, SettingsData.Position.Top, 0, 8,
                                  { useOverlayLayer: true });
        popout.open();
        if (NetworkService.wifiEnabled)
            NetworkService.scanWifi();
    }

    Timer {
        id: quickSettingsOpen
        interval: 100
        onTriggered: {
            if (root.available)
                root.presentQuickSettings();
        }
    }

    function openWorkspaces() {
        if (!available)
            return;
        if (editing)
            finishEditing();
        PopoutService.closeControlCenter();
        dismissPanel();
        panel = "workspaces";
    }

    function switchWorkspace(id) {
        if (!monitor)
            return;
        dismissPanel();
        HyprlandService.focusMonitor(monitor.name);
        HyprlandService.focusWorkspace(id);
    }

    function newWorkspace() {
        const workspaceIds = new Set(Array.from(Hyprland.workspaces.values, workspace => workspace.id));
        let id = 1;
        while (workspaceIds.has(id))
            id++;
        switchWorkspace(id);
    }

    function setChromeHidden(hidden) {
        if (!chromeReady || !pluginService)
            return;
        if (hidden && chromeSnapshot === null) {
            chromeSnapshot = {
                bars: SettingsData.barConfigs.filter(config => config.enabled === true).map(config => config.id),
                docks: SettingsData.dockConfigs.filter(config => config.enabled === true).map(config => config.id),
                widgets: SettingsData.desktopWidgetInstances.filter(widget => widget.enabled !== false).map(widget => widget.id)
            };
            pluginService.savePluginState(pluginId, "desktopChrome", chromeSnapshot);
        }
        if (chromeSnapshot === null)
            return;
        for (const id of chromeSnapshot.bars) {
            if (SettingsData.barConfigs.find(config => config.id === id)?.enabled !== !hidden)
                SettingsData.updateBarConfig(id, { enabled: !hidden });
        }
        for (const id of chromeSnapshot.docks) {
            if (SettingsData.dockConfigs.find(config => config.id === id)?.enabled !== !hidden)
                SettingsData.updateDockConfig(id, { enabled: !hidden });
        }
        for (const id of chromeSnapshot.widgets) {
            if (SettingsData.desktopWidgetInstances.find(widget => widget.id === id)?.enabled !== !hidden)
                SettingsData.updateDesktopWidgetInstance(id, { enabled: !hidden });
        }
        if (!hidden) {
            chromeSnapshot = null;
            pluginService.removePluginStateKey(pluginId, "desktopChrome");
        }
    }

    Component.onCompleted: {
        chromeSnapshot = pluginService?.loadPluginState(pluginId, "desktopChrome", null) ?? null;
        chromeReady = true;
        if (keyboardPaletteFile.path)
            keyboardPaletteFile.setText(JSON.stringify(keyboardPalette));
        if (modeFile.loaded)
            setChromeHidden(tabletMode && tabletScreen !== null);
    }

    Component.onDestruction: {
        if (weatherSubscribed)
            WeatherService.removeRef();
        setChromeHidden(false);
    }

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
        enabled: root.available
    }

    function isHidden(window) {
        return window.workspace?.name === hiddenWorkspace;
    }

    function surfaceWindow() {
        const workspace = monitor?.activeWorkspace;
        const specialId = monitor?.lastIpcObject?.specialWorkspace?.id;
        const visible = windows.filter(window => window.monitor?.id === monitor?.id && !isHidden(window)
            && (window.workspace?.id === workspace?.id || (specialId && window.workspace?.id === specialId)
                || window.lastIpcObject?.pinned));
        return visible.find(window => window.activated) ?? visible[0] ?? null;
    }

    function showWindow(window) {
        dismissPanel();
        if (isHidden(window)) {
            const destination = workspaceSelector(monitor?.activeWorkspace);
            if (destination !== null)
                HyprlandService.moveToWorkspace(destination, window.address);
            delete hiddenOrigins[window.address];
        }
        HyprlandService.focusWindow(window.address);
    }

    function dismissPanel() {
        if (panel === "launcher")
            Qt.inputMethod.hide();
        panel = "";
        openFolder = "";
        query = "";
    }

    function handleGesture(action) {
        if (!available || editing || dragSource !== "")
            return;
        if (panel) {
            if (action === "bottom")
                dismissPanel();
            return;
        }
        const window = surfaceWindow();
        if (action === "bottom") {
            if (window) {
                hiddenOrigins[window.address] = workspaceSelector(window.workspace);
                HyprlandService.moveToWorkspace(hiddenWorkspace, window.address, false);
            } else {
                panel = "overview";
            }
        } else if (action === "settings-top" || (action === "settings" && !window)) {
            openQuickSettings();
        } else if ((action === "launcher" || action === "launcher-lower") && !window
                   && monitor?.activeWorkspace
                   && !ToplevelManager.activeToplevel?.screens?.includes(tabletScreen)) {
            panel = "launcher";
        }
    }

    onTabletModeChanged: {
        if (tabletMode || !modeFile.loaded)
            return;
        for (const window of windows.filter(isHidden)) {
            const destination = hiddenOrigins[window.address] ?? workspaceSelector(monitor?.activeWorkspace);
            if (destination !== null)
                HyprlandService.moveToWorkspace(destination, window.address, false);
        }
        hiddenOrigins = {};
    }

    onTabletScreenChanged: {
        if (modeFile.loaded)
            setChromeHidden(tabletMode && tabletScreen !== null);
    }

    IpcHandler {
        target: "tablet-home"
        function status(): string {
            if (!root.available)
                return root.tabletMode ? "unavailable" : "laptop";
            return root.panel || "home";
        }
        function gesture(action: string): void {
            root.handleGesture(action);
        }
        function applyPreset(): string {
            return root.applyPreset();
        }
    }

    function saveSlots(next) {
        while (next.length && !next[next.length - 1])
            next.pop();
        if (!pluginService?.savePluginData(pluginId, "homeSlots", next))
            return false;
        savedSlots = next;
        return true;
    }

    function tapSlot(index) {
        const app = byId[slots[index]];
        if (!editing) {
            launch(app);
            return;
        }
        selectedPin = "";
        if (selected < 0 || selected === index) {
            selected = selected === index || !app ? -1 : index;
            return;
        }
        const next = slots.slice();
        while (next.length <= index)
            next.push(null);
        next[index] = next[selected];
        next[selected] = slots[index] ?? null;
        saveSlots(next);
        selected = -1;
    }

    function addApp(app) {
        if (slots.includes(app.id))
            return;
        const next = slots.slice();
        const start = pages.currentIndex * pageSize;
        let index = start;
        while (next[index])
            index++;
        while (next.length <= index)
            next.push(null);
        next[index] = app.id;
        saveSlots(next);
        closeLibrary();
        pages.currentIndex = Math.floor(index / pageSize);
    }

    function removeSelected() {
        const next = slots.slice();
        next[selected] = null;
        saveSlots(next);
        selected = -1;
    }

    function togglePin(app) {
        if (!app)
            return;
        let next = pins.filter(id => byId[id]);
        if (next.includes(app.id))
            next = next.filter(id => id !== app.id);
        else if (next.length < dockLimit)
            next.push(app.id);
        savePins(next);
        selectedPin = "";
    }

    function tapPin(app) {
        if (!editing) {
            launch(app);
            return;
        }
        selected = -1;
        selectedPin = selectedPin === app.id ? "" : app.id;
    }

    function savePins(next) {
        if (pluginService?.savePluginData(pluginId, "dockPins", next))
            savedPins = next;
    }

    function launch(app) {
        if (available && app)
            SessionService.launchDesktopEntry(app);
    }

    function closeLibrary() {
        library = false;
        query = "";
        search.focus = false;
        Qt.inputMethod.hide();
    }

    function finishEditing() {
        finishDrag(false);
        selected = -1;
        selectedPin = "";
        closeLibrary();
        editing = false;
    }

    onAvailableChanged: {
        if (available)
            WeatherService.addRef();
        else if (weatherSubscribed)
            WeatherService.removeRef();
        weatherSubscribed = available;
        if (!available) {
            if (panel)
                dismissPanel();
            if (editing || dragSource !== "")
                finishEditing();
        }
    }

    property bool weatherSubscribed: false

    FileView {
        id: modeFile
        path: root.runtimeDir && root.session ? root.runtimeDir + "/surface11-tablet-" + root.session : ""
        preload: true
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.setChromeHidden(root.tabletMode && root.tabletScreen !== null)
    }

    FileView {
        id: keyboardPaletteFile
        path: root.runtimeDir && root.session ? root.runtimeDir + "/surface11-keyboard-palette-" + root.session : ""
        atomicWrites: true
        printErrors: false
    }

    Timer {
        interval: 1000
        repeat: true
        running: modeFile.path !== "" && !modeFile.loaded
        onTriggered: modeFile.reload()
    }

    PanelWindow {
        id: desktop

        screen: root.tabletScreen
        visible: root.available
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Bottom
        WlrLayershell.namespace: "surface11-tablet-home"
        WlrLayershell.keyboardFocus: root.library ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        mask: Region { item: layout }

        ColumnLayout {
            id: layout

            readonly property bool portrait: desktop.height > desktop.width
            width: root.homeWidth(parent.width, parent.height)
            height: parent.height - 42
            anchors.centerIn: parent
            anchors.verticalCenterOffset: -6
            spacing: portrait ? 14 : 10

            RowLayout {
                Layout.fillWidth: true

                TabletIconButton {
                    visible: !root.editing
                    iconName: "space_dashboard"
                    Accessible.name: qsTr("Workspaces")
                    onClicked: root.openWorkspaces()
                }

                Item { Layout.fillWidth: true }

                HomeButton {
                    visible: root.editing && !root.library
                    text: qsTr("App library")
                    onClicked: {
                        root.selected = -1;
                        root.selectedPin = "";
                        root.library = true;
                    }
                }

                TabletIconButton {
                    visible: !root.editing || root.library
                    iconName: root.library ? "arrow_back" : "edit"
                    Accessible.name: root.library ? qsTr("Back") : qsTr("Edit home")
                    onClicked: {
                        if (root.library)
                            root.closeLibrary();
                        else
                            root.editing = true;
                    }
                }

                HomeButton {
                    visible: root.editing && !root.library
                    text: qsTr("Done")
                    emphasized: true
                    onClicked: root.finishEditing()
                }
            }

            GridLayout {
                readonly property real shelfHeight: layout.portrait || layout.width < 680
                    ? Math.min(336, desktop.height * 0.35)
                    : Math.min(228, desktop.height * 0.27)

                visible: !root.library
                Layout.fillWidth: true
                Layout.minimumHeight: shelfHeight
                Layout.preferredHeight: shelfHeight
                Layout.maximumHeight: shelfHeight
                columns: layout.portrait || layout.width < 680 ? 2 : 4
                rowSpacing: 12
                columnSpacing: 12

                TabletWidget {
                    tint: Theme.primaryContainer
                    foreground: Theme.onPrimaryContainer
                    iconName: "schedule"
                    headline: Qt.formatTime(clock.date, SettingsData.use24HourClock ? "HH:mm" : "h:mm")
                    detail: Qt.formatDate(clock.date, "ddd, MMM d")

                    TabletIconButton {
                        visible: !!root.weather.city
                        anchors { top: parent.top; right: parent.right; margins: 10 }
                        iconName: "location_on"
                        Accessible.name: qsTr("Open map of %1").arg(root.weather.city)
                        ToolTip.visible: hovered
                        ToolTip.text: root.weather.city
                        onClicked: Qt.openUrlExternally("https://www.openstreetmap.org/search?query="
                            + encodeURIComponent([root.weather.city, root.weather.country].filter(Boolean).join(", ")))
                    }
                }

                TabletWidget {
                    tint: Theme.surfaceContainerHigh
                    iconName: root.weather.available ? WeatherService.getWeatherIcon(root.weather.wCode, root.weather.isDay) : "cloud"
                    headline: root.weather.available ? WeatherService.currentTempText() : qsTr("Weather")
                    detail: root.weather.available ? WeatherService.getWeatherCondition(root.weather.wCode)
                                                   : qsTr("Unavailable")
                }

                TabletWidget {
                    tint: Theme.tertiaryContainer
                    foreground: Theme.onTertiaryContainer
                    iconName: "image"
                    picture: root.wallpaper ? Paths.toFileUrl(root.wallpaper) : ""
                    headline: picture ? "" : qsTr("Wallpaper")
                }

                TabletWidget {
                    tint: Theme.secondaryContainer
                    foreground: Theme.onSecondaryContainer
                    iconName: root.media?.trackTitle ? "graphic_eq" : BatteryService.isCharging ? "battery_charging_full" : "battery_full"
                    headline: root.media?.trackTitle || (BatteryService.batteryAvailable ? BatteryService.displayBatteryLevelText + "%" : qsTr("Media"))
                    detail: root.media?.trackTitle ? root.media.trackArtist : BatteryService.batteryAvailable ? BatteryService.batteryStatus : ""
                    headlineSize: root.media?.trackTitle ? 22 : 32

                    TabletIconButton {
                        visible: !!root.media?.canTogglePlaying
                        anchors { bottom: parent.bottom; right: parent.right; margins: 10 }
                        iconName: root.media?.isPlaying ? "pause" : "play_arrow"
                        Accessible.name: root.media?.isPlaying ? qsTr("Pause") : qsTr("Play")
                        onClicked: root.media?.togglePlaying()
                    }
                }
            }

            SwipeView {
                id: pages

                Layout.fillWidth: true
                Layout.fillHeight: true
                visible: !root.library
                interactive: root.dragSource === ""
                clip: true
                onCountChanged: {
                    if (count > 0 && currentIndex >= count)
                        currentIndex = count - 1;
                }

                Repeater {
                    model: root.editablePages

                    Loader {
                        id: page

                        required property int index
                        active: SwipeView.isCurrentItem || SwipeView.isNextItem || SwipeView.isPreviousItem
                             || (root.dragSource === "home" && Math.floor(root.dragIndex / root.pageSize) === index)
                        onItemChanged: {
                            if (SwipeView.isCurrentItem)
                                root.homeGrid = item?.iconGrid ?? null;
                        }
                        SwipeView.onIsCurrentItemChanged: {
                            if (SwipeView.isCurrentItem)
                                root.homeGrid = item?.iconGrid ?? null;
                        }

                        sourceComponent: Item {
                            readonly property alias iconGrid: grid
                            Grid {
                                id: grid

                                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top }
                                columns: !layout.portrait && width >= 780 ? 6 : width >= 420 ? 4 : 3
                                width: parent.width
                                height: Math.min(parent.height, Math.ceil(root.pageSize / columns) * 168)

                                Repeater {
                                    model: root.pageSize

                                    TabletAppTile {
                                        id: tile

                                        required property int index
                                        readonly property int slot: page.index * root.pageSize + index
                                        width: grid.width / grid.columns
                                        height: grid.height / Math.ceil(root.pageSize / grid.columns)
                                        app: root.byId[root.displaySlots[slot]] ?? null
                                        emptyTarget: root.editing || root.dragSource !== ""
                                        selected: root.selected === slot || root.dragHomeTarget === slot
                                        displaced: root.dragSource !== "" && app?.id === root.dragId
                                        onAppChanged: {
                                            if (!app || root.dragSource === "" || displaced)
                                                return;
                                            const previous = root.slots.indexOf(app.id) - page.index * root.pageSize;
                                            if (previous >= 0 && previous < root.pageSize && previous !== index) {
                                                slideFrom((previous % grid.columns - index % grid.columns) * width,
                                                          (Math.floor(previous / grid.columns) - Math.floor(index / grid.columns)) * height);
                                            }
                                        }

                                        TileDragArea {
                                            anchors.fill: parent
                                            source: "home"
                                            index: tile.slot
                                            app: tile.app
                                            onTapped: root.tapSlot(tile.slot)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                visible: root.library
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8

                TextField {
                    id: search

                    Layout.fillWidth: true
                    Layout.preferredHeight: 52
                    text: root.query
                    placeholderText: qsTr("Search installed apps")
                    Accessible.name: placeholderText
                    color: Theme.surfaceText
                    placeholderTextColor: Theme.surfaceVariantText
                    leftPadding: 18
                    rightPadding: 18
                    onTextEdited: root.query = text

                    background: Rectangle {
                        radius: 24
                        color: Theme.surfaceContainerHigh
                    }
                }

                GridView {
                    id: catalog

                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    cellWidth: width / Math.max(1, Math.floor(width / 112))
                    cellHeight: 104
                    model: root.libraryApps

                    delegate: TabletAppTile {
                        required property var modelData
                        width: catalog.cellWidth
                        height: catalog.cellHeight
                        app: modelData
                        dimmed: root.slots.includes(modelData.id)
                        Accessible.description: dimmed ? qsTr("Already on home screen") : qsTr("Add to home screen")
                        onClicked: root.addApp(modelData)
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                visible: root.editing && !root.library
                spacing: 6

                HomeButton {
                    text: root.selectedApp && root.pins.includes(root.selectedApp.id) ? qsTr("Unpin") : qsTr("Pin")
                    enabled: !!root.selectedApp && (root.pins.includes(root.selectedApp.id) || root.dockApps.length < root.dockLimit)
                    onClicked: root.togglePin(root.selectedApp)
                }

                HomeButton {
                    text: qsTr("Remove")
                    visible: !root.selectedPin
                    enabled: root.selected >= 0 && !!root.selectedApp
                    onClicked: root.removeSelected()
                }

            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                visible: root.editing && !root.library && !!root.selectedApp
                text: root.selectedApp?.name ?? ""
                color: "white"
                style: Text.Outline
                styleColor: "#a6000000"
                font.pixelSize: 15
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                visible: !root.library && pages.count > 1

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
                            color: pages.currentIndex === pageButton.index ? Theme.primary : Theme.withAlpha(Theme.surfaceText, 0.62)
                            Behavior on width { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        }
                        onClicked: pages.currentIndex = index
                    }
                }
            }

            TabletDock {
                id: homeDock
                Layout.alignment: Qt.AlignHCenter
                availableWidth: layout.width
                visible: !root.library
                editable: true
                entries: root.displayDockApps
            }

        }

        Item {
            anchors.fill: layout
            z: 5
            visible: root.dragSource !== ""
            TabletAppTile {
                x: root.dragPosition.x - width / 2
                y: root.dragPosition.y - height / 2
                width: 69
                height: 69
                compact: true
                app: root.dragApp
                opacity: 0.94
                scale: 1.13
            }
        }
    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && !root.hasForegroundApp
        anchors { left: true; right: true; top: true }
        implicitHeight: 42
        exclusiveZone: 40
        exclusionMode: ExclusionMode.Normal
        color: "transparent"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-status"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region { item: settingsButton }

        Rectangle {
            anchors { verticalCenter: parent.verticalCenter; left: parent.left; leftMargin: 16 }
            width: statusTime.implicitWidth + 22
            height: 28
            radius: 14
            color: Theme.withAlpha(Theme.surface, 0.67)

            Text {
                id: statusTime
                anchors.centerIn: parent
                text: Qt.formatTime(clock.date, SettingsData.use24HourClock ? "HH:mm" : "h:mm AP")
                color: Theme.surfaceText
                font.pixelSize: 14
                font.weight: Font.DemiBold
            }
        }

        Button {
            id: settingsButton
            anchors { verticalCenter: parent.verticalCenter; right: parent.right; rightMargin: 16 }
            width: statusIcons.implicitWidth + 22
            height: 40
            padding: 0
            Accessible.name: qsTr("Quick Settings: Wi-Fi, Bluetooth, volume")
            onClicked: root.openQuickSettings()

            contentItem: Item {
                Row {
                    id: statusIcons
                    anchors.centerIn: parent
                    spacing: 9

                    TabletGlyph {
                        glyph: NetworkService.wifiEnabled ? NetworkService.wifiSignalIcon || "wifi" : "wifi_off"
                        color: Theme.surfaceText
                        font.pixelSize: 17
                    }
                    TabletGlyph {
                        glyph: BluetoothService.adapter?.enabled ? "bluetooth" : "bluetooth_disabled"
                        color: Theme.surfaceText
                        font.pixelSize: 17
                    }
                    TabletGlyph {
                        glyph: AudioService.sink?.audio?.muted || !AudioService.sinkVolumePercent ? "volume_off" : "volume_up"
                        color: Theme.surfaceText
                        font.pixelSize: 17
                    }
                }
            }

            background: Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                height: 28
                radius: 14
                color: Theme.withAlpha(settingsButton.down ? Theme.primaryContainer : Theme.surface, 0.74)
            }
        }
    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && !root.panel && !root.editing
        anchors.bottom: true
        implicitWidth: 94
        implicitHeight: 29
        color: "transparent"
        exclusiveZone: 0
        exclusionMode: ExclusionMode.Normal
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-navigation"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Button {
            anchors.fill: parent
            Accessible.name: qsTr("Workspaces")
            onClicked: root.openWorkspaces()
            background: Item {
                Rectangle {
                    anchors.centerIn: parent
                    width: 52
                    height: 6
                    radius: 3
                    color: Theme.surfaceText
                    border.color: Theme.outline
                }
            }
        }
    }

    PanelWindow {
        id: tabletPanel

        readonly property bool taskMode: root.panel === "overview" || root.panel === "workspaces"
        screen: root.tabletScreen
        visible: root.available && root.panel !== ""
        anchors { top: true; bottom: true; left: true; right: true }
        color: taskMode ? "transparent" : Theme.withAlpha(Theme.surface, 0.96)
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-panel"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
        onVisibleChanged: {
            if (visible)
                enter.restart();
        }

        Item {
            anchors.fill: parent
            visible: tabletPanel.taskMode

            Rectangle {
                anchors.fill: parent
                color: Theme.primaryContainer
            }

            Image {
                id: taskWallpaper
                anchors.fill: parent
                visible: false
                source: tabletPanel.taskMode && root.wallpaper ? Paths.toFileUrl(root.wallpaper) : ""
                sourceSize.width: 1000
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
            }

            MultiEffect {
                anchors.fill: parent
                source: taskWallpaper
                blurEnabled: true
                blur: 0.64
                blurMax: 42
                autoPaddingEnabled: false
                visible: taskWallpaper.status === Image.Ready
            }

            Rectangle {
                anchors.fill: parent
                color: "#24ffffff"
            }
        }

        ColumnLayout {
            id: panelContent
            anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; bottom: parent.bottom; topMargin: 28; bottomMargin: 28 }
            width: root.panel === "launcher" ? root.homeWidth(parent.width, parent.height) : parent.width - 56
            spacing: 16

            NumberAnimation {
                id: enter
                target: panelContent
                property: "opacity"
                from: 0
                to: 1
                duration: 180
                easing.type: Easing.OutCubic
            }

            RowLayout {
                visible: root.panel !== "launcher" || !!root.activeFolder
                Layout.fillWidth: true

                Text {
                    Layout.fillWidth: true
                    text: root.panel === "overview" ? qsTr("Exposé")
                         : root.panel === "workspaces" ? qsTr("Workspaces")
                         : root.activeFolder?.name ?? ""
                    color: tabletPanel.taskMode ? "#ffffff" : Theme.surfaceText
                    style: tabletPanel.taskMode ? Text.Outline : Text.Normal
                    styleColor: "#77000000"
                    font.pixelSize: 34
                    font.weight: Font.DemiBold
                }

                TabletIconButton {
                    visible: tabletPanel.taskMode
                    iconName: root.panel === "overview" ? "space_dashboard" : "view_quilt"
                    Accessible.name: root.panel === "overview" ? qsTr("Workspaces") : qsTr("Exposé")
                    onClicked: {
                        if (root.panel === "overview")
                            root.openWorkspaces();
                        else
                            root.panel = "overview";
                    }
                }

                TabletIconButton {
                    visible: root.panel !== "launcher"
                    iconName: "close"
                    Accessible.name: qsTr("Close")
                    onClicked: root.dismissPanel()
                    Keys.onEscapePressed: root.dismissPanel()
                }
            }

            RowLayout {
                visible: root.panel === "launcher"
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: Math.min(panelContent.width, 730)
                spacing: 10

                TabletIconButton {
                    opacity: root.openFolder ? 1 : 0
                    enabled: !!root.openFolder
                    iconName: "arrow_back"
                    Accessible.name: qsTr("Back to folders")
                    onClicked: {
                        root.openFolder = "";
                        root.query = "";
                    }
                }

                TextField {
                    id: drawerSearch

                    Layout.fillWidth: true
                    Layout.preferredHeight: 56
                    text: root.query
                    placeholderText: qsTr("Search App Library")
                    Accessible.name: placeholderText
                    color: Theme.surfaceText
                    placeholderTextColor: Theme.surfaceVariantText
                    leftPadding: 52
                    rightPadding: 22
                    onTextEdited: root.query = text
                    Keys.onEscapePressed: root.dismissPanel()
                    onVisibleChanged: {
                        if (!visible)
                            focus = false;
                    }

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

                TabletIconButton {
                    iconName: "close"
                    Accessible.name: qsTr("Close")
                    onClicked: root.dismissPanel()
                }
            }

            GridView {
                id: folderGrid

                visible: root.browsingFolders
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                readonly property int columns: Math.max(1, Math.min(4, Math.floor(width / 188)))
                cellWidth: width / columns
                cellHeight: cellWidth + 18
                model: visible ? root.folders : []
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}

                delegate: Item {
                    id: folderCell

                    required property var modelData
                    required property int index
                    width: folderGrid.cellWidth
                    height: folderGrid.cellHeight

                    Button {
                        id: folderCard

                        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; topMargin: 8 }
                        width: parent.width - 24
                        height: width
                        padding: 0
                        Accessible.name: folderCell.modelData.name
                        onClicked: root.openFolder = folderCell.modelData.id

                        background: Rectangle {
                            radius: folderCard.down ? 22 : 32
                            color: folderCell.index % 3 === 0 ? Theme.primaryContainer
                                 : folderCell.index % 3 === 1 ? Theme.secondaryContainer : Theme.tertiaryContainer
                            border.color: Theme.withAlpha(Theme.outline, 0.36)
                            Behavior on radius { NumberAnimation { duration: 130 } }
                        }

                        contentItem: Item {
                            Grid {
                                id: previews
                                readonly property real tileSize: Math.min(84, (folderCard.width - 40) / 2)
                                anchors.centerIn: parent
                                columns: 2
                                spacing: 8

                                Repeater {
                                    model: 4
                                    delegate: Item {
                                        id: previewSlot
                                        required property int index
                                        readonly property bool more: index === 3 && folderCell.modelData.apps.length > 4
                                        readonly property var app: folderCell.modelData.apps[index] ?? null
                                        width: previews.tileSize
                                        height: width

                                        TabletAppTile {
                                            visible: !previewSlot.more && !!previewSlot.app
                                            anchors.fill: parent
                                            compact: true
                                            app: previewSlot.app
                                            onClicked: {
                                                root.dismissPanel();
                                                root.launch(app);
                                            }
                                        }

                                        TabletIconButton {
                                            visible: previewSlot.more
                                            anchors.centerIn: parent
                                            iconName: "apps"
                                            Accessible.name: qsTr("Open %1").arg(folderCell.modelData.name)
                                            onClicked: root.openFolder = folderCell.modelData.id
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        anchors { top: folderCard.bottom; topMargin: 7; horizontalCenter: parent.horizontalCenter }
                        width: parent.width - 18
                        text: folderCell.modelData.name
                        elide: Text.ElideRight
                        horizontalAlignment: Text.AlignHCenter
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        color: Theme.surfaceText
                    }
                }
            }

            GridView {
                id: drawer

                visible: root.panel === "launcher" && !root.browsingFolders
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                cellWidth: width / Math.max(1, Math.floor(width / 130))
                cellHeight: 116
                model: visible ? (root.query.trim() ? root.libraryApps : root.activeFolder?.apps ?? []) : []
                onModelChanged: positionViewAtBeginning()
                ScrollBar.vertical: ScrollBar {}

                delegate: TabletAppTile {
                    required property var modelData
                    width: drawer.cellWidth
                    height: drawer.cellHeight
                    app: modelData
                    onClicked: {
                        root.dismissPanel();
                        root.launch(modelData);
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: drawer.count === 0
                    text: qsTr("No matching apps")
                    color: Theme.surfaceText
                }
            }

            GridView {
                id: taskGrid

                readonly property bool workspaceMode: root.panel === "workspaces"
                readonly property bool portrait: tabletPanel.height > tabletPanel.width
                readonly property int columns: portrait ? 2 : width >= 860 ? 3 : 2
                readonly property int rows: portrait && height >= 760 ? 3 : 2

                visible: root.panel === "overview" || workspaceMode
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                flow: GridView.FlowTopToBottom
                cellWidth: width / columns
                cellHeight: height / rows
                model: visible ? (workspaceMode ? [...root.workspaces, null] : root.windows) : []
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.horizontal: ScrollBar {}

                delegate: Item {
                    id: card
                    required property var modelData
                    readonly property bool workspaceMode: taskGrid.workspaceMode
                    readonly property var windowsHere: workspaceMode && modelData
                        ? root.windows.filter(window => window.workspace?.id === card.modelData.id).slice(0, 4)
                        : modelData && !workspaceMode ? [modelData] : []
                    readonly property bool current: workspaceMode && modelData && modelData.id === root.monitor?.activeWorkspace?.id
                    property real displacement: 0
                    property bool closing: false
                    width: taskGrid.cellWidth
                    height: taskGrid.cellHeight
                    z: closeSwipe.active || closing ? 2 : 1

                    function open() {
                        if (closing)
                            return;
                        if (!workspaceMode)
                            root.showWindow(modelData);
                        else if (modelData)
                            root.switchWorkspace(root.workspaceSelector(modelData));
                        else
                            root.newWorkspace();
                    }

                    function close() {
                        if (workspaceMode || closing || !modelData)
                            return;
                        closing = true;
                        flyAway.start();
                    }

                    Behavior on displacement {
                        enabled: !closeSwipe.active && !card.closing
                        NumberAnimation { duration: 170; easing.type: Easing.OutCubic }
                    }

                    NumberAnimation {
                        id: flyAway
                        target: card
                        property: "displacement"
                        to: -card.height - card.y - 44
                        duration: 225
                        easing.type: Easing.InCubic
                        onFinished: {
                            if (card.modelData) {
                                if (card.modelData.wayland)
                                    card.modelData.wayland.close();
                                else
                                    HyprlandService.closeWindow(card.modelData.address);
                                closeTimeout.start();
                            }
                        }
                    }

                    Timer {
                        id: closeTimeout
                        interval: 700
                        onTriggered: {
                            card.closing = false;
                            card.displacement = 0;
                        }
                    }

                    Item {
                        id: cardSurface
                        anchors.fill: parent
                        anchors.margins: 10
                        transform: Translate { y: card.displacement }

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 7

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Image {
                                    visible: !card.workspaceMode
                                    Layout.preferredHeight: 28
                                    Layout.preferredWidth: 28
                                    fillMode: Image.PreserveAspectFit
                                    source: visible ? root.windowIcon(card.modelData) : ""
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: card.workspaceMode
                                        ? (card.modelData ? qsTr("Workspace %1").arg(card.modelData.name) : qsTr("New workspace"))
                                        : root.windowName(card.modelData)
                                    elide: Text.ElideRight
                                    color: "#ffffff"
                                    style: Text.Outline
                                    styleColor: "#88000000"
                                    font.pixelSize: 16
                                    font.weight: Font.DemiBold
                                }

                                TabletIconButton {
                                    visible: !card.workspaceMode
                                    Layout.preferredWidth: 36
                                    Layout.preferredHeight: 36
                                    iconName: "close"
                                    Accessible.name: qsTr("Close window")
                                    onClicked: card.close()
                                }
                            }

                            ClippingRectangle {
                                id: preview
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: 18
                                color: Theme.withAlpha(Theme.surfaceContainerHigh, 0.88)
                                border.width: card.current ? 3 : 1
                                border.color: card.current ? Theme.primary : Theme.withAlpha(Theme.outline, 0.5)

                                GridLayout {
                                    anchors.fill: parent
                                    anchors.margins: card.workspaceMode ? 10 : 0
                                    columns: card.windowsHere.length > 1 ? 2 : 1
                                    columnSpacing: 6
                                    rowSpacing: 6

                                    Repeater {
                                        model: card.windowsHere
                                        WindowThumbnail {
                                            required property var modelData
                                            window: modelData
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Layout.preferredWidth: 1
                                            Layout.preferredHeight: 1
                                        }
                                    }
                                }

                                TabletGlyph {
                                    anchors.centerIn: parent
                                    visible: card.windowsHere.length === 0
                                    glyph: card.modelData ? "desktop_windows" : "add"
                                    color: Theme.surfaceText
                                    font.pixelSize: 34
                                }

                                TapHandler { onTapped: card.open() }

                                DragHandler {
                                    id: closeSwipe
                                    enabled: !card.workspaceMode && !card.closing
                                    target: null
                                    xAxis.enabled: false

                                    function trackSwipe() {
                                        if (active)
                                            card.displacement = Math.min(0, centroid.scenePosition.y - centroid.scenePressPosition.y);
                                    }
                                    onCentroidChanged: trackSwipe()
                                    onActiveChanged: trackSwipe()

                                    onGrabChanged: (transition, point) => {
                                        if (transition === PointerDevice.UngrabExclusive && card.displacement < -Math.min(72, preview.height * 0.32))
                                            card.close();
                                        else if (transition === PointerDevice.UngrabExclusive || transition === PointerDevice.CancelGrabExclusive)
                                            card.displacement = 0;
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: !taskGrid.workspaceMode && taskGrid.count === 0
                    text: qsTr("No open apps")
                    color: "#ffffff"
                    style: Text.Outline
                    styleColor: "#88000000"
                    font.pixelSize: 18
                }
            }

            TabletDock {
                visible: taskGrid.visible
                Layout.alignment: Qt.AlignHCenter
                availableWidth: panelContent.width
                entries: root.dockApps
            }
        }
    }

    component TabletGlyph: Text {
        property string glyph
        text: glyph
        textFormat: Text.PlainText
        font.family: Dux.Fonts.icons
        font.pixelSize: 24
        wrapMode: Text.NoWrap
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        renderType: Text.QtRendering
    }

    component WindowThumbnail: ClippingRectangle {
        id: thumbnail
        required property var window
        color: Theme.surfaceContainerHigh
        radius: 10

        ScreencopyView {
            id: capture
            anchors.fill: parent
            captureSource: thumbnail.window?.wayland ?? null
            live: true
        }

        Image {
            anchors.centerIn: parent
            width: Math.min(64, parent.width / 3)
            height: width
            fillMode: Image.PreserveAspectFit
            source: visible ? root.windowIcon(thumbnail.window) : ""
            visible: !capture.hasContent
        }
    }

    component TileDragArea: MouseArea {
        id: pointer
        required property string source
        required property int index
        required property var app
        signal tapped
        property bool held: false
        property bool suppressTap: false
        pressAndHoldInterval: 340
        preventStealing: held

        onPressed: {
            held = false;
            suppressTap = false;
        }
        onPressAndHold: mouse => {
            if (!app)
                return;
            held = true;
            suppressTap = true;
            root.beginDrag(source, index, app, pointer, mouse.x, mouse.y);
        }
        onPositionChanged: mouse => {
            if (held)
                root.updateDrag(pointer, mouse.x, mouse.y);
        }
        onReleased: mouse => {
            if (held) {
                root.updateDrag(pointer, mouse.x, mouse.y);
                held = false;
                Qt.callLater(root.finishDrag, true);
            }
        }
        onClicked: {
            if (!suppressTap)
                tapped();
        }
        onCanceled: {
            const wasHeld = held;
            held = false;
            if (wasHeld)
                root.finishDrag(false);
        }
    }

    component TabletDock: Rectangle {
        id: bar
        required property real availableWidth
        required property var entries
        property bool editable: false
        readonly property bool showDrawer: !editable || !root.editing
        readonly property int count: entries.length + (showDrawer ? 1 : 0)
        readonly property real cell: Math.min(58, (availableWidth - 20 - 3 * Math.max(0, count - 1)) / Math.max(1, count))

        implicitWidth: icons.implicitWidth + 20
        implicitHeight: 68
        radius: 26
        color: Theme.withAlpha(Theme.surfaceContainerHigh, 0.77)
        border.color: Theme.withAlpha(Theme.outline, 0.40)

        function dropIndex(from, position) {
            const point = bar.mapFromItem(from, position.x, position.y);
            if (point.y < -10 || point.y > height + 10 || point.x < -25 || point.x > width + 25)
                return -1;
            return Math.max(0, Math.min(root.dockLimit - 1, entries.length, Math.floor((point.x - 10) / (cell + 3))));
        }

        RowLayout {
            id: icons
            anchors.centerIn: parent
            spacing: 3

            Repeater {
                model: bar.entries
                TabletAppTile {
                    id: dockTile
                    required property var modelData
                    required property int index
                    Layout.preferredWidth: bar.cell
                    Layout.preferredHeight: 58
                    compact: true
                    app: modelData
                    selected: bar.editable && (root.dragDockTarget === index || root.selectedPin === app?.id)
                    displaced: bar.editable && root.dragSource !== "" && app?.id === root.dragId
                    onClicked: {
                        root.dismissPanel();
                        root.launch(app);
                    }

                    TileDragArea {
                        anchors.fill: parent
                        enabled: bar.editable
                        source: "dock"
                        index: dockTile.index
                        app: dockTile.app
                        onTapped: root.tapPin(app)
                    }
                }
            }

            TabletIconButton {
                visible: bar.showDrawer
                Layout.preferredWidth: bar.cell
                Layout.preferredHeight: 58
                iconName: "apps"
                Accessible.name: qsTr("All apps")
                onClicked: {
                    root.dismissPanel();
                    root.panel = "launcher";
                }
            }
        }
    }

    component TabletIconButton: Button {
        id: iconButton
        property string iconName
        property bool emphasized: false
        implicitWidth: 54
        implicitHeight: 54
        padding: 0

        contentItem: Item {
            TabletGlyph {
                anchors.centerIn: parent
                glyph: iconButton.iconName
                color: iconButton.emphasized ? Theme.primaryText : Theme.surfaceText
            }
        }

        background: Rectangle {
            radius: iconButton.down ? 16 : Math.min(width, height) / 2
            color: iconButton.emphasized ? Theme.primary
                : iconButton.down ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh
            border.width: iconButton.visualFocus ? 2 : 0
            border.color: iconButton.emphasized ? Theme.primaryText : Theme.primary
            Behavior on radius { NumberAnimation { duration: 120 } }
        }
    }

    component TabletWidget: Rectangle {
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

    // Keep the tile in this file so Dux can reload it in an existing QML engine.
    component TabletAppTile: Button {
        id: tile

        property var app
        property bool emptyTarget: false
        property bool selected: false
        property bool compact: false
        property bool dimmed: false
        property bool displaced: false
        property real slideX: 0
        property real slideY: 0

        function slideFrom(x, y) {
            settle.stop();
            slideX = x;
            slideY = y;
            settle.start();
        }

        ParallelAnimation {
            id: settle
            NumberAnimation { target: tile; property: "slideX"; to: 0; duration: 200; easing.type: Easing.OutCubic }
            NumberAnimation { target: tile; property: "slideY"; to: 0; duration: 200; easing.type: Easing.OutCubic }
        }

        text: app?.name ?? ""
        padding: 0
        enabled: (!!app || emptyTarget) && !dimmed
        opacity: displaced ? 0.22 : dimmed ? 0.48 : 1
        Behavior on opacity { NumberAnimation { duration: 130 } }
        Accessible.name: app?.name ?? qsTr("Empty slot")

        background: Item {}

        contentItem: Item {
            transform: Translate { x: tile.slideX; y: tile.slideY }
            Rectangle {
                id: badge

                anchors.centerIn: parent
                anchors.verticalCenterOffset: tile.compact ? 0 : -10
                width: Math.max(32, Math.min(tile.compact ? 49 : 72, tile.width - 10,
                                             tile.height - (tile.compact ? 4 : 29)))
                height: width
                radius: tile.down ? 13 : tile.compact ? 16 : 24
                visible: !!tile.app || tile.emptyTarget
                color: tile.selected ? Theme.primary
                                     : tile.app ? Theme.withAlpha(Theme.surfaceContainerHigh, 0.93)
                                                : Theme.withAlpha(Theme.surfaceContainer, 0.54)
                border.width: tile.selected || !tile.app ? 2 : 0
                border.color: Theme.outline
                scale: tile.down ? 0.92 : 1
                Behavior on scale { NumberAnimation { duration: 120 } }

                Image {
                    id: icon

                    anchors.centerIn: parent
                    width: parent.width * 0.74
                    height: width
                    sourceSize { width: 72; height: 72 }
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                    source: tile.app ? Paths.getAppIcon(tile.app.id, tile.app) : ""
                }

                Text {
                    anchors.centerIn: parent
                    visible: icon.status !== Image.Ready
                    text: tile.app ? tile.text.slice(0, 1).toUpperCase() : "+"
                    color: tile.selected ? Theme.primaryText : Theme.surfaceText
                    font.pixelSize: 24
                    font.weight: Font.DemiBold
                }
            }

            Text {
                anchors { horizontalCenter: parent.horizontalCenter; top: badge.bottom; topMargin: 5 }
                width: parent.width - 8
                visible: !!tile.app && !tile.compact
                text: tile.text
                color: "white"
                style: Text.Outline
                styleColor: "#b3000000"
                font.pixelSize: 14
                font.weight: Font.DemiBold
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
            }
        }
    }
}
