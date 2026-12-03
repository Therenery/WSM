#!/bin/sh
# com.wsm.firstboot: one-shot, per-instance identity. Runs as root at first boot of an instance.
# The base image contains NO host keys, user, password or authorized key; all of it comes from
# the config disk (a raw ustar archive on a SATA disk) that `wsm create` generates.
exec >>/var/log/wsm-firstboot.log 2>&1
set -eu
umask 077
DONE=/var/db/wsm/firstboot.done
[ -f "$DONE" ] && exit 0
mkdir -p /var/db/wsm

# 1. find the config disk: the one disk whose first block is a ustar header naming wsm-config.json
CFG=""
for d in /dev/rdisk[0-9]*; do
    case "$d" in *s[0-9]*) continue ;; esac
    if dd if="$d" bs=512 count=1 2>/dev/null | head -c 20 | grep -q '^wsm-config.json'; then CFG=$d; break; fi
done
if [ -z "$CFG" ]; then echo "no config disk"; exit 1; fi
W=$(mktemp -d /var/db/wsm/cfg.XXXXXX)
tar -xf "$CFG" -C "$W" || exit 1

# plutil reads JSON and is always present; /usr/bin/python3 is only a CLT-installer stub on a base without CLT.
USER_NAME=$(plutil -extract user raw -o - "$W/wsm-config.json")
HOST=$(plutil -extract hostname raw -o - "$W/wsm-config.json")
case "$USER_NAME" in ''|*[!a-z0-9_-]*) echo "bad user name"; exit 1 ;; esac
case "$HOST" in ''|*[!A-Za-z0-9-]*) echo "bad hostname"; exit 1 ;; esac

# 2. hostname
scutil --set HostName "$HOST"; scutil --set LocalHostName "$HOST"; scutil --set ComputerName "$HOST"

# 3. SSH host keys (unique per instance)
ssh-keygen -A

# 4. Align with real Mac behavior: do not create a pre-seeded dev user or autologin;
#    let macOS Setup Assistant guide the user through account creation, password, and Apple ID.
rm -f /etc/kcpassword /var/db/wsm/firstboot-password /var/db/.AppleSetupDone
defaults delete /Library/Preferences/com.apple.loginwindow autoLoginUser 2>/dev/null || true
echo "$USER_NAME" > /var/db/wsm/user

# Keep macOS native GUI services enabled on boot so Setup Assistant / loginwindow starts automatically.
for svc in com.apple.WindowServer com.apple.loginwindow com.apple.logind; do
    launchctl enable "system/$svc" 2>/dev/null || true
done

mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/010-wsm.conf <<EOF
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
chmod 644 /etc/ssh/sshd_config.d/010-wsm.conf
/usr/sbin/sshd -t

# 5. never sleep: a sleeping guest takes the NIC and every SSH session down (S3/S4 are also off in QEMU)
pmset -a sleep 0 disksleep 0 displaysleep 0 standby 0 autopoweroff 0 hibernatemode 0 powernap 0

# 6. headless instances: disable consumer/AI/indexing user agents only if user exists
if ! ioreg -r -c AppleParavirtGPUControl 2>/dev/null | grep -q AppleParavirtGPU; then
    if id "$USER_NAME" >/dev/null 2>&1; then
        UID_N=$(id -u "$USER_NAME")
        grep -v '^#' /usr/local/share/wsm/launchctl-user-disable.txt | grep . | while read -r l; do
            launchctl disable "user/$UID_N/$l" || true
        done
    fi
fi

rm -rf "$W"
date > "$DONE"
launchctl disable system/com.wsm.firstboot
exit 0
