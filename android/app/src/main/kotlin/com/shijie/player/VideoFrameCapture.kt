package com.shijie.player

import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.Handler
import android.os.HandlerThread
import android.view.PixelCopy
import android.view.Surface
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

internal object VideoFrameCapture {
    private val worker = Handler(HandlerThread("VideoFrameCapture").apply { start() }.looper)

    fun copy(
        surface: Surface,
        width: Int,
        height: Int,
        rotation: Int,
        maxEdge: Int,
        png: Boolean,
        complete: (ByteArray?) -> Unit,
    ) {
        worker.post {
            val scale = minOf(1.0, maxEdge.toDouble() / max(width, height))
            val bitmap = runCatching {
                Bitmap.createBitmap(
                    max(1, (width * scale).roundToInt()),
                    max(1, (height * scale).roundToInt()),
                    Bitmap.Config.ARGB_8888,
                )
            }.getOrNull() ?: return@post complete(null)
            try {
                PixelCopy.request(surface, bitmap, { status ->
                    val bytes = runCatching {
                        if (status == PixelCopy.SUCCESS) encode(bitmap, rotation, png) else null
                    }.getOrNull()
                    bitmap.recycle()
                    complete(bytes)
                }, worker)
            } catch (_: IllegalArgumentException) {
                bitmap.recycle()
                complete(null)
            }
        }
    }

    private fun encode(bitmap: Bitmap, rotation: Int, png: Boolean): ByteArray? {
        val frame = if (rotation == 0) bitmap else Bitmap.createBitmap(
            bitmap, 0, 0, bitmap.width, bitmap.height,
            Matrix().apply { setRotate(rotation.toFloat()) }, true,
        )
        try {
            val output = ByteArrayOutputStream()
            val format = if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
            return if (frame.compress(format, 90, output)) output.toByteArray() else null
        } finally {
            if (frame !== bitmap) frame.recycle()
        }
    }
}
