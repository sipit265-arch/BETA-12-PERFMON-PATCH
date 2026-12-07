# ROG MANAGER 8.8.1 Beta-12

> **STATUS: SOURCE PACKAGE.** Arsip ini bukan APK siap instalasi dan bukan ZIP KernelSU siap flash.

## 1. Identitas rilis

| Item | Nilai |
|---|---|
| Produk | ROG MANAGER |
| Versi | `8.8.1 Beta-12` |
| Android package | `com.kynos88.rog` |
| Kotlin namespace | `com.kynos88.rogbattery` |
| APK versionCode | `898` |
| KernelSU module ID | `rog_manager_aio` |
| AIO versionCode | `467` |
| ROG engine versionCode | `448` |
| AIO stage version | `41` |
| Standalone payload version | `33` |
| FC payload version | `37` |
| FC policy version | `2` (dipertahankan karena skema konfigurasi tidak berubah) |
| Maintainer | Kynos88 |

APK dan AIO wajib menggunakan nama versi yang sama. Version code APK dan AIO berbeda karena merupakan identitas platform masing-masing. Jangan menyebut source ZIP sebagai FINAL, siap instalasi, atau siap flash.

## 2. Fitur produk

- Antarmuka native dengan empat bagian: **Battery, Charging, ROG, FPS**. Tidak menggunakan WebUI.
- Battery Monitor, statistik sesi, drain screen-on/screen-off, Deep sleep/Awake, suhu, dan telemetri baterai.
- Status dan telemetri charging, Fast Charging ON/OFF (toggle + RESET / ROM DEFAULT), serta Charge Limit yang independen.
- Tiga mode performa: Battery, Balance, Gaming; termasuk profil per aplikasi dan mekanisme pemulihan.
- Integrasi Device Faker dengan pembersihan uninstall yang terbatas dan fail-closed.
- FPS overlay, recording, history, telemetry, dan Quick Settings tiles.
- Welcome slideshow dan ekspor Debug Report atas permintaan pengguna.
- Toast Liquid Glass terintegrasi di aplikasi utama.
- Home banner sticky khusus tab Home; tetap berada di atas area scroll tanpa menutupi konten.
- Select Overlay App memiliki pencarian nama/package aplikasi terinstal; App Profiles dan Device Faker memakai pemilih aplikasi searchable yang sama.
- Choose Text Colour menampilkan swatch warna beserta nama dan HEX.
- Report History menjadi halaman penuh, newest-first dengan nomor urut, dan membuka isi arsip ZIP di dalam aplikasi.

Rilis ini **tidak** mengiklankan CPU/GPU tuning sebagai fitur pengguna. Jangan menambahkan klaim fitur yang belum diimplementasikan dan diuji.

## 3. Perubahan dan ketentuan Beta-12

- Implementasi UI Beta-12 berasal dari temuan uji perangkat Beta-11: sticky Home banner, pencarian aplikasi lintas Overlay/App Profiles/Device Faker, preview warna, cakupan text-theme pada dialog/halaman dinamis, dan Report History full-screen dengan ZIP browser.

- Identitas rilis dinaikkan secara monoton: APK `versionCode=898`, AIO `versionCode=467`, dan ROG engine `versionCode=448`; semuanya menggunakan nama versi `8.8.1 Beta-12`.
- Regression runtime B7 kini menunggu lease FPS kedaluwarsa diproses dan menunggu event polling fake-dumpsys setelah lease diperbarui, bukan mengandalkan jeda tetap. Kode daemon produksi tidak diubah oleh koreksi test harness ini.
- Source canonical memuat hasil regression runtime yang telah diverifikasi selama persiapan Beta-10 (baseline): `75 PASS / 0 FAIL` untuk `runtime-regression-contract.sh`. Hasil ini bukan klaim bahwa seluruh release runner atau pengujian perangkat fisik sudah lulus.

### Device Faker
- Uninstall hanya menghapus satu blok `ANYMORE_ROG` yang valid dan dibuat ROG MANAGER.
- Konten provider di luar blok, `config.toml.anymore.bak`, dan direktori `/data/adb/device_faker` harus tetap utuh.
- File tanpa marker, konfigurasi kosong, dan konfigurasi provider-only merupakan no-op yang aman serta idempotent.
- Marker hilang pasangan, duplikat, terbalik, atau malformed ditolak tanpa mengubah file asli.
- Cleanup dilakukan setelah daemon ROG berhenti dan pemulihan FC/runtime berhasil.

### Fast Charging dan keselamatan charging
- Fast Charging adalah satu toggle ON/OFF otomatis tanpa preset arus. ON mengangkat batas arus sisi driver (`restrict_chg`→0, `restrict_cur`→batas tertinggi yang diekspos ROM; satu node FCC sebagai fallback) dan memastikan `restricted_charging`/`step_charging_enabled` sesuai. Semua node dicatat dalam ownership journal, dibaca ulang, dan hanya dipulihkan ke nilai ROM yang tercatat. OFF dan RESET / ROM DEFAULT mengembalikan kendali ke ROM; status UI diturunkan dari journal dan read-back nyata (APPLIED, PREEXISTING, YIELDED, FAILED, UNSUPPORTED, DISABLED, NOT_VERIFIED).
- Charge Limit tetap independen dari Fast Charging.
- Fast Charging tidak pernah menulis `charging_enabled`, `input_suspend` (milik Charge Limit), `constant_charge_current`, AICL/USB ICL, JEITA, cooling device, atau batas thermal. Throttle thermal ROM (mis. `charge_control_limit`) tetap berlaku dan dapat membatasi arus; UI melaporkannya jujur sebagai YIELDED/NOT_VERIFIED, bukan "verified".
- Proteksi OEM thermal/JEITA dan thermal HAL harus tetap aktif. Jangan menulis `constant_charge_current`, USB ICL/AICL, thermal cooling state, atau memperlebar permission sysfs pada perangkat vayu.

### FPS, Toast Helper, dan Welcome
- Kegagalan startup/konfigurasi FPS harus melepas consumer lease dan mereset initialization gate agar pengguna dapat mencoba lagi.
- FPS Overlay (dipertahankan dari Beta-10): mode collapsed menampilkan angka FPS saja; setelah interaksi overlay kembali expanded, menampilkan metrik yang dicentang di Overlay Settings, lalu otomatis collapsed setelah 3 detik tanpa interaksi. Drag tetap menyimpan posisi.
- FPS History tetap memakai penyimpanan newest-first, batas tujuh sesi, dan perlindungan data korup; suite audit FPS History dijalankan sebagai gerbang rilis.
- Instalasi Toast Helper mempertahankan salinan data-app/update yang sudah ada. AIO menyediakan upaya relabel SELinux yang dibatasi; hasil PackageManager scan dan AVC tetap perlu diuji pada perangkat.
- Welcome slideshow menggunakan media dan artwork yang disertakan dengan mode FIT_CENTER.
- QS theme regression memiliki pemeriksaan source-level, tetapi ukuran tile SystemUI setelah pergantian tema tetap membutuhkan verifikasi langsung pada perangkat.

## 4. Struktur source aktif

| Path | Fungsi |
|---|---|
| `app/` | Source Android, resource, manifest, dan aset runtime |
| `app/src/main/assets/payload/` | Payload ROG dan FC canonical yang ditanam ke APK |
| `aio-beta12-template/` | Template aktif untuk skrip, metadata, recovery, dan staging AIO |
| `scripts/package-aio-beta12.sh` | Membuat AIO dari template dan payload source Beta-12 |
| `scripts/release-beta12-termux.sh` | Runner regresi, build APK, pairing, dan packaging rilis |
| `tests/` | Pengujian static, host, mock, dan regression |
| `fake/` | Fixture mock sysfs/runtime untuk pengujian; bukan payload produksi |
| `app/src/main/java/com/kynos88/rogbattery/ToastReceiver.java` | Renderer Toast Liquid Glass yang terintegrasi di APK utama |

Direktori `fake/` sengaja dipertahankan karena dipakai oleh pengujian. Jangan menghapusnya sebagai kode usang. Placeholder konfigurasi kosong di payload juga dapat disengaja karena runtime akan membuat atau mengisinya.

## 5. Build APK di Android / Termux

Persyaratan: JDK 17+, Gradle yang kompatibel, Android SDK platform 36, serta `apkanalyzer`, `apksigner`, `zip`, dan `unzip`. Pada Termux: 

```sh
export ANDROID_HOME="$HOME/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
bash build-termux.sh
```

APK keluaran: `app/build/outputs/apk/debug/app-debug.apk`. Sebelum distribusi, verifikasi package, versionName, versionCode, signature, dan checksum payload APK terhadap source.

## 6. Packaging AIO dan kesinambungan signature

Packager aktif adalah `scripts/package-aio-beta12.sh` dan template-nya `aio-beta12-template/`. Packager menerima APK hasil build dari source ini dan path ZIP keluaran. Isi AIO dibangun dari template Beta-12 dan `app/src/main/assets/payload/`; direktori payload diganti seluruhnya agar file usang tidak tertinggal. Zygisk engine disalin dari source saat ini ke dua lokasi modul yang dibutuhkan. Packager memverifikasi FC integrity manifest, signature APK, metadata versi, dan byte pairing seluruh payload APK/source.

Packager **tidak** mengekstrak atau mewarisi file runtime dari AIO versi lama. Source Beta-12 adalah satu-satunya sumber isi kode dan payload runtime.

Release runner tidak membutuhkan ZIP AIO versi lama. Untuk menjalankannya di Termux gunakan `bash scripts/release-beta12-termux.sh /sdcard/Download`. Output ditampilkan langsung dan disimpan sebagai log bertimestamp di `$HOME/ROG-RELEASE-LOGS/`; runner menyalin log lengkap ke clipboard melalui Termux:API dan mempertahankan exit code proses build/test yang sebenarnya. Jika regression gagal, proses berhenti. APK dan AIO dibuat di direktori staging tersembunyi dan baru dipublikasikan ke Download setelah keduanya lolos pemeriksaan, sehingga kegagalan packaging tidak meninggalkan APK baru yang tampak sebagai pasangan rilis lengkap. Kontrak perilaku runner diuji oleh `tests/release-runner-termux-contract.sh`.

Runner memverifikasi sertifikat APK hasil build terhadap fingerprint SHA-256 yang dipatok: `088927c763447ebbbefd7b86690db0a74850cfa1f24a43e22d1dd3a3e2b2f67b`. Fingerprint ini berasal dari APK referensi yang telah diverifikasi: `C=US, O=Android, CN=Android Debug`, RSA 2048-bit, APK Signature Scheme v2. Ini adalah sertifikat Android Debug untuk kesinambungan build debug pada lingkungan dengan keystore yang sama, bukan signing key produksi. Jika keystore berubah, hentikan rilis dan lakukan verifikasi/pembaruan fingerprint secara eksplisit; jangan menonaktifkan pemeriksaan.

## 7. Pengujian dan status validasi

Hasil pengujian harus dibedakan menjadi **PASS**, **FAIL**, **BLOCKED**, dan **DEVICE TEST REQUIRED**. PASS mock/static bukan PASS perangkat fisik.

### Cakupan pengujian Device Faker yang tercatat
- Registrasi/spoof integration: 42 PASS, 0 FAIL.
- Uninstall cleanup: 11 PASS, 0 FAIL.
- AIO uninstall static contract: 9 PASS, 0 FAIL.
- Cakupan termasuk pelestarian konten provider sebelum/sesudah blok, backup identik, direktori provider, idempotensi, no-op konfigurasi kosong/provider-only, serta penolakan marker malformed tanpa mutasi.

### Gerbang rilis yang wajib diverifikasi
- Seluruh suite regresi dari source bersih, termasuk audit baterai/CPU/UI dan kontrak pin sertifikat.
- Build Gradle APK dari source bersih.
- APK/source byte pairing dan verifikasi signature.
- Packaging AIO, integritas ZIP, metadata, dan kesamaan payload.
- Instalasi/update pada perangkat.
- Uji fisik FC ON/OFF, Charge Limit/HOLD, restore, reboot, uninstall, dan rollback.
- Uji ukuran QS tile setelah pergantian tema berulang, termasuk ikon/label dan konsistensi empat bagian aplikasi.

Gerbang tersebut tidak boleh dianggap selesai hanya berdasarkan laporan fokus Device Faker. Runner rilis wajib berhenti saat ada tes gagal; jangan menyatakan rilis berhasil jika ada kegagalan yang diabaikan.

## 8. Logging dan Debug Report

Log runtime dipisahkan agar output service tidak tercampur dengan event backend:

| Lokasi log | Kegunaan |
|---|---|
| `/data/adb/rogbattery/logs/aio-service.log` | Staging AIO, instalasi/verifikasi APK, startup, dan keputusan konflik |
| `/data/adb/rogbattery/logs/fc-service.log` | stdout/stderr FC service |
| `/data/adb/rogbattery/logs/rog-service.log` | stdout/stderr ROG service |
| `/data/adb/rogbattery/logs/bootstrap.log` | Keputusan guard modul lama pada standalone boot hook |
| `/data/adb/rogbattery/fc/daemon.log` | Siklus hidup daemon FC, startup, coordinator, dan retry |
| `/data/adb/rogbattery/fc/fastcharge.log` | Aksi backend FC, verifikasi HOLD, restore, dan error |

Log dibatasi dan dirotasi. Debug Report harus menyertakan log yang tersedia, menandai bagian yang hilang/tidak terbaca, dan melaporkan status pengumpulan dengan benar. Report hanya diekspor atas permintaan pengguna; tidak ada upload otomatis.

## 9. Ketentuan keselamatan root dan charging

- Jangan menonaktifkan OEM thermal/JEITA atau vendor thermal HAL.
- Jangan menulis USB ICL/AICL atau `constant_charge_current` pada target vayu.
- Jangan memaksa nilai arus charging, cooling state, permission sysfs, atau kebijakan SELinux.
- FC wajib menggunakan ownership journal, readback, recovery terbatas, dan restore hanya nilai yang masih dimiliki ROG.
- Jika restore gagal, pertahankan APK, HOLD, journal, dan recovery marker. Jangan melakukan cleanup destruktif saat restore belum selesai.
- Jangan menghapus `/data/adb/rogbattery` secara manual saat pengujian rollback/recovery.
- Cleanup Device Faker wajib mempertahankan konfigurasi dan backup milik provider.
- Jangan reboot, flash, install, atau menghapus modul tanpa persetujuan eksplisit pengguna.

## 10. Kebersihan source dan aturan pemeliharaan

Source package ini hanya memuat implementasi Beta-12, satu release runner, satu packager AIO, template modul aktif, dokumentasi utama, aset fitur, dan tes regresi yang melindungi perilaku produk. Arsip patch historis, changelog/laporan yang telah digantikan, packager dan runner usang, skrip patch sekali pakai, proyek companion terpisah, serta cache build dikeluarkan. Nama fixture migrasi dibuat generik. Pemeriksaan kompatibilitas marker AIO lama dan preference key persisten `welcome_shown_881_beta05` tetap dipertahankan karena melindungi data dan pengalaman pengguna saat upgrade; keduanya bukan implementasi fitur versi lama. Tes migrasi dan marker lama tetap diperlukan untuk memastikan upgrade aman.

Setiap perubahan fitur, payload, identitas versi, kebutuhan build, hasil tes, atau safety contract wajib memperbarui README ini. README adalah dokumentasi utama dan harus selalu cocok dengan metadata source serta hasil validasi aktual.


### Identitas template AIO

AIO memasang APK `com.kynos88.rog` dan mengelola payload ROG/FC sebagai satu pemilik daemon. FC OFF tetap menjadi default. Setiap perubahan node yang dimiliki ROG harus dicatat dalam ownership journal. Saat uninstall, pemulihan harus berhasil sebelum APK atau marker kepemilikan dibersihkan; jika gagal, recovery hook dipertahankan dan penghapusan APK ditunda. Migrasi dari package lama `com.kynos88.rogbattery` hanya dilakukan setelah APK baru terpasang dan diverifikasi, PackageManager siap, dan proses package lama tidak lagi aktif. Dokumentasi `README-ID.txt` dan `PAYLOAD-DECISION.md` di template merupakan dokumentasi modul AIO yang ikut dipaketkan, bukan arsip pengembangan lama.

### Theme text colors

Themes memiliki editor Text Colors dengan 40 preset bernama dan opsi HEX custom opaque (`#RRGGBB`). Pilihan disimpan di preferensi `rog_ui` dan diterapkan ke teks layar utama ROGMANAGER, FPS History, label/angka FPS Overlay, serta label grafik FPS. Reset mengembalikan warna bawaan tema. Warna semantik PASS/FAIL/peringatan dan suhu tetap dipertahankan agar status tetap mudah dibaca.

## Toast Liquid Glass terintegrasi (Beta-12)

Toast renderer Liquid Glass RED kini menjadi komponen internal aplikasi utama `com.kynos88.rog` melalui `ToastReceiver`. AIO tidak lagi mengemas atau memasang `ROGToastHelper.apk`, tidak membuat systemless `/system/app/ROGToastHelper`, dan tidak menjalankan `toast_install.sh`. Skrip game mengirim broadcast eksplisit ke receiver aplikasi utama dengan kontrak extras `message`, `template`, `pkg`, dan `mode` yang dipertahankan. Izin overlay menggunakan permission aplikasi utama.
