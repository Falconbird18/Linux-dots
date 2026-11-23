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
    property var previousDragSlots: []
    property var minimizingWindow: null
    property var minimizeImage: null
    property rect minimizeStart
    property point minimizeTarget
    property bool minimizeAnimating: false
    property var overviewWindow: null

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
    onEditablePagesChanged: Qt.callLater(syncHomePages)

    function syncHomePages() {
        while (homePages.count < editablePages)
            homePages.append({});
        if (homePages.count <= editablePages)
            return;
        if (pages.currentIndex >= editablePages) {
            pages.contentItem.cancelFlick();
            pages.setCurrentIndex(editablePages - 1);
            pages.contentItem.positionViewAtIndex(editablePages - 1, ListView.Beginning);
        }
        homePages.remove(editablePages, homePages.count - editablePages);
    }

    ListModel { id: homePages }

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
        if (!dragSource)
            return;
        const dockTarget = homeDock.dropIndex(layout, dragPosition);
        let homeTarget = -1;
        if (dockTarget === -1 && homeGrid) {
            const point = homeGrid.mapFromItem(layout, dragPosition.x, dragPosition.y);
            if (point.x >= 0 && point.x < homeGrid.width && point.y >= 0 && point.y < homeGrid.height) {
                const columns = homeGrid.columns;
                const rows = Math.ceil(pageSize / columns);
                const column = Math.floor(point.x * columns / homeGrid.width);
                const row = Math.floor(point.y * rows / homeGrid.height);
                homeTarget = pages.currentIndex * pageSize + Math.min(row * columns + column, pageSize - 1);
            }
        }
        if (homeTarget === dragHomeTarget && dockTarget === dragDockTarget)
            return;
        previousDragSlots = displaySlots;
        dragHomeTarget = homeTarget;
        dragDockTarget = dockTarget;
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
        previousDragSlots = [];
        if (!commit || !source || !available)
            return;
        if (dockTarget >= 0) {
            savePins(insertPin(pins, appId, dockTarget));
        } else if (homeTarget >= 0) {
            if (saveSlots(insertSlot(slots, appId, homeTarget)) && source === "dock")
                savePins(pins.filter(id => id !== appId));
            syncHomePages();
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
        PopoutService.notificationCenterPopout?.close();
        loader.active = true;
        quickSettingsOpen.restart();
    }

    function openWallpaperChooser() {
        const loader = PopoutService.dankDashPopoutLoader;
        if (!available || !loader)
            return;
        PopoutService.closeControlCenter();
        PopoutService.closeNotificationCenter();
        loader.active = true;

        const dash = loader.item;
        if (!dash)
            return;
        dash.triggerScreen = tabletScreen;
        dash.setTriggerPosition(tabletScreen.width / 2 - 24, 42, 48, "center",
                                tabletScreen, SettingsData.Position.Top, 0, 8,
                                { useOverlayLayer: true });
        PopoutService.openDankDash("wallpaper");
    }

    function openNotifications() {
        const loader = PopoutService.notificationCenterLoader;
        if (!loader || !tabletScreen)
            return;
        dismissPanel();
        PopoutService.closeControlCenter();
        loader.active = true;
        notificationsOpen.restart();
    }

    Timer {
        id: notificationsOpen
        interval: 100
        onTriggered: {
            const popout = PopoutService.notificationCenterLoader?.item;
            if (!root.available || !popout)
                return;
            popout.setTriggerPosition(root.tabletScreen.width / 2 - 24, 42, 48, "center",
                                      root.tabletScreen, SettingsData.Position.Top, 0, 8,
                                      { useOverlayLayer: true });
            popout.open();
        }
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
        PopoutService.notificationCenterPopout?.close();
        dismissPanel();
        panel = "workspaces";
        Qt.callLater(() => {
            const active = workspaces.findIndex(workspace => workspace.id === monitor?.activeWorkspace?.id);
            if (panel === "workspaces" && active >= 0)
                taskGrid.positionViewAtIndex(active, GridView.Center);
        });
    }

    function stepWorkspace(delta) {
        const active = workspaces.findIndex(workspace => workspace.id === monitor?.activeWorkspace?.id);
        const destination = active >= 0 ? workspaces[active + delta] : null;
        if (destination)
            switchWorkspace(workspaceSelector(destination));
    }

    function switchWorkspace(id) {
        if (!monitor)
            return;
        PopoutService.closeControlCenter();
        PopoutService.closeNotificationCenter();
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
        syncHomePages();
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

    function minimizeWindow(window) {
        if (minimizingWindow)
            return;
        minimizeTarget = homePosition(window);
        minimizeStart = windowGeometry(window);
        minimizingWindow = window;
        minimizeDeadline.restart();
    }

    function homePosition(window) {
        const app = windowApp(window);
        const destination = homeDock.pinItem(app?.id);
        const slot = slots.indexOf(app?.id) - pages.currentIndex * pageSize;
        const target = destination ?? (slot >= 0 && slot < pageSize ? homeGrid?.tileAt(slot) : null) ?? homeDock;
        return target.mapToItem(desktop.contentItem, target.width / 2, target.height / 2);
    }

    function hideWindow(window) {
        hiddenOrigins[window.address] = workspaceSelector(window.workspace);
        HyprlandService.moveToWorkspace(hiddenWorkspace, window.address, false);
    }

    function windowGeometry(window) {
        const geometry = window.lastIpcObject;
        const width = geometry?.size?.[0] || tabletScreen.width * 0.76;
        const height = geometry?.size?.[1] || tabletScreen.height * 0.76;
        return Qt.rect(geometry?.at ? geometry.at[0] - (monitor?.x ?? 0) : (tabletScreen.width - width) / 2,
                       geometry?.at ? geometry.at[1] - (monitor?.y ?? 0) : (tabletScreen.height - height) / 2,
                       width, height);
    }

    function startMinimize() {
        const window = minimizingWindow;
        if (!window || minimizeAnimating)
            return;
        minimizeDeadline.stop();
        hideWindow(window);
        minimizeAnimating = true;
        minimizeMotion.restart();
    }

    Timer {
        id: minimizeDeadline
        interval: 120
        onTriggered: root.startMinimize()
    }

    function activateWindow(window) {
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
        overviewWindow = null;
        openFolder = "";
        query = "";
    }

    function handleGesture(action) {
        if (!available || editing || dragSource !== "")
            return;
        if (action === "notifications-top") {
            openNotifications();
            return;
        }
        if (action === "settings-top") {
            openQuickSettings();
            return;
        }
        if (action === "workspace-next" || action === "workspace-previous") {
            stepWorkspace(action === "workspace-next" ? 1 : -1);
            return;
        }
        const bottom = action === "bottom" || action === "bottom-overview";
        if (bottom && tabletPanel.flightPhase === "drag") {
            tabletPanel.settleFlight(action === "bottom" ? "minimize" : "overview");
            return;
        }
        if (panel) {
            if (bottom)
                tabletPanel.dismissAnimated();
            return;
        }
        const window = surfaceWindow();
        if (bottom) {
            if (minimizingWindow)
                return;
            if (PopoutService.notificationCenterPopout?.shouldBeVisible
                || PopoutService.controlCenterPopout?.shouldBeVisible) {
                PopoutService.closeNotificationCenter();
                PopoutService.closeControlCenter();
                return;
            }
            if (window && action === "bottom") {
                minimizeWindow(window);
            } else {
                panel = "overview";
            }
        } else if (action === "settings" && !window) {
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

    SocketServer {
        active: root.runtimeDir !== ""
        path: root.runtimeDir + "/surface11-tablet-gestures.sock"
        handler: Socket {
            onConnectionStateChanged: {
                if (!connected && tabletPanel.flightPhase === "drag")
                    tabletPanel.settleFlight("return");
            }
            parser: SplitParser {
                onRead: line => {
                    let message;
                    try {
                        message = JSON.parse(line);
                    } catch (error) {
                        return;
                    }
                    if (typeof message.action === "string")
                        root.handleGesture(message.action);
                    else if (message.distance === null || Number.isFinite(message.distance))
                        tabletPanel.trackFlight(message.distance);
                }
            }
        }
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
        syncHomePages();
        pages.currentIndex = Math.floor(index / pageSize);
    }

    function removeSlot(index) {
        if (!editing || !slots[index])
            return;
        const next = slots.slice();
        next[index] = null;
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

    function existingAppWindow(app) {
        const id = normalizeAppId(app.id);
        const matches = windows.filter(window => {
            const info = window.lastIpcObject;
            return [window.wayland?.appId, info?.class, info?.initialClass].some(appId => {
                if (!appId)
                    return false;
                const mappedId = Paths.moddedAppId(appId);
                return normalizeAppId(appId) === id || normalizeAppId(mappedId) === id
                    || normalizeAppId(DesktopEntries.heuristicLookup(mappedId)?.id) === id;
            });
        });
        const visible = matches.filter(window => !isHidden(window));
        const activeWorkspace = monitor?.activeWorkspace;
        return visible.find(window => window.activated)
            ?? visible.find(window => activeWorkspace && window.workspace?.id === activeWorkspace.id)
            ?? visible[0] ?? matches[0] ?? null;
    }

    function normalizeAppId(id) {
        return (id ?? "").toLowerCase().replace(/\.desktop$/, "");
    }

    function launch(app) {
        if (!available || !app)
            return;
        const window = existingAppWindow(app);
        if (window)
            activateWindow(window);
        else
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

                    Button {
                        anchors.fill: parent
                        enabled: !root.editing
                        Accessible.name: qsTr("Choose wallpaper")
                        background: Rectangle {
                            color: parent.down ? Theme.withAlpha(Theme.surface, 0.18) : "transparent"
                            radius: 31
                        }
                        contentItem: Item {}
                        onClicked: root.openWallpaperChooser()
                    }
                }

                TabletWidget {
                    visible: !root.media?.trackTitle
                    tint: Theme.secondaryContainer
                    foreground: Theme.onSecondaryContainer
                    iconName: BatteryService.isCharging ? "battery_charging_full" : "battery_full"
                    headline: BatteryService.batteryAvailable ? BatteryService.displayBatteryLevelText + "%" : qsTr("Media")
                    detail: BatteryService.batteryAvailable ? BatteryService.batteryStatus : ""
                }

                Rectangle {
                    id: nowPlaying
                    visible: !!root.media?.trackTitle
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumWidth: 0
                    Layout.preferredWidth: 1
                    radius: 31
                    color: Theme.secondaryContainer
                    property real elapsed: 0

                    function updateProgress() { elapsed = root.media?.position ?? 0; }
                    onVisibleChanged: updateProgress()
                    Connections {
                        target: root.media
                        function onPositionChanged() { nowPlaying.updateProgress(); }
                        function onTrackTitleChanged() { nowPlaying.updateProgress(); }
                    }
                    Timer {
                        interval: 1000
                        repeat: true
                        running: nowPlaying.visible && !!root.media?.isPlaying
                        onTriggered: nowPlaying.updateProgress()
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: nowPlaying.height < 150 ? 10 : 15
                        spacing: 5

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 9
                            ClippingRectangle {
                                Layout.preferredWidth: 46
                                Layout.preferredHeight: 46
                                radius: 13
                                color: Theme.surfaceContainerHigh
                                TabletGlyph {
                                    anchors.centerIn: parent
                                    glyph: "graphic_eq"
                                    color: Theme.surfaceText
                                }
                                Image {
                                    anchors.fill: parent
                                    asynchronous: true
                                    source: root.media?.trackArtUrl ?? ""
                                    fillMode: Image.PreserveAspectCrop
                                }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                Text {
                                    Layout.fillWidth: true
                                    text: root.media?.trackTitle ?? ""
                                    elide: Text.ElideRight
                                    color: Theme.onSecondaryContainer
                                    font.pixelSize: 17
                                    font.weight: Font.DemiBold
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: root.media?.trackArtist ?? ""
                                    elide: Text.ElideRight
                                    color: Theme.onSecondaryContainer
                                    opacity: 0.8
                                    font.pixelSize: 13
                                }
                            }
                        }

                        Item { Layout.fillHeight: true }
                        Rectangle {
                            visible: (root.media?.length ?? 0) > 0
                            Layout.fillWidth: true
                            Layout.preferredHeight: 4
                            radius: 2
                            color: Theme.withAlpha(Theme.onSecondaryContainer, 0.25)
                            Rectangle {
                                height: parent.height
                                width: parent.width * Math.max(0, Math.min(1, nowPlaying.elapsed / Math.max(1, root.media?.length ?? 0)))
                                radius: 2
                                color: Theme.onSecondaryContainer
                            }
                        }
                        RowLayout {
                            Layout.alignment: Qt.AlignHCenter
                            spacing: 6
                            TabletIconButton {
                                Layout.preferredWidth: 42
                                Layout.preferredHeight: 38
                                iconName: "skip_previous"
                                Accessible.name: qsTr("Previous track")
                                enabled: !!root.media?.canGoPrevious
                                onClicked: root.media?.previous()
                            }
                            TabletIconButton {
                                Layout.preferredWidth: 55
                                Layout.preferredHeight: 38
                                emphasized: true
                                iconName: root.media?.isPlaying ? "pause" : "play_arrow"
                                Accessible.name: root.media?.isPlaying ? qsTr("Pause") : qsTr("Play")
                                enabled: !!root.media?.canTogglePlaying
                                onClicked: root.media?.togglePlaying()
                            }
                            TabletIconButton {
                                Layout.preferredWidth: 42
                                Layout.preferredHeight: 38
                                iconName: "skip_next"
                                Accessible.name: qsTr("Next track")
                                enabled: !!root.media?.canGoNext
                                onClicked: root.media?.next()
                            }
                        }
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
                    model: homePages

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
                                function tileAt(index) { return homeTiles.itemAt(index); }

                                anchors { horizontalCenter: parent.horizontalCenter; top: parent.top }
                                columns: !layout.portrait && width >= 780 ? 6 : width >= 420 ? 4 : 3
                                width: parent.width
                                height: Math.min(parent.height, Math.ceil(root.pageSize / columns) * 168)

                                Repeater {
                                    id: homeTiles
                                    model: root.pageSize

                                    TabletAppTile {
                                        id: homeTile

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
                                            const previous = root.previousDragSlots.indexOf(app.id) - page.index * root.pageSize;
                                            if (previous >= 0 && previous < root.pageSize && previous !== index) {
                                                slideFrom((previous % grid.columns - index % grid.columns) * width,
                                                          (Math.floor(previous / grid.columns) - Math.floor(index / grid.columns)) * height);
                                            }
                                        }
                                        wiggle: root.editing && root.dragSource === "" && !!app
                                        wigglePhase: index % 3
                                        showRemove: wiggle
                                        onRemoveRequested: root.removeSlot(slot)

                                        TileDragArea {
                                            anchors.fill: parent
                                            source: "home"
                                            index: homeTile.slot
                                            app: homeTile.app
                                            onTapped: root.tapSlot(homeTile.slot)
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
            onVisibleChanged: {
                if (visible)
                    lift.restart();
            }
            TabletAppTile {
                x: root.dragPosition.x - width / 2
                y: root.dragPosition.y - height / 2
                width: 69
                height: 69
                compact: true
                app: root.dragApp
                opacity: 0.94
                NumberAnimation on scale {
                    id: lift
                    running: false
                    from: 0.94; to: 1.13; duration: 195
                    easing.type: Easing.OutBack
                }
            }
        }
    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && !root.hasForegroundApp && root.panel !== "overview" && root.panel !== "workspaces"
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
        implicitWidth: 112
        implicitHeight: 32
        color: "transparent"
        exclusiveZone: 0
        exclusionMode: ExclusionMode.Normal
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-navigation"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Button {
            anchors.fill: parent
            Accessible.name: qsTr("Workspaces")
            Accessible.description: qsTr("Tap to browse. Swipe sideways along the bottom edge to switch.")
            onClicked: root.openWorkspaces()
            background: Item {
                Rectangle {
                    anchors.centerIn: parent
                    width: 64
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

        property string flightPhase: ""
        property rect overviewStart
        property var overviewCard: null
        property var companionWindow: null
        property var companionCard: null
        property rect companionStart
        property real companionStartOpacity: 0
        property real dragProgress: 0
        property rect settleStart
        property rect settleTarget
        property real settleProgress: 0
        property real settleFromOpacity: 0
        property real settleFromBlur: 0
        readonly property real backdropBlur: flightPhase === "drag" ? Math.min(1, dragProgress * 1.65)
            : flightPhase === "overview" ? settleFromBlur + (1 - settleFromBlur) * settleProgress
            : flightPhase === "open" ? 1 - settleProgress
            : flightPhase ? settleFromBlur * (1 - settleProgress) : 1

        function mixRect(a, b, t) {
            return Qt.rect(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
                           a.width + (b.width - a.width) * t, a.height + (b.height - a.height) * t);
        }

        function centeredBounds(origin, progress) {
            const scale = 1 - 0.48 * progress;
            const width = origin.width * scale;
            const height = origin.height * scale;
            const centerX = origin.x + origin.width / 2;
            const centerY = origin.y + origin.height / 2;
            return Qt.rect(centerX + (tabletPanel.width / 2 - centerX) * progress - width / 2,
                           centerY + (tabletPanel.height / 2 - centerY) * progress - height / 2,
                           width, height);
        }

        function openCard(window, preview) {
            if (flightPhase || leave.running)
                return;
            if (!window?.wayland) {
                root.activateWindow(window);
                root.dismissPanel();
                return;
            }
            enter.stop();
            panelContent.sheetOpacity = 1;
            sheetOffset.x = 0;
            sheetOffset.y = 0;
            overviewCard = preview;
            overviewStart = root.windowGeometry(window);
            settleFromOpacity = 1;
            settleProgress = 0;
            flightPhase = "open";
            root.overviewWindow = window;
            root.activateWindow(window);
            openDeadline.restart();
            startOpenMotion();
        }

        function startOpenMotion() {
            if (flightPhase !== "open" || !flightReady || overviewMotion.running)
                return;
            openDeadline.stop();
            overviewStart = root.windowGeometry(root.overviewWindow);
            overviewMotion.restart();
        }
        readonly property bool flightReady: overviewPreview.item?.hasContent ?? false
        readonly property real overviewOpacity: flightPhase === "drag" ? 0
            : flightPhase === "overview" ? settleFromOpacity + (1 - settleFromOpacity) * settleProgress
            : flightPhase ? settleFromOpacity * (1 - settleProgress) : 1

        function trackFlight(distance) {
            if (distance === null) {
                if (flightPhase === "drag")
                    settleFlight("return");
                return;
            }
            if (!root.available || root.editing || root.dragSource || root.minimizingWindow)
                return;
            if (!flightPhase && !root.panel) {
                if (PopoutService.notificationCenterPopout?.shouldBeVisible
                    || PopoutService.controlCenterPopout?.shouldBeVisible)
                    return;
                const window = root.surfaceWindow();
                if (!window?.wayland)
                    return;
                overviewStart = root.windowGeometry(window);
                dragProgress = 0;
                flightPhase = "drag";
                root.overviewWindow = window;
                root.panel = "overview";
            }
            if (flightPhase === "drag")
                dragProgress = 1 - Math.exp(-Math.max(0, distance) / 0.25);
        }

        function settleFlight(phase) {
            const preview = overviewPreview.item;
            if (!flightReady || !preview || (phase === "overview" && !overviewCard)) {
                const window = root.overviewWindow;
                clearFlight();
                if (phase === "overview")
                    enter.restart();
                else {
                    root.dismissPanel();
                    if (phase === "minimize" && window)
                        root.minimizeWindow(window);
                }
                return;
            }
            settleStart = preview.bounds;
            companionStart = preview.companionBounds;
            companionStartOpacity = preview.companionOpacity;
            settleFromOpacity = overviewOpacity;
            settleFromBlur = backdropBlur;
            settleProgress = 0;
            settleTarget = phase === "overview" ? preview.destination : overviewStart;
            if (phase === "minimize") {
                const target = root.homePosition(root.overviewWindow);
                settleTarget = Qt.rect(target.x - 23, target.y - 23, 46, 46);
            }
            flightPhase = phase;
            overviewMotion.restart();
        }

        function clearFlight() {
            overviewMotion.stop();
            openDeadline.stop();
            root.overviewWindow = null;
            overviewCard = null;
            companionWindow = null;
            companionCard = null;
            flightPhase = "";
        }

        function dismissAnimated() {
            if (leave.running || flightPhase)
                return;
            if (root.panel === "overview") {
                const window = root.surfaceWindow();
                const index = root.windows.indexOf(window);
                const card = index >= 0 ? taskGrid.itemAtIndex(index) : null;
                if (window?.wayland && card?.previewItem) {
                    openCard(window, card.previewItem);
                    return;
                }
            }
            enter.stop();
            leave.start();
        }

        Connections {
            target: root
            function onAvailableChanged() {
                if (!root.available && tabletPanel.flightPhase)
                    root.dismissPanel();
            }
            function onPanelChanged() {
                leave.stop();
                enter.stop();
                if (root.panel === "overview" && root.overviewWindow) {
                    panelContent.sheetOpacity = 1;
                    sheetOffset.x = 0;
                    sheetOffset.y = 0;
                    Qt.callLater(() => {
                        if (!root.overviewWindow || root.panel !== "overview")
                            return;
                        const index = root.windows.indexOf(root.overviewWindow);
                        taskGrid.forceLayout();
                        if (index >= 0) {
                            taskGrid.positionViewAtIndex(index, GridView.Center);
                            taskGrid.forceLayout();
                            tabletPanel.overviewCard = taskGrid.itemAtIndex(index)?.previewItem ?? null;
                            const next = index + 1 < taskGrid.count ? index + 1 : index - 1;
                            if (next >= 0) {
                                const window = root.windows[next];
                                if (window?.wayland) {
                                    tabletPanel.companionWindow = window;
                                    tabletPanel.companionCard = taskGrid.itemAtIndex(next)?.previewItem ?? null;
                                }
                            }
                        }
                    });
                } else {
                    tabletPanel.clearFlight();
                    if (root.panel)
                        enter.restart();
                }
            }
        }

        Item {
            anchors.fill: parent
            visible: tabletPanel.taskMode
            opacity: tabletPanel.flightPhase === "open" ? 1
                : tabletPanel.flightPhase ? (tabletPanel.flightReady
                    && (tabletPanel.dragProgress > 0 || tabletPanel.flightPhase !== "drag") ? 1 : 0)
                : root.panel === "overview" ? panelContent.sheetOpacity : 1

            Rectangle {
                anchors.fill: parent
                color: Theme.primaryContainer
            }

            Image {
                id: taskWallpaper
                anchors.fill: parent
                visible: tabletPanel.flightPhase !== ""
                source: root.wallpaper ? Paths.toFileUrl(root.wallpaper) : ""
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
                opacity: tabletPanel.backdropBlur
            }

            Rectangle {
                anchors.fill: parent
                color: "#24ffffff"
                opacity: tabletPanel.backdropBlur
            }
        }

        ColumnLayout {
            id: panelContent
            anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; bottom: parent.bottom; topMargin: 24; bottomMargin: 36 }
            width: root.homeWidth(parent.width, parent.height)
            spacing: 14
            property real sheetOpacity: 1
            opacity: sheetOpacity * (tabletPanel.flightPhase === "drag" && !tabletPanel.flightReady
                ? 0 : tabletPanel.overviewOpacity)
            enabled: !leave.running && !root.overviewWindow
            focus: root.panel === "overview"
            Keys.onEscapePressed: tabletPanel.dismissAnimated()
            transform: Translate { id: sheetOffset }

            ParallelAnimation {
                id: enter
                NumberAnimation {
                    target: panelContent; property: "sheetOpacity"
                    from: 0; to: 1; duration: root.panel === "overview" ? 290 : 175
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: sheetOffset; property: "x"
                    from: root.panel === "overview" ? -tabletPanel.width * 0.22 : 0
                    to: 0; duration: 335
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: sheetOffset; property: "y"
                    from: root.panel === "overview" ? 0 : 20; to: 0; duration: 270
                    easing.type: Easing.OutQuart
                }
            }

            ParallelAnimation {
                id: leave
                NumberAnimation {
                    target: panelContent; property: "sheetOpacity"; to: 0
                    duration: root.panel === "overview" ? 260 : 145
                    easing.type: Easing.InQuad
                }
                NumberAnimation {
                    target: sheetOffset; property: "x"
                    to: root.panel === "overview" ? -tabletPanel.width * 0.22 : 0
                    duration: root.panel === "overview" ? 260 : 145
                    easing.type: Easing.InCubic
                }
                NumberAnimation {
                    target: sheetOffset; property: "y"; to: root.panel === "overview" ? 0 : 14; duration: 145
                    easing.type: Easing.InQuad
                }
                onFinished: root.dismissPanel()
            }

            TabletIconButton {
                visible: root.panel === "workspaces"
                Layout.alignment: Qt.AlignRight
                iconName: "close"
                Accessible.name: qsTr("Close workspaces")
                onClicked: tabletPanel.dismissAnimated()
                Keys.onEscapePressed: tabletPanel.dismissAnimated()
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
                    Keys.onEscapePressed: tabletPanel.dismissAnimated()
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
                    onClicked: tabletPanel.dismissAnimated()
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
                readonly property real squareSize: Math.min(218, cellWidth - 24)
                cellHeight: squareSize + 48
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
                        width: folderGrid.squareSize
                        height: width
                        padding: 0
                        scale: down ? 0.96 : 1
                        Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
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
                        anchors { top: folderCard.bottom; topMargin: 9; horizontalCenter: parent.horizontalCenter }
                        width: folderCard.width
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
                cellWidth: workspaceMode ? Math.round(width * (portrait ? 0.83 : 0.64)) : width / columns
                cellHeight: workspaceMode ? height : Math.floor(height / rows)
                model: visible ? (workspaceMode ? [...root.workspaces, null] : root.windows) : []
                boundsBehavior: Flickable.DragAndOvershootBounds
                boundsMovement: Flickable.FollowBounds
                flickDeceleration: 1150
                maximumFlickVelocity: 2400
                rebound: Transition {
                    NumberAnimation {
                        properties: "x,y"
                        duration: 330
                        easing.type: Easing.OutBack
                        easing.overshoot: 0.65
                    }
                }
                snapMode: workspaceMode ? GridView.SnapOneRow : GridView.NoSnap
                removeDisplaced: Transition {
                    NumberAnimation { properties: "x,y"; duration: 245; easing.type: Easing.OutCubic }
                }

                delegate: Item {
                    id: card
                    readonly property alias previewItem: preview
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
                            tabletPanel.openCard(modelData, preview);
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
                        anchors.margins: card.workspaceMode ? 14 : taskGrid.portrait ? 7 : 10
                        readonly property real removalProgress: Math.min(1, -card.displacement / Math.max(1, card.height))
                        scale: 1 - 0.28 * removalProgress
                        transform: Translate {
                            x: !card.workspaceMode && tabletPanel.flightPhase && card.modelData !== root.overviewWindow
                                && card.modelData !== tabletPanel.companionWindow
                                ? -taskGrid.width * 0.22 * (1 - tabletPanel.overviewOpacity) : 0
                            y: card.displacement
                        }
                        opacity: 1 - 0.85 * removalProgress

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
                            }

                            ClippingRectangle {
                                id: preview
                                opacity: !card.workspaceMode && ((root.overviewWindow === card.modelData && tabletPanel.flightReady)
                                    || (tabletPanel.companionWindow === card.modelData && overviewPreview.item?.companionReady)) ? 0 : 1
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

            RowLayout {
                visible: taskGrid.visible && taskGrid.workspaceMode && root.workspaces.length > 1
                Layout.alignment: Qt.AlignHCenter
                spacing: 5
                Repeater {
                    model: root.workspaces
                    TabletIconButton {
                        required property var modelData
                        required property int index
                        Layout.preferredWidth: 44
                        Layout.preferredHeight: 40
                        iconName: modelData.id === root.monitor?.activeWorkspace?.id ? "radio_button_checked" : "radio_button_unchecked"
                        Accessible.name: qsTr("Preview workspace %1").arg(modelData.name)
                        emphasized: modelData.id === root.monitor?.activeWorkspace?.id
                        onClicked: taskGrid.positionViewAtIndex(index, GridView.Center)
                    }
                }
            }

            TabletDock {
                visible: taskGrid.visible
                Layout.alignment: Qt.AlignHCenter
                Layout.bottomMargin: 2
                availableWidth: panelContent.width
                entries: root.dockApps
            }
        }
        Loader {
            id: overviewPreview
            anchors.fill: parent
            active: root.available && root.panel === "overview" && !!root.overviewWindow
            onLoaded: tabletPanel.startOpenMotion()

            sourceComponent: Item {
                id: flight
                readonly property alias hasContent: flightThumbnail.hasContent
                readonly property rect origin: tabletPanel.overviewStart
                readonly property rect destination: tabletPanel.overviewCard
                    ? tabletPanel.overviewCard.mapToItem(overviewPreview, 0, 0,
                        tabletPanel.overviewCard.width, tabletPanel.overviewCard.height)
                    : Qt.rect(origin.x + origin.width * 0.18, origin.y - origin.height * 0.10,
                              origin.width * 0.64, origin.height * 0.64)
                readonly property rect bounds: {
                    if (tabletPanel.flightPhase === "drag")
                        return tabletPanel.centeredBounds(origin, tabletPanel.dragProgress);
                    const t = tabletPanel.settleProgress;
                    if (tabletPanel.flightPhase === "open") {
                        const center = tabletPanel.centeredBounds(origin, 0.58);
                        return tabletPanel.mixRect(tabletPanel.mixRect(destination, center, t),
                                                   tabletPanel.mixRect(center, origin, t), t);
                    }
                    return tabletPanel.mixRect(tabletPanel.settleStart, tabletPanel.settleTarget, t);
                }

                readonly property bool companionReady: companionPreview.item?.hasContent ?? false
                readonly property rect companionDestination: tabletPanel.companionCard
                    ? tabletPanel.companionCard.mapToItem(overviewPreview, 0, 0,
                        tabletPanel.companionCard.width, tabletPanel.companionCard.height)
                    : tabletPanel.companionStart
                readonly property rect companionBounds: {
                    if (tabletPanel.flightPhase !== "drag") {
                        const destination = tabletPanel.flightPhase === "overview" ? companionDestination : bounds;
                        return tabletPanel.mixRect(tabletPanel.companionStart, destination, tabletPanel.settleProgress);
                    }
                    const front = tabletPanel.centeredBounds(origin, tabletPanel.dragProgress);
                    const scale = 0.9;
                    const width = front.width * scale;
                    const height = front.height * scale;
                    const offset = tabletPanel.width * 0.38 * tabletPanel.dragProgress;
                    return Qt.rect(front.x + (front.width - width) / 2 + offset,
                                   front.y + (front.height - height) / 2 + offset * 0.12,
                                   width, height);
                }
                readonly property real companionOpacity: {
                    if (tabletPanel.flightPhase === "drag")
                        return Math.min(1, Math.max(0, (tabletPanel.dragProgress - 0.18) / 0.45));
                    const target = tabletPanel.flightPhase === "overview" && tabletPanel.companionCard ? 1 : 0;
                    return tabletPanel.companionStartOpacity + (target - tabletPanel.companionStartOpacity)
                        * tabletPanel.settleProgress;
                }

                Loader {
                    id: companionPreview
                    active: !!tabletPanel.companionWindow
                    sourceComponent: WindowThumbnail {
                        window: tabletPanel.companionWindow
                        opacity: !flight.hasContent || !hasContent ? 0.001 : Math.max(0.001, flight.companionOpacity)
                        x: flight.companionBounds.x
                        y: flight.companionBounds.y
                        width: flight.companionBounds.width
                        height: flight.companionBounds.height
                        radius: 18 * flight.companionOpacity
                    }
                }

                onHasContentChanged: tabletPanel.startOpenMotion()

                WindowThumbnail {
                    id: flightThumbnail
                    window: root.overviewWindow
                    opacity: !hasContent ? 0.001
                        : tabletPanel.flightPhase === "minimize" ? 1 - Math.pow(tabletPanel.settleProgress, 5)
                        : 1
                    x: flight.bounds.x
                    y: flight.bounds.y
                    width: flight.bounds.width
                    height: flight.bounds.height
                    radius: 18 * (tabletPanel.flightPhase === "drag" ? tabletPanel.dragProgress
                        : tabletPanel.flightPhase === "open" ? 1 - tabletPanel.settleProgress
                        : tabletPanel.dragProgress + ((tabletPanel.flightPhase === "overview" ? 1 : 0)
                            - tabletPanel.dragProgress) * tabletPanel.settleProgress)
                }
            }
        }

        Timer {
            id: openDeadline
            interval: 200
            onTriggered: root.dismissPanel()
        }

        NumberAnimation {
            id: overviewMotion
            target: tabletPanel
            property: "settleProgress"
            from: 0
            to: 1
            duration: tabletPanel.flightPhase === "overview" || tabletPanel.flightPhase === "open" ? 310 : 240
            easing.type: Easing.OutCubic
            onFinished: {
                const phase = tabletPanel.flightPhase;
                if (phase === "minimize" && root.overviewWindow)
                    root.hideWindow(root.overviewWindow);
                tabletPanel.clearFlight();
                if (phase !== "overview")
                    root.dismissPanel();
            }
        }
    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && root.minimizingWindow !== null
        anchors { left: true; right: true; top: true; bottom: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-minimize"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}

        ScreencopyView {
            width: Math.max(1, Math.min(512, root.minimizeStart.width))
            height: width * root.minimizeStart.height / Math.max(1, root.minimizeStart.width)
            opacity: 0.001
            captureSource: root.minimizeAnimating ? null : root.minimizingWindow?.wayland ?? null
            onHasContentChanged: {
                if (!hasContent || !root.minimizingWindow || root.minimizeAnimating)
                    return;
                const window = root.minimizingWindow;
                grabToImage(result => {
                    if (root.minimizingWindow === window && !root.minimizeAnimating) {
                        root.minimizeImage = result;
                        root.startMinimize();
                    }
                });
            }
        }

        ClippingRectangle {
            id: minimizePreview
            property real progress: 0
            readonly property rect origin: root.minimizeStart
            readonly property real size: root.minimizeImage ? 46 : 38
            visible: root.minimizeAnimating
            width: origin.width + (size - origin.width) * progress
            height: origin.height + (size - origin.height) * progress
            x: origin.x + (root.minimizeTarget.x - size / 2 - origin.x) * progress
            y: origin.y + (root.minimizeTarget.y - size / 2 - origin.y) * progress
            opacity: (root.minimizeImage ? 1 : 0.30) * (1 - Math.pow(progress, 4))
            radius: 14 + 10 * progress
            color: Theme.surfaceContainer

            Image {
                anchors.fill: parent
                visible: !!root.minimizeImage
                source: root.minimizeImage?.url ?? ""
                fillMode: Image.PreserveAspectCrop
            }

            NumberAnimation on progress {
                id: minimizeMotion
                running: false
                from: 0; to: 1; duration: 300
                easing.type: Easing.InOutCubic
                onFinished: {
                    root.minimizingWindow = null;
                    root.minimizeImage = null;
                    root.minimizeAnimating = false;
                }
            }
        }
    }

    component TabletGlyph: Item {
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

    component WindowThumbnail: ClippingRectangle {
        id: thumbnail
        required property var window
        readonly property alias hasContent: capture.hasContent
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

        function pinItem(id) {
            return id ? pinnedTiles.itemAt(entries.findIndex(app => app.id === id)) : null;
        }
        Behavior on implicitWidth {
            enabled: root.dragSource === ""
            NumberAnimation { duration: 210; easing.type: Easing.OutCubic }
        }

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
                id: pinnedTiles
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
                    wiggle: bar.editable && root.editing && root.dragSource === ""
                    wigglePhase: index % 3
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
        leftPadding: 0
        rightPadding: 0
        topPadding: 0
        bottomPadding: 0
        leftInset: 0
        rightInset: 0
        topInset: 0
        bottomInset: 0
        opacity: enabled ? 1 : 0.42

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
            Behavior on color { ColorAnimation { duration: 145 } }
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
        property bool wiggle: false
        property bool showRemove: false
        signal removeRequested
        property int wigglePhase: 0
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
        leftPadding: 0
        rightPadding: 0
        topPadding: 0
        bottomPadding: 0
        leftInset: 0
        rightInset: 0
        topInset: 0
        bottomInset: 0
        enabled: (!!app || emptyTarget) && !dimmed
        opacity: displaced ? 0.22 : dimmed ? 0.48 : 1
        Behavior on opacity { NumberAnimation { duration: 130 } }
        Accessible.name: app?.name ?? qsTr("Empty slot")

        background: Item {}

        TabletIconButton {
            visible: tile.showRemove
            z: 5
            x: Math.max(0, (tile.width - badge.width) / 2 - width / 3)
            y: Math.max(0, (tile.height - badge.height) / 2 - 10 - height / 3)
            width: 40
            height: 40
            emphasized: true
            iconName: "close"
            Accessible.name: qsTr("Remove %1 from home").arg(tile.text)
            onClicked: tile.removeRequested()
        }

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
                Behavior on scale { NumberAnimation { duration: 185; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 130 } }

                SequentialAnimation on rotation {
                    running: tile.wiggle
                    loops: Animation.Infinite
                    onStopped: badge.rotation = 0
                    NumberAnimation { to: tile.wigglePhase === 1 ? -2.2 : 2.2; duration: 145 + tile.wigglePhase * 17; easing.type: Easing.InOutSine }
                    NumberAnimation { to: tile.wigglePhase === 1 ? 2.2 : -2.2; duration: 145 + tile.wigglePhase * 17; easing.type: Easing.InOutSine }
                }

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
