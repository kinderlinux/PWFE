#!/usr/bin/env bash
#
# PWFE kurulum betiği (tek betik, repo klonu gerekmez)
# Kurulum yapar; yapılandırma yapmaz. Ayarlar web panelinden yapılır.
#
# Kurulum:
#   curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash
#
set -euo pipefail

REPO="kinderlinux/PWFE"
RELEASE_BASE="https://github.com/${REPO}/releases/latest/download"
TARGET_USER="${SUDO_USER:-${USER:-}}"
PREFIX=""
CONFIG_DIR=""
UNIT_DIR=""
DO_LINGER=0

info() { printf '\033[1;34m[PWFE]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[PWFE]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[PWFE]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
PWFE kurulum betiği

Kullanım:
  curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash

Seçenekler (isteğe bağlı):
  --user-target USER    Hedef kullanıcı (varsayılan: SUDO_USER veya mevcut kullanıcı)
  --prefix DIR          Kurulum dizini (varsayılan: ~/.local/share/pwfe)
  --config-dir DIR      Config dizini (varsayılan: ~/.config/pwfe)
  --unit-dir DIR        systemd user unit dizini (varsayılan: ~/.config/systemd/user)
  --linger              loginctl enable-linger <user> (yalnızca root)
  -h, --help            Yardım

Kaldırma:
  curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --user) shift ;;
    --user-target) TARGET_USER="${2:-}"; [[ -n "$TARGET_USER" ]] || die "--user-target için kullanıcı adı gerekli"; shift 2 ;;
    --prefix) PREFIX="${2:-}"; [[ -n "$PREFIX" ]] || die "--prefix için dizin gerekli"; shift 2 ;;
    --config-dir) CONFIG_DIR="${2:-}"; [[ -n "$CONFIG_DIR" ]] || die "--config-dir için dizin gerekli"; shift 2 ;;
    --unit-dir) UNIT_DIR="${2:-}"; [[ -n "$UNIT_DIR" ]] || die "--unit-dir için dizin gerekli"; shift 2 ;;
    --linger) DO_LINGER=1; shift ;;
    --yes|-y) shift ;; # uyumluluk
    -h|--help) usage; exit 0 ;;
    *) die "Bilinmeyen parametre: $1 (--help)" ;;
  esac
done

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "Gerekli komut bulunamadı: $1"; }
need_cmd curl
need_cmd openssl
need_cmd sha256sum
need_cmd base64
command -v systemctl >/dev/null 2>&1 || die "systemctl bulunamadı."

[[ -n "$TARGET_USER" ]] || TARGET_USER="${USER:-}"
[[ -n "$TARGET_USER" ]] || die "Hedef kullanıcı belirlenemedi (--user-target)."
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
[[ -n "$TARGET_HOME" ]] || die "Kullanıcı bulunamadı: $TARGET_USER"

DEFAULT_PREFIX="$TARGET_HOME/.local/share/pwfe"
DEFAULT_CONFIG="$TARGET_HOME/.config/pwfe"
PREFIX="${PREFIX:-$DEFAULT_PREFIX}"
CONFIG_DIR="${CONFIG_DIR:-$DEFAULT_CONFIG}"
UNIT_DIR="${UNIT_DIR:-$TARGET_HOME/.config/systemd/user}"
SERVICE_PATH="$UNIT_DIR/pwfe.service"
PORT="7933"

if [[ -f "$CONFIG_DIR/config.json" ]]; then
  # mevcut config'ten portu oku (yapılandırmaya dokunma)
  EXISTING_PORT="$(grep -oE '"port"[[:space:]]*:[[:space:]]*[0-9]+' "$CONFIG_DIR/config.json" 2>/dev/null | grep -oE '[0-9]+' | head -n1 || true)"
  if [[ -n "${EXISTING_PORT:-}" ]]; then PORT="$EXISTING_PORT"; fi
fi

if [[ $DO_LINGER -eq 1 && ${EUID:-$(id -u)} -ne 0 ]]; then
  die "--linger root gerektirir: sudo ./install.sh --user-target $TARGET_USER --linger"
fi

# Linger sorusu: sadece root/sudo çalıştırmada sorulur; varsayılan hayır; otomatik yes yok.
if [[ $DO_LINGER -eq 0 && ${EUID:-$(id -u)} -eq 0 ]]; then
  echo
  info "Ek ayar (isteğe bağlı): loginctl enable-linger"
  echo "  Ne yapar: Bu kullanıcı için systemd user servislerinin oturum açılmadan"
  echo "            (bilgisayar açıldıktan sonra, giriş yapmasan bile) çalışmasına izin verir."
  echo "  Ne yapmaz: Programı veya sistemi değiştirmez; sadece kullanıcı servisi oturum"
  echo "             açılışı olmadan da başlayabilir."
  echo "  Varsayılan: hayır"
  ans=""
  if [[ -r /dev/tty ]]; then
    printf "  loginctl enable-linger %s uygulansın mı? [e/H]: " "$TARGET_USER"
    read -r ans </dev/tty || true
  elif [[ -t 0 ]]; then
    printf "  loginctl enable-linger %s uygulansın mı? [e/H]: " "$TARGET_USER"
    read -r ans || true
  else
    info "Etkileşimli yanıt alınamadı; linger uygulanmadı (varsayılan: hayır)."
    ans=""
  fi
  case "${ans:-}" in
    e|E|y|Y|evet|EVET|yes|YES) DO_LINGER=1 ;;
    *) DO_LINGER=0 ;;
  esac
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
    runuser -u "$TARGET_USER" -- systemctl --user "$@"
  else
    systemctl --user "$@"
  fi
}

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pwfe-install.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

info "PWFE kuruluyor (kullanıcı: $TARGET_USER)"
info "Sürüm bilgisi alınıyor..."
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/version.txt" "$RELEASE_BASE/version.txt"
VERSION="$(tr -d '[:space:]' < "$TMP_DIR/version.txt")"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?$ ]] || die "Geçersiz sürüm dosyası: $VERSION"
info "Son sürüm: v$VERSION"

info "Binary indiriliyor..."
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64" "$RELEASE_BASE/pwfe-linux-amd64"
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64.sha256" "$RELEASE_BASE/pwfe-linux-amd64.sha256"
curl -fL --retry 3 --retry-delay 1 -o "$TMP_DIR/pwfe-linux-amd64.sig" "$RELEASE_BASE/pwfe-linux-amd64.sig"

info "SHA256 doğrulanıyor..."
EXPECTED_SHA="$(awk '{print $1}' "$TMP_DIR/pwfe-linux-amd64.sha256" | head -n1)"
[[ "$EXPECTED_SHA" =~ ^[a-fA-F0-9]{64}$ ]] || die "Geçersiz SHA256 dosyası."
printf '%s  %s\n' "$EXPECTED_SHA" "$TMP_DIR/pwfe-linux-amd64" > "$TMP_DIR/pwfe-linux-amd64.sha256.check"
sha256sum -c "$TMP_DIR/pwfe-linux-amd64.sha256.check" >/dev/null 2>&1 || die "SHA256 doğrulaması başarısız!"
info "SHA256 doğrulandı."

info "İmza doğrulanıyor (Ed25519)..."
cat > "$TMP_DIR/pwfe-release.pub.pem" <<'PUB'
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAs2IHVbpwkAW4QTAAI6BHeImQzLh1X7gH+aj/LuvqhyE=
-----END PUBLIC KEY-----
PUB
base64 -d "$TMP_DIR/pwfe-linux-amd64.sig" > "$TMP_DIR/pwfe-linux-amd64.sig.bin" 2>/dev/null || \
  base64 --decode "$TMP_DIR/pwfe-linux-amd64.sig" > "$TMP_DIR/pwfe-linux-amd64.sig.bin" 2>/dev/null || \
  die "İmza dosyası base64 decode edilemedi."
SIG_SIZE="$(wc -c < "$TMP_DIR/pwfe-linux-amd64.sig.bin" | tr -d ' ')"
[[ "$SIG_SIZE" == "64" ]] || die "Geçersiz imza boyutu: $SIG_SIZE (64 bekleniyordu)."
openssl pkeyutl -verify -rawin \
  -in "$TMP_DIR/pwfe-linux-amd64" \
  -sigfile "$TMP_DIR/pwfe-linux-amd64.sig.bin" \
  -inkey "$TMP_DIR/pwfe-release.pub.pem" -pubin >/dev/null 2>&1 || die "İmza doğrulaması BAŞARISIZ!"
info "İmza doğrulandı."

mkdir -p "$PREFIX/static" "$PREFIX/.update" "$CONFIG_DIR" "$UNIT_DIR"

run_as_target_systemctl stop pwfe.service >/dev/null 2>&1 || true

info "Dosyalar kuruluyor: $PREFIX"
cp -f "$TMP_DIR/pwfe-linux-amd64" "$PREFIX/pwfe.new"
chmod 0755 "$PREFIX/pwfe.new"
mv -f "$PREFIX/pwfe.new" "$PREFIX/pwfe"
printf '%s\n' "$VERSION" > "$PREFIX/version.txt"

# Varsayılan config yalnızca yoksa oluşturulur (kurulum yapılandırma yapmaz)
if [[ ! -f "$CONFIG_DIR/config.json" ]]; then
  cat > "$CONFIG_DIR/config.json" <<JSON
{
  "port": 7933,
  "directories": []
}
JSON
  chmod 0644 "$CONFIG_DIR/config.json"
  info "Varsayılan config oluşturuldu: $CONFIG_DIR/config.json"
else
  info "Mevcut config korundu: $CONFIG_DIR/config.json"
fi

cat > "$SERVICE_PATH" <<UNIT
[Unit]
Description=Panda Web File Explorer (PWFE)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=$PREFIX
ExecStart=$PREFIX/pwfe
Restart=always
RestartSec=3
Environment=PWFE_CONFIG=$CONFIG_DIR/config.json

[Install]
WantedBy=default.target
UNIT

if [[ ${EUID:-$(id -u)} -eq 0 && "${USER:-root}" != "$TARGET_USER" ]]; then
  chown -R "$TARGET_USER":"$(id -gn "$TARGET_USER")" "$PREFIX" "$CONFIG_DIR" "$UNIT_DIR" 2>/dev/null || true
fi

# uninstall.sh kopyasını kur (yerel kaldırma için)
cat > "$PREFIX/uninstall.sh" <<'UNINSTALL'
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

UNINSTALL
chmod 0755 "$PREFIX/uninstall.sh"

# install.env (kaldırma betiği için)
cat > "$CONFIG_DIR/install.env" <<ENV
TARGET_USER=$TARGET_USER
PREFIX=$PREFIX
CONFIG_DIR=$CONFIG_DIR
UNIT_PATH=$SERVICE_PATH
PORT=$PORT
LINGER=$DO_LINGER
VERSION=$VERSION
ENV
chmod 0644 "$CONFIG_DIR/install.env"

if [[ $DO_LINGER -eq 1 ]]; then
  if command -v loginctl >/dev/null 2>&1; then
    loginctl enable-linger "$TARGET_USER" || warn "loginctl enable-linger başarısız."
    info "Linger etkin: $TARGET_USER"
  else
    warn "loginctl bulunamadı; linger atlandı."
  fi
fi

info "Servis etkinleştiriliyor..."
run_as_target_systemctl daemon-reload >/dev/null 2>&1 || warn "daemon-reload atlandı (kullanıcı oturumu gerekebilir)."
if run_as_target_systemctl enable --now pwfe.service >/dev/null 2>&1; then
  info "Servis başlatıldı: pwfe.service"
else
  warn "Servis otomatik başlatılamadı. Manuel çalıştırın:"
  warn "  systemctl --user daemon-reload && systemctl --user enable --now pwfe.service"
fi

# sağlık kontrolü
HEALTH_OK=0
for _i in 1 2 3 4 5 6 7 8 9 10; do
  if curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
    HEALTH_OK=1
    break
  fi
  sleep 1
done

echo
info "Kurulum tamamlandı."
echo "  Panel  : http://127.0.0.1:${PORT}"
echo "  Dizin  : $PREFIX"
echo "  Config : $CONFIG_DIR/config.json"
echo "  Servis : $SERVICE_PATH"
echo
if [[ $HEALTH_OK -eq 1 ]]; then
  info "Sağlık kontrolü OK."
else
  warn "Servis henüz yanıt vermedi. Kontrol:"
  echo "  systemctl --user status pwfe.service"
  echo "  journalctl --user -u pwfe.service -n 80 --no-pager"
fi
