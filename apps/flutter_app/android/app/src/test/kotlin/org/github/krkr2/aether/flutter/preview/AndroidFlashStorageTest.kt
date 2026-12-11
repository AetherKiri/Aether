package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.file.Files

class AndroidFlashStorageTest {
    @get:Rule val temporary = TemporaryFolder()

    private fun media(files: File, relative: String): File = File(files, relative).apply {
        parentFile!!.mkdirs()
        writeText("movie")
    }

    @Test fun isolatesEqualNamesAcrossParentsAndKeepsEachParentsOwnScope() {
        val files = temporary.newFolder("files").canonicalFile
        val source = File(files, "Imported")
        val local = File(files, "flash-sources/id")
        val rootMovie = media(source, "Same.swf")
        val left = media(source, "Left/Same.swf")
        val right = media(source, "Right/Same.swf")
        val anotherLeft = media(source, "Left/Other.swf")
        val leftOriginal = File(left.parentFile, "savedata/flash").apply { mkdirs() }
        val rightOriginal = File(right.parentFile, "savedata/flash").apply { mkdirs() }

        val top = ownedFlashStorage(local, "Same.swf", true, rootMovie, files)
        assertEquals(File(local, "savedata/flash"), top.writable)
        File(top.writable, "portable-key/object.sol").apply {
            parentFile!!.mkdirs()
            writeText("top")
        }

        val leftStorage = ownedFlashStorage(local, "Left/Same.swf", true, left, files)
        val rightStorage = ownedFlashStorage(local, "Right/Same.swf", true, right, files)
        assertNotEquals(leftStorage.writable, rightStorage.writable)
        assertNotEquals(leftStorage.writable, top.writable)
        assertEquals(leftOriginal, leftStorage.legacy)
        assertEquals(rightOriginal, rightStorage.legacy)
        assertEquals(leftStorage, ownedFlashStorage(local, "Left/Same.swf", true, left, files))
        assertEquals(leftStorage, ownedFlashStorage(local, "Left/Other.swf", true, anotherLeft, files))
    }

    @Test fun grandfatheredSharedBankKeepsTombstonesAndNeverImportsNewAdjacentObjects() {
        val files = temporary.newFolder("files").canonicalFile
        val source = File(files, "Original")
        val local = File(files, "flash-sources/id")
        val nested = media(source, "Nested/Movie.swf")
        val top = media(source, "Movie.swf")
        File(nested.parentFile, "savedata/flash").mkdirs()
        File(top.parentFile, "savedata/flash").mkdirs()
        val rootBank = File(local, "savedata/flash")
        val tombstone = File(rootBank, "portable-key/object.sol").apply {
            parentFile!!.mkdirs()
            createNewFile()
        }
        assertEquals(AndroidFlashStorage(rootBank, null), ownedFlashStorage(local, "Nested/Movie.swf", true, nested, files))
        assertEquals(0L, tombstone.length())
        assertEquals(AndroidFlashStorage(rootBank, null), ownedFlashStorage(local, "Movie.swf", true, top, files))
        rootBank.deleteRecursively()
        assertEquals(AndroidFlashStorage(rootBank, null), ownedFlashStorage(local, "Nested/Movie.swf", true, nested, files))
    }

    @Test fun existingSingleFileBankCanReadItsUnambiguousOriginal() {
        val files = temporary.newFolder("files").canonicalFile
        val movie = media(files, "Original/Movie.swf")
        val original = File(movie.parentFile, "savedata/flash").apply { mkdirs() }
        val local = File(files, "flash-sources/id")
        val rootBank = File(local, "savedata/flash")
        File(rootBank, "portable-key/object.sol").apply {
            parentFile!!.mkdirs()
            writeText("existing")
        }
        assertEquals(AndroidFlashStorage(rootBank, original), ownedFlashStorage(local, "", false, movie, files))
    }

    @Test fun rejectsRedirectedAdjacentOrWritableBank() {
        val files = temporary.newFolder("files").canonicalFile
        val insideMovie = media(files, "Original/Movie.swf")
        val outside = temporary.newFolder("files-other").canonicalFile
        val outsideMovie = media(outside, "Movie.swf")
        val outsideBank = File(outside, "savedata/flash").apply { mkdirs() }
        assertNull(adjacentFlashSaveBank(outsideMovie, files))
        assertNull(adjacentFlashSaveBank(insideMovie, files))
        Files.createSymbolicLink(File(insideMovie.parentFile, "savedata").toPath(), outsideBank.parentFile!!.toPath())
        assertNull(adjacentFlashSaveBank(insideMovie, files))
        val local = File(files, "flash-sources/id").apply { mkdirs() }
        Files.createSymbolicLink(File(local, "savedata").toPath(), outsideBank.parentFile!!.toPath())
        assertThrows(IOException::class.java) { ownedFlashStorage(local, "", false, insideMovie, files) }
    }
}
