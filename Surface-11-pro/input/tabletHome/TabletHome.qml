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
    property int pickerSlot: -1
    property int pickerPage: 0
    property var removedApp: null
    property int dragPage: -1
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
    property point dragOffset
    property size dragSize
    property bool dragCompact
    readonly property var handoffAddresses: [...new Set([overviewWindow, minimizingWindow, restoringWindow]
        .map(window => window?.address).filter(Boolean))]
    property var taggedHandoffAddresses: []
    property var overviewBackgroundWindow: null
    property bool overviewBackgroundHidden: false
    readonly property var overviewHiddenAddresses: overviewBackgroundHidden
        ? [...new Set([overviewBackgroundWindow, overviewWindow].map(window => window?.address).filter(Boolean))]
        : []
    property var taggedOverviewHiddenAddresses: []

    onHandoffAddressesChanged: {
        for (const address of taggedHandoffAddresses) {
            if (!handoffAddresses.includes(address))
                setWindowTag(address, "-surface11-preview-handoff");
        }
        for (const address of handoffAddresses) {
            if (!taggedHandoffAddresses.includes(address))
                setWindowTag(address, "+surface11-preview-handoff");
        }
        taggedHandoffAddresses = handoffAddresses;
    }

    onOverviewHiddenAddressesChanged: {
        for (const address of taggedOverviewHiddenAddresses) {
            if (!overviewHiddenAddresses.includes(address))
                setWindowTag(address, "-surface11-overview-hidden");
        }
        for (const address of overviewHiddenAddresses) {
            if (!taggedOverviewHiddenAddresses.includes(address))
                setWindowTag(address, "+surface11-overview-hidden");
        }
        taggedOverviewHiddenAddresses = overviewHiddenAddresses;
    }

    function setWindowTag(address, tag) {
        const selector = HyprlandService.luaString(HyprlandService.windowSelector(address));
        Hyprland.dispatch(`hl.dsp.window.tag({ window = ${selector}, tag = ${HyprlandService.luaString(tag)} })`);
    }
    property var appGrid: null
    readonly property var homeGrid: appGrid?.activeGrid ?? null
    property int homePage: 0
    property var previousDragSlots: []
    property var previousDragDockApps: []
    property var minimizingWindow: null
    property var minimizeImage: null
    property rect minimizeStart
    property bool minimizeAnimating: false
    property var minimizeHandoffWindow: null
    property var minimizeHandoffReady: null
    property int minimizeHandoffFrames: 0
    property var restoringWindow: null
    property rect restoreIcon
    property rect restoreEnd
    property var overviewWindow: null
    readonly property real homeEntranceScale: 1.06
    property real unlockHomeScale: homeEntranceScale
    property bool usingDuxLockFallback: false

    readonly property int gridColumns: boundedGridCount(homeLayout?.columns
        ?? pluginService?.loadPluginData(pluginId, "gridColumns", 6), 2, 10, 6)
    readonly property int gridRows: boundedGridCount(homeLayout?.rows
        ?? pluginService?.loadPluginData(pluginId, "gridRows", 2), 1, 6, 2)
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
        publishRotationGate();
        if (sessionLocked) {
            Quickshell.execDetached(["dms", "ipc", "call", "virtualKeyboard", "close"]);
            Quickshell.execDetached(["dms", "ipc", "call", "spotlight", "close"]);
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
            'dms ipc call tablet-home lockTablet'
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

    property var homeLayout: pluginService?.loadPluginData(pluginId, "homeLayout", null) ?? null
    readonly property var savedSlots: homeLayout?.slots ?? pluginService?.loadPluginData(pluginId, "homeSlots", null)
    readonly property var savedPins: homeLayout?.pins ?? pluginService?.loadPluginData(pluginId, "dockPins", null)
    readonly property var slots: savedSlots ?? suggestedApps.slice(0, 12)
    readonly property var pins: savedPins ?? defaultPins
    readonly property var dockApps: pins.map(id => byId[id]).filter(Boolean)
    readonly property var dragApp: byId[dragId] ?? null
    property var dragPreview: null
    readonly property var displaySlots: dragPreview?.slots ?? slots
    readonly property var displayDockApps: dragPreview
        ? dragPreview.pins.map(id => byId[id]).filter(Boolean) : dockApps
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
        if (dragSource || (nextColumns === gridColumns && nextRows === gridRows))
            return;
        const firstSlot = homePage * pageSize;
        selected = -1;
        selectedPin = "";
        if (saveLayout(slots, pins, nextColumns, nextRows))
            homePage = Math.min(editablePages - 1, Math.floor(firstSlot / pageSize));
    }

    function startEditing() {
        if (!canEditHome)
            return;
        selected = -1;
        selectedPin = "";
        editing = true;
        editFocus.forceActiveFocus();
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

    readonly property bool hasForegroundApp: available && surfaceWindow() !== null
    readonly property bool canEditHome: available && tabletHomeEnabled && !hasForegroundApp
        && !Hyprland.activeToplevel?.activated && !DesktopWidgetRegistry.editing && !panel
        && !tabletPower.open && !minimizingWindow && !restoringWindow
        && !PopoutService.controlCenterPopout?.shouldBeVisible
        && !PopoutService.notificationCenterPopout?.shouldBeVisible

    onHasForegroundAppChanged: wakeNavigation()
    onCanEditHomeChanged: {
        if (!canEditHome && (editing || dragSource))
            finishEditing();
    }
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

    readonly property string duxIconPalette: Theme.primary.toString() + " " + Theme.primaryText.toString()
    property string generatedIconPalette: ""
    property string pendingIconPalette: ""

    onDuxIconPaletteChanged: duxIconDelay.restart()

    Timer {
        id: duxIconDelay
        interval: 700
        onTriggered: {
            if (SettingsData.iconThemeDark !== "dux-icons" || SettingsData.iconThemeLight !== "dux-icons"
                || duxIconBuild.running
                || root.duxIconPalette === root.generatedIconPalette)
                return;
            root.pendingIconPalette = root.duxIconPalette;
            duxIconBuild.running = true;
        }
    }

    Process {
        id: duxIconBuild
        command: ["dux-icons", "--tile", root.pendingIconPalette.split(" ")[0],
            "--glyph", root.pendingIconPalette.split(" ")[1], "--app-style", "themed"]
        onExited: code => {
            if (code === 0)
                root.generatedIconPalette = root.pendingIconPalette;
            else
                console.warn("Tablet Apps could not rebuild Dux Icons for the current palette.");
            if (root.pendingIconPalette !== root.duxIconPalette)
                duxIconDelay.restart();
        }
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
        function onRawEvent(event) {
            if (event.name !== "surface11-minimize" || !root.available || !root.tabletMode
                || root.panel || !/^0x[0-9a-f]+$/i.test(event.data))
                return;
            const address = event.data.replace(/^0x/i, "").toLowerCase();
            const window = root.windows.find(window =>
                window.address?.replace(/^0x/i, "").toLowerCase() === address);
            if (!window || window.monitor?.id !== root.monitor?.id || root.isHidden(window) || root.minimizingWindow)
                return;
            root.minimizeWindow(window);
        }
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

    function putInSlot(next, index, id) {
        while (next.length <= index)
            next.push(null);
        next[index] = id;
    }

    function moveToSlot(next, id, target, source) {
        if (source === target)
            return;
        if (source >= 0)
            next[source] = null;
        if (next[target]) {
            const start = Math.floor(target / pageSize) * pageSize;
            const end = start + pageSize;
            let gap = -1;
            if (source >= start && source < end) {
                gap = target;
                const step = Math.sign(source - target);
                while (next[gap])
                    gap += step;
            } else {
                for (let index = start; index < end; index++) {
                    if (!next[index] && (gap < 0 || Math.abs(index - target) < Math.abs(gap - target)))
                        gap = index;
                }
            }
            if (gap < 0) {
                if (source >= 0)
                    next[source] = next[target];
                else
                    next.push(next[target]);
            } else {
                const step = Math.sign(target - gap);
                while (gap !== target) {
                    putInSlot(next, gap, next[gap + step]);
                    gap += step;
                }
            }
        }
        putInSlot(next, target, id);
    }

    function previewDrop(homeTarget, dockTarget) {
        const next = slots.slice();
        let dock = pins.slice();
        const source = dragSource === "home" ? dragIndex : next.indexOf(dragId);
        if (dockTarget >= 0) {
            dock = dockApps.map(app => app.id).filter(id => id !== dragId);
            const index = Math.min(dockTarget, dock.length);
            const displaced = dock.splice(index, dock.length >= dockLimit ? 1 : 0, dragId)[0];
            if (dragSource === "home")
                next[dragIndex] = displaced && !next.includes(displaced) ? displaced : null;
        } else if (homeTarget >= 0) {
            moveToSlot(next, dragId, homeTarget, source);
            if (dragSource === "dock")
                dock = dock.filter(id => id !== dragId);
        }
        return { slots: next, pins: dock };
    }

    function dragPointOnOutput(source, item, x, y) {
        if (source === "home")
            return appGrid.mapToOutput(item, x, y);
        const local = item.mapToItem(desktop.contentItem, x, y);
        return Qt.point(desktop.outputOrigin.x + local.x, desktop.outputOrigin.y + local.y);
    }

    function beginDrag(source, index, app, item, x, y, touch) {
        if (!canEditHome || !app || dragSource || (source === "home" && !appGrid))
            return false;
        const tile = item.parent;
        const pointer = dragPointOnOutput(source, item, x, y);
        const badge = tile.iconBadge;
        const grab = touch ? badge.mapToItem(tile, badge.width / 2, badge.height / 2)
            : item.mapToItem(tile, x, y);
        const size = Qt.size(tile.width, tile.height);
        const compact = tile.compact;
        if (!editing)
            startEditing();
        if (!editing)
            return false;
        dragPosition = pointer;
        dragOffset = grab;
        dragSize = size;
        dragCompact = compact;
        dragSource = source;
        dragIndex = index;
        dragId = app.id;
        selected = -1;
        selectedPin = "";
        return true;
    }

    function updateDrag(item, x, y) {
        if (dragSource === "")
            return;
        const position = dragPointOnOutput(dragSource, item, x, y);
        if (position.x === dragPosition.x && position.y === dragPosition.y)
            return;
        dragPosition = position;
        updateDropTarget();
    }

    function updateDropTarget() {
        if (!dragSource)
            return;
        const dockTarget = homeDock.visible ? homeDock.dropIndex(dragPosition) : -1;
        const dot = dockTarget < 0 ? (appGrid?.pageAt(dragPosition) ?? -1) : -1;
        const direction = appGrid?.pageDirection(dragPosition) ?? 0;
        const edgePage = homePage + direction;
        dragPage = dot >= 0 ? dot : dockTarget < 0 && direction !== 0 ? edgePage : -1;
        if (dragPage === homePage || dragPage >= editablePages)
            dragPage = -1;
        const homeTarget = dockTarget < 0 && dot < 0 ? (appGrid?.dropSlot(dragPosition) ?? -1) : -1;
        if (homeTarget === dragHomeTarget && dockTarget === dragDockTarget)
            return;
        previousDragSlots = displaySlots;
        previousDragDockApps = displayDockApps;
        dragHomeTarget = homeTarget;
        dragDockTarget = dockTarget;
        dragPreview = homeTarget >= 0 || dockTarget >= 0 ? previewDrop(homeTarget, dockTarget) : null;
    }

    function finishDrag(commit) {
        const preview = dragPreview;
        const target = dragHomeTarget;
        dragSource = "";
        dragId = "";
        dragIndex = dragHomeTarget = dragDockTarget = dragPage = -1;
        dragPreview = null;
        previousDragSlots = [];
        previousDragDockApps = [];
        if (commit && preview && canEditHome && saveLayout(preview.slots, preview.pins) && target >= 0)
            homePage = Math.floor(target / pageSize);
    }

    Timer {
        id: dragDwell
        interval: 550
        onTriggered: {
            root.appGrid?.showPageImmediately(root.dragPage);
            Qt.callLater(root.updateDropTarget);
        }
    }

    onDragPageChanged: {
        dragDwell.stop();
        if (dragPage >= 0)
            dragDwell.restart();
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
        const preferred = installed(["zen", "sonora"]);
        const remaining = [...new Set([...(savedPins ?? []), ...defaultPins])]
            .filter(id => byId[id] && !preferred.includes(id));
        const nextPins = [...preferred, ...remaining].slice(0, dockLimit);
        return saveLayout(next, nextPins) ? "Preset applied" : "Could not save preset";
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
        const foreground = surfaceWindow();
        dismissPanel();
        if (tabletPanel.beginOverviewFlight(foreground))
            tabletPanel.settleFlight("overview");
        else
            presentOverview(foreground);
    }

    function presentOverview(foreground, interactive = false) {
        overviewBackgroundWindow = foreground;
        // A gesture keeps the live window until its preview is ready at the same bounds.
        overviewBackgroundHidden = !interactive;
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
        duxIconDelay.restart();
        publishRotationGate();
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
        finishMinimizeHandoff();
        for (const address of taggedHandoffAddresses)
            setWindowTag(address, "-surface11-preview-handoff");
        for (const address of taggedOverviewHiddenAddresses)
            setWindowTag(address, "-surface11-overview-hidden");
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
        revealMinimizeTarget(window);
        minimizeStart = windowGeometry(window);
        minimizingWindow = window;
        minimizeDeadline.restart();
    }

    function revealMinimizeTarget(window) {
        const id = windowApp(window)?.id;
        const slot = slots.indexOf(id);
        if (!homeDock.pinItem(id) && appGrid?.showGrid && slot >= 0)
            appGrid.showPageImmediately(Math.floor(slot / pageSize));
    }

    function minimizeTile(window) {
        const id = windowApp(window)?.id;
        const slot = slots.indexOf(id) - homePage * pageSize;
        return homeDock.pinItem(id) ?? (appGrid?.showGrid && slot >= 0 && slot < pageSize
            ? homeGrid?.tileAt(slot) : null);
    }

    function minimizeBadge(window) {
        return minimizeTile(window)?.iconBadge ?? homeDock.drawerButton;
    }

    function homePosition(window) {
        const target = minimizeTile(window)?.iconBadge ?? homeDock;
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

    function setMinimizeNoAnimation(window, value) {
        const selector = HyprlandService.luaString(HyprlandService.windowSelector(window.address));
        Hyprland.dispatch(`hl.dsp.window.set_prop({ window = ${selector}, prop = "no_anim", value = "${value}" })`);
    }

    function prepareMinimizeHandoff(window, ready) {
        minimizeHandoffWindow = window;
        minimizeHandoffReady = ready;
        minimizeHandoffFrames = 2;
        setMinimizeNoAnimation(window, "1");
    }

    function finishMinimizeHandoff() {
        if (minimizeHandoffWindow)
            setMinimizeNoAnimation(minimizeHandoffWindow, "unset");
        minimizeMoveDeadline.stop();
        minimizeHandoffWindow = null;
        minimizeHandoffReady = null;
        minimizeHandoffFrames = 0;
    }

    FrameAnimation {
        running: root.minimizeHandoffFrames > 0
        onTriggered: {
            if (--root.minimizeHandoffFrames > 0)
                return;
            const window = root.minimizeHandoffWindow;
            // Give DMS a frame to submit the frozen preview before moving the live window.
            minimizeMoveDeadline.start();
            if (window) {
                root.hiddenOrigins[window.address] = root.workspaceSelector(window.workspace);
                HyprlandService.moveToWorkspace(root.hiddenWorkspace, window.address, false);
            }
        }
    }

    Connections {
        target: root.minimizeHandoffWindow

        function onWorkspaceChanged() {
            if (minimizeMoveDeadline.running && root.isHidden(root.minimizeHandoffWindow)) {
                minimizeMoveDeadline.stop();
                root.minimizeHandoffReady();
            }
        }
    }

    Timer {
        id: minimizeMoveDeadline
        interval: 100
        onTriggered: {
            if (root.minimizeHandoffWindow && root.isHidden(root.minimizeHandoffWindow)) {
                root.minimizeHandoffReady?.();
            } else {
                root.finishMinimizeHandoff();
                root.minimizeAnimating = false;
                root.minimizingWindow = null;
            }
        }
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
        minimizePreview.progress = 0;
        minimizeAnimating = true;
        prepareMinimizeHandoff(window, () => minimizeMotion.restart());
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
        panel = "";
        workspaceMode = false;
        overviewWindow = null;
        overviewBackgroundHidden = false;
        overviewBackgroundWindow = null;
        query = "";
    }

    Timer {
        id: keyboardDebounce
        interval: 300
    }

    Process {
        id: keyboardToggle
        command: ["dms", "ipc", "call", "virtualKeyboard", "toggle"]
        onExited: code => {
            if (code !== 0)
                Quickshell.execDetached(["dms", "ipc", "call", "toast", "errorWith",
                    qsTr("Virtual Keyboard"), qsTr("DMS could not open the keyboard.")]);
        }
    }

    function toggleVirtualKeyboard() {
        if (!available || keyboardToggle.running || keyboardDebounce.running)
            return;
        keyboardDebounce.restart();
        keyboardToggle.running = true;
    }

    function onObservedTap(x, y) {
        if (available && tabletNavigation.visible) {
            const panelLeft = (tabletScreen.width - tabletNavigation.width) / 2;
            const panelTop = tabletScreen.height - tabletNavigation.height;
            const point = keyboardButton.mapFromItem(tabletNavigation.contentItem,
                x * tabletScreen.width - panelLeft, y * tabletScreen.height - panelTop);
            if (keyboardButton.contains(point)) {
                toggleVirtualKeyboard();
                return;
            }
        }
        tabletPanel.dismissOnEmptyTap(Qt.point(x * tabletPanel.width, y * tabletPanel.height));
    }

    function openDmsLauncher() {
        if (!available || !tabletHomeEnabled || editing || panel || tabletPower.open
            || minimizingWindow || restoringWindow || DesktopWidgetRegistry.editing)
            return;
        PopoutService.closeNotificationCenter();
        PopoutService.closeControlCenter();
        Quickshell.execDetached(["dms", "ipc", "call", "spotlight", "open"]);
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
            if (!hasForegroundApp)
                openDmsLauncher();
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
        active: root.runtimeDir !== "" && root.session !== ""
        path: root.runtimeDir + "/surface11-gest-" + root.session + ".sock"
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
                        root.onObservedTap(message.tap[0], message.tap[1]);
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
        if (IdleService.isShellLocked)
            return IdleService.isSessionLockSecure ? "locked" : "pending";
        if (!tabletMode || !tabletScreen) {
            lockWithDms();
            return "pending";
        }
        tabletPower.open = false;
        tabletLockDeadline.restart();
        tabletLock.locked = true;
        return tabletLockStatus();
    }

    function lockWithDms() {
        usingDuxLockFallback = true;
        IdleService.lockComponent?.lock();
        usingDuxLockFallback = false;
    }

    Timer {
        id: tabletLockDeadline
        interval: 500
        onTriggered: {
            if (tabletLock.secure || IdleService.isShellLocked)
                return;
            tabletLock.locked = false;
            root.lockWithDms();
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

    function saveLayout(nextSlots, nextPins, columns = gridColumns, rows = gridRows) {
        const trimmed = nextSlots.slice();
        while (trimmed.length && !trimmed[trimmed.length - 1])
            trimmed.pop();
        const next = { slots: trimmed, pins: nextPins, columns: columns, rows: rows };
        if (!pluginService?.savePluginData(pluginId, "homeLayout", next))
            return false;
        homeLayout = next;
        return true;
    }

    function tapSlot(index, tile) {
        const app = byId[slots[index]];
        if (!editing) {
            launch(app, tile ? iconBounds(tile.iconBadge) : null);
            return;
        }
        selectedPin = "";
        if (!app) {
            openLibrary(index);
        } else if (selected >= 0 && selected !== index && slots[selected]) {
            const next = slots.slice();
            next[index] = next[selected];
            next[selected] = app.id;
            if (saveLayout(next, pins))
                selected = -1;
        } else {
            selected = selected === index ? -1 : index;
        }
    }

    function openLibrary(slot = -1) {
        if (!editing || dragSource)
            return;
        selected = -1;
        selectedPin = "";
        gridOptionsOpen = false;
        pickerPage = homePage;
        pickerSlot = slot;
        library = true;
        search.forceActiveFocus();
    }

    function addApp(app) {
        if (slots.includes(app.id))
            return;
        const next = slots.slice();
        let index = pickerSlot >= 0 ? pickerSlot : pickerPage * pageSize;
        while (next[index])
            index++;
        putInSlot(next, index, app.id);
        if (!saveLayout(next, pins))
            return;
        homePage = Math.floor(index / pageSize);
        if (pickerSlot >= 0)
            closeLibrary();
    }

    function removeApp(source, index) {
        if (!editing || dragSource)
            return;
        const next = slots.slice();
        const dock = pins.slice();
        const id = source === "dock" ? dock[index] : next[index];
        if (!id)
            return;
        if (source === "dock")
            dock.splice(index, 1);
        else
            next[index] = null;
        if (!saveLayout(next, dock))
            return;
        removedApp = { id: id, source: source, index: index };
        removalTimeout.restart();
        selected = -1;
        selectedPin = "";
    }

    function undoRemoval() {
        const removed = removedApp;
        if (!removed || dragSource)
            return;
        const next = slots.slice();
        const dock = pins.slice();
        if (removed.source === "dock" && !dock.includes(removed.id) && dock.length < dockLimit)
            dock.splice(removed.index, 0, removed.id);
        else if (!(removed.source === "dock" && dock.includes(removed.id)) && !next.includes(removed.id)) {
            const start = removed.source === "home" ? removed.index : homePage * pageSize;
            let index = start;
            while (next[index])
                index++;
            putInSlot(next, index, removed.id);
        }
        if (saveLayout(next, dock))
            removedApp = null;
    }

    Timer {
        id: removalTimeout
        interval: 6500
        onTriggered: root.removedApp = null
    }

    function togglePin(app) {
        if (!app)
            return;
        if (pins.includes(app.id))
            removeApp("dock", pins.indexOf(app.id));
        else if (dockApps.length < dockLimit)
            saveLayout(slots, [...dockApps.map(entry => entry.id), app.id]);
        selectedPin = "";
    }

    function tapPin(app, icon) {
        if (!app)
            return;
        if (!editing) {
            launch(app, iconBounds(icon));
            return;
        }
        selected = -1;
        selectedPin = selectedPin === app.id ? "" : app.id;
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
        pickerSlot = -1;
        query = "";
        if (editing)
            editFocus.forceActiveFocus();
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
            finishMinimizeHandoff();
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

    function publishRotationGate() {
        if (rotationGate.path)
            rotationGate.setText(sessionLocked ? "locked\n" : "unlocked\n");
    }

    FileView {
        id: rotationGate
        path: root.runtimeDir && root.session ? root.runtimeDir + "/surface11-lock-" + root.session : ""
        atomicWrites: true
        printErrors: false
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
        screen: root.tabletScreen
        visible: root.available && root.tabletHomeEnabled && !root.editing
            && !root.hasForegroundApp && !root.panel && !DesktopWidgetRegistry.editing
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Background
        WlrLayershell.namespace: "surface11-tablet-home-wallpaper-input"

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            pressAndHoldInterval: 340
            onPressAndHold: mouse => {
                if (mouse.button === Qt.LeftButton)
                    root.startEditing();
            }
            onClicked: mouse => {
                if (mouse.button === Qt.RightButton)
                    wallpaperMenu.popup();
            }

            Menu {
                id: wallpaperMenu
                MenuItem {
                    text: qsTr("Edit home screen")
                    onTriggered: root.startEditing()
                }
                MenuItem {
                    text: qsTr("Desktop options")
                    visible: CompositorService.desktopContextMenuEnabled
                    height: visible ? implicitHeight : 0
                    onTriggered: PopoutService.desktopContextMenu?.open(root.tabletScreen,
                        wallpaperMenu.x, wallpaperMenu.y, false)
                }
            }
        }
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
        WlrLayershell.keyboardFocus: root.editing ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

        // In desktop-bar mode Hyprland places this surface in the usable area.
        readonly property point outputOrigin: {
            const reserved = root.useDesktopBar ? root.monitor?.lastIpcObject?.reserved : null;
            return Qt.point(reserved?.[0] ?? 0, reserved?.[1] ?? 0);
        }

        readonly property rect gridCutout: {
            const grid = root.appGrid;
            if (!root.editing || !grid?.showGrid || !grid.visible)
                return Qt.rect(0, 0, 0, 0);
            const origin = grid.outputOrigin();
            return Qt.rect(origin.x - outputOrigin.x, origin.y - outputOrigin.y, grid.width, grid.height);
        }

        mask: Region {
            Region { item: wallpaperInput.enabled ? wallpaperInput : null }
            Region {
                intersection: Intersection.Subtract
                x: Math.floor(desktop.gridCutout.x)
                y: Math.floor(desktop.gridCutout.y)
                width: Math.ceil(desktop.gridCutout.width)
                height: Math.ceil(desktop.gridCutout.height)
            }
            Region { item: root.editing && layout.visible ? editToolbar : null }
            Region { item: root.library && layout.visible ? appLibrary : null }
            Region { item: homeDock.visible && layout.visible ? homeDock : null }
            Region { item: removalNotice.visible ? removalNotice : null }
        }

        FocusScope {
            id: editFocus
            anchors.fill: parent
            Keys.onEscapePressed: root.finishEditing()
            // The picker and action bar share this scope so Escape also works while typing.
        }

        MouseArea {
            id: wallpaperInput
            z: -1
            anchors.fill: parent
            enabled: root.editing
            onClicked: {
                if (!root.dragSource)
                    root.finishEditing();
            }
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
            parent: editFocus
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
                        id: pickerTile
                        required property var modelData
                        width: catalog.cellWidth
                        height: catalog.cellHeight
                        app: modelData
                        readonly property int homeSlot: root.slots.indexOf(modelData.id)
                        enabled: homeSlot < 0
                        Accessible.description: homeSlot < 0 ? qsTr("Add to home screen")
                            : Math.floor(homeSlot / root.pageSize) === root.pickerPage
                                ? qsTr("Already on this page") : qsTr("Already on another page")

                        Label {
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 6
                            visible: pickerTile.homeSlot >= 0
                            text: Math.floor(pickerTile.homeSlot / root.pageSize) === root.pickerPage
                                ? qsTr("On this page")
                                : qsTr("Page %1").arg(Math.floor(pickerTile.homeSlot / root.pageSize) + 1)
                            padding: 4
                            color: Theme.surfaceText
                            background: Rectangle { radius: 6; color: Theme.surfaceContainerHigh }
                        }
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
                            enabled: !root.dragSource
                            onClicked: root.openLibrary()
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
                            enabled: !root.dragSource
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

                        Repeater {
                            model: [[5, 3], [6, 2], [6, 3], [6, 4]]
                            HomeButton {
                                required property var modelData
                                text: qsTr("%1×%2").arg(modelData[0]).arg(modelData[1])
                                emphasized: root.gridColumns === modelData[0] && root.gridRows === modelData[1]
                                enabled: !root.dragSource
                                onClicked: root.resizeAppGrid(modelData[0], modelData[1])
                            }
                        }
                    }

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        visible: root.gridOptionsOpen && !root.library
                        enabled: !root.dragSource
                        spacing: 8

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

        Rectangle {
            id: removalNotice
            visible: !!root.removedApp && layout.visible
            parent: editFocus
            anchors.horizontalCenter: parent.horizontalCenter
            y: layout.y + (root.editing ? editToolbar.y : homeDock.y) - height - 8
            width: noticeContent.implicitWidth + 24
            height: noticeContent.implicitHeight + 12
            radius: height / 2
            color: Theme.surfaceContainerHigh
            border.color: Theme.outline

            RowLayout {
                id: noticeContent
                anchors.centerIn: parent
                Label {
                    text: qsTr("Removed %1").arg(root.byId[root.removedApp?.id]?.name ?? "")
                    color: Theme.surfaceText
                    elide: Text.ElideRight
                    Layout.maximumWidth: 240
                }
                HomeButton {
                    text: qsTr("Undo")
                    enabled: !root.dragSource
                    onClicked: root.undoRemoval()
                }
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
            x: root.dragPosition.x - root.dragOffset.x
            y: root.dragPosition.y - root.dragOffset.y
            width: root.dragSize.width
            height: root.dragSize.height
            compact: root.dragCompact
            app: root.dragApp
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
        id: tabletNavigation
        screen: root.tabletScreen
        visible: root.hasForegroundApp && !root.panel && !root.editing && !tabletPower.open
        anchors.bottom: true
        implicitWidth: 328
        implicitHeight: 56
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
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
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
            anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            width: 48
            height: 48
            iconName: "keyboard"
            Accessible.name: qsTr("Toggle Virtual Keyboard")
            onClicked: root.toggleVirtualKeyboard()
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
            visible: root.minimizeAnimating
            width: origin.width
            height: origin.height
            x: origin.x
            y: origin.y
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
            }
        }
        TabletMinimizeEffect {
            anchors.fill: parent
            visible: root.minimizeAnimating
            preview: minimizePreview
            destination: root.minimizeBadge(root.minimizingWindow)
            progress: minimizePreview.progress
            previewOpacity: minimizeSnapshot.status === Image.Ready ? 1 : 0.30
            onArrived: root.minimizeTile(root.minimizingWindow)?.pulseMinimize()
            onFinished: {
                root.finishMinimizeHandoff();
                root.minimizingWindow = null;
                root.minimizeImage = null;
                root.minimizeAnimating = false;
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
        readonly property alias drawerButton: drawerButton
        readonly property bool showDrawer: !editable || !root.editing
        readonly property bool showKeyboard: editable && !root.editing
        readonly property bool showEdit: editable && !root.editing && root.canEditHome
        readonly property bool editingDock: editable && root.editing
        readonly property int pinCells: editingDock ? Math.min(root.dockLimit, root.dockApps.length + 1) : entries.length
        readonly property int count: pinCells + (showDrawer ? 1 : 0) + (showEdit ? 1 : 0) + (showKeyboard ? 1 : 0)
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
            const point = bar.mapFromItem(desktop.contentItem,
                position.x - desktop.outputOrigin.x, position.y - desktop.outputOrigin.y);
            if (point.y < -10 || point.y > height + 10 || point.x < -25 || point.x > width + 25)
                return -1;
            return Math.max(0, Math.min(root.dockLimit - 1, root.dockApps.length, Math.floor((point.x - 10) / (cell + 3))));
        }

        RowLayout {
            id: icons
            anchors.centerIn: parent
            spacing: 3

            Repeater {
                id: pinnedTiles
                model: root.dockLimit
                TabletAppTile {
                    id: dockTile
                    required property int index
                    visible: index < bar.pinCells
                    Layout.preferredWidth: bar.cell
                    Layout.preferredHeight: 58
                    compact: true
                    app: bar.entries[index] ?? null
                    emptyTarget: bar.editingDock && root.dragSource !== ""
                    removeFromDock: true
                    showRemove: wiggle && !!app
                    onRemoveRequested: root.removeApp("dock", root.pins.indexOf(app.id))
                    onAppChanged: {
                        if (!bar.editable || !root.dragSource || !app || app.id === root.dragId)
                            return;
                        const previous = root.previousDragDockApps.findIndex(entry => entry.id === app.id);
                        if (previous >= 0 && previous !== index)
                            slideFrom((previous - index) * (bar.cell + icons.spacing), 0);
                    }
                    selected: bar.editable && (root.dragDockTarget === index || root.selectedPin === app?.id)
                    displaced: bar.editable && root.dragSource !== "" && app?.id === root.dragId
                    wiggle: bar.editable && root.editing && root.dragSource === ""
                    wigglePhase: index % 3
                    onClicked: {
                        if (bar.editable) {
                            root.tapPin(app, iconBadge);
                            return;
                        }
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
                visible: bar.showKeyboard
                Layout.preferredWidth: bar.cell
                Layout.preferredHeight: 58
                iconName: "keyboard"
                Accessible.name: qsTr("Toggle Virtual Keyboard")
                onClicked: root.toggleVirtualKeyboard()
            }

            TabletIconButton {
                id: drawerButton
                visible: bar.showDrawer
                Layout.preferredWidth: bar.cell
                Layout.preferredHeight: 58
                iconName: "apps"
                Accessible.name: qsTr("All apps")
                onClicked: root.openDmsLauncher()
            }
        }
    }

}
