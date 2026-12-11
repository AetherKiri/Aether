package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executor

class AndroidMajiroDocumentsTest {
    @get:Rule val cache = TemporaryFolder()
    private val immediate = Executor { it.run() }

    @Test fun titleUsesOnlyTheFilenameAndExpectedExtension() {
        assertEquals("おわる.SAV", AndroidMajiroDocuments.Request.SAVE.title("C:\\savedata\\おわる.SAV"))
        assertEquals("script.txt", AndroidMajiroDocuments.Request.TEXT.title("/game/script"))
        assertEquals("Majiro.sav", AndroidMajiroDocuments.Request.SAVE.title("../."))
    }

    @Test fun importedSaveRemainsUntilMajiroRequestsAnotherFile() {
        val documents = AndroidMajiroDocuments(cache.root, immediate) { error("Unexpected write failure") }
        val bytes = byteArrayOf(0, 25, -1)
        documents.stage(AndroidMajiroDocuments.Request.LOAD, { bytes.inputStream() }, { error("Opened an output URI") }) {
            val selected = requireNotNull(it)
            assertTrue(selected.file.isAbsolute)
            assertArrayEquals(bytes, selected.file.readBytes())
            documents.retain(selected)
            documents.publishCompleted()
            assertTrue(selected.file.isFile)
            documents.nextRequest()
            assertFalse(selected.file.exists())
        }
    }

    @Test fun completedExportsCopyRawBytesAfterCommitAndOnClose() {
        val documents = AndroidMajiroDocuments(cache.root, immediate) { error("Unexpected write failure") }
        for (request in listOf(AndroidMajiroDocuments.Request.SAVE, AndroidMajiroDocuments.Request.TEXT)) {
            val written = ByteArrayOutputStream()
            documents.stage(request, { error("Opened an input URI") }, { written }) {
                val selected = requireNotNull(it)
                documents.retain(selected)
                val bytes = byteArrayOf(0x81.toByte(), 0x40, 0x0d, 0x0a)
                val draft = File(selected.file.parentFile, "draft").apply { writeBytes(bytes) }
                documents.publishCompleted()
                assertEquals(0, written.size())
                assertTrue(draft.renameTo(selected.file))
                if (request == AndroidMajiroDocuments.Request.TEXT) documents.close() else documents.publishCompleted()
                assertArrayEquals(bytes, written.toByteArray())
                assertFalse(selected.file.exists())
            }
        }
    }

    @Test fun failedSelectionAndUncommittedExportAreDiscarded() {
        val documents = AndroidMajiroDocuments(cache.root, immediate) { error("Unexpected write failure") }
        documents.stage(AndroidMajiroDocuments.Request.LOAD, { null }, { error("Opened an output URI") }) {
            assertEquals(null, it)
            assertTrue(cache.root.listFiles().orEmpty().isEmpty())
        }
        documents.stage(AndroidMajiroDocuments.Request.SAVE, { null }, { error("Published an uncommitted save") }) {
            documents.retain(requireNotNull(it))
        }
        documents.close()
        assertTrue(cache.root.listFiles().orEmpty().isEmpty())
    }

    @Test fun closingBeforeStagingDoesNotOpenTheDocument() {
        val queued = ArrayDeque<Runnable>()
        val documents = AndroidMajiroDocuments(cache.root, Executor { queued.addLast(it) }) {
            error("Unexpected write failure")
        }
        var completed = false
        documents.stage(AndroidMajiroDocuments.Request.LOAD, { error("Opened after close") }, { null }) {
            assertEquals(null, it)
            completed = true
        }
        documents.close()
        queued.removeFirst().run()
        assertTrue(completed)
        assertTrue(cache.root.listFiles().orEmpty().isEmpty())
    }

    @Test fun exportFailureStillReportsWhenAHeldFileCommitsOnClose() {
        var failures = 0
        val documents = AndroidMajiroDocuments(cache.root, immediate) { failures++ }
        documents.stage(AndroidMajiroDocuments.Request.TEXT, { null }, { null }) {
            val staged = requireNotNull(it)
            staged.file.writeText("native output")
            documents.retain(staged)
        }
        documents.close()
        assertEquals(1, failures)
        assertTrue(cache.root.listFiles().orEmpty().isEmpty())
    }
}
