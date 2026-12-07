# Beta-12 payload and recovery contract

- APK: `com.kynos88.rog`, versionCode `898`, versionName `8.8.1 Beta-12`.
- AIO: `rog_manager_aio`, versionCode `467`.
- ROG engine: versionCode `448`.
- AIO stage marker: `STAGE_VERSION=41`.
- Standalone installer payload: `VERSION=33`; Kotlin marker `PAYLOAD_VERSION="33"`.
- FC payload: `FC_PAYLOAD_VERSION=37`; `fc_policy_version=2` remains unchanged because the configuration schema did not change.

The AIO must include the exact APK built from this source tree. The source archive is not a flashable module.

The recovery hook is installed at `/data/adb/service.d/rogmanager-fc-recovery.sh` only when FC restoration fails. It retries in a bounded, lock-protected manner, keeps HOLD/journals/ownership markers while unresolved, and defers APK removal until restoration and PackageManager confirmation succeed.
