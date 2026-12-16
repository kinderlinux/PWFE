# Panda Web File Explorer (PWFE)

Yerel ağ odaklı, hafif web dosya gezgini. Tek binary (`pwfe`) ve tek user-level systemd servisi (`pwfe.service`) olarak çalışır.

## v1.0.0

- **Sürüm:** SemVer (`1.0.0`)
- **Kaynak:** GitHub Releases (`kinderlinux/PWFE`)
- **Tek servis:** `pwfe.service` (user systemd), ayrı updater yok
- **Güncelleme:** web panelinden tetiklenir (`/api/update/apply`, kimlik doğrulaması yok). PWFE'yi güvenilir ağda veya TLS reverse proxy arkasında çalıştırın.
- **Hedef:** Arch Linux (`linux/amd64`)

## Kurulum

Tek komut (repo klonu gerekmez):

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash
```

Betik imzalı release binary'sini indirir, SHA256 + Ed25519 doğrular, `~/.local/share/pwfe` altına kurar ve `pwfe.service` kullanıcı servisini başlatır. Kurulum yapılandırma yapmaz; varsayılan config yoksa oluşturulur.

Panel: `http://127.0.0.1:7933`

Paylaşılan klasörleri web panelinden **Ayarlar** ile ekleyin.

İsteğe bağlı (root, açılışta kullanıcı oturumu olmadan çalışsın):

```bash
sudo loginctl enable-linger "$USER"
```

## Kaldırma

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
```

Servisi durdurur, kurulum ve config dizinlerini siler.

## Güncelleme

- Web arayüzünden **Güncelle** butonu.
- Akış: release indir → SHA256 + Ed25519 doğrula → `pwfe.prev` yedekle → binary değiştir → servis restart → `/health` kontrolü.
- Hata olursa eski sürüme otomatik dönülür. 5 gün sağlıklı çalışınca yedek silinir.

Endpoint'ler: `GET /health`, `GET /api/version`, `GET /api/update/check`, `POST /api/update/apply`, `GET /api/update/status`.

Release asset'leri: `pwfe-linux-amd64`, `pwfe-linux-amd64.sha256`, `pwfe-linux-amd64.sig` (base64 Ed25519), `version.txt`.

## GitHub Secret

`PWFE_UPDATE_SIGNING_KEY_PEM` — gömülü public key ile eşleşen Ed25519 özel anahtar PEM'i. Workflow binary'yi imzalar ve `.sig` üretir. Secret yoksa release başarısız olur (imzasız release yayınlanmaz). Özel anahtar repoya konmaz.

## Dizinler

```text
~/.local/share/pwfe/
├── pwfe
├── pwfe.prev        # güncelleme yedeği (geçici)
├── uninstall.sh
└── version.txt

~/.config/pwfe/
├── config.json
└── install.env
```

## Sorun giderme

| Belirti | Kontrol |
|---|---|
| Servis açılmıyor | `systemctl --user status pwfe.service` ve `journalctl --user -u pwfe.service -n 80 --no-pager` |
| Panel açılmıyor | `curl http://127.0.0.1:7933/health` ve config portu |
| Güncelleme başlamıyor | `/api/update/status` ve `journalctl --user -u pwfe -n 80` |
| İmza hatası | Release `.sig` asset'i ve `PWFE_UPDATE_SIGNING_KEY_PEM` secret'ı |

## Lisans

MIT (`LICENSE`).
