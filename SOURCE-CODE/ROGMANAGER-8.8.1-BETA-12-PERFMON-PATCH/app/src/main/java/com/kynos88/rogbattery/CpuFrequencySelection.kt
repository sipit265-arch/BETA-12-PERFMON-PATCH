package com.kynos88.rogbattery

/** Selects a live CPU clock. Hardware instantaneous/average readings take precedence;
 * scaling_cur_freq remains a valid driver-reported current clock even when it equals
 * the active cap (common on Qualcomm OSM policy nodes).
 */
internal object CpuFrequencySelection {
    fun actualKhz(hardwareCurrent: Long?, scalingCurrent: Long?): Long? {
        hardwareCurrent?.takeIf { it > 0L }?.let { return it }
        return scalingCurrent?.takeIf { it > 0L }
    }
}
