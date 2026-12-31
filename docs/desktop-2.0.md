# Tempora Desktop 2.0 · Surface and DMS implementation guide

**Deliverable** · A development plan and release test specification. The defects below remain open. The baseline describes the working tree based on `829f7b7`, including pending changes to Tablet Home, Exposé, touch rules, the resize plugin, the installer and shared settings. “2.0” names the experience. The Tablet Apps manifest already says 2.0.0.

**Start with this walkthrough.** Detach the cover while writing. Tap a field, type, rotate and continue at the same caret. Flick the window into its dock icon. Swipe a page, tap All apps and use the same DMS search as the keyboard shortcut. Float a second app, pin it, switch workspaces, unpin it and tile it again. Lock mid-gesture, turn the tablet and wake it. Unlock by touch, reconnect the cover and resume with the trackpad. Every step should work with no setup prompt, exposed desktop during lock, duplicate control, lost input, stale preview or blank frame.

[Baseline](#baseline) · [Delivery order](#delivery-order) · [State and integration](#state-and-integration) · [Lock](#lock-and-power) · [Rotation](#rotation-without-exposed-edges) · [Keyboard](#on-screen-keyboard) · [Touch](#touch-as-a-separate-input-method) · [Home](#home-and-dms-launcher) · [Windows](#window-controls-and-overview) · [Color and motion](#color-and-motion) · [Verification](#verification) · [Rollout](#rollout)

## Baseline

### What was checked

The running Intel Surface Pro 11 reported Hyprland 0.57.2, DMS/Dux Shell v2.2.0-2-gc146e8420, a 2880 × 1920 internal display at 120 Hz and scale 2, and no Hyprland config errors. The logical landscape viewport is 1440 × 960. The live Tablet Apps preference was **Always, with the desktop bar**. Reproduce here first, then in both other modes.

| Evidence | Result | What remains unknown |
| --- | --- | --- |
| Repository and Surface Python suites | 3 + 60 passed | No rendered UI, actual typing or physical gestures are exercised by these results. |
| Static checks | 37 shell scripts, 15 Lua files, 2 Fish files, 24 Python files, 8 JSON files and Starship TOML parsed. Four desktop entries validated, with a multiple-category hint for MuseScore. Qt 6 formatted 26 QML files to stdout. Touch feedback passed the documented lint check. | Parsing cannot establish DMS import availability, input routing or runtime bindings. |
| Both native plugins | Built into a temporary directory. Live Hyprland listed window-resize 2.9 and surface-touch 1.0. | The temporary builds were never loaded into the user's session. |
| Install and hardware support | Config and package dry runs succeeded. Relay, lifecycle, isolated PipeWire publisher and clean/repeat kernel patch checks passed. | No install, kernel boot, real camera capture, suspend, unlock or external-device test. |
| Live keyboard | Tablet Home, DMS, touch, rotation, power button and ydotool were present. The five user services were active. The keyboard plugin was enabled, IPC advertised open/close/toggle, the user socket existed and uinput was writable. | No keys were sent. The focus and event-order hypotheses below need a controlled editor. |
| Rotation and palette experiments | Geometry checked at 4,572 sample positions. A temporary Dux icon build picked up the current DMS primary. | Neither test measures pixels on the panel or proves live cache invalidation. |

### Reconcile the installation before comparing builds

1. Compare [the shared Hyprland entry](../.config/hypr/hyprland.lua) with the installed copy. The live entry loads `dms-theme-sync` and `dms.animations` and uses a different touch include. The checkout sets group bar and Qt decoration options missing from that copy. Neither entry inspected has the rotation installer’s marked hook. The running rotation service uses a copy invoking `qs`, while [the repository helper](../Surface-11-pro/input/surface11-autorotate.py) invokes `dms qs`. The transition QML matches. A successful live reload alone cannot validate this checkout.
2. [The installer](../install.sh) links Hyprland’s DMS directory and copies the entry file. [Rotation setup](../Surface-11-pro/input/setup-autorotation.sh) appends startup, reload and layer rules to that copy. Move the hook to an optional Surface module loaded once from the shared entry, like touch. Support rotation-only installs. Migrate the marked block once. Test both install orders, then sync twice. Check for exactly one listener, one service and the rotation `no_anim` rule.
3. The worktree's `.config/dms/config.d/00-shared.json` is untracked and the live drop-in directory was absent. Review the file before including it. It contains AC/battery timeouts as well as appearance preferences. Keep hardware policy local. The linked `.config/hypr/dms/outputs.lua` is tracked despite the ignore rule. Separate machine state from the versioned [Surface](../profiles/surface-outputs.lua), [HP](../profiles/hp-outputs.lua) and [automatic](../profiles/auto-outputs.lua) seeds. Preserve existing output choices, including color mode, VRR, placement and scaling.
4. Make the DMS animation preset effective exactly once in fresh and upgraded sessions. Inspect effective rules after DMS saves settings. Keep hand-written policy out of generated modules and out of `binds-user.lua` except for binds. Keep Surface behavior optional on HP and other machines.
5. Add a read-only diagnostics command reporting component versions, mismatched installed files, DMS plugin/IPC availability, output identity, policy sources and service health. Return actionable failures for missing dependencies. Never include window titles, typed keys, secrets, previews or device pairing data.

## Delivery order

**First development session.** Save a clean test profile and a copy of the upgraded one. Run the baseline below. Reproduce K2 with a disposable editor, H1 with a floating app, H2 by tapping a label, and R2 using a checkerboard in portrait. Record the receiving field, edit state, action count and first uncovered frame respectively. Use these four failures as the first integration fixtures. Start lock tests only after arranging independent recovery access.

Each row is a reviewable change with its own exit test. Build the failing regression before changing behavior. The test IDs are in [Verification](#verification).

| Order | Owner and change | Exit gate |
| --- | --- | --- |
| 0 | Packaging and QA · reproducible clean and upgrade fixtures, effective settings, event trace and frame capture | B1–B3, capture current failures |
| 1 | Session and compositor · lock ownership, power and rotation interlock, capture cancellation | L1–L4, R1 |
| 2 | Input and DMS · reliable keyboard, cursor, touch ownership, edit guard and icon targets | K1–K4, T1–T4, H1–H2 |
| 3 | Shell · remove custom launcher, integrate DMS controls, palette and icon refresh | H3–H5, C1–C2 |
| 4 | Graphics · covered rotation and interruption-safe preview handoffs | R2–R4, M1–M3 |
| 5 | Window management · reversible float, pin, resize, restore and workspace controls | W1–W4 |
| 6 | Release engineering · whole-desktop matrix, accessibility, endurance, migration and rollback | D1–D8, A1–A2 and repeat every prior gate |

Treat unsafe lock behavior, wrong-target input, lost windows or layout, broken core controls, visible gaps, flicker and accidental actions as release blockers. Ship optional enhancements behind independent switches until their negative tests pass.

## State and integration

Use [TabletHome.qml](../Surface-11-pro/input/tabletHome/TabletHome.qml) as the DMS integration point. Extract small, testable policy functions before changing visual behavior. Keep [TabletOverview.qml](../Surface-11-pro/input/tabletHome/TabletOverview.qml) responsible for drawing and interactions. Avoid a second shell process for features DMS already owns.

| State | Authoritative input | Consumers and rule |
| --- | --- | --- |
| Lock phase and power | DMS session lock, compositor confirmation, logind and display state | Power, gestures, captures, OSK and rotation all observe the same gate. Unknown lock state blocks sensitive work. |
| Output geometry | Active internal monitor and its configured touch/pen devices | Resolve once by output identity. Publish logical rect, usable insets, scale, transform and a revision. Recompute on configure, docking and reload. |
| Posture and last input | [Posture service](../Surface-11-pro/input/surface11-touch.py) and genuine device events | Posture chooses layout policy. Last input chooses pointer visibility, hover and feedback. A Bluetooth keyboard does not imply a mouse. |
| Home and focus | Hyprland active toplevel, mapped windows, special workspaces and DMS overlays | Derive eligibility for edit, drag, launcher, keyboard and gestures separately. Never infer focus from the pointer location. |
| Navigation | Home, app, overview, workspace row or DMS overlay | One owner at a time. One command produces at most one completed action. Escape/back unwinds the topmost layer first. |
| Appearance and preferences | DMS Theme, SettingsData, SessionData and plugin data | Bind live values. Keep layout, widget positions and user choices across reboot, upgrades and posture changes. |

Create a monotonically increasing operation ID for each gesture, animation and asynchronous request. Invalidate it on cancel, lock, output replacement, owner destruction or plugin unload. A late capture, timer, IPC result or queued release must check the ID and target before it changes state. Cleanup must be safe to run twice. Lock takes priority over all other transitions. A geometry change cancels active manipulation before remapping coordinates.

**DMS settings surface.** Keep the existing plugin ID `tabletHome`. Use the same visible name in settings, setup and docs. Group the existing three bar modes, grid, navigation fade and PIN settings with touch feedback, gesture help, keyboard policy, rotation lock and reduced motion. Put rotation lock and keyboard visibility in DMS Quick Settings with accurate state and accessible labels. Do not offer a switch that merely issues a command and assumes success. Show a retry and a short explanation when a service is missing.

**Chrome ownership.** Replace the minute-by-minute `dock autoHide` call and global bar/dock changes in `syncDesktopChrome()` with output-scoped visibility if supported. Otherwise track exactly which values Tablet Home changed and restore them only if still owned. Respect disabled docks, user edits made in tablet mode and external displays. Recover interrupted snapshots on startup. In desktop-bar mode, keep the selected DMS bar and its insets. In tablet-bar mode, show a single status strip. In tablet-only mode, returning to laptop posture restores the user's desktop.

## Lock and power

**Observed risk.** [TabletLock.qml](../Surface-11-pro/input/tabletHome/TabletLock.qml) creates a Wayland session lock. Home temporarily overrides `customPowerActionLock` and tries DMS after a 500 ms deadline. [The button helper](../Surface-11-pro/input/surface11-power-button.py) separately checks DMS and tablet status. The rotation loop checks a manual inhibit file and DPMS, with no lock check. A lock request, a secure lock and a sleeping panel are distinct events.

1. Route manual lock, Super+Alt+L, idle, logind, the power sheet, timed display-off and suspend through one coordinator. Prefer DMS as the sole session-lock owner. Prototype integration of the cover, swipe, PIN and password inside a supported DMS lock surface. If this build lacks that extension point, keep the existing tablet lock as the sole owner for that cycle and DMS for desktop. Select once before acquisition. A cover attach or detach never transfers an active lock.
2. Model `unlocked → requesting → secure → authenticating → unlocking → unlocked`. On request immediately inhibit rotation and screenshot work, abort active contacts, cancel editing, dismiss search, release virtual keys, stop window transformations, remove temporary tags and discard cached frames. Reject stale auth completions. Confirm the session lock is secure before acknowledging it, marking logind locked or proceeding with a requested suspend.
3. Treat the current 500 ms deadline as a diagnostic timeout. Never drop an acquired lock on timeout. If acquisition definitively failed and the first owner has released its request, acquire the fallback once. If ownership is uncertain, keep the display protected, retry through the existing owner and expose a recovery path on the secure surface. Avoid recursive IPC and persistent changes to the user's lock command. Test process death with a recovery session available.
4. Keep tap for panel power, 800 ms hold for the menu, the existing 60 s off grace and resume-press suppression. Honor an earlier DMS lock deadline. A wake at or after expiry waits for verified lock. Do not leak a frame while the screen powers up. Route [power-sheet](../Surface-11-pro/input/tabletHome/TabletPowerMenu.qml) suspend through the coordinator. Confirm restart and shutdown, and dismiss on outside tap or Escape. Recheck lock both before and after [screenshot](../Surface-11-pro/input/tabletHome/screenshot.py) capture and discard a raced capture.
5. Cover every output with an opaque lock surface from the first frame. Default to freezing the last valid orientation from request through unlock, including the cover and keypad. Reflow from current logical dimensions on forced configure or hotplug. Center the keypad within safe insets, keep password, delete, switch method and back reachable with large text. Keep the background opaque while wallpaper loads. Only the designated surface accepts credential entry.
6. Preserve [PIN handling](../Surface-11-pro/input/tabletHome/pin.py), legacy migration, retry delays, PAM password fallback and a lock-local touch keyboard. Check symbol, layout and non-ASCII input. Require reauthentication for PIN changes. Clear credentials and modifiers on abort, method change or session end. Never route lock input through ydotool or ordinary shell overlays. Missing PIN data must still allow account login.
7. After verified unlock and a ready desktop frame, release only the lock-specific inhibit. Reset pending orientation and require a fresh stable reading. Keep the user's rotation lock intact. Do not replay queued gestures, held keys or a pre-lock snapshot.

## Rotation without exposed edges

In [rotation-transition.qml](../Surface-11-pro/input/rotation-transition.qml), the snapshot keeps its original logical size while its angle returns to zero over 380 ms. The overlay is black. A 960 × 1440 image at zero degrees over 1440 × 960 leaves **240 logical pixels on each side**. At intermediate angles corners can also escape. A larger image bounding box alone does not guarantee coverage.

**Implement two layers.** Render a stationary, opaque, aspect-cropped backdrop filling the actual overlay on every configure. Use a softened duplicate of the already authorized frame or a matching opaque DMS surface behind it. Reuse the texture. Above it, rotate the sharp frame about the viewport center at its original aspect ratio. Crossfade to reflowed content as it becomes ready. Keep the backdrop until the live scene covers the output. Do not stretch text or zoom the sharp frame enough to crop controls. With reduced motion use a covered cut or short dissolve.

If rotating the backing texture, compute the minimum uniform cover scale in the **source axes**. For destination width and height `W,H`, unscaled snapshot `w,h`, and residual angle `a` in radians, use the following calculation. Guard zero dimensions. Round outward to physical pixels and add a one-physical-pixel bleed.

```text
c = abs(cos(a))
s = abs(sin(a))
cover = max((W*c + H*s) / w, (W*s + H*c) / h)
```

Apply this to the backing layer only. The portrait example requires 1.5× at the end and about 1.77× at 45°. The static backdrop avoids that visible zoom. A geometry sweep found insufficient coverage at 4,556 of 4,572 uniformly spaced angle samples with the current unscaled rectangle. The sweep models geometry. Measure displayed frames separately.

**Synchronize the handoff.**

- Keep SensorProxy's tilt checks, one-second settle and two-second cooldown. Continue honoring `surface11-rotation-inhibited`. Add a separate session-scoped lock gate, reset pending on sensor loss, suspend and lock, and recheck it before capture, display apply and reveal. On lock, terminate the overlay, discard the temporary files and forbid a stale callback from remapping it.
- Capture only the intended active panel. Mark ready after the opaque scene has rendered. Apply the panel and bound touch/pen transforms together once. Preserve scale, HDR/SDR, refresh, workspace and external devices. Remove inconsistent literal `eDP-1` assumptions across touch, feedback, power, capture, Home and native controls. Bind per device when external digitizers are present.
- Confirm the requested transform and target size, including 180° where the axes do not change. Wait for a valid destination frame before revealing it. Use compositor presentation feedback where available. Otherwise use matching configure plus a rendered target frame and validate the fallback by recording. The current three-frame marker, 180 ms configure timeout and 800 ms process wait do not establish presentation.
- Cancel on panel removal. Coalesce fast changes to the latest stable orientation. If capture or overlay setup fails, use the native transform without flashing a black helper. On delayed reflow, keep the safe backdrop for a bounded interval and reconcile actual geometry before cleanup. Avoid global animation toggles. If unavoidable, restore prior state on failure, cancellation and service recovery. Never override a simultaneous user preference change.
- On completion remap home pages, reserved bars, keyboard, power-sheet origin, floating bounds and overview targets from the new geometry. Verify all four corners and center with touch and pen. Transform coordinates once.

## On-screen keyboard

Tablet Apps now provides a Dux-themed keyboard backed by Wayland input-method
and virtual-keyboard protocols. The Surface touch service publishes whether a
physical typing keyboard is usable. Tablet Apps shows its keyboard upon
text-input activation in an unlocked session with no usable physical keyboard.
The lock screen retains its own keyboard.

The [plugin lockfile](../packages/dms-plugins.lock.json) and installed copy agree on `virtualKeyboard` commit `605dbd5f`. Its startup check tests whether the command exists. The docked `KeyboardWindow.qml` asks for on-demand focus. Floating mode creates a normal window. The journal reported that `Keys` could not attach to that floating window, plus sizing deprecations. `Ydotool.qml` launches a separate process per key transition. These are investigation leads. The cause of failed typing has not been established.

**Diagnose in this order, using a disposable test account and blank editor.**

| Symptom | Probe | Fix and proof |
| --- | --- | --- |
| No surface | Check enabled plugin, user service, socket ownership and path, uinput access and DMS logs. Compare the bar, navigation button, Super+Ctrl+K and `dms ipc call virtualKeyboard open`. Inspect actual mapped layer or floating window. | In [setup-touch.sh](../Surface-11-pro/input/setup-touch.sh) verify plugin enable/rescan results and dependencies. Replace detached fire-and-forget with an acknowledged request. Fail visibly with Retry. One visible keyboard must match the DMS open state. |
| Opens but types nowhere or into itself | Observe receiving field focus before show, after show and after tapping a key. Test docked and floating separately, then DMS launcher search. A toplevel address alone cannot prove text focus in a layer. | Make the keyboard surface non-keyboard-interactive. Keep touch on keys and the text target focused. If a floating toplevel steals focus, implement a draggable overlay with a tight input region. Move item-only handlers to an Item, use implicit sizing and a visible Hide button. Never repeatedly force focus back to a cached app. |
| Focus survives but input is missing, doubled or stuck | Compare physical keyboard and OSK in the same field. Check service errors, virtual device routing, [keyd remaps](../etc/keyd/default.conf), cancellation and process completion order. | Serialize down/up events. Track every held key, including ordinary letters. Release on cancel, hide, mode switch, focus loss and lock. Drop stale pending events. Test Shift, Caps, Ctrl/Alt, Backspace repeat, space, symbols, Enter and rapid alternating taps. |
| Field is obscured or keyboard disappears | Place the caret on the last line. Rotate, undock, reconnect the cover and change scale. | Reserve or convey a bottom inset when docked. Keep the field visible, clamp floating geometry, restore the exact prior usable area on hide. Provide a keyboard button in shell text surfaces even without a foreground app. |

Use DMS plugin state as the visibility source. Keep explicit show/hide available at all times in unlocked text entry. Offer automatic show only on reliable editable-field activation from touch, with a user override and suppression after manual dismissal until focus changes. Restore physical typing without a focus jump. Retain manual mode for clients without reliable text-input support. Do not infer a text field from a tap anywhere in an app. Keep the lock keyboard isolated.

Develop fixes in a versioned upstream patch or maintained plugin source, update the pinned revision and test clean restore. Avoid editing the installed `.repos` symlink as the deliverable. Keep the existing plugin ID and settings. Remove the obsolete keyboard palette writer only after checking for consumers. Strip key arguments from diagnostic logging.

## Touch as a separate input method

[The DMS cursor module](../.config/hypr/dms/cursor.lua) enables `hide_on_touch`. [Surface touch.lua](../Surface-11-pro/input/touch.lua) overrides it to false. The live compositor reported both `hide_on_touch=false` and `invisible=false`. The Python helper also sets global invisibility based on keyboard presence. This explains why the current policy cannot reliably follow the last input device.

1. Remove the conflicting override and periodic global invisibility writes. Reconcile any stale value once on upgrade. Use Hyprland's touch hiding first and test synthetic motion from toolkits. Hide the arrow on first contact even with a cover attached. Keep it hidden on lift, typing, OSK use and synthesized mouse events. Restore on genuine mouse or touchpad movement or click. Preserve pen hover and drawing feedback. Do not warp the cursor.
2. Replace synthesized mouse inference in [TabletTileDragArea.qml](../Surface-11-pro/input/tabletHome/TabletTileDragArea.qml) and the wallpaper handler with Qt Quick pointer handlers that distinguish touchscreen, pen and mouse. Use press feedback immediately, commit taps on valid release, cancel on travel or a second contact. Preserve right-click, keyboard activation, mouse drag and trackpad scrolling. No hover tooltips or right-click emulation after touch.
3. Keep [touch-observer.cpp](../Surface-11-pro/input/touch-observer.cpp) passive and [touch-effects.qml](../Surface-11-pro/input/touch-effects.qml) input-transparent. A passive observer cannot undo an app action. Reserve shell starts on the visible handle or narrow explicit edge surfaces. For shared gestures, commit only if the shell owns the sequence. If a compositor cannot arbitrate safely, restrict global gestures to shell surfaces or make the conflicting gesture optional. Keep native scrolling, selection, pinch, drawing and in-app edge actions elsewhere.
4. Audit the resize plugin before changing gesture thresholds. Its top-handle path consumes early touches and `releaseTouch()` discards unready top releases. Side handles can replay a down. Restrict interception to the drawn grip, preserve a canceled hold's ordinary tap or scroll exactly once, and prevent replay from feeding the observer twice. Cancel on device removal and lock. Key contacts by device and touch ID.
5. Reset C++ contacts, Python `Swipe`, QML rings and gesture progress together on cancellation, lost connection, lock or transform change. The observer currently suppresses sends while locked, so the receiver can miss a final up. Scope both sockets to the Hyprland session, bound input queues and handle malformed events or dropped packets without a stuck ring. Keep per-frame movement off process-based IPC.
6. Preserve these defaults from [the recognizer](../Surface-11-pro/input/touch-effects.py) as test fixtures. Tune on hardware after fixing ownership. Use logical distances and monotonic time. Give every gesture a visible, tappable alternative.

| Start and intent | Result | Must lose to |
| --- | --- | --- |
| Horizontal travel on a home page | Follow finger, settle one page, dots reflect position | Active icon drag or widget edit |
| Center pull down on clear Home | DMS launcher | Page movement, any foreground app, edit or overlay |
| Top-center down / right-center inward | Notifications / Quick Settings | Lock, power sheet and an already owned contact |
| Bottom flick or long pull beyond 52% | Minimize foreground app. On empty Home open overview. | OSK key, active drag or reverse before commit |
| Slower bottom pull or handle hold | Interactive Exposé. Another pull reveals the workspace row. | Existing modal. Dismiss it first. |
| Horizontal bottom swipe or three parallel fingers | One neighboring workspace per contact group | Pinch, four fingers, late contact, app-owned gesture |
| Card swipe up / hold and drag | Request close / move to workspace | Unsaved-document prompts, cancellation and workspace-row scrolling |

Retain the current 340 ms icon hold, 550 ms page dwell and 650 ms resize hold as separate starting values. Cancel a pending hold on meaningful movement. Make the 20-pixel feedback rings optional, palette-aware and absent on secure surfaces. No contact may both launch an app and move a page.

## Home and DMS launcher

### Block editing while an app is focused

The wallpaper layer checks `hasForegroundApp`, but `startEditing()` and `beginDrag()` omit that check. The dock background, right-click menu, edit button, empty tiles and holds can reach them. `surfaceWindow()` also falls back to a visible window, which differs from actual focus.

- Define a single `canEditHome` predicate. Require enabled, visible, unlocked Home on the intended output, no active app toplevel, no foreground app on that workspace, no DMS widget editor, modal, launcher, power sheet, preview handoff or rotation. Include pinned, floating and special-workspace windows. Ignore the hidden minimized workspace and shell-owned helper surfaces. Reject unknown state during focus changes. A focused app on another monitor must never lose focus to an implicit edit.
- Apply the predicate at every entry, again when a hold fires and at commit. Hide or disable Edit apps and context actions when ineligible. On focus change, cancel pending holds, close menus, stop page dwell, call `finishDrag(false)` and end editing without reasserting exclusive focus. Guard the queued `Qt.callLater(...finishDrag, true)` against a newer drag. Do not persist a canceled preview.
- Preserve earlier successful edits. Keep DMS widget editing distinct. An explicit edit session lasts through multiple changes until Done, Escape, outside tap or loss of eligibility. A one-off hold and drop returns to normal after release. Support tap-to-select then tap-to-place for users who cannot drag.

### Limit activation to the icon

[TabletAppGrid.qml](../Surface-11-pro/input/tabletHome/TabletAppGrid.qml) sizes each [TabletAppTile](../Surface-11-pro/input/tabletHome/TabletAppTile.qml) Button to a grid cell and overlays a fill-parent drag area. Changing only the image width will leave both targets in place.

1. Make the cell a passive layout item. Put the accessible button and gesture handlers on the visible rounded icon plate (`iconBadge`) only. Exclude label, gaps, cell padding, transparent rounded corners and adjacent cells. If the theme supplies the plate, use its rendered bounds and avoid drawing a second plate. Use the same rule for dock, grid and picker icons. Keep the visible badge large enough to touch by adjusting density or paging.
2. Map the event to the badge with `mapFromItem` and evaluate the rounded shape. Freeze the initial hit geometry during the press-scale animation. Store the original tile explicitly because `beginDrag()` assumes `item.parent` is the tile. Update drag offsets, minimize destination and restore origin together. Keep keyboard focus indicators and a single accessible activation action.
3. Keep forgiving drop zones only after a drag has started. A visible plus in edit mode and the remove button own separate targets. Tapping a label or dock gap must never launch, select or start an icon drag. Leave page swipes available from these areas. Ensure the parent Button and nested pointer handler cannot both activate.
4. Persist `homeLayout` atomically with slots, pins, columns and rows. Retain intentional gaps, six dock positions, 2–10 columns, 1–6 rows, legacy migration, undo and custom widget placements. Preview displacement when full and return the displaced item to a known slot. On failure restore the old layout and explain the error. Reflow portrait using current usable width. Audit `fillWidth()`, which currently saves the larger screen dimension.

### Remove the custom launcher completely

1. Replace `drawerButton`'s `root.panel = "launcher"` with one `openDmsLauncher()` entry shared with the center pull. The gesture currently calls `PopoutService.toggleDankLauncherV2(true)` and Super+Space uses `dms ipc call spotlight toggle`. Verify the actual configured surface on this DMS build. Prefer the supported in-process DMS route when equivalent, otherwise use the verified DMS IPC endpoint. Use explicit open or a visibility guard so duplicate events cannot toggle it shut. Keep Alt+Space's intentional compact search.
2. Close conflicting popouts, wait for overview to release its input layer, then open once on the originating output. Avoid a Home flash. Make the search field ready for touch typing and restore prior focus on cancellation. Let DMS own results, ranking, plugins, launch and dismissal. If unavailable, show a DMS recovery action. Never open a second search UI.
3. Delete [TabletLauncher.qml](../Surface-11-pro/input/tabletHome/TabletLauncher.qml), its instantiation, deferred search focus, launcher-specific keyboard grab, layout branches and obsolete recent-app model. Retain the dock button itself because `minimizeBadge()` uses it as a fallback destination. Remove the file from both [Surface preflight](../Surface-11-pro/install-surface11.sh) and [the copy list](../Surface-11-pro/input/setup-touch.sh). Clean only the known obsolete plugin file on upgrade, backing up local edits. Remove stale drawer instructions and tests.
4. Keep `libraryApps`, `query` and `openLibrary()` only for **Add to Home** inside the editor. This picker writes a slot and cannot launch an app. Preserve usage history for ordinary Home icons and the existing-window restore path. Test DMS results for apps on `special:tablet-minimized`. If DMS cannot restore them directly, expose a narrow window activation adapter through a supported DMS action. Never reimplement search.
5. Check the broad Hyprland `^dms:.*` no-animation rule against the launcher slide rule. Give exactly one layer ownership of the transition. Do not enable a duplicate stock dock just to get the launcher.

## Window controls and overview

Extend [window-resize.cpp](../plugins/window-resize/window-resize.cpp), which already draws the grip, action strip and preview. Keep its tablet hold-and-release then tap path as well as drag-to-action. Add a discoverable **Window actions** button on the Exposé card for touch, keyboard and accessibility. Both paths must invoke the same validated operation on the original window. Keep desktop click/drag behavior, Super+G float toggle, Super+D maximize and Super+F fullscreen.

| Control | Behavior and reverse operation |
| --- | --- |
| Float / Tile | Float opens at the last usable floating rect or a centered, bounded size. Tile returns to the scrolling layout and restores the former column where possible. Preserve app min/max constraints. |
| Pin across workspaces / Unpin | Expose on floating windows. For tiled windows offer explicit **Float and pin** in More. Pin follows workspaces on its output. Unpin leaves the window floating in place. Use a check and text plus color. **Pin to dock** changes a shortcut only. |
| Maximize / Restore | Fill the usable work area, retain bar and OSK insets, restore prior tile or float geometry. Preserve the previous pin preference when a mode cannot support it. |
| Fullscreen / Exit fullscreen | Use the full display, keep a deliberate exit gesture and keyboard escape route. Restore prior layout and chrome. |
| Minimize / Restore | Animate to the actual icon or a stable dock fallback. Reopen on the current workspace. Record pin, mode, origin and geometry before hiding. Re-pin only after a successful floating restore. |
| Move / Resize | Provide a grip and edge/corner handles, a visible target preview and cancel. Clamp to usable bounds after rotation, scale changes or unplugging. Opposite handles may resize one window together. Keep a reachable grip and respect dialog ownership. |
| Move to workspace / Close | Offer destination list, existing row drag and new workspace. Use normal close requests. Keep the card until the client closes or presents its save dialog. Never force quit on a swipe. |

- Show state-specific verbs, readable labels and disabled reasons. Keep the primary actions in a stable order with overflow on narrow screens. A stationary release opens the sheet. Outside tap, Escape, reverse, timeout or a lost target cancels with no geometry change. Consume the dismissing tap. Keep destructive actions away from frequent targets.
- Bind a request to a live window identity and generation. Current native minimize can unpin before sending `surface11-minimize`, while Home may reject the event during an overlay. Require acceptance before mutating state, confirm workspace change and roll back on rejection. Never minimize a replacement window after an address is reused.
- Recover minimized windows on mode exit, daemon failure or reload. Keep recoverable origin metadata for live windows within the session. Reconcile orphaned `surface11-preview-handoff` and `surface11-overview-hidden` tags and restore only overrides this operation owns. Avoid global tag clearing and stale `no_anim` overrides.
- Preserve Exposé's recent ordering, active workspace filter, horizontal row scrolling, gap insertion, external display ownership and cancellation. [WindowThumbnail.qml](../Surface-11-pro/input/tabletHome/WindowThumbnail.qml) should show live content, then valid cached content, then a themed app fallback. Bound cache size, invalidate on geometry and identity changes and purge on lock. Show an intentional empty state when no apps are open.

## Color and motion

### Follow the active DMS palette

The live DMS primary was `#7ada9e`, while the installed Dux Files and Zen SVGs contained `#ffaceb`. Both light and dark preferences select `dux-icons`. The native plugin reads `DankMaterialShell/dms-colors.json` under the cache root, which was absent. The current file is `dms/dms-colors.json`. Exported Hyprland borders still use `#b1f8ce`. These values are evidence for this session only.

1. Bind [TabletGlyph](../Surface-11-pro/input/tabletHome/TabletGlyph.qml), [TabletIconButton](../Surface-11-pro/input/tabletHome/TabletIconButton.qml), navigation, status, weather, media, lock, power, overview and edit glyphs to semantic DMS roles. Use primary for active indicators, the matching on-color on filled controls, surface text for neutral controls and visible disabled states. Use a contrast scrim for wallpaper labels. Remove unrelated fixed colors including the feedback ring. Keep content artwork and user-selected full-color icons intact.
2. First check whether DMS already owns Dux icon generation. Use one writer. If a bridge is needed, observe the effective palette, mode, icon style and app inventory. Coalesce rapid updates, generate asynchronously into a staging directory and publish only a complete current generation. Preserve the selected recipe. On failure retain the last good theme. A successful isolated proof took about 2.7 s, far too long for the UI thread.

   ```bash
   stage=$(mktemp -d)
   dux-icons --from-dms --app-style themed --out "$stage/dux-icons"
   grep -o 'fill="[^"]*"' "$stage/dux-icons/scalable/apps/dev.duxlabs.files.svg"
   ```

3. Notify DMS through its supported icon refresh mechanism. Invalidate cached resolved sources even when the theme name stays the same. Refresh grid, dock, picker, drag ghost, overview, window fallback and restore image together. Keep previous textures until replacements load. Verify the active DMS launcher and file manager too. A correctly recolored SVG on disk is only half the test.
4. In `refreshHandleColors()` prefer the current XDG cache path, then the legacy one. Parse `colors[mode]` as a complete snapshot, retaining the last valid one on partial writes. Watch replacements outside rendering. Key native icon and label textures by palette revision, state and scale. Current `actionIcon()` uses the neutral text color. Apply active foreground and outline consistently. Replace coarse bitmap glyphs with matching scalable assets where available.
5. Do not re-enable watched Matugen Lua rewrites on every wallpaper change. Sync border roles through a supported runtime update if needed. A theme change must never restart touch, reapply outputs, reset a drag or close a window.

### Transition contract

One owner animates each property. Use [TabletMotion.qml](../Surface-11-pro/input/tabletHome/TabletMotion.qml) for release velocity and shared easing. Bind durations to the effective DMS motion preference after checking how this build interprets `motionDuration: 0`. Respect disabled animations. Never rely on a nonzero animation to run required cleanup.

| Transition | Start and finish conditions | Interruption |
| --- | --- | --- |
| Press, edit, reorder, undo | Feedback on contact. Keep slot geometry stable while the temporary edit page disappears. Use 90–150 ms feedback and 160–220 ms repositioning as initial targets. | Cancel hold on swipe. Reverse from current pose. No launch after drag. |
| Launcher, notifications, Quick Settings, power | Prepare content and backdrop before reveal. Use DMS motion for DMS surfaces. Preserve focus until the next surface accepts it. | Second invocation dismisses or reverses once. No click-through or flash of wallpaper. |
| Minimize, restore, overview | Capture a valid preview before hiding live content. Transfer at identical rect, crop, scale, clipping and radius. Use the current 355–370 ms settle as a baseline. Reveal the ready live window under the preview before fading it. | Reverse with current velocity. After capture failure leave live content up or use the icon fallback. Always clear tags and release grabs. |
| Workspace row and reflow | Snapshot geometry, move one visual per window and settle on acknowledged workspace membership. | A canceled insert changes no numbering. Window closure removes its preview. |
| Lock, unlock, turn, posture change | Opaque first frame for protected transitions. Wait for valid output and correct layout. Begin Home entrance only if Home is the destination. | Lock preempts. Reduced motion skips transforms and wiggle while preserving feedback, state and coverage. |

Audit `entryDeadline` in Exposé. The current timeout falls through to minimize for non-overview outcomes, including a possible pending return. Handle return, no decision, overview and minimize explicitly. In Home, a 100 ms move timeout invokes the ready callback without confirming the move. On timeout query actual state, then finish or restore. Keep deadlines for recovery only. Test the [minimize shader](../Surface-11-pro/input/tabletHome/tablet-minimize.vert) against its shipped QSB, plus a missing-shader fallback. Avoid stacking compositor wobble, motion blur and QML movement on the same handoff.

## Verification

### Repeatable baseline

Run from the checkout root. The last two camera and kernel checks require their local dependencies and a pinned kernel archive. Use the Qt 6 binary path explicitly. The unqualified `qmlformat` here resolves to a different version.

```bash
set -euo pipefail
python3 -B -m unittest discover -s tests -p 'test_*.py'
python3 -B -m unittest discover -s Surface-11-pro/tests -p 'test_*.py'
git ls-files -z '*.qml' | xargs -0 -n1 /usr/lib/qt6/bin/qmlformat >/dev/null
qmllint -I /usr/lib/qt6/qml Surface-11-pro/input/touch-effects.qml
git ls-files -z '*.lua' | xargs -0 -n1 luac -p
git ls-files -z '*.sh' | xargs -0 -n1 bash -n
git ls-files -z '*.fish' | xargs -0 -n1 fish --no-config --no-execute
desktop-file-validate .local/share/applications/*.desktop
build=$(mktemp -d)
bash Surface-11-pro/input/build-touch-observer.sh "$build/observer.so"
bash plugins/window-resize/build.sh "$build/resize.so"
./install.sh configs --dry-run
./reload-packages.sh --dry-run
bash Surface-11-pro/tests/check-relay.sh
python3 -B Surface-11-pro/tests/check-relay-lifecycle.py
dbus-run-session -- python3 -B Surface-11-pro/tests/check-publisher.py
bash Surface-11-pro/tests/check-kernel-patches.sh Surface-11-pro/surface-kernel-build/linux-7.3.2.tar.xz
```

Collect live status separately in a test session. The DMS IPC help lists available targets. Inspect the journal locally for warnings. Redact any input data before sharing logs.

```bash
dms version
dms ipc -h
hyprctl configerrors
hyprctl plugin list
hyprctl getoption cursor:hide_on_touch
hyprctl getoption cursor:invisible
hyprctl -j monitors | jq 'map({name,width,height,scale,transform,refreshRate,dpmsStatus})'
systemctl --user is-active dms.service ydotool.service surface11-{touch,autorotate,power-button}.service
```

### Build the missing automation

- Extend [the Surface tests](../Surface-11-pro/tests/) with fake sensor, compositor, lock and clock adapters. Drive lock requests at each rotation phase, delayed acknowledgments, dropped contacts, stale callback IDs, repeated key cancellation, failed plugin activation and restart. Assert side effects and their order, including absence of forbidden capture or input.
- Add Qt Quick tests with injectable Home policy, toy desktop entries and mock DMS services. Exercise touch, mouse and keyboard independently. Check focus, hit regions, state and persistence. Run a separate integration job in the matching DMS runtime for real imports, plugin lifecycle, shader load, layer masks, keyboard focus and IPC. Fail on new binding loops or undefined properties.
- Factor native hit testing, action eligibility, clamp math and color loading into testable functions. Replay traces for release before hold, drag outside, device cancel, monitor loss, second finger, tap after release and target closure. Run an isolated Hyprland session for final compositor assertions.
- Turn the following geometry proof into a test against the actual implementation. It checks backing coverage only. Also render the real overlay on a synthetic nonblack checkerboard and assert a fully covered alpha mask at every frame, including before and after configure.

```python
from itertools import permutations, product
from math import cos, radians, sin

def viewport(t):
    return (960, 1440) if t % 2 else (1440, 960)

for old, new in permutations(range(4), 2):
    w, h = viewport(old)
    W, H = viewport(new)
    for i in range(381):
        a = radians(((new - old + 1) % 4 - 1) * 90 * (1 - i / 380))
        c, s = cos(a), sin(a)
        k = max((W*abs(c) + H*abs(s))/w, (W*abs(s) + H*abs(c))/h)
        for x, y in product((-W/2, W/2), (-H/2, H/2)):
            assert abs(c*x + s*y) <= k*w/2 + 1e-7
            assert abs(-s*x + c*y) <= k*h/2 + 1e-7
```

### Test matrix and expected results

**Every row below requires a fresh result on the candidate build.** Record build, profile, plugin revisions, input device, output transform, power source, steps, expected/actual result, evidence and issue ID. Use Pass, Fail, Blocked or Unrun. Copy this header into the release tracker.

```csv
test_id,build,profile,plugin_versions,input,output,transform,power,steps,expected,actual,status,evidence,issue
```

Record an explicit reason for any inapplicable platform case. Keep real credentials, personal notifications and screen content out of artifacts. For lock testing use a disposable account, a recovery session and an external camera with dummy content. Never capture credentials.

Run the core walkthrough in all three Home modes, portrait both ways, landscape both ways, AC and battery, with touch alone, folded and attached cover, Bluetooth keyboard, pen and mouse. Exercise 120 Hz and 60 Hz, HDR and SDR where available, and an external monitor with different scale, including a negative origin. Run desktop regressions on HP and automatic profiles. Use pairwise combinations for peripheral permutations and all directed orientation pairs for rotation.

| ID | Exercise | Pass condition |
| --- | --- | --- |
| B1 | Fresh Surface setup, existing profile upgrade, shared config sync twice, rotation-only and touch-only setup | Optional modules resolve. No duplicate hooks, shortcuts or user services. No lost local data. |
| B2 | Cold boot, login, logout, DMS reload, Hyprland reload, plugin disable/re-enable and ABI mismatch | Correct session and output, no stale socket or invisible windows. Missing plugin degrades with a clear diagnostic. Rebuild loads next session. |
| B3 | Switch all three bar policies, edit a bar while active, crash and restart shell, attach display | One intended dock and status surface per output. User changes survive. No temporary desktop flash. |
| L1 | Lock from shortcut, power, idle on AC/battery and logind during Home, app, edit, overview and OSK | One secure owner, no open shell interaction, preview or screenshot after request. No duplicate lock on wake. |
| L2 | Turn, hotplug, fold and wake at cover, keypad, partial entry, failed auth and success | Stable orientation, correctly placed controls and input. No wallpaper-only gap, stale keys or exposed app frame. |
| L3 | Tap and hold around 800 ms. Wake at 59, 60 and 61 seconds. Suspend mid-gesture, resume by button, repeat | Exactly one action. Expired grace requires secure lock. No wake-then-immediately-sleep or menu in screenshot. |
| L4 | No PIN, 6/12-digit and legacy PIN, wrong PIN, password symbols, hardware keyboard, missing helper, slow PAM, DMS crash | Failures remain protected. Working account fallback, retry delay, cleared input and recovery with no second lock. |
| R1 | Lock before capture, while waiting, during configure and mid-sweep. Toggle manual inhibit. Simulate flat, jitter, disconnect and resume | No protected capture or post-lock replay. Respect inhibit. Fresh stable reading before resuming. |
| R2 | All 12 turns with grid, full-screen video, two windows and OSK | No black edges, crop jump, stale final orientation, double rotation or cursor. Touch and pen land on five markers. |
| R3 | Missing grim, slow image, failed transform, helper exit, target unplug, forced reload | No stuck overlay, leaked snapshot, disabled global motion or wrong external mapping. |
| R4 | Reverse immediately, repeat a turn during settle and wake with a changed orientation | Latest valid target wins once. No intermediate reflow flash or queued tap on the new geometry. |
| K1 | Open and close from every entry point 20 times. Rapid toggle, pin, float, dock and hide | Single keyboard, consistent status, stable text focus and no invisible input area. |
| K2 | Type a fixed mixed-case sentence with punctuation, correction, repeat and Enter in GTK, Qt, Zen, Electron, terminal, XWayland and DMS search | Exact expected text and event order. Zero duplicates, stuck modifiers, unintended shortcuts or focus theft. |
| K3 | Last-line field, manual dismissal, change focus mid-key, rotate while typing, attach keyboard and lock mid-press | Caret visible, insets restored and no late text delivered to the next target. |
| K4 | Missing plugin, missing socket, denied access and daemon restart | Honest status, useful recovery, no replay after retry. Lock keyboard remains usable. |
| T1 | Alternate finger, physical keys, trackpad, mouse, stylus hover and palm contact | Cursor follows the last real pointer. No touch hover, pointer flash, stray dot or unintended click. |
| T2 | Scroll documents, select text, pinch maps, draw to all edges, use browser tabs below top grip | Client receives normal touch exactly once. No resize, navigation, swallowed top tap or duplicate replay. |
| T3 | Test every gesture above and just below distance, direction, speed and hold thresholds. Reverse, add a finger or cancel | One intended result or clean return. App and shell never both commit. |
| T4 | Disconnect observer, cancel during lock, change output and reuse contact ID | No stuck ring, frozen overview or later phantom gesture. Normal app taps survive. |
| H1 | Focus tiled, floating, pinned, external and special-workspace apps. Try each edit route. Focus an app during hold, drag and deferred drop | No edit, lost focus, selection or layout write. On clear Home the same controls work. |
| H2 | Tap center, last inside pixel, one pixel outside, clipped corner, label, gap, blank slot, remove and plus at multiple densities | Exactly the visible control acts once. Swipe still pages. Keyboard and accessibility actions work. |
| H3 | Open dock launcher, center pull and Super+Space with plugins, OSK and external screen. Search, launch, cancel and reopen | Same DMS results and preferences. One layer and one focus transfer. No custom panel or ghost grab. |
| H4 | Use Add to Home, swap, cross pages, fill dock, remove, undo, resize grid, rotate, reinstall app and restart | No accidental launch, duplicated pin, shifted page, lost slot or overwritten custom widgets. |
| H5 | Upgrade from the old launcher, restore pinned plugins and load from a clean checkout | No dependency on the retired QML. No stale launcher branch. Existing icons restore minimized apps correctly. |
| C1 | Change wallpaper twice quickly, switch light/dark and manual palettes with Home and native controls visible | Final palette wins across all icons, badges, handles, borders and widgets. No shell reload, washed-out glyph, old tile or blank frame. |
| C2 | Missing theme tool, malformed cache, partial writes, unchanged theme name, failed generation, newly installed app | Last valid theme remains visible, recovery updates once. No infinite watcher loop. |
| M1 | Record each transition cold and warm, then interrupt at 10%, 50% and 90% by reversal, focus loss, lock or closing the client | One visible representation, no hole, flash, position jump, stuck tag or stale click target. |
| M2 | Slow or deny capture, disable blur, remove shader in fixture, saturate preview cache, use protected video | Intentional icon fallback. Window remains reachable. No blank card replaces a good frame. |
| M3 | Repeat with animations disabled, reduced motion, 60/120 Hz and low power | Same end state, drag tracks the finger and no cleanup waits forever for an animation. |
| W1 | Exercise every action by hold/tap, drag/drop, menu and keyboard where mapped. Cancel just outside the target | Same result per action. Preview restores exactly on cancellation. App dialogs stay attached. |
| W2 | Tile → float → pin → switch workspace → minimize → restore → unpin → tile. Repeat through maximize and fullscreen | Original app and expected pin state, usable geometry and correct workspace. Dock pins unchanged. |
| W3 | Resize opposite edges, rotate, unplug output, exit tablet mode and restart DMS mid-minimize | No offscreen grip, lost app, duplicate preview or stranded hidden workspace. |
| W4 | Move across existing workspaces, insert a gap, cancel, use named desktops, close last window and trigger an unsaved prompt | Correct ordering and focus, untouched unrelated displays, no lost document or accidental close. |
| D1 | DMS Wi-Fi, Bluetooth, volume, audio route, brightness, night mode, battery, idle inhibitor, media keys and OSD | One visible state per action. Hardware changes reflect back. Volume keys still work under the configured lock policy. |
| D2 | Weather offline, media inactive, missing wallpaper, notification/DND, clipboard, clock, location/time-zone changes and large text | Graceful placeholders, battery fallback, correct time format, no stale popouts, overlapping cards or private lock content. |
| D3 | Phone plugin and pinned mirror, KDE Connect, Cast, Miracast, screen-share portal, WayVNC and Quick Capture in a controlled lab | Correct display and permission prompts, touch coordinates and disconnect cleanup. No duplicate mirror or protected lock capture. |
| D4 | Front/rear camera, concurrent portal clients, idle/reopen, camera switching, Howdy preview and password fallback | Correct lens, stable image, released resources and recovery. Follow [camera checks](../Surface-11-pro/docs/camera.md) and [kernel checks](../Surface-11-pro/docs/kernel.md). |
| D5 | Kitty, Fish, Starship, DMS terminal palette, keyd Ctrl/Alt and Caps behavior, browser/Electron IME, desktop-file launch and file arguments | One usable prompt and app instance per expected action, correct scaling, shortcuts, accent and text input. Check the MuseScore category hint against real DMS search results and remove redundant categories if results repeat. Preserve intentional shell customizations. |
| D6 | MuseScore with VST editor, Audacity, Spotify Connect, Sonora, audio route changes, playback during workspace and power transitions | Usable XWayland scaling, no extra title bars, stranded dialogs, broken playback or audio reopen hang. |
| D7 | Package sync preview, installer backup/restore, driver detection, Bluetooth reconnect, NPU check, printing discovery, trusted-network firewall and timezone dispatch | Correct device scope, preserved boot packages and settings. No new network exposure. Optional missing hardware is reported. |
| D8 | HP and auto laptop login, trackpad gestures, shortcuts, monitor change, desktop resize, external keyboard and suspend | No Surface-only units, tablet surfaces or forced output settings. Existing desktop behavior remains available. |
| A1 | Keyboard-only traversal, touch-only navigation, screen reader, large fonts, long translated strings, light/dark wallpaper and motion reduction | Named controls, announced state, visible focus, readable contrast, no clipped text, traps or gesture-only commands. |
| A2 | Repeat the opening walkthrough 30 times, then two hours of alternating apps, rotations, locks and docking | No crash, steady growth in retained previews, leaked process, lost input, unresponsive action or persistent policy change. |

### Performance and visual sign-off

The following targets are proposals. Establish measured baselines first. Profile the stable, clean build and the candidate on the same power profile and refresh rate.

- Record at least 30 warm runs per core transition plus five cold runs. Use monotonic event timestamps, compositor presentation intervals, and external high-frame-rate video if capture misses a panel flash. Retain anonymized traces with input, start, first visible response, destination ready, handoff and completion. Separate sensor debounce from animation latency.
- Aim for p95 contact-to-visible-feedback ≤50 ms, warm keyboard or launcher first usable frame ≤200 ms and drag response within two display intervals. Count missed presentation deadlines at the actual refresh rate. Budget 8.33 ms at 120 Hz and 16.67 ms at 60 Hz. Target ≥99% on-time animated frames and no unexplained stall over two intervals. Report cold-start and tail latency separately.
- Step through a nonblack calibration scene with distinct corners, borders and a moving marker. Compare each frame to the expected coverage mask. Reject a single exposed edge, duplicate moving window, stale flash, sudden scale change, one-frame cursor or desktop exposure during protected transitions. Inspect real dark content separately to avoid misclassifying intentional black pixels. Verify visually on the panel as well as in captures.
- Compare idle CPU, wakeups, memory and battery draw before and after with equal brightness and connectivity. Watch the rotation polling loop, preview retention, icon builds and service retries. Bound work when idle, locked or display-off. Document any regression and its cause before release.

## Rollout

1. Keep fixtures for a clean installation, the current local deployment and an upgraded checkout. Back up the existing profile, shared drop-ins, app layout, widget placement and plugin state locally. Exclude secrets from test bundles. Rehearse restore in the fixture before testing authentication changes.
2. Roll out session safety first. Test in a disposable session with a known working account password. Keep the standard DMS lock path available for future sessions. Do not hot-reload an acquired lock or a native compositor plugin. Keep a known good build alongside the candidate.
3. Deploy the shared config and Surface-specific files as separate steps. Verify file manifests, ABI and DMS revisions before activation. The shared installer alone does not deploy all Surface helpers. Compare the result of fresh install, upgrade and repeat sync. Leave unrelated user files and HP settings intact.
4. If a gate fails, revert the affected component and matching settings in the test environment, recover visible windows, clear only owned temporary state and enter a new session. Preserve the previous verified lock owner. Retest the failing ID and its adjacent transitions. A launcher rollback restores a known good DMS route.
5. Update [the root guide](../README.md), [Surface guide](../Surface-11-pro/README.md) and [tablet instructions](../Surface-11-pro/docs/tablet.md) together. Retire the old AGS introduction, custom search descriptions and conflicting plugin names. Document gesture alternatives, lock behavior, actual prerequisites and recovery. Publish the tested version matrix, issue links, measurements and redacted evidence. Unrun checks remain visible and cannot be counted as passing.
