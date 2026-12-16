# Panda Web File Explorer (PWFE)

Yerel ağ odaklı, hafif web dosya gezgini. Tek binary (`pwfe`) ve tek user-level systemd servisi (`pwfe.service`) olarak çalışır.

## v1.0.1 modeli

- **Sürümleme:** SemVer (`1.0.1`).
- **Güncelleme kaynağı:** GitHub Releases (`kinderlinux/PWFE`).
- **Tek servis:** `pwfe.service` (user systemd); ayrı updater servisi/binary yok.
- **Güncelleme yetkisizdir:** `/api/update/apply` kimlik doğrulaması gerektirmez. Servise erişebilen herkes güncellemeyi başlatabilir; bu nedenle PWFE'yi güvenilir bir ağda veya TLS reverse proxy arkasında çalıştırın.
- **Hedef platform:** Arch Linux (`linux/amd64`).

## Kurulum (tek komut)

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash
```

Klona veya Go derleyicisine gerek yoktur. `install.sh` etkileşimli olarak şunları sorar:

- hedef kullanıcı,
- binary ve config yolları,
- dinlenecek port,
- paylaşılan klasör(ler),
- root olarak çalıştırıldığında `loginctl enable-linger` (boot sonrası oturumsuz çalışma).

Ardından betik:

- imzalı release assetlerini GitHub Releases'tan indirir,
- SHA256 checksum ve Ed25519 imzasını doğrular,
- user systemd servisini kurar,
- `/health` endpoint'i ile sağlık kontrolü yapar.

Panel (varsayılan):

```text
http://127.0.0.1:7933
```

## Kaldırma

Kurulumun tam tersi, tek komut:

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
```

Binary yerel olarak kurulduysa:

```bash
./uninstall.sh
```

Betik servisi durdurur/devre dışı bırakır, binary dizinini ve config dizinini siler; root olarak çalıştırıldığında linger'ı kapatmayı sorar.

## Endpoint'ler

| Method | Path | Açıklama |
|---|---|---|
| `GET` | `/health` | Sağlık kontrolü |
| `GET` | `/api/version` | Mevcut SemVer sürümü (`{"version":"1.0.1"}`) |
| `GET` | `/api/update/check` | GitHub Releases'tan son sürümü kontrol eder |
| `POST` | `/api/update/apply` | Güncellemeyi başlatır — **kimlik doğrulaması yok** |
| `GET` | `/api/update/status` | Güncelleme durumu |

## Güncelleme akışı

Web arayüzündeki **Güncelle** butonu veya `POST /api/update/apply` çağrısı:

1. GitHub Releases'tan binary, `.sha256` ve `.sig` (Ed25519) assetlerini indirir.
2. SHA256 ve Ed25519 imzasını doğrular; doğrulama başarısızsa güncelleme reddedilir.
3. Çalışan binary'yi değiştirir, önceki sürümü `pwfe.prev` olarak saklar ve servisi yeniden başlatır.
4. Sağlık kontrolü başarısız olursa `pwfe.prev` ile otomatik rollback yapılır.
5. Yedek, 5 sağlıklı gün sonra silinir.

Release assetleri:

- `pwfe-linux-amd64` (binary)
- `pwfe-linux-amd64.sha256`
- `pwfe-linux-amd64.sig` (binary'nin ham baytları üzerinde base64 Ed25519 imza)

Doğrulama için public key binary içine gömülüdür (sabit).

## Dizin düzeni

```text
~/.local/share/pwfe/
├── pwfe
├── uninstall.sh
├── static/index.html
├── version.txt
└── pwfe.prev             # rollback için geçici yedek

~/.config/pwfe/
├── config.json
└── install.env
```

Config örneği:

```json
{
  "port": 7933,
  "directories": []
}
```

## GitHub Actions imza anahtarı

Release workflow'unun çalışması için repository secret **`PWFE_UPDATE_SIGNING_KEY_PEM`** zorunludur: gömülü public key ile eşleşen Ed25519 özel anahtarın PEM değeridir. Workflow binary'yi bu anahtarla imzalar ve base64 imzayı `.sig` asseti olarak yayınlar. Secret eksikse release imzasız kalır ve istemci güncellemeyi reddeder. Özel anahtarın değeri repoya veya dokümana asla eklenmez.

## Sorun giderme

| Sorun | Çözüm |
|---|---|
| Güncelleme başlatılamadı | `journalctl --user -u pwfe -n 80` ve `/api/update/status` kontrol edin |
| İmza/checksum hatası | Release assetlerinin eksiksiz olduğunu ve `PWFE_UPDATE_SIGNING_KEY_PEM` secret'inin mevcut olduğunu doğrulayın |
| Servis açılmıyor | `systemctl --user status pwfe.service` ve `journalctl --user -u pwfe -n 80` |
| Port açık değil | config `port` değerini ve `ss -ltnp | grep 7933` kontrol edin |
| Boot sonrası açılmadı | `sudo loginctl enable-linger "$USER"` |

---
*KinderLinux tarafından ❤️*
