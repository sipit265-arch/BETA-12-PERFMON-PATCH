# Laporan audit dan rilis — basis MERGED Beta-0.9, diperbarui ke Beta-10

Identitas rilis dinaikkan secara berurutan: APK `com.kynos88.rog` 8.8.1 Beta-10 (versionCode 896), AIO `rog_manager_aio` versionCode 465, dan ROG engine versionCode 446.
Penanda runtime dinaikkan tanpa mengubah skema konfigurasi: AIO STAGE 38→39, FC payload 36→37, install-root/Kotlin 31→32. `fc_policy_version` tetap 2.
`fc_policy_version` tetap 2.

## Diambil dari jalur saya (Beta-0.5) dan dimasukkan ke basis GPT
- Fast Charging: backend baru (`fc/backend.sh`) tanpa penulisan `charging_enabled`, `input_suspend`, `suspend_charging`, `charge_disable`, `mmi_charging_enable`, `pd_allowed`, `constant_charge_current`, AICL/USB ICL, JEITA, cooling device. Jalur Qualcomm `restrict_chg→0`/`restrict_cur→ceiling`, fallback satu node FCC, flag `restricted_charging`/`step_charging_enabled` lewat jurnal `fc_flags.journal`, protokol yield, status APPLIED/PREEXISTING/YIELDED/FAILED/UNSUPPORTED/DISABLED/NOT_VERIFIED yang diturunkan dari jurnal + read-back, `charge on|off`, `reset_fastcharge`.
- UI: baris 1 "FastCharging" + toggle, baris 2 "RESET / ROM DEFAULT"; seluruh kata "Ultimate" dihapus dari UI, status, pesan dan nama command (`fc_charge`).
- Migrasi dari build GPT yang sudah terpasang: `ultimate.journal` dan `ultimate_fast_on` dipulihkan sekali dengan tepat (nilai ROM asli), niat ON dibawa ke `cur_on`; nilai yang sudah diubah ROM tidak ditimpa.
- QS: `density` dibuang dari config Device Faker + verb display_snapshot/status/restore.
- CPU: restore profil 3 tahap, pelepasan floor yang di-pin, sesi profil per aplikasi dipertahankan setelah restart.
- FPS/Welcome: perbaikan `FpsCore`, `FpsSession`, `WelcomeGifView`, dan overlay `FpsRecorderService` (digabung dengan perubahan GPT).

## Dari bongkar modul FastCharging WebUI Glass v1.52
- Modul lama memutus pengisian dengan metode bertingkat `ce → is → fcc → vmax`, tiap metode diverifikasi lewat arus. AIO hanya memakai `ce` (`battery_charging_enabled=0`), sehingga "cut charger" gagal di vayu (HOLD gagal 13 kali dari 75% ke 88%; "berhasil" hanya di 89%/95% ketika arus memang sudah kecil).
- Diterapkan ke AIO: metode `is` (`input_suspend=1`) sebagai cadangan **terverifikasi** setelah `ce` gagal, dengan kepemilikan sendiri di `hold.journal` (hanya Charge Limit; Fast Charging tidak pernah menulis node ini), rollback penuh bila arus tidak berhenti, dan restore ke nilai asli saat level lanjut. Tes: `tests/fc/run-hold-input-suspend-fallback-tests.sh` (21 pemeriksaan, fake sysfs dengan "PMIC" tiruan).
- Tidak diterapkan: `fcc` (menulis `constant_charge_current*`, dilarang), `vmax` (menurunkan `voltage_max`, belum disetujui), `apply_limit` massal ke banyak node (melanggar aturan keselamatan), WebUI glass (arsitektur harus UI native).
- Risiko `is` yang belum teruji di perangkat: saat input disuspend, status bisa terbaca Discharging dan `usb/present` bisa 0, sehingga koordinator dapat mengira charger dicabut dan melepas HOLD berulang. Perlu dicek di perangkat.

## Perbaikan audit Beta-10
- FPS Overlay collapsed sekarang hanya menampilkan angka FPS; label, titik status, metrik, tombol Rec, dan tombol Close disembunyikan.
- Saat disentuh, overlay expanded menampilkan metrik yang dicentang di Overlay Settings. Setiap interaksi saat expanded mengulang timer idle 3 detik; tanpa interaksi overlay kembali ke mode angka FPS saja.
- Posisi drag tetap disimpan; drag-release membuka mode expanded. Tes kontrak overlay baru: `tests/fps/overlay-state-regression.sh`.
- FPS History diaudit tanpa perubahan perilaku penyimpanan: newest-first, maksimum tujuh sesi, backup data korup sebelum overwrite, penolakan write saat backup gagal/penuh, dan aman terhadap insert bersamaan. JVM core audit: 132 PASS / 0 FAIL.
- Temuan QS Density dari run sebelumnya tidak dapat direproduksi pada source MERGED bersih: `qs-density-regression.sh` lulus 21 PASS / 0 FAIL. Tidak ada perubahan produksi pada `spoof.sh`; kegagalan sebelumnya diperlakukan sebagai anomali environment sampai dapat direproduksi.
- Themes: Text Colors editor ditambahkan ke Glass Studio/Themes dengan 40 preset warna + custom HEX `#RRGGBB`, preview, reset, dan penyimpanan persisten di `rog_ui`. Warna diterapkan pada teks MainActivity, FPS History, label/chart FPS, dan angka/label FPS Overlay; warna status PASS/FAIL/peringatan/termal tetap semantik. Regression baru: `tests/theme-text-color-regression.sh`.
- Memperbaiki rentang baris pada `retry-init-contract.sh` agar kedua jalur kegagalan FPS dihitung, bukan hanya jalur pertama.

## Dipertahankan dari GPT
- `cleanup_runtime`, guard `daemon_alive`, penghapusan `smooth_apply`/`mode_open`, `cleanup` Device Faker, retry FPS daemon, AIO template Beta-10, paket/rilis skrip, tes kontrak (hygiene, signer pin, supervisor, uninstall).

## Tidak diambil
- `ultimate_apply` GPT (menulis node terlarang) beserta tes `run-ultimate-profile-*`.
- Perubahan tampilan CPU saya (`CpuFrequencySelection`/`DeviceDashboardReader`): dikembalikan ke versi GPT karena tes GPT menetapkan bahwa `scaling_cur_freq` tetap ditampilkan; penyebabnya hanya hipotesis.
- Blok migrasi GPT "cur_on=1 → rilis sekali": semantik `cur_on` kini berarti Fast Charging ON.

## Batasan
Kotlin belum dikompilasi; APK/AIO belum dibangun; tidak ada tes perangkat. Efek `restrict_cur` pada vayu terlihat pada data pengguna (restrict_cur ROM 1.0 A → 5.9 A saat ON), tetapi throttle thermal ROM (`charge_control_limit`) tetap membatasi arus.
