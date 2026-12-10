package com.mandini.smartsight

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin

/**
 * Listening chimes, synthesised so no sound files are needed: two soft bell
 * notes rising (listening starts) or falling (listening ends).
 */
object Earcons {
    private const val RATE = 44100

    private val sounds = mapOf(
        // E5 then B5: bright and short, like an assistant waking up.
        "listen_start" to chime(listOf(659.25, 987.77)),
        // B5 then E5: the same notes going down.
        "listen_end" to chime(listOf(987.77, 659.25)),
    )

    /** Notes 90 ms apart, each a sine with a soft overtone and a quick fade. */
    private fun chime(notes: List<Double>): ShortArray {
        val step = (RATE * 0.09).toInt()
        val ring = (RATE * 0.22).toInt()
        val out = FloatArray(step * (notes.size - 1) + ring)
        notes.forEachIndexed { n, freq ->
            for (i in 0 until ring) {
                val t = i.toDouble() / RATE
                val attack = min(1.0, i / (RATE * 0.004))
                val env = attack * exp(-t * 16)
                val v = sin(2 * PI * freq * t) + 0.25 * sin(4 * PI * freq * t)
                out[n * step + i] += (v * env * 0.32).toFloat()
            }
        }
        return ShortArray(out.size) { (out[it].coerceIn(-1f, 1f) * Short.MAX_VALUE).toInt().toShort() }
    }

    /** Plays a chime and blocks until it has finished. */
    fun play(name: String) {
        val pcm = sounds[name] ?: throw IllegalArgumentException("Unknown sound $name")
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STATIC)
            .setBufferSizeInBytes(pcm.size * 2)
            .build()
        try {
            track.write(pcm, 0, pcm.size)
            track.play()
            Thread.sleep(pcm.size * 1000L / RATE + 20)
        } finally {
            track.release()
        }
    }
}
