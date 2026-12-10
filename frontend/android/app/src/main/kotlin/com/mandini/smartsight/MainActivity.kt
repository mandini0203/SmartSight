package com.mandini.smartsight

import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val encoder = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val inference = Executors.newSingleThreadExecutor()
    private val detectors = HashMap<String, OnDeviceDetector>()
    private val sound = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smartsight/frames")
            .setMethodCallHandler { call, result ->
                if (call.method != "encode") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                encoder.execute {
                    try {
                        val jpeg = encode(call)
                        main.post { result.success(jpeg) }
                    } catch (e: Exception) {
                        main.post { result.error("encode_failed", e.message, null) }
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smartsight/on_device")
            .setMethodCallHandler(::onDevice)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "smartsight/earcon")
            .setMethodCallHandler { call, result ->
                if (call.method != "play") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                sound.execute {
                    try {
                        Earcons.play(call.argument<String>("name")!!)
                        main.post { result.success(null) }
                    } catch (e: Exception) {
                        main.post { result.error("earcon_failed", e.message, null) }
                    }
                }
            }
    }

    /** On-device models for offline mode: "load" once, then "detect". */
    private fun onDevice(call: MethodCall, result: MethodChannel.Result) {
        inference.execute {
            try {
                val reply: Any = when (call.method) {
                    "load" -> {
                        val name = call.argument<String>("name")!!
                        val asset = call.argument<String>("asset")!!
                        val detector = detectors.getOrPut(name) { OnDeviceDetector(assets, asset) }
                        mapOf("classes" to detector.classCount)
                    }
                    "detect" -> {
                        val name = call.argument<String>("name")!!
                        val detector = detectors[name] ?: throw IllegalStateException("Model $name is not loaded.")
                        detector.detect(
                            call.argument<ByteArray>("jpeg")!!,
                            call.argument<Double>("confidence")!!.toFloat(),
                            call.argument<Double>("iou")!!.toFloat(),
                            call.argument<Int>("maxResults")!!,
                        )
                    }
                    else -> {
                        main.post { result.notImplemented() }
                        return@execute
                    }
                }
                main.post { result.success(reply) }
            } catch (e: Throwable) {
                main.post { result.error("on_device_failed", e.message ?: e.toString(), null) }
            }
        }
    }

    override fun onDestroy() {
        inference.execute { detectors.values.forEach { it.close() }; detectors.clear() }
        inference.shutdown()
        encoder.shutdown()
        sound.shutdown()
        super.onDestroy()
    }

    /** Shrinks a YUV_420_888 camera frame by a whole factor, turns it upright and compresses it. */
    private fun encode(call: MethodCall): ByteArray {
        val y = call.argument<ByteArray>("y")!!
        val u = call.argument<ByteArray>("u")!!
        val v = call.argument<ByteArray>("v")!!
        val yStride = call.argument<Int>("yStride")!!
        val uvStride = call.argument<Int>("uvStride")!!
        val uvStep = call.argument<Int>("uvPixelStride")!!
        val width = call.argument<Int>("width")!!
        val height = call.argument<Int>("height")!!
        val rotation = call.argument<Int>("rotation")!!
        val maxSide = call.argument<Int>("maxSide")!!
        val quality = call.argument<Int>("quality")!!

        val f = maxOf(1, maxOf(width, height) / maxSide)
        val w = (width / f) and 1.inv()
        val h = (height / f) and 1.inv()
        val swap = rotation == 90 || rotation == 270
        val ow = if (swap) h else w
        val oh = if (swap) w else h
        val out = ByteArray(ow * oh * 3 / 2)

        for (row in 0 until h) {
            for (col in 0 until w) {
                var sum = 0
                for (dy in 0 until f) {
                    var p = (row * f + dy) * yStride + col * f
                    for (dx in 0 until f) sum += y[p++].toInt() and 0xFF
                }
                out[target(row, col, w, h, ow, rotation)] = (sum / (f * f)).toByte()
            }
        }
        val base = ow * oh
        val cw = w / 2
        val ch = h / 2
        val ocw = ow / 2
        for (row in 0 until ch) {
            for (col in 0 until cw) {
                val p = row * f * uvStride + col * f * uvStep
                val q = base + 2 * target(row, col, cw, ch, ocw, rotation)
                // The last chroma byte can be missing from a semi-planar buffer.
                out[q] = v[minOf(p, v.size - 1)]
                out[q + 1] = u[minOf(p, u.size - 1)]
            }
        }
        val stream = ByteArrayOutputStream(base / 4)
        YuvImage(out, ImageFormat.NV21, ow, oh, null).compressToJpeg(Rect(0, 0, ow, oh), quality, stream)
        return stream.toByteArray()
    }

    private fun target(row: Int, col: Int, w: Int, h: Int, ow: Int, rotation: Int): Int = when (rotation) {
        90 -> col * ow + (h - 1 - row)
        180 -> (h - 1 - row) * ow + (w - 1 - col)
        270 -> (w - 1 - col) * ow + row
        else -> row * ow + col
    }
}
