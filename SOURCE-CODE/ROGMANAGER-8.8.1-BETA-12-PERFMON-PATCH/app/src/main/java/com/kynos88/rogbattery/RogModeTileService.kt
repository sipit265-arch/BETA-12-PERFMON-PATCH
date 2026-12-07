package com.kynos88.rogbattery

import android.content.ComponentName
import android.content.Intent
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.os.Build
import java.util.concurrent.Executors

/** One QS tile cycles the authoritative AIO mode engine: Battery -> Balance -> Gaming. */
class RogModeTileService : TileService() {
    private val worker = Executors.newSingleThreadExecutor()
    private fun readMode(): String {
        val p = ProcessBuilder("su", "-c", "cat /data/adb/rogbattery/rog/config/current_mode 2>/dev/null || echo balance")
            .redirectErrorStream(true).start()
        val value = p.inputStream.bufferedReader().readText().trim().lowercase()
        p.waitFor()
        return value.takeIf { it in setOf("battery", "balance", "gaming") } ?: "balance"
    }
    private fun render(mode: String) {
        qsTile?.apply {
            label = "ROG MODE"
            subtitle = mode.uppercase()
            state = Tile.STATE_ACTIVE
            contentDescription = "ROG performance mode: $mode. Tap to cycle modes."
            updateTile()
        }
    }
    override fun onStartListening() {
        super.onStartListening()
        worker.execute { val mode = try { readMode() } catch (_: Exception) { "unknown" }; mainExecutor.execute { render(mode) } }
    }
    override fun onClick() {
        super.onClick()
        qsTile?.state = Tile.STATE_UNAVAILABLE
        qsTile?.updateTile()
        worker.execute {
            val current = try { readMode() } catch (_: Exception) { "balance" }
            val next = when (current) { "battery" -> "balance"; "balance" -> "gaming"; else -> "battery" }
            val process = ProcessBuilder("su", "-c", "sh /data/adb/rogbattery/rog/mode.sh $next")
                .redirectErrorStream(true).start()
            val output = process.inputStream.bufferedReader().readText()
            val code = process.waitFor()
            val actual = try { readMode() } catch (_: Exception) { current }
            mainExecutor.execute {
                render(actual)
                if (code == 0 && actual == next) {
                    android.widget.Toast.makeText(this, "ROG Mode: ${actual.uppercase()}", android.widget.Toast.LENGTH_SHORT).show()
                } else {
                    android.widget.Toast.makeText(this, "ROG mode failed: ${output.take(120).ifBlank { "Mode change was not confirmed" }}", android.widget.Toast.LENGTH_LONG).show()
                }
            }
        }
    }
    override fun onDestroy() { worker.shutdown(); super.onDestroy() }
}
