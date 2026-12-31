#define _GNU_SOURCE 1
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <sys/mman.h>
#include <unistd.h>

#include <charconv>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>
#include <time.h>

namespace {
// Version 1 wire declarations for the requests this client uses.
// These protocols are also exposed by Hyprland's Wayland server headers.
const wl_message methodRequests[] = {
    {"commit_string", "s", nullptr}, {"set_preedit_string", "sii", nullptr},
    {"delete_surrounding_text", "uu", nullptr}, {"commit", "u", nullptr},
    {"get_input_popup_surface", "no", nullptr}, {"grab_keyboard", "n", nullptr},
    {"destroy", "", nullptr},
};
const wl_message methodEvents[] = {
    {"activate", "", nullptr}, {"deactivate", "", nullptr},
    {"surrounding_text", "suu", nullptr}, {"text_change_cause", "u", nullptr},
    {"content_type", "uu", nullptr}, {"done", "", nullptr}, {"unavailable", "", nullptr},
};
const wl_interface methodInterface = {"zwp_input_method_v2", 1, 7, methodRequests, 7, methodEvents};
const wl_interface* methodTypes[] = {&wl_seat_interface, &methodInterface};
const wl_message methodManagerRequests[] = {{"get_input_method", "on", methodTypes}, {"destroy", "", nullptr}};
const wl_interface methodManagerInterface = {"zwp_input_method_manager_v2", 1, 2, methodManagerRequests, 0, nullptr};

const wl_message keyboardRequests[] = {
    {"keymap", "uhu", nullptr}, {"key", "uuu", nullptr},
    {"modifiers", "uuuu", nullptr}, {"destroy", "", nullptr},
};
const wl_interface keyboardInterface = {"zwp_virtual_keyboard_v1", 1, 4, keyboardRequests, 0, nullptr};
const wl_interface* keyboardTypes[] = {&wl_seat_interface, &keyboardInterface};
const wl_message keyboardManagerRequests[] = {{"create_virtual_keyboard", "on", keyboardTypes}};
const wl_interface keyboardManagerInterface = {"zwp_virtual_keyboard_manager_v1", 1, 1, keyboardManagerRequests, 0, nullptr};

struct Session {
    wl_seat* seat = nullptr;
    wl_proxy* methodManager = nullptr;
    wl_proxy* keyboardManager = nullptr;
    wl_proxy* method = nullptr;
    wl_proxy* keyboard = nullptr;
    bool pendingActive = false;
    bool active = false;
    bool focusChanged = false;
    bool unavailable = false;
    unsigned serial = 0;
    unsigned generation = 0;
    unsigned purpose = 0;
    unsigned pendingPurpose = 0;
};

void global(void* data, wl_registry* registry, unsigned name, const char* interface, unsigned) {
    auto& session = *static_cast<Session*>(data);
    if (!session.seat && std::strcmp(interface, wl_seat_interface.name) == 0)
        session.seat = static_cast<wl_seat*>(wl_registry_bind(registry, name, &wl_seat_interface, 1));
    if (std::strcmp(interface, methodManagerInterface.name) == 0)
        session.methodManager = static_cast<wl_proxy*>(wl_registry_bind(registry, name, &methodManagerInterface, 1));
    if (std::strcmp(interface, keyboardManagerInterface.name) == 0)
        session.keyboardManager = static_cast<wl_proxy*>(wl_registry_bind(registry, name, &keyboardManagerInterface, 1));
}

void globalRemoved(void*, wl_registry*, unsigned) {}
void activate(void* data, wl_proxy*) {
    auto& session = *static_cast<Session*>(data);
    session.pendingActive = true;
    session.focusChanged = true;
    session.pendingPurpose = 0;
}
void deactivate(void* data, wl_proxy*) {
    auto& session = *static_cast<Session*>(data);
    session.pendingActive = false;
    session.focusChanged = true;
}
void surroundingText(void*, wl_proxy*, const char*, unsigned, unsigned) {}
void changeCause(void*, wl_proxy*, unsigned) {}
void contentType(void* data, wl_proxy*, unsigned, unsigned purpose) {
    static_cast<Session*>(data)->pendingPurpose = purpose;
}
void done(void* data, wl_proxy*) {
    auto& session = *static_cast<Session*>(data);
    ++session.serial;
    if (session.focusChanged)
        ++session.generation;
    if (session.focusChanged || session.purpose != session.pendingPurpose) {
        std::printf("%u %u %u\n", unsigned(session.pendingActive), session.generation, session.pendingPurpose);
        std::fflush(stdout);
    }
    session.active = session.pendingActive;
    session.purpose = session.pendingPurpose;
    session.focusChanged = false;
}
void unavailable(void* data, wl_proxy*) { static_cast<Session*>(data)->unavailable = true; }

struct {
    decltype(&activate) on_activate;
    decltype(&deactivate) on_deactivate;
    decltype(&surroundingText) on_surroundingText;
    decltype(&changeCause) on_changeCause;
    decltype(&contentType) on_contentType;
    decltype(&done) on_done;
    decltype(&unavailable) on_unavailable;
} methodListener = {activate, deactivate, surroundingText, changeCause, contentType, done, unavailable};

bool sendKeymap(wl_proxy* keyboard) {
    auto* context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!context)
        return false;
    xkb_rule_names names{};
    names.layout = "us";
    auto* map = xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    xkb_context_unref(context);
    if (!map)
        return false;
    char* text = xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1);
    xkb_keymap_unref(map);
    if (!text)
        return false;
    const size_t size = std::strlen(text) + 1;
    const int fd = memfd_create("surface-keymap", MFD_CLOEXEC);
    bool sent = false;
    if (fd >= 0) {
        size_t offset = 0;
        while (offset < size) {
            const ssize_t written = write(fd, text + offset, size - offset);
            if (written < 0 && errno == EINTR)
                continue;
            if (written <= 0)
                break;
            offset += written;
        }
        if (offset == size) {
            wl_proxy_marshal_flags(keyboard, 0, nullptr, 1, 0, 1u, fd, static_cast<unsigned>(size));
            sent = true;
        }
        close(fd);
    }
    free(text);
    return sent;
}

void submit(Session& session, std::string_view command) {
    const auto separator = command.find(' ');
    if (!session.active || session.focusChanged || separator == command.npos || separator + 1 == command.size())
        return;
    unsigned generation = 0;
    const auto end = command.data() + separator;
    const auto parsed = std::from_chars(command.data(), end, generation);
    if (parsed.ec != std::errc{} || parsed.ptr != end || generation != session.generation)
        return;
    const auto argument = command.substr(separator + 2);
    if (command[separator + 1] == 't' && !argument.empty() && argument.size() <= 32 &&
        argument.find('\0') == argument.npos) {
        wl_proxy_marshal_flags(session.method, 0, nullptr, 1, 0, std::string(argument).c_str());
        wl_proxy_marshal_flags(session.method, 3, nullptr, 1, 0, session.serial);
    } else if (command[separator + 1] == 'k') {
        unsigned key = 0;
        if (argument == "backspace") key = KEY_BACKSPACE;
        if (argument == "enter") key = KEY_ENTER;
        if (argument == "tab") key = KEY_TAB;
        if (argument == "left") key = KEY_LEFT;
        if (argument == "right") key = KEY_RIGHT;
        if (!key)
            return;
        timespec now{};
        clock_gettime(CLOCK_MONOTONIC, &now);
        const auto ms = static_cast<unsigned>(now.tv_sec * 1000ULL + now.tv_nsec / 1000000);
        wl_proxy_marshal_flags(session.keyboard, 1, nullptr, 1, 0, ms, key, 1u);
        wl_proxy_marshal_flags(session.keyboard, 1, nullptr, 1, 0, ms, key, 0u);
    }
}

int run(wl_display* display) {
    Session session;
    const wl_registry_listener listener{global, globalRemoved};
    auto* registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &listener, &session);
    if (wl_display_roundtrip(display) < 0 || !session.seat || !session.methodManager || !session.keyboardManager) {
        std::fputs("Wayland seat or keyboard protocols unavailable\n", stderr);
        return 1;
    }
    session.method = wl_proxy_marshal_flags(session.methodManager, 0, &methodInterface, 1, 0, session.seat, nullptr);
    wl_proxy_add_listener(session.method, reinterpret_cast<void (**)(void)>(&methodListener), &session);
    session.keyboard = wl_proxy_marshal_flags(session.keyboardManager, 0, &keyboardInterface, 1, 0, session.seat, nullptr);
    if (!sendKeymap(session.keyboard))
        return 1;

    std::string pending;
    while (!session.unavailable) {
        const int flushed = wl_display_flush(display);
        if (flushed < 0 && errno != EAGAIN)
            return 1;
        pollfd fds[] = {{wl_display_get_fd(display), short(POLLIN | (flushed < 0 ? POLLOUT : 0)), 0},
                        {STDIN_FILENO, POLLIN, 0}};
        if (poll(fds, 2, -1) < 0) {
            if (errno == EINTR)
                continue;
            return 1;
        }
        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL))
            return 1;
        if (fds[0].revents & POLLIN && wl_display_dispatch(display) < 0)
            return 1;
        if (session.unavailable)
            break;
        if (fds[1].revents) {
            char buffer[256];
            const ssize_t count = read(STDIN_FILENO, buffer, sizeof(buffer));
            if (count <= 0)
                return count == 0 ? 0 : 1;
            pending.append(buffer, count);
            for (size_t end; (end = pending.find('\n')) != std::string::npos;) {
                submit(session, std::string_view(pending).substr(0, end));
                pending.erase(0, end + 1);
            }
            if (pending.size() > 256)
                return 1;
        }
    }
    std::fputs("Wayland input method is already in use\n", stderr);
    return 1;
}
} // namespace

int main() {
    auto* display = wl_display_connect(nullptr);
    if (!display) {
        std::fputs("Could not connect the Surface keyboard to Wayland\n", stderr);
        return 1;
    }
    const int status = run(display);
    wl_display_disconnect(display);
    return status;
}
