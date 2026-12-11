package org.github.krkr2.aether.flutter.preview

import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class MagesDataPreparationTest {
    @Test
    fun retriesAnInterruptedInstallAndFailedRegistrationUntilReady() {
        val data = MagesDataPreparation()
        var attempts = 0
        fun register(): Boolean = when (++attempts) {
            1 -> throw IOException("write interrupted")
            2 -> false
            else -> true
        }

        assertThrows(IOException::class.java) { data.prepare({ true }, ::register) }
        data.prepare({ true }, ::register)
        data.prepare({ true }, ::register)
        data.prepare({ true }, ::register)
        assertEquals(3, attempts)
    }

    @Test
    fun anOptOutBuildNeverStagesMagesAssets() {
        val data = MagesDataPreparation()
        repeat(2) {
            data.prepare({ false }) { error("MAGES is disabled") }
        }
    }
}
