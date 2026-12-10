package com.mandini.smartsight

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import io.flutter.FlutterInjector
import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Runs a YOLOv8 detector exported to TensorFlow Lite on the phone.
 *
 * Input: one RGB image, letterboxed to the model's square size with grey
 * padding (as Ultralytics does), values 0..1. Output: (4 + classes) x anchors,
 * boxes as centre x, centre y, width, height. Ultralytics' TFLite export
 * gives them as fractions of the input size; pixel outputs are handled too.
 */
class OnDeviceDetector(assets: AssetManager, asset: String) {
    private val interpreter: Interpreter
    private val size: Int
    private val classes: Int
    private val anchors: Int
    private val transposed: Boolean
    private val input: ByteBuffer
    private val output: Array<Array<FloatArray>>
    private val pixels: IntArray

    init {
        val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
        val bytes = assets.open(key).use { it.readBytes() }
        val model = ByteBuffer.allocateDirect(bytes.size).order(ByteOrder.nativeOrder()).put(bytes)
        model.rewind()
        interpreter = Interpreter(model, Interpreter.Options().setNumThreads(4))
        val inShape = interpreter.getInputTensor(0).shape() // 1, size, size, 3
        size = inShape[1]
        val outShape = interpreter.getOutputTensor(0).shape() // 1, 4 + classes, anchors
        transposed = outShape[1] > outShape[2]
        val features = if (transposed) outShape[2] else outShape[1]
        anchors = if (transposed) outShape[1] else outShape[2]
        classes = features - 4
        input = ByteBuffer.allocateDirect(size * size * 3 * 4).order(ByteOrder.nativeOrder())
        output = Array(1) { Array(outShape[1]) { FloatArray(outShape[2]) } }
        pixels = IntArray(size * size)
    }

    val classCount: Int get() = classes

    fun close() = interpreter.close()

    /** Returns width, height, milliseconds and rows of class, confidence, x1, y1, x2, y2 in image pixels. */
    @Synchronized
    fun detect(jpeg: ByteArray, confidence: Float, iou: Float, maxResults: Int): Map<String, Any> {
        val start = System.nanoTime()
        val image = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
            ?: throw IllegalArgumentException("The image could not be decoded.")
        val w = image.width
        val h = image.height
        val scale = minOf(size.toFloat() / w, size.toFloat() / h)
        val nw = Math.round(w * scale)
        val nh = Math.round(h * scale)
        val padX = (size - nw) / 2
        val padY = (size - nh) / 2

        val boxed = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        Canvas(boxed).apply {
            drawColor(Color.rgb(114, 114, 114))
            drawBitmap(image, null, Rect(padX, padY, padX + nw, padY + nh), Paint(Paint.FILTER_BITMAP_FLAG))
        }
        image.recycle()
        boxed.getPixels(pixels, 0, size, 0, 0, size, size)
        boxed.recycle()
        input.rewind()
        for (p in pixels) {
            input.putFloat(((p shr 16) and 0xFF) / 255f)
            input.putFloat(((p shr 8) and 0xFF) / 255f)
            input.putFloat((p and 0xFF) / 255f)
        }
        input.rewind()
        interpreter.run(input, output)

        val out = output[0]
        fun at(feature: Int, anchor: Int) = if (transposed) out[anchor][feature] else out[feature][anchor]
        // Fractions of the input or pixels: decided from the largest box centre.
        var maxCoord = 0f
        for (a in 0 until anchors) maxCoord = maxOf(maxCoord, at(0, a), at(1, a))
        val unit = if (maxCoord <= 2f) size.toFloat() else 1f

        val found = ArrayList<FloatArray>()
        for (a in 0 until anchors) {
            var best = 0
            var score = at(4, a)
            for (c in 1 until classes) {
                val s = at(4 + c, a)
                if (s > score) {
                    score = s
                    best = c
                }
            }
            if (score < confidence) continue
            val cx = at(0, a) * unit
            val cy = at(1, a) * unit
            val bw = at(2, a) * unit
            val bh = at(3, a) * unit
            val x1 = ((cx - bw / 2 - padX) / scale).coerceIn(0f, w.toFloat())
            val y1 = ((cy - bh / 2 - padY) / scale).coerceIn(0f, h.toFloat())
            val x2 = ((cx + bw / 2 - padX) / scale).coerceIn(0f, w.toFloat())
            val y2 = ((cy + bh / 2 - padY) / scale).coerceIn(0f, h.toFloat())
            if (x2 - x1 < 1 || y2 - y1 < 1) continue
            found.add(floatArrayOf(best.toFloat(), score, x1, y1, x2, y2))
        }
        val kept = nonMaxSuppression(found, iou, maxResults)
        val ms = (System.nanoTime() - start) / 1e6
        return mapOf(
            "width" to w,
            "height" to h,
            "ms" to ms,
            "detections" to kept.map { row -> row.map { it.toDouble() } },
        )
    }

    /** Per-class suppression, as Ultralytics does by default. */
    private fun nonMaxSuppression(boxes: List<FloatArray>, iou: Float, maxResults: Int): List<FloatArray> {
        val kept = ArrayList<FloatArray>()
        for (b in boxes.sortedByDescending { it[1] }) {
            if (kept.size >= maxResults) break
            if (kept.none { it[0] == b[0] && overlap(it, b) > iou }) kept.add(b)
        }
        return kept
    }

    private fun overlap(a: FloatArray, b: FloatArray): Float {
        val w = minOf(a[4], b[4]) - maxOf(a[2], b[2])
        val h = minOf(a[5], b[5]) - maxOf(a[3], b[3])
        if (w <= 0 || h <= 0) return 0f
        val inter = w * h
        val union = (a[4] - a[2]) * (a[5] - a[3]) + (b[4] - b[2]) * (b[5] - b[3]) - inter
        return if (union > 0) inter / union else 0f
    }
}
