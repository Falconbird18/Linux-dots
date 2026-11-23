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
    property bool workspaceMode: false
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
    readonly property int windowRadius: 12
    readonly property int previewRadius: 18
    readonly property var overviewWindows: {
        if (!workspaceMode)
            return windows;
        const active = monitor?.activeWorkspace;
        return active ? windows.filter(window => window.workspace?.id === active.id && !isHidden(window)) : [];
    }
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

    readonly property var recentApps: AppUsageHistoryData.getRankedApps()
        .sort((a, b) => b.lastUsed - a.lastUsed)
        .map(entry => byId[entry.id]).filter(Boolean)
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

    property var recentWindowAddresses: []

    Connections {
        target: Hyprland
        function onActiveToplevelChanged() {
            const address = Hyprland.activeToplevel?.address;
            if (!address)
                return;
            const open = new Set(root.windows.map(window => window.address));
            root.recentWindowAddresses = [address, ...root.recentWindowAddresses
                .filter(previous => previous !== address && open.has(previous))];
        }
    }

    property var windowPreviewCache: ({})
    readonly property var pendingWindowPreviews: new Map()
    property int previewCacheEpoch: 0
    readonly property var previewSourceWindow: available && !panel ? surfaceWindow() : null

    onWindowsChanged: {
        const open = new Set(windows.map(window => window.address));
        const entries = Object.entries(windowPreviewCache).filter(([address]) => open.has(address));
        if (entries.length !== Object.keys(windowPreviewCache).length)
            windowPreviewCache = Object.fromEntries(entries);
    }

    function rememberWindowPreview(window, source, refresh) {
        const address = window?.address;
        const size = source.sourceSize;
        const stamp = Date.now();
        if (!available || !address || !source.hasContent || source.captureSource !== window.wayland
            || size.width <= 0 || size.height <= 0 || stamp - (pendingWindowPreviews.get(address) ?? 0) < 900
            || (!refresh && windowPreviewCache[address]))
            return;
        const scale = Math.min(1, 576 / Math.max(size.width, size.height));
        const pixels = Qt.size(Math.max(1, Math.round(size.width * scale)),
                               Math.max(1, Math.round(size.height * scale)));
        const epoch = previewCacheEpoch;
        pendingWindowPreviews.set(address, stamp);
        const requested = source.grabToImage(result => {
            if (pendingWindowPreviews.get(address) === stamp)
                pendingWindowPreviews.delete(address);
            if (!available || epoch !== previewCacheEpoch || !result || !windows.some(item => item === window))
                return;
            const entries = Object.entries(windowPreviewCache).filter(([key]) => key !== address);
            entries.push([address, { image: result, size: pixels }]);
            windowPreviewCache = Object.fromEntries(entries.slice(-20));
        }, pixels);
        if (!requested)
            pendingWindowPreviews.delete(address);
    }

    function rankOverviewWindows(windows) {
        const activeAddress = Hyprland.activeToplevel?.address;
        const observed = new Map(recentWindowAddresses.map((address, index) => [address, index]));
        const rank = window => {
            if (window.address === activeAddress)
                return -1;
            if (observed.has(window.address))
                return observed.get(window.address);
            const history = window.lastIpcObject?.focusHistoryID;
            return Number.isInteger(history) && history >= 0 ? observed.size + history : Infinity;
        };
        return Array.from(windows).sort((a, b) => rank(a) - rank(b));
    }

    function windowApp(window) {
        const id = window?.wayland?.appId || window?.lastIpcObject?.class || "";
        return id ? DesktopEntries.heuristicLookup(id) : null;
    }

    function windowPreviewWidth(window, sourceSize, containerWidth, height) {
        const info = window?.lastIpcObject;
        if (info?.fullscreen > 0)
            return containerWidth;
        const size = info?.size;
        const aspect = sourceSize.width > 0 && sourceSize.height > 0
            ? sourceSize.width / sourceSize.height
            : size?.[0] > 0 && size?.[1] > 0 ? size[0] / size[1]
            : containerWidth / height;
        return Math.min(containerWidth, height * aspect);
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

    function openOverview() {
        if (!available || panel === "overview")
            return;
        if (editing)
            finishEditing();
        PopoutService.closeControlCenter();
        PopoutService.closeNotificationCenter();
        dismissPanel();
        panel = "overview";
    }

    function stepWorkspace(delta) {
        const active = workspaces.findIndex(workspace => workspace.id === monitor?.activeWorkspace?.id);
        const destination = active >= 0 ? workspaces[active + delta] : null;
        if (destination)
            switchWorkspace(workspaceSelector(destination));
    }

    function switchWorkspace(id) {
        if (!monitor || id === null || tabletPanel.movingWindow)
            return;
        PopoutService.closeControlCenter();
        PopoutService.closeNotificationCenter();
        if (!workspaceMode)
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
        workspaceMode = false;
        overviewWindow = null;
        query = "";
    }

    function handleGesture(action) {
        if (!available || editing || dragSource !== "")
            return;
        if (action === "notifications-top") {
            quickSettingsOpen.stop();
            if (notificationsOpen.running || PopoutService.notificationCenterPopout?.shouldBeVisible) {
                notificationsOpen.stop();
                PopoutService.closeNotificationCenter();
            } else {
                openNotifications();
            }
            return;
        }
        if (action === "settings-edge") {
            notificationsOpen.stop();
            if (quickSettingsOpen.running || PopoutService.controlCenterPopout?.shouldBeVisible) {
                quickSettingsOpen.stop();
                PopoutService.closeControlCenter();
            } else {
                openQuickSettings();
            }
            return;
        }
        if (tabletPanel.movingWindow)
            return;
        if (action === "workspace-exit") {
            if (panel === "overview" && workspaceMode)
                tabletPanel.finishWorkspaceReveal(false);
            return;
        }
        if (action === "workspace-swipe-next" || action === "workspace-swipe-previous") {
            if (workspaceMode)
                stepWorkspace(action === "workspace-swipe-next" ? 1 : -1);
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
        if (action === "launcher") {
            if (panel === "launcher" || (panel === "overview" && !workspaceMode))
                tabletPanel.dismissAnimated();
            else if (!panel && !hasForegroundApp && !ToplevelManager.activeToplevel?.screens?.includes(tabletScreen)) {
                PopoutService.closeNotificationCenter();
                PopoutService.closeControlCenter();
                panel = "launcher";
            }
            return;
        }
        if (panel) {
            if (bottom && panel === "overview" && !tabletPanel.flightPhase && !leave.running) {
                if (!workspaceMode)
                    tabletPanel.finishWorkspaceReveal(true);
            } else if (bottom) {
                tabletPanel.dismissAnimated();
            }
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
            return root.workspaceMode ? "overview-workspaces" : root.panel || "home";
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
        AppUsageHistoryData.addAppUsage(app);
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
            previewCacheEpoch++;
            pendingWindowPreviews.clear();
            windowPreviewCache = {};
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
        mask: Region {
            item: layout
            Region { item: pages.visible ? pages : null }
        }

        ScreencopyView {
            id: foregroundPreview
            opacity: 0.001
            width: Math.max(1, Math.min(576, sourceSize.width))
            height: Math.max(1, width * sourceSize.height / Math.max(1, sourceSize.width))
            captureSource: root.previewSourceWindow?.wayland ?? null
            live: false
            onHasContentChanged: {
                if (hasContent)
                    root.rememberWindowPreview(root.previewSourceWindow, foregroundPreview, true);
            }

            Timer {
                interval: 2200
                repeat: true
                running: foregroundPreview.captureSource !== null
                onTriggered: {
                    foregroundPreview.captureFrame();
                    foregroundPreviewRefresh.restart();
                }
            }

            Timer {
                id: foregroundPreviewRefresh
                interval: 150
                onTriggered: root.rememberWindowPreview(root.previewSourceWindow, foregroundPreview, true)
            }

            onCaptureSourceChanged: {
                foregroundPreviewRefresh.stop();
                if (captureSource) {
                    Qt.callLater(() => {
                        if (foregroundPreview.captureSource)
                            foregroundPreview.captureFrame();
                    });
                }
            }
        }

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
                    Accessible.name: qsTr("Exposé")
                    onClicked: root.openOverview()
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
                readonly property real sideInset: Math.max(0, (desktop.width - layout.width) / 2)

                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: -sideInset
                Layout.rightMargin: -sideInset
                spacing: 72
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
                                width: layout.width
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
        visible: root.available && !root.hasForegroundApp && root.panel !== "overview"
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

        mask: Region { item: workspaceHandle }

        Item {
            id: workspaceHandle
            anchors.centerIn: parent
            width: 72
            height: 24
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Exposé")
            Accessible.description: qsTr("Touch and hold to open Exposé")
            Accessible.onPressAction: root.openOverview()

            TapHandler {
                gesturePolicy: TapHandler.DragThreshold
                onLongPressed: root.openOverview()
            }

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

    PanelWindow {
        id: tabletPanel

        readonly property bool taskMode: root.panel === "overview"
        screen: root.tabletScreen
        visible: root.available && root.panel !== ""
        anchors { top: true; bottom: true; left: true; right: true }
        color: taskMode ? "transparent" : Theme.withAlpha(Theme.surface, 0.96)
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-panel"
        WlrLayershell.keyboardFocus: root.panel === "launcher" ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand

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
        property real minimizeCoverOpacity: 1
        readonly property real backdropBlur: flightPhase === "drag" ? Math.min(1, dragProgress * 1.65)
            : flightPhase === "overview" || flightPhase === "minimize"
                ? settleFromBlur + (1 - settleFromBlur) * settleProgress
            : flightPhase === "open" ? 1
            : flightPhase ? settleFromBlur * (1 - settleProgress) : 1

        readonly property real workspaceStripHeight: height / 3
        property real workspaceReveal: 0
        property real workspaceLayout: 0
        property real workspaceLayoutTarget: 0
        property int workspaceRevealTarget: 0
        property bool workspacePulling: false
        property bool workspaceCommit: false
        property var priorWorkspaceFrames: ({})
        property real workspaceReflow: 1
        readonly property real workspaceTransfer: workspaceCommit ? workspaceLayout : 0
        property int lastWorkspaceIndex: -1
        property var movingWindow: null
        property var dropWorkspace: null
        property int insertionCandidate: -1
        property int insertionAfter: -1
        property int insertionTarget: -1
        property int pendingMoveWorkspace: -1
        property bool moveSettling: false
        property point movePointer
        property point moveStartPoint
        property real moveTravel: 1
        property point moveOffset
        property rect moveOrigin
        property rect moveRestingFrame
        property rect moveFrom
        property rect moveTarget
        property real moveProgress: 0

        function trackWorkspaceReveal(distance) {
            if (workspaceRecover.running || movingWindow)
                return;
            if (distance === null) {
                if (workspacePulling)
                    finishWorkspaceReveal(root.workspaceMode);
                return;
            }
            if ((distance < 0) !== root.workspaceMode)
                return;
            if (!workspacePulling) {
                workspacePulling = true;
                if (!root.workspaceMode)
                    Qt.callLater(centerWorkspaceStrip);
            }
            const start = root.workspaceMode ? 0.02 : 0.015;
            const progress = Math.min(1, Math.max(0, Math.abs(distance) - start)
                * height / Math.max(1, workspaceStripHeight));
            workspaceReveal = root.workspaceMode ? 1 - progress : progress;
        }

        function finishWorkspaceReveal(entering) {
            if (!taskMode || flightPhase || workspaceRecover.running)
                return;
            workspacePulling = false;
            workspaceRevealTarget = entering ? 1 : 0;
            workspaceCommit = entering !== root.workspaceMode;
            workspaceLayoutTarget = workspaceRevealTarget;
            if (workspaceCommit && !entering)
                changeWorkspaceMode(false);
            workspaceRecover.restart();
        }

        ParallelAnimation {
            id: workspaceRecover
            NumberAnimation {
                target: tabletPanel; property: "workspaceReveal"; to: tabletPanel.workspaceRevealTarget
                duration: 320; easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: tabletPanel; property: "workspaceLayout"; to: tabletPanel.workspaceLayoutTarget
                duration: 320; easing.type: Easing.OutCubic
            }
            onFinished: {
                if (tabletPanel.workspaceCommit && tabletPanel.workspaceRevealTarget === 1)
                    tabletPanel.changeWorkspaceMode(true);
                tabletPanel.workspaceCommit = false;
            }
        }

        ListModel {
            id: taskCards
            dynamicRoles: true
        }

        property var taskWindowOrder: []

        function taskCardIndex(window) {
            if (window) {
                for (let i = 0; i < taskCards.count; i++) {
                    if (taskCards.get(i).address === window.address)
                        return i;
                }
            }
            return -1;
        }

        function syncTaskCards() {
            const order = new Map(taskWindowOrder.map((address, index) => [address, index]));
            const windows = taskMode ? Array.from(root.overviewWindows).sort((a, b) =>
                (order.get(a.address) ?? Infinity) - (order.get(b.address) ?? Infinity)) : [];
            const addresses = new Set(windows.map(window => window.address));
            for (let i = taskCards.count - 1; i >= 0; i--) {
                if (!addresses.has(taskCards.get(i).address))
                    taskCards.remove(i);
            }
            for (let i = 0; i < windows.length; i++) {
                const window = windows[i];
                if (i < taskCards.count && taskCards.get(i).address === window.address)
                    continue;
                let existing = i;
                while (existing < taskCards.count && taskCards.get(existing).address !== window.address)
                    existing++;
                if (existing < taskCards.count)
                    taskCards.move(existing, i, 1);
                else
                    taskCards.insert(i, { address: window.address, modelData: window });
            }
        }

        function changeWorkspaceMode(enabled) {
            const frames = {};
            const activeId = root.monitor?.activeWorkspace?.id;
            for (let i = 0; activeId !== undefined && i < taskGrid.count; i++) {
                const card = taskGrid.itemAtIndex(i);
                if (card?.modelData?.workspace?.id === activeId)
                    frames[card.modelData.address] = card.previewItem.mapToItem(tabletPanel.contentItem,
                        0, 0, card.previewItem.width, card.previewItem.height);
            }
            priorWorkspaceFrames = frames;
            workspaceReflowMotion.stop();
            workspaceReflow = 0;
            root.workspaceMode = enabled;
            workspaceReflowMotion.start();
        }

        NumberAnimation {
            id: workspaceReflowMotion
            target: tabletPanel
            property: "workspaceReflow"
            from: 0; to: 1; duration: 310
            easing.type: Easing.OutCubic
            onFinished: tabletPanel.priorWorkspaceFrames = ({})
        }

        function workspacePreviewBounds(window) {
            const index = root.workspaces.findIndex(workspace => workspace.id === window?.workspace?.id);
            const tile = index < 0 ? null : workspaceStrip.itemAtIndex(index);
            const preview = tile?.dropPreview;
            if (!preview)
                return null;
            return preview.mapToItem(tabletPanel.contentItem, 0, 0, preview.width, preview.height);
        }

        function centerWorkspaceStrip() {
            const index = root.workspaces.findIndex(workspace => workspace.id === root.monitor?.activeWorkspace?.id);
            if (index >= 0 && workspaceStrip.visible)
                workspaceStrip.positionViewAtIndex(index, ListView.Contain);
            return index;
        }

        function beginWindowMove(window, preview, point) {
            if (!root.workspaceMode || movingWindow || flightPhase || workspaceInsertProcess.running)
                return;
            taskGrid.cancelFlick();
            workspaceStrip.cancelFlick();
            moveOrigin = preview.mapToItem(tabletPanel.contentItem, 0, 0, preview.width, preview.height);
            const restingWidth = moveOrigin.width / preview.scale;
            const restingHeight = moveOrigin.height / preview.scale;
            moveRestingFrame = Qt.rect(moveOrigin.x + (moveOrigin.width - restingWidth) / 2,
                moveOrigin.y + (moveOrigin.height - restingHeight) / 2, restingWidth, restingHeight);
            moveStartPoint = point;
            const stripTop = workspaceStrip.mapToItem(tabletPanel.contentItem, 0, 0).y;
            moveTravel = Math.max(48, stripTop - point.y);
            moveOffset = Qt.point(moveOrigin.x + moveOrigin.width / 2 - point.x,
                                  moveOrigin.y + moveOrigin.height / 2 - point.y);
            movePointer = point;
            movingWindow = window;
            updateDropWorkspace();
        }

        function trackWindowMove(point) {
            if (moveSettling)
                return;
            movePointer = point;
            updateDropWorkspace();
        }

        function workspacePointer() {
            return workspaceStrip.mapFromItem(tabletPanel.contentItem, movePointer.x, movePointer.y);
        }

        function workspaceTileAtPointer() {
            const point = workspacePointer();
            if (point.x < 0 || point.x >= workspaceStrip.width || point.y < 0 || point.y >= workspaceStrip.height)
                return null;
            const contentPoint = workspaceStrip.contentItem.mapFromItem(workspaceStrip, point.x, point.y);
            const index = workspaceStrip.indexAt(contentPoint.x, contentPoint.y);
            return index < 0 ? null : workspaceStrip.itemAtIndex(index);
        }

        function workspaceInsertionPlan(id, dragged) {
            const nodes = root.workspaces.filter(workspace => workspace.id >= id).sort((a, b) => b.id - a.id);
            if (!dragged || !nodes.length || nodes[nodes.length - 1].id !== id)
                return null;
            const allWorkspaces = Array.from(Hyprland.workspaces.values);
            const occupiedElsewhere = target => allWorkspaces.some(workspace => workspace.id === target
                && workspace.monitor?.id !== root.monitor?.id);
            if (occupiedElsewhere(id) || nodes.some(workspace => occupiedElsewhere(workspace.id + 1)))
                return null;
            const moves = [];
            for (const workspace of nodes) {
                for (const window of root.windows) {
                    if (window !== dragged && window.workspace?.id === workspace.id)
                        moves.push({ window: window.address, destination: workspace.id + 1 });
                }
            }
            moves.push({ window: dragged.address, destination: id });
            const active = root.monitor?.activeWorkspace?.id ?? -1;
            return { moves, focus: active >= id ? active + 1 : active };
        }

        function handleWorkspaceInsertion(id, dragged) {
            const plan = workspaceInsertionPlan(id, dragged);
            if (!plan || workspaceInsertProcess.running)
                return false;
            const actions = [`hl.dispatch(hl.dsp.focus({monitor=${HyprlandService.luaString(root.monitor.name)}}))`];
            for (const move of plan.moves) {
                const window = HyprlandService.luaString(HyprlandService.windowSelector(move.window));
                actions.push(`hl.dispatch(hl.dsp.window.move({workspace=${move.destination},window=${window},follow=false}))`);
            }
            if (plan.focus > 0 && plan.focus !== root.monitor.activeWorkspace?.id)
                actions.push(`hl.dispatch(hl.dsp.focus({workspace=${plan.focus}}))`);
            workspaceInsertProcess.command = ["hyprctl", "eval", actions.join("\n")];
            workspaceInsertProcess.running = true;
            return true;
        }

        function updateDropWorkspace() {
            const point = workspacePointer();
            const target = workspaceStrip.itemAtIndex(insertionAfter);
            if (target) {
                const candidate = target.mapFromItem(workspaceStrip, point.x, point.y);
                if (candidate.y >= 0 && candidate.y < target.height && candidate.x >= workspaceStrip.tileWidth
                    && candidate.x <= workspaceStrip.tileWidth * 2 + workspaceStrip.spacing) {
                    dropWorkspace = null;
                    return;
                }
            }
            if (insertionAfter >= 0)
                insertionCandidate = -1;
            insertionAfter = -1;
            insertionTarget = -1;

            const tile = workspaceTileAtPointer();
            const workspace = tile?.modelData ?? null;
            dropWorkspace = workspace?.id === movingWindow?.workspace?.id ? null : workspace;
            let gap = -1;
            if (point.y >= 0 && point.y < workspaceStrip.height && point.x >= 0 && point.x < workspaceStrip.width) {
                for (let i = 0; i + 1 < root.workspaces.length; i++) {
                    const left = workspaceStrip.itemAtIndex(i);
                    if (!left || left.modelData.id <= 0 || root.workspaces[i + 1].id <= left.modelData.id)
                        continue;
                    const local = left.mapFromItem(workspaceStrip, point.x, point.y);
                    if (Math.abs(local.x - workspaceStrip.tileWidth - workspaceStrip.spacing / 2) <= 9) {
                        gap = i;
                        dropWorkspace = null;
                        break;
                    }
                }
            }

            if (gap !== insertionCandidate) {
                insertionCandidate = gap;
                insertHold.stop();
                if (gap >= 0)
                    insertHold.start();
            }
        }

        function dropPreviewItem() {
            if (insertionAfter >= 0)
                return workspaceStrip.itemAtIndex(insertionAfter)?.insertPreview ?? null;
            const tile = workspaceTileAtPointer();
            return dropWorkspace && tile?.modelData === dropWorkspace ? tile.dropPreview : null;
        }

        function finishWindowMove(drop) {
            if (!movingWindow || moveSettling)
                return;
            insertHold.stop();
            const target = drop ? dropPreviewItem() : null;
            if (target) {
                const tile = insertionAfter >= 0 ? workspaceStrip.itemAtIndex(insertionAfter) : null;
                const remaining = tile ? workspaceStrip.tileWidth + workspaceStrip.spacing - tile.insertionSpace : 0;
                moveTarget = target.mapToItem(tabletPanel.contentItem, remaining, 0, target.width, target.height);
            } else {
                dropWorkspace = null;
                insertionAfter = -1;
                insertionTarget = -1;
                moveTarget = moveRestingFrame;
            }
            moveFrom = movePreview.item?.dragBounds ?? moveOrigin;
            moveProgress = 0;
            moveSettling = true;
            moveSettle.restart();
        }

        function clearWindowMove() {
            moveSettle.stop();
            moveHandoff.stop();
            insertHold.stop();
            movingWindow = null;
            dropWorkspace = null;
            insertionCandidate = -1;
            insertionAfter = -1;
            insertionTarget = -1;
            pendingMoveWorkspace = -1;
            moveSettling = false;
        }

        Timer {
            id: insertHold
            interval: 435
            onTriggered: {
                const left = tabletPanel.insertionCandidate;
                const right = root.workspaces[left + 1];
                if (left >= 0 && right && tabletPanel.workspaceInsertionPlan(right.id, tabletPanel.movingWindow)) {
                    tabletPanel.insertionAfter = left;
                    tabletPanel.insertionTarget = right.id;
                }
            }
        }

        Process {
            id: workspaceInsertProcess
            onExited: (code, status) => {
                if (code !== 0)
                    tabletPanel.clearWindowMove();
            }
        }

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
        readonly property bool flightReady: !!overviewPreview.item?.hasContent && taskWallpaper.status !== Image.Loading
        onFlightReadyChanged: startOpenMotion()
        readonly property real overviewOpacity: flightPhase === "drag" ? 0
            : flightPhase === "overview" ? settleFromOpacity + (1 - settleFromOpacity) * settleProgress
            : flightPhase ? settleFromOpacity * (1 - settleProgress) : 1

        function trackFlight(distance) {
            if (taskMode && !flightPhase) {
                trackWorkspaceReveal(distance);
                return;
            }
            if (distance === null) {
                if (flightPhase === "drag")
                    settleFlight("return");
                return;
            }
            if (distance < 0 || !root.available || root.editing || root.dragSource || root.minimizingWindow)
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
            minimizeHandoff.stop();
            minimizeCoverFade.stop();
            minimizeCoverOpacity = 1;
            root.overviewWindow = null;
            overviewCard = null;
            companionWindow = null;
            companionCard = null;
            flightPhase = "";
        }

        function containsOverviewPoint(item, point) {
            if (!item?.visible)
                return false;
            const local = item.mapFromItem(tabletPanel.contentItem, point.x, point.y);
            return local.x >= 0 && local.x < item.width && local.y >= 0 && local.y < item.height;
        }

        function dismissOnEmptyTap(point) {
            if (!taskMode || flightPhase || movingWindow || workspacePulling || workspaceRecover.running
                || workspaceReflowMotion.running || taskGrid.moving || enter.running || leave.running)
                return;
            if (containsOverviewPoint(overviewDock, point))
                return;
            if (containsOverviewPoint(workspaceStrip, point)) {
                const local = workspaceStrip.contentItem.mapFromItem(tabletPanel.contentItem, point.x, point.y);
                if (workspaceStrip.indexAt(local.x, local.y) >= 0)
                    return;
            }
            if (containsOverviewPoint(taskViewport, point)) {
                for (let i = 0; i < taskGrid.count; i++) {
                    if (taskGrid.itemAtIndex(i)?.containsCardPoint(point))
                        return;
                }
            }
            dismissAnimated();
        }

        TapHandler {
            parent: tabletPanel.contentItem
            enabled: tabletPanel.taskMode
            gesturePolicy: TapHandler.DragThreshold
            onTapped: point => tabletPanel.dismissOnEmptyTap(point.position)
        }

        function dismissAnimated() {
            if (leave.running || flightPhase)
                return;
            if (root.panel === "overview") {
                const window = root.surfaceWindow();
                const index = taskCardIndex(window);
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
                if (!root.available && root.panel)
                    root.dismissPanel();
            }
            function onOverviewWindowsChanged() {
                tabletPanel.syncTaskCards();
            }

            function onWorkspaceModeChanged() {
                workspaceMotion.stop();
                tabletPanel.workspaceOffset = 0;
                taskGrid.cancelFlick();
                Qt.callLater(() => {
                    taskGrid.positionViewAtBeginning();
                    tabletPanel.lastWorkspaceIndex = tabletPanel.centerWorkspaceStrip();
                });
            }

            function onPanelChanged() {
                tabletPanel.taskWindowOrder = tabletPanel.taskMode
                    ? root.rankOverviewWindows(root.windows).map(window => window.address) : [];
                tabletPanel.syncTaskCards();
                if (!tabletPanel.taskMode) {
                    tabletPanel.clearWindowMove();
                    workspaceRecover.stop();
                    tabletPanel.workspaceReveal = 0;
                    tabletPanel.workspaceLayout = 0;
                    tabletPanel.workspacePulling = false;
                    tabletPanel.workspaceCommit = false;
                }
                leave.stop();
                enter.stop();
                if (root.panel === "overview" && root.overviewWindow) {
                    panelContent.sheetOpacity = 1;
                    sheetOffset.x = 0;
                    sheetOffset.y = 0;
                    Qt.callLater(() => {
                        if (!root.overviewWindow || root.panel !== "overview")
                            return;
                        const index = tabletPanel.taskCardIndex(root.overviewWindow);
                        taskGrid.forceLayout();
                        if (index >= 0) {
                            taskGrid.positionViewAtIndex(index, GridView.Center);
                            taskGrid.forceLayout();
                            tabletPanel.overviewCard = taskGrid.itemAtIndex(index)?.previewItem ?? null;
                            const next = index + 1 < taskGrid.count ? index + 1 : index - 1;
                            if (next >= 0) {
                                const window = taskCards.get(next)?.modelData;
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
                    if (tabletPanel.taskMode)
                        Qt.callLater(() => taskGrid.positionViewAtBeginning());
                    if (root.panel === "launcher") {
                        Qt.callLater(() => {
                            if (root.panel === "launcher")
                                drawerSearch.forceActiveFocus();
                        });
                    }
                }
            }
        }

        Connections {
            target: root.monitor
            function onActiveWorkspaceChanged() {
                if (!root.workspaceMode)
                    return;
                const previous = tabletPanel.lastWorkspaceIndex;
                const next = tabletPanel.centerWorkspaceStrip();
                tabletPanel.lastWorkspaceIndex = next;
                taskGrid.cancelFlick();
                taskGrid.positionViewAtBeginning();
                if (previous >= 0 && next >= 0 && previous !== next) {
                    workspaceMotion.stop();
                    tabletPanel.workspaceOffset = Math.sign(next - previous) * Math.min(112, tabletPanel.width * 0.12);
                    workspaceMotion.start();
                }
            }
        }

        property real workspaceOffset: 0
        NumberAnimation {
            id: workspaceMotion
            target: tabletPanel
            property: "workspaceOffset"
            to: 0
            duration: 290
            easing.type: Easing.OutCubic
        }

        Timer {
            interval: 22
            repeat: true
            running: !!tabletPanel.movingWindow && !tabletPanel.moveSettling
                && workspaceStrip.contentWidth > workspaceStrip.width
            onTriggered: {
                const p = workspaceStrip.mapFromItem(tabletPanel.contentItem, tabletPanel.movePointer.x, tabletPanel.movePointer.y);
                if (p.y < 0 || p.y > workspaceStrip.height || p.x < 0 || p.x > workspaceStrip.width)
                    return;
                const edge = 38;
                const step = p.x < edge ? -9 : p.x > workspaceStrip.width - edge ? 9 : 0;
                if (step) {
                    workspaceStrip.contentX = Math.max(workspaceStrip.originX,
                        Math.min(workspaceStrip.originX + workspaceStrip.contentWidth - workspaceStrip.width, workspaceStrip.contentX + step));
                    tabletPanel.updateDropWorkspace();
                }
            }
        }

        Item {
            anchors.fill: parent
            visible: tabletPanel.taskMode
            // The captured preview and opaque wallpaper take over in the same frame.
            opacity: tabletPanel.flightPhase === "drag" || tabletPanel.flightPhase === "overview"
                ? (tabletPanel.flightReady ? 1 : 0)
                : tabletPanel.flightPhase === "open" ? 1
                : tabletPanel.flightPhase === "minimize" ? tabletPanel.minimizeCoverOpacity
                : tabletPanel.flightPhase ? tabletPanel.backdropBlur
                : root.panel === "overview" ? panelContent.sheetOpacity : 1

            Rectangle {
                anchors.fill: parent
                visible: tabletPanel.flightPhase === "open"
                color: Theme.surface
            }

            Image {
                id: taskWallpaper
                anchors.fill: parent
                visible: false
                source: root.wallpaper ? Paths.toFileUrl(root.wallpaper) : ""
                sourceSize.width: 1000
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
            }

            MultiEffect {
                anchors.fill: parent
                source: taskWallpaper
                blurEnabled: true
                blur: 0.52 + 0.12 * tabletPanel.backdropBlur
                blurMax: 42
                autoPaddingEnabled: false
                visible: taskWallpaper.status === Image.Ready
            }

            Rectangle {
                anchors.fill: parent
                color: taskWallpaper.status === Image.Ready ? "#24ffffff" : Theme.surface
                visible: taskWallpaper.status !== Image.Loading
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
                    target: sheetOffset; property: "y"; to: root.panel === "overview" ? 0 : 14; duration: 145
                    easing.type: Easing.InQuad
                }
                onFinished: root.dismissPanel()
            }

            ColumnLayout {
                id: launcher
                readonly property int iconsPerRow: Math.max(3, Math.min(6, Math.floor(width / 98)))
                visible: root.panel === "launcher"
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: Math.min(panelContent.width, 690)
                Layout.fillHeight: true
                spacing: 8

                TextField {
                    id: drawerSearch
                    Layout.fillWidth: true
                    Layout.preferredHeight: 56
                    text: root.query
                    placeholderText: qsTr("Search apps")
                    Accessible.name: placeholderText
                    color: Theme.surfaceText
                    placeholderTextColor: Theme.surfaceVariantText
                    leftPadding: 52
                    rightPadding: 22
                    onTextEdited: root.query = text
                    onAccepted: {
                        if (root.query.trim() && root.libraryApps.length) {
                            root.dismissPanel();
                            root.launch(root.libraryApps[0]);
                        }
                    }
                    Keys.onEscapePressed: tabletPanel.dismissAnimated()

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
                        visible: !root.query.trim() && root.recentApps.length > start
                        Layout.alignment: Qt.AlignHCenter
                        spacing: 7

                        Repeater {
                            model: recentRow.visible
                                ? root.recentApps.slice(recentRow.start, recentRow.start + launcher.iconsPerRow) : []

                            TabletAppTile {
                                required property var modelData
                                Layout.preferredWidth: Math.floor(launcher.width / launcher.iconsPerRow) - 7
                                Layout.preferredHeight: 96
                                app: modelData
                                onClicked: {
                                    root.dismissPanel();
                                    root.launch(modelData);
                                }
                            }
                        }
                    }
                }

                Item {
                    visible: !root.query.trim()
                    Layout.fillHeight: true
                }

                ListView {
                    id: searchResults
                    visible: !!root.query.trim()
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 4
                    model: visible ? root.libraryApps : []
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
                            root.dismissPanel();
                            root.launch(modelData);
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

            Item {
                id: taskViewport
                readonly property real sideInset: Math.max(0, (tabletPanel.width - panelContent.width) / 2)
                visible: tabletPanel.taskMode
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: -sideInset
                Layout.rightMargin: -sideInset
                transform: Translate { x: -sheetOffset.x }
                clip: !tabletPanel.workspaceCommit

                GridView {
                    id: taskGrid

                    readonly property bool portrait: tabletPanel.height > tabletPanel.width
                    readonly property int rows: portrait && tabletPanel.height >= 880 ? 3 : 2
                    readonly property real screenAspect: Math.max(1, tabletPanel.width) / Math.max(1, tabletPanel.height)
                    readonly property real cardInset: portrait ? 7 : 10
                    readonly property real normalViewportHeight: Math.max(1,
                        panelContent.height - overviewDock.implicitHeight - panelContent.spacing)
                    readonly property real normalCellHeight: Math.max(1, Math.floor(normalViewportHeight / rows))
                    readonly property real normalPreviewHeight: Math.max(1, normalCellHeight - 2 * cardInset - 30)
                    readonly property real previewHeight: root.workspaceMode ? workspaceStrip.desktopHeight : normalPreviewHeight
                    readonly property real previewWidth: previewHeight * screenAspect
                    // Scale the existing grid instead of changing cell sizes during the pull.
                    readonly property real workspaceScale: {
                        if (root.workspaceMode || tabletPanel.workspaceReveal <= 0)
                            return 1;
                        const progress = Math.min(1, tabletPanel.workspaceReveal * 2.4);
                        const target = 0.96 * workspaceStrip.desktopHeight / normalPreviewHeight;
                        const fittingScale = (taskViewport.height - 10 * progress) / normalViewportHeight;
                        return Math.max(0.1, Math.min(1 + (target - 1) * progress, fittingScale));
                    }
                    readonly property real transitionProgress: tabletPanel.flightPhase === "overview" ? 1 - tabletPanel.overviewOpacity
                        : tabletPanel.flightPhase ? 0
                        : Math.min(1, Math.abs(sheetOffset.x) / Math.max(1, tabletPanel.width * 0.22))
                    readonly property real transitionGap: 72 * transitionProgress

                    anchors { top: parent.top; left: parent.left; right: parent.right }
                    height: root.workspaceMode ? taskViewport.height : normalViewportHeight
                    transform: Scale {
                        origin.x: taskGrid.width - taskViewport.sideInset
                        origin.y: 0
                        xScale: taskGrid.workspaceScale
                        yScale: taskGrid.workspaceScale
                    }
                    leftMargin: root.workspaceMode ? 0 : taskViewport.sideInset
                    rightMargin: root.workspaceMode ? 0 : taskViewport.sideInset
                    flow: root.workspaceMode ? GridView.FlowLeftToRight : GridView.FlowTopToBottom
                    cellWidth: previewWidth + 2 * cardInset
                    cellHeight: previewHeight + 2 * cardInset + 30
                    model: taskCards
                    layoutDirection: Qt.RightToLeft
                    verticalLayoutDirection: GridView.BottomToTop
                    removeDisplaced: Transition {
                        enabled: tabletPanel.taskMode && !tabletPanel.workspaceCommit && !workspaceRecover.running
                            && !workspaceReflowMotion.running
                        NumberAnimation { properties: "x,y"; duration: 285; easing.type: Easing.OutCubic }
                    }
                    interactive: !tabletPanel.movingWindow && !tabletPanel.workspacePulling && !workspaceRecover.running
                    boundsBehavior: Flickable.DragAndOvershootBounds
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

                    delegate: Item {
                        id: card
                        readonly property alias previewItem: preview
                        required property var modelData
                        property real displacement: 0
                        property bool closing: false
                        readonly property real previewWidth: root.windowPreviewWidth(modelData, preview.captureSize,
                            taskGrid.previewWidth, taskGrid.previewHeight)
                        width: taskGrid.cellWidth
                        height: taskGrid.cellHeight
                        z: closeSwipe.active || closing ? 2 : 1

                        function previewFrame() {
                            return card.mapToItem(tabletPanel.contentItem, (width - previewWidth) / 2, taskGrid.cardInset + 30,
                                previewWidth, taskGrid.previewHeight);
                        }

                        function containsCardPoint(point) {
                            return tabletPanel.containsOverviewPoint(appLabel, point)
                                || tabletPanel.containsOverviewPoint(preview, point);
                        }

                        function open() {
                            if (!closing && modelData)
                                tabletPanel.openCard(modelData, preview);
                        }

                        function close() {
                            if (root.workspaceMode || closing || !modelData)
                                return;
                            taskGrid.cancelFlick();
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
                            anchors.margins: taskGrid.cardInset
                            readonly property real removalProgress: Math.min(1, -card.displacement / Math.max(1, card.height))
                            readonly property bool inFlight: !!tabletPanel.flightPhase
                                && (card.modelData === root.overviewWindow || card.modelData === tabletPanel.companionWindow)
                            readonly property real edgeScale: inFlight ? 1
                                : Math.max(0.75, 1 - 2 * taskGrid.transitionGap / Math.max(1, taskGrid.width))
                            readonly property real cardCenter: card.x - taskGrid.contentX + card.width / 2
                            readonly property rect frame: {
                                // Position depends on both the layout and the scrolling viewport.
                                const layout = taskGrid.contentX + taskGrid.contentY + taskGrid.y
                                    + taskGrid.workspaceScale + card.x + card.y;
                                return card.previewFrame();
                            }
                            readonly property real transfer: card.modelData?.workspace?.id !== root.monitor?.activeWorkspace?.id
                                ? tabletPanel.workspaceTransfer : 0
                            readonly property var transferFrame: {
                                const stripGeometry = tabletPanel.workspaceReveal + tabletPanel.workspaceLayout + workspaceStrip.contentX;
                                return transfer > 0 ? tabletPanel.workspacePreviewBounds(card.modelData) : null;
                            }
                            readonly property var previousFrame: tabletPanel.priorWorkspaceFrames[card.modelData?.address]
                            readonly property var arrivalFrame: transferFrame ?? previousFrame
                            readonly property real arrival: transferFrame ? transfer : previousFrame ? 1 - tabletPanel.workspaceReflow : 0
                            readonly property real arrivalScale: arrivalFrame
                                ? Math.min(arrivalFrame.width / Math.max(1, frame.width), arrivalFrame.height / Math.max(1, frame.height)) : 1

                            scale: (1 - 0.28 * removalProgress) * edgeScale * (1 + (arrivalScale - 1) * arrival)
                            transform: Translate {
                                x: (cardSurface.inFlight ? 0
                                    : (taskGrid.width / 2 - cardSurface.cardCenter) * (1 - cardSurface.edgeScale)
                                        + (root.workspaceMode ? tabletPanel.workspaceOffset
                                            : tabletPanel.flightPhase ? -taskGrid.width * 0.22 * taskGrid.transitionProgress : sheetOffset.x))
                                    + (cardSurface.arrivalFrame ? cardSurface.arrival * (cardSurface.arrivalFrame.x
                                        + cardSurface.arrivalFrame.width / 2 - cardSurface.frame.x - cardSurface.frame.width / 2)
                                        / taskGrid.workspaceScale : 0)
                                y: card.displacement + (cardSurface.arrivalFrame ? cardSurface.arrival * (cardSurface.arrivalFrame.y
                                    + cardSurface.arrivalFrame.height / 2 - cardSurface.frame.y - cardSurface.frame.height / 2)
                                    / taskGrid.workspaceScale : 0)
                            }
                            opacity: (1 - 0.85 * removalProgress) * (1 - transfer)

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: 2

                                RowLayout {
                                    id: appLabel
                                    Layout.fillWidth: true
                                    Layout.minimumHeight: 28
                                    Layout.preferredHeight: 28
                                    Layout.maximumHeight: 28
                                    spacing: 8

                                    Image {
                                        Layout.preferredHeight: 22
                                        Layout.preferredWidth: sourceSize.height > 0
                                            ? 22 * sourceSize.width / sourceSize.height : 22
                                        fillMode: Image.PreserveAspectFit
                                        source: root.windowIcon(card.modelData)
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.windowName(card.modelData)
                                        elide: Text.ElideRight
                                        color: "#ffffff"
                                        style: Text.Outline
                                        styleColor: "#88000000"
                                        font.pixelSize: 16
                                        font.weight: Font.DemiBold
                                    }
                                }

                                WindowThumbnail {
                                    id: preview
                                    window: card.modelData
                                    crop: true
                                    opacity: (root.overviewWindow === card.modelData && tabletPanel.flightReady)
                                        || (tabletPanel.companionWindow === card.modelData && overviewPreview.item?.companionReady)
                                        || (tabletPanel.movingWindow === card.modelData && movePreview.item?.hasContent) ? 0 : 1
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.preferredWidth: card.previewWidth
                                    Layout.preferredHeight: taskGrid.previewHeight
                                    Layout.maximumHeight: taskGrid.previewHeight
                                    radius: root.previewRadius
                                    color: "transparent"
                                    scale: root.workspaceMode && moveArea.pressed
                                        && (!tabletPanel.movingWindow || tabletPanel.movingWindow === card.modelData) ? 1.075 : 1
                                    Behavior on scale {
                                        NumberAnimation { duration: 145; easing.type: Easing.OutCubic }
                                    }

                                    TapHandler {
                                        enabled: !root.workspaceMode
                                        onTapped: card.open()
                                    }

                                    MouseArea {
                                        id: moveArea
                                        anchors.fill: parent
                                        enabled: root.workspaceMode
                                        pressAndHoldInterval: 230
                                        preventStealing: tabletPanel.movingWindow === card.modelData
                                        onPressAndHold: mouse => tabletPanel.beginWindowMove(card.modelData, preview,
                                            mapToItem(tabletPanel.contentItem, mouse.x, mouse.y))
                                        onPositionChanged: mouse => {
                                            if (tabletPanel.movingWindow === card.modelData)
                                                tabletPanel.trackWindowMove(mapToItem(tabletPanel.contentItem, mouse.x, mouse.y));
                                        }
                                        onReleased: mouse => {
                                            if (tabletPanel.movingWindow === card.modelData) {
                                                tabletPanel.trackWindowMove(mapToItem(tabletPanel.contentItem, mouse.x, mouse.y));
                                                tabletPanel.finishWindowMove(true);
                                            }
                                        }
                                        onCanceled: {
                                            if (tabletPanel.movingWindow === card.modelData)
                                                tabletPanel.finishWindowMove(false);
                                        }
                                        onClicked: {
                                            if (!tabletPanel.movingWindow)
                                                card.open();
                                        }
                                    }

                                    DragHandler {
                                        id: closeSwipe
                                        enabled: !root.workspaceMode && !card.closing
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
                        visible: taskGrid.count === 0
                        text: qsTr("No open apps")
                        color: "#ffffff"
                        style: Text.Outline
                        styleColor: "#88000000"
                        font.pixelSize: 18
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                // Reserve the visible part of the incoming strip before the mode switch.
                Layout.preferredHeight: Math.max(overviewDock.implicitHeight,
                    tabletPanel.workspaceStripHeight * tabletPanel.workspaceLayout,
                    panelContent.y + panelContent.height - workspaceStrip.y)
                Layout.leftMargin: -(tabletPanel.width - panelContent.width) / 2
                Layout.rightMargin: -(tabletPanel.width - panelContent.width) / 2
                visible: taskGrid.visible

                TabletDock {
                    id: overviewDock
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    opacity: Math.pow(Math.max(0, 1 - 2.8 * tabletPanel.workspaceReveal), 2)
                    visible: opacity > 0
                    enabled: !root.workspaceMode
                    availableWidth: panelContent.width
                    entries: root.dockApps
                }
            }
        }
        Item {
            anchors.fill: parent
            clip: true
            visible: tabletPanel.taskMode
            opacity: panelContent.opacity

            ListView {
                id: workspaceStrip
                anchors { left: parent.left; right: parent.right; leftMargin: 16; rightMargin: 16 }
                y: parent.height - (height + 44) * tabletPanel.workspaceReveal
                height: desktopHeight + labelHeight + 3
                readonly property real labelHeight: 22
                readonly property real desktopHeight: Math.max(1, Math.min(tabletPanel.workspaceStripHeight - 18 - labelHeight - 3,
                    width / taskGrid.screenAspect, taskGrid.normalPreviewHeight * 0.96))
                readonly property real tileWidth: desktopHeight * taskGrid.screenAspect
                orientation: ListView.Horizontal
                spacing: 12
                clip: true
                interactive: !tabletPanel.movingWindow && !tabletPanel.workspacePulling && !workspaceRecover.running
                boundsBehavior: Flickable.DragAndOvershootBounds
                flickDeceleration: 1150
                model: tabletPanel.taskMode ? [...root.workspaces, null] : []

                delegate: Item {
                    id: workspaceTile
                    required property var modelData
                    required property int index
                    readonly property bool selected: modelData?.id === root.monitor?.activeWorkspace?.id
                    readonly property bool hovering: !!modelData && tabletPanel.dropWorkspace === modelData
                    readonly property alias dropPreview: desktopPreview
                    readonly property alias insertPreview: insertedDesktop
                    property real insertionSpace: tabletPanel.insertionAfter === index
                        ? workspaceStrip.tileWidth + workspaceStrip.spacing : 0
                    width: workspaceStrip.tileWidth + insertionSpace
                    height: workspaceStrip.height

                    Behavior on insertionSpace {
                        NumberAnimation { duration: 275; easing.type: Easing.OutCubic }
                    }

                    ColumnLayout {
                        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                        width: workspaceStrip.tileWidth
                        spacing: 3

                        ClippingRectangle {
                            id: desktopPreview
                            Layout.fillWidth: true
                            Layout.preferredHeight: workspaceStrip.desktopHeight
                            Layout.maximumHeight: workspaceStrip.desktopHeight
                            radius: 13
                            scale: workspaceTile.hovering ? 1.075 : 1
                            color: Theme.withAlpha(Theme.surfaceContainerHigh, 0.9)
                            border.width: workspaceTile.hovering ? 2 : workspaceTile.selected ? 1 : 0
                            border.color: workspaceTile.hovering ? Theme.primary : Theme.outline
                            Behavior on scale {
                                NumberAnimation { duration: 210; easing.type: Easing.OutBack; easing.overshoot: 0.8 }
                            }

                            GridLayout {
                                id: workspaceContents
                                readonly property var contents: workspaceTile.modelData
                                    ? root.windows.filter(window => window.workspace?.id === workspaceTile.modelData.id).slice(0, 4)
                                    : []
                                anchors.fill: parent
                                anchors.margins: 6
                                columns: contents.length > 1 ? 2 : 1
                                rowSpacing: 3
                                columnSpacing: 3

                                Repeater {
                                    model: workspaceContents.contents
                                    WindowThumbnail {
                                        required property var modelData
                                        window: modelData
                                        crop: true
                                        color: "transparent"
                                        radius: 5
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        Layout.preferredWidth: 1
                                        Layout.preferredHeight: 1
                                    }
                                }
                            }

                            TabletGlyph {
                                anchors.centerIn: parent
                                visible: !workspaceTile.modelData
                                glyph: "add"
                                color: Theme.surfaceText
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: workspaceTile.modelData ? workspaceTile.modelData.name : qsTr("New workspace")
                            Layout.preferredHeight: workspaceStrip.labelHeight
                            Layout.maximumHeight: workspaceStrip.labelHeight
                            verticalAlignment: Text.AlignVCenter
                            color: Theme.surfaceText
                            elide: Text.ElideRight
                            font.pixelSize: 13
                        }
                    }

                    Item {
                        anchors { left: parent.left; leftMargin: workspaceStrip.tileWidth; top: parent.top; bottom: parent.bottom }
                        width: workspaceTile.insertionSpace
                        clip: true
                        visible: width > 0

                        ColumnLayout {
                            anchors { right: parent.right; top: parent.top; bottom: parent.bottom }
                            width: workspaceStrip.tileWidth
                            spacing: 3

                            Rectangle {
                                id: insertedDesktop
                                Layout.fillWidth: true
                                Layout.preferredHeight: workspaceStrip.desktopHeight
                                Layout.maximumHeight: workspaceStrip.desktopHeight
                                radius: 13
                                color: Theme.withAlpha(Theme.surfaceContainerHigh, 0.75)
                                border { width: 2; color: Theme.primary }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: String(tabletPanel.insertionTarget)
                                Layout.preferredHeight: workspaceStrip.labelHeight
                                Layout.maximumHeight: workspaceStrip.labelHeight
                                verticalAlignment: Text.AlignVCenter
                                horizontalAlignment: Text.AlignHCenter
                                color: Theme.surfaceText
                                font.pixelSize: 13
                            }
                        }
                    }

                    TapHandler {
                        enabled: root.workspaceMode && !tabletPanel.movingWindow
                            && !tabletPanel.workspacePulling && !workspaceRecover.running
                        onTapped: {
                            if (workspaceTile.selected && workspaceTile.modelData)
                                tabletPanel.dismissAnimated();
                            else if (workspaceTile.modelData)
                                root.switchWorkspace(root.workspaceSelector(workspaceTile.modelData));
                            else
                                root.newWorkspace();
                        }
                    }
                }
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
                    const front = bounds;
                    const gap = Math.min(32, Math.max(18, tabletPanel.width * 0.02));
                    return Qt.rect(front.x - gap - front.width, front.y, front.width, front.height);
                }
                readonly property real companionOpacity: {
                    if (tabletPanel.flightPhase === "drag")
                        return 1;
                    const target = tabletPanel.flightPhase === "overview" && tabletPanel.companionCard ? 1 : 0;
                    return tabletPanel.companionStartOpacity + (target - tabletPanel.companionStartOpacity)
                        * tabletPanel.settleProgress;
                }

                Loader {
                    id: companionPreview
                    active: !!tabletPanel.companionWindow
                    sourceComponent: WindowThumbnail {
                        window: tabletPanel.companionWindow
                        color: "transparent"
                        property real captureOpacity: tabletPanel.flightReady && hasContent ? 1 : 0
                        opacity: Math.max(0.001, captureOpacity * flight.companionOpacity)
                        Behavior on captureOpacity {
                            NumberAnimation { duration: 100; easing.type: Easing.OutCubic }
                        }
                        x: flight.companionBounds.x
                        y: flight.companionBounds.y
                        width: flight.companionBounds.width
                        height: flight.companionBounds.height
                        radius: root.windowRadius + (root.previewRadius - root.windowRadius)
                            * (tabletPanel.dragProgress + (1 - tabletPanel.dragProgress) * tabletPanel.settleProgress)
                    }
                }

                WindowThumbnail {
                    id: flightThumbnail
                    window: root.overviewWindow
                    color: "transparent"
                    crop: true
                    opacity: !tabletPanel.flightReady ? 0.001
                        : tabletPanel.flightPhase === "minimize" ? 1 - Math.pow(tabletPanel.settleProgress, 5)
                        : 1
                    x: flight.bounds.x
                    y: flight.bounds.y
                    width: flight.bounds.width
                    height: flight.bounds.height
                    radius: root.windowRadius + (root.previewRadius - root.windowRadius) * (tabletPanel.flightPhase === "drag" ? tabletPanel.dragProgress
                        : tabletPanel.flightPhase === "open" ? 1 - tabletPanel.settleProgress
                        : tabletPanel.dragProgress + ((tabletPanel.flightPhase === "overview" ? 1 : 0)
                            - tabletPanel.dragProgress) * tabletPanel.settleProgress)
                }
            }
        }

        Loader {
            id: movePreview
            active: !!tabletPanel.movingWindow
            z: 10

            sourceComponent: WindowThumbnail {
                id: movingPreview
                window: tabletPanel.movingWindow
                crop: true
                color: "transparent"
                readonly property real dragCenterX: tabletPanel.movePointer.x + tabletPanel.moveOffset.x
                readonly property real dragCenterY: tabletPanel.movePointer.y + tabletPanel.moveOffset.y
                readonly property real dragDistance: Math.hypot(tabletPanel.movePointer.x - tabletPanel.moveStartPoint.x,
                    tabletPanel.movePointer.y - tabletPanel.moveStartPoint.y)
                readonly property real dragProgress: tabletPanel.dropWorkspace || tabletPanel.insertionAfter >= 0 ? 1
                    : Math.min(1, dragDistance / tabletPanel.moveTravel)
                readonly property real destinationScale: 0.75 * Math.min(1,
                    workspaceStrip.desktopHeight / Math.max(1, tabletPanel.moveOrigin.height),
                    workspaceStrip.tileWidth / Math.max(1, tabletPanel.moveOrigin.width))
                property real dragScale: 1 + (destinationScale - 1) * dragProgress
                readonly property real dragWidth: tabletPanel.moveOrigin.width * dragScale
                readonly property real dragHeight: tabletPanel.moveOrigin.height * dragScale
                property real followX: dragCenterX
                property real followY: dragCenterY
                readonly property rect dragBounds: Qt.rect(followX - dragWidth / 2, followY - dragHeight / 2,
                    dragWidth, dragHeight)
                readonly property rect bounds: tabletPanel.moveSettling
                    ? tabletPanel.mixRect(tabletPanel.moveFrom, tabletPanel.moveTarget, tabletPanel.moveProgress)
                    : dragBounds

                Behavior on followX {
                    NumberAnimation { duration: 72; easing.type: Easing.OutCubic }
                }
                Behavior on followY {
                    NumberAnimation { duration: 72; easing.type: Easing.OutCubic }
                }
                Behavior on dragScale {
                    NumberAnimation { duration: 100; easing.type: Easing.OutCubic }
                }

                x: bounds.x
                y: bounds.y
                width: bounds.width
                height: bounds.height
                radius: root.previewRadius
                opacity: !hasContent ? 0.001
                    : tabletPanel.moveSettling && (tabletPanel.dropWorkspace || tabletPanel.insertionAfter >= 0)
                        ? 1 - Math.pow(tabletPanel.moveProgress, 3) : 1
            }
        }

        NumberAnimation {
            id: moveSettle
            target: tabletPanel
            property: "moveProgress"
            from: 0; to: 1; duration: 265
            easing.type: Easing.OutCubic
            onFinished: {
                const window = tabletPanel.movingWindow;
                const destination = root.workspaceSelector(tabletPanel.dropWorkspace);
                if (window && tabletPanel.insertionTarget > 0) {
                    tabletPanel.pendingMoveWorkspace = tabletPanel.insertionTarget;
                    moveHandoff.restart();
                    if (!tabletPanel.handleWorkspaceInsertion(tabletPanel.insertionTarget, window))
                        tabletPanel.clearWindowMove();
                } else if (window && destination !== null) {
                    tabletPanel.pendingMoveWorkspace = tabletPanel.dropWorkspace.id;
                    moveHandoff.restart();
                    HyprlandService.moveToWorkspace(destination, window.address, false);
                } else {
                    tabletPanel.clearWindowMove();
                }
            }
        }

        Timer {
            id: moveHandoff
            interval: 450
            onTriggered: tabletPanel.clearWindowMove()
        }

        Connections {
            target: tabletPanel.movingWindow
            function onWorkspaceChanged() {
                if (moveHandoff.running && tabletPanel.movingWindow?.workspace?.id === tabletPanel.pendingMoveWorkspace)
                    tabletPanel.clearWindowMove();
            }
        }

        Timer {
            id: openDeadline
            interval: 200
            onTriggered: root.dismissPanel()
        }

        Timer {
            id: minimizeHandoff
            interval: 350
            onTriggered: minimizeCoverFade.start()
        }

        NumberAnimation {
            id: minimizeCoverFade
            target: tabletPanel
            property: "minimizeCoverOpacity"
            from: 1; to: 0; duration: 135
            easing.type: Easing.OutCubic
            onFinished: root.dismissPanel()
        }

        Connections {
            target: root.overviewWindow
            function onWorkspaceChanged() {
                if (minimizeHandoff.running && root.overviewWindow && root.isHidden(root.overviewWindow)) {
                    minimizeHandoff.interval = 34;
                    minimizeHandoff.restart();
                }
            }
        }

        NumberAnimation {
            id: overviewMotion
            target: tabletPanel
            property: "settleProgress"
            from: 0
            to: 1
            duration: tabletPanel.flightPhase === "overview" || tabletPanel.flightPhase === "open" ? 355 : 240
            easing.type: Easing.BezierSpline
            easing.bezierCurve: [0.22, 0.42, 0.26, 1, 1, 1]
            onFinished: {
                const phase = tabletPanel.flightPhase;
                if (phase === "minimize" && root.overviewWindow) {
                    minimizeHandoff.interval = 350;
                    minimizeHandoff.start();
                    root.hideWindow(root.overviewWindow);
                } else if (phase === "overview") {
                    tabletPanel.clearFlight();
                } else {
                    root.dismissPanel();
                }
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
        readonly property var savedPreview: root.windowPreviewCache[window?.address] ?? null
        readonly property bool offWorkspace: window?.workspace?.id !== window?.monitor?.activeWorkspace?.id
        readonly property bool showSaved: savedImage.status === Image.Ready && (!capture.hasContent || offWorkspace)
        readonly property bool hasContent: capture.hasContent || showSaved
        readonly property size captureSize: showSaved ? savedPreview.size : capture.sourceSize
        property bool crop: false
        color: Theme.surfaceContainerHigh
        radius: 10

        ScreencopyView {
            id: capture
            anchors.centerIn: parent
            readonly property real cropScale: thumbnail.crop && sourceSize.width > 0 && sourceSize.height > 0
                ? Math.max(thumbnail.width / sourceSize.width, thumbnail.height / sourceSize.height) : 0
            width: cropScale ? sourceSize.width * cropScale : thumbnail.width
            height: cropScale ? sourceSize.height * cropScale : thumbnail.height
            opacity: thumbnail.showSaved ? 0.001 : 1
            captureSource: thumbnail.offWorkspace && thumbnail.showSaved ? null : thumbnail.window?.wayland ?? null
            live: true

            onHasContentChanged: {
                if (hasContent && thumbnail.crop)
                    root.rememberWindowPreview(thumbnail.window, capture, false);
            }
        }

        Image {
            id: savedImage
            anchors.fill: parent
            fillMode: thumbnail.crop ? Image.PreserveAspectCrop : Image.PreserveAspectFit
            source: thumbnail.savedPreview?.image?.url ?? ""
            visible: thumbnail.showSaved
        }

        Image {
            anchors.centerIn: parent
            width: Math.min(64, parent.width / 3)
            height: width
            fillMode: Image.PreserveAspectFit
            source: visible ? root.windowIcon(thumbnail.window) : ""
            visible: !thumbnail.hasContent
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
