package org.github.krkr2.aether.flutter.preview

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.CharacterCodingException
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidGameTextTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun resolvesManagedDirectoriesAndDirectFileEntries() {
        val library = temporary.newFolder("games").canonicalFile
        val game = File(library, "first").apply { mkdir() }
        val script = File(game, "start.dat").apply { writeText("script") }
        assertEquals(game, AndroidGameText.managedGame(library, game.path))
        assertEquals(script, AndroidGameText.managedGame(library, script.path))

        val otherGame = File(library, "second").apply { mkdir() }
        val other = File(otherGame, "start.dat").apply { writeText("other") }
        val link = File(game, "linked.dat")
        Files.createSymbolicLink(link.toPath(), other.toPath())
        val libraryLink = File(temporary.root, "linked-library")
        Files.createSymbolicLink(libraryLink.toPath(), library.toPath())
        assertThrows(IOException::class.java) { AndroidGameText.managedGame(libraryLink, File(libraryLink, "first").path) }
        for (invalid in listOf(library, temporary.newFolder("outside"), link, File(game, ".."))) {
            assertThrows(IOException::class.java) { AndroidGameText.managedGame(library, invalid.path) }
        }
    }

    @Test fun resolvesNestedArchiveCardsOnlyUnderTheKnownManagedRoot() {
        val appFiles = temporary.newFolder("files").canonicalFile
        val library = File(appFiles, "games").apply { mkdir() }
        val collection = File(library, "collection").apply { mkdir() }
        val project = File(collection, "Project").apply { mkdir() }
        val game = File(project, "故事.xp3").apply { writeText("game") }
        val topFile = File(library, "not-a-card.xp3").apply { writeText("file") }
        val alias = File(temporary.root, "app-files-alias")
        Files.createSymbolicLink(alias.toPath(), appFiles.toPath())
        val aliasLibrary = File(alias, "games")
        val aliasCollection = File(aliasLibrary, "collection")
        val aliasGame = File(aliasCollection, "Project/故事.xp3")
        assertEquals(project, AndroidGameText.managedGame(library, project.path))
        assertEquals(game, AndroidGameText.managedGame(aliasLibrary, aliasGame.path))
        assertEquals(game, AndroidGameText.managedGame(aliasLibrary, game.path))
        assertEquals(aliasGame, publishedArchivePath(aliasCollection, collection, game))
        assertEquals(aliasCollection, publishedArchivePath(aliasCollection, collection, collection))
        assertNull(publishedArchivePath(aliasCollection, collection, File(library, "collection-other/game.xp3")))

        val link = File(collection, "linked-project")
        Files.createSymbolicLink(link.toPath(), project.toPath())
        val invalid = listOf(
            File(link, game.name), link, File(collection, "Project/../Project/故事.xp3"),
            File(project, "missing"), topFile, File(library, "other"),
        )
        for (path in invalid) {
            assertThrows(IOException::class.java) { AndroidGameText.managedGame(library, path.path) }
        }
        assertThrows(IOException::class.java) { AndroidGameText.managedGame(library, aliasGame.path) }
    }

    @Test fun authenticatesTheExactStagedArchiveVolumeSet() {
        val parts = listOf("game.7z.001", "game.7z.002")
        assertEquals(true, archiveMemberNamesMatch(parts, parts.reversed()))
        assertEquals(false, archiveMemberNamesMatch(parts, emptyList()))
        assertEquals(false, archiveMemberNamesMatch(parts, listOf(parts.first())))
        assertEquals(false, archiveMemberNamesMatch(parts, parts + "another.zip"))
        assertEquals(false, archiveMemberNamesMatch(parts, listOf(parts.first(), parts.first())))
        assertEquals(false, archiveMemberNamesMatch(parts, listOf("GAME.7z.001", parts.last())))
        assertEquals(false, archiveMemberNamesMatch(listOf("game.7z"), parts))
        assertEquals(true, archiveMemberNamesMatch(listOf("game.7z"), emptyList()))
    }

    @Test fun boundsFontCopiesEvenWhenProviderOmitsTheSize() {
        val limit = 32 * 1024 * 1024
        fun copy(size: Int): Int {
            var remaining = size
            var written = 0
            val input = object : InputStream() {
                override fun read(): Int = error("Expected bulk reads")
                override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
                    if (remaining == 0) return -1
                    val count = minOf(remaining, length)
                    remaining -= count
                    return count
                }
            }
            val output = object : OutputStream() {
                override fun write(value: Int) = error("Expected bulk writes")
                override fun write(bytes: ByteArray, offset: Int, length: Int) { written += length }
            }
            AndroidGameText.copyFont(input, output)
            return written
        }
        assertEquals(limit, copy(limit))
        assertThrows(IOException::class.java) { copy(0) }
        assertThrows(IOException::class.java) { copy(limit + 1) }
    }

    @Test fun derivesTheSamePrivateCopyOnlyFromTheExactSafIdentity() {
        val authority = "com.android.externalstorage.documents"
        val firstId = "primary:Games/First/Story"
        val first = documentIdentity("$authority\u0000$firstId")
        assertEquals("8221f467dee77cf066af11e4225963e041302d3f6af4aac8c46f5fd9b7d46ed2", first)
        assertNotEquals(first, documentIdentity("$authority\u0000primary:Games/Second/Story"))
        assertNotEquals(first, documentIdentity("example.backup\u0000$firstId"))
    }

    @Test fun acceptsOnlyOneExactConfigFileFromTheSelectedRootListing() {
        val root = "primary:Games/Story"
        val filename = "aether_config.json"
        val config = FolderDocument("$root/$filename", filename, "application/json")
        val folder = FolderDocument("$root/nested", "nested", "vnd.android.document/directory")
        val otherCase = FolderDocument("$root/Aether_Config.json", "Aether_Config.json", "application/json")
        assertEquals(config.id, portableEncodingDocument(root, sequenceOf(folder, otherCase, config)))
        assertNull(portableEncodingDocument(root, sequenceOf(folder, otherCase)))
        assertNull(portableEncodingDocument(root, sequenceOf(config, config.copy(id = "competing"))))
        assertNull(portableEncodingDocument(root, sequenceOf(config, config.copy(mime = folder.mime))))
        assertNull(portableEncodingDocument(root, sequenceOf(config.copy(mime = folder.mime))))
        assertNull(portableEncodingDocument(root, sequenceOf(config.copy(id = root))))
        assertNull(portableEncodingDocument(root, sequenceOf(config.copy(id = null))))
    }

    @Test fun refusesAnExplicitOrMalformedLegacyChoice() {
        for (value in listOf(null, 932, false, emptyList<String>(), "", "AUTO", "  GBK", "CP936", "GBK\u0000")) {
            assertNull(portableLegacyEncoding(false, value))
        }
        assertNull(portableLegacyEncoding(true, "GBK"))
        assertEquals("GBK", portableLegacyEncoding(false, "GBK"))
        assertEquals("UTF-8", portableLegacyEncoding(false, "UTF-8"))
    }

    @Test fun boundsConfigReadsAndRejectsMalformedUtf8() {
        val limit = 1024 * 1024
        val contents = """{"text":{"legacy_encoding":"GBK"},"title":"遊戲"}"""
        assertEquals(contents, readGameFolderConfig(contents.byteInputStream()))
        assertEquals(limit, readGameFolderConfig(ByteArray(limit) { 32 }.inputStream())?.length)
        val oversized = ByteArray(limit + 10) { 32 }.inputStream()
        assertNull(readGameFolderConfig(oversized))
        assertEquals(9, oversized.available())
        assertThrows(CharacterCodingException::class.java) {
            readGameFolderConfig(byteArrayOf(0xc2.toByte()).inputStream())
        }
    }
}
