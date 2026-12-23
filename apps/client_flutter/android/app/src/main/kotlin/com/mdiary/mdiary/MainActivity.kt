package com.mdiary.mdiary

import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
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
 */
class MainActivity : FlutterFragmentActivity() {
    private var shareChannel: MethodChannel? = null
    private var hasInitialShare = false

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

    companion object {
        private const val SHARE_CHANNEL = "mdiary/share"
        private const val MAX_SHARE_BYTES = 100L * 1024 * 1024
    }
}