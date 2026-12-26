# VidKap

Chrome'da açtığın videoları istediğin kalitede MP4 olarak indiren Mac uygulaması. Videonun üzerine gelince
**İndir** düğmesi çıkar, kaliteyi seçersin, gerisini uygulama halleder.

> VidKap is a macOS app and Chrome extension that saves the video you are watching as MP4 in the quality you pick.
> The interface is in Turkish. It is a front end for [yt-dlp](https://github.com/yt-dlp/yt-dlp) and
> [FFmpeg](https://ffmpeg.org), which you install yourself.

Bir videonun üzerine gelince sağ üst köşesinde **İndir** düğmesi çıkar:

<img src="docs/indir-dugmesi.png" width="520" alt="Videonun sağ üst köşesindeki İndir düğmesi">

Bağlantıyı doğrudan uygulamaya da yapıştırabilirsin:

![VidKap penceresinde kalite listesi](docs/vidkap.png)

## Kurulum

Yalnızca Mac'te çalışır (macOS 14 veya üstü), Windows sürümü yok. Chrome ve [Homebrew](https://brew.sh) ile
kurulan şu araçlar gerekir:

```bash
brew install yt-dlp ffmpeg deno
```

### 1. Uygulamayı kur

**Hazır paket:** [Releases](../../releases/latest) sayfasından `VidKap.zip` dosyasını indir, aç ve VidKap'ı açmadan
önce **Applications** klasörüne taşı.

Paket Apple tarafından onaylanmış (notarized) değil, bu yüzden macOS ilk açılışta engeller. Kaynak koda bakıp
güveniyorsan **System Settings → Privacy & Security** sayfasının altındaki **Open Anyway** düğmesiyle açabilirsin.

**Kaynaktan:** Xcode kuruluysa bu klasörde şunu çalıştır, uyarı çıkmaz:

```bash
make install
```

### 2. Eklentiyi Chrome'a ekle

Adımlar uygulamanın penceresinde de yazar:

1. `chrome://extensions` sayfasını aç, sağ üstten **Developer mode**'u aç.
2. VidKap'ta **Klasörü göster**'e bas, çıkan klasörü o sayfanın üzerine sürükle. Sürükleme olmazsa **Load unpacked**
   düğmesine bas ve klasörü açılan pencereye sürükle.
3. Penceredeki adımlar kaybolup "Henüz indirme yok" yazınca hazırsın. Açık sekmeleri yenilemen gerekmez.

macOS ilk indirmede bildirimler için, bazen İndirilenler klasörü için de izin ister.

## Kullanım

- **Videonun üzerindeki düğme:** İndir'e bas, kaliteyi seç. Paneli kapatsan da indirme sürer, düğmede yüzdesini görürsün.
- **Araç çubuğundaki simge:** Düğmenin çıkmadığı yerlerde aynı listeyi verir.
- **Bağlantı yapıştırma:** Uygulamadaki kutuya video adresini yapıştır. Başka tarayıcı kullanıyorsan yol budur.
- **Giriş isteyen siteler:** Panelde **Oturumumla dene** çıkar. O sitenin çerezleri uygulamaya yalnızca sen basınca
  verilir. Vazgeçmek için araç çubuğundaki simgeden kutunun işaretini kaldır.

Uygulama kapalıysa eklenti onu kendisi açar. Uygulamadan çıkarsan süren indirmeler duraklar, listede devam
düğmesine basınca kaldığı yerden sürer.

## Bilmen gerekenler

- **1440p ve 4K:** YouTube bunları QuickTime'ın açamadığı biçimlerde verir. Bu yüzden indikten sonra dönüştürülürler,
  listede de "dönüştürülür" yazar. VLC kullanıyorsan bunu Ayarlar'dan kapatabilirsin.
- **İndirilemeyenler:** Netflix gibi kopya korumalı (DRM) videolar ve süren canlı yayınlar.
- **Bir site çalışmayı bırakırsa:** Siteler sık değişir. Önce Ayarlar'dan yt-dlp'yi güncelle.
- **Uygulamayı güncelledikten sonra:** `chrome://extensions` sayfasında VidKap'ın yenile (⟳) düğmesine bas.

## Kaldırma

Eklentiyi `chrome://extensions` sayfasından kaldır, sonra şunları sil:

- `/Applications/VidKap.app`
- `~/Library/Application Support/VidKap`
- `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.vidkap.host.json`
  (Brave, Edge, Arc ve Vivaldi kuruluysa onların klasöründe de aynı dosya vardır)

## Geliştirme

| Yer | Ne var |
| --- | --- |
| `Sources/VidKapCore` | Video bulma, kalite seçimi, indirme, MP4'e çevirme, tarayıcıyla konuşma |
| `Sources/VidKap` | Pencere, liste, ayarlar (SwiftUI) |
| `Sources/VidKapHost` | Chrome ile uygulama arasındaki küçük yardımcı |
| `extension` | Chrome eklentisi |
| `e2e` | Yerel deneme sitesi ve gerçek Chrome'u süren testler |

```bash
make test
```

```bash
make test-tools
```

```bash
make test-browser
```

`test` ağ istemez. `test-tools` yerel bir siteden yt-dlp ve ffmpeg ile gerçekten indirir. `test-browser` ayrı bir
profille kendi Chrome'unu açar. Hiçbiri senin Chrome'una, ayarlarına ya da İndirilenler klasörüne dokunmaz.

`make package` paylaşılacak `dist/VidKap.zip` dosyasını hazırlar (Apple Silicon ve Intel).

## Yasal

VidKap'ı kendi videoların, açık lisanslı içerikler ve hak sahibinin izin verdiği videolar için kullan. Başkasının
eserini izinsiz indirmek telif hakkını, YouTube gibi sitelerden indirmek de o sitenin kullanım koşullarını ihlal
edebilir. Sorumluluk kullanana aittir. VidKap kopya korumasını (DRM) aşmaz. Adı geçen sitelerle ve şirketlerle bir
bağlantısı yoktur.

Kod [MIT](LICENSE) lisanslıdır. yt-dlp, FFmpeg ve Deno pakete dahil değildir, kendi lisansları geçerlidir.
Düğmeyi gösteren karedeki videonun hakları sahibine aittir, yalnızca örnek olarak kullanıldı.
Uygulama penceresindeki film: *Big Buck Bunny*, © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
