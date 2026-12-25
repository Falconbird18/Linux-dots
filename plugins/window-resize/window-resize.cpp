// SPDX-License-Identifier: MIT
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/config/shared/actions/ConfigActions.hpp>
#include <hyprland/src/render/pass/RectPassElement.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/GlobalWindowController.hpp>
#include <hyprland/src/desktop/state/ViewState.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/view/window/WindowEffectsController.hpp>
#include <hyprland/src/ipc/s2/S2.hpp>
#include <hyprland/src/layout/LayoutManager.hpp>
#include <hyprland/src/layout/supplementary/DragController.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/SessionLockManager.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopTimer.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/pointer/cursor/CursorShapeOverrideController.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/render/transformer/TransformerList.hpp>
#include <hyprland/src/state/MonitorState.hpp>

#include <drm_fourcc.h>
#include <json-c/json.h>
#include <hyprland/protocols/wlr-layer-shell-unstable-v1.hpp>

#include <algorithm>
#include <array>
#include <bitset>
#include <charconv>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <format>
#include <linux/input-event-codes.h>
#include <map>
#include <stdexcept>
#include <tuple>
#include <vector>

namespace {
using namespace Layout;
using namespace Fullscreen;
using namespace Desktop::View;

constexpr double THICKNESS = 6;
constexpr double PADDING = 12;
constexpr double SIDE_LENGTH = 152;
constexpr double MOUSE_SLOP = 16;
constexpr double TOUCH_SLOP = 21;
constexpr double OUTSIDE_GRAB = 4;
constexpr double TITLE_HEIGHT = 28;
constexpr double FULLSCREEN_GRIP_INSET = 32;
// Hyprland's border is positioned at priority 10000.
constexpr uint32_t TITLE_BORDER_PRIORITY = 10001;
constexpr double PREVIEW_SCALE = 0.75;
constexpr double DRAG_THRESHOLD = 12;
constexpr double FREE_MOVE_THRESHOLD = 28;
constexpr auto IDLE_DISMISS_DELAY = std::chrono::seconds(5);
constexpr double ACTION_HEIGHT = 40;
constexpr double PANEL_HEIGHT = 56;
constexpr auto HOLD_DELAY = std::chrono::milliseconds(650);
constexpr auto FADE_DURATION = std::chrono::milliseconds(180);
constexpr auto FADE_FRAME = std::chrono::milliseconds(16);

constexpr std::array HANDLES{CORNER_TOPLEFT, CORNER_TOPRIGHT, CORNER_BOTTOMRIGHT, CORNER_BOTTOMLEFT,
    CORNER_RIGHT, CORNER_LEFT};
constexpr size_t TOP_HANDLE = HANDLES.size();
constexpr std::array CURSORS{"nwse-resize", "nesw-resize", "nwse-resize", "nesw-resize",
    "ew-resize", "ew-resize"};
using HandleMask = std::bitset<HANDLES.size()>;
using namespace Pointer::Cursor;

struct Handle {
    PHLWINDOWREF window;
    size_t index;

    bool top() const { return index == TOP_HANDLE; }
    eRectCorner edge() const { return HANDLES[index]; }
};

struct Contact {
    Handle handle;
    Vector2D point;
    bool dragging = false;
    bool previewGrab = false;
};

struct TouchContact : Contact {
    PHLMONITORREF monitor;
    WP<ITouch> device;
    ITouch::SDownEvent down;
    std::optional<ITouch::SMotionEvent> lastMotion;
    std::optional<Time::steady_tp> deadline;
    bool ready = false;
    CHyprSignalListener deviceCancel, deviceRemoved;
};

HANDLE plugin;
CHyprSignalListener buttonListener, moveListener, dragEndedListener, windowClosedListener;
CHyprSignalListener touchDownListener, touchMoveListener, touchUpListener;
CHyprSignalListener windowOpenedListener, renderListener;
std::optional<Handle> hover;
SP<CEventLoopTimer> hoverTimer, touchTimer, fadeTimer, previewTimer;
std::optional<Vector2D> lastPointerPosition;
bool hoverVisible = false;
std::optional<Contact> mousePress;
std::map<int32_t, TouchContact> touches;
bool replayingTouch = false;
bool cursorOverridden = false;
bool mouseCaptured = false;

class ResizePreview : public Render::IWindowTransformer {
  public:
    explicit ResizePreview(Vector2D anchorOffset) : m_anchorOffset(anchorOffset) {}

    Vector2D translation;
    double scale = 1;
    bool enabled = true;

    bool active() const override { return enabled; }
    bool blocksDirectScanout() const override { return enabled; }
    bool allocatesOutputBuffer() const override { return false; }

    CBox transformedExtents(const CBox& box) const override {
        return {box.pos() + m_anchorOffset * (1 - scale) + translation, box.size() * scale};
    }

    CBox transformBoxForDamage(const CBox& box) const override {
        return transformedExtents(box).expand(4);
    }

    CBox sourceBoxForOutput(const CBox& output, const CBox& input) const override {
        const auto origin = transformedExtents(input).pos();
        return {input.pos() + (output.pos() - origin) / scale, output.size() / scale};
    }

    Render::SWindowTransformBuffer transform(Render::CRenderContext&,
            const Render::SWindowTransformBuffer& input, const Render::SWindowTransformContext& context) override {
        const auto monitor = context.monitor.lock();
        if (!monitor)
            return input;
        const auto anchor = (context.currentBox.pos() + m_anchorOffset) * monitor->m_scale;
        // The framebuffer already contains the window. Scale its destination rectangle.
        return {input.framebuffer, CBox{anchor + (input.box.pos() - anchor) * scale +
            translation * monitor->m_scale, input.box.size() * scale}};
    }

  private:
    Vector2D m_anchorOffset;
};

struct ResizeMode {
    PHLWINDOWREF window;
    Vector2D start;
    Vector2D delta;
    std::optional<int32_t> touch;
    Time::steady_tp started;
    PHLMONITORREF panelMonitor;
    Vector2D pointer;
    double progress = 0;
    bool closing = false;
    double closingFrom = 0;
    Vector2D closingTranslation;
    bool tablet = false;
    bool minimize = false;
    std::optional<Time::steady_tp> idleDeadline;
};

std::optional<ResizeMode> resizeMode;

bool inTabletMode() {
    const auto* runtime = std::getenv("XDG_RUNTIME_DIR");
    const auto* session = std::getenv("HYPRLAND_INSTANCE_SIGNATURE");
    if (!runtime || !session)
        return false;
    std::ifstream mode(std::filesystem::path(runtime) / (std::string("surface11-tablet-") + session));
    char value = '0';
    return (mode >> value) && value == '1';
}

bool canUseTop(const PHLWINDOW& owner) {
    return owner && owner->mapped() && !owner->isHidden() && owner->layoutTarget() && !g_pSessionLockManager->isSessionLocked() &&
        !g_pSeatManager->m_seatGrab && !g_pInputManager->pointerConstraints().nativeActive();
}

CBox titleBox(const PHLWINDOW& owner, double progress = 0) {
    auto box = owner->getWindowMainSurfaceBox();
    box.y -= TITLE_HEIGHT * progress;
    box.h = TITLE_HEIGHT;
    return box;
}

CBox titleGripBox(const PHLWINDOW& owner, double progress = 0) {
    auto box = titleBox(owner, progress);
    if (Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN))
        box.y += FULLSCREEN_GRIP_INSET * (1 - progress);
    return box;
}

void updateTitleBorder(const PHLWINDOW& owner);

CBox titleHandle(const CBox& title, double width) {
    width = std::min(width, title.w);
    return {title.x + (title.w - width) / 2, title.y, width, title.h};
}

void damagePanel(const PHLMONITOR& monitor) {
    if (monitor)
        g_pHyprRenderer->damageBox({monitor->m_position, {monitor->m_size.x, PANEL_HEIGHT}});
}

void damagePreview(const PHLWINDOW& owner, const ResizePreview& preview) {
    const auto box = owner->getFullWindowBoundingBox();
    g_pHyprRenderer->damageBox(box.copy().expand(4));
    g_pHyprRenderer->damageBox(preview.transformedExtents(box).expand(4));
}

void clearResizeMode() {
    if (!resizeMode)
        return;
    const auto owner = resizeMode->window.lock();
    damagePanel(resizeMode->panelMonitor.lock());
    resizeMode.reset();
    previewTimer->updateTimeout(std::nullopt);
    if (!owner)
        return;
    const auto& transformers = owner->effects().transformers();
    if (auto* preview = transformers->get<ResizePreview>()) {
        damagePreview(owner, *preview);
        preview->enabled = false;
        transformers->removeInactive();
    }
    updateTitleBorder(owner);
    g_pHyprRenderer->damageWindow(owner);
}

void endResizeMode() {
    if (!resizeMode || resizeMode->closing)
        return;
    const auto owner = resizeMode->window.lock();
    const auto* preview = owner ? owner->effects().transformers()->get<ResizePreview>() : nullptr;
    if (!preview) {
        clearResizeMode();
        return;
    }
    resizeMode->closingFrom = resizeMode->progress;
    resizeMode->closing = true;
    resizeMode->started = Time::steadyNow();
    resizeMode->idleDeadline.reset();
    resizeMode->closingTranslation = preview->translation;
    previewTimer->updateTimeout(FADE_FRAME);
}

void animatePreview() {
    if (!resizeMode)
        return;
    const auto owner = resizeMode->window.lock();
    if (!canUseTop(owner)) {
        clearResizeMode();
        return;
    }
    if (resizeMode->idleDeadline && Time::steadyNow() >= *resizeMode->idleDeadline)
        endResizeMode();
    if (!resizeMode)
        return;
    auto* preview = owner->effects().transformers()->get<ResizePreview>();
    if (!preview) {
        clearResizeMode();
        return;
    }
    const auto elapsed = Time::steadyNow() - resizeMode->started;
    const double t = std::clamp(std::chrono::duration<double>(elapsed) /
        std::chrono::duration<double>(FADE_DURATION), 0.0, 1.0);
    // Submit the identity transform before handing rendering back to the live window.
    if (resizeMode->closing && t == 1 && resizeMode->progress == 0 &&
        preview->scale == 1 && preview->translation == Vector2D{}) {
        const bool minimize = resizeMode->minimize;
        clearResizeMode();
        if (minimize) {
            if (owner->m_state & WINDOW_STATE_PINNED)
                (void)Config::Actions::pinWindow(Config::Actions::TOGGLE_ACTION_DISABLE, owner);
            IPC::Socket2::sock()->postEvent({"surface11-minimize", std::format("{:p}", static_cast<const void*>(owner.get()))});
        }
        return;
    }
    const double eased = t * t * (3 - 2 * t);
    const double progress = resizeMode->closing ? resizeMode->closingFrom * (1 - eased) : eased;
    const double scale = std::lerp(1.0, PREVIEW_SCALE, progress);
    auto translation = resizeMode->delta;
    if (resizeMode->closing)
        translation = resizeMode->closingTranslation * (1 - eased);
    else if (const auto monitor = owner->m_monitor.lock()) {
        const auto top = owner->getWindowMainSurfaceBox().y - monitor->m_position.y;
        translation.y += std::max(0.0, TITLE_HEIGHT + 24 - top) * progress;
    }
    if (preview->scale != scale || preview->translation != translation || resizeMode->progress != progress) {
        damagePreview(owner, *preview);
        preview->scale = scale;
        preview->translation = translation;
        resizeMode->progress = progress;
        damagePreview(owner, *preview);
        damagePanel(resizeMode->panelMonitor.lock());
    }
    // Keep checking for lock or a seat grab even after the animation ends.
    previewTimer->updateTimeout(t < 1 || resizeMode->closing ? FADE_FRAME : std::chrono::milliseconds(100));
}

bool beginResizeMode(const PHLWINDOW& owner, Vector2D point, std::optional<int32_t> touch = std::nullopt) {
    if (resizeMode || !canUseTop(owner) || g_layoutManager->dragController()->target())
        return false;

    resizeMode = ResizeMode{owner, point, {}, touch, Time::steadyNow(),
        State::monitorState()->query().vec(point).run(), point};
    const auto monitor = owner->m_monitor.lock();
    resizeMode->tablet = monitor && monitor->m_name == "eDP-1" && inTabletMode();
    // Keep the source framebuffer bounds stable while the title bar slides.
    updateTitleBorder(owner);
    const auto box = owner->getFullWindowBoundingBox();
    owner->effects().transformers()->emplace<ResizePreview>(point - box.pos());
    damagePanel(resizeMode->panelMonitor.lock());
    g_pHyprRenderer->damageWindow(owner);
    animatePreview();
    return true;
}

void movePreview(Vector2D point) {
    if (!resizeMode || resizeMode->closing)
        return;
    resizeMode->pointer = point;
    if (const auto monitor = State::monitorState()->query().vec(point).run();
        monitor && resizeMode->panelMonitor.lock() != monitor) {
        damagePanel(resizeMode->panelMonitor.lock());
        resizeMode->panelMonitor = monitor;
    }
    damagePanel(resizeMode->panelMonitor.lock());
    resizeMode->delta = mousePress && !resizeMode->touch ? point - mousePress->point : point - resizeMode->start;
    animatePreview();
}

double roundedInset(double radius, double y, double power) {
    if (y >= radius || radius <= 0)
        return 0;
    return radius * (1 - std::pow(1 - std::pow(1 - std::max(0.0, y) / radius, power), 1 / power));
}

bool isCorner(eRectCorner edge) {
    return (edge & (CORNER_TOP | CORNER_BOTTOM)) && (edge & (CORNER_LEFT | CORNER_RIGHT));
}

CBox insetBox(CBox box) {
    const double inset = std::min(PADDING, std::min(box.w, box.h) / 4);
    return {box.x + inset, box.y + inset, box.w - 2 * inset, box.h - 2 * inset};
}

CBox handleBox(const CBox& box, eRectCorner edge, double radius) {
    const double w = std::min(box.w / 4, radius + 28);
    const double h = std::min(box.h / 4, radius + 28);
    const double sideHeight = std::min(SIDE_LENGTH, box.h - 2 * h);
    const double stroke = std::min(THICKNESS, std::min(box.w, box.h) / 4);
    if (isCorner(edge))
        return {edge & CORNER_RIGHT ? box.x + box.w - w : box.x,
                edge & CORNER_BOTTOM ? box.y + box.h - h : box.y, w, h};
    return {edge == CORNER_RIGHT ? box.x + box.w - stroke : box.x,
            box.y + (box.h - sideHeight) / 2, stroke, sideHeight};
}

double insetRadius(const CBox& outer, const CBox& inner, float radius) {
    return std::max(0.0, std::min<double>(radius, std::min(outer.w, outer.h) / 2) - (inner.x - outer.x));
}

std::optional<size_t> handleAt(const CBox& outer, const Vector2D& point, float rounding, double slop) {
    if (!CBox(outer.x - OUTSIDE_GRAB, outer.y - OUTSIDE_GRAB,
            outer.w + 2 * OUTSIDE_GRAB, outer.h + 2 * OUTSIDE_GRAB).containsPoint(point))
        return std::nullopt;
    const auto box = insetBox(outer);
    const double radius = insetRadius(outer, box, rounding);
    double best = slop * slop;
    std::optional<size_t> selected;
    for (size_t i = 0; i < HANDLES.size(); ++i) {
        const auto bounds = handleBox(box, HANDLES[i], radius);
        const double dx = point.x - std::clamp(point.x, bounds.x, bounds.x + bounds.w);
        const double dy = point.y - std::clamp(point.y, bounds.y, bounds.y + bounds.h);
        const double distance = dx * dx + dy * dy;
        if (distance < best) {
            best = distance;
            selected = i;
        }
    }
    return selected;
}

struct HandleColors {
    uint32_t accent = 0xb1f8ce;
    uint32_t outline = 0x577d6f;
    uint32_t surface = 0x141e19;
    uint32_t container = 0x25332c;
    uint32_t selected = 0x395448;
    uint32_t text = 0xe2eee7;
    bool operator==(const HandleColors&) const = default;
};

HandleColors handleColors;

uint32_t paletteColor(json_object* palette, const char* key, uint32_t fallback) {
    json_object* entry = nullptr;
    if (!json_object_object_get_ex(palette, key, &entry) || !json_object_is_type(entry, json_type_string))
        return fallback;
    const std::string_view color = json_object_get_string(entry);
    if (color.size() != 7 || color.front() != '#')
        return fallback;
    uint32_t rgb = 0;
    const auto end = color.data() + color.size();
    const auto result = std::from_chars(color.data() + 1, end, rgb, 16);
    return result.ec == std::errc{} && result.ptr == end ? rgb : fallback;
}

void refreshHandleColors() {
    const auto* cache = std::getenv("XDG_CACHE_HOME");
    const auto* home = std::getenv("HOME");
    if ((!cache || !*cache) && !home)
        return;
    const auto root = cache && *cache ? std::filesystem::path(cache) :
        std::filesystem::path(home) / ".cache";
    auto path = root / "dms/dms-colors.json";
    std::error_code pathError;
    if (!std::filesystem::exists(path, pathError))
        path = root / "DankMaterialShell/dms-colors.json";
    static std::optional<std::filesystem::file_time_type> previousWrite;
    std::error_code error;
    const auto written = std::filesystem::last_write_time(path, error);
    if (error || written == previousWrite)
        return;

    const std::unique_ptr<json_object, decltype(&json_object_put)> palette(
        json_object_from_file(path.c_str()), json_object_put);
    json_object* modes = nullptr;
    json_object* mode = nullptr;
    json_object* colors = nullptr;
    if (!palette || !json_object_object_get_ex(palette.get(), "colors", &modes) ||
        !json_object_object_get_ex(palette.get(), "mode", &mode) ||
        !json_object_is_type(mode, json_type_string) ||
        !json_object_object_get_ex(modes, json_object_get_string(mode), &colors))
        return;

    handleColors.accent = paletteColor(colors, "primary", handleColors.accent);
    handleColors.outline = paletteColor(colors, "outline", handleColors.outline);
    handleColors.surface = paletteColor(colors, "surface", handleColors.surface);
    handleColors.container = paletteColor(colors, "surface_container_high", handleColors.container);
    handleColors.selected = paletteColor(colors, "surface_container_highest", handleColors.selected);
    handleColors.text = paletteColor(colors, "on_surface", handleColors.text);
    previousWrite = written;
}

CHyprColor color(uint32_t rgb, float alpha = 1.F) {
    return {float((rgb >> 16) & 255) / 255, float((rgb >> 8) & 255) / 255,
        float(rgb & 255) / 255, alpha};
}

void drawRect(Render::CRenderContext& ctx, CBox box, const Vector2D& offset,
              double scale, uint32_t rgb, double rounding = 0, float alpha = 1.F,
              float roundingPower = 2.F) {
    box.translate(offset).scale(scale).round();
    if (box.w <= 0 || box.h <= 0)
        return;
    CRectPassElement::SRectData data{};
    data.box = box;
    data.color = color(rgb, alpha);
    data.round = std::min<double>(rounding * scale, std::min(box.w, box.h) / 2);
    data.roundingPower = roundingPower;
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CRectPassElement>(data));
}

struct Fade {
    float opacity = 0;
    float from = 0;
    bool shown = false;
    Time::steady_tp started{};

    bool advance(Time::steady_tp now) {
        const float target = shown ? 1.0F : 0.0F;
        if (opacity == target)
            return false;
        const float elapsed = std::chrono::duration<float>(now - started).count();
        const float duration = std::chrono::duration<float>(FADE_DURATION).count();
        const float t = std::clamp(elapsed / duration, 0.0F, 1.0F);
        opacity = std::lerp(from, target, t * t * (3 - 2 * t));
        return opacity != target;
    }

    bool show(bool next, Time::steady_tp now) {
        if (shown == next)
            return false;
        advance(now);
        from = opacity;
        shown = next;
        started = now;
        return true;
    }
};

class TitleDecoration : public IHyprWindowDecoration {
  public:
    TitleDecoration(PHLWINDOW owner, bool background) :
        IHyprWindowDecoration(owner), m_background(background) {}

    SDecorationPositioningInfo getPositioningInfo() override {
        if (!m_background)
            return {};
        const double height = resizeMode && resizeMode->window.lock() == owningWindow()
            ? TITLE_HEIGHT : 0;
        return {.policy = DECORATION_POSITION_STICKY, .edges = DECORATION_EDGE_TOP,
            .priority = TITLE_BORDER_PRIORITY, .desiredExtents = {{0.0, height}, {0, 0}}};
    }
    Fade fade;
    void onPositioningReply(const SDecorationPositioningReply&) override {}
    eDecorationType getDecorationType() override { return DECORATION_CUSTOM; }
    eDecorationLayer getDecorationLayer() override {
        return m_background ? DECORATION_LAYER_UNDER : DECORATION_LAYER_OVER;
    }
    uint64_t getDecorationFlags() override {
        return m_background ? DECORATION_PART_OF_MAIN_WINDOW : 0;
    }
    std::string getDisplayName() override { return m_background ? "Window title bar" : "Window title grip"; }
    void updateWindow(PHLWINDOW) override {}
    void damageEntire() override {
        if (const auto owner = owningWindow()) {
            auto box = owner->getWindowMainSurfaceBox();
            box.y -= TITLE_HEIGHT;
            box.h = TITLE_HEIGHT * 2 + FULLSCREEN_GRIP_INSET;
            g_pHyprRenderer->damageBox(box);
        }
    }

    void draw(Render::CRenderContext& ctx, PHLMONITOR monitor, const float& alpha,
              const Render::SWindowRenderPresentation& presentation) override {
        const auto owner = owningWindow();
        if (!owner || g_pSessionLockManager->isSessionLocked())
            return;
        const bool active = resizeMode && resizeMode->window.lock() == owner;
        const double progress = active ? resizeMode->progress : 0;
        auto box = titleBox(owner, progress);
        const auto offset = presentation.workspaceOffset + presentation.floatingOffset - monitor->m_position;
        const auto scale = monitor->m_scale;
        if (m_background) {
            if (progress > 0) {
                // Extend the lower edge under the client to fill its upper corner cutouts.
                const double radius = owner->presentation().rounding();
                box.h = TITLE_HEIGHT * progress + 2 * radius;
                drawRect(ctx, box, offset, scale, handleColors.surface, radius, alpha,
                    owner->presentation().roundingPower());
            }
            return;
        }
        const float gripOpacity = active ? std::max(fade.opacity, float(progress)) : fade.opacity;
        if (gripOpacity <= 0)
            return;
        box = titleGripBox(owner, progress);
        if (active)
            drawRect(ctx, titleHandle(box, std::lerp(72.0, 136.0, progress)),
                offset, scale, handleColors.container, 12, alpha * progress);
        auto strip = titleHandle(box, std::lerp(72.0, 104.0, progress));
        strip.y += (TITLE_HEIGHT - 8) / 2;
        strip.h = 8;
        drawRect(ctx, strip, offset, scale, active ? handleColors.accent : handleColors.outline, 4, alpha * gripOpacity);
    }

  private:
    bool m_background;
};

struct TitleDecorations {
    WP<TitleDecoration> background;
    WP<TitleDecoration> grip;
};
std::map<PHLWINDOWREF, TitleDecorations> titles;

void updateTitleBorder(const PHLWINDOW& owner) {
    const auto entry = titles.find(owner);
    if (entry != titles.end()) {
        if (const auto title = entry->second.background.lock())
            g_pDecorationPositioner->repositionDeco(title.get());
    }
}

void addTitle(const PHLWINDOW& owner) {
    if (!owner || !owner->mapped() || titles.contains(owner))
        return;
    auto background = makeShared<TitleDecoration>(owner, true);
    auto grip = makeShared<TitleDecoration>(owner, false);
    if (!HyprlandAPI::addWindowDecoration(plugin, owner, SP<TitleDecoration>{background}))
        return;
    if (!HyprlandAPI::addWindowDecoration(plugin, owner, SP<TitleDecoration>{grip})) {
        HyprlandAPI::removeWindowDecoration(plugin, background.get());
        return;
    }
    titles.emplace(owner, TitleDecorations{background, grip});
}

enum class DropAction { Fullscreen, Pin, Maximize, Float, Minimize, Tile };
constexpr std::array ACTION_LABELS{"Fullscreen", "Pin", "Maximize", "Float", "Minimize", "Tile", "Unpin"};

struct DropActions {
    std::array<DropAction, 4> items;
    size_t count;
};

DropActions dropActions(const PHLWINDOW& owner) {
    if (!resizeMode->tablet)
        return {{DropAction::Fullscreen, DropAction::Pin, DropAction::Maximize}, 3};
    const bool floating = owner->layoutTarget()->floating();
    const bool fullscreen = Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN) ||
        Fullscreen::controller()->isFullscreen(owner, FSMODE_MAXIMIZED);
    return {{floating && !fullscreen ? DropAction::Tile : DropAction::Float,
             DropAction::Maximize, DropAction::Minimize, DropAction::Pin},
        owner->layoutTarget()->floating() ? 4U : 3U};
}

bool actionActive(DropAction action, const PHLWINDOW& owner) {
    switch (action) {
        case DropAction::Fullscreen:
            return Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN);
        case DropAction::Pin:
            return bool(owner->m_state & WINDOW_STATE_PINNED);
        case DropAction::Maximize:
            return Fullscreen::controller()->isFullscreen(owner, FSMODE_MAXIMIZED);
        case DropAction::Float:
            return owner->layoutTarget()->floating() &&
                !Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN) &&
                !Fullscreen::controller()->isFullscreen(owner, FSMODE_MAXIMIZED);
        case DropAction::Minimize:
        case DropAction::Tile:
            return false;
    }
    return false;
}

// Monochrome icons, in the same order as the label textures.
constexpr std::array<std::array<std::string_view, 12>, ACTION_LABELS.size()> ACTION_ICONS{{
    {"####....####", "#..........#", "#..........#", "#..........#", "............", "............",
     "............", "............", "#..........#", "#..........#", "#..........#", "####....####"},
    {"...######...", "....####....", "....####....", "....####....", "....####....", "...######...",
     "..########..", ".....##.....", ".....##.....", ".....##.....", ".....##.....", ".....#......"},
    {"............", ".##########.", ".#........#.", ".#........#.", ".#........#.", ".#........#.",
     ".#........#.", ".#........#.", ".#........#.", ".#........#.", ".##########.", "............"},
    {"...########.", "...#......#.", ".########.#.", ".#......#.#.", ".#......###.",
     ".#......#...", ".#......#...", ".#......#...", ".########...", "............", "............", "............"},
    {"............", "............", "............", "............", "............", "............",
     "............", "............", "............", ".##########.", ".##########.", "............"},
    {"............", ".##########.", ".#...#....#.", ".#...#....#.", ".#...#....#.", ".#...######.",
     ".#...#....#.", ".#...#....#.", ".#...#....#.", ".#...#....#.", ".##########.", "............"},
    {"#..######...", ".#...###....", "..#..###....", "...#.###....", "....#.##....", "...#.#.##...",
     "..###.#.##..", ".......#....", ".....##.#...", ".....##..#..", ".....##...#.", ".....#.....#"},
}};

SP<Render::ITexture> actionIcon(size_t index, uint32_t rgb) {
    constexpr int side = 12;
    std::array<uint32_t, side * side> pixels{};
    for (int y = 0; y < side; ++y) {
        for (int x = 0; x < side; ++x) {
            if (ACTION_ICONS[index][y][x] == '#')
                pixels[y * side + x] = 0xff000000 | rgb;
        }
    }
    return g_pHyprRenderer->createTexture(DRM_FORMAT_ARGB8888,
        reinterpret_cast<uint8_t*>(pixels.data()), side * sizeof(uint32_t), {side, side});
}

void drawActionTexture(Render::CRenderContext& ctx, const SP<Render::ITexture>& texture, const CBox& box) {
    CTexPassElement::SRenderData data{};
    data.tex = texture;
    data.box = box.copy().round();
    data.a = 1.F;
    Render::IHyprRenderer::addPassElement(ctx, makeUnique<CTexPassElement>(std::move(data)));
}

CBox actionBox(const PHLMONITOR& monitor, size_t index, size_t count, double progress) {
    constexpr double gap = 8;
    const double gaps = gap * (count - 1);
    const double width = std::min(128.0, (monitor->m_size.x - 32 - gaps) / count);
    const double panelWidth = width * count + gaps;
    return {monitor->m_position.x + (monitor->m_size.x - panelWidth) / 2 + index * (width + gap),
        monitor->m_position.y + 8 - PANEL_HEIGHT * (1 - progress), width, ACTION_HEIGHT};
}

std::optional<DropAction> actionAt(const PHLMONITOR& monitor, const Vector2D& point, double progress) {
    const auto owner = resizeMode->window.lock();
    if (!canUseTop(owner) || resizeMode->closing)
        return std::nullopt;
    const auto actions = dropActions(owner);
    for (size_t i = 0; i < actions.count; ++i) {
        if (actionBox(monitor, i, actions.count, progress).containsPoint(point))
            return actions.items[i];
    }
    return std::nullopt;
}

void drawActionPanel(const Event::SRenderStageEvent& event) {
    if (event.stage == RENDER_PRE)
        refreshHandleColors();
    if (event.stage != RENDER_LAST_MOMENT || !event.context || !resizeMode ||
        g_pSessionLockManager->isSessionLocked() || !event.monitor ||
        event.monitor != resizeMode->panelMonitor.lock())
        return;
    const auto owner = resizeMode->window.lock();
    if (!canUseTop(owner))
        return;
    const auto& monitor = event.monitor;
    auto& ctx = event.context->get();
    const auto offset = -monitor->m_position;
    const double scale = monitor->m_scale;
    const double progress = resizeMode->progress;
    const auto actions = dropActions(owner);
    const auto first = actionBox(monitor, 0, actions.count, progress);
    const auto last = actionBox(monitor, actions.count - 1, actions.count, progress);
    drawRect(ctx, {first.x - 8, first.y - 8, last.x + last.w - first.x + 16, PANEL_HEIGHT},
        offset, scale, handleColors.surface, 12);

    static std::array<SP<Render::ITexture>, ACTION_LABELS.size()> labels, icons, activeIcons;
    static double labelScale = 0;
    static uint32_t labelColor = 0;
    static uint32_t iconAccent = 0;
    if (labelScale != scale || labelColor != handleColors.text || iconAccent != handleColors.accent) {
        for (size_t i = 0; i < labels.size(); ++i) {
            labels[i] = g_pHyprRenderer->renderText(ACTION_LABELS[i], color(handleColors.text), std::max(1, int(12 * scale)));
            icons[i] = actionIcon(i, handleColors.text);
            activeIcons[i] = actionIcon(i, handleColors.accent);
        }
        labelScale = scale;
        labelColor = handleColors.text;
        iconAccent = handleColors.accent;
    }
    for (size_t i = 0; i < actions.count; ++i) {
        const auto action = actions.items[i];
        const auto box = actionBox(monitor, i, actions.count, progress);
        const bool highlighted = !resizeMode->closing && box.containsPoint(resizeMode->pointer);
        const bool applied = actionActive(action, owner);
        auto background = box;
        if (applied) {
            drawRect(ctx, box, offset, scale, handleColors.accent, 8);
            background.expand(-2);
        }
        drawRect(ctx, background, offset, scale, highlighted ? handleColors.selected : handleColors.container, applied ? 6 : 8);

        const size_t label = action == DropAction::Pin && applied ? ACTION_LABELS.size() - 1 : static_cast<size_t>(action);
        const auto center = (box.pos() + box.size() / 2 + offset) * scale;
        const auto texture = labels[label];
        const double iconSize = 14 * scale;
        const double gap = 7 * scale;
        const bool showLabel = texture && texture->m_size.x + iconSize + gap + 8 * scale <= box.w * scale;
        const double groupWidth = showLabel ? iconSize + gap + texture->m_size.x : iconSize;
        const double left = center.x - groupWidth / 2;
        const auto icon = applied ? activeIcons[label] : icons[label];
        if (icon)
            drawActionTexture(ctx, icon, {left, center.y - iconSize / 2, iconSize, iconSize});
        if (showLabel)
            drawActionTexture(ctx, texture,
                {left + iconSize + gap, center.y - texture->m_size.y / 2, texture->m_size.x, texture->m_size.y});
    }
}

class ResizeDecoration : public IHyprWindowDecoration {
  public:
    explicit ResizeDecoration(PHLWINDOW owner) : IHyprWindowDecoration(owner) {}
    SDecorationPositioningInfo getPositioningInfo() override { return {}; }
    void onPositioningReply(const SDecorationPositioningReply&) override {}
    eDecorationType getDecorationType() override { return DECORATION_CUSTOM; }
    eDecorationLayer getDecorationLayer() override { return DECORATION_LAYER_OVER; }
    std::string getDisplayName() override { return "Window resize indicator"; }
    void updateWindow(PHLWINDOW) override {}
    void damageEntire() override {
        if (auto owner = owningWindow())
            g_pHyprRenderer->damageBox(owner->getWindowMainSurfaceBox());
    }

    std::array<Fade, HANDLES.size()> fades;

    void draw(Render::CRenderContext& ctx, PHLMONITOR monitor, const float& alpha,
              const Render::SWindowRenderPresentation& presentation) override {
        const auto owner = owningWindow();
        if (!owner || g_pSessionLockManager->isSessionLocked() ||
            Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN))
            return;

        const auto outer = owner->getWindowMainSurfaceBox();
        const auto inner = insetBox(outer);
        const auto scale = monitor->m_scale;
        const auto radius = insetRadius(outer, inner, owner->presentation().rounding());
        const auto offset = presentation.workspaceOffset + presentation.floatingOffset - monitor->m_position;

        for (size_t i = 0; i < HANDLES.size(); ++i) {
            if (fades[i].opacity == 0)
                continue;
            auto box = handleBox(inner, HANDLES[i], radius);
            box.translate(offset).scale(scale).round();
            if (box.w < 1 || box.h < 1)
                continue;

            drawHandle(ctx, box, i, radius * scale, THICKNESS * scale,
                       owner->presentation().roundingPower(), alpha * fades[i].opacity);
        }
    }

  private:
    void drawHandle(Render::CRenderContext& ctx, const CBox& box, size_t i,
                    double windowRadius, double barThickness, double power, float alpha) {
        const auto edge = HANDLES[i];
        const bool corner = isCorner(edge);
        const bool right = edge & CORNER_RIGHT;
        const bool bottom = edge & CORNER_BOTTOM;
        const int width = box.w;
        const int height = box.h;
        const double thickness = std::min({barThickness, box.w, box.h});
        const double radius = std::min({std::max(thickness, windowRadius), box.w, box.h});
        const double outlineWidth = barThickness / THICKNESS;
        const auto key = std::tuple{width, height, radius, thickness, power, outlineWidth, handleColors};
        auto& [cachedKey, texture] = m_handles[i];
        const auto textureSize = box.size();
        if (!texture || cachedKey != key) {
            std::vector<uint32_t> pixels(width * height);
            const double cap = std::min(box.w, box.h) / 2;
            const auto contains = [&](double x, double y, double inset) {
                if (!corner) {
                    const double dx = x - std::clamp(x, cap, box.w - cap);
                    const double dy = y - std::clamp(y, cap, box.h - cap);
                    return std::hypot(dx, dy) <= cap - inset;
                }
                const double tip = thickness / 2;
                if (x > width - tip)
                    return std::hypot(x - (width - tip), y - tip) <= tip - inset;
                if (y > height - tip)
                    return std::hypot(x - tip, y - (height - tip)) <= tip - inset;
                if (x < inset || y < inset)
                    return false;
                const double outer = inset + roundedInset(radius - inset, y - inset, power);
                const double inner = y < thickness - inset ? width :
                    thickness - inset + roundedInset(radius - thickness + inset, y - thickness + inset, power);
                return x >= outer && x < inner;
            };
            for (int y = 0; y < height; ++y) {
                for (int x = 0; x < width; ++x) {
                    unsigned red = 0, green = 0, blue = 0, alphaSum = 0;
                    for (const double dy : {0.25, 0.75}) {
                        for (const double dx : {0.25, 0.75}) {
                            if (!contains(x + dx, y + dy, 0))
                                continue;
                            const auto rgb = contains(x + dx, y + dy, outlineWidth)
                                ? handleColors.accent : handleColors.outline;
                            red += (rgb >> 16) & 255;
                            green += (rgb >> 8) & 255;
                            blue += rgb & 255;
                            alphaSum += 255;
                        }
                    }
                    const int column = right ? width - x - 1 : x;
                    const int row = bottom ? height - y - 1 : y;
                    pixels[row * width + column] = (alphaSum / 4 << 24) | (red / 4 << 16) |
                        (green / 4 << 8) | (blue / 4);
                }
            }
            texture = g_pHyprRenderer->createTexture(DRM_FORMAT_ARGB8888,
                reinterpret_cast<uint8_t*>(pixels.data()), width * sizeof(uint32_t),
                textureSize);
            cachedKey = key;
        }

        if (!texture)
            return;

        CTexPassElement::SRenderData data{};
        data.tex = texture;
        data.box = box;
        data.a = alpha;
        Render::IHyprRenderer::addPassElement(ctx, makeUnique<CTexPassElement>(std::move(data)));
    }

    using TextureKey = std::tuple<int, int, double, double, double, double, HandleColors>;
    std::array<std::pair<TextureKey, SP<Render::ITexture>>, HANDLES.size()> m_handles;
};

std::map<PHLWINDOWREF, WP<ResizeDecoration>> decorations;

bool hoverCanGrab() {
    if (!hover)
        return false;
    if (hover->top())
        return true;
    if (!hoverVisible)
        return false;
    const auto entry = decorations.find(hover->window);
    if (entry == decorations.end())
        return false;
    const auto decoration = entry->second.lock();
    return decoration && decoration->fades[hover->index].opacity > 0;
}

void updateCursor() {
    const auto* handle = mousePress ? &mousePress->handle : hoverCanGrab() ? &*hover : nullptr;
    if (handle)
        overrideController->setOverride(handle->top() ? "grab" : CURSORS[handle->index], CURSOR_OVERRIDE_WINDOW_EDGE);
    else if (cursorOverridden)
        overrideController->unsetOverride(CURSOR_OVERRIDE_WINDOW_EDGE);
    cursorOverridden = handle != nullptr;
}

void advanceFades() {
    const bool couldGrab = hoverCanGrab();
    const auto now = Time::steadyNow();
    bool animating = false;
    for (auto it = decorations.begin(); it != decorations.end();) {
        const auto owner = it->first.lock();
        const auto decoration = it->second.lock();
        bool keep = false;
        bool dirty = false;
        if (owner && owner->mapped() && decoration) {
            for (auto& fade : decoration->fades) {
                const float old = fade.opacity;
                animating |= fade.advance(now);
                dirty |= old != fade.opacity;
                keep |= fade.shown || fade.opacity > 0;
            }
            if (dirty)
                g_pHyprRenderer->damageWindow(owner);
        }
        if (keep) {
            ++it;
        } else {
            if (decoration)
                HyprlandAPI::removeWindowDecoration(plugin, decoration.get());
            it = decorations.erase(it);
        }
    }
    for (const auto& [window, entry] : titles) {
        if (const auto grip = entry.grip.lock()) {
            const float old = grip->fade.opacity;
            animating |= grip->fade.advance(now);
            if (old != grip->fade.opacity)
                grip->damageEntire();
        }
    }
    if (hoverCanGrab() != couldGrab)
        updateCursor();
    if (animating)
        fadeTimer->updateTimeout(FADE_FRAME);
}

void updateIndicators() {
    std::map<PHLWINDOWREF, HandleMask> visible;
    const auto mark = [&](const Handle& handle) {
        if (const auto owner = handle.window.lock(); !handle.top() && owner && owner->mapped())
            visible[handle.window].set(handle.index);
    };
    if (hover && hoverVisible)
        mark(*hover);
    if (mousePress)
        mark(mousePress->handle);
    for (const auto& [id, contact] : touches) {
        if (contact.ready)
            mark(contact.handle);
    }

    if (!visible.empty())
        refreshHandleColors();

    for (const auto& [window, mask] : visible) {
        auto& entry = decorations[window];
        if (!entry.lock()) {
            const auto decoration = makeShared<ResizeDecoration>(window.lock());
            entry = decoration;
            HyprlandAPI::addWindowDecoration(plugin, window.lock(), SP<IHyprWindowDecoration>(decoration));
        }
    }

    const auto now = Time::steadyNow();
    bool changed = false;
    for (const auto& [window, entry] : decorations) {
        const auto decoration = entry.lock();
        if (!decoration)
            continue;
        const auto request = visible.find(window);
        bool dirty = false;
        for (size_t i = 0; i < HANDLES.size(); ++i)
            dirty |= decoration->fades[i].show(request != visible.end() && request->second.test(i), now);
        if (dirty) {
            if (const auto owner = window.lock(); owner && owner->mapped())
                g_pHyprRenderer->damageWindow(owner);
            changed = true;
        }
    }
    for (const auto& [window, entry] : titles) {
        const auto grip = entry.grip.lock();
        if (!grip)
            continue;
        const auto matches = [&](const Handle& handle) {
            return handle.top() && handle.window == window;
        };
        const bool nearby = (hover && matches(*hover)) || (mousePress && matches(mousePress->handle)) ||
            std::ranges::any_of(touches, [&](const auto& touch) {
                return matches(touch.second.handle) && (touch.second.ready || touch.second.deadline);
            });
        if (grip->fade.show(nearby, now)) {
            grip->damageEntire();
            changed = true;
        }
    }
    if (changed && !fadeTimer->armed())
        fadeTimer->updateTimeout(FADE_FRAME);
}

bool canResize(const PHLWINDOW& owner) {
    return owner && owner->mapped() && owner->layoutTarget() && !g_pSessionLockManager->isSessionLocked() &&
        !Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN);
}

std::optional<Handle> hitTest(const Vector2D& point, double slop) {
    if (g_pSessionLockManager->isSessionLocked() || g_pSeatManager->m_seatGrab ||
        g_pInputManager->pointerConstraints().nativeActive())
        return std::nullopt;

    const auto tester = Desktop::viewState()->hitTest();
    const auto monitor = State::monitorState()->query().vec(point).run();
    if (!monitor)
        return std::nullopt;

    Vector2D local;
    PHLLS layer;
    if (tester.layerPopupSurfaceAt(point, monitor, &local, &layer) ||
        tester.layerSurfaceAt(point, &monitor->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY], &local, &layer) ||
        tester.layerSurfaceAt(point, &monitor->m_layerSurfaceLayers[ZWLR_LAYER_SHELL_V1_LAYER_TOP], &local, &layer))
        return std::nullopt;

    auto owner = tester.windowAt(point, INPUT_EXTENTS | ALLOW_FLOATING);
    if (!canUseTop(owner) || owner->hasPopupAt(point))
        return std::nullopt;

    const auto box = owner->getWindowMainSurfaceBox();
    if (titles.contains(owner) && titleHandle(titleGripBox(owner), 96).containsPoint(point))
        return Handle{owner, TOP_HANDLE};
    if (!canResize(owner))
        return std::nullopt;
    if (const auto index = handleAt(box, point,
            owner->presentation().rounding(), slop))
        return Handle{owner, *index};
    return std::nullopt;
}

bool sameHandle(const std::optional<Handle>& first, const std::optional<Handle>& second) {
    if (first && second)
        return first->window == second->window && first->index == second->index;
    return !first && !second;
}

void setHover(std::optional<Handle> hit, bool released = false) {
    if (!released && sameHandle(hit, hover))
        return;
    hover = std::move(hit);
    const bool delayed = hover && !hover->top() && !released;
    hoverVisible = hover && !delayed;
    hoverTimer->updateTimeout(delayed ? std::optional<Time::steady_dur>(HOLD_DELAY) : std::nullopt);
    updateCursor();
    updateIndicators();
}

void updateHover(const Vector2D& point) {
    setHover(g_layoutManager->dragController()->target() ? std::nullopt : hitTest(point, MOUSE_SLOP));
}

SP<ITarget> floatForResize(const PHLWINDOW& owner) {
    const auto target = owner->layoutTarget();
    const auto box = owner->getWindowMainSurfaceBox();
    const bool maximized = Fullscreen::controller()->isFullscreen(owner, FSMODE_MAXIMIZED);
    const bool tiled = !target->floating();
    if (maximized)
        Fullscreen::controller()->setFullscreenMode(owner, FSMODE_NONE, FSMODE_NONE);
    if (tiled)
        g_layoutManager->changeFloatingMode(target);
    if (!target->floating())
        return nullptr;
    if (maximized || tiled) {
        target->setPositionGlobal(box);
        target->warpPositionSize();
    }
    return target;
}

void dropResizeMode(Vector2D point, bool clickedTarget = false) {
    if (!resizeMode || resizeMode->closing)
        return;
    const auto mode = *resizeMode;
    const auto owner = mode.window.lock();
    const auto monitor = mode.panelMonitor.lock();
    const auto action = monitor ? actionAt(monitor, point, mode.progress) : std::nullopt;
    const bool dragged = mode.delta.size() >= (action ? DRAG_THRESHOLD : FREE_MOVE_THRESHOLD);
    if (!canUseTop(owner) || !monitor || (mode.tablet && !action) || (!dragged && !(clickedTarget && action))) {
        endResizeMode();
        return;
    }

    if (action == DropAction::Minimize) {
        resizeMode->minimize = true;
        endResizeMode();
        return;
    }

    Desktop::focusState()->fullWindowFocus(owner, Desktop::FOCUS_REASON_CLICK_DOWN);
    const auto moveToOutput = [&] {
        if (monitor != owner->m_monitor.lock() && monitor->m_activeWorkspace)
            Desktop::globalWindowController()->moveWindowToWorkspace(owner, monitor->m_activeWorkspace);
    };
    const auto setMode = [&](eFullscreenMode next) {
        Fullscreen::controller()->setFullscreenMode(owner, next, next);
    };
    if (action == DropAction::Fullscreen) {
        moveToOutput();
        setMode(FSMODE_FULLSCREEN);
    } else if (action == DropAction::Maximize) {
        moveToOutput();
        setMode(FSMODE_MAXIMIZED);
    } else if (action == DropAction::Tile) {
        moveToOutput();
        if (owner->m_state & WINDOW_STATE_PINNED)
            (void)Config::Actions::pinWindow(Config::Actions::TOGGLE_ACTION_DISABLE, owner);
        setMode(FSMODE_NONE);
        if (owner->layoutTarget()->floating())
            g_layoutManager->changeFloatingMode(owner->layoutTarget());
    } else if (action == DropAction::Pin) {
        if (Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN))
            setMode(FSMODE_NONE);
        if ((!mode.tablet || owner->layoutTarget()->floating()) && floatForResize(owner)) {
            moveToOutput();
            (void)Config::Actions::pinWindow(Config::Actions::TOGGLE_ACTION_TOGGLE, owner);
        }
    } else {
        if (Fullscreen::controller()->isFullscreen(owner, FSMODE_FULLSCREEN))
            setMode(FSMODE_NONE);
        if (const auto target = floatForResize(owner)) {
            if (action == DropAction::Float) {
                moveToOutput();
            } else {
                const auto box = target->position().translate(mode.delta);
                moveToOutput();
                target->setPositionGlobal(box);
                target->warpPositionSize();
            }
        }
    }
    endResizeMode();
}

void pointerButton(const IPointer::SButtonEvent& event, Event::SCallbackInfo& info) {
    if (event.button != BTN_LEFT)
        return;
    const auto point = g_pInputManager->getMouseCoordsInternal();
    if (event.state == WL_POINTER_BUTTON_STATE_RELEASED) {
        if (!mouseCaptured)
            return;
        mouseCaptured = false;
        info.cancelled = true;
        if (mousePress && mousePress->handle.top() && resizeMode && !resizeMode->touch && !resizeMode->closing) {
            movePreview(point);
            if (resizeMode && (mousePress->previewGrab ||
                    resizeMode->delta.size() >= (resizeMode->tablet ? 4 : DRAG_THRESHOLD))) {
                const auto monitor = resizeMode->panelMonitor.lock();
                const bool clickedTarget = mousePress->previewGrab && monitor &&
                    actionAt(monitor, mousePress->point, resizeMode->progress).has_value();
                dropResizeMode(point, clickedTarget);
            } else if (resizeMode) {
                resizeMode->delta = {};
                resizeMode->idleDeadline = Time::steadyNow() + IDLE_DISMISS_DELAY;
                animatePreview();
            }
        }
        const bool dragging = mousePress && mousePress->dragging;
        mousePress.reset();
        if (dragging)
            g_layoutManager->endDragTarget();
        setHover(hitTest(point, MOUSE_SLOP), true);
        return;
    }

    if (info.cancelled || mouseCaptured || g_layoutManager->dragController()->target() ||
        (g_pInputManager->getModsFromAllKBs() &
            (Input::HL_MODIFIER_SHIFT | Input::HL_MODIFIER_CTRL | Input::HL_MODIFIER_ALT | Input::HL_MODIFIER_META)))
        return;

    if (resizeMode && !resizeMode->touch && !resizeMode->closing) {
        const auto owner = resizeMode->window.lock();
        if (canUseTop(owner)) {
            const auto* preview = owner->effects().transformers()->get<ResizePreview>();
            const auto monitor = resizeMode->panelMonitor.lock();
            if (preview && (preview->transformedExtents(owner->getFullWindowBoundingBox()).containsPoint(point) ||
                    (monitor && actionAt(monitor, point, resizeMode->progress)))) {
                resizeMode->idleDeadline.reset();
                mousePress = Contact{Handle{owner, TOP_HANDLE}, point, false, true};
                mouseCaptured = true;
                info.cancelled = true;
                return;
            }
        }
        endResizeMode();
    }
    updateHover(point);
    if (!hoverCanGrab())
        return;
    if (hover->top() && !beginResizeMode(hover->window.lock(), point))
        return;

    mousePress = Contact{*hover, point};
    mouseCaptured = true;
    info.cancelled = true;
    updateIndicators();
}

void pointerMove(const Vector2D& point, Event::SCallbackInfo& info) {
    if (info.cancelled)
        return;
    const bool moved = !lastPointerPosition || point != *lastPointerPosition;
    lastPointerPosition = point;
    if (!mouseCaptured) {
        updateHover(point);
        if (moved && hover && !hoverVisible)
            hoverTimer->updateTimeout(HOLD_DELAY);
        return;
    }
    if (mousePress && mousePress->handle.top()) {
        if (resizeMode && !resizeMode->touch)
            movePreview(point);
        info.cancelled = true;
        return;
    }
    if (!mousePress || mousePress->dragging || (point - mousePress->point).size() < 2 ||
        g_layoutManager->dragController()->target())
        return;
    const auto owner = mousePress->handle.window.lock();
    if (!canResize(owner))
        return;
    if (const auto target = floatForResize(owner)) {
        Desktop::focusState()->fullWindowFocus(owner, Desktop::FOCUS_REASON_CLICK_DOWN);
        g_layoutManager->beginDragTarget(target, MBIND_RESIZE, mousePress->handle.edge());
        mousePress->dragging = g_layoutManager->dragController()->target() == target;
    }
}

Vector2D touchPoint(const PHLMONITOR& monitor, const Vector2D& normalized) {
    // Hyprland applies the touch-device transform before emitting the input event.
    return monitor->m_position + monitor->m_size * normalized;
}

void scheduleTouchHolds() {
    std::optional<Time::steady_tp> next;
    for (const auto& [id, contact] : touches) {
        if (contact.deadline && (!next || *contact.deadline < *next))
            next = contact.deadline;
    }
    touchTimer->updateTimeout(next ? std::optional(std::max(*next - Time::steadyNow(), Time::steady_dur(std::chrono::microseconds(1)))) : std::nullopt);
}

void advanceTouchHolds() {
    const auto now = Time::steadyNow();
    for (auto& [id, contact] : touches) {
        if (!contact.deadline || *contact.deadline > now)
            continue;
        contact.deadline.reset();
        if (const auto hit = hitTest(contact.point, TOUCH_SLOP); sameHandle(hit, contact.handle))
            contact.ready = !hit->top() || beginResizeMode(hit->window.lock(), contact.point, id);
    }
    updateIndicators();
    scheduleTouchHolds();
}

void forgetTouch(int32_t id) {
    if (resizeMode && resizeMode->touch == id)
        endResizeMode();
    if (touches.erase(id)) {
        updateIndicators();
        scheduleTouchHolds();
    }
}

void replayTouchDown(const TouchContact& contact) {
    const auto device = contact.device.lock();
    if (!device || !canUseTop(contact.handle.window.lock()))
        return;
    auto down = contact.down;
    down.device = device;
    replayingTouch = true;
    g_pInputManager->onTouchDown(down);
    if (contact.lastMotion)
        g_pInputManager->onTouchMove(*contact.lastMotion, device);
    replayingTouch = false;
}

void touchDown(const ITouch::SDownEvent& event, Event::SCallbackInfo& info) {
    if (info.cancelled || replayingTouch || !event.device)
        return;
    const auto monitor = event.device->m_boundOutput.empty() ? Desktop::focusState()->monitor() :
        State::monitorState()->query().name(event.device->m_boundOutput).run();
    if (!monitor)
        return;
    const auto point = touchPoint(monitor, event.pos);
    std::optional<Handle> hit;
    bool grabbingPreview = false;
    if (resizeMode && !resizeMode->touch && !mouseCaptured && !resizeMode->closing) {
        const auto owner = resizeMode->window.lock();
        if (resizeMode->tablet && canUseTop(owner)) {
            const auto* preview = owner->effects().transformers()->get<ResizePreview>();
            const auto panelMonitor = resizeMode->panelMonitor.lock();
            grabbingPreview = preview && (preview->transformedExtents(owner->getFullWindowBoundingBox()).containsPoint(point)
                || (panelMonitor && actionAt(panelMonitor, point, resizeMode->progress)));
            if (grabbingPreview) {
                hit = Handle{owner, TOP_HANDLE};
                resizeMode->touch = event.touchID;
                resizeMode->start = point;
                resizeMode->idleDeadline.reset();
            }
        }
        if (!grabbingPreview)
            endResizeMode();
    }
    if (!hit)
        hit = hitTest(point, TOUCH_SLOP);
    if (hit) {
        info.cancelled = true;
        TouchContact pending{{*hit, point, false, grabbingPreview}, monitor, event.device, event, {},
            grabbingPreview ? std::nullopt : std::optional(Time::steadyNow() + HOLD_DELAY), grabbingPreview};
        pending.down.device.reset();
        auto& contact = touches.insert_or_assign(event.touchID, std::move(pending)).first->second;
        // A consumed down never enters Hyprland's native contact tracking.
        contact.deviceCancel = event.device->m_touchEvents.cancel.listen(
            [id = event.touchID](const ITouch::SCancelEvent& cancelled) {
                if (cancelled.touchID == id)
                    forgetTouch(id);
            });
        contact.deviceRemoved = event.device->m_events.destroy.listen([id = event.touchID] { forgetTouch(id); });
        updateIndicators();
        scheduleTouchHolds();
    }
}

void touchMove(const ITouch::SMotionEvent& event, Event::SCallbackInfo& info) {
    if (replayingTouch)
        return;
    const auto it = touches.find(event.touchID);
    if (it == touches.end())
        return;

    auto& contact = it->second;
    const auto monitor = contact.monitor.lock();
    const auto owner = contact.handle.window.lock();
    if (!monitor || !canUseTop(owner)) {
        info.cancelled = true;
        return;
    }
    const auto point = touchPoint(monitor, event.pos);
    if (!contact.ready && contact.handle.top()) {
        if ((point - contact.point).size() > 10) {
            auto pending = std::move(contact);
            forgetTouch(event.touchID);
            replayTouchDown(pending);
        } else {
            info.cancelled = true;
        }
        return;
    }
    if (!contact.ready) {
        const auto hit = hitTest(point, TOUCH_SLOP);
        if (!hit || hit->window.lock() != owner || hit->top() != contact.handle.top()) {
            // Resume a normal app gesture once the finger leaves the handles.
            auto pending = std::move(contact);
            forgetTouch(event.touchID);
            replayTouchDown(pending);
            return;
        }
        info.cancelled = true;
        if (point != contact.point) {
            contact.handle = *hit;
            contact.point = point;
            contact.lastMotion = event;
            contact.deadline = Time::steadyNow() + HOLD_DELAY;
            scheduleTouchHolds();
        }
        return;
    }

    info.cancelled = true;
    if (contact.handle.top()) {
        if (resizeMode && resizeMode->touch == event.touchID)
            movePreview(point);
        contact.point = point;
        return;
    }
    if (g_layoutManager->dragController()->target() == owner->layoutTarget())
        return;
    const auto delta = point - contact.point;
    if (!contact.dragging && delta.size() < 4)
        return;
    const auto target = contact.dragging ? owner->layoutTarget() : floatForResize(owner);
    if (!target || !target->floating())
        return;

    // Apply this contact's motion to its edges only. Other held handles can
    // resize the opposite edges independently without replacing this contact.
    auto box = target->position();
    const auto min = target->minSize().value_or(Vector2D{20, 20}).getComponentMax({20, 20});
    const auto max = target->maxSize().value_or(Math::VECTOR2D_MAX).getComponentMax(min);
    const auto edge = contact.handle.edge();
    const bool left = edge & CORNER_LEFT;
    const bool top = edge & CORNER_TOP;
    const double dw = edge & (CORNER_LEFT | CORNER_RIGHT)
        ? std::clamp(box.w + (left ? -delta.x : delta.x), min.x, max.x) - box.w : 0;
    const double dh = edge & (CORNER_TOP | CORNER_BOTTOM)
        ? std::clamp(box.h + (top ? -delta.y : delta.y), min.y, max.y) - box.h : 0;
    if (left)
        box.x -= dw;
    if (top)
        box.y -= dh;
    box.w += dw;
    box.h += dh;
    target->setPositionGlobal(box);
    target->warpPositionSize();
    contact.point = point;
    contact.dragging = true;
}

void releaseTouch(int32_t id, Event::SCallbackInfo& info) {
    const auto it = touches.find(id);
    if (it == touches.end())
        return;
    auto contact = std::move(it->second);
    if (contact.ready && resizeMode && resizeMode->touch == id) {
        const auto monitor = resizeMode->panelMonitor.lock();
        const bool clickedTarget = contact.previewGrab && monitor &&
            actionAt(monitor, resizeMode->start, resizeMode->progress).has_value();
        if (resizeMode->tablet && !contact.previewGrab && resizeMode->delta.size() < 4) {
            resizeMode->touch.reset();
            resizeMode->delta = {};
            resizeMode->idleDeadline = Time::steadyNow() + IDLE_DISMISS_DELAY;
            animatePreview();
        } else {
            dropResizeMode(contact.point, clickedTarget);
        }
    }
    forgetTouch(id);
    if (contact.ready || !canUseTop(contact.handle.window.lock()))
        info.cancelled = true;
    else
        replayTouchDown(contact);
}
}

APICALL EXPORT std::string PLUGIN_API_VERSION() { return HYPRLAND_API_VERSION; }

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    if (std::string_view(__hyprland_api_get_hash()) != __hyprland_api_get_client_hash())
        throw std::runtime_error("Rebuild the window resize plugin against the running Hyprland version");

    plugin = handle;
    previewTimer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) {
        animatePreview();
    }, nullptr);
    g_pEventLoopManager->addTimer(previewTimer);
    fadeTimer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) {
        advanceFades();
    }, nullptr);
    g_pEventLoopManager->addTimer(fadeTimer);
    hoverTimer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) {
        if (mouseCaptured || !hover)
            return;
        auto hit = hitTest(g_pInputManager->getMouseCoordsInternal(), MOUSE_SLOP);
        if (!sameHandle(hit, hover)) {
            setHover(std::move(hit));
            return;
        }
        hoverVisible = true;
        updateCursor();
        updateIndicators();
    }, nullptr);
    g_pEventLoopManager->addTimer(hoverTimer);
    touchTimer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) {
        advanceTouchHolds();
    }, nullptr);
    g_pEventLoopManager->addTimer(touchTimer);
    auto& events = Event::bus()->m_events;
    windowOpenedListener = events.window.open.listen(addTitle);
    renderListener = events.render.stage.listen(drawActionPanel);
    for (const auto& owner : Desktop::viewState()->windows())
        addTitle(owner);
    buttonListener = events.input.mouse.button.listen(pointerButton);
    moveListener = events.input.mouse.move.listen(pointerMove);
    touchDownListener = events.input.touch.down.listen(touchDown);
    touchMoveListener = events.input.touch.motion.listen(touchMove);
    touchUpListener = events.input.touch.up.listen([](const ITouch::SUpEvent& event, Event::SCallbackInfo& info) {
        releaseTouch(event.touchID, info);
    });
    dragEndedListener = g_layoutManager->dragController()->m_events.ended.listen([] {
        if (mousePress && mousePress->dragging) {
            mousePress.reset();
            setHover(std::nullopt, true);
        }
    });
    windowClosedListener = events.window.close.listen([](PHLWINDOW closed) {
        titles.erase(closed);
        if (resizeMode && resizeMode->window.lock() == closed)
            clearResizeMode();
        if (hover && hover->window.lock() == closed)
            hover.reset();
        if (mousePress && mousePress->handle.window.lock() == closed)
            mousePress.reset();
        // Keep captured contact IDs until release so a client never sees an
        // unmatched motion or up after its window closes.
        for (auto& [id, contact] : touches) {
            if (contact.handle.window.lock() == closed)
                contact.handle.window.reset();
        }
        updateCursor();
        updateIndicators();
    });
    return {"window-resize", "Window title bars, resize mode, and inset resize handles", "Linux-dots", "2.9"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    clearResizeMode();
    renderListener.reset();
    windowOpenedListener.reset();
    for (const auto& [window, entry] : titles) {
        if (const auto background = entry.background.lock())
            HyprlandAPI::removeWindowDecoration(plugin, background.get());
        if (const auto grip = entry.grip.lock())
            HyprlandAPI::removeWindowDecoration(plugin, grip.get());
    }
    titles.clear();
    g_pEventLoopManager->removeTimer(previewTimer);
    previewTimer.reset();
    buttonListener.reset();
    moveListener.reset();
    touchDownListener.reset();
    touchMoveListener.reset();
    touchUpListener.reset();
    g_pEventLoopManager->removeTimer(hoverTimer);
    g_pEventLoopManager->removeTimer(fadeTimer);
    g_pEventLoopManager->removeTimer(touchTimer);
    hoverTimer.reset();
    fadeTimer.reset();
    touchTimer.reset();
    dragEndedListener.reset();
    windowClosedListener.reset();
    if (mousePress && mousePress->dragging)
        g_layoutManager->endDragTarget();
    mousePress.reset();
    mouseCaptured = false;
    hover.reset();
    hoverVisible = false;
    lastPointerPosition.reset();
    touches.clear();
    updateCursor();
    for (const auto& [window, entry] : decorations) {
        if (const auto decoration = entry.lock())
            HyprlandAPI::removeWindowDecoration(plugin, decoration.get());
        if (const auto owner = window.lock(); owner && owner->mapped())
            g_pHyprRenderer->damageWindow(owner);
    }
    decorations.clear();
}
