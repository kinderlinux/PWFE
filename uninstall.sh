#!/usr/bin/env bash
#
# PWFE kaldırma betiği (tek betik, repo klonu gerekmez)
#
# Kullanım:
#   curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
#   ./uninstall.sh [--config-dir DIR] [--yes]
#
set -euo pipefail

CONFIG_DIR=""
YES=0

info() { printf '\033[1;34m[PWFE]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[PWFE]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[PWFE]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
PWFE kaldırma betiği

Kullanım:
  ./uninstall.sh [--config-dir DIR] [--yes]

Seçenekler:
  --config-dir DIR   Config dizini (varsayılan: ~/.config/pwfe veya install.env'den)
  --yes              Onay sormadan kaldır
  -h, --help         Yardım
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config-dir) CONFIG_DIR="${2:-}"; [[ -n "$CONFIG_DIR" ]] || die "--config-dir için dizin gerekli"; shift 2 ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Bilinmeyen parametre: $1 (--help)" ;;
  esac
done

have_tty() { [[ -r /dev/tty || -t 0 ]]; }

prompt() {
  # prompt "Soru" "varsayılan" -> echoes answer (or default)
  local question="$1" default="${2:-}" answer=""
  if [[ $YES -eq 1 ]]; then
    printf '%s' "$default"
    return 0
  fi
  if [[ -r /dev/tty ]]; then
    if [[ -n "$default" ]]; then
      read -r -p "$question [$default]: " answer </dev/tty || true
    else
      read -r -p "$question: " answer </dev/tty || true
    fi
  elif [[ -t 0 ]]; then
    if [[ -n "$default" ]]; then
      read -r -p "$question [$default]: " answer || true
    else
      read -r -p "$question: " answer || true
    fi
  else
    printf '%s' "$default"
    return 0
  fi
  if [[ -z "$answer" ]]; then
    printf '%s' "$default"
  else
    printf '%s' "$answer"
  fi
}

confirm() {
  # confirm "Soru" default_yes(1/0)
  local question="$1" default_yes="${2:-0}" answer="" hint=""
  if [[ $YES -eq 1 ]]; then
    return 0
  fi
  if [[ $default_yes -eq 1 ]]; then hint="E/h"; else hint="e/H"; fi
  if [[ -r /dev/tty ]]; then
    read -r -p "$question [$hint]: " answer </dev/tty || true
  elif [[ -t 0 ]]; then
    read -r -p "$question [$hint]: " answer || true
  else
    # non-interactive: use default
    [[ $default_yes -eq 1 ]] && return 0 || return 1
  fi
  if [[ -z "$answer" ]]; then
    [[ $default_yes -eq 1 ]] && return 0 || return 1
  fi
  case "$answer" in
    e|E|y|Y|evet|yes) return 0 ;;
    *) return 1 ;;
  esac
}

# Resolve config dir
if [[ -z "$CONFIG_DIR" ]]; then
  DEFAULT_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/pwfe"
  # If state file exists at default, use it; otherwise ask when interactive.
  if [[ -f "$DEFAULT_CONFIG/install.env" ]]; then
    CONFIG_DIR="$DEFAULT_CONFIG"
  else
    CONFIG_DIR="$(prompt "Config dizini" "$DEFAULT_CONFIG")"
  fi
fi

STATE_FILE="$CONFIG_DIR/install.env"
TARGET_USER="${SUDO_USER:-${USER:-}}"
PREFIX=""
UNIT_PATH=""
PORT="7933"
LINGER="0"

if [[ -f "$STATE_FILE" ]]; then
  info "Kurulum durumu okunuyor: $STATE_FILE"
  # shellcheck disable=SC1090
  . "$STATE_FILE"
  TARGET_USER="${TARGET_USER:-${SUDO_USER:-${USER:-}}}"
  PREFIX="${PREFIX:-}"
  CONFIG_DIR="${CONFIG_DIR:-$CONFIG_DIR}"
  UNIT_PATH="${UNIT_PATH:-}"
  PORT="${PORT:-7933}"
  LINGER="${LINGER:-0}"
else
  warn "install.env bulunamadı: $STATE_FILE"
  warn "Varsayılan yollar kullanılacak; gerekirse --config-dir verin."
  TARGET_USER="${TARGET_USER:-${USER:-}}"
  TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
  TARGET_HOME="${TARGET_HOME:-$HOME}"
  PREFIX="${PREFIX:-$TARGET_HOME/.local/share/pwfe}"
  UNIT_PATH="${UNIT_PATH:-$TARGET_HOME/.config/systemd/user/pwfe.service}"
fi

[[ -n "$TARGET_USER" ]] || die "Hedef kullanıcı belirlenemedi."
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
TARGET_HOME="${TARGET_HOME:-$HOME}"
[[ -n "$PREFIX" ]] || PREFIX="$TARGET_HOME/.local/share/pwfe"
[[ -n "$UNIT_PATH" ]] || UNIT_PATH="$TARGET_HOME/.config/systemd/user/pwfe.service"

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

info "PWFE kaldırılacak:"
echo "  Kullanıcı : $TARGET_USER"
echo "  Prefix    : $PREFIX"
echo "  Config    : $CONFIG_DIR"
echo "  Servis    : $UNIT_PATH"
echo "  Linger    : $LINGER"
echo

if ! confirm "PWFE kaldırılsın mı?" 0; then
  die "İptal edildi."
fi

REMOVED=()

# Stop/disable service
if command -v systemctl >/dev/null 2>&1; then
  if run_as_target_systemctl disable --now pwfe.service >/dev/null 2>&1; then
    info "Servis durduruldu ve devre dışı bırakıldı: pwfe.service"
    REMOVED+=("service:pwfe.service(disabled)")
  else
    warn "Servis durdurma/devre dışı bırakma atlandı (çalışmıyor olabilir)."
  fi
else
  warn "systemctl bulunamadı; servis yönetimi atlandı."
fi

# Remove unit
if [[ -f "$UNIT_PATH" ]]; then
  rm -f "$UNIT_PATH"
  info "Unit silindi: $UNIT_PATH"
  REMOVED+=("unit:$UNIT_PATH")
else
  warn "Unit bulunamadı (zaten yok): $UNIT_PATH"
fi

# daemon-reload
if command -v systemctl >/dev/null 2>&1; then
  run_as_target_systemctl daemon-reload >/dev/null 2>&1 || true
fi

# Remove prefix
if [[ -d "$PREFIX" ]]; then
  rm -rf "$PREFIX"
  info "Kurulum dizini silindi: $PREFIX"
  REMOVED+=("prefix:$PREFIX")
else
  warn "Kurulum dizini bulunamadı (zaten yok): $PREFIX"
fi

# Remove config
if [[ -d "$CONFIG_DIR" ]]; then
  rm -rf "$CONFIG_DIR"
  info "Config dizini silindi: $CONFIG_DIR"
  REMOVED+=("config:$CONFIG_DIR")
else
  warn "Config dizini bulunamadı (zaten yok): $CONFIG_DIR"
fi

# Linger
if [[ "$LINGER" == "1" ]]; then
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    if command -v loginctl >/dev/null 2>&1; then
      if confirm "loginctl disable-linger $TARGET_USER uygulansın mı?" 0; then
        if loginctl disable-linger "$TARGET_USER"; then
          info "Linger kapatıldı: $TARGET_USER"
          REMOVED+=("linger:$TARGET_USER(disabled)")
        else
          warn "Linger kapatılamadı: $TARGET_USER"
        fi
      else
        info "Linger korunuyor: $TARGET_USER"
      fi
    else
      warn "loginctl bulunamadı; linger değiştirilemedi."
    fi
  else
    warn "Linger bu kullanıcı için etkin olabilir ($TARGET_USER). Kapatmak için root çalıştırın:"
    warn "  sudo loginctl disable-linger $TARGET_USER"
  fi
fi

echo
info "Kaldırma tamamlandı."
if [[ ${#REMOVED[@]} -eq 0 ]]; then
  echo "  (Kaldırılacak bir şey bulunamadı.)"
else
  echo "Kaldırılanlar:"
  for item in "${REMOVED[@]}"; do
    echo "  - $item"
  done
fi
