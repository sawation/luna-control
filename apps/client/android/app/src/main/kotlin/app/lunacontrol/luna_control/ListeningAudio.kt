package app.lunacontrol.luna_control

import android.media.AudioAttributes
import android.media.MediaDataSource
import android.media.MediaPlayer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class ListeningAudio {
    private var player: MediaPlayer? = null
    private var preparing: MethodChannel.Result? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "play" -> {
                val bytes = call.arguments as? ByteArray
                if (bytes == null || bytes.size !in 44..(8 * 1024 * 1024)) {
                    result.error("audio", "Invalid listening audio", null)
                    return
                }
                play(bytes, result)
            }
            "stop" -> {
                stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun play(bytes: ByteArray, result: MethodChannel.Result) {
        stop()
        preparing = result
        try {
            val media = MediaPlayer()
            player = media
            media.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            media.setDataSource(ListeningSource(bytes))
            media.setOnPreparedListener { ready ->
                if (player === ready) {
                    try {
                        ready.start()
                        val pending = preparing
                        preparing = null
                        pending?.success(null)
                    } catch (_: Exception) {
                        stop("Unable to start listening audio")
                    }
                }
            }
            media.setOnCompletionListener { if (player === it) stop() }
            media.setOnErrorListener { failed, _, _ ->
                if (player === failed) stop("Unable to play listening audio")
                true
            }
            media.prepareAsync()
        } catch (_: Exception) {
            stop("Unable to open listening audio")
        }
    }

    fun stop(message: String = "Listening audio stopped") {
        val media = player
        player = null
        val pending = preparing
        preparing = null
        media?.release()
        pending?.error("audio", message, null)
    }

    private class ListeningSource(private val bytes: ByteArray) : MediaDataSource() {
        override fun getSize(): Long = bytes.size.toLong()

        override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
            if (size == 0) return 0
            if (position < 0 || position >= bytes.size) return -1
            val start = position.toInt()
            val count = minOf(size, bytes.size - start)
            bytes.copyInto(buffer, offset, start, start + count)
            return count
        }

        override fun close() = Unit
    }
}
