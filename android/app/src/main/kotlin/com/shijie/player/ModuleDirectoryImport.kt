package com.shijie.player

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File

internal object ModuleDirectoryImport {
    private const val maxFileBytes = 8L * 1024 * 1024
    private val moduleFiles = setOf("manifest.json", "main.js")
    private data class Entry(val id: String, val name: String, val mime: String)

    fun copy(context: Context, tree: Uri): String {
        require(tree.scheme == "content" && DocumentsContract.isTreeUri(tree))
        val target = createTempDirectory(context.cacheDir)
        try {
            val resolver = context.contentResolver
            copyFolder(resolver, tree, DocumentsContract.getTreeDocumentId(tree), target, mutableSetOf())
            return target.path
        } catch (failure: Exception) {
            target.deleteRecursively()
            throw failure
        }
    }

    private fun createTempDirectory(cache: File): File =
        java.nio.file.Files.createTempDirectory(cache.toPath(), "module-folder-").toFile()

    private fun copyFolder(resolver: ContentResolver, tree: Uri, id: String, target: File, seen: MutableSet<String>) {
        if (!seen.add(id)) return
        val folder = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
        val entries = mutableListOf<Entry>()
        checkNotNull(resolver.query(folder, projection, null, null, null)).use { cursor ->
            while (cursor.moveToNext()) {
                val name = cursor.getString(1) ?: continue
                if (name.isEmpty() || name.startsWith('.') || name.any { it == '/' || it == '\\' || it == '\u0000' }) continue
                entries.add(Entry(cursor.getString(0), name, cursor.getString(2) ?: ""))
            }
        }
        for (entry in entries.sortedBy { it.name }) {
            val output = File(target, entry.name)
            if (output.exists()) continue
            if (entry.mime == Document.MIME_TYPE_DIR) {
                check(output.mkdir())
                copyFolder(resolver, tree, entry.id, output, seen)
            } else if (entry.name in moduleFiles || entry.name.endsWith(".zip", ignoreCase = true)) {
                val document = DocumentsContract.buildDocumentUriUsingTree(tree, entry.id)
                checkNotNull(resolver.openInputStream(document)).use { source ->
                    output.outputStream().use { destination ->
                        val buffer = ByteArray(32 * 1024)
                        var remaining = maxFileBytes + 1L
                        while (remaining > 0L) {
                            val count = source.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                            if (count < 0) break
                            destination.write(buffer, 0, count)
                            remaining -= count
                        }
                    }
                }
            }
        }
    }
}
