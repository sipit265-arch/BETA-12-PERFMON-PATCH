ROG MANAGER AIO — 8.8.1 Beta-12

- Module ID: rog_manager_aio
- Module versionCode: 467
- APK package: com.kynos88.rog, versionCode 898, versionName 8.8.1 Beta-12
- ROG engine versionCode: 448
- STAGE_VERSION: 41
- FC_PAYLOAD_VERSION: 37

AIO mengelola payload ROG dan FC sebagai satu pemilik daemon. FC OFF tetap default; semua node yang diubah dicatat dalam ownership journal. Saat uninstall, restore wajib selesai sebelum APK atau marker kepemilikan dibersihkan. Jika gagal, persistent recovery hook dipasang dan uninstall APK ditunda.

APK baru dipasang dan diverifikasi terlebih dahulu. Package lama com.kynos88.rogbattery tidak akan dihapus jika APK baru hilang, PackageManager belum siap, instalasi gagal, verifikasi gagal, atau proses package lama masih aktif.

Paket AIO hasil packaging harus dibangun dari source dan APK Beta-12 yang cocok. Source ZIP ini sendiri bukan modul flashable.
