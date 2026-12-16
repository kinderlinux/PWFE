# PWFE (Panda Web File Explorer)

PWFE, yerel ağınızdaki klasörleri tarayıcıdan kolayca gezip dosya indirmenizi sağlayan hafif bir dosya paylaşım aracıdır.

## Ne işe yarar?

- Bilgisayarınızdaki seçtiğiniz klasörleri aynı ağdaki cihazlara web üzerinden açarsınız.
- Dosyaları listeleyebilir, arayabilir, önizleyebilir ve indirebilirsiniz.
- Kurulumu basittir; tarayıcıdan açıp kullanmaya başlarsınız.

## Kurulum

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/install.sh | bash
```

Kurulumdan sonra tarayıcıdan açın:

```text
http://127.0.0.1:7933
```

Paylaşmak istediğiniz klasörleri paneldeki **Ayarlar** bölümünden ekleyin.

## Kaldırma

```bash
curl -fsSL https://raw.githubusercontent.com/kinderlinux/PWFE/main/uninstall.sh | bash
```

## Güncelleme

Yeni sürüm çıktığında panelde bildirim görünür. Güncelleme butonuna bastığınızda uygulama kendini günceller.

## Not

PWFE güvenilir yerel ağlarda kullanılmak için tasarlanmıştır.

## Lisans

GNU Affero General Public License v3.0 (AGPL-3.0). Ayrıntılar için `LICENSE` dosyasına bakın.

*KinderLinux tarafından <3*
