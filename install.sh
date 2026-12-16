#!/usr/bin/env bash
#
# PWFE kurulum betiği (tek betik, repo klonu gerekmez)
#
# Tek komut kurulum:
#   curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash
#
# Notlar:
#   - Sürüm kaynak koddan derlenmez; GitHub Releases'ten imzalı binary indirilir.
#   - Güncelleme şifresi yoktur.
#   - Yalnızca user systemd servisi kurulur (pwfe.service).
#   - loginctl enable-linger programa gömülmez; betik --linger ile uygular.
#
set -euo pipefail

REPO="kinderlinux/PWFE"
RELEASE_BASE="https://github.com/${REPO}/releases/latest/download"
MODE="install"
TARGET_USER="${SUDO_USER:-${USER:-}}"
PREFIX=""
CONFIG_DIR=""
UNIT_DIR=""
DO_LINGER=0
YES=0
ASKED_PORT=""
# Directories collected as newline-separated entries in SHARED_DIRS
SHARED_DIRS=""

info() { printf '\033[1;34m[PWFE]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[PWFE]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[PWFE]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
PWFE kurulum betiği (tek betik, imzalı release indirir)

Tek komut:
  curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash

Kullanım:
  ./install.sh [seçenekler]

Seçenekler:
  --user                (uyumluluk için; varsayılan kurulum akışı)
  --user-target USER    Hedef kullanıcı (varsayılan: SUDO_USER veya mevcut kullanıcı)
  --prefix DIR          Kurulum dizini (varsayılan: ~/.local/share/pwfe)
  --config-dir DIR      Config dizini (varsayılan: ~/.config/pwfe)
  --unit-dir DIR        systemd user unit dizini (varsayılan: ~/.config/systemd/user)
  --linger              loginctl enable-linger <user> (yalnızca root; program gömmez)
  --yes                 Soruları sormadan varsayılanlarla kur (non-interactive)
  -h, --help            Yardım

Kaldırma:
  curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
  # veya kurulum sonrası:
  ~/.local/share/pwfe/uninstall.sh

Notlar:
  - Güncelleme şifresi yoktur.
  - Eksik araç olursa (curl/openssl/sha256sum/systemctl) net hata verir.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) shift ;; # compat, default
    --user-target) TARGET_USER="${2:-}"; [[ -n "$TARGET_USER" ]] || die "--user-target için kullanıcı adı gerekli"; shift 2 ;;
    --prefix) PREFIX="${2:-}"; [[ -n "$PREFIX" ]] || die "--prefix için dizin gerekli"; shift 2 ;;
    --config-dir) CONFIG_DIR="${2:-}"; [[ -n "$CONFIG_DIR" ]] || die "--config-dir için dizin gerekli"; shift 2 ;;
    --unit-dir) UNIT_DIR="${2:-}"; [[ -n "$UNIT_DIR" ]] || die "--unit-dir için dizin gerekli"; shift 2 ;;
    --linger) DO_LINGER=1; shift ;;
    --yes|-y) YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "Bilinmeyen parametre: $1 (--help)" ;;
  esac
done

have_tty() { [[ -r /dev/tty || -t 0 ]]; }

is_interactive() {
  [[ $YES -eq 0 ]] && have_tty
}

prompt() {
  # prompt "Soru" "varsayılan" -> echoes answer (or default)
  local question="$1" default="${2:-}" answer=""
  if ! is_interactive; then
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
  local question="$1" default_yes="${2:-1}" answer="" hint=""
  if ! is_interactive; then
    [[ $default_yes -eq 1 ]] && return 0 || return 1
  fi
  if [[ $default_yes -eq 1 ]]; then hint="E/h"; else hint="e/H"; fi
  if [[ -r /dev/tty ]]; then
    read -r -p "$question [$hint]: " answer </dev/tty || true
  elif [[ -t 0 ]]; then
    read -r -p "$question [$hint]: " answer || true
  else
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

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Gerekli komut bulunamadı: $1"
}

# Required tools
need_cmd curl
need_cmd openssl
need_cmd sha256sum
need_cmd base64
command -v systemctl >/dev/null 2>&1 || die "systemctl bulunamadı. Bu sistem systemd kullanmıyor."

# Resolve target user/home
[[ -n "$TARGET_USER" ]] || TARGET_USER="${USER:-}"
[[ -n "$TARGET_USER" ]] || die "Hedef kullanıcı belirlenemedi. --user-target kullanın."
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
[[ -n "$TARGET_HOME" ]] || die "Kullanıcı bulunamadı: $TARGET_USER"

DEFAULT_PREFIX="$TARGET_HOME/.local/share/pwfe"
DEFAULT_CONFIG="$TARGET_HOME/.config/pwfe"
DEFAULT_PORT="7933"

# Interactive questions (all in one place)
info "PWFE kurulumu (imzalı release indirilecek)"
echo

TARGET_USER="$(prompt "Hedef kullanıcı" "$TARGET_USER")"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
[[ -n "$TARGET_HOME" ]] || die "Kullanıcı bulunamadı: $TARGET_USER"
DEFAULT_PREFIX="$TARGET_HOME/.local/share/pwfe"
DEFAULT_CONFIG="$TARGET_HOME/.config/pwfe"

if [[ -z "$PREFIX" ]]; then
  PREFIX="$(prompt "Kurulum dizini (prefix)" "$DEFAULT_PREFIX")"
fi
if [[ -z "$CONFIG_DIR" ]]; then
  CONFIG_DIR="$(prompt "Config dizini" "$DEFAULT_CONFIG")"
fi
PORT_INPUT="$(prompt "Port" "$DEFAULT_PORT")"
if [[ "$PORT_INPUT" =~ ^[0-9]+$ ]] && [ "$PORT_INPUT" -ge 1 ] && [ "$PORT_INPUT" -le 65535 ]; then
  PORT="$PORT_INPUT"
else
  die "Geçersiz port: $PORT_INPUT"
fi

# Shared directories
echo
info "Paylaşılacak dizinleri girin (boş = bitir/hiç yok)."
info "Örnek: /home/$TARGET_USER/Paylaşılan  veya virgülle: /srv/a,/srv/b"
while true; do
  DIR_INPUT="$(prompt "Paylaşılacak dizin (boş=bitir)" "")"
  # trim whitespace
  DIR_INPUT="$(printf '%s' "$DIR_INPUT" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  if [[ -z "$DIR_INPUT" ]]; then
    break
  fi
  # allow comma-separated
  IFS=',' read -r -a _dirs <<< "$DIR_INPUT"
  for d in "${_dirs[@]}"; do
    d="$(printf '%s' "$d" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    [[ -z "$d" ]] && continue
    # expand leading ~
    if [[ "$d" == "~"* ]]; then
      d="${d/#\~/$TARGET_HOME}"
    fi
    if [[ ! -d "$d" ]]; then
      if confirm "Dizin yok: $d — yine de eklensin mi?" 0; then
        :
      else
        continue
      fi
    fi
    if [[ -n "$SHARED_DIRS" ]]; then
      SHARED_DIRS="${SHARED_DIRS}"$'\n'"${d}"
    else
      SHARED_DIRS="${d}"
    fi
    info "Eklendi: $d"
  done
  # ask if they want to add more (only when interactive; in non-interactive loop won't run)
  if ! is_interactive; then
    break
  fi
  if ! confirm "Başka dizin eklenecek mi?" 0; then
    break
  fi
done

# Linger
if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
  if [[ $DO_LINGER -eq 0 ]]; then
    if confirm "loginctl enable-linger $TARGET_USER uygulansın mı? (oturum açılmadan servis çalışsın)" 1; then
      DO_LINGER=1
    fi
  fi
else
  if [[ $DO_LINGER -eq 1 ]]; then
    die "--linger root gerektirir: sudo ./install.sh --user-target $TARGET_USER --linger"
  fi
fi

UNIT_DIR="${UNIT_DIR:-$TARGET_HOME/.config/systemd/user}"
SERVICE_PATH="$UNIT_DIR/pwfe.service"
UNIT_PREFIX="%h/.local/share/pwfe"
UNIT_CONFIG="%h/.config/pwfe/config.json"
if [[ "$PREFIX" != "$DEFAULT_PREFIX" ]]; then
  UNIT_PREFIX="$PREFIX"
fi
if [[ "$CONFIG_DIR" != "$DEFAULT_CONFIG" ]]; then
  UNIT_CONFIG="$CONFIG_DIR/config.json"
fi

echo
info "Kurulum özeti:"
echo "  Kullanıcı : $TARGET_USER"
echo "  Prefix    : $PREFIX"
echo "  Config    : $CONFIG_DIR/config.json"
echo "  Port      : $PORT"
if [[ -n "$SHARED_DIRS" ]]; then
  echo "  Dizinler  :"
  while IFS= read -r d; do [[ -n "$d" ]] && echo "    - $d"; done <<< "$SHARED_DIRS"
else
  echo "  Dizinler  : (yok)"
fi
echo "  Servis    : $SERVICE_PATH"
echo "  Linger    : $([[ $DO_LINGER -eq 1 ]] && echo evet || echo hayır)"
echo

if ! confirm "Kuruluma devam edilsin mi?" 1; then
  die "İptal edildi."
fi

# Temp workspace
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pwfe-install.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

# Download assets
info "Sürüm bilgisi alınıyor..."
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/version.txt" "$RELEASE_BASE/version.txt"
VERSION="$(tr -d '[:space:]' < "$TMP_DIR/version.txt")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || die "Geçersiz sürüm dosyası: $VERSION"
info "Son sürüm: v$VERSION"

info "Binary indiriliyor..."
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64" "$RELEASE_BASE/pwfe-linux-amd64"
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64.sha256" "$RELEASE_BASE/pwfe-linux-amd64.sha256"
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64.sig" "$RELEASE_BASE/pwfe-linux-amd64.sig"

# SHA256 verify
info "SHA256 doğrulanıyor..."
EXPECTED_SHA="$(awk '{print $1}' "$TMP_DIR/pwfe-linux-amd64.sha256" | head -n1)"
[[ "$EXPECTED_SHA" =~ ^[a-fA-F0-9]{64}$ ]] || die "Geçersiz SHA256 dosyası."
printf '%s  %s\n' "$EXPECTED_SHA" "$TMP_DIR/pwfe-linux-amd64" > "$TMP_DIR/pwfe-linux-amd64.sha256.check"
sha256sum -c "$TMP_DIR/pwfe-linux-amd64.sha256.check" >/dev/null 2>&1 || die "SHA256 doğrulaması başarısız!"
info "SHA256 doğrulandı."

# Signature verify (Ed25519, raw signature over raw binary bytes)
info "İmza doğrulanıyor (Ed25519)..."
cat > "$TMP_DIR/pwfe-release.pub.pem" <<'PUB'
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAs2IHVbpwkAW4QTAAI6BHeImQzLh1X7gH+aj/LuvqhyE=
-----END PUBLIC KEY-----
PUB

# .sig is base64 of raw 64-byte signature
base64 -d "$TMP_DIR/pwfe-linux-amd64.sig" > "$TMP_DIR/pwfe-linux-amd64.sig.bin" 2>/dev/null || \
  die "İmza dosyası base64 decode edilemedi."
SIG_SIZE="$(wc -c < "$TMP_DIR/pwfe-linux-amd64.sig.bin" | tr -d ' ')"
[[ "$SIG_SIZE" == "64" ]] || die "Geçersiz imza boyutu: $SIG_SIZE (64 bekleniyordu)."

if ! openssl pkeyutl -verify -rawin \
  -in "$TMP_DIR/pwfe-linux-amd64" \
  -sigfile "$TMP_DIR/pwfe-linux-amd64.sig.bin" \
  -inkey "$TMP_DIR/pwfe-release.pub.pem" -pubin >/dev/null 2>&1; then
  die "İmza doğrulaması BAŞARISIZ! İndirilen dosya güvenilir değil."
fi
info "İmza doğrulandı."

# Prepare dirs
mkdir -p "$PREFIX/static" "$PREFIX/.update" "$CONFIG_DIR" "$UNIT_DIR"

# Stop running service before replacing binary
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

run_as_target_systemctl stop pwfe.service >/dev/null 2>&1 || true

# Install binary
info "Dosyalar kuruluyor: $PREFIX"
cp -f "$TMP_DIR/pwfe-linux-amd64" "$PREFIX/pwfe.new"
chmod 0755 "$PREFIX/pwfe.new"
mv -f "$PREFIX/pwfe.new" "$PREFIX/pwfe"
printf '%s\n' "$VERSION" > "$PREFIX/version.txt.new"
mv -f "$PREFIX/version.txt.new" "$PREFIX/version.txt"

# Build config.json
CONFIG_JSON="$TMP_DIR/config.json"
{
  echo '{'
  echo "  \"port\": $PORT,"
  echo '  "directories": ['
  if [[ -n "$SHARED_DIRS" ]]; then
    first=1
    while IFS= read -r d; do
      [[ -z "$d" ]] && continue
      # JSON-escape backslash and quote minimally
      esc="$(printf '%s' "$d" | sed 's/\\/\\\\/g; s/"/\\"/g')"
      if [[ $first -eq 1 ]]; then
        printf '    "%s"' "$esc"
        first=0
      else
        printf ',\n    "%s"' "$esc"
      fi
    done <<< "$SHARED_DIRS"
    echo
  fi
  echo '  ]'
  echo '}'
} > "$CONFIG_JSON"

# Write config (overwrite? ask if exists)
if [[ -f "$CONFIG_DIR/config.json" ]]; then
  if confirm "Config zaten var: $CONFIG_DIR/config.json — üzerine yazılsın mı?" 1; then
    cp -f "$CONFIG_JSON" "$CONFIG_DIR/config.json.new"
    mv -f "$CONFIG_DIR/config.json.new" "$CONFIG_DIR/config.json"
    info "Config güncellendi: $CONFIG_DIR/config.json"
  else
    info "Mevcut config korundu: $CONFIG_DIR/config.json"
  fi
else
  cp -f "$CONFIG_JSON" "$CONFIG_DIR/config.json.new"
  mv -f "$CONFIG_DIR/config.json.new" "$CONFIG_DIR/config.json"
  info "Config oluşturuldu: $CONFIG_DIR/config.json"
fi
chmod 0644 "$CONFIG_DIR/config.json"


# Install uninstall.sh copy (embedded)
cat > "$PREFIX/uninstall.sh" <<'UNINSTALL_SCRIPT'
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

UNINSTALL_SCRIPT
chmod 0755 "$PREFIX/uninstall.sh"

# Write state file
STATE_FILE="$CONFIG_DIR/install.env"
{
  printf 'TARGET_USER=%q\n' "$TARGET_USER"
  printf 'PREFIX=%q\n' "$PREFIX"
  printf 'CONFIG_DIR=%q\n' "$CONFIG_DIR"
  printf 'UNIT_PATH=%q\n' "$SERVICE_PATH"
  printf 'PORT=%q\n' "$PORT"
  printf 'LINGER=%q\n' "$DO_LINGER"
  printf 'VERSION=%q\n' "$VERSION"
} > "$STATE_FILE.new"
mv -f "$STATE_FILE.new" "$STATE_FILE"
chmod 0644 "$STATE_FILE"
info "Durum dosyası yazıldı: $STATE_FILE"

# Install systemd user unit
cat > "$SERVICE_PATH" <<EOF
[Unit]
Description=Panda Web File Explorer (PWFE)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$UNIT_PREFIX
ExecStart=$UNIT_PREFIX/pwfe
Restart=always
RestartSec=3
Environment=PWFE_CONFIG=$UNIT_CONFIG

[Install]
WantedBy=default.target
EOF
chmod 0644 "$SERVICE_PATH"
info "Servis dosyası yazıldı: $SERVICE_PATH"

# Ensure ownership when running as root for another user
if [[ ${EUID:-$(id -u)} -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
  chown -R "$TARGET_USER":"$TARGET_USER" "$PREFIX" "$CONFIG_DIR" "$TARGET_HOME/.config/systemd" 2>/dev/null || true
fi

# Optional linger
if [[ $DO_LINGER -eq 1 ]]; then
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    die "--linger root gerektirir."
  fi
  command -v loginctl >/dev/null 2>&1 || die "loginctl bulunamadı."
  loginctl enable-linger "$TARGET_USER"
  info "loginctl enable-linger etkin: $TARGET_USER"
fi

# Enable/start user service
SERVICE_STARTED=0
if run_as_target_systemctl daemon-reload >/dev/null 2>&1; then
  if run_as_target_systemctl enable --now pwfe.service >/dev/null 2>&1; then
    info "Servis etkinleştirildi ve başlatıldı: pwfe.service"
    SERVICE_STARTED=1
  else
    warn "Servis enable/start başarısız. Hedef kullanıcı oturumunda çalıştırın:"
    warn "  systemctl --user enable --now pwfe.service"
  fi
else
  warn "systemctl --user bus erişilemedi. Kurulum tamam, servisi hedef kullanıcı oturumunda etkinleştirin:"
  warn "  systemctl --user daemon-reload && systemctl --user enable --now pwfe.service"
  warn "Boot sonrası çalışması için (root): loginctl enable-linger $TARGET_USER"
fi

# Health check
HEALTH_URL="http://127.0.0.1:${PORT}/health"
HEALTH_OK=0
if [[ $SERVICE_STARTED -eq 1 ]]; then
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if curl -fsS --max-time 2 "$HEALTH_URL" >/dev/null 2>&1; then
      HEALTH_OK=1
      break
    fi
    sleep 1
  done
fi

echo
if [[ $HEALTH_OK -eq 1 ]]; then
  info "Kurulum tamamlandı. Sağlık kontrolü OK: $HEALTH_URL"
elif [[ $SERVICE_STARTED -eq 1 ]]; then
  warn "Kurulum tamamlandı ama sağlık kontrolü doğrulanamadı: $HEALTH_URL"
  warn "Servis durumu: systemctl --user status pwfe.service"
  warn "Log: journalctl --user -u pwfe.service -n 80 --no-pager"
  die "Sağlık kontrolü başarısız."
else
  warn "Kurulum dosyaları yerleştirildi; servis başlatılamadığı için sağlık kontrolü atlandı."
  warn "Servisi manuel başlattıktan sonra kontrol edin: $HEALTH_URL"
fi

echo
echo "  Dizin:   $PREFIX"
echo "  Config:  $CONFIG_DIR/config.json"
echo "  Servis:  $SERVICE_PATH"
echo "  Panel:   http://127.0.0.1:$PORT"
echo
echo "Kaldırma:"
echo "  $PREFIX/uninstall.sh"
echo "  # veya: curl -fsSL https://raw.githubusercontent.com/${REPO}/main/uninstall.sh | bash"
