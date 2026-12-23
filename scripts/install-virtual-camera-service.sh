#!/usr/bin/env bash
set -euo pipefail

# Make the GC2607 virtual camera survive reboots, end to end:
#
#   1. v4l2loopback auto-loads at boot with the right options, so
#      /dev/video60 ("GC2607 Virtual Camera") exists before the user logs in.
#   2. A systemd --user service runs the relayd engine
#      (virtual-camera.sh run): relayd powers the real GC2607 sensor only while
#      an app is actually using the virtual device, then idles off.
#   3. The WirePlumber desktop integration is installed so apps prefer the
#      virtual camera and the raw IPU6 nodes stay hidden.
#
# Re-runnable: every step is idempotent.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="${GC2607_PREFIX:-$HOME/opt/gc2607-ipu6}"
INSTALL_SCRIPTS_DIR="${PREFIX}/scripts"

VIDEO_NR="${GC2607_VCAM_VIDEO_NR:-60}"
LABEL="${GC2607_VCAM_LABEL:-GC2607 Virtual Camera}"
EXCLUSIVE_CAPS="${GC2607_VCAM_EXCLUSIVE_CAPS:-1}"
MAX_BUFFERS="${GC2607_VCAM_MAX_BUFFERS:-2}"

UNIT_NAME="${GC2607_VCAM_UNIT_NAME:-gc2607-camera}"
UNIT_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/${UNIT_NAME}.service"

MODULES_LOAD_CONF="/etc/modules-load.d/gc2607-v4l2loopback.conf"
# Prefix with zz- so this overrides distro drop-ins such as Ubuntu/Debian's
# /etc/modprobe.d/v4l2-relayd.conf (which otherwise sorts after gc2607-*).
MODPROBE_CONF="/etc/modprobe.d/zz-gc2607-v4l2loopback.conf"
LEGACY_MODPROBE_CONF="/etc/modprobe.d/gc2607-v4l2loopback.conf"

echo "==> Installing v4l2loopback auto-load drop-ins (sudo)"

sudo install -m 0644 /dev/stdin "$MODULES_LOAD_CONF" <<EOF
# Auto-load the v4l2loopback module at boot for the GC2607 virtual camera.
v4l2loopback
EOF
echo "    wrote $MODULES_LOAD_CONF"

sudo install -m 0644 /dev/stdin "$MODPROBE_CONF" <<EOF
# Options for the GC2607 virtual camera loopback device.
# Keep these in sync with scripts/virtual-camera.sh (ensure_loopback).
options v4l2loopback devices=1 video_nr=${VIDEO_NR} card_label="${LABEL}" exclusive_caps=${EXCLUSIVE_CAPS} max_buffers=${MAX_BUFFERS}
EOF
echo "    wrote $MODPROBE_CONF"

if [[ -e "$LEGACY_MODPROBE_CONF" ]]; then
    sudo rm -f "$LEGACY_MODPROBE_CONF"
    echo "    removed legacy $LEGACY_MODPROBE_CONF"
fi

echo "==> Installing runtime scripts to ${INSTALL_SCRIPTS_DIR}"
install -d -m 0755 "$INSTALL_SCRIPTS_DIR"
install -m 0755 "$ROOT/scripts/virtual-camera.sh" "$INSTALL_SCRIPTS_DIR/virtual-camera.sh"
install -m 0755 "$ROOT/scripts/run-virtual-camera-feeder.sh" "$INSTALL_SCRIPTS_DIR/run-virtual-camera-feeder.sh"

echo "==> Installing WirePlumber desktop integration"
"$ROOT/scripts/install-virtual-camera-desktop.sh"

# Use systemd %h specifier when PREFIX is under $HOME so the unit has no
# hardcoded username or temporary clone path.
if [[ "$PREFIX" == "$HOME"/* ]]; then
    UNIT_PREFIX="%h/${PREFIX#"$HOME"/}"
else
    UNIT_PREFIX="$PREFIX"
fi
UNIT_SCRIPT="${UNIT_PREFIX}/scripts/virtual-camera.sh"

echo "==> Installing systemd --user relayd engine service"
mkdir -p "$(dirname "$UNIT_FILE")"
install -m 0644 /dev/stdin "$UNIT_FILE" <<EOF
[Unit]
Description=GC2607 on-demand virtual camera (v4l2-relayd engine)
Documentation=https://github.com/AlexDaichendt/gc2607-camera-linux
# The real sensor and PipeWire registration both need the graphical user
# session's media stack to be up first.
After=pipewire.service wireplumber.service
Wants=pipewire.service wireplumber.service

[Service]
Type=simple
Environment="GC2607_PREFIX=${UNIT_PREFIX}"
Environment="GC2607_VCAM_VIDEO_NR=${VIDEO_NR}"
Environment="GC2607_VCAM_LABEL=${LABEL}"
ExecStart=${UNIT_SCRIPT} run
ExecStartPost=-${UNIT_SCRIPT} register --wait
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
echo "    wrote $UNIT_FILE"

systemctl --user daemon-reload
systemctl --user enable --now "${UNIT_NAME}.service"

echo
echo "Done. The GC2607 virtual camera is now persistent across reboots."
echo "  - v4l2loopback auto-loads at boot (/dev/video${VIDEO_NR} = '${LABEL}')"
echo "  - runtime scripts installed in ${INSTALL_SCRIPTS_DIR} (independent of git clone)"
echo "  - ${UNIT_NAME}.service starts the relayd engine on login"
echo
echo "Check status with: ${INSTALL_SCRIPTS_DIR}/virtual-camera.sh status"
