package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.util.AtomicFile
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.zip.ZipInputStream

private val fontLock = Any()

private fun stageFont(application: Context, name: String): File {
    val path = File(application.filesDir, "runtime-fonts/$name")
    if (!path.isFile) {
        val fontFile = AtomicFile(path)
        val output = fontFile.startWrite()
        try {
            application.assets.open(name).use { it.copyTo(output) }
            fontFile.finishWrite(output)
        } catch (error: IOException) {
            fontFile.failWrite(output)
            throw error
        }
    }
    return path
}

internal fun runtimeFont(application: Context, withFallbacks: Boolean = false): ByteArray = synchronized(fontLock) {
    val primary = stageFont(application, "aetherkiri-runtime-cjk.otf")
    if (withFallbacks) {
        try {
            stageFont(application, "font-fallbacks/aetherkiri-runtime-symbols.ttf")
        } catch (error: IOException) {
            Log.w("AetherRuntime", "Could not stage the symbol fallback font", error)
        }
    }
    primary.absolutePath.toByteArray()
}

internal fun runtimeMagesData(application: Context): File {
    val digest = application.assets.open("aether-mages-data.sha256").bufferedReader().use { it.readText().trim() }
    if (!digest.matches(Regex("[0-9a-f]{64}"))) throw IOException("Invalid MAGES asset digest")
    val store = File(application.noBackupFilesDir, "mages-data")
    val installed = File(store, digest)
    if (installed.hasMagesData()) return installed

    val temporary = File(store, ".$digest.tmp")
    temporary.deleteRecursively()
    if (!temporary.mkdirs()) throw IOException("Could not create MAGES asset directory")
    try {
        ZipInputStream(application.assets.open("aether-mages-data.zip").buffered()).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                val parts = entry.name.trimEnd('/').split('/')
                if (parts.any { it.isEmpty() || it == "." || it == ".." || '\\' in it }) {
                    throw IOException("Invalid MAGES asset path")
                }
                val target = File(temporary, parts.joinToString("/"))
                val directory = if (entry.isDirectory) target else target.parentFile
                if (!directory.isDirectory && !directory.mkdirs()) {
                    throw IOException("Could not create MAGES asset subdirectory")
                }
                if (!entry.isDirectory) target.outputStream().buffered().use { zip.copyTo(it) }
                zip.closeEntry()
            }
        }
        if (!temporary.hasMagesData()) throw IOException("Incomplete MAGES asset package")
        if (installed.exists() && !installed.deleteRecursively()) throw IOException("Could not replace MAGES assets")
        if (!temporary.renameTo(installed)) throw IOException("Could not install MAGES assets")
        store.listFiles()?.filter { it != installed && it.name.matches(Regex("[0-9a-f]{64}")) }
            ?.forEach { it.deleteRecursively() }
        return installed
    } finally {
        temporary.deleteRecursively()
    }
}

private fun File.hasMagesData(): Boolean =
    File(this, "gamedefinitions.lua").isFile && File(this, "profiles").isDirectory &&
        File(this, "resources").isDirectory && File(this, "shaders").isDirectory
