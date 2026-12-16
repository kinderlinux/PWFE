#!/usr/bin/env bash
#
# PWFE - Arch Linux kurulum/kaldırma betiği (tek servis: pwfe)
#
# Kullanım:
#   ./install.sh --user                 # mevcut kullanıcı için user systemd servisi kur
#   sudo ./install.sh --user --user-target alice   # root olarak alice için kur + linger aç
#   ./install.sh --uninstall
#
set -euo pipefail

REPO_URL="https://github.com/kinderlinux/PWFE.git"
BRANCH="main"
MODE="install"      # install | uninstall
USER_MODE=0
TARGET_USER="${SUDO_USER:-${USER:-}}"
PREFIX=""
CONFIG_DIR=""
UNIT_DIR=""
DO_LINGER=0
SOURCE_DIR=""

info() { printf '\033[1;34m[PWFE]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[PWFE]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[PWFE]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
PWFE kurulum betiği (Arch Linux, user systemd)

Kullanım:
  ./install.sh --user [--prefix DIR] [--config-dir DIR]
  sudo ./install.sh --user --user-target USER   # pacman/linger için
  ./install.sh --uninstall [--user-target USER]

Seçenekler:
  --user                Kullanıcı servisi kur (önerilen/varsayılan akış)
  --user-target USER    Hedef kullanıcı (sudo ile çalıştırıldığında)
  --prefix DIR          Kurulum dizini (varsayılan: ~/.local/share/pwfe)
  --config-dir DIR      Config dizini (varsayılan: ~/.config/pwfe)
  --linger              loginctl enable-linger <user> çalıştır (root gerekir)
  --source DIR          Yerel kaynak dizini kullan (test için; klonlama yapmaz)
  --uninstall           Kaldır
  -h, --help            Yardım

Notlar:
  - Tek servis kurulur: pwfe.service (user systemd).
  - loginctl enable-linger programa gömülmez; bu betik --linger ile yapar.
  - Pacman bağımlılık kurulumu yalnızca root iken denenir.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user) USER_MODE=1; shift ;;
        --user-target) TARGET_USER="${2:-}"; [[ -n "$TARGET_USER" ]] || die "--user-target için kullanıcı adı gerekli"; shift 2 ;;
        --prefix) PREFIX="${2:-}"; shift 2 ;;
        --config-dir) CONFIG_DIR="${2:-}"; shift 2 ;;
        --linger) DO_LINGER=1; shift ;;
        --source) SOURCE_DIR="${2:-}"; [[ -n "$SOURCE_DIR" ]] || die "--source için dizin gerekli"; shift 2 ;;
        --uninstall) MODE="uninstall"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Bilinmeyen parametre: $1 (--help)" ;;
    esac
done

# Default to --user flow if install mode and no explicit mode confusion.
if [[ "$MODE" == "install" && $USER_MODE -eq 0 ]]; then
    USER_MODE=1
fi

if [[ -z "$TARGET_USER" ]]; then
    die "Hedef kullanıcı belirlenemedi. --user-target kullanın."
fi

# Resolve target user's home and paths.
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6 || true)"
[[ -n "$TARGET_HOME" ]] || die "Kullanıcı bulunamadı: $TARGET_USER"

if [[ -z "$PREFIX" ]]; then
    PREFIX="$TARGET_HOME/.local/share/pwfe"
fi
if [[ -z "$CONFIG_DIR" ]]; then
    # respect XDG_CONFIG_HOME if we are same user and it's set; otherwise default
    if [[ "${USER:-}" == "$TARGET_USER" && -n "${XDG_CONFIG_HOME:-}" ]]; then
        CONFIG_DIR="$XDG_CONFIG_HOME/pwfe"
    else
        CONFIG_DIR="$TARGET_HOME/.config/pwfe"
    fi
fi
UNIT_DIR="$TARGET_HOME/.config/systemd/user"
SERVICE_PATH="$UNIT_DIR/pwfe.service"
# Unit uses systemd %h specifier so it stays portable across users.
UNIT_PREFIX="%h/.local/share/pwfe"
UNIT_CONFIG="%h/.config/pwfe/config.json"
if [[ "$PREFIX" != "$TARGET_HOME/.local/share/pwfe" ]]; then
    UNIT_PREFIX="$PREFIX"
fi
if [[ "$CONFIG_DIR" != "$TARGET_HOME/.config/pwfe" ]]; then
    UNIT_CONFIG="$CONFIG_DIR/config.json"
fi

run_as_target() {
    if [[ "${EUID:-$(id -u)}" -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
        runuser -u "$TARGET_USER" -- "$@"
    else
        "$@"
    fi
}

run_as_target_systemctl() {
    if [[ "${EUID:-$(id -u)}" -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
        # When running as root for another user, --user bus may be unavailable.
        # Try runuser; warn if it fails.
        runuser -u "$TARGET_USER" -- systemctl --user "$@"
    else
        systemctl --user "$@"
    fi
}

uninstall_pwfe() {
    info "PWFE kaldırılıyor (kullanıcı: $TARGET_USER)..."
    run_as_target_systemctl disable --now pwfe.service 2>/dev/null || true
    rm -f "$SERVICE_PATH"
    run_as_target_systemctl daemon-reload 2>/dev/null || true
    rm -rf "$PREFIX" "$CONFIG_DIR"
    info "Kaldırıldı: $PREFIX ve $CONFIG_DIR"
}

if [[ "$MODE" == "uninstall" ]]; then
    uninstall_pwfe
    exit 0
fi

# Arch Linux kontrolü
if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "arch" && " ${ID_LIKE:-} " != *" arch "* ]]; then
        die "Bu betik Arch Linux için hazırlanmıştır."
    fi
else
    die "/etc/os-release bulunamadı. Bu betik Arch Linux için hazırlanmıştır."
fi

confirm() {
    local answer=""
    if [[ -r /dev/tty ]]; then
        read -r -p "$1 [E/h] " answer </dev/tty || true
    elif [[ -t 0 ]]; then
        read -r -p "$1 [E/h] " answer || true
    else
        return 1
    fi
    case "${answer:-e}" in
        e|E|y|Y|evet|yes) return 0 ;;
        *) return 1 ;;
    esac
}

read_password() {
    local prompt="$1" var="$2" value=""
    if [[ -r /dev/tty ]]; then
        read -r -s -p "$prompt" value </dev/tty || true
    elif [[ -t 0 ]]; then
        read -r -s -p "$prompt" value || true
    else
        die "Güncelleme şifresi için terminal gerekli."
    fi
    printf '\n' >&2
    printf -v "$var" '%s' "$value"
}

missing=()
for cmd in go git curl; do
    command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done

if [[ ${#missing[@]} -gt 0 ]]; then
    warn "Eksik araçlar: ${missing[*]}"
    if [[ ${EUID:-$(id -u)} -eq 0 ]] && command -v pacman >/dev/null 2>&1; then
        if confirm "Eksik paketler pacman ile kurulsun mu? (${missing[*]})"; then
            pacman -S --needed --noconfirm "${missing[@]}" || die "pacman başarısız oldu."
        else
            die "Kurulum iptal edildi. Elle kurun: sudo pacman -S --needed ${missing[*]}"
        fi
    else
        die "Eksik araçlar: ${missing[*]}. Root olarak çalıştırıp pacman ile kurdurun: sudo ./install.sh --user --user-target $TARGET_USER"
    fi
fi

command -v systemctl >/dev/null 2>&1 || die "systemctl bulunamadı. Bu sistem systemd kullanmıyor."

# Şifre yalnızca ilk kurulumda sorulur.
UPDATE_PASSWORD=""
NEED_PASSWORD=0
if [[ ! -f "$CONFIG_DIR/update.passwd" ]]; then
    NEED_PASSWORD=1
    read_password "Güncelleme şifresi: " UPDATE_PASSWORD
    read_password "Güncelleme şifresi (tekrar): " UPDATE_PASSWORD_CONFIRM
    [[ -n "$UPDATE_PASSWORD" ]] || die "Güncelleme şifresi boş olamaz."
    [[ "$UPDATE_PASSWORD" == "$UPDATE_PASSWORD_CONFIRM" ]] || die "Güncelleme şifreleri eşleşmiyor."
    unset UPDATE_PASSWORD_CONFIRM
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pwfe-install.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

if [[ -n "$SOURCE_DIR" ]]; then
    SRC_DIR="$(cd "$SOURCE_DIR" && pwd)" || die "Kaynak dizini bulunamadı: $SOURCE_DIR"
    info "Yerel kaynak kullanılıyor: $SRC_DIR"
else
    info "Kaynak kodu alınıyor: $REPO_URL ($BRANCH)"
    git clone --depth 1 --single-branch --branch "$BRANCH" "$REPO_URL" "$TMP_DIR/src"
    SRC_DIR="$TMP_DIR/src"
fi

[[ -f "$SRC_DIR/version.txt" ]] || die "version.txt bulunamadı."
VERSION="$(tr -d '[:space:]' < "$SRC_DIR/version.txt")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || die "Geçersiz sürüm: $VERSION"

info "PWFE v$VERSION derleniyor..."
export GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0 GO111MODULE=on
(
    cd "$SRC_DIR"
    go build -trimpath -ldflags "-s -w -X main.version=$VERSION" -o "$TMP_DIR/pwfe" .
)

[[ "$("$TMP_DIR/pwfe" --version 2>/dev/null || true)" == "$VERSION" ]] || {
    # Some builds may print differently; don't hard fail if binary exists.
    [[ -x "$TMP_DIR/pwfe" ]] || die "pwfe derlenemedi."
}

info "Dosyalar kuruluyor: $PREFIX"
mkdir -p "$PREFIX/static" "$PREFIX/.update" "$CONFIG_DIR" "$UNIT_DIR"

# Stop running user service before replacing binary.
run_as_target_systemctl stop pwfe.service 2>/dev/null || true

cp -f "$TMP_DIR/pwfe" "$PREFIX/pwfe.new"
chmod 0755 "$PREFIX/pwfe.new"
mv -f "$PREFIX/pwfe.new" "$PREFIX/pwfe"

cp -f "$SRC_DIR/static/index.html" "$PREFIX/static/index.html.new"
chmod 0644 "$PREFIX/static/index.html.new"
mv -f "$PREFIX/static/index.html.new" "$PREFIX/static/index.html"

printf '%s\n' "$VERSION" > "$PREFIX/version.txt.new"
mv -f "$PREFIX/version.txt.new" "$PREFIX/version.txt"

if [[ ! -f "$CONFIG_DIR/config.json" ]]; then
    cat > "$CONFIG_DIR/config.json" <<'JSON'
{
  "port": 7933,
  "directories": []
}
JSON
    chmod 0644 "$CONFIG_DIR/config.json"
    info "Varsayılan config oluşturuldu: $CONFIG_DIR/config.json"
fi

# Install user service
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

# Password: set with binary; env PWFE_CONFIG points to target config.
if [[ $NEED_PASSWORD -eq 1 ]]; then
    PWFE_CONFIG="$CONFIG_DIR/config.json" "$PREFIX/pwfe" --set-update-password "$UPDATE_PASSWORD" >/dev/null
    unset UPDATE_PASSWORD
    info "Güncelleme şifresi belirlendi."
else
    info "Mevcut güncelleme şifresi korunuyor."
fi

# Ensure ownership when running as root for another user.
if [[ ${EUID:-$(id -u)} -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
    chown -R "$TARGET_USER":"$TARGET_USER" "$PREFIX" "$CONFIG_DIR" "$TARGET_HOME/.config/systemd" 2>/dev/null || true
fi

# Optional linger (explicit)
if [[ $DO_LINGER -eq 1 ]]; then
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        die "--linger root gerektirir: sudo ./install.sh --user --user-target $TARGET_USER --linger"
    fi
    command -v loginctl >/dev/null 2>&1 || die "loginctl bulunamadı."
    loginctl enable-linger "$TARGET_USER"
    info "loginctl enable-linger etkin: $TARGET_USER"
fi

# Enable/start user service (best effort).
if run_as_target_systemctl daemon-reload 2>/dev/null; then
    run_as_target_systemctl enable --now pwfe.service 2>/dev/null || warn "Servis enable/start başarısız. Kullanıcı oturumunda çalıştırın: systemctl --user enable --now pwfe.service"
else
    warn "systemctl --user bus erişilemedi. Kurulum tamam, servisi hedef kullanıcı oturumunda etkinleştirin:"
    warn "  systemctl --user daemon-reload && systemctl --user enable --now pwfe.service"
    warn "Boot sonrası çalışması için (root): loginctl enable-linger $TARGET_USER"
fi

PORT="7933"
if command -v python3 >/dev/null 2>&1 && [[ -f "$CONFIG_DIR/config.json" ]]; then
    PORT="$(python3 - <<'PY' "$CONFIG_DIR/config.json" 2>/dev/null || echo 7933
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    print(int(d.get('port',7933)))
except Exception:
    print(7933)
PY
)"
fi

info "Kurulum tamamlandı."
echo
echo "  Dizin:   $PREFIX"
echo "  Config:  $CONFIG_DIR/config.json"
echo "  Servis:  $SERVICE_PATH"
echo "  Panel:   http://127.0.0.1:$PORT"
echo
echo "Servis durumu:"
echo "  systemctl --user status pwfe.service"
echo
echo "Linger (isteğe bağlı, boot sonrası kullanıcı oturumu olmadan çalışsın):"
echo "  sudo loginctl enable-linger $TARGET_USER"
