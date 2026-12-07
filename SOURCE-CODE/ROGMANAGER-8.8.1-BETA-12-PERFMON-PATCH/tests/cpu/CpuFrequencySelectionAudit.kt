package com.kynos88.rogbattery

fun main() {
    val cases = listOf(
        (1_036_800L to 1_036_800L) to 1_036_800L, // hardware value wins even at cap
        (null to 900_000L) to 900_000L,           // scaling value below cap
        (null to 1_036_800L) to 1_036_800L,       // Qualcomm policy current may equal cap
        (null to 825_600L) to 825_600L,           // policy current without a max node
        (null to null) to null,                  // unreadable nodes stay unavailable
        (0L to 0L) to null                       // zero is invalid
    )
    var pass = 0
    var fail = 0
    cases.forEachIndexed { index, (input, expected) ->
        val actual = CpuFrequencySelection.actualKhz(input.first, input.second)
        if (actual == expected) { println("PASS cpu_frequency_case_${index + 1}"); pass++ }
        else { println("FAIL cpu_frequency_case_${index + 1}: expected=$expected actual=$actual"); fail++ }
    }
    println("CPU FREQUENCY SELECTION: PASS=$pass FAIL=$fail")
    check(fail == 0)
}
