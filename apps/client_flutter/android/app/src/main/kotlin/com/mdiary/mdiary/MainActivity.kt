package com.mdiary.mdiary

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 继承 FlutterFragmentActivity：local_auth（生物识别应用锁）在 Android 上要求 FragmentActivity。
 *
 * 同时通过 MethodChannel("mdiary/share") 接收系统分享（ACTION_SEND / ACTION_SEND_MULTIPLE）：
 * - getInitialShare：冷启动时由 Dart 拉取启动 Intent 里的分享内容；
 * - onShare：热启动（singleTop + onNewIntent）时由原生主动推给 Dart。
 * 文本直接回传，content:// 文件流拷进 cacheDir/incoming_share（≤100MB）后回传本地路径。
 *
 * MethodChannel("mdiary/files") 负责移动端导入导出（§11.3）：
 * - exportDirectory：ACTION_OPEN_DOCUMENT_TREE 选目录后，用 DocumentsContract 递归把
 *   沙盒暂存目录里的 .md / assets/ / .zip 写入 SAF 目录树；
 * - importDirectory：ACTION_OPEN_DOCUMENT_TREE 选目录后，用 DocumentsContract 递归把
 *   目录树里的文件拷进应用沙盒的暂存目录，交给 Dart 侧解析 .md 入库；
 * - shareFile：把导出 .md 拷进 cacheDir/share_out，经 FileProvider 生成 content://，
 *   调起 ACTION_SEND 系统分享面板。
 */
class MainActivity : FlutterFragmentActivity() {
    private var shareChannel: MethodChannel? = null
    private var hasInitialShare = false

    private var pendingSafResult: MethodChannel.Result? = null
    private var pendingSafMode: String? = null
    private var pendingSafSource: String? = null

    private val safTreeLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult(),
    ) { activityResult ->
        val result = pendingSafResult
        val mode = pendingSafMode
        val source = pendingSafSource
        pendingSafResult = null
        pendingSafMode = null
        pendingSafSource = null
        if (result == null) return@registerForActivityResult
        val treeUri = activityResult.data?.data
        if (activityResult.resultCode != Activity.RESULT_OK || treeUri == null) {
            // 用户取消选择：回 null，由 Dart 侧显示「已取消」。
            result.success(null)
            return@registerForActivityResult
        }
        try {
            contentResolver.takePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 部分文档提供方不给持久权限，本次写入仍可用临时授权。
        }
        Thread {
            val outcome = try {
                when {
                    mode == "export" && source != null ->
                        copyDirectoryToTree(File(source), treeUri)
                    mode == "import" && source != null ->
                        copyTreeToDirectory(treeUri, File(source))
                    else -> null
                }
            } catch (_: Exception) {
                false
            }
            runOnUiThread { result.success(outcome) }
        }.start()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        hasInitialShare = isShareIntent(intent)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
        shareChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialShare" -> {
                    if (!hasInitialShare) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    hasInitialShare = false
                    val launchIntent = intent
                    Thread {
                        val shared = extractShare(launchIntent)
                        runOnUiThread { result.success(shared) }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
        val filesChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            FILES_CHANNEL,
        )
        filesChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "exportDirectory" -> {
                    val source = call.argument<String>("sourceDir")
                    if (source.isNullOrBlank() || !File(source).isDirectory) {
                        result.error("INVALID_SOURCE", "sourceDir is not a directory", null)
                        return@setMethodCallHandler
                    }
                    if (pendingSafResult != null) {
                        result.error("BUSY", "another directory picker is open", null)
                        return@setMethodCallHandler
                    }
                    pendingSafResult = result
                    pendingSafMode = "export"
                    pendingSafSource = source
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                        )
                    }
                    try {
                        safTreeLauncher.launch(picker)
                    } catch (error: Exception) {
                        pendingSafResult = null
                        pendingSafMode = null
                        pendingSafSource = null
                        result.error("PICKER_FAILED", error.message, null)
                    }
                }
                "importDirectory" -> {
                    val target = call.argument<String>("targetDir")
                    if (target.isNullOrBlank() || File(target).isFile) {
                        result.error(
                            "INVALID_TARGET",
                            "targetDir is not a directory",
                            null,
                        )
                        return@setMethodCallHandler
                    }
                    if (pendingSafResult != null) {
                        result.error("BUSY", "another directory picker is open", null)
                        return@setMethodCallHandler
                    }
                    pendingSafResult = result
                    pendingSafMode = "import"
                    pendingSafSource = target
                    val picker = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                        addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                        )
                    }
                    try {
                        safTreeLauncher.launch(picker)
                    } catch (error: Exception) {
                        pendingSafResult = null
                        pendingSafMode = null
                        pendingSafSource = null
                        result.error("PICKER_FAILED", error.message, null)
                    }
                }
                "shareFile" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank() || !File(path).isFile) {
                        result.error("INVALID_FILE", "path is not a file", null)
                        return@setMethodCallHandler
                    }
                    val mimeType = call.argument<String>("mimeType")
                        ?: "application/octet-stream"
                    val subject = call.argument<String>("subject")
                    Thread {
                        val chooser = try {
                            buildShareChooser(path, mimeType, subject)
                        } catch (_: Exception) {
                            null
                        }
                        runOnUiThread {
                            var ok = false
                            if (chooser != null) {
                                try {
                                    startActivity(chooser)
                                    ok = true
                                } catch (_: Exception) {
                                    ok = false
                                }
                            }
                            result.success(ok)
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (!isShareIntent(intent)) return
        val sharedIntent = intent
        Thread {
            val shared = extractShare(sharedIntent)
            if (shared == null) return@Thread
            runOnUiThread { shareChannel?.invokeMethod("onShare", shared) }
        }.start()
    }

    private fun isShareIntent(intent: Intent?): Boolean {
        val action = intent?.action ?: return false
        return action == Intent.ACTION_SEND || action == Intent.ACTION_SEND_MULTIPLE
    }

    @Suppress("DEPRECATION")
    private fun extractShare(intent: Intent?): Map<String, Any?>? {
        if (!isShareIntent(intent)) return null
        val safeIntent = intent!!
        val text = safeIntent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val uris = mutableListOf<Uri>()
        if (safeIntent.action == Intent.ACTION_SEND_MULTIPLE) {
            val list = safeIntent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            if (list != null) uris.addAll(list)
        } else {
            val uri = safeIntent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (uri != null) uris.add(uri)
        }
        if (uris.isEmpty()) {
            val clip = safeIntent.clipData
            if (clip != null) {
                for (index in 0 until clip.itemCount) {
                    clip.getItemAt(index).uri?.let { uris.add(it) }
                }
            }
        }
        val paths = mutableListOf<String>()
        uris.forEachIndexed { index, uri ->
            copySharedUri(uri, index)?.let { paths.add(it) }
        }
        if (text.isNullOrBlank() && paths.isEmpty()) return null
        return mapOf(
            "text" to text?.takeIf { it.isNotBlank() },
            "paths" to paths,
        )
    }

    private fun copySharedUri(uri: Uri, index: Int): String? {
        if (uri.scheme == "file") {
            val path = uri.path
            if (path != null && File(path).isFile) return path
        }
        var name = "shared_${System.currentTimeMillis()}_$index"
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (column >= 0) {
                        val candidate = cursor.getString(column)
                        if (!candidate.isNullOrBlank()) name = candidate
                    }
                }
            }
        } catch (_: Exception) {
            // 查询不到文件名就退回生成名。
        }
        val safeName = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val dir = File(cacheDir, "incoming_share").apply { mkdirs() }
        val target = File(dir, "${System.currentTimeMillis()}_${index}_$safeName")
        try {
            val input = contentResolver.openInputStream(uri) ?: return null
            input.use { stream ->
                target.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_SHARE_BYTES) {
                            target.delete()
                            return null
                        }
                        output.write(buffer, 0, read)
                    }
                }
            }
        } catch (_: Exception) {
            target.delete()
            return null
        }
        return target.absolutePath
    }

    private fun copyDirectoryToTree(source: File, treeUri: Uri): Boolean {
        return try {
            val rootId = DocumentsContract.getTreeDocumentId(treeUri)
            val rootUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootId)
            copyDirectoryContents(source, rootUri)
        } catch (_: Exception) {
            false
        }
    }

    private fun copyDirectoryContents(source: File, parentUri: Uri): Boolean {
        val children = source.listFiles() ?: return false
        for (child in children) {
            if (child.isDirectory) {
                val created = DocumentsContract.createDocument(
                    contentResolver,
                    parentUri,
                    DocumentsContract.Document.MIME_TYPE_DIR,
                    child.name,
                ) ?: return false
                if (!copyDirectoryContents(child, created)) return false
            } else if (child.isFile) {
                val created = DocumentsContract.createDocument(
                    contentResolver,
                    parentUri,
                    mimeTypeForName(child.name),
                    child.name,
                ) ?: return false
                val output = contentResolver.openOutputStream(created, "w") ?: return false
                output.use { out ->
                    child.inputStream().use { input ->
                        input.copyTo(out, 64 * 1024)
                    }
                }
            }
        }
        return true
    }

    private fun copyTreeToDirectory(treeUri: Uri, targetDir: File): Boolean {
        return try {
            val rootId = DocumentsContract.getTreeDocumentId(treeUri)
            copyTreeChildren(treeUri, rootId, targetDir)
        } catch (_: Exception) {
            false
        }
    }

    private fun copyTreeChildren(
        treeUri: Uri,
        parentDocumentId: String,
        targetDir: File,
    ): Boolean {
        if (!targetDir.exists() && !targetDir.mkdirs()) return false
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            parentDocumentId,
        )
        val children = mutableListOf<Triple<String, String, String>>()
        try {
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            )
            contentResolver.query(childrenUri, projection, null, null, null)
                ?.use { cursor ->
                    while (cursor.moveToNext()) {
                        val id = cursor.getString(0)
                        val name = cursor.getString(1)
                        val mime = cursor.getString(2) ?: ""
                        if (!id.isNullOrBlank() && !name.isNullOrBlank()) {
                            children.add(Triple(id, name, mime))
                        }
                    }
                }
        } catch (_: Exception) {
            return false
        }
        for ((documentId, displayName, mime) in children) {
            val safeName = sanitizeFileName(displayName)
            if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                if (!copyTreeChildren(
                        treeUri,
                        documentId,
                        File(targetDir, safeName),
                    )
                ) {
                    return false
                }
            } else {
                val documentUri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    documentId,
                )
                val target = File(targetDir, safeName)
                try {
                    val input = contentResolver.openInputStream(documentUri)
                        ?: return false
                    input.use { stream ->
                        target.outputStream().use { output ->
                            stream.copyTo(output, 64 * 1024)
                        }
                    }
                } catch (_: Exception) {
                    target.delete()
                    return false
                }
            }
        }
        return true
    }

    private fun sanitizeFileName(raw: String): String {
        val cleaned = raw
            .replace(Regex("[\\\\/:*?\"<>|]"), "_")
            .trim()
        return if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            "_"
        } else {
            cleaned
        }
    }

    private fun mimeTypeForName(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "md", "markdown" -> "text/markdown"
            "zip" -> "application/zip"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "webp" -> "image/webp"
            "gif" -> "image/gif"
            "heic" -> "image/heic"
            "txt" -> "text/plain"
            "json" -> "application/json"
            "pdf" -> "application/pdf"
            else -> MimeTypeMap.getSingleton()
                .getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        }
    }

    private fun buildShareChooser(path: String, mimeType: String, subject: String?): Intent? {
        val source = File(path)
        if (!source.isFile) return null
        val dir = File(cacheDir, "share_out").apply { mkdirs() }
        val safeName = source.name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
        val target = File(dir, safeName)
        source.inputStream().use { input ->
            target.outputStream().use { output ->
                input.copyTo(output, 64 * 1024)
            }
        }
        val uri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            target,
        )
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            if (!subject.isNullOrBlank()) putExtra(Intent.EXTRA_SUBJECT, subject)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return Intent.createChooser(send, "分享导出文件").apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }

    companion object {
        private const val SHARE_CHANNEL = "mdiary/share"
        private const val FILES_CHANNEL = "mdiary/files"
        private const val MAX_SHARE_BYTES = 100L * 1024 * 1024
    }
}