pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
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
    exclusionMode: ExclusionMode.Normal
    exclusiveZone: 0
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "surface11-tablet-panel"
    WlrLayershell.keyboardFocus: home.panel === "launcher" ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand

    property string flightPhase: ""
    property rect overviewStart
    property var overviewCard: null
    property var companionWindow: null
    property var companionCard: null
    property rect companionStart
    property real companionStartOpacity: 0
    property real dragTarget: 0
    property real dragCover: 0
    property real dragHandoff: 0
    readonly property real dragProgress: dragTarget * dragHandoff
    property real settleFromCover: 0
    property rect settleStart
    property rect settleTarget
    property real settleProgress: 0
    property real settleFromOpacity: 0
    property real minimizeCoverOpacity: 1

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
        if (!taskMode || flightPhase || workspaceRecover.running)
            return;
        workspacePulling = false;
        workspaceRevealTarget = entering ? 1 : 0;
        workspaceCommit = entering !== home.workspaceMode;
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
        const windows = taskMode ? Array.from(home.overviewWindows).sort((a, b) =>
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
        priorWorkspaceFrames = frames;
        workspaceReflowMotion.stop();
        workspaceReflow = 0;
        home.workspaceMode = enabled;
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
        const index = home.workspaces.findIndex(workspace => workspace.id === window?.workspace?.id);
        const tile = index < 0 ? null : workspaceStrip.itemAtIndex(index);
        const preview = tile?.dropPreview;
        if (!preview)
            return null;
        return preview.mapToItem(tabletPanel.contentItem, 0, 0, preview.width, preview.height);
    }

    function centerWorkspaceStrip() {
        const index = home.workspaces.findIndex(workspace => workspace.id === home.monitor?.activeWorkspace?.id);
        if (index >= 0 && workspaceStrip.visible)
            workspaceStrip.positionViewAtIndex(index, ListView.Contain);
        return index;
    }

    function beginWindowMove(window, preview, point) {
        if (!home.workspaceMode || movingWindow || flightPhase || workspaceInsertProcess.running)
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
        if (flightPhase || leave.running)
            return;
        if (!window?.wayland) {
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
        if (flightPhase !== "open" || !flightReady || overviewMotion.running)
            return;
        openDeadline.stop();
        overviewStart = home.windowGeometry(home.overviewWindow);
        overviewMotion.restart();
    }
    readonly property bool flightReady: !!overviewPreview.item?.hasContent && taskBackdrop.status !== Image.Loading
    onFlightReadyChanged: {
        if (flightReady && flightPhase === "drag" && dragCover === 0 && !dragEntrance.running) {
            overviewStart = home.windowGeometry(home.overviewWindow);
            dragEntrance.start();
        }
        startOpenMotion();
    }
    readonly property real flightCover: flightPhase === "drag" ? dragCover
        : flightPhase === "return" ? settleFromCover * (1 - settleProgress)
        : flightPhase === "overview" || flightPhase === "minimize"
            ? settleFromCover + (1 - settleFromCover) * settleProgress : 1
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
        if (distance < 0 || !home.available || home.editing || home.dragSource || home.minimizingWindow || home.restoringWindow)
            return;
        if (!flightPhase && !home.panel) {
            if (PopoutService.notificationCenterPopout?.shouldBeVisible
                || PopoutService.controlCenterPopout?.shouldBeVisible)
                return;
            const window = home.surfaceWindow();
            if (!window?.wayland)
                return;
            overviewStart = home.windowGeometry(window);
            dragTarget = 0;
            dragHandoff = 0;
            dragCover = 0;
            flightPhase = "drag";
            home.overviewWindow = window;
            home.panel = "overview";
        }
        if (flightPhase === "drag")
            dragTarget = 1 - Math.exp(-Math.max(0, distance) / 0.25);
    }

    function settleFlight(phase) {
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
        if (phase === "minimize") {
            const target = home.homePosition(home.overviewWindow);
            settleTarget = tabletPanel.iconWindowBounds(overviewStart, target, 46);
        }
        flightPhase = phase;
        overviewMotion.restart();
    }

    function iconWindowBounds(window, center, size) {
        const scale = size / Math.max(1, window.width, window.height);
        const width = window.width * scale;
        const height = window.height * scale;
        return Qt.rect(center.x - width / 2, center.y - height / 2, width, height);
    }

    function clearFlight() {
        dragEntrance.stop();
        overviewMotion.stop();
        openDeadline.stop();
        minimizeHandoff.stop();
        minimizeCoverFade.stop();
        minimizeCoverOpacity = 1;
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
            || workspaceReflowMotion.running || leave.running)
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
        if (home.panel === "overview") {
            const window = home.surfaceWindow();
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
                ? home.rankOverviewWindows(home.windows).map(window => window.address) : [];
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
                if (home.panel === "launcher") {
                    Qt.callLater(() => {
                        if (home.panel === "launcher")
                            launcher.focusSearch();
                    });
                }
            }
        }
    }

    Connections {
        target: home.monitor
        function onActiveWorkspaceChanged() {
            if (!home.workspaceMode)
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
        // Fade over the live window before moving its captured preview.
        opacity: tabletPanel.flightPhase === "drag" || tabletPanel.flightPhase === "overview"
            ? (tabletPanel.flightReady ? tabletPanel.flightCover : 0)
            : tabletPanel.flightPhase === "open" ? 1
            : tabletPanel.flightPhase === "minimize" ? tabletPanel.flightCover * tabletPanel.minimizeCoverOpacity
            : tabletPanel.flightPhase === "return" ? tabletPanel.flightCover
            : panelContent.sheetOpacity

        Rectangle {
            anchors.fill: parent
            visible: tabletPanel.flightPhase === "open"
            color: Theme.surface
        }

        TabletBackdrop {
            id: taskBackdrop
            anchors.fill: parent
            wallpaper: tabletPanel.home.wallpaper
        }
    }

    ColumnLayout {
        id: panelContent
        anchors { horizontalCenter: parent.horizontalCenter; top: parent.top; bottom: parent.bottom; topMargin: 24; bottomMargin: 36 }
        width: home.homeWidth(parent.width, parent.height)
        spacing: 14
        property real sheetOpacity: 1
        opacity: sheetOpacity * (tabletPanel.flightPhase === "drag" && !tabletPanel.flightReady
            ? 0 : tabletPanel.overviewOpacity)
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

        TabletLauncher {
            id: launcher
            home: tabletPanel.home
            Layout.preferredWidth: Math.min(panelContent.width, 690)
            onDismissRequested: tabletPanel.dismissAnimated()
        }

        Item {
            id: taskViewport
            readonly property real sideInset: Math.max(0, (tabletPanel.width - panelContent.width) / 2)
            visible: tabletPanel.taskMode
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: -sideInset
            Layout.rightMargin: -sideInset
            clip: !tabletPanel.workspaceCommit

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
                // Scale the existing grid instead of changing cell sizes during the pull.
                readonly property real workspaceScale: {
                    if (home.workspaceMode || tabletPanel.workspaceReveal <= 0)
                        return 1;
                    const progress = Math.min(1, tabletPanel.workspaceReveal * 2.4);
                    const target = 0.96 * workspaceStrip.desktopHeight / normalPreviewHeight;
                    const fittingScale = (taskViewport.height - 10 * progress) / normalViewportHeight;
                    return Math.max(0.1, Math.min(1 + (target - 1) * progress, fittingScale));
                }
                readonly property real transitionProgress: tabletPanel.flightPhase === "overview"
                    ? 1 - tabletPanel.overviewOpacity : 0
                readonly property real transitionGap: 36 * transitionProgress

                anchors { top: parent.top; left: parent.left; right: parent.right }
                height: home.workspaceMode ? taskViewport.height : normalViewportHeight
                transform: Scale {
                    origin.x: taskGrid.width - taskViewport.sideInset
                    origin.y: 0
                    xScale: taskGrid.workspaceScale
                    yScale: taskGrid.workspaceScale
                }
                leftMargin: home.workspaceMode ? 0 : taskViewport.sideInset
                rightMargin: home.workspaceMode ? 0 : taskViewport.sideInset
                flow: home.workspaceMode ? GridView.FlowLeftToRight : GridView.FlowTopToBottom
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

                    function close() {
                        if (home.workspaceMode || closing || !modelData)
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
                            && (card.modelData === home.overviewWindow || card.modelData === tabletPanel.companionWindow)
                        readonly property real edgeScale: inFlight ? 1
                            : Math.max(0.75, 1 - 2 * taskGrid.transitionGap / Math.max(1, taskGrid.width))
                        readonly property real cardCenter: card.x - taskGrid.contentX + card.width / 2
                        readonly property rect frame: {
                            // Position depends on both the layout and the scrolling viewport.
                            const layout = taskGrid.contentX + taskGrid.contentY + taskGrid.y
                                + taskGrid.workspaceScale + card.x + card.y;
                            return card.previewFrame();
                        }
                        readonly property real transfer: card.modelData?.workspace?.id !== home.monitor?.activeWorkspace?.id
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
                                    + (home.workspaceMode ? tabletPanel.workspaceOffset
                                        : -taskGrid.width * 0.07 * taskGrid.transitionProgress))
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
                                opacity: (home.overviewWindow === card.modelData && tabletPanel.flightReady)
                                    || (tabletPanel.companionWindow === card.modelData && overviewPreview.item?.companionReady)
                                    || (tabletPanel.movingWindow === card.modelData && movePreview.item?.hasContent) ? 0 : 1
                                Layout.alignment: Qt.AlignHCenter
                                Layout.preferredWidth: card.previewWidth
                                Layout.preferredHeight: taskGrid.previewHeight
                                Layout.maximumHeight: taskGrid.previewHeight
                                radius: home.previewRadius
                                color: hasContent ? "transparent" : Theme.surfaceContainerHigh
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
            Layout.preferredHeight: Math.max(tabletPanel.workspaceStripHeight * tabletPanel.workspaceLayout,
                panelContent.y + panelContent.height - workspaceStrip.y)
            visible: taskGrid.visible && tabletPanel.workspaceReveal > 0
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
            model: tabletPanel.taskMode ? [...home.workspaces, null] : []

            delegate: Item {
                id: workspaceTile
                required property var modelData
                required property int index
                readonly property bool selected: modelData?.id === home.monitor?.activeWorkspace?.id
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
                                ? home.windows.filter(window => window.workspace?.id === workspaceTile.modelData.id).slice(0, 4)
                                : []
                            anchors.fill: parent
                            anchors.margins: 6
                            columns: contents.length > 1 ? 2 : 1
                            rowSpacing: 3
                            columnSpacing: 3

                            Repeater {
                                model: workspaceContents.contents
                                WindowThumbnail {
                                    home: tabletPanel.home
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
                    enabled: home.workspaceMode && !tabletPanel.movingWindow
                        && !tabletPanel.workspacePulling && !workspaceRecover.running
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
                    return tabletPanel.dragHandoff;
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
                    property real captureOpacity: tabletPanel.flightReady && hasContent ? 1 : 0
                    opacity: Math.max(0.001, captureOpacity * flight.companionOpacity)
                    Behavior on captureOpacity {
                        NumberAnimation { duration: 100; easing.type: Easing.OutCubic }
                    }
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
                opacity: !tabletPanel.flightReady ? 0.001
                    : Math.max(0.001, tabletPanel.flightCover * (tabletPanel.flightPhase === "minimize"
                        ? 1 - Math.pow(tabletPanel.settleProgress, 5) : 1))
                x: flight.bounds.x
                y: flight.bounds.y
                width: flight.bounds.width
                height: flight.bounds.height
                radius: home.windowRadius + (home.previewRadius - home.windowRadius) * (tabletPanel.flightPhase === "drag" ? tabletPanel.dragProgress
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

    Timer {
        id: openDeadline
        interval: 200
        onTriggered: home.dismissPanel()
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
        onFinished: home.dismissPanel()
    }

    Connections {
        target: home.overviewWindow
        function onWorkspaceChanged() {
            if (minimizeHandoff.running && home.overviewWindow && home.isHidden(home.overviewWindow)) {
                minimizeHandoff.interval = 34;
                minimizeHandoff.restart();
            }
        }
    }

    SequentialAnimation {
        id: dragEntrance
        NumberAnimation {
            target: tabletPanel
            property: "dragCover"
            to: 1
            duration: 48
            easing.type: Easing.InOutQuad
        }
        NumberAnimation {
            target: tabletPanel
            property: "dragHandoff"
            to: 1
            duration: 90
            easing.type: Easing.OutCubic
        }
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
            if (phase === "minimize" && home.overviewWindow) {
                minimizeHandoff.interval = 350;
                minimizeHandoff.start();
                home.hideWindow(home.overviewWindow);
            } else if (phase === "overview") {
                tabletPanel.clearFlight();
            } else {
                home.dismissPanel();
            }
        }
    }
}
