#!/usr/bin/env bash
#
# PWFE kaldırma betiği (kurulumun tersi)
#
# Kaldırma:
#   curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
#
set -euo pipefail

TARGET_USER="${SUDO_USER:-${USER:-}}"
PREFIX=""
CONFIG_DIR=""
UNIT_PATH=""
YES=0

info() { printf '\033[1;34m[PWFE]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[PWFE]\033[0m %s\n' "$*"; }

usage() {
  cat <<'EOF'
PWFE kaldırma betiği

Kullanım:
  ./uninstall.sh [--yes] [--prefix DIR] [--config-dir DIR]

Seçenekler:
  --yes              Onay sormadan kaldır
  --prefix DIR       Kurulum dizini (varsayılan: install.env veya ~/.local/share/pwfe)
  --config-dir DIR   Config dizini (varsayılan: install.env veya ~/.config/pwfe)
  -h, --help         Yardım
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --yes|-y) YES=1; shift ;;
    --prefix) PREFIX="${2:-}"; shift 2 ;;
    --config-dir) CONFIG_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) shift ;;
  esac
done

[[ -n "$TARGET_USER" ]] || TARGET_USER="$(id -un 2>/dev/null || echo "")"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
TARGET_HOME="${TARGET_HOME:-${HOME:-.}}"

CONFIG_DIR="${CONFIG_DIR:-$TARGET_HOME/.config/pwfe}"
STATE_FILE="$CONFIG_DIR/install.env"
if [[ -f "$STATE_FILE" ]]; then
  # shellcheck disable=SC1090
  . "$STATE_FILE"
fi

# CLI argümanları install.env'den geleni ezer
# (yukarıda --config-dir/--prefix zaten set edildi ise koru)
PREFIX="${PREFIX:-$TARGET_HOME/.local/share/pwfe}"
CONFIG_DIR="${CONFIG_DIR:-$TARGET_HOME/.config/pwfe}"
UNIT_PATH="${UNIT_PATH:-$TARGET_HOME/.config/systemd/user/pwfe.service}"

run_as_target() {
  if [[ "${EUID:-$(id -u)}" -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
    runuser -u "$TARGET_USER" -- "$@"
  else
    "$@"
  fi
}
run_as_target_systemctl() {
  if [[ "${EUID:-$(id -u)}" -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
    runuser -u "$TARGET_USER" -- systemctl --user "$@"
  else
    systemctl --user "$@"
  fi
}

if [[ $YES -ne 1 && ( -r /dev/tty || -t 0 ) ]]; then
  echo "[PWFE] Kaldırılacak:"
  echo "  Kullanıcı : $TARGET_USER"
  echo "  Prefix    : $PREFIX"
  echo "  Config    : $CONFIG_DIR"
  echo "  Servis    : $UNIT_PATH"
  printf "Devam edilsin mi? [e/H]: "
  ans=""
  if [[ -r /dev/tty ]]; then read -r ans </dev/tty || true; else read -r ans || true; fi
  case "$ans" in e|E|y|Y|evet|yes) ;; *) echo "[PWFE] İptal."; exit 1 ;; esac
fi

info "PWFE kaldırılıyor..."
if command -v systemctl >/dev/null 2>&1; then
  run_as_target_systemctl disable --now pwfe.service >/dev/null 2>&1 || true
  rm -f "$UNIT_PATH"
  run_as_target_systemctl daemon-reload >/dev/null 2>&1 || true
fi

rm -rf "$PREFIX" "$CONFIG_DIR"
info "Kaldırıldı."
echo "  Silinen: $PREFIX"
echo "  Silinen: $CONFIG_DIR"
