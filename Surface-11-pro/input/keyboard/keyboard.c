// SPDX-License-Identifier: MIT
#define _GNU_SOURCE
#include <errno.h>
#include <linux/input-event-codes.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include "input-method-unstable-v2.h"
#include "virtual-keyboard-unstable-v1.h"

struct keyboard {
    struct wl_seat *seat;
    struct zwp_input_method_manager_v2 *input_manager;
    struct zwp_virtual_keyboard_manager_v1 *key_manager;
    struct zwp_input_method_v2 *input;
    struct zwp_virtual_keyboard_v1 *keys;
    uint32_t serial, hints, purpose;
    bool pending_active, active, unavailable, new_field;
};

static void activate(void *data, struct zwp_input_method_v2 *input) {
    (void)input;
    struct keyboard *keyboard = data;
    keyboard->pending_active = true;
    keyboard->new_field = true;
    keyboard->hints = keyboard->purpose = 0;
}

static void deactivate(void *data, struct zwp_input_method_v2 *input) {
    (void)input;
    ((struct keyboard *)data)->pending_active = false;
}

static void content_type(void *data, struct zwp_input_method_v2 *input, uint32_t hints, uint32_t purpose) {
    (void)input;
    struct keyboard *keyboard = data;
    keyboard->hints = hints;
    keyboard->purpose = purpose;
}

static void done(void *data, struct zwp_input_method_v2 *input) {
    (void)input;
    struct keyboard *keyboard = data;
    keyboard->serial++;
    keyboard->active = keyboard->pending_active;
    // text-input-v3 content hints and purposes. Suppress prediction for credentials.
    const bool secure = (keyboard->hints & 0xc0) || keyboard->purpose == 8 || keyboard->purpose == 9;
    const bool numeric = (keyboard->purpose >= 2 && keyboard->purpose <= 4) || keyboard->purpose == 9;
    printf("state %d %d %d %d\n", keyboard->active, secure, numeric, keyboard->new_field);
    fflush(stdout);
    keyboard->new_field = false;
}

static void surrounding_text(void *data, struct zwp_input_method_v2 *input, const char *text,
                             uint32_t cursor, uint32_t anchor) {
    (void)data; (void)input; (void)text; (void)cursor; (void)anchor;
}

static void text_change_cause(void *data, struct zwp_input_method_v2 *input, uint32_t cause) {
    (void)input;
    if (cause != 0)
        ((struct keyboard *)data)->new_field = true;
}

static void unavailable(void *data, struct zwp_input_method_v2 *input) {
    (void)input;
    ((struct keyboard *)data)->unavailable = true;
}

static const struct zwp_input_method_v2_listener input_listener = {
    .activate = activate, .deactivate = deactivate, .surrounding_text = surrounding_text,
    .text_change_cause = text_change_cause, .content_type = content_type, .done = done,
    .unavailable = unavailable,
};

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *iface, uint32_t version) {
    (void)version;
    struct keyboard *keyboard = data;
    if (!strcmp(iface, wl_seat_interface.name) && !keyboard->seat)
        keyboard->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    else if (!strcmp(iface, zwp_input_method_manager_v2_interface.name))
        keyboard->input_manager = wl_registry_bind(registry, name, &zwp_input_method_manager_v2_interface, 1);
    else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name))
        keyboard->key_manager = wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
}

static void remove_global(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data; (void)registry; (void)name;
}

static int send_keymap(struct zwp_virtual_keyboard_v1 *keys) {
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!context)
        return -1;
    const struct xkb_rule_names names = {.layout = "us"};
    struct xkb_keymap *map = xkb_keymap_new_from_names(context, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    char *text = map ? xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1) : NULL;
    int result = -1;
    if (text) {
        FILE *file = tmpfile();
        const size_t length = strlen(text) + 1;
        if (file) {
            if (fwrite(text, 1, length, file) == length && fflush(file) == 0) {
                zwp_virtual_keyboard_v1_keymap(keys, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fileno(file), length);
                result = 0;
            }
            fclose(file);
        }
    }
    free(text);
    xkb_keymap_unref(map);
    xkb_context_unref(context);
    return result;
}

static void handle_command(struct keyboard *keyboard, const char *command) {
    if (!keyboard->active)
        return;
    if (!strncmp(command, "t ", 2)) {
        zwp_input_method_v2_commit_string(keyboard->input, command + 2);
        zwp_input_method_v2_commit(keyboard->input, keyboard->serial);
        return;
    }

    uint32_t key;
    if (!strcmp(command, "backspace")) key = KEY_BACKSPACE;
    else if (!strcmp(command, "enter")) key = KEY_ENTER;
    else if (!strcmp(command, "left")) key = KEY_LEFT;
    else if (!strcmp(command, "right")) key = KEY_RIGHT;
    else return;

    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
        return;
    const uint32_t time = now.tv_sec * 1000ULL + now.tv_nsec / 1000000;
    zwp_virtual_keyboard_v1_key(keyboard->keys, time, key, WL_KEYBOARD_KEY_STATE_PRESSED);
    zwp_virtual_keyboard_v1_key(keyboard->keys, time, key, WL_KEYBOARD_KEY_STATE_RELEASED);
}

static int run(struct wl_display *display, struct keyboard *keyboard) {
    char command[1024];
    size_t length = 0;
    bool overflow = false;
    while (!keyboard->unavailable) {
        const int flush = wl_display_flush(display);
        if (flush < 0 && errno != EAGAIN)
            return 1;
        struct pollfd fds[] = {
            {wl_display_get_fd(display), POLLIN | (flush < 0 ? POLLOUT : 0), 0},
            {STDIN_FILENO, POLLIN, 0},
        };
        if (poll(fds, 2, -1) < 0) {
            if (errno == EINTR)
                continue;
            return 1;
        }
        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL))
            return 1;
        if (fds[0].revents & POLLIN && wl_display_dispatch(display) < 0)
            return 1;
        if (keyboard->unavailable)
            return 1;
        if (fds[1].revents & (POLLIN | POLLHUP)) {
            char buffer[512];
            const ssize_t count = read(STDIN_FILENO, buffer, sizeof(buffer));
            if (count <= 0)
                return count < 0;
            for (ssize_t i = 0; i < count; ++i) {
                if (buffer[i] == '\n') {
                    command[length] = '\0';
                    if (!overflow)
                        handle_command(keyboard, command);
                    length = 0;
                    overflow = false;
                } else if (length < sizeof(command) - 1) {
                    command[length++] = buffer[i];
                } else {
                    overflow = true;
                }
            }
        }
    }
    return 1;
}

int main(void) {
    struct keyboard keyboard = {0};
    struct wl_display *display = wl_display_connect(NULL);
    if (!display)
        return 1;
    struct wl_registry *registry = wl_display_get_registry(display);
    const struct wl_registry_listener registry_listener = {global, remove_global};
    wl_registry_add_listener(registry, &registry_listener, &keyboard);
    int result = 1;
    if (wl_display_roundtrip(display) >= 0 && keyboard.seat && keyboard.input_manager && keyboard.key_manager) {
        keyboard.input = zwp_input_method_manager_v2_get_input_method(keyboard.input_manager, keyboard.seat);
        keyboard.keys = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(keyboard.key_manager, keyboard.seat);
        zwp_input_method_v2_add_listener(keyboard.input, &input_listener, &keyboard);
        if (send_keymap(keyboard.keys) == 0 && wl_display_roundtrip(display) >= 0)
            result = run(display, &keyboard);
    }
    wl_display_disconnect(display);
    return result;
}
