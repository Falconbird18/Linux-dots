# Authenticate once and refresh sudo's normal timestamp while setup is running.
start_sudo_session() {
    if [[ -n ${LINUX_DOTS_SUDO_KEEPALIVE_PID:-} ]] &&
        kill -0 "$LINUX_DOTS_SUDO_KEEPALIVE_PID" 2>/dev/null; then
        return
    fi
    sudo -v || return
    local owner=$BASHPID
    (
        while sleep 30 && kill -0 "$owner" 2>/dev/null; do
            sudo -n -v || break
        done
    ) </dev/null >/dev/null 2>&1 &
    export LINUX_DOTS_SUDO_KEEPALIVE_PID=$!
    trap 'kill "$LINUX_DOTS_SUDO_KEEPALIVE_PID" 2>/dev/null || true' EXIT
}
