# Panda Web File Explorer (PWFE)

Hafif, yerel ağ odaklı bir web dosya gezginidir. Go ile yazılır; tek binary (`pwfe`) ve tek user-level systemd servisi olarak çalışır.

## v1.0.0 modeli

- **Sürümleme:** SemVer (`1.0.0`).
- **Güncelleme kaynağı:** GitHub Releases (`kinderlinux/PWFE`).
- **Tek servis:** `pwfe.service` (user systemd). Ayrı updater servisi/binary yok.
- **Güncelleme akışı:** web UI şifre ister -> `/api/update/apply` yeni release'i indirir, SHA256 + Ed25519 imzasını doğrular, binary'yi değiştirir ve servisi restart eder. Önceki sürüm `pwfe.prev` olarak saklanır.
- **Rollback:** son 1 sürüm yedeği tutulur. Sağlık kontrolü başarısız olursa otomatik rollback denenir. Yedek 5 sağlıklı gün sonra silinebilir.
- **Hedef platform:** Arch Linux (`linux/amd64`).

## Kurulum (Arch Linux, user systemd)

```bash
git clone https://github.com/kinderlinux/PWFE.git
cd PWFE
./install.sh --user
```

Betik:

- eksik `go/git/curl` varsa root çalıştırıldığında `pacman` ile kurmayı teklif eder,
- `pwfe` binary'sini derler,
- varsayılan olarak `~/.local/share/pwfe` altına kurar,
- config/state'i `~/.config/pwfe` altına koyar (`PWFE_CONFIG`),
- `~/.config/systemd/user/pwfe.service` kurar,
- ilk kurulumda güncelleme şifresini sorar,
- `systemctl --user daemon-reload && enable --now pwfe.service` dener.

Boot sonrası kullanıcı oturumu olmadan da çalışsın istiyorsanız (root):

```bash
sudo ./install.sh --user --user-target "$USER" --linger
# veya ayrı:
sudo loginctl enable-linger "$USER"
```

> `loginctl enable-linger` programa gömülü değildir; install.sh/manuel komut ile yapılır.

Yerel kaynaktan test kurulumu (GitHub'dan klonlamaz):

```bash
./install.sh --user --source .
./uninstall.sh
```

Panel:

```text
http://127.0.0.1:7933
```

## Güncelleme

- Web arayüzünden **Güncelle** butonu ile.
- Endpoint'ler: `GET /api/version`, `GET /api/update/check`, `POST /api/update/apply`, `GET /api/update/status`, `GET /health`.
- `/api/version` SemVer string döner (`{"version":"1.0.0"}`).
- Release assetleri:
  - `pwfe-linux-amd64` (binary)
  - `pwfe-linux-amd64.sha256`
  - `pwfe-linux-amd64.sig` (binary'nin raw bytes'ı üzerinde Ed25519 imza, **base64**)

İmza doğrulaması için public key binary içine gömülüdür (sabit).

**GitHub secret:** `PWFE_UPDATE_SIGNING_KEY_PEM`, gömülü public key ile eşleşen Ed25519 özel anahtarın PEM değerini içermelidir. Workflow bu anahtarla `pwfe-linux-amd64` dosyasını imzalar ve base64 imzayı `pwfe-linux-amd64.sig` olarak yayınlar. Secret eksikse release imzasız kalır ve istemci güncellemeyi reddeder. Özel anahtar repoya asla konmaz.

## Manuel güncelleme şifresi

```bash
PWFE_CONFIG=~/.config/pwfe/config.json ~/.local/share/pwfe/pwfe --set-update-password 'yeni-sifre'
```

## Kaldırma

```bash
./uninstall.sh
# veya: ./install.sh --uninstall
```

Servisi durdurur, `~/.local/share/pwfe` ve `~/.config/pwfe` dizinlerini siler.

## Dizin düzeni

```text
~/.local/share/pwfe/
├── pwfe                 # web sunucusu (tek binary)
├── pwfe.prev             # önceki sürüm (rollback için, geçici)
├── static/index.html
├── version.txt
└── update.log

~/.config/pwfe/
├── config.json
└── update.passwd        # 0600
```

Config:

```json
{
  "port": 7933,
  "directories": []
}
```

## Güvenlik notları

- Güncelleme şifresi düz HTTP ile gönderilir; PWFE'yi güvenilir ağda çalıştırın veya TLS reverse proxy arkasına koyun.
- Paylaşılan klasörleri minimum tutun; PWFE dosya erişimi için ayrı auth katmanı içermez.
- Release imza private key'i repoya konmaz; GitHub secret `PWFE_UPDATE_SIGNING_KEY_PEM` kullanılır.

## Sorun giderme

| Sorun | Çözüm |
|---|---|
| Servis başlamıyor | `systemctl --user status pwfe.service` ve `journalctl --user -u pwfe -n 80` |
| Port açık değil | config `port` değerini ve `ss -ltnp | grep 7933` kontrol edin |
| Güncelleme şifresi yok | `PWFE_CONFIG=~/.config/pwfe/config.json ~/.local/share/pwfe/pwfe --set-update-password 'yeni'` |
| Boot sonrası açılmadı | `sudo loginctl enable-linger $USER` |

---
*KinderLinux tarafından ❤️*
