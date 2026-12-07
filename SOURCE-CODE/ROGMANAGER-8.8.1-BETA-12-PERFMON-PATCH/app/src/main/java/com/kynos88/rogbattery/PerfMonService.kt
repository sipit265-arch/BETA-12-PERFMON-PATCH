package com.kynos88.rogbattery

import android.app.*
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.*
import android.provider.Settings
import android.view.*
import android.widget.*
import java.util.Locale
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/** Independent draggable performance overlay. FPS recording remains owned by FpsRecorderService. */
class PerfMonService : Service() {
    companion object {
        const val ACTION_START = "com.kynos88.rogbattery.PERFMON_START"
        const val ACTION_STOP = "com.kynos88.rogbattery.PERFMON_STOP"
        const val PREFS = "rog_perfmon"
        @Volatile var isActive = false
    }
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private var task: ScheduledFuture<*>? = null
    private var wm: WindowManager? = null
    private var panel: LinearLayout? = null
    private var content: TextView? = null
    private val prefs by lazy { getSharedPreferences(PREFS, Context.MODE_PRIVATE) }
    private fun dp(v: Int) = (v * resources.displayMetrics.density + .5f).toInt()

    override fun onCreate() {
        super.onCreate()
        val channel = "rog_perfmon"
        if (Build.VERSION.SDK_INT >= 26) getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "PerfMon", NotificationManager.IMPORTANCE_LOW)
        )
        val notification = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
        startForeground(8704, notification.setContentTitle("ROG Manager PerfMon").setContentText("Performance monitoring active")
            .setSmallIcon(android.R.drawable.ic_menu_info_details).build())
        TelemetryIpc.start(this)
        worker.execute {
            val ready = FpsDaemon.ensureRunning(this, "FULL")
            if (ready.isSuccess) TelemetryIpc.heartbeat("perfmon")
        }
        if (Settings.canDrawOverlays(this)) main.post { showWindow() }
        scheduleSampler()
    }

    private fun scheduleSampler() {
        task?.cancel(false)
        task = worker.scheduleWithFixedDelay({
            try {
                TelemetryIpc.heartbeat("perfmon")
                val line = buildMetrics()
                main.post { content?.text = line }
            } catch (e: Exception) { android.util.Log.w("RogBattery", "PerfMon sample failed", e) }
        }, 0, prefs.getLong("interval_ms", 1000L).coerceIn(500L, 5000L), TimeUnit.MILLISECONDS)
    }

    private var previousCpu = emptyMap<Int, List<Long>>()
    private var peakCpuTemp: Int? = null
    private var peakGpuTemp: Int? = null
    private var peakSocTemp: Int? = null
    private var peakBatteryTemp: Int? = null
    private fun cpuTicks(): Map<Int, List<Long>> = try {
        File("/proc/stat").readLines().mapNotNull { row ->
            val parts = row.trim().split(Regex("\\s+"))
            val id = parts.firstOrNull()?.removePrefix("cpu")?.takeIf { it.isNotEmpty() }?.toIntOrNull() ?: return@mapNotNull null
            id to parts.drop(1).take(8).mapNotNull { it.toLongOrNull() }
        }.toMap()
    } catch (_: Exception) { emptyMap() }

    private fun buildMetrics(): String {
        val rows = mutableListOf<String>()
        val showCpu = prefs.getBoolean("show_cpus", true)
        val showGpu = prefs.getBoolean("show_gpu", true)
        val showRam = prefs.getBoolean("show_ram", true)
        val showFps = prefs.getBoolean("show_fps", true)
        if (showCpu) {
            val cores = DeviceDashboardReader.readLiveFrequencies().cpuMhzByIndex.toSortedMap()
            val currentTicks = cpuTicks()
            val loads = currentTicks.mapNotNull { (id, now) ->
                val old = previousCpu[id] ?: return@mapNotNull null
                val totalNow = now.sum(); val totalOld = old.sum()
                val idleNow = now.getOrNull(3).orZero() + now.getOrNull(4).orZero()
                val idleOld = old.getOrNull(3).orZero() + old.getOrNull(4).orZero()
                val total = totalNow - totalOld; val idle = idleNow - idleOld
                if (total <= 0L) null else id to (((total - idle).coerceIn(0L, total) * 100L) / total).toInt()
            }.toMap()
            previousCpu = currentTicks
            val policyRoot = File("/sys/devices/system/cpu/cpufreq")
            val policies = policyRoot.listFiles().orEmpty().filter { it.isDirectory && it.name.startsWith("policy") }
                .sortedBy { dir -> try { File(dir, "cpuinfo_max_freq").readText().trim().toLongOrNull() ?: Long.MAX_VALUE } catch (_: Exception) { Long.MAX_VALUE } }
            fun clusterFor(id: Int): String {
                val rank = policies.indexOfFirst { dir ->
                    val raw = try { File(dir, "related_cpus").readText().trim().ifBlank { File(dir, "affected_cpus").readText().trim() } } catch (_: Exception) { "" }
                    raw.split(Regex("[,\\s]+" )).any { token ->
                        val range = token.split('-', limit = 2)
                        if (range.size == 2) { val a = range[0].toIntOrNull(); val b = range[1].toIntOrNull(); a != null && b != null && id in a..b }
                        else token.toIntOrNull() == id
                    }
                }
                return when {
                    rank < 0 -> "CPU"
                    policies.size <= 1 -> "CPU"
                    policies.size == 2 -> if (rank == 0) "LITTLE" else "BIG"
                    policies.size == 3 -> listOf("LITTLE", "BIG", "PRIME")[rank]
                    else -> "CLUSTER ${rank + 1}"
                }
            }
            val byCluster = cores.keys.groupBy { clusterFor(it) }
            rows += "CPU"
            if (prefs.getBoolean("collapse_clusters", true)) {
                byCluster.forEach { (cluster, ids) ->
                    rows += "$cluster"
                    if (prefs.getBoolean("show_current_per_core", true) || prefs.getBoolean("show_load_per_core", false)) {
                        ids.forEach { id ->
                            val frequency = if (prefs.getBoolean("show_current_per_core", true)) cores[id]?.let { "${it} MHz" } ?: "N/A" else "—"
                            val load = if (prefs.getBoolean("show_load_per_core", false)) " · Load ${loads[id]?.let { "$it%" } ?: "N/A"}" else ""
                            rows += "  CPU$id $frequency$load"
                        }
                    } else {
                        val values = ids.mapNotNull { cores[it] }
                        val average = values.takeIf { it.isNotEmpty() }?.average()?.toInt()
                        rows += "  Average: ${average?.let { "$it MHz" } ?: "N/A"}"
                    }
                }
            } else {
                cores.forEach { (id, mhz) ->
                    val frequency = if (prefs.getBoolean("show_current_per_core", true)) mhz?.let { "${it} MHz" } ?: "N/A" else "—"
                    val load = if (prefs.getBoolean("show_load_per_core", false)) " · Load ${loads[id]?.let { "$it%" } ?: "N/A"}" else ""
                    rows += "CPU$id $frequency$load"
                }
            }
        }
        if (showGpu) {
            val freq = listOf("/sys/class/kgsl/kgsl-3d0/devfreq/cur_freq", "/sys/class/devfreq/*gpu*/cur_freq")
                .asSequence().flatMap { pattern -> if (pattern.contains('*')) File("/sys/class/devfreq").listFiles().orEmpty().filter { it.name.contains("gpu", true) }.map { File(it, "cur_freq").path }.asSequence() else sequenceOf(pattern) }
                .mapNotNull { path -> try { File(path).readText().trim().toLongOrNull() } catch (_: Exception) { null } }.firstOrNull()?.let { if (it > 2_000_000) it / 1_000_000 else if (it > 2000) it / 1000 else it }
            val busy = try {
                val parts = File("/sys/class/kgsl/kgsl-3d0/gpubusy").readText().trim().split(Regex("\\s+"))
                val used = parts.getOrNull(0)?.toLongOrNull(); val total = parts.getOrNull(1)?.toLongOrNull()
                if (used != null && total != null && total > 0L) (used * 100L / total).toInt().coerceIn(0, 100) else null
            } catch (_: Exception) { null }
            rows += "GPU ${freq?.let { "$it MHz" } ?: "N/A"}${busy?.let { " · $it%" } ?: ""}"
        }
        if (showRam) {
            val am = getSystemService(ACTIVITY_SERVICE) as ActivityManager
            val info = ActivityManager.MemoryInfo(); am.getMemoryInfo(info)
            val total = info.totalMem / 1_048_576L; val used = (info.totalMem - info.availMem).coerceAtLeast(0L) / 1_048_576L
            rows += "RAM $used / $total MiB"
        }
        val snap = TelemetryIpc.latest()
        val fields = snap?.line?.split('|').orEmpty()
        val cpuTemp = fields.getOrNull(1)?.toIntOrNull()?.takeIf { it in 0..150 }
        val gpuTemp = fields.getOrNull(5)?.toIntOrNull()?.takeIf { it in 0..150 }
        val socTemp = fields.getOrNull(3)?.toIntOrNull()?.takeIf { it in 0..150 }
        val batteryTemp = try {
            val sticky = registerReceiver(null, android.content.IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val raw = sticky?.getIntExtra(android.os.BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
            if (raw in 50..850) raw / 10 else null
        } catch (_: Exception) { null }
        peakCpuTemp = listOfNotNull(peakCpuTemp, cpuTemp).maxOrNull()
        peakGpuTemp = listOfNotNull(peakGpuTemp, gpuTemp).maxOrNull()
        peakSocTemp = listOfNotNull(peakSocTemp, socTemp).maxOrNull()
        peakBatteryTemp = listOfNotNull(peakBatteryTemp, batteryTemp).maxOrNull()
        if (showFps) {
            val fps = fields.firstOrNull()?.takeIf { it.toDoubleOrNull() != null && it.toDouble() > 0 }
            rows += "FPS ${fps ?: "N/A"}"
            if (prefs.getBoolean("show_frame_time", true)) {
                val frameTime = snap?.let { FpsHudMetrics.frameTimeMs(it.pkg, it.seq, it.statsDump) }
                rows += "Frame time ${frameTime?.let { String.format(Locale.US, "%.1f ms", it) } ?: "N/A"}"
            }
        }
        if (prefs.getBoolean("show_cpu_temp", true)) rows += "CPU temp ${cpuTemp?.let { "${it}°C" } ?: "N/A"}"
        if (prefs.getBoolean("show_gpu_temp", true)) rows += "GPU temp ${gpuTemp?.let { "${it}°C" } ?: "N/A"}"
        if (prefs.getBoolean("show_soc_temp", true)) rows += "SoC temp ${socTemp?.let { "${it}°C" } ?: "N/A"}"
        if (prefs.getBoolean("show_battery_temp", false)) rows += "Battery temp ${batteryTemp?.let { "${it}°C" } ?: "N/A"}"
        if (prefs.getBoolean("show_peak_temps", true)) {
            rows += "Peak C/G/S/B ${listOf(peakCpuTemp, peakGpuTemp, peakSocTemp, peakBatteryTemp).joinToString("/") { it?.toString() ?: "--" }}°C"
        }
        return rows.joinToString("\n").ifBlank { "No components selected" }
    }

    private fun showWindow() {
        if (panel != null || !Settings.canDrawOverlays(this)) return
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        val horizontal = prefs.getString("orientation", "vertical") == "horizontal"
        val alpha = prefs.getInt("opacity", 90).coerceIn(25, 100)
        val box = LinearLayout(this).apply {
            orientation = if (horizontal) LinearLayout.HORIZONTAL else LinearLayout.VERTICAL
            setPadding(dp(10), dp(8), dp(10), dp(8))
            background = GradientDrawable().apply { setColor(Color.argb(alpha * 255 / 100, 13, 27, 40)); cornerRadius = dp(12).toFloat(); setStroke(dp(1), 0x9979E8DA.toInt()) }
            elevation = dp(8).toFloat()
        }
        val header = TextView(this).apply { text = "PERFMON  ⠿"; textSize = 11f; setTextColor(0xFF19E6BD.toInt()); setPadding(dp(2), dp(2), dp(8), dp(4)) }
        content = TextView(this).apply { textSize = 11f; setTextColor(Color.WHITE); setLineSpacing(dp(2).toFloat(), 1f); maxLines = 16 }
        box.addView(header)
        box.addView(content)
        val width = prefs.getInt("width_dp", 190).coerceIn(120, 360)
        val height = prefs.getInt("height_dp", 210).coerceIn(90, 500)
        val params = WindowManager.LayoutParams(dp(width), dp(height), WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN, PixelFormat.TRANSLUCENT).apply {
            gravity = Gravity.TOP or Gravity.START; x = prefs.getInt("x", dp(12)).coerceAtLeast(0); y = prefs.getInt("y", dp(90)).coerceAtLeast(0)
        }
        var sx = 0f; var sy = 0f; var ox = 0; var oy = 0
        box.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { sx = event.rawX; sy = event.rawY; ox = params.x; oy = params.y; true }
                MotionEvent.ACTION_MOVE -> {
                    params.x = (ox + event.rawX - sx).toInt().coerceAtLeast(0); params.y = (oy + event.rawY - sy).toInt().coerceAtLeast(0)
                    try { wm?.updateViewLayout(box, params) } catch (_: Exception) { }; true
                }
                MotionEvent.ACTION_UP -> { prefs.edit().putInt("x", params.x).putInt("y", params.y).apply(); true }
                else -> true
            }
        }
        try { wm?.addView(box, params); panel = box; isActive = true } catch (e: Exception) { android.util.Log.e("RogBattery", "PerfMon window failed", e) }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) { stopSelf(); return START_NOT_STICKY }
        if (intent?.action == ACTION_START) {
            main.post {
                try { panel?.let { wm?.removeView(it) } } catch (_: Exception) { }
                panel = null; content = null; showWindow()
            }
            scheduleSampler()
        }
        return START_STICKY
    }
    override fun onDestroy() {
        task?.cancel(true); task = null; worker.shutdownNow()
        try { panel?.let { wm?.removeView(it) } } catch (_: Exception) { }
        panel = null; content = null; isActive = false
        TelemetryIpc.stopConsumer("perfmon")
        super.onDestroy()
    }
    private fun Long?.orZero(): Long = this ?: 0L
    override fun onBind(intent: Intent?) = null
}
