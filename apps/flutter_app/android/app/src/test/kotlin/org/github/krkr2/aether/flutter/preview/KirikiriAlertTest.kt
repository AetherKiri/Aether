package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class KirikiriAlertTest {
    @Test fun preservesAuthoredTitlesAndBodySeparators() {
        assertEquals("KiriKiri alert QA 1" to "Slot ready | 存档 & status=good",
            parseKirikiriAlert(" KiriKiri alert QA 1 | Slot ready | 存档 & status=good "))
        assertEquals("KiriKiri alert QA 2" to "Second notice | complete",
            parseKirikiriAlert("KiriKiri alert QA 2 | Second notice | complete"))
        assertNull(parseKirikiriAlert(" | 存档"))
        assertNull(parseKirikiriAlert("  \t | 存档"))
        assertEquals("保存" to "\u00a0存档\u00a0", parseKirikiriAlert("保存 | \u00a0存档\u00a0"))
        assertNull(parseKirikiriAlert("title |    "))
        assertNull(parseKirikiriAlert("title without message"))
    }

    @Test fun launchErrorsKeepTheExistingRouteFields() {
        val route = mapOf("runtime" to "kirikiri", "host" to "native", "reason" to "ready")
        val notices = listOf(mapOf("title" to "Startup", "message" to "Failed | 存档"))
        assertNull(kirikiriLaunchErrorDetails(null, emptyList()))
        assertEquals(route, kirikiriLaunchErrorDetails(route, emptyList()))
        assertEquals(route + ("kirikiriAlerts" to notices), kirikiriLaunchErrorDetails(route, notices))
    }

    @Test fun terminalPayloadKeepsNaturalExitAndErrorSemantics() {
        val alerts = listOf(mapOf("title" to "Finish", "message" to "First | 存档"),
            mapOf("title" to "Exit", "message" to "Second"))
        assertNull(kirikiriEndedArguments(17L, null, emptyList(), false))
        assertEquals("original error", kirikiriEndedArguments(17L, "original error", emptyList(), false))
        assertEquals(mapOf("session" to 17L, "message" to "original error", "kirikiriAlerts" to alerts),
            kirikiriEndedArguments(17L, "original error", alerts, false))
        assertEquals(mapOf("session" to 17L, "message" to null, "kirikiriAlerts" to emptyList<Any>(),
            "keepKirikiriAlert" to true), kirikiriEndedArguments(17L, null, emptyList(), true))
    }
}
