package io.jiyibox.jiyi_box

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "io.jiyibox.jiyi_box/local_opener"
        private const val REQ_PICK_FILES = 9104

        init {
            try {
                System.loadLibrary("jiyi_box_ffi")
            } catch (_: Throwable) {
            }
        }

        @JvmStatic
        private external fun nativeInitAndroidTls(context: Context): Int
    }

    private var pendingPickResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        try {
            val ok = nativeInitAndroidTls(applicationContext)
            Log.i("JiyiBox", "nativeInitAndroidTls result=$ok")
        } catch (t: Throwable) {
            Log.e("JiyiBox", "nativeInitAndroidTls failed", t)
        }
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "openFile" -> {
                    val path = call.argument<String>("path")
                    val mime = call.argument<String>("mimeType")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "文件路径不能为空", null)
                        return@setMethodCallHandler
                    }
                    handleOpenFile(path, mime, result)
                }
                "shareFile" -> {
                    val path = call.argument<String>("path")
                    val mime = call.argument<String>("mimeType")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "文件路径不能为空", null)
                        return@setMethodCallHandler
                    }
                    handleShareFile(path, mime, result)
                }
                "pickFiles" -> {
                    if (pendingPickResult != null) {
                        result.error("BUSY", "文件选择器已打开", null)
                        return@setMethodCallHandler
                    }
                    val mediaOnly = call.argument<Boolean>("mediaOnly") ?: false
                    pendingPickResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        if (mediaOnly) {
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf("image/*", "video/*")
                            )
                        }
                        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    }
                    try {
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_FILES)
                    } catch (e: Exception) {
                        pendingPickResult = null
                        result.error("PICK_FAILED", "无法打开系统文件选择器：${e.message}", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_FILES) return
        val callback = pendingPickResult ?: return
        pendingPickResult = null

        if (resultCode != Activity.RESULT_OK || data == null) {
            callback.success(emptyList<String>())
            return
        }

        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }

        Thread {
            val copiedPaths = mutableListOf<String>()
            val stageDir = File(cacheDir, "upload_staging").apply { mkdirs() }
            for (uri in uris) {
                try {
                    val name = queryDisplayName(uri) ?: "file_${System.currentTimeMillis()}"
                    val safeName = name.replace(Regex("[/\\\\:*?\"<>|]"), "_")
                    val outFile = File(stageDir, "${System.currentTimeMillis()}_$safeName")
                    contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(outFile).use { output ->
                            input.copyTo(output, 64 * 1024)
                        }
                    }
                    if (outFile.exists()) {
                        copiedPaths.add(outFile.absolutePath)
                    }
                } catch (_: Exception) {
                }
            }
            runOnUiThread { callback.success(copiedPaths) }
        }.start()
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveMimeType(file: File, explicitMime: String?): String {
        if (!explicitMime.isNullOrBlank()) return explicitMime
        val ext = file.extension.lowercase()
        if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
            when (ext) {
                "mkv" -> return "video/x-matroska"
                "flv" -> return "video/x-flv"
                "ts" -> return "video/mp2t"
                "srt", "ass", "vtt", "nfo", "md", "log", "yaml", "yml", "rs", "dart", "py", "json" -> return "text/plain"
                "flac" -> return "audio/flac"
            }
        }
        return "*/*"
    }

    private fun handleOpenFile(path: String, explicitMime: String?, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            result.error("NOT_FOUND", "文件不存在：$path", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val mimeType = resolveMimeType(file, explicitMime)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mimeType)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val chooser = Intent.createChooser(intent, "选择应用打开「${file.name}」").apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(chooser)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            result.error("NO_HANDLER", "手机上未找到可打开此类型文件的应用", null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", "打开文件失败：${e.message}", null)
        }
    }

    private fun handleShareFile(path: String, explicitMime: String?, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists() || !file.isFile) {
            result.error("NOT_FOUND", "文件不存在：$path", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val mimeType = resolveMimeType(file, explicitMime)
            val intent = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(intent, "发送到其他应用")
            startActivity(chooser)
            result.success(true)
        } catch (e: Exception) {
            result.error("SHARE_FAILED", "调用系统分享失败：${e.message}", null)
        }
    }
}
