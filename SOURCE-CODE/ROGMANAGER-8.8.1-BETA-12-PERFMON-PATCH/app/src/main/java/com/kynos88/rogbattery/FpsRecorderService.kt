package com.kynos88.rogbattery

import android.app.*
import android.content.*
import android.graphics.Color
import android.hardware.display.DisplayManager
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.*
import android.provider.Settings
import android.view.*
import android.widget.*
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/** TCCM-style live FPS bubble. Recording is controlled entirely from the bubble. */
class FpsRecorderService : Service() {
    companion object {
        const val ACTION_RECORD = "com.kynos88.rogbattery.FPS_RECORD"
        const val ACTION_STOP_RECORD = "com.kynos88.rogbattery.FPS_STOP_RECORD"
        const val ACTION_CLOSE = "com.kynos88.rogbattery.FPS_CLOSE_OVERLAY"
        const val ACTION_RELOAD_OVERLAY = "com.kynos88.rogbattery.FPS_RELOAD_OVERLAY"
        const val ACTION_AUTO_MONITOR = "com.kynos88.rogbattery.FPS_AUTO_MONITOR"
        const val ACTION_DISABLE_AUTO_MONITOR = "com.kynos88.rogbattery.FPS_DISABLE_AUTO_MONITOR"
        const val ACTION_TILE_TOGGLE = "com.kynos88.rogbattery.FPS_TILE_TOGGLE"
        @Volatile var isOverlayActive: Boolean = false
        @Volatile var isAutoMonitorRunning: Boolean = false
    }

    private val worker = Executors.newSingleThreadScheduledExecutor()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var pollTask: ScheduledFuture<*>? = null
    private var window: WindowManager? = null
    private var panel: LinearLayout? = null
    private var fpsText: TextView? = null
    private var fpsLabel: TextView? = null
    private var recordButton: TextView? = null
    private var closeButton: TextView? = null
    private var statusDot: View? = null
    private var lastDotColor = 0
    private var expanded = false
    private val collapseBubble = Runnable { setBubbleExpanded(false) }
    @Volatile private var live = false
    @Volatile private var autoOverlayMode = false
    @Volatile private var autoOverlayVisible = false
    @Volatile private var autoVisibilityCandidate: Boolean? = null
    @Volatile private var autoVisibilityCandidateCount = 0
    @Volatile private var initialized = false
    // Thread model: every read and write of session and recording state runs on `worker` (single thread).
    // pollFps, requestStartRecording, finishRecording and requestClose are all submitted to that thread, so they never overlap.
    // The UI thread only reads the gate (isActive) to choose between start and stop, and then posts to `worker`.
    private val gate = FpsCore.RecordingGate()
    private var session: FpsSession? = null
    private var tick = 0
    private var cpuTemp: Int? = null
    private var socTemp: Int? = null
    private var gpuTemp: Int? = null
    private var batteryTemp: Int? = null
    private var gpuMhz: String? = null
    private var coreFreqs: String? = null
    private val overlayPrefs by lazy { getSharedPreferences("rog_fps_overlay", Context.MODE_PRIVATE) }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density + 0.5f).toInt()

    override fun onCreate() {
        super.onCreate()
        createChannel()
        startForeground(8703, notification("FPS monitor ready"))
    }

    private fun initializeMonitor(showManualOverlay: Boolean) {
        if (initialized) return
        initialized = true
        if (showManualOverlay && Settings.canDrawOverlays(this)) main.post { showOverlay() }
        worker.execute { prepareLiveMonitor() }
    }

    private fun hideOverlay() {
        main.post {
            try { panel?.let { window?.removeView(it) } } catch (_: Exception) { }
            // The next pill is built collapsed; keep the flag and the idle timer consistent with that.
            expanded = false
            main.removeCallbacks(collapseBubble)
            panel = null
            fpsText = null
            fpsLabel = null
            recordButton = null
            closeButton = null
            statusDot = null
            lastDotColor = 0
            isOverlayActive = false
            if (!autoOverlayMode) overlayPrefs.edit().putBoolean("manual_overlay_visible", false).apply()
            refreshFpsTile()
        }
    }

    private fun prepareLiveMonitor() {
        val mode = "FULL"
        val ready = FpsDaemon.ensureRunning(this, mode)
        if (ready.isFailure) {
            // Allow a later tile tap/manual start to retry after root or daemon readiness changes.
            live = false
            pollTask?.cancel(false)
            pollTask = null
            initialized = false
            FpsDaemon.releaseConsumer()
            main.post { fpsText?.text = "N/A" }
            updateNotification("Root or FPS daemon is not ready · Tap FPS to retry")
            return
        }
        val target = if (autoOverlayMode) "auto" else (FpsDaemon.focusedPackage(packageName) ?: "auto")
        if (!FpsDaemon.setMode(mode) || !FpsDaemon.setTarget(target)) {
            live = false
            pollTask?.cancel(false)
            pollTask = null
            initialized = false
            FpsDaemon.releaseConsumer()
            main.post { fpsText?.text = "--" }
            updateNotification("FPS daemon configuration failed · Tap FPS to retry")
            return
        }
        live = true
        // An uncaught exception would silently cancel every later run of a fixed-delay task and
        // freeze the HUD on its last value, so each poll is isolated.
        pollTask = worker.scheduleWithFixedDelay({
            try { pollFps() } catch (e: Exception) { android.util.Log.w("RogBattery", "FPS poll failed", e) }
        }, 0, 1, TimeUnit.SECONDS)
        updateNotification("Live FPS monitoring")
    }

    private fun pollFps() {
        if (!live) return
        // One cached root snapshot per second feeds every HUD metric. No per-metric su/sysfs calls.
        val snap = FpsDaemon.readLatest()
        if (autoOverlayMode) {
            val selected = overlayPrefs.getStringSet("auto_overlay_packages", emptySet()) ?: emptySet()
            val foregroundSample = snap?.line?.substringBefore("|") != "bg"
            val shouldShow = foregroundSample && snap?.pkg?.let { it in selected } == true
            // Ignore missing/stale samples instead of treating them as background. Require
            // two consecutive matching foreground decisions before changing visibility;
            // this prevents one-second daemon jitter from repeatedly adding/removing the window.
            if (snap != null) {
                val candidate = shouldShow
                if (candidate == autoOverlayVisible) {
                    autoVisibilityCandidate = null
                    autoVisibilityCandidateCount = 0
                } else {
                    if (autoVisibilityCandidate == candidate) autoVisibilityCandidateCount++
                    else { autoVisibilityCandidate = candidate; autoVisibilityCandidateCount = 1 }
                    if (autoVisibilityCandidateCount >= 2) {
                        autoOverlayVisible = candidate
                        autoVisibilityCandidate = null
                        autoVisibilityCandidateCount = 0
                        if (candidate && Settings.canDrawOverlays(this)) main.post { if (!isOverlayActive) showOverlay() }
                        else hideOverlay()
                    }
                }
            }
            if (autoOverlayVisible && !isOverlayActive && Settings.canDrawOverlays(this)) {
                // Recover if overlay permission was restored while the selected app stayed foregrounded.
                main.post { if (!isOverlayActive) showOverlay() }
            }
        }
        val parts = snap?.line?.split("|") ?: emptyList()
        val status = parts.firstOrNull().orEmpty()
        val fps = status.toDoubleOrNull()
        if (parts.size >= 5) {
            cpuTemp = parts[1].toIntOrNull()?.takeIf { it in 0..150 }
            gpuMhz = parts[2].takeIf { it != "-" && it.toIntOrNull() != null }
            socTemp = parts[3].toIntOrNull()?.takeIf { it in 0..150 }
            coreFreqs = parts[4]
            gpuTemp = parts.getOrNull(5)?.toIntOrNull()?.takeIf { it in 0..150 }
        }
        // Battery temperature is a cheap framework snapshot; sample it with the other telemetry cadence.
        if (tick % 2 == 0) {
            val sticky = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val rawTemp = sticky?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
            batteryTemp = if (rawTemp in 50..850) rawTemp / 10 else null
        }
        tick++

        if (gate.isActive() && snap != null) {
            val sticky = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val rawTemp = sticky?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE) ?: Int.MIN_VALUE
            val recordingBatteryTemp = if (rawTemp == Int.MIN_VALUE) null else rawTemp / 10.0
            val mv = sticky?.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0) ?: 0
            val batteryManager = getSystemService(BATTERY_SERVICE) as BatteryManager
            val ua = try { batteryManager.getLongProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW) } catch (_: Exception) { Long.MIN_VALUE }
            val currentMa = if (ua == Long.MIN_VALUE) null else abs(ua.toDouble() / 1000.0).takeIf { it in 0.0..20000.0 }
            val watts = if (mv in 2500..5500 && currentMa != null) (mv / 1000.0) * (currentMa / 1000.0) else null
            session?.let { current ->
                current.addSecond(
                    fps ?: Double.NaN, recordingBatteryTemp, cpuTemp, gpuMhz, coreFreqs, watts, socTemp,
                    tickSeq = snap.seq, tickTsMs = snap.tsMs, measuredPkg = snap.pkg, statsDump = snap.statsDump
                )
            }
        }

        if (gate.isActive() && (fps == null || fps <= 0.0 || status == "bg")) session?.pause()
        val shown = when {
            snap == null -> "--"
            status == "bg" -> "PAUSE"
            fps == null || fps <= 0.0 -> "--"
            else -> String.format(Locale.US, "%.1f", fps)
        }
        val prefs = overlayPrefs
        val hideInBackground = prefs.getBoolean("auto_hide_background", false) && status == "bg"
        val recordingNow = gate.isActive()
        main.post {
            // FPS Record keeps its own compact FPS/REC bubble. HUD metrics are rendered only by PerfMon.
            val themedTextColor = RogTextTheme.colorOverride(this@FpsRecorderService)
            fpsText?.apply {
                text = shown
                themedTextColor?.let { setTextColor(it) }
                visibility = View.VISIBLE
            }
            fpsLabel?.apply {
                themedTextColor?.let { setTextColor(it) }
                visibility = if (expanded) View.VISIBLE else View.GONE
            }
            statusDot?.visibility = if (expanded) View.VISIBLE else View.GONE
            // The dot doubles as the recording indicator so a collapsed bubble still shows REC state.
            // Red = recording, otherwise green = live recorder. The drawable is replaced only on change.
            val dotColor = when {
                recordingNow -> 0xFFFF2D2D.toInt()
                else -> 0xFF35D6A3.toInt()
            }
            statusDot?.let { dot ->
                if (dotColor != lastDotColor) {
                    lastDotColor = dotColor
                    dot.background = GradientDrawable().apply {
                        shape = GradientDrawable.OVAL
                        setColor(dotColor)
                    }
                }
                dot.contentDescription = if (recordingNow) "FPS recording active" else "FPS monitor active"
            }
            panel?.visibility = if (hideInBackground) View.GONE else View.VISIBLE
        }
    }

    private fun setBubbleExpanded(show: Boolean) {
        expanded = show
        // Compact FPS recorder bubble: expand only to reveal REC/STOP and close controls.
        fpsText?.visibility = View.VISIBLE
        fpsLabel?.visibility = if (show) View.VISIBLE else View.GONE
        statusDot?.visibility = if (show) View.VISIBLE else View.GONE
        recordButton?.visibility = if (show) View.VISIBLE else View.GONE
        closeButton?.visibility = if (show) View.VISIBLE else View.GONE
        if (show) {
            main.removeCallbacks(collapseBubble)
            main.postDelayed(collapseBubble, 3_000L)
        } else {
            main.removeCallbacks(collapseBubble)
        }
        try { panel?.requestLayout() } catch (_: Exception) { }
    }

    private fun showOverlay() {
        // A fresh pill starts collapsed (its controls are GONE). Without this reset a stale
        // expanded=true made the first tap "collapse" an already collapsed bubble.
        expanded = false
        lastDotColor = 0
        main.removeCallbacks(collapseBubble)
        window = getSystemService(WINDOW_SERVICE) as WindowManager
        val size = overlayPrefs.getString("size", "medium") ?: "medium"
        val scale = when (size) { "small" -> 0.88f; "large" -> 1.12f; else -> 1f }
        val alpha = overlayPrefs.getInt("opacity", 92).coerceIn(35, 100)
        val pill = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp((11 * scale).toInt()), dp((7 * scale).toInt()), dp((10 * scale).toInt()), dp((7 * scale).toInt()))
            background = GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                intArrayOf(
                    Color.argb((255 * alpha / 100), 31, 49, 66),
                    Color.argb((255 * alpha / 100), 13, 27, 40)
                )
            ).apply {
                cornerRadius = dp(16).toFloat()
                setStroke(dp(1), 0x9979E8DA.toInt())
            }
            elevation = dp(8).toFloat()
        }
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        statusDot = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xFF35D6A3.toInt())
            }
            contentDescription = "FPS monitor active"
        }
        header.addView(statusDot, LinearLayout.LayoutParams(dp(7), dp(7)).apply { marginEnd = dp(6) })
        fpsText = TextView(this).apply {
            text = "--"
            textSize = 22f * scale
            setTextColor(RogTextTheme.colorOverride(this@FpsRecorderService) ?: 0xFFE9FFFF.toInt())
            gravity = Gravity.CENTER
            minWidth = dp(38)
            setPadding(dp(4), dp(3), dp(7), dp(3))
            contentDescription = "Live FPS; drag to move overlay"
        }
        recordButton = TextView(this).apply {
            text = "▶  Rec"
            textSize = 13f * scale
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(7), dp(12), dp(7))
            background = actionBackground(0xFFC62828.toInt(), 0xFFE04444.toInt())
            isClickable = true
            visibility = View.GONE
            setOnClickListener {
                if (gate.isActive()) requestStopRecording() else requestStartRecording()
                main.removeCallbacks(collapseBubble)
                main.postDelayed(collapseBubble, 3_000L)
            }
        }
        val close = TextView(this).apply {
            text = "×"
            textSize = 23f * scale
            setTextColor(0xFFFF7777.toInt())
            gravity = Gravity.CENTER
            width = dp(34)
            height = dp(34)
            background = actionBackground(0x553B2527.toInt(), 0x88A94A4A.toInt())
            isClickable = true
            visibility = View.GONE
            contentDescription = "Close overlay and save recording"
            setOnClickListener { requestClose() }
        }
        closeButton = close
        fpsLabel = TextView(this).apply {
            text = "FPS"
            textSize = 9f * scale
            letterSpacing = 0.08f
            setTextColor(RogTextTheme.colorOverride(this@FpsRecorderService) ?: 0xFF8CA7B8.toInt())
            setTypeface(null, android.graphics.Typeface.BOLD)
            setPadding(0, 0, dp(4), 0)
            visibility = View.GONE
        }
        header.addView(fpsLabel)
        header.addView(fpsText)
        header.addView(recordButton, LinearLayout.LayoutParams(-2, dp(34)).apply { marginEnd = dp(6) })
        header.addView(close)
        pill.addView(header)
        statusDot?.visibility = View.GONE
        fpsLabel?.visibility = View.GONE
        recordButton?.visibility = View.GONE
        closeButton?.visibility = View.GONE

        val statusBarResId = resources.getIdentifier("status_bar_height", "dimen", "android")
        val statusBarInset = if (statusBarResId > 0) resources.getDimensionPixelSize(statusBarResId) else dp(28)
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = overlayPrefs.getInt("x", dp(12)).coerceAtLeast(0)
            y = overlayPrefs.getInt("y", statusBarInset + dp(6)).coerceAtLeast(0)
        }

        // Keep pill inside visible screen bounds whenever it expands, collapses, or wraps metrics.
        pill.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            val dm = resources.displayMetrics
            val maxX = (dm.widthPixels - pill.width).coerceAtLeast(0)
            val maxY = (dm.heightPixels - pill.height).coerceAtLeast(0)
            val clampedX = params.x.coerceIn(0, maxX)
            val clampedY = params.y.coerceIn(0, maxY)
            if (clampedX != params.x || clampedY != params.y) {
                params.x = clampedX
                params.y = clampedY
                try { window?.updateViewLayout(pill, params) } catch (_: Exception) { }
            }
        }

        // Tap anywhere on the pill toggles controls; movement beyond Android touchSlop drags the entire pill.
        var downX = 0f
        var downY = 0f
        var originX = 0
        var originY = 0
        var moved = false
        val touchSlop = ViewConfiguration.get(this).scaledTouchSlop.toFloat()
        pill.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    main.removeCallbacks(collapseBubble)
                    downX = event.rawX; downY = event.rawY
                    originX = params.x; originY = params.y; moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downX
                    val dy = event.rawY - downY
                    if (!moved && (kotlin.math.abs(dx) > touchSlop || kotlin.math.abs(dy) > touchSlop)) moved = true
                    if (moved) {
                        val dm = resources.displayMetrics
                        params.x = (originX + dx).toInt().coerceIn(0, (dm.widthPixels - pill.width).coerceAtLeast(0))
                        params.y = (originY + dy).toInt().coerceIn(0, (dm.heightPixels - pill.height).coerceAtLeast(0))
                        try { window?.updateViewLayout(pill, params) } catch (_: Exception) { }
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    if (moved) {
                        overlayPrefs.edit().putInt("x", params.x).putInt("y", params.y).apply()
                        // Dragging the compact FPS pill is an explicit interaction: keep its
                        // top-left position and expand it, then restart the idle-collapse timer.
                        if (event.actionMasked == MotionEvent.ACTION_UP) setBubbleExpanded(true)
                        else if (expanded) main.postDelayed(collapseBubble, 3_000L)
                    } else if (event.actionMasked == MotionEvent.ACTION_UP) {
                        if (!expanded) setBubbleExpanded(true)
                        else {
                            // Any deliberate tap while expanded counts as activity; keep the
                            // full HUD open and restart the three-second idle countdown.
                            main.removeCallbacks(collapseBubble)
                            main.postDelayed(collapseBubble, 3_000L)
                        }
                    } else if (expanded) {
                        main.postDelayed(collapseBubble, 3_000L)
                    }
                    true
                }
                else -> true
            }
        }
        try {
            // A recording may continue while QS temporarily hides the bubble.
            // Restore the correct STOP control whenever the bubble is shown again.
            recordButton?.apply {
                if (gate.isActive()) {
                    text = "■  Stop"
                    background = actionBackground(0xFF424242.toInt(), 0xFF777777.toInt())
                } else {
                    text = "▶  Rec"
                    background = actionBackground(0xFFC62828.toInt(), 0xFFE04444.toInt())
                }
            }
            window?.addView(pill, params)
            panel = pill
            isOverlayActive = true
            if (!autoOverlayMode) overlayPrefs.edit().putBoolean("manual_overlay_visible", true).apply()
            refreshFpsTile()
        } catch (_: Exception) {
            // addView failed (permission revoked, window token): tell the tile, which the click left UNAVAILABLE.
            panel = null
            isOverlayActive = false
            refreshFpsTile()
        }
    }

    private fun actionBackground(fill: Int, stroke: Int) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(28).toFloat()
        setStroke(dp(1), stroke)
    }

    private fun requestStartRecording() {
        worker.execute {
            if (!live) { refreshFpsTile(); return@execute }
            if (!gate.tryStart()) { refreshFpsTile(); return@execute }
            overlayPrefs.edit().putBoolean("tile_recording", true).apply()
            refreshFpsTile()
            val pkg = FpsDaemon.readLatest()?.pkg?.takeIf { it.isNotBlank() && it != "auto" }
                ?: FpsDaemon.focusedPackage(packageName) ?: "auto"
            val dm = resources.displayMetrics
            val refreshRate = try {
                (getSystemService(DISPLAY_SERVICE) as DisplayManager).getDisplay(android.view.Display.DEFAULT_DISPLAY)?.refreshRate ?: 60f
            } catch (_: Exception) { 60f }
            if (!FpsDaemon.setTarget(pkg)) {
                gate.tryFinish() // roll back the start; no session exists yet
                overlayPrefs.edit().putBoolean("tile_recording", false).apply()
                refreshFpsTile()
                main.post { Toast.makeText(this, "Failed to configure recording target", Toast.LENGTH_SHORT).show() }
                return@execute
            }
            session = FpsSession(pkg, dm.widthPixels, dm.heightPixels, System.currentTimeMillis(), refreshRate)
            main.post { recordButton?.apply { text = "■  Stop"; background = actionBackground(0xFF424242.toInt(), 0xFF777777.toInt()) } }
            updateNotification("Recording FPS · $pkg")
        }
    }

    private fun requestStopRecording() {
        worker.execute { finishRecording() }
    }

    private fun finishRecording(): Boolean {
        // tryFinish succeeds once per recording, so a second finish (stop, then close) never saves the same session twice.
        if (!gate.tryFinish()) return false
        val completed = session
        session = null
        overlayPrefs.edit().putBoolean("tile_recording", false).apply()
        refreshFpsTile()
        completed?.pause()
        val saved = if (completed != null && completed.count > 0) {
            try {
                FpsHistory.insertFirst(this, completed.toJson(System.currentTimeMillis()))
            } catch (_: Exception) { false }
        } else false
        main.post {
            recordButton?.apply { text = "▶  Rec"; background = actionBackground(0xFFC62828.toInt(), 0xFFE04444.toInt()) }
            Toast.makeText(this, if (saved) "FPS recording saved" else "No FPS samples available to save", Toast.LENGTH_SHORT).show()
        }
        updateNotification(if (saved) "Recording saved · Live FPS active" else "Live FPS · No recording samples")
        return saved
    }

    private fun requestClose() {
        worker.execute {
            finishRecording() // X always finalizes/saves the active session first.
            if (autoOverlayMode) overlayPrefs.edit().putBoolean("auto_overlay_enabled", false).apply()
            autoOverlayMode = false
            isAutoMonitorRunning = false
            overlayPrefs.edit().putBoolean("manual_overlay_visible", false).apply()
            refreshFpsTile()
            live = false
            pollTask?.cancel(false)
            FpsDaemon.releaseConsumer()
            main.post { stopSelf() }
        }
    }

    private fun refreshFpsTile() {
        if (Build.VERSION.SDK_INT >= 24) {
            try {
                android.service.quicksettings.TileService.requestListeningState(
                    this, android.content.ComponentName(this, FpsRecordTileService::class.java)
                )
            } catch (_: Exception) { }
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            val channel = NotificationChannel("rog_fps_recorder", "FPS Recorder", NotificationManager.IMPORTANCE_LOW)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    private fun notification(message: String): Notification {
        val closeIntent = Intent(this, FpsRecorderService::class.java).setAction(ACTION_CLOSE)
        val pending = PendingIntent.getService(this, 8704, closeIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, "rog_fps_recorder")
            .setSmallIcon(android.R.drawable.ic_menu_info_details)
            .setContentTitle("ROG MANAGER · FPS")
            .setContentText(message)
            .setOngoing(true)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Close", pending)
            .build()
    }

    private fun updateNotification(message: String) {
        main.post { try { getSystemService(NotificationManager::class.java).notify(8703, notification(message)) } catch (_: Exception) { } }
    }

    private fun reloadOverlay() {
        main.post {
            val wasExpanded = expanded
            val wasRecording = gate.isActive()
            try { panel?.let { window?.removeView(it) } } catch (_: Exception) { }
            panel = null
            isOverlayActive = false
            if (Settings.canDrawOverlays(this) && (!autoOverlayMode || autoOverlayVisible)) {
                showOverlay()
                if (wasRecording) {
                    recordButton?.apply {
                        text = "■  Stop"
                        background = actionBackground(0xFF424242.toInt(), 0xFF777777.toInt())
                    }
                }
                if (wasExpanded) setBubbleExpanded(true)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_AUTO_MONITOR -> {
                autoOverlayMode = true
                isAutoMonitorRunning = true
                overlayPrefs.edit().putBoolean("manual_overlay_visible", false).apply()
                refreshFpsTile()
                if (initialized) {
                    worker.execute { FpsDaemon.setTarget("auto") }
                    hideOverlay()
                } else initializeMonitor(showManualOverlay = false)
                updateNotification("Automatic overlay monitoring enabled")
            }
            ACTION_TILE_TOGGLE -> {
                // QS is strictly an overlay visibility shortcut. It must never
                // start/stop a recording or create an FPS history session.
                autoOverlayMode = false
                autoOverlayVisible = false
                if (isOverlayActive) {
                    // Hiding the bubble is visibility-only. Never finish the active
                    // recording; reopening the bubble restores its STOP button.
                    hideOverlay()
                    updateNotification(if (gate.isActive()) "FPS overlay hidden · Recording continues" else "FPS overlay hidden")
                } else if (!Settings.canDrawOverlays(this)) {
                    overlayPrefs.edit().putBoolean("manual_overlay_visible", false).apply()
                    Toast.makeText(this, "Allow display over other apps to show FPS overlay", Toast.LENGTH_LONG).show()
                    refreshFpsTile()
                } else {
                    if (!initialized) initializeMonitor(showManualOverlay = true)
                    else main.post { showOverlay() }
                    updateNotification(if (gate.isActive()) "FPS overlay visible · Recording in progress" else "FPS overlay visible · Recording off")
                }
            }
            ACTION_DISABLE_AUTO_MONITOR -> {
                autoOverlayMode = false
                isAutoMonitorRunning = false
                autoOverlayVisible = false
                if (gate.isActive()) {
                    // Do not discard a user-started recording when automatic launch is switched off.
                    if (Settings.canDrawOverlays(this)) main.post { reloadOverlay() }
                    updateNotification("Automatic overlay disabled · Recording continues")
                } else {
                    worker.execute {
                        live = false
                        pollTask?.cancel(false)
                        FpsDaemon.releaseConsumer()
                        main.post { stopSelf() }
                    }
                }
            }
            else -> {
                // A plain service start is the explicit manual FPS overlay path.
                if (!autoOverlayMode) initializeMonitor(showManualOverlay = true)
                when (intent?.action) {
                    ACTION_RECORD -> requestStartRecording()
                    ACTION_STOP_RECORD -> requestStopRecording()
                    ACTION_CLOSE, "STOP_FPS_RECORDER" -> requestClose()
                    ACTION_RELOAD_OVERLAY -> reloadOverlay()
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        live = false
        isOverlayActive = false
        isAutoMonitorRunning = false
        main.removeCallbacks(collapseBubble)
        pollTask?.cancel(true)
        worker.shutdownNow()
        try { panel?.let { window?.removeView(it) } } catch (_: Exception) { }
        panel = null
        // requestClose() refreshed the tile while the overlay still counted as active; refresh again
        // now that the state is final so the tile does not stay ACTIVE after the service is gone.
        refreshFpsTile()
        Thread { FpsDaemon.releaseConsumer() }.start()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
