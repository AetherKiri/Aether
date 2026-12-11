package org.github.krkr2.aether.flutter.preview

import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidNamedArchiveGameTest {
    @get:Rule val temporary = TemporaryFolder()
    private val library by lazy { temporary.newFolder("games").canonicalFile }

    @Test fun preservesThePlannerSelectedRootAndItsPortableCheckpoint() {
        val output = File(temporary.newFolder(), "output").apply { mkdir() }
        val leaf = "物語 Game"
        val root = output.resolve(leaf).apply { mkdir() }
        val checkpoint = "savedata/AetherN2System/slot.sav"
        root.resolve(checkpoint).apply {
            parentFile!!.mkdirs()
            writeText("portable saved game")
        }
        output.resolve("excluded.txt").writeText("outside the project")
        val owner = library.resolve("archive-n2system-${documentIdentity("Carrier.zip")}")

        val game = publishNamedArchiveGame(root, output, owner)

        assertEquals(owner.resolve(leaf), game)
        assertEquals("portable saved game", game.resolve(checkpoint).readText())
        assertFalse(owner.resolve("excluded.txt").exists())
        assertEquals(game, namedImportedGame(library, owner))
    }

    @Test fun indexedAndRawDownloadsShareTheOriginalArchiveIdentity() {
        val authority = "com.android.providers.downloads.documents"
        val primary = "/storage/emulated/0"
        val archive = "$primary/Download/Story.zip"
        val expected = documentIdentity("$authority\u0000raw:$archive")
        assertEquals(expected, localDownloadArchiveIdentity(authority, "raw:$archive", primary, null))
        assertEquals(expected, localDownloadArchiveIdentity(authority, "msf:1000000090", primary, archive))
        assertEquals(expected, localDownloadArchiveIdentity(authority, "msf:1000000090", primary, "/sdcard/Download/Story.zip"))
    }

    @Test fun downloadAliasesRequireAFullPathAndKeepDifferentLocationsSeparate() {
        val authority = "com.android.providers.downloads.documents"
        val primary = "/storage/emulated/0"
        val id = "msf:1000000090"
        val first = localDownloadArchiveIdentity(authority, id, primary, "$primary/Download/First/Story.zip")
        val second = localDownloadArchiveIdentity(authority, id, primary, "$primary/Download/Second/Story.zip")
        assertNotEquals(first, second)
        assertNull(localDownloadArchiveIdentity(authority, id, primary, null))
        assertNull(localDownloadArchiveIdentity(authority, id, primary, "$primary/Documents/Story.zip"))
        assertNull(localDownloadArchiveIdentity(authority, id, primary, "$primary/Download/Story.zip (deleted)"))
        assertNull(localDownloadArchiveIdentity(authority, id, primary, "$primary/Download/../Story.zip"))
        assertNull(localDownloadArchiveIdentity("other.documents", id, primary, "$primary/Download/Story.zip"))
    }

    @Test fun aVolumeSetIdentityUsesEveryPartRegardlessOfPickerOrder() {
        val authority = "com.android.providers.downloads.documents"
        val primary = "/storage/emulated/0"
        val one = "$primary/Download/Story.zip.001"
        val two = "$primary/Download/Story.zip.002"
        val first = localDownloadArchiveIdentity(authority, "raw:$one", primary, null)!!
        val second = localDownloadArchiveIdentity(authority, "raw:$two", primary, null)!!
        val indexed = localDownloadArchiveIdentity(authority, "msf:97", primary, two)!!
        assertEquals(second, indexed)
        assertEquals(archiveSelectionIdentity(listOf(first, second)), archiveSelectionIdentity(listOf(indexed, first)))
        assertNotEquals(first, archiveSelectionIdentity(listOf(first, second)))
    }

    @Test fun findsLegacyIdentitiesFromBeforeAllArchivePartsWereIndexed() {
        val indexed = listOf("indexed first", "indexed second", "other provider")
        val stable = listOf("path first", "path second", "other provider")
        assertEquals(
            setOf(
                archiveSelectionIdentity(listOf("path first", "indexed second", "other provider")),
                archiveSelectionIdentity(listOf("indexed first", "path second", "other provider")),
            ),
            legacyMixedArchiveIdentities(indexed, stable).toSet(),
        )
    }

    @Test fun aFailedPublishKeepsTheExistingGame() {
        val output = File(temporary.newFolder(), "output").apply { mkdir() }
        val replacement = output.resolve("Game").apply { mkdir() }
        val owner = library.resolve("archive-n2system-existing").apply { mkdir() }
        val existing = owner.resolve("Game").apply { mkdir() }
        val progress = existing.resolve("slot.sav").apply { writeText("played locally") }
        replacement.resolve("slot.sav").writeText("incoming save")

        assertThrows(IOException::class.java) { publishNamedArchiveGame(replacement, output, owner) }

        assertEquals(existing, namedImportedGame(library, owner))
        assertEquals("played locally", progress.readText())
        assertFalse(output.parentFile!!.resolve("named-game").exists())
    }
}
