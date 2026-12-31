pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Hyprland
import Quickshell.Hyprland._SurfaceExtensions
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Common
import qs.Services

PanelWindow {
    id: tabletPanel
    required property Item home
    readonly property bool closing: leave.running

    readonly property bool taskMode: home.panel === "overview"
    screen: home.tabletScreen
    visible: home.available && home.panel !== ""
    anchors { top: true; bottom: true; left: true; right: true }
    color: taskMode ? "transparent" : Theme.withAlpha(Theme.surface, 0.96)
    // Window capture geometry is relative to the whole monitor.
    exclusionMode: taskMode ? ExclusionMode.Ignore : ExclusionMode.Normal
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
    property real dragTarget: 0
    property real dragHandoff: 0
    property int entryFrames: 0
    property int exitFrames: 0
    property string queuedFlightSettle: ""
    readonly property real dragProgress: dragTarget * dragHandoff
    property real settleFromCover: 0
    property rect settleStart
    property rect settleTarget
    property real settleProgress: 0
    property real settleFromOpacity: 0
    property bool minimizeStarted: false

    readonly property real workspaceStripHeight: height / 3
    property real workspaceReveal: 0
    property real workspaceTransfer: 0
    property var workspaceFlights: []
    property int workspaceRevealTarget: 0
    property bool workspacePulling: false
    property bool workspaceCommit: false
    readonly property bool returningToOverview: workspaceCommit && workspaceRevealTarget === 0 && !home.workspaceMode
    property var priorWorkspaceFrames: ({})
    property real workspaceReflow: 1
    property var displayedWorkspaceId: null
    property var workspaceSwitchScroll: null
    onWorkspaceTransferChanged: {
        if (workspaceSwitchScroll)
            workspaceStrip.contentX = workspaceSwitchScroll.from
                + (workspaceSwitchScroll.to - workspaceSwitchScroll.from) * workspaceTransfer;
    }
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
        if (workspaceRecover.running || workspaceTransferMotion.running || workspaceReflowMotion.running || movingWindow)
            return;
        if (distance === null) {
            if (workspacePulling)
                finishWorkspaceReveal(home.workspaceMode);
            return;
        }
        if ((distance < 0) !== home.workspaceMode)
            return;
        if (!workspacePulling) {
            workspacePulling = true;
            if (!home.workspaceMode)
                Qt.callLater(centerWorkspaceStrip);
        }
        const start = home.workspaceMode ? 0.02 : 0.015;
        const progress = Math.min(1, Math.max(0, Math.abs(distance) - start)
            * height / Math.max(1, workspaceStripHeight));
        workspaceReveal = home.workspaceMode ? 1 - progress : progress;
    }

    function finishWorkspaceReveal(entering) {
        if (!taskMode || flightPhase || workspaceRecover.running || workspaceTransferMotion.running || workspaceReflowMotion.running)
            return;
        workspacePulling = false;
        workspaceRevealTarget = entering ? 1 : 0;
        workspaceCommit = entering !== home.workspaceMode;
        const remaining = Math.abs(workspaceRevealTarget - workspaceReveal);
        if (remaining < 0.005) {
            workspaceReveal = workspaceRevealTarget;
            finishWorkspaceSettle();
        } else {
            workspaceRecover.duration = Math.round(120 + 150 * remaining);
            workspaceRecover.settle(workspaceReveal, workspaceRevealTarget);
        }
    }

    function finishWorkspaceSettle() {
        if (!workspaceCommit)
            return;
        if (workspaceRevealTarget === 0) {
            changeWorkspaceMode(false);
            return;
        }
        taskGrid.forceLayout();
        workspaceStrip.forceLayout();
        centerWorkspaceStrip();
        workspaceStrip.forceLayout();
        const flights = [];
        const foregroundAddress = home.surfaceWindow()?.address;
        const activeWorkspaceId = home.monitor?.activeWorkspace?.id;
        for (let i = 0; i < taskGrid.count; i++) {
            const card = taskGrid.itemAtIndex(i);
            if (!card?.modelData || card.modelData.address === foregroundAddress
                || card.modelData.workspace?.id === activeWorkspaceId)
                continue;
            const source = card.previewItem;
            const target = workspacePreviewBounds(card.modelData);
            if (!source || !target || target.width <= 0 || target.height <= 0)
                continue;
            const origin = source.mapToItem(contentItem, 0, 0, source.width, source.height);
            flights.push({ window: card.modelData, origin: origin, target: target });
        }
        workspaceFlights = flights;
        changeWorkspaceMode(true);
        if (flights.length > 0)
            workspaceTransferMotion.restart();
        else
            finishWorkspaceTransfer();
    }

    function finishWorkspaceTransfer() {
        workspaceSwitchScroll = null;
        workspaceFlights = [];
        workspaceTransfer = 0;
        workspaceCommit = false;
    }

    TabletMotion {
        id: workspaceRecover
        target: tabletPanel
        property: "workspaceReveal"
        onFinished: tabletPanel.finishWorkspaceSettle()
    }

    TabletMotion {
        id: workspaceTransferMotion
        target: tabletPanel
        property: "workspaceTransfer"
        from: 0
        to: 1
        duration: 310
        onFinished: tabletPanel.finishWorkspaceTransfer()
    }

    ListModel {
        id: taskCards
        dynamicRoles: true
    }

    property var taskWindowOrder: []
    property var pendingClosures: ({})

    function closeTask(window) {
        const address = window.address;
        const pending = Object.assign({}, pendingClosures);
        pending[address] = Date.now() + 900;
        pendingClosures = pending;
        syncTaskCards();
        if (window.wayland)
            window.wayland.close();
        else
            HyprlandService.closeWindow(address);
    }

    Timer {
        interval: 100
        repeat: true
        running: Object.keys(tabletPanel.pendingClosures).length > 0
        onTriggered: {
            const pending = {};
            const now = Date.now();
            for (const [address, deadline] of Object.entries(tabletPanel.pendingClosures)) {
                if (deadline > now)
                    pending[address] = deadline;
            }
            if (Object.keys(pending).length !== Object.keys(tabletPanel.pendingClosures).length) {
                tabletPanel.pendingClosures = pending;
                tabletPanel.syncTaskCards();
            }
        }
    }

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
        const windows = taskMode ? Array.from(home.overviewWindows)
            .filter(window => !pendingClosures[window.address]).sort((a, b) =>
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
        const activeId = home.monitor?.activeWorkspace?.id;
        for (let i = 0; activeId !== undefined && i < taskGrid.count; i++) {
            const card = taskGrid.itemAtIndex(i);
            if (card?.modelData?.workspace?.id === activeId)
                frames[card.modelData.address] = card.previewItem.mapToItem(tabletPanel.contentItem,
                    0, 0, card.previewItem.width, card.previewItem.height);
        }
        if (!enabled) {
            for (const window of home.windows) {
                if (frames[window.address])
                    continue;
                const thumbnail = workspacePreviewBounds(window);
                const height = workspaceStrip.desktopHeight * 0.5;
                const width = height * taskGrid.screenAspect;
                const workspace = home.workspaces.findIndex(item => item.id === window.workspace?.id);
                const offset = workspace < 0 ? (tabletPanel.width - width) / 2
                    : workspaceStrip.x + workspace * (workspaceStrip.tileWidth + workspaceStrip.spacing)
                        - workspaceStrip.contentX + (workspaceStrip.tileWidth - width) / 2;
                frames[window.address] = thumbnail ?? Qt.rect(
                    Math.max(-width, Math.min(tabletPanel.width, offset)), workspaceStrip.y, width, height);
            }
        }
        priorWorkspaceFrames = frames;
        workspaceReflowMotion.stop();
        workspaceReflow = 0;
        home.workspaceMode = enabled;
        syncTaskCards();
        taskGrid.forceLayout();
        taskGrid.positionViewAtBeginning();
        workspaceReflowMotion.start();
    }

    TabletMotion {
        id: workspaceReflowMotion
        target: tabletPanel
        property: "workspaceReflow"
        from: 0; to: 1; duration: 310
        onFinished: {
            if (tabletPanel.returningToOverview)
                tabletPanel.workspaceCommit = false;
            tabletPanel.priorWorkspaceFrames = ({});
        }
    }

    function workspacePreviewBounds(window) {
        const index = home.workspaces.findIndex(workspace => workspace.id === window?.workspace?.id);
        const tile = index < 0 ? null : workspaceStrip.itemAtIndex(index);
        const preview = tile?.appPreview(window);
        if (!preview)
            return null;
        return preview.mapToItem(tabletPanel.contentItem, 0, 0, preview.width, preview.height);
    }

    function centerWorkspaceStrip() {
        const index = home.workspaces.findIndex(workspace => workspace.id === home.monitor?.activeWorkspace?.id);
        if (index >= 0 && workspaceStrip.visible) {
            workspaceStrip.cancelFlick();
            workspaceStrip.forceLayout();
            workspaceStrip.positionViewAtIndex(index, ListView.Contain);
            const tile = workspaceStrip.itemAtIndex(index);
            if (tile)
                workspaceStrip.contentX = tile.x - workspaceStrip.leftMargin;
        }
        return index;
    }

    function animateWorkspaceSwitch() {
        const nextId = home.monitor?.activeWorkspace?.id ?? null;
        if (!taskMode || !home.workspaceMode || nextId === displayedWorkspaceId)
            return;

        if (workspaceTransferMotion.running) {
            workspaceTransferMotion.stop();
            finishWorkspaceTransfer();
        }
        const previousIndex = home.workspaces.findIndex(workspace => workspace.id === displayedWorkspaceId);
        const nextIndex = home.workspaces.findIndex(workspace => workspace.id === nextId);
        workspaceStrip.cancelFlick();
        taskGrid.cancelFlick();
        const startX = workspaceStrip.contentX;
        const flights = [];

        if (previousIndex >= 0) {
            // Measure thumbnails in strip coordinates even when their tile was scrolled away.
            workspaceStrip.positionViewAtIndex(previousIndex, ListView.Contain);
            workspaceStrip.forceLayout();
            for (let i = 0; i < taskGrid.count; i++) {
                const card = taskGrid.itemAtIndex(i);
                const preview = card?.previewItem;
                if (!preview)
                    continue;
                const origin = preview.mapToItem(contentItem, 0, 0, preview.width, preview.height);
                if (origin.x >= width || origin.x + origin.width <= 0)
                    continue;
                const thumbnail = workspacePreviewBounds(card.modelData);
                if (thumbnail && thumbnail.width > 0 && thumbnail.height > 0) {
                    const target = Qt.rect(thumbnail.x + workspaceStrip.contentX,
                        thumbnail.y, thumbnail.width, thumbnail.height);
                    flights.push({ window: card.modelData, origin, target });
                }
            }
        }

        syncTaskCards();
        taskGrid.forceLayout();
        taskGrid.positionViewAtBeginning();
        workspaceStrip.contentX = startX;
        centerWorkspaceStrip();
        workspaceStrip.forceLayout();
        const endX = workspaceStrip.contentX;
        for (const flight of flights) {
            const target = flight.target;
            flight.target = Qt.rect(target.x - endX, target.y, target.width, target.height);
        }

        if (nextIndex >= 0) {
            for (let i = 0; i < taskGrid.count; i++) {
                const card = taskGrid.itemAtIndex(i);
                const preview = card?.previewItem;
                if (!preview)
                    continue;
                const target = card.previewFrame();
                if (target.x >= width || target.x + target.width <= 0)
                    continue;
                const thumbnail = workspacePreviewBounds(card.modelData);
                if (thumbnail && thumbnail.width > 0 && thumbnail.height > 0) {
                    const origin = Qt.rect(thumbnail.x + endX - startX,
                        thumbnail.y, thumbnail.width, thumbnail.height);
                    flights.push({ window: card.modelData, origin, target, incoming: true });
                }
            }
        }

        workspaceStrip.contentX = startX;
        workspaceSwitchScroll = { from: startX, to: endX };
        displayedWorkspaceId = nextId;
        workspaceFlights = flights;
        workspaceTransferMotion.restart();
    }

    function windowInWorkspaceFlight(window) {
        return workspaceFlights.some(flight => flight.window.address === window?.address);
    }

    function beginWindowMove(window, preview, point) {
        if (!home.workspaceMode || movingWindow || flightPhase || workspaceSwitchScroll || workspaceInsertProcess.running)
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
        const nodes = home.workspaces.filter(workspace => workspace.id >= id).sort((a, b) => b.id - a.id);
        if (!dragged || !nodes.length || nodes[nodes.length - 1].id !== id)
            return null;
        const allWorkspaces = Array.from(Hyprland.workspaces.values);
        const occupiedElsewhere = target => allWorkspaces.some(workspace => workspace.id === target
            && workspace.monitor?.id !== home.monitor?.id);
        if (occupiedElsewhere(id) || nodes.some(workspace => occupiedElsewhere(workspace.id + 1)))
            return null;
        const moves = [];
        for (const workspace of nodes) {
            for (const window of home.windows) {
                if (window !== dragged && window.workspace?.id === workspace.id)
                    moves.push({ window: window.address, destination: workspace.id + 1 });
            }
        }
        moves.push({ window: dragged.address, destination: id });
        const active = home.monitor?.activeWorkspace?.id ?? -1;
        return { moves, focus: active >= id ? active + 1 : active };
    }

    function handleWorkspaceInsertion(id, dragged) {
        const plan = workspaceInsertionPlan(id, dragged);
        if (!plan || workspaceInsertProcess.running)
            return false;
        const actions = [`hl.dispatch(hl.dsp.focus({monitor=${HyprlandService.luaString(home.monitor.name)}}))`];
        for (const move of plan.moves) {
            const window = HyprlandService.luaString(HyprlandService.windowSelector(move.window));
            actions.push(`hl.dispatch(hl.dsp.window.move({workspace=${move.destination},window=${window},follow=false}))`);
        }
        if (plan.focus > 0 && plan.focus !== home.monitor.activeWorkspace?.id)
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
            for (let i = 0; i + 1 < home.workspaces.length; i++) {
                const left = workspaceStrip.itemAtIndex(i);
                if (!left || left.modelData.id <= 0 || home.workspaces[i + 1].id <= left.modelData.id)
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
            const right = home.workspaces[left + 1];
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
        if (flightPhase || leave.running || workspaceSwitchScroll)
            return;
        if (!window?.wayland || !home.canCaptureOverviewWindows) {
            home.activateWindow(window);
            home.dismissPanel();
            return;
        }
        enter.stop();
        panelContent.sheetOpacity = 1;
        sheetOffset.y = 0;
        overviewCard = preview;
        overviewStart = home.windowGeometry(window);
        settleFromOpacity = 1;
        settleProgress = 0;
        flightPhase = "open";
        home.overviewWindow = window;
        home.activateWindow(window);
        openDeadline.restart();
        startOpenMotion();
    }

    function startOpenMotion() {
        if (flightPhase !== "open" || !flightReady || overviewMotion.running || exitFrames > 0)
            return;
        openDeadline.stop();
        overviewStart = home.windowGeometry(home.overviewWindow);
        overviewMotion.restart();
    }
    readonly property bool flightReady: !!overviewPreview.item?.hasContent
    onFlightReadyChanged: {
        if (flightReady && flightPhase === "drag" && !home.overviewBackgroundHidden && entryFrames === 0)
            entryFrames = 3;
        if (entryFrames > 0)
            contentItem.Window.window?.update();
        startOpenMotion();
    }
    readonly property real flightCover: flightPhase === "drag" ? dragProgress
        : flightPhase === "return" ? settleFromCover * (1 - settleProgress)
        : flightPhase === "overview" ? settleFromCover + (1 - settleFromCover) * settleProgress : 1
    readonly property real overviewOpacity: flightPhase === "drag" ? 0
        : flightPhase === "overview" ? settleFromOpacity + (1 - settleFromOpacity) * settleProgress
        : flightPhase ? settleFromOpacity * (1 - settleProgress) : 1

    function beginOverviewFlight(window) {
        if (!window?.wayland || !home.canCaptureOverviewWindows)
            return false;
        overviewStart = home.windowGeometry(window);
        dragTarget = 0;
        dragHandoff = 0;
        flightPhase = "drag";
        home.overviewWindow = window;
        home.presentOverview(window, true);
        return true;
    }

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
        if (distance < 0 || !home.available || home.editing || home.dragSource || home.minimizingWindow || home.restoringWindow)
            return;
        if (!flightPhase && !home.panel) {
            if (PopoutService.notificationCenterPopout?.shouldBeVisible
                || PopoutService.controlCenterPopout?.shouldBeVisible)
                return;
            if (!beginOverviewFlight(home.surfaceWindow()))
                return;
        }
        if (flightPhase === "drag")
            dragTarget = 1 - Math.exp(-Math.max(0, distance) / 0.25);
    }

    function settleFlight(phase) {
        if (flightPhase === "drag" && !home.overviewBackgroundHidden) {
            if (phase === "return") {
                home.dismissPanel();
            } else {
                queuedFlightSettle = phase;
                entryDeadline.restart();
            }
            return;
        }
        const preview = overviewPreview.item;
        if (!flightReady || !preview || (phase === "overview" && !overviewCard)) {
            const window = home.overviewWindow;
            clearFlight();
            if (phase === "overview")
                enter.restart();
            else {
                home.dismissPanel();
                if (phase === "minimize" && window)
                    home.minimizeWindow(window);
            }
            return;
        }
        settleStart = preview.bounds;
        companionStart = preview.companionBounds;
        companionStartOpacity = preview.companionOpacity;
        settleFromCover = flightCover;
        dragEntrance.stop();
        settleFromOpacity = overviewOpacity;
        settleProgress = 0;
        settleTarget = overviewStart;
        if (phase === "minimize")
            home.revealMinimizeTarget(home.overviewWindow);
        flightPhase = phase;
        if (phase === "minimize") {
            home.prepareMinimizeHandoff(home.overviewWindow, () => {
                minimizeStarted = true;
                overviewMotion.restart();
            });
        } else {
            overviewMotion.restart();
        }
    }

    function iconWindowBounds(window, center, size) {
        const scale = size / Math.max(1, window.width, window.height);
        const width = window.width * scale;
        const height = window.height * scale;
        return Qt.rect(center.x - width / 2, center.y - height / 2, width, height);
    }

    function clearFlight() {
        if (flightPhase === "minimize")
            home.finishMinimizeHandoff();
        minimizeStarted = false;
        entryDeadline.stop();
        entryFrames = 0;
        exitFrames = 0;
        queuedFlightSettle = "";
        dragEntrance.stop();
        overviewMotion.stop();
        openDeadline.stop();
        home.overviewWindow = null;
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
            || workspaceTransferMotion.running || workspaceReflowMotion.running || leave.running)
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
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad | PointerDevice.Stylus
        gesturePolicy: TapHandler.DragThreshold
        onTapped: point => {
            const local = tabletPanel.contentItem.mapFromItem(null, point.scenePosition.x, point.scenePosition.y);
            tabletPanel.dismissOnEmptyTap(local);
        }
    }

    function dismissAnimated() {
        if (leave.running || flightPhase)
            return;
        if (home.panel === "overview" && home.canCaptureOverviewWindows) {
            const foreground = home.overviewBackgroundWindow;
            const window = foreground && foreground.workspace?.id === home.monitor?.activeWorkspace?.id
                ? foreground : home.surfaceWindow();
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
        target: home
        function onAvailableChanged() {
            if (!home.available && home.panel)
                home.dismissPanel();
        }
        function onOverviewWindowsChanged() {
            if (!home.workspaceMode || (home.monitor?.activeWorkspace?.id ?? null) === tabletPanel.displayedWorkspaceId)
                tabletPanel.syncTaskCards();
            else
                Qt.callLater(tabletPanel.animateWorkspaceSwitch);
        }

        function onWorkspaceModeChanged() {
            tabletPanel.displayedWorkspaceId = home.monitor?.activeWorkspace?.id ?? null;
            taskGrid.cancelFlick();
            Qt.callLater(() => {
                taskGrid.positionViewAtBeginning();
                tabletPanel.centerWorkspaceStrip();
            });
        }

        function onPanelChanged() {
            tabletPanel.taskWindowOrder = tabletPanel.taskMode
                ? home.rankOverviewWindows(home.windows).map(window => window.address) : [];
            tabletPanel.syncTaskCards();
            if (!tabletPanel.taskMode) {
                tabletPanel.clearWindowMove();
                workspaceRecover.stop();
                tabletPanel.workspaceReveal = 0;
                workspaceTransferMotion.stop();
                workspaceReflowMotion.stop();
                tabletPanel.finishWorkspaceTransfer();
                tabletPanel.workspaceReflow = 1;
                tabletPanel.priorWorkspaceFrames = ({});
                tabletPanel.workspacePulling = false;
            }
            leave.stop();
            enter.stop();
            if (home.panel === "overview" && home.overviewWindow) {
                panelContent.sheetOpacity = 1;
                sheetOffset.y = 0;
                Qt.callLater(() => {
                    if (!home.overviewWindow || home.panel !== "overview")
                        return;
                    const index = tabletPanel.taskCardIndex(home.overviewWindow);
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
                home.overviewBackgroundHidden = false;
                if (home.panel)
                    enter.restart();
                if (tabletPanel.taskMode) {
                    Qt.callLater(() => {
                        if (!tabletPanel.taskMode)
                            return;
                        taskGrid.forceLayout();
                        taskGrid.positionViewAtBeginning();
                    });
                }
            }
        }
    }

    Connections {
        target: home.monitor
        function onActiveWorkspaceChanged() {
            Qt.callLater(tabletPanel.animateWorkspaceSwitch);
        }
    }

    Timer {
        interval: 22
        repeat: true
        running: !!tabletPanel.movingWindow && !tabletPanel.moveSettling
            && workspaceStrip.contentWidth + workspaceStrip.leftMargin + workspaceStrip.rightMargin > workspaceStrip.width
        onTriggered: {
            const p = workspaceStrip.mapFromItem(tabletPanel.contentItem, tabletPanel.movePointer.x, tabletPanel.movePointer.y);
            if (p.y < 0 || p.y > workspaceStrip.height || p.x < 0 || p.x > workspaceStrip.width)
                return;
            const edge = 38;
            const step = p.x < edge ? -9 : p.x > workspaceStrip.width - edge ? 9 : 0;
            if (step) {
                const start = workspaceStrip.originX - workspaceStrip.leftMargin;
                const end = workspaceStrip.originX + workspaceStrip.contentWidth + workspaceStrip.rightMargin - workspaceStrip.width;
                workspaceStrip.contentX = Math.max(start, Math.min(end, workspaceStrip.contentX + step));
                tabletPanel.updateDropWorkspace();
            }
        }
    }

    // Fade the backdrop over the workspace after excluding the live foreground window.
    property PanelWindow overviewBackdrop: PanelWindow {
        screen: home.tabletScreen
        id: backdrop
        visible: tabletPanel.visible && tabletPanel.taskMode && !tabletPanel.minimizeStarted
        anchors { top: true; bottom: true; left: true; right: true }
        exclusionMode: ExclusionMode.Ignore
        color: cover > 0 ? Theme.withAlpha(Theme.surface, 0.38) : "transparent"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "surface11-tablet-overview-backdrop"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        mask: Region {}

        HyprlandWindow.opacity: cover
        readonly property real cover: {
            if (!tabletPanel.taskMode || tabletPanel.minimizeStarted || tabletPanel.exitFrames > 0)
                return 0;
            switch (tabletPanel.flightPhase) {
            case "minimize":
                return tabletPanel.settleFromCover;
            case "drag":
            case "return":
            case "overview":
                return home.overviewBackgroundHidden && tabletPanel.flightReady ? tabletPanel.flightCover : 0;
            case "open": {
                const fade = Math.max(0, (tabletPanel.settleProgress - 0.35) / 0.65);
                return 1 - fade * fade * (3 - 2 * fade);
            }
            default:
                return panelContent.sheetOpacity;
            }
        }
    }

    ColumnLayout {
        id: panelContent
        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; bottom: parent.bottom; topMargin: 24; bottomMargin: 36 }
        width: home.homeWidth(parent.width, parent.height)
        spacing: 14
        property real sheetOpacity: 1
        opacity: sheetOpacity * tabletPanel.overviewOpacity
        enabled: !leave.running && !home.overviewWindow
        focus: home.panel === "overview"
        Keys.onEscapePressed: tabletPanel.dismissAnimated()
        transform: Translate { id: sheetOffset }

        ParallelAnimation {
            id: enter
            NumberAnimation {
                target: panelContent; property: "sheetOpacity"
                from: 0; to: 1; duration: home.panel === "overview" ? 300 : 175
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: sheetOffset; property: "y"
                from: home.panel === "overview" ? 14 : 20; to: 0
                duration: home.panel === "overview" ? 300 : 270
                easing.type: home.panel === "overview" ? Easing.OutCubic : Easing.OutQuart
            }
        }

        ParallelAnimation {
            id: leave
            NumberAnimation {
                target: panelContent; property: "sheetOpacity"; to: 0
                duration: home.panel === "overview" ? 260 : 145
                easing.type: Easing.InQuad
            }
            NumberAnimation {
                target: sheetOffset; property: "y"; to: home.panel === "overview" ? 0 : 14; duration: 145
                easing.type: Easing.InQuad
            }
            onFinished: home.dismissPanel()
        }

        Item {
            id: taskViewport
            readonly property real sideInset: Math.max(0, (tabletPanel.width - panelContent.width) / 2)
            visible: tabletPanel.taskMode
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: -sideInset
            Layout.rightMargin: -sideInset
            clip: !tabletPanel.workspaceCommit && taskGrid.workspaceShift === 0

            GridView {
                id: taskGrid

                readonly property bool portrait: tabletPanel.height > tabletPanel.width
                readonly property int rows: portrait && tabletPanel.height >= 880 ? 3 : 2
                readonly property real screenAspect: Math.max(1, tabletPanel.width) / Math.max(1, tabletPanel.height)
                readonly property real cardInset: portrait ? 7 : 10
                readonly property real normalViewportHeight: Math.max(1,
                    panelContent.height)
                readonly property real normalCellHeight: Math.max(1, Math.floor(normalViewportHeight / rows))
                readonly property real normalPreviewHeight: Math.max(1, normalCellHeight - 2 * cardInset - 30)
                readonly property real previewHeight: home.workspaceMode ? workspaceStrip.desktopHeight : normalPreviewHeight
                readonly property real previewWidth: previewHeight * screenAspect
                readonly property real workspaceShift: (tabletPanel.height - workspaceStrip.restingY)
                    * ((home.workspaceMode ? 1 : 0) - tabletPanel.workspaceReveal)
                readonly property real transitionProgress: tabletPanel.flightPhase === "overview"
                    ? 1 - tabletPanel.overviewOpacity : 0
                readonly property real transitionGap: 36 * transitionProgress

                anchors { top: parent.top; left: parent.left; right: parent.right }
                height: home.workspaceMode ? taskViewport.height : normalViewportHeight
                transform: Translate { y: taskGrid.workspaceShift }
                leftMargin: home.workspaceMode ? 0 : taskViewport.sideInset
                rightMargin: home.workspaceMode ? 0 : taskViewport.sideInset
                flow: home.workspaceMode ? GridView.FlowLeftToRight : GridView.FlowTopToBottom
                cellWidth: previewWidth + 2 * cardInset
                cellHeight: previewHeight + 2 * cardInset + 30
                model: taskCards
                layoutDirection: Qt.RightToLeft
                verticalLayoutDirection: GridView.BottomToTop
                displaced: Transition {
                    enabled: tabletPanel.taskMode && !tabletPanel.workspaceCommit && !tabletPanel.workspaceSwitchScroll
                        && (!home.workspaceMode
                            || (home.monitor?.activeWorkspace?.id ?? null) === tabletPanel.displayedWorkspaceId)
                        && !workspaceRecover.running
                        && !workspaceReflowMotion.running
                    TabletMotion { properties: "x,y"; duration: 320 }
                }
                interactive: !tabletPanel.movingWindow && !tabletPanel.workspacePulling && !workspaceRecover.running
                    && !workspaceTransferMotion.running && !tabletPanel.workspaceSwitchScroll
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
                    readonly property real previewWidth: home.windowPreviewWidth(modelData, preview.captureSize,
                        taskGrid.previewWidth, taskGrid.previewHeight)
                    width: taskGrid.cellWidth
                    height: taskGrid.cellHeight
                    z: closeSwipe.active || closing ? 2 : 1

                    function previewFrame() {
                        return card.mapToItem(tabletPanel.contentItem, (width - previewWidth) / 2, taskGrid.cardInset + 30,
                            previewWidth, taskGrid.previewHeight);
                    }

                    function containsCardPoint(point) {
                        return tabletPanel.containsOverviewPoint(preview, point);
                    }

                    function open() {
                        if (!closing && modelData)
                            tabletPanel.openCard(modelData, preview);
                    }

                    function close(velocity) {
                        if (home.workspaceMode || closing || !modelData)
                            return;
                        taskGrid.cancelFlick();
                        closing = true;
                        // Bottom-to-top grid cells can have negative model coordinates.
                        const bottom = cardSurface.mapToItem(taskViewport, 0, cardSurface.height).y;
                        const target = displacement - Math.max(0, bottom + 24);
                        flyAway.settle(displacement, target, Math.min(0, velocity));
                    }

                    TabletMotion {
                        id: returnCard
                        target: card
                        property: "displacement"
                        duration: 220
                    }

                    TabletMotion {
                        id: flyAway
                        target: card
                        property: "displacement"
                        duration: 265
                        onFinished: {
                            if (card.modelData)
                                tabletPanel.closeTask(card.modelData);
                        }
                    }

                    Item {
                        id: cardSurface
                        anchors.fill: parent
                        anchors.margins: taskGrid.cardInset
                        readonly property bool inFlight: !!tabletPanel.flightPhase
                            && (card.modelData === home.overviewWindow || card.modelData === tabletPanel.companionWindow)
                        readonly property real edgeScale: inFlight ? 1
                            : Math.max(0.75, 1 - 2 * taskGrid.transitionGap / Math.max(1, taskGrid.width))
                        readonly property real cardCenter: card.x - taskGrid.contentX + card.width / 2
                        readonly property rect frame: {
                            // Position depends on both the layout and the scrolling viewport.
                            const layout = taskGrid.contentX + taskGrid.contentY + taskGrid.y
                                + taskGrid.workspaceShift + card.x + card.y;
                            return card.previewFrame();
                        }
                        readonly property var previousFrame: tabletPanel.priorWorkspaceFrames[card.modelData?.address]
                        readonly property var arrivalFrame: previousFrame
                        readonly property real arrival: previousFrame ? 1 - tabletPanel.workspaceReflow : 0
                        readonly property real arrivalScale: arrivalFrame
                            ? Math.min(arrivalFrame.width / Math.max(1, frame.width), arrivalFrame.height / Math.max(1, frame.height)) : 1
                        readonly property real previewScale: 1 + (arrivalScale - 1) * arrival

                        scale: previewScale * edgeScale
                        transform: Translate {
                            x: (cardSurface.inFlight ? 0
                                : (taskGrid.width / 2 - cardSurface.cardCenter) * (1 - cardSurface.edgeScale)
                                    - (home.workspaceMode ? 0 : taskGrid.width * 0.07 * taskGrid.transitionProgress))
                                + (cardSurface.arrivalFrame ? cardSurface.arrival * (cardSurface.arrivalFrame.x
                                    + cardSurface.arrivalFrame.width / 2 - cardSurface.frame.x - cardSurface.frame.width / 2) : 0)
                            y: card.displacement + (1 - cardSurface.previewScale)
                                * (preview.y + preview.height / 2 - cardSurface.height / 2)
                                + (cardSurface.arrivalFrame ? cardSurface.arrival * (cardSurface.arrivalFrame.y
                                + cardSurface.arrivalFrame.height / 2 - cardSurface.frame.y - cardSurface.frame.height / 2) : 0)
                        }
                        opacity: !home.workspaceMode && !previousFrame ? tabletPanel.workspaceReflow : 1

                        ColumnLayout {
                            anchors.fill: parent
                            spacing: 2

                            RowLayout {
                                id: appLabel
                                opacity: tabletPanel.workspaceSwitchScroll
                                    && tabletPanel.windowInWorkspaceFlight(card.modelData)
                                    ? tabletPanel.workspaceTransfer : 1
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
                                    source: home.windowIcon(card.modelData)
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: home.windowName(card.modelData)
                                    elide: Text.ElideRight
                                    color: "#ffffff"
                                    style: Text.Outline
                                    styleColor: "#88000000"
                                    font.pixelSize: 16
                                    font.weight: Font.DemiBold
                                }
                            }

                            WindowThumbnail {
                                home: tabletPanel.home
                                id: preview
                                window: card.modelData
                                crop: true
                                opacity: (tabletPanel.workspaceSwitchScroll && tabletPanel.windowInWorkspaceFlight(window))
                                    || (home.overviewWindow === card.modelData && tabletPanel.flightReady)
                                    || (tabletPanel.companionWindow === card.modelData && overviewPreview.item?.companionReady)
                                    || (tabletPanel.movingWindow === card.modelData && movePreview.item?.hasContent) ? 0 : 1
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: card.previewWidth
                                Layout.preferredHeight: taskGrid.previewHeight
                                Layout.maximumHeight: taskGrid.previewHeight
                                radius: home.previewRadius
                                scale: home.workspaceMode && moveArea.pressed
                                    && (!tabletPanel.movingWindow || tabletPanel.movingWindow === card.modelData) ? 1.075 : 1
                                Behavior on scale {
                                    NumberAnimation { duration: 145; easing.type: Easing.OutCubic }
                                }

                                TapHandler {
                                    enabled: !home.workspaceMode
                                    onTapped: card.open()
                                }

                                MouseArea {
                                    id: moveArea
                                    anchors.fill: parent
                                    enabled: home.workspaceMode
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
                                    enabled: !home.workspaceMode && !card.closing
                                    target: null
                                    xAxis.enabled: false
                                    property real startDisplacement: 0
                                    property real swipeVelocity: 0
                                    property double lastMovement: 0

                                    function trackSwipe() {
                                        if (active) {
                                            card.displacement = Math.min(0, startDisplacement
                                                + centroid.scenePosition.y - centroid.scenePressPosition.y);
                                            swipeVelocity = centroid.velocity.y;
                                            lastMovement = Date.now();
                                        }
                                    }
                                    onCentroidChanged: trackSwipe()
                                    onActiveChanged: trackSwipe()

                                    onGrabChanged: transition => {
                                        if (transition === PointerDevice.GrabExclusive) {
                                            returnCard.stop();
                                            startDisplacement = card.displacement;
                                            swipeVelocity = 0;
                                            lastMovement = 0;
                                        } else if (transition === PointerDevice.UngrabExclusive) {
                                            const velocity = Date.now() - lastMovement < 100 ? swipeVelocity : 0;
                                            if (card.displacement < -Math.min(72, preview.height * 0.32))
                                                card.close(velocity);
                                            else
                                                returnCard.settle(card.displacement, 0, velocity);
                                        } else if (transition === PointerDevice.CancelGrabExclusive) {
                                            returnCard.settle(card.displacement, 0);
                                        }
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
            // Keep the workspace-mode card positions fixed while the strip slides away.
            Layout.preferredHeight: Math.max(0, panelContent.y + panelContent.height
                - (home.workspaceMode ? workspaceStrip.restingY : workspaceStrip.y))
            visible: taskGrid.visible && (home.workspaceMode || workspaceStrip.y < tabletPanel.height)
        }
    }
    Item {
        anchors.fill: parent
        clip: true
        visible: tabletPanel.taskMode
        opacity: panelContent.opacity

        ListView {
            id: workspaceStrip
            anchors { left: parent.left; right: parent.right }
            readonly property real bottomInset: 12
            readonly property real restingY: parent.height - height - bottomInset
            y: parent.height + (restingY - parent.height) * tabletPanel.workspaceReveal
            height: desktopHeight + labelHeight + 3
            readonly property real labelHeight: 22
            readonly property real desktopHeight: Math.max(1, Math.min(tabletPanel.workspaceStripHeight - bottomInset - labelHeight - 3,
                width / taskGrid.screenAspect, taskGrid.normalPreviewHeight * 0.96))
            readonly property real tileWidth: desktopHeight * taskGrid.screenAspect
            // The first app card occupies the rightmost grid cell in workspace mode.
            readonly property Item leadingApp: taskGrid.currentIndex === 0 ? taskGrid.currentItem : taskGrid.itemAtIndex(0)
            readonly property real appWidth: tabletPanel.home.workspaceMode && leadingApp
                ? leadingApp.previewWidth : tileWidth
            readonly property real alignedRightEdge: width - taskGrid.cardInset - (tileWidth - appWidth) / 2
            leftMargin: Math.max(0, alignedRightEdge - tileWidth)
            rightMargin: width - alignedRightEdge
            onLeftMarginChanged: {
                if (tabletPanel.home.workspaceMode && !moving && !tabletPanel.movingWindow
                    && !tabletPanel.workspaceSwitchScroll
                    && (home.monitor?.activeWorkspace?.id ?? null) === tabletPanel.displayedWorkspaceId) {
                    Qt.callLater(() => {
                        if (tabletPanel.home.workspaceMode && !tabletPanel.workspaceSwitchScroll)
                            tabletPanel.centerWorkspaceStrip();
                    });
                }
            }
            orientation: ListView.Horizontal
            spacing: 12
            clip: true
            interactive: !tabletPanel.movingWindow && !tabletPanel.workspacePulling && !workspaceRecover.running
                && !workspaceTransferMotion.running && !tabletPanel.workspaceSwitchScroll
            boundsBehavior: Flickable.DragAndOvershootBounds
            flickDeceleration: 1150
            model: tabletPanel.taskMode ? [...home.workspaces, null] : []

            delegate: Item {
                id: workspaceTile
                required property var modelData
                required property int index
                readonly property bool selected: modelData?.id === home.monitor?.activeWorkspace?.id
                readonly property bool hovering: !!modelData && tabletPanel.dropWorkspace === modelData
                readonly property alias dropPreview: desktopPreview
                readonly property alias insertPreview: insertedDesktop

                function appPreview(window) {
                    const index = workspaceContents.contents.findIndex(app => app.address === window?.address);
                    return index >= 0 ? workspaceApps.itemAt(index)?.previewItem : null;
                }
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
                                ? home.windows.filter(window => window.workspace?.id === workspaceTile.modelData.id)
                                : []
                            anchors.fill: parent
                            anchors.margins: 6
                            columns: Math.max(1, Math.ceil(Math.sqrt(contents.length)))
                            rowSpacing: 3
                            columnSpacing: 3

                            Repeater {
                                id: workspaceApps
                                model: workspaceContents.contents
                                Item {
                                    id: appSlot
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    Layout.preferredWidth: 1
                                    Layout.preferredHeight: 1
                                    readonly property alias previewItem: workspaceApp

                                    WindowThumbnail {
                                        id: workspaceApp
                                        home: tabletPanel.home
                                        window: appSlot.modelData
                                        crop: true
                                        color: "transparent"
                                        radius: 5
                                        opacity: tabletPanel.workspaceSwitchScroll
                                            ? (tabletPanel.windowInWorkspaceFlight(window) ? 0 : 1)
                                            : (workspaceTile.selected
                                                || (home.workspaceMode && tabletPanel.workspaceFlights.length === 0) ? 1 : 0)
                                        anchors.centerIn: parent
                                        readonly property real aspect: home.windowPreviewWidth(window, Qt.size(0, 0),
                                            taskGrid.previewWidth, taskGrid.previewHeight) / taskGrid.previewHeight
                                        width: Math.min(appSlot.width, appSlot.height * aspect)
                                        height: width / Math.max(0.01, aspect)
                                    }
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
                    enabled: home.workspaceMode && !tabletPanel.movingWindow
                        && !tabletPanel.workspacePulling && !workspaceRecover.running && !workspaceTransferMotion.running
                    onTapped: {
                        if (workspaceTile.selected && workspaceTile.modelData)
                            tabletPanel.dismissAnimated();
                        else if (workspaceTile.modelData)
                            home.switchWorkspace(home.workspaceSelector(workspaceTile.modelData));
                        else
                            home.newWorkspace();
                    }
                }
            }
        }
    }

    Item {
        anchors.fill: parent

        Repeater {
            model: tabletPanel.workspaceFlights

            WindowThumbnail {
                id: workspaceFlight
                required property var modelData
                readonly property rect frame: tabletPanel.mixRect(modelData.origin, modelData.target,
                    tabletPanel.workspaceTransfer)
                home: tabletPanel.home
                window: modelData.window
                crop: true
                radius: modelData.incoming
                    ? 5 + (tabletPanel.home.previewRadius - 5) * tabletPanel.workspaceTransfer
                    : tabletPanel.home.previewRadius + (5 - tabletPanel.home.previewRadius) * tabletPanel.workspaceTransfer
                x: frame.x
                y: frame.y
                width: frame.width
                height: frame.height
            }
        }
    }

    Loader {
        id: overviewPreview
        anchors.fill: parent
        active: home.available && home.panel === "overview" && !!home.overviewWindow
        onLoaded: tabletPanel.startOpenMotion()

        sourceComponent: Item {
            id: flight
            readonly property alias hasContent: flightThumbnail.hasContent
            readonly property rect origin: tabletPanel.overviewStart
            function destination() {
                return tabletPanel.overviewCard
                    ? tabletPanel.overviewCard.mapToItem(overviewPreview, 0, 0,
                        tabletPanel.overviewCard.width, tabletPanel.overviewCard.height)
                    : Qt.rect(origin.x + origin.width * 0.18, origin.y - origin.height * 0.10,
                              origin.width * 0.64, origin.height * 0.64);
            }
            readonly property rect bounds: {
                if (tabletPanel.flightPhase === "drag")
                    return tabletPanel.centeredBounds(origin, tabletPanel.dragProgress);
                const t = tabletPanel.settleProgress;
                if (tabletPanel.flightPhase === "minimize")
                    return tabletPanel.settleStart;
                if (tabletPanel.flightPhase === "open") {
                    const center = tabletPanel.centeredBounds(origin, 0.58);
                    return tabletPanel.mixRect(tabletPanel.mixRect(destination(), center, t),
                                               tabletPanel.mixRect(center, origin, t), t);
                }
                const target = tabletPanel.flightPhase === "overview" ? destination() : tabletPanel.settleTarget;
                return tabletPanel.mixRect(tabletPanel.settleStart, target, t);
            }

            readonly property bool companionReady: companionPreview.item?.hasContent ?? false
            readonly property rect companionBounds: {
                if (tabletPanel.flightPhase !== "drag") {
                    const t = tabletPanel.settleProgress;
                    const card = tabletPanel.companionCard;
                    const target = tabletPanel.flightPhase !== "overview" ? bounds
                        : card ? card.mapToItem(overviewPreview, 0, 0, card.width, card.height)
                        : tabletPanel.companionStart;
                    return tabletPanel.mixRect(tabletPanel.companionStart, target, t);
                }
                const front = bounds;
                const gap = Math.min(32, Math.max(18, tabletPanel.width * 0.02));
                return Qt.rect(front.x - gap - front.width, front.y, front.width, front.height);
            }
            readonly property real companionOpacity: {
                if (tabletPanel.flightPhase === "drag")
                    return tabletPanel.dragProgress;
                const target = tabletPanel.flightPhase === "overview" && tabletPanel.companionCard ? 1 : 0;
                return tabletPanel.companionStartOpacity + (target - tabletPanel.companionStartOpacity)
                    * tabletPanel.settleProgress;
            }

            Loader {
                id: companionPreview
                active: !!tabletPanel.companionWindow
                sourceComponent: WindowThumbnail {
                    home: tabletPanel.home
                    window: tabletPanel.companionWindow
                    crop: true
                    color: "transparent"
                    opacity: hasContent ? 1 : 0
                    x: flight.companionBounds.x
                    y: flight.companionBounds.y
                    width: flight.companionBounds.width
                    height: flight.companionBounds.height
                    radius: home.windowRadius + (home.previewRadius - home.windowRadius)
                        * (tabletPanel.dragProgress + (1 - tabletPanel.dragProgress) * tabletPanel.settleProgress)
                }
            }

            WindowThumbnail {
                home: tabletPanel.home
                id: flightThumbnail
                window: home.overviewWindow
                color: "transparent"
                crop: true
                opacity: tabletPanel.flightReady ? 1 : 0.001
                x: flight.bounds.x
                y: flight.bounds.y
                width: flight.bounds.width
                height: flight.bounds.height
                radius: home.windowRadius + (home.previewRadius - home.windowRadius) * (tabletPanel.flightPhase === "drag" ? tabletPanel.dragProgress
                    : tabletPanel.flightPhase === "open" ? 1 - tabletPanel.settleProgress
                    : tabletPanel.dragProgress + ((tabletPanel.flightPhase === "overview" ? 1 : 0)
                        - tabletPanel.dragProgress) * tabletPanel.settleProgress)
            }

            TabletMinimizeEffect {
                anchors.fill: parent
                visible: tabletPanel.flightPhase === "minimize"
                preview: flightThumbnail
                destination: home.minimizeBadge(home.overviewWindow)
                progress: tabletPanel.settleProgress
                onArrived: home.minimizeTile(home.overviewWindow)?.pulseMinimize()
                onFinished: home.dismissPanel()
            }
        }
    }

    Loader {
        id: movePreview
        active: !!tabletPanel.movingWindow
        z: 10

        sourceComponent: WindowThumbnail {
            home: tabletPanel.home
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
            radius: home.previewRadius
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
            const destination = home.workspaceSelector(tabletPanel.dropWorkspace);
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

    // Count submitted panel frames. Animation ticks can run before the first
    // preview buffer is mapped, leaving only wallpaper behind the overlay.
    Connections {
        target: tabletPanel.contentItem.Window.window
        enabled: tabletPanel.entryFrames > 0 || tabletPanel.exitFrames > 0
        function onFrameSwapped() {
            if (tabletPanel.exitFrames > 0) {
                if (--tabletPanel.exitFrames === 0)
                    home.dismissPanel();
                else
                    tabletPanel.contentItem.Window.window?.update();
                return;
            }
            if (tabletPanel.entryFrames === 0 || tabletPanel.flightPhase !== "drag" || !tabletPanel.flightReady)
                return;
            if (--tabletPanel.entryFrames > 0) {
                tabletPanel.contentItem.Window.window?.update();
                return;
            }
            home.overviewBackgroundHidden = true;
            entryDeadline.stop();
            const phase = tabletPanel.queuedFlightSettle;
            tabletPanel.queuedFlightSettle = "";
            if (phase)
                tabletPanel.settleFlight(phase);
            else
                dragEntrance.start();
        }
    }

    Timer {
        id: entryDeadline
        interval: 220
        onTriggered: {
            const phase = tabletPanel.queuedFlightSettle;
            const window = home.overviewWindow;
            tabletPanel.clearFlight();
            if (phase === "overview") {
                home.overviewBackgroundHidden = true;
                enter.restart();
            } else {
                home.dismissPanel();
                if (phase === "minimize" && window)
                    home.minimizeWindow(window);
            }
        }
    }

    // An occluded output may stop presenting during the handoff.
    Timer {
        running: tabletPanel.exitFrames > 0
        interval: 150
        onTriggered: home.dismissPanel()
    }

    Timer {
        id: openDeadline
        interval: 200
        onTriggered: {
            if (tabletPanel.flightReady) {
                home.dismissPanel();
            } else {
                tabletPanel.startOpenMotion();
                restart();
            }
        }
    }

    NumberAnimation {
        id: dragEntrance
        target: tabletPanel
        property: "dragHandoff"
        to: 1
        duration: 90
        easing.type: Easing.OutCubic
    }

    TabletMotion {
        id: overviewMotion
        target: tabletPanel
        property: "settleProgress"
        from: 0
        to: 1
        duration: tabletPanel.flightPhase === "return" ? 240
            : tabletPanel.flightPhase === "minimize" ? 370 : 355
        deliberate: tabletPanel.flightPhase === "minimize"
        onFinished: {
            const phase = tabletPanel.flightPhase;
            if (phase === "overview") {
                tabletPanel.clearFlight();
            } else if (phase !== "minimize") {
                // Reveal the live window under its preview before unmapping the overlay.
                tabletPanel.exitFrames = 4;
                home.overviewBackgroundHidden = false;
                tabletPanel.contentItem.Window.window?.update();
            }
        }
    }
}
