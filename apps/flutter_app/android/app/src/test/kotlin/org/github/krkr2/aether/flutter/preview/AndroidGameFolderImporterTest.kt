package org.github.krkr2.aether.flutter.preview

import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidGameFolderImporterTest {
    @get:Rule val temporary = TemporaryFolder()
    private val library by lazy { temporary.newFolder("games") }
    private val cache by lazy { temporary.newFolder("cache") }

    @Test fun preservesTheSourceBasenameAndReusesTheSameCopyAfterReselect() {
        val title = "物語 N2"
        for (identity in listOf("first", "second")) {
            val result = importDocumentFolder(library, cache, identity, title, { it.resolve("NSS.NPA").isFile }) {
                it.resolve("NSS.NPA").writeText("scripts")
            }
            val game = library.resolve("folder-$identity/$title")
            assertEquals(game to false, result)
            game.resolve("progress").writeText(identity)
            assertEquals(game to true, importDocumentFolder(library, cache, identity, "renamed",
                { error("reprobe") }, { error("recopy") }))
            assertEquals(identity, game.resolve("progress").readText())
        }
    }

    @Test fun keepsAnExistingFlatCardAndOtherGamesAndMediaAtTheirOriginalPaths() {
        val legacy = library.resolve("old").apply { mkdir() }
        assertEquals(legacy to true, importDocumentFolder(library, cache, "old", "Old title",
            { error("reprobe") }, { error("recopy") }))
        for ((identity, inspect) in listOf<Pair<String, ((File) -> Boolean)?>>("other" to { false }, "media" to null)) {
            val result = importDocumentFolder(library, cache, identity, "Same title", inspect) { it.resolve("data").createNewFile() }
            assertEquals(library.resolve(identity) to false, result)
        }
    }

    @Test fun rejectsInvalidSourceNamesAndDamagedNamedOwnersWithoutPublishingAnotherCopy() {
        assertThrows(IOException::class.java) {
            importDocumentFolder(library, cache, "new", "../escape", { true }) { it.resolve("data").createNewFile() }
        }
        assertTrue(library.list()!!.isEmpty())
        assertTrue(cache.list()!!.isEmpty())
        val owner = library.resolve("folder-new").apply { mkdir() }
        val external = temporary.newFolder("elsewhere")
        Files.createSymbolicLink(owner.resolve("game").toPath(), external.toPath())
        assertThrows(IOException::class.java) {
            importDocumentFolder(library, cache, "new", "Game", { error("reprobe") }, { error("recopy") })
        }
        assertTrue(external.isDirectory)
    }
}
