package app.lunacontrol.luna_control

import android.app.Activity
import android.content.ContentUris
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

internal class VaultSources(private val owner: Activity) {
    companion object {
        private const val CHOOSE = 802
        private const val DELETE = 803
        private const val MAX_IMAGE = 12 * 1024 * 1024
        private const val MAX_BATCH = 30
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val selected = mutableMapOf<String, Uri>()
    private var picking: MethodChannel.Result? = null
    private var deleting: MethodChannel.Result? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "available") {
            result.success(Build.VERSION.SDK_INT >= 30)
            return
        }
        if (Build.VERSION.SDK_INT < 30) {
            result.error("unsupported", "系统相册删除确认需要 Android 11 或更高版本", null)
            return
        }
        when (call.method) {
            "pick" -> pick(result)
            "read" -> {
                val uri = selected[call.arguments as? String]
                if (uri == null) result.error("source", "请重新选择图片", null)
                else run(result) { read(uri) }
            }
            "delete" -> delete(call.arguments as? Map<*, *>, result)
            "clear" -> {
                selected.clear()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun pick(result: MethodChannel.Result) {
        if (picking != null || deleting != null) {
            result.error("busy", "已有图片选择或删除正在处理", null)
            return
        }
        picking = result
        selected.clear()
        try {
            owner.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }, CHOOSE)
        } catch (_: Exception) {
            picking = null
            result.error("picker", "无法打开系统图片选择器", null)
        }
    }

    private fun read(uri: Uri): ByteArray {
        owner.contentResolver.openInputStream(uri)?.use { input ->
            val bytes = ByteArrayOutputStream()
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count == -1) break
                if (bytes.size() + count > MAX_IMAGE) throw IOException("Image exceeds vault limit")
                bytes.write(buffer, 0, count)
            }
            return bytes.toByteArray()
        }
        throw IOException("Image cannot be opened")
    }

    private fun digest(uri: Uri): String {
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0
        owner.contentResolver.openInputStream(uri)?.use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count == -1) break
                total += count
                if (total > MAX_IMAGE) throw IOException("Source changed")
                digest.update(buffer, 0, count)
            }
        } ?: throw IOException("Source is unavailable")
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    @Suppress("DEPRECATION")
    private fun delete(args: Map<*, *>?, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 30 || args == null || args.isEmpty() ||
            args.size > MAX_BATCH || deleting != null || picking != null
        ) {
            result.error("source", "没有可确认删除的原图，或有另一项操作正在进行", null)
            return
        }
        val candidates = args.entries.map { entry ->
            val uri = selected[entry.key]
            val expected = entry.value as? String
            if (uri == null || expected == null || !expected.matches(Regex("[a-f0-9]{64}"))) {
                result.error("source", "原图选择已失效，请重新选择", null)
                return
            }
            uri to expected
        }
        deleting = result
        executor.execute {
            try {
                val images = candidates.map { (uri, expected) ->
                    val media = if (uri.authority == MediaStore.AUTHORITY) uri
                        else MediaStore.getMediaUri(owner, uri)
                    if (media == null || media.scheme != "content" || media.authority != MediaStore.AUTHORITY ||
                        !media.pathSegments.contains("images") || ContentUris.parseId(media) < 0 ||
                        digest(uri) != expected
                    ) {
                        throw IOException("Source is no longer the imported image")
                    }
                    media
                }.distinct()
                owner.runOnUiThread {
                    try {
                        val request = MediaStore.createTrashRequest(owner.contentResolver, images, true)
                        owner.startIntentSenderForResult(request.intentSender, DELETE, null, 0, 0, 0)
                    } catch (_: Exception) {
                        deleting = null
                        result.error("delete_request", "系统拒绝了删除请求，原图保留", null)
                    }
                }
            } catch (_: Exception) {
                owner.runOnUiThread {
                    deleting = null
                    result.error("source", "原图已变更、无法验证或不支持系统相册删除", null)
                }
            }
        }
    }

    fun activityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            CHOOSE -> {
                val reply = picking ?: return false
                picking = null
                if (resultCode != Activity.RESULT_OK || data == null) {
                    reply.success(emptyList<String>())
                    return true
                }
                val chosen = data.clipData?.let { clip ->
                    (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
                } ?: listOfNotNull(data.data)
                if (chosen.size > MAX_BATCH || chosen.any { it.scheme != "content" }) {
                    reply.error("picker", "每次最多选择 30 张图片，且需由系统文件选择器提供", null)
                    return true
                }
                for (uri in chosen.distinct()) selected[UUID.randomUUID().toString()] = uri
                reply.success(selected.keys.toList())
            }
            DELETE -> {
                val reply = deleting ?: return false
                deleting = null
                if (resultCode == Activity.RESULT_OK) {
                    selected.clear()
                    reply.success(true)
                } else {
                    reply.success(false)
                }
            }
            else -> return false
        }
        return true
    }

    private fun run(result: MethodChannel.Result, operation: () -> Any?) {
        executor.execute {
            try {
                val value = operation()
                owner.runOnUiThread { result.success(value) }
            } catch (_: Exception) {
                owner.runOnUiThread { result.error("source", "无法读取图片或超过图库大小限制", null) }
            }
        }
    }

    fun close() {
        selected.clear()
        executor.shutdown()
    }
}
