pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Common
import qs.Modules.Plugins
import qs.Services

Item {
    id: root

    property string pluginId
    property var pluginService
    property var pluginData: ({})
    readonly property bool showAppGrid: pluginData?.showAppGrid
        ?? pluginService?.loadPluginData(pluginId, "showAppGrid", true) ?? true
    readonly property string tabletHomeMode: pluginData?.tabletHomeMode
        ?? pluginService?.loadPluginData(pluginId, "tabletHomeMode",
            pluginService?.loadPluginData(pluginId, "alwaysShowTabletHome", false) ? "tablet-bar" : "tablet-only")
        ?? "tablet-only"
    readonly property bool useDesktopBar: tabletHomeMode === "desktop-bar"
    readonly property bool autoHideNavigation: pluginData?.autoHideNavigation
        ?? pluginService?.loadPluginData(pluginId, "autoHideNavigation", true) ?? true
    property bool navigationVisible: true
    property bool editing: false
    property bool gridOptionsOpen: false
    property bool library: false
    property string panel: ""
    property bool workspaceMode: false
    property var hiddenOrigins: ({})
    property var chromeSnapshot: null
    property bool chromeReady: false
    readonly property bool hideDesktopChrome: tabletScreen !== null && tabletHomeEnabled
    readonly property bool hideDesktopBars: hideDesktopChrome && !useDesktopBar
    onHideDesktopChromeChanged: syncDesktopChrome()
    onHideDesktopBarsChanged: syncDesktopChrome()
    property int selected: -1
    property string selectedPin: ""
    property string query: ""
    property string dragSource: ""
    property string dragId: ""
    property int dragIndex: -1
    property int dragHomeTarget: -1
    property int dragDockTarget: -1
    property point dragPosition: Qt.point(0, 0)
    property var appGrid: null
    readonly property var homeGrid: appGrid?.activeGrid ?? null
    property int homePage: 0
    property var previousDragSlots: []
    property var minimizingWindow: null
    property var minimizeImage: null
    property rect minimizeStart
    property point minimizeTarget
    property bool minimizeAnimating: false
    property var restoringWindow: null
    property rect restoreIcon
    property rect restoreEnd
    property var overviewWindow: null
    readonly property real homeEntranceScale: 1.06
    property real unlockHomeScale: homeEntranceScale
    property bool usingDuxLockFallback: false

    property int gridColumns: boundedGridCount(pluginService?.loadPluginData(pluginId, "gridColumns", 6), 2, 10, 6)
    property int gridRows: boundedGridCount(pluginService?.loadPluginData(pluginId, "gridRows", 2), 1, 6, 2)
    readonly property int pageSize: gridColumns * gridRows
    readonly property int dockLimit: 6
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR")
    readonly property string session: Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")
    readonly property var tabletScreen: Quickshell.screens.find(screen => screen.name === "eDP-1") ?? null
    readonly property bool tabletMode: modeFile.loaded && modeFile.text().trim() === "1"
    readonly property bool tabletHomeEnabled: tabletMode || tabletHomeMode === "tablet-bar" || useDesktopBar
    onTabletScreenChanged: Qt.callLater(ensureDesktopWidgets)
    onTabletHomeEnabledChanged: {
        Qt.callLater(ensureDesktopWidgets);
        if (!tabletHomeEnabled && (editing || dragSource !== ""))
            finishEditing();
    }
    readonly property bool sessionLocked: IdleService.isShellLocked || SessionService.locked
                                          || SessionService.lockedHint || tabletLock.locked
    readonly property bool available: tabletScreen !== null && !sessionLocked
    onSessionLockedChanged: {
        if (sessionLocked) {
            unlockHomeMotion.stop();
            unlockHomeScale = homeEntranceScale;
        }
    }

    Timer {
        // Give the home surface a frame at its initial scale.
        interval: 32
        running: root.available && root.tabletHomeEnabled
            && root.unlockHomeScale === root.homeEntranceScale && !unlockHomeMotion.running
        onTriggered: unlockHomeMotion.settle(root.homeEntranceScale, 1)
    }

    TabletMotion {
        id: unlockHomeMotion
        target: root
        property: "unlockHomeScale"
    }

    Binding {
        // Dux uses this hook for its shortcut, idle timer, and logind lock requests.
        target: SettingsData
        property: "customPowerActionLock"
        when: (root.tabletMode && root.tabletScreen !== null) || root.usingDuxLockFallback
        value: root.usingDuxLockFallback ? "" :
            'case "$(dms ipc call tablet-home lockTablet)" in pending|locked) ;; *) '
            + 'dms ipc call settings set customPowerActionLock "" && dms ipc call lock lock ;; esac'
    }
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
    readonly property string wallpaper: tabletScreen ? SessionData.getMonitorWallpaperImage(tabletScreen.name) : ""
    readonly property string hiddenWorkspace: "special:tablet-minimized"
    readonly property var defaultPins: installed(["zen", "sonora", "dev.duxlabs.files", "dev.duxlabs.calendar"])

    property var apps: []

    function refreshAppList() {
        apps = AppSearchService.getVisibleApplications().slice().sort((a, b) => a.name.localeCompare(b.name));
    }

    Connections {
        target: AppSearchService
        function onCacheVersionChanged() { Qt.callLater(root.refreshAppList); }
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
    readonly property var slots: savedSlots ?? suggestedApps.slice(0, 12)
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
    onEditablePagesChanged: homePage = Math.min(homePage, editablePages - 1)

    function registerAppGrid(grid) {
        appGrid = grid;
        if (!pluginService?.loadPluginData(pluginId, "fullWidthGridInitialized", false))
            Qt.callLater(initializeFullWidthGrid);
    }

    function initializeFullWidthGrid() {
        if (appGrid && !pluginService?.loadPluginData(pluginId, "fullWidthGridInitialized", false)
                && appGrid.fillWidth())
            pluginService.savePluginData(pluginId, "fullWidthGridInitialized", true);
    }

    function boundedGridCount(value, minimum, maximum, fallback) {
        return Number.isInteger(value) ? Math.max(minimum, Math.min(maximum, value)) : fallback;
    }

    function resizeAppGrid(columns, rows) {
        const nextColumns = boundedGridCount(columns, 2, 10, gridColumns);
        const nextRows = boundedGridCount(rows, 1, 6, gridRows);
        if (!pluginService || (nextColumns === gridColumns && nextRows === gridRows))
            return;
        finishDrag(false);
        const firstSlot = homePage * pageSize;
        if (nextColumns !== gridColumns && pluginService.savePluginData(pluginId, "gridColumns", nextColumns))
            gridColumns = nextColumns;
        if (nextRows !== gridRows && pluginService.savePluginData(pluginId, "gridRows", nextRows))
            gridRows = nextRows;
        homePage = Math.min(editablePages - 1, Math.floor(firstSlot / pageSize));
    }

    function startEditing() {
        if (!available || !tabletHomeEnabled || DesktopWidgetRegistry.editing)
            return;
        selected = -1;
        selectedPin = "";
        editing = true;
    }

    Connections {
        target: DesktopWidgetRegistry
        function onEditingChanged() {
            if (DesktopWidgetRegistry.editing && root.editing)
                root.finishEditing();
        }
    }

    function unregisterAppGrid(grid) {
        if (appGrid === grid)
            appGrid = null;
        if (dragSource === "home" && appGrid === null)
            finishDrag(false);
    }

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
    onHasForegroundAppChanged: wakeNavigation()
    onPanelChanged: wakeNavigation()
    onAutoHideNavigationChanged: wakeNavigation()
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

    function wakeNavigation() {
        navigationVisible = true;
        if (autoHideNavigation)
            navigationIdle.restart();
    }

    Timer {
        id: navigationIdle
        interval: 4000
        running: true
        onTriggered: root.navigationVisible = false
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
    // Exposé requests its own captures while the Dux dock and overview can
    // keep their Hyprland preview workaround enabled.
    readonly property bool canCaptureOverviewWindows: WindowCaptureService.available
        || (typeof Screencopy !== "undefined" && Screencopy.canCaptureToplevels)
    readonly property var pendingWindowPreviews: new Map()
    property int previewCacheEpoch: 0
    readonly property var previewSourceWindow: WindowCaptureService.available && available && !panel ? surfaceWindow() : null

    onWindowsChanged: {
        const open = new Set(windows.map(window => window.address));
        const remaining = {};
        for (const [address, preview] of Object.entries(windowPreviewCache)) {
            if (open.has(address))
                remaining[address] = preview;
            else
                preview.image.destroy();
        }
        windowPreviewCache = remaining;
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
            storeWindowPreview(window, result, pixels);
        }, pixels);
        if (!requested)
            pendingWindowPreviews.delete(address);
    }

    Component {
        id: retainedWindowPreview
        Image { visible: false }
    }

    function storeWindowPreview(window, result, size) {
        const image = retainedWindowPreview.createObject(root, { source: result.url });
        const address = window.address;
        const entries = Object.entries(windowPreviewCache).filter(([key]) => key !== address);
        windowPreviewCache[address]?.image.destroy();
        entries.push([address, { image: image, size: size }]);
        const first = Math.max(0, entries.length - 20);
        for (let i = 0; i < first; i++)
            entries[i][1].image.destroy();
        const updated = {};
        for (const [key, preview] of entries.slice(first))
            updated[key] = preview;
        windowPreviewCache = updated;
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
        if (!app || DesktopWidgetRegistry.editing)
            return;
        if (!editing)
            startEditing();
        if (!editing)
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
        dragPosition = item.mapToGlobal(x, y);
        updateDropTarget();
    }

    function updateDropTarget() {
        if (!dragSource)
            return;
        const dockTarget = homeDock.visible ? homeDock.dropIndex(dragPosition) : -1;
        const homeTarget = dockTarget < 0 ? (appGrid?.dropSlot(dragPosition) ?? -1) : -1;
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
            homePage = Math.min(pageCount - 1, Math.floor(homeTarget / pageSize));
        }
    }

    Timer {
        readonly property int direction: root.appGrid?.pageDirection(root.dragPosition) ?? 0
        running: root.dragSource !== "" && root.dragDockTarget < 0 && direction !== 0
        repeat: true
        interval: 570
        onTriggered: {
            root.homePage = Math.max(0, Math.min(root.editablePages - 1, root.homePage + direction));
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

    Component {
        id: desktopGeometry
        DesktopWidgetGeometry {}
    }

    function widgetObstacles() {
        const result = [];
        for (const instance of SettingsData.desktopWidgetInstances) {
            if (!instance.enabled || !DesktopWidgetRegistry.showsOnScreen(
                    instance.config?.displayPreferences ?? ["all"], tabletScreen))
                continue;
            const size = DesktopWidgetRegistry.getDefaultSize(instance.widgetType);
            const geometry = desktopGeometry.createObject(root, {
                instanceId: instance.id, instanceData: instance, screen: tabletScreen,
                defaultWidth: size.width, defaultHeight: size.height
            });
            if (!geometry)
                continue;
            result.push(Qt.rect(geometry.widgetX, geometry.widgetY, geometry.widgetWidth, geometry.widgetHeight));
            geometry.destroy();
        }
        return result;
    }

    function freeWidgetPosition(preferred, step, obstacles) {
        let best = preferred;
        let distance = Infinity;
        const right = tabletScreen.width - preferred.width;
        const bottom = tabletScreen.height - preferred.height - 2 * step;
        for (let y = 2 * step; y <= bottom; y += step) {
            for (let x = preferred.width === tabletScreen.width ? 0 : step; x <= right; x += step) {
                if (obstacles.some(box => x < box.x + box.width && x + preferred.width > box.x
                        && y < box.y + box.height && y + preferred.height > box.y))
                    continue;
                const candidateDistance = Math.abs(x - preferred.x) + Math.abs(y - preferred.y);
                if (candidateDistance < distance) {
                    best = Qt.rect(x, y, preferred.width, preferred.height);
                    distance = candidateDistance;
                }
            }
        }
        return best;
    }

    function ensureDesktopWidgets() {
        if (!chromeReady || !tabletHomeEnabled || !tabletScreen || !pluginService
                || pluginService.loadPluginData(pluginId, "nativeDesktopWidgetsMigrated", false))
            return;
        const weatherType = pluginService.availablePlugins.materialWeather ? "materialWeather" : "tabletDesktopWeather";
        const widgets = [
            [pluginId, qsTr("Tablet Apps")],
            ["desktopClock", qsTr("Clock")],
            [weatherType, qsTr("Weather")],
            ["tabletDesktopWallpaper", qsTr("Wallpaper")],
            ["tabletDesktopMedia", qsTr("Media and Battery")]
        ];
        if (widgets.some(([type]) => type !== "desktopClock" && !pluginService.availablePlugins[type]))
            return;

        const key = SettingsData.getScreenDisplayName(tabletScreen);
        const step = Math.max(10, SessionData.getWidgetGridSetting(false, key, "size", 40));
        const snap = value => Math.floor(value / step) * step;
        const width = tabletScreen.width;
        const height = tabletScreen.height;
        const columns = width >= 1080 ? 4 : 2;
        const cardWidth = Math.max(160, snap(Math.min(280, (width - step * (columns + 1)) / columns)));
        const cardHeight = Math.max(110, snap(Math.min(180, height / 6)));
        const gridWidth = width;
        const gridHeight = Math.max(240, snap(Math.min(320, height * 0.36)));
        const obstacles = widgetObstacles();
        for (const [index, [type, name]] of widgets.entries()) {
            const exists = SettingsData.desktopWidgetInstances.some(instance => instance.widgetType === type
                && DesktopWidgetRegistry.showsOnScreen(instance.config?.displayPreferences ?? ["all"], tabletScreen));
            if (exists)
                continue;
            const instance = SettingsData.createDesktopWidgetInstance(type, name,
                Object.assign(DesktopWidgetRegistry.getDefaultConfig(type), { displayPreferences: [tabletScreen.name] }));
            if (index === 0 && !showAppGrid)
                SettingsData.updateDesktopWidgetInstance(instance.id, { enabled: false });
            const w = index === 0 ? gridWidth : cardWidth;
            const h = index === 0 ? gridHeight : cardHeight;
            const card = index - 1;
            const x = index === 0 ? 0
                : snap((width - columns * (w + step) + step) / 2) + (card % columns) * (w + step);
            const y = index === 0 ? Math.min(snap(height - h - 2 * step),
                2 * step + Math.ceil(4 / columns) * (cardHeight + step))
                : 2 * step + Math.floor(card / columns) * (h + step);
            const position = freeWidgetPosition(Qt.rect(Math.max(0, x), Math.max(0, y), w, h), step, obstacles);
            SessionData.updateDesktopWidgetInstancePosition(instance.id, key, {
                x: position.x, y: position.y, width: position.width, height: position.height
            });
            if (index !== 0 || showAppGrid)
                obstacles.push(position);
        }
        pluginService.savePluginData(pluginId, "nativeDesktopWidgetsMigrated", true);
    }

    Connections {
        target: root.pluginService
        function onPluginListUpdated() { Qt.callLater(root.ensureDesktopWidgets); }
    }

    function syncDesktopChrome(restoring = false) {
        const hideBars = !restoring && hideDesktopBars;
        const hideChrome = !restoring && hideDesktopChrome;
        if (!chromeReady || !pluginService)
            return;
        if ((hideBars || hideChrome) && chromeSnapshot === null) {
            chromeSnapshot = {
                bars: SettingsData.barConfigs.filter(config => config.enabled !== false).map(config => config.id),
                docks: SettingsData.dockConfigs.filter(config => config.enabled === true).map(config => config.id)
            };
            pluginService.savePluginState(pluginId, "desktopChrome", chromeSnapshot);
        }
        if (chromeSnapshot === null)
            return;
        for (const id of chromeSnapshot.bars) {
            if (SettingsData.barConfigs.find(config => config.id === id)?.enabled !== !hideBars)
                SettingsData.updateBarConfig(id, { enabled: !hideBars });
        }
        for (const id of chromeSnapshot.docks) {
            if (SettingsData.dockConfigs.find(config => config.id === id)?.enabled !== !hideChrome)
                SettingsData.updateDockConfig(id, { enabled: !hideChrome });
        }
        if (!hideBars && !hideChrome) {
            chromeSnapshot = null;
            pluginService.removePluginStateKey(pluginId, "desktopChrome");
        }
    }

    Component.onCompleted: {
        chromeSnapshot = pluginService?.loadPluginState(pluginId, "desktopChrome", null) ?? null;
        chromeReady = true;
        refreshAppList();
        if (chromeSnapshot && Array.isArray(chromeSnapshot.widgets)) {
            for (const id of chromeSnapshot.widgets) {
                if (SettingsData.getDesktopWidgetInstance(id)?.enabled === false)
                    SettingsData.updateDesktopWidgetInstance(id, { enabled: true });
            }
            chromeSnapshot = { bars: chromeSnapshot.bars ?? [], docks: chromeSnapshot.docks ?? [] };
            pluginService.savePluginState(pluginId, "desktopChrome", chromeSnapshot);
        }
        Qt.callLater(ensureDesktopWidgets);
        if (keyboardPaletteFile.path)
            keyboardPaletteFile.setText(JSON.stringify(keyboardPalette));
        syncDesktopChrome();
    }

    Component.onDestruction: {
        syncDesktopChrome(true);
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
        const slot = slots.indexOf(app?.id) - homePage * pageSize;
        const tile = destination ?? (slot >= 0 && slot < pageSize ? homeGrid?.tileAt(slot) : null);
        const target = tile?.iconBadge ?? homeDock;
        const center = target.mapToGlobal(target.width / 2, target.height / 2);
        return Qt.point(center.x - (monitor?.x ?? 0), center.y - (monitor?.y ?? 0));
    }

    function iconBounds(icon) {
        const corner = icon.mapToGlobal(0, 0);
        return Qt.rect(corner.x - (monitor?.x ?? 0), corner.y - (monitor?.y ?? 0), icon.width, icon.height);
    }

    function restoreWindow(window, origin) {
        if (!origin) {
            const center = homePosition(window);
            origin = Qt.rect(center.x - 23, center.y - 23, 46, 46);
        }
        restoreIcon = origin;
        restoreEnd = windowGeometry(window);
        restorePreview.progress = 0;
        restorePreview.opacity = 1;
        restoringWindow = window;
        restoreMotion.start();
    }

    function finishRestore() {
        restoreMotion.stop();
        restoreHandoff.stop();
        restoreFade.stop();
        restoringWindow = null;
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
        if (!available || !window || minimizeAnimating)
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
        if (!available || tabletPower.open || editing || dragSource !== "")
            return;
        wakeNavigation();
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
        if (action === "workspace-next" || action === "workspace-previous" || action === "+1" || action === "-1") {
            stepWorkspace(action === "workspace-next" || action === "+1" ? 1 : -1);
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
            else if (!panel) {
                PopoutService.closeNotificationCenter();
                PopoutService.closeControlCenter();
                panel = "launcher";
            }
            return;
        }
        if (panel) {
            if (bottom && panel === "overview" && !tabletPanel.flightPhase && !tabletPanel.closing) {
                if (!workspaceMode)
                    tabletPanel.finishWorkspaceReveal(true);
            } else if (bottom) {
                tabletPanel.dismissAnimated();
            }
            return;
        }
        const window = surfaceWindow();
        if (bottom) {
            if (minimizingWindow || restoringWindow)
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
                openOverview();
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
                    else if (!tabletPower.open && Array.isArray(message.tap) && message.tap.length === 2
                             && message.tap.every(value => Number.isFinite(value) && value >= 0 && value <= 1))
                        tabletPanel.dismissOnEmptyTap(Qt.point(message.tap[0] * tabletPanel.width,
                                                               message.tap[1] * tabletPanel.height));
                    else if (!tabletPower.open && (message.distance === null || Number.isFinite(message.distance)))
                        tabletPanel.trackFlight(message.distance);
                }
            }
        }
    }

    IpcHandler {
        target: "tablet-home"
        function status(): string {
            if (!root.available)
                return "unavailable";
            return root.workspaceMode ? "overview-workspaces" : root.panel || "home";
        }
        function gesture(action: string): void {
            root.handleGesture(action);
        }
        function toggleOverview(): string {
            if (!root.available)
                return "unavailable";
            if (root.panel === "overview") {
                if (!tabletPanel.closing)
                    tabletPanel.dismissAnimated();
            } else {
                root.openOverview();
            }
            return "ok";
        }
        function applyPreset(): string {
            return root.applyPreset();
        }
        function powerMenu(): string {
            return root.togglePowerMenu();
        }
        function lockTablet(): string {
            return root.requestTabletLock();
        }
        function lockStatus(): string {
            return root.tabletLockStatus();
        }
    }

    function togglePowerMenu() {
        if (!available || tabletPower.captureRunning)
            return "unavailable";
        tabletPower.open = !tabletPower.open;
        return "ok";
    }

    function tabletLockStatus() {
        if (tabletLock.secure)
            return "locked";
        return tabletLock.locked || tabletLockDeadline.running ? "pending" : "unlocked";
    }

    function requestTabletLock() {
        if (tabletLock.locked || tabletLockDeadline.running)
            return tabletLockStatus();
        if (!tabletMode || !tabletScreen || IdleService.isShellLocked)
            return "unavailable";
        tabletPower.open = false;
        tabletLockDeadline.restart();
        tabletLock.locked = true;
        return tabletLockStatus();
    }

    Timer {
        id: tabletLockDeadline
        interval: 500
        onTriggered: {
            if (tabletLock.secure || IdleService.isShellLocked)
                return;
            tabletLock.locked = false;
            root.usingDuxLockFallback = true;
            IdleService.lockComponent?.lock();
            root.usingDuxLockFallback = false;
        }
    }

    TabletLock {
        id: tabletLock
        onSecureChanged: {
            if (secure) {
                tabletLockDeadline.stop();
                IdleService.isSessionLockSecure = true;
                if (SettingsData.loginctlLockIntegration && DMSService.isConnected) {
                    DMSService.setLockedHint(true, () => {});
                    if (!SessionService.locked)
                        DMSService.lockSession(() => {});
                }
                SessionService.onSessionLockSecured();
            } else if (!IdleService.isShellLocked) {
                IdleService.isSessionLockSecure = false;
            }
        }
        onAuthenticated: {
            if (SessionService.locked || SessionService.lockedHint) {
                DMSService.setLockedHint(false, () => {});
                DMSService.unlockSession(() => {});
            }
        }
    }

    TabletPowerMenu {
        id: tabletPower
        screen: root.tabletScreen
        wallpaper: root.wallpaper
        outputTransform: root.monitor?.lastIpcObject?.transform ?? 0
        onLockRequested: {
            if (root.tabletMode)
                root.requestTabletLock();
            else
                IdleService.lockRequested();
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

    function tapSlot(index, tile) {
        const app = byId[slots[index]];
        if (!editing) {
            launch(app, tile ? iconBounds(tile.iconBadge) : null);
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
        const start = homePage * pageSize;
        let index = start;
        while (next[index])
            index++;
        while (next.length <= index)
            next.push(null);
        next[index] = app.id;
        saveSlots(next);
        closeLibrary();
        homePage = Math.floor(index / pageSize);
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

    function tapPin(app, icon) {
        if (!editing) {
            launch(app, iconBounds(icon));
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

    function launch(app, icon) {
        if (!available || !app || minimizingWindow || restoringWindow || tabletPanel.flightPhase)
            return;
        AppUsageHistoryData.addAppUsage(app);
        const window = existingAppWindow(app);
        if (window && isHidden(window) && window.wayland && window.monitor?.id === monitor?.id)
            restoreWindow(window, icon);
        else if (window)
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
        if (editing)
            appGrid?.prepareEditExit(Math.min(homePage, pageCount - 1));
        finishDrag(false);
        selected = -1;
        selectedPin = "";
        closeLibrary();
        gridOptionsOpen = false;
        editing = false;
    }

    onAvailableChanged: {
        if (!available) {
            tabletPower.open = false;
            finishRestore();
            minimizeDeadline.stop();
            minimizeMotion.stop();
            minimizingWindow = null;
            minimizeImage = null;
            minimizeAnimating = false;
            previewCacheEpoch++;
            pendingWindowPreviews.clear();
            for (const preview of Object.values(windowPreviewCache))
                preview.image.destroy();
            windowPreviewCache = {};
            if (panel)
                dismissPanel();
            if (editing || dragSource !== "")
                finishEditing();
        }
    }

    FileView {
        id: modeFile
        path: root.runtimeDir && root.session ? root.runtimeDir + "/surface11-tablet-" + root.session : ""
        preload: true
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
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
        visible: root.available && (root.tabletHomeEnabled || root.previewSourceWindow !== null)
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: root.useDesktopBar ? ExclusionMode.Normal : ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.layer: root.editing ? WlrLayer.Overlay : WlrLayer.Bottom
        WlrLayershell.namespace: "surface11-tablet-home"
        WlrLayershell.keyboardFocus: root.library ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        mask: Region {
            Region { item: root.editing && layout.visible ? editToolbar : null }
            Region { item: root.library && layout.visible ? appLibrary : null }
            Region { item: homeDock.visible && layout.visible ? homeDock : null }
        }

        Repeater {
            model: root.windows

            delegate: Item {
                id: captureSlot
                required property var modelData
                readonly property bool foreground: root.previewSourceWindow === modelData
                opacity: 0.001

                ScreencopyView {
                    id: warmPreview
                    width: Math.max(1, Math.min(576, sourceSize.width))
                    height: Math.max(1, width * sourceSize.height / Math.max(1, sourceSize.width))
                    captureSource: root.previewSourceWindow && (captureSlot.foreground
                        || !root.windowPreviewCache[captureSlot.modelData.address])
                        ? captureSlot.modelData.wayland ?? null : null
                    live: captureSlot.foreground

                    onHasContentChanged: {
                        if (hasContent)
                            root.rememberWindowPreview(captureSlot.modelData, warmPreview, captureSlot.foreground);
                    }

                    Timer {
                        interval: 2200
                        repeat: true
                        running: captureSlot.foreground && warmPreview.hasContent
                        onTriggered: root.rememberWindowPreview(captureSlot.modelData, warmPreview, true)
                    }
                }
            }
        }

        ColumnLayout {
            id: layout
            visible: root.tabletHomeEnabled
            scale: root.unlockHomeScale

            width: root.homeWidth(parent.width, parent.height)
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: parent.top
                topMargin: (root.useDesktopBar ? 0 : tabletStatus.implicitHeight) + layout.spacing
                bottom: parent.bottom
                bottomMargin: 20
            }
            spacing: desktop.height > desktop.width ? 14 : 10

            Item {
                Layout.fillHeight: true
                visible: !root.library
            }

            ColumnLayout {
                id: appLibrary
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

            Rectangle {
                id: editToolbar
                Layout.alignment: Qt.AlignHCenter
                visible: root.editing
                implicitWidth: editingActions.implicitWidth + 20
                implicitHeight: editingActions.implicitHeight + 16
                color: Theme.surfaceContainerHigh
                border.color: Theme.withAlpha(Theme.outline, 0.40)
                radius: 22

                ColumnLayout {
                    id: editingActions
                    anchors.centerIn: parent
                    spacing: 5

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: 5

                        HomeButton {
                            visible: !root.library
                            text: qsTr("Add apps")
                            onClicked: {
                                root.selected = -1;
                                root.selectedPin = "";
                                root.gridOptionsOpen = false;
                                root.library = true;
                            }
                        }

                        TabletIconButton {
                            visible: root.library
                            iconName: "arrow_back"
                            Accessible.name: qsTr("Back")
                            onClicked: root.closeLibrary()
                        }

                        HomeButton {
                            visible: !root.library && !!root.appGrid
                            text: qsTr("Grid size")
                            emphasized: root.gridOptionsOpen
                            onClicked: root.gridOptionsOpen = !root.gridOptionsOpen
                        }

                        HomeButton {
                            visible: !root.library && !!root.selectedApp
                            text: root.pins.includes(root.selectedApp?.id) ? qsTr("Unpin") : qsTr("Pin")
                            enabled: root.pins.includes(root.selectedApp?.id) || root.dockApps.length < root.dockLimit
                            onClicked: root.togglePin(root.selectedApp)
                        }

                        HomeButton {
                            text: qsTr("Done")
                            emphasized: true
                            onClicked: root.finishEditing()
                        }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        visible: root.gridOptionsOpen && !root.library
                        spacing: 10

                        Label { text: qsTr("Columns"); color: Theme.surfaceText }
                        SpinBox {
                            from: 2
                            to: 10
                            value: root.gridColumns
                            Accessible.name: qsTr("Columns")
                            onValueModified: root.resizeAppGrid(value, root.gridRows)
                        }
                        Label { text: qsTr("Rows"); color: Theme.surfaceText }
                        SpinBox {
                            from: 1
                            to: 6
                            value: root.gridRows
                            Accessible.name: qsTr("Rows")
                            onValueModified: root.resizeAppGrid(root.gridColumns, value)
                        }
                        HomeButton {
                            text: qsTr("Fill width")
                            enabled: !!root.appGrid
                            onClicked: root.appGrid?.fillWidth()
                        }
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

    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && root.dragSource !== ""
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-app-drag"
        mask: Region {}

        TabletAppTile {
            x: root.dragPosition.x - (root.monitor?.x ?? 0) - width / 2
            y: root.dragPosition.y - (root.monitor?.y ?? 0) - height / 2
            width: 69
            height: 69
            compact: true
            app: root.dragApp
            opacity: 0.94
            NumberAnimation on scale {
                from: 0.94; to: 1.13; duration: 195
                easing.type: Easing.OutBack
                running: root.dragSource !== ""
            }
        }
    }

    PanelWindow {
        id: tabletStatus
        screen: root.tabletScreen
        visible: root.available && root.tabletHomeEnabled && !root.useDesktopBar && !root.hasForegroundApp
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
            scale: root.unlockHomeScale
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
            scale: root.unlockHomeScale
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
        visible: root.hasForegroundApp && !root.panel && !root.editing && !tabletPower.open
        anchors.bottom: true
        implicitWidth: 288
        implicitHeight: 32
        color: "transparent"
        exclusiveZone: 0
        exclusionMode: ExclusionMode.Normal
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-navigation"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        mask: Region {
            Region { item: workspaceHandle }
            Region { item: keyboardButton }
        }

        Item {
            id: workspaceHandle
            anchors.centerIn: parent
            width: 196
            height: 28
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Exposé")
            Accessible.description: qsTr("Touch and hold to open Exposé")
            Accessible.onPressAction: root.openOverview()

            TapHandler {
                gesturePolicy: TapHandler.DragThreshold
                onPressedChanged: {
                    if (pressed)
                        root.wakeNavigation();
                }
                onLongPressed: root.openOverview()
            }

            Rectangle {
                anchors.centerIn: parent
                width: 152
                height: 6
                radius: 3
                color: Theme.surfaceText
                border.color: Theme.outline
                opacity: !root.autoHideNavigation || root.navigationVisible ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
            }
        }

        TabletIconButton {
            id: keyboardButton
            anchors.left: workspaceHandle.right
            anchors.leftMargin: 4
            anchors.verticalCenter: parent.verticalCenter
            width: 36
            height: 28
            iconName: "keyboard"
            Accessible.name: qsTr("Toggle Virtual Keyboard")
            onClicked: Quickshell.execDetached(["dms", "ipc", "call", "virtualKeyboard", "toggle"])
        }
    }

    TabletOverview {
        id: tabletPanel
        home: root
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
            captureSource: !WindowCaptureService.available || root.minimizeAnimating ? null : root.minimizingWindow?.wayland ?? null
            onHasContentChanged: {
                if (!hasContent || !root.minimizingWindow || root.minimizeAnimating)
                    return;
                const window = root.minimizingWindow;
                const size = Qt.size(width, height);
                grabToImage(result => {
                    if (result && root.available && root.minimizingWindow === window) {
                        root.storeWindowPreview(window, result, size);
                        if (root.minimizeAnimating)
                            return;
                        root.minimizeImage = result;
                    }
                }, size);
            }
        }

        ClippingRectangle {
            id: minimizePreview
            property real progress: 0
            readonly property rect origin: root.minimizeStart
            readonly property rect target: tabletPanel.iconWindowBounds(origin, root.minimizeTarget, 46)
            readonly property rect frame: tabletPanel.mixRect(origin, target, progress)
            visible: root.minimizeAnimating
            width: frame.width
            height: frame.height
            x: frame.x
            y: frame.y
            opacity: (minimizeSnapshot.status === Image.Ready ? 1 : 0.30) * (1 - Math.pow(progress, 6))
            radius: root.windowRadius
            color: Theme.surfaceContainer

            Image {
                id: minimizeSnapshot
                anchors.fill: parent
                source: root.minimizeImage?.url ?? root.windowPreviewCache[root.minimizingWindow?.address]?.image?.source ?? ""
                fillMode: Image.PreserveAspectCrop
                onStatusChanged: {
                    if (status === Image.Ready)
                        Qt.callLater(root.startMinimize);
                }
            }

            NumberAnimation on progress {
                id: minimizeMotion
                running: false
                from: 0; to: 1; duration: 370
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [0.38, 0, 0.25, 1, 1, 1]
                onFinished: {
                    root.minimizingWindow = null;
                    root.minimizeImage = null;
                    root.minimizeAnimating = false;
                }
            }
        }
    }

    PanelWindow {
        screen: root.tabletScreen
        visible: root.available && !!root.restoringWindow
        anchors { left: true; right: true; top: true; bottom: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-restore"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}

        ClippingRectangle {
            id: restorePreview
            property real progress: 0
            readonly property rect icon: root.restoreIcon
            readonly property point center: Qt.point(icon.x + icon.width / 2, icon.y + icon.height / 2)
            readonly property rect start: tabletPanel.iconWindowBounds(root.restoreEnd, center,
                Math.min(icon.width, icon.height))
            readonly property rect frame: tabletPanel.mixRect(start, root.restoreEnd, progress)
            x: frame.x
            y: frame.y
            width: frame.width
            height: frame.height
            radius: 18 + (root.windowRadius - 18) * progress
            color: Theme.surfaceContainerHigh

            Image {
                anchors.centerIn: parent
                width: Math.min(parent.width, parent.height) * 0.7
                height: width
                source: root.restoringWindow ? root.windowIcon(root.restoringWindow) : ""
                fillMode: Image.PreserveAspectFit
                opacity: restoreSnapshot.status === Image.Ready ? 1 - restoreSnapshot.opacity : 1
            }

            Image {
                id: restoreSnapshot
                anchors.fill: parent
                source: root.windowPreviewCache[root.restoringWindow?.address]?.image?.source ?? ""
                fillMode: Image.PreserveAspectCrop
                opacity: Math.min(1, restorePreview.progress * 2.6)
            }

            NumberAnimation on progress {
                id: restoreMotion
                running: false
                from: 0; to: 1; duration: 390
                easing.type: Easing.BezierSpline
                easing.bezierCurve: [0.28, 0, 0.24, 1, 1, 1]
                onFinished: {
                    if (!root.restoringWindow)
                        return;
                    restoreHandoff.restart();
                    root.activateWindow(root.restoringWindow);
                }
            }

            Timer {
                id: restoreHandoff
                interval: 180
                onTriggered: restoreFade.start()
            }

            NumberAnimation {
                id: restoreFade
                target: restorePreview
                property: "opacity"
                to: 0
                duration: 100
                easing.type: Easing.OutCubic
                onFinished: root.finishRestore()
            }
        }
    }

    component TabletDock: Rectangle {
        id: bar
        required property real availableWidth
        required property var entries
        property bool editable: false
        readonly property bool showDrawer: !editable || !root.editing
        readonly property bool showEdit: editable && !root.editing
        readonly property int count: entries.length + (showDrawer ? 1 : 0) + (showEdit ? 1 : 0)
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

        function dropIndex(position) {
            const point = bar.mapFromGlobal(position.x, position.y);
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
                        const origin = root.iconBounds(dockTile.iconBadge);
                        root.dismissPanel();
                        root.launch(app, origin);
                    }

                    TabletTileDragArea {
                        anchors.fill: parent
                        controller: root
                        enabled: bar.editable
                        source: "dock"
                        index: dockTile.index
                        app: dockTile.app
                        onTapped: root.tapPin(app, dockTile.iconBadge)
                    }
                }
            }

            TabletIconButton {
                visible: bar.showEdit
                Layout.preferredWidth: bar.cell
                Layout.preferredHeight: 58
                iconName: "edit"
                Accessible.name: qsTr("Edit apps")
                ToolTip.visible: hovered
                ToolTip.text: Accessible.name
                onClicked: root.startEditing()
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

}
