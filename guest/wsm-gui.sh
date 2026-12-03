#!/bin/sh
# /usr/local/libexec/wsm-gui {start|stop|logout|status|prewarm}
# The GUI chain is installed but kept disabled; this enables it on demand.
#   prewarm: WindowServer + the user's desktop session, at boot, while the host window is hidden.
#            Measured (round 3, RTX 4050): the first session after boot presents 0 frames for >30 s
#            (reims' first-use GPU memory imports), a later session ~5 s; a warm session 47-61 fps.
#            So the session is created early and kept: the first visible `wsm gui start` is warm.
#   start:   same as prewarm when needed (wsmd then shows the window)
#   stop:    nothing to do in the guest: wsmd hides the window and the session stays warm
#   logout:  end the desktop session (the next start pays the first-session cost again)
set -u
WS=system/com.apple.WindowServer
USER_NAME=$(cat /var/db/wsm/user 2>/dev/null || echo dev)
# The paravirtual GPU's driver can attach after sshd is up (seen: `wsm gui start` right after a cold
# boot found no device), so wait for it before concluding there is none.
have_gpu() {
    i=0
    while [ $i -lt 60 ]; do
        ioreg -r -c AppleParavirtGPUControl 2>/dev/null | grep -q AppleParavirtGPU && return 0
        sleep 0.5; i=$((i + 1))
    done
    return 1
}

# `launchctl print` also succeeds for a loaded job that is not running: check the process.
ws_up() { pgrep -x WindowServer >/dev/null 2>&1; }
session_up() { pgrep -x -u "$USER_NAME" Finder >/dev/null 2>&1 && pgrep -x -u "$USER_NAME" Dock >/dev/null 2>&1; }
as_user() { launchctl asuser "$(id -u "$USER_NAME")" sudo -H -u "$USER_NAME" "$@"; }

wallpaper() {
    as_user osascript -l JavaScript -e 'ObjC.import("AppKit");
        ObjC.unwrap($.NSWorkspace.sharedWorkspace.desktopImageURLForScreen($.NSScreen.mainScreen).path)' 2>/dev/null
}

# Align with real Mac behavior: keep the default macOS wallpaper and user visual settings untouched.
apply_user_preferences() {
    return 0
}

bring_up_windowserver() {
    ws_up && return 0
    for l in com.apple.WindowServer com.apple.loginwindow com.apple.logind; do
        launchctl enable "system/$l" 2>/dev/null
        p=/System/Library/LaunchDaemons/$l.plist
        [ -f "$p" ] && launchctl bootstrap system "$p" 2>/dev/null
    done
    launchctl kickstart "$WS" 2>/dev/null
}

start_session() {
    session_up && return 0
    bring_up_windowserver
    defaults delete /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || true
    pkill -9 -x "Installer Progress" 2>/dev/null || true
    i=0
    while [ $i -lt 30 ]; do
        if ws_up; then
            pkill -9 -x "Installer Progress" 2>/dev/null || true
            return 0
        fi
        sleep 0.5; i=$((i + 1))
    done
    echo "WindowServer not up after 15 s" >&2
    return 1
}

case "${1:-status}" in
    prewarm)
        have_gpu || { echo "no paravirt GPU"; exit 0; }
        start_session && echo "session prewarmed"
        ;;
    start)
        have_gpu || { echo "no paravirt GPU" >&2; exit 1; }
        start_session || exit 1
        echo "session up"
        ;;
    stop)
        echo "window hidden; session kept warm (wsm gui logout ends it)"
        ;;
    logout)
        defaults delete /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null
        launchctl bootout "gui/$(id -u "$USER_NAME")" 2>/dev/null
        echo "logged out"
        ;;
    status)
        ws_up && echo "windowserver: up" || echo "windowserver: down"
        session_up && echo "session: up" || echo "session: down"
        echo "wallpaper: $(wallpaper)"
        ;;
    *)
        echo "usage: wsm-gui {start|stop|logout|status|prewarm}" >&2; exit 2
        ;;
esac
