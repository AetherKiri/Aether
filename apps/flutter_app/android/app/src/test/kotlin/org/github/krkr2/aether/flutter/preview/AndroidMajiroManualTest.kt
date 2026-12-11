package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files

class AndroidMajiroManualTest {
    @get:Rule val files = TemporaryFolder()

    @Test fun stagesOnlyTheSelectedFileAndKeepsTheInstalledManual() {
        val game = files.newFolder("game")
        val cache = files.newFolder("cache")
        val docs = File(game, "docs").apply { mkdir() }
        val bytes = byteArrayOf(0x81.toByte(), 0x40, 0x0d, 0x0a)
        val guide = File(docs, "Guide.TXT").apply { writeBytes(bytes) }
        File(docs, "Other.txt").writeText("another manual")

        val staged = requireNotNull(AndroidMajiroManual.stage(cache, game, guide.absolutePath))
        assertEquals("text/plain", staged.mime)
        assertEquals("Guide.TXT", staged.file.name)
        val directory = staged.file.parentFile!!
        assertEquals(File(cache.canonicalFile, "majiro-manuals"), directory.parentFile)
        assertEquals(listOf("Guide.TXT"), directory.list()?.toList())
        assertArrayEquals(bytes, staged.file.readBytes())

        staged.discard()
        assertFalse(directory.exists())
        assertArrayEquals(bytes, guide.readBytes())
    }

    @Test fun skipsUnsupportedMissingAndOutOfGameFiles() {
        val game = files.newFolder("game")
        val outside = files.newFolder("game-other")
        val cache = files.newFolder("cache")
        val manual = File(outside, "secret.txt").apply { writeText("outside") }
        val escape = File(game, "escape.txt")
        Files.createSymbolicLink(escape.toPath(), manual.toPath())
        val unsupported = File(game, "script.command").apply { writeText("command") }
        val directory = File(game, "docs.pdf").apply { mkdir() }

        for (path in listOf(
            "manual.txt", File(game, "missing.html").path, manual.path, escape.path, unsupported.path, directory.path,
        )) {
            assertNull(path, AndroidMajiroManual.stage(cache, game, path))
        }
        assertTrue(cache.listFiles().orEmpty().isEmpty())
    }
}
