# Beta-12 FKM / PerfMon source patch

## Implemented

- Added `CpuFrequencyStatsReader` for policy-based CPU `time_in_state` residency, cluster frequency duration and percentage, optional rarely-used entries, deep-sleep display, and guarded reset through kernel `stats/reset` nodes when exposed.
- CPU topology discovery now uses `/sys/devices/system/cpu/present` and cpufreq policy membership rather than fixed CPU index ranges.
- Added independent `PerfMonService` with draggable overlay, persisted position, horizontal/vertical orientation, interval, opacity, width/height, and component visibility.
- PerfMon displays CPU frequency/load, GPU frequency/load when available, RAM usage, FPS/frame time, and available temperature metrics. Unavailable sensors are shown as N/A.
- Added an independent `perfmon` telemetry lease to `TelemetryIpc` and the FPS daemon. PerfMon does not take over the FPS target or release the FPS Record lease.
- FPS Record retains its own start/stop/history recording path and compact FPS/REC bubble. The old HUD metrics view was removed from the FPS Recorder bubble; HUD metrics now render in PerfMon.
- Added PerfMon foreground-service registration and placed its settings inside Overlay Settings.

## Validation performed

- PerfMon feature contract: 17/17 PASS.
- FPS overlay state regression: 11/11 PASS.
- Telemetry IPC contract: 17/17 PASS.
- CPU frequency selection audit: 6/6 PASS.
- CPU restore regression: 71/71 PASS.
- FPS HUD metrics pure-logic audit: 7/7 PASS.
- FPS parser audit: PASS.
- FPS auto-overlay contract: 13/13 PASS.
- FPS retry-init contract: 5/5 PASS.
- Battery producer test: PASS.
- `bash -n` for the modified daemon and XML parsing for AndroidManifest: PASS.
- `CpuFrequencyStatsReader.kt` compiled with a minimal `RootShellSession` stub: PASS.

## Not yet verified

- A full Android Gradle build and device runtime test were not possible in this environment: this source workspace has no Gradle wrapper, no installed Gradle executable, and no Android SDK platform `android.jar`.
- `tests/fps/daemon-tick-test.sh` reached its initial 16 assertions successfully but did not finish before the execution timeout. It is not counted as a pass.
- CPU time-in-state, GPU load/frequency, and live FPS availability depend on kernel/ROM interfaces and must be checked on the target device. The UI reports unavailable values rather than fabricating them.

No APK or AIO package was built by this patch.
