package app.kuvio.player

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

// Reads the audio of a file in the background and measures how strong each
// pitch range is (32 bands, low to high). The app asks for "the bands at
// playback position X" about 25 times a second and draws them as curves.
// No microphone / recording permission is needed: it decodes the file itself.
class SpectrumEngine {
    class Frame(val ms: Long, val bands: ByteArray)

    private val bandCount = 32
    private val lock = Object()
    private val frames = ArrayList<Frame>()
    @Volatile private var wanted = 0L // playback position the app asked for
    @Volatile private var token = 0 // changes when the old worker must stop

    fun start(path: String, positionMs: Long) {
        val my = ++token
        synchronized(lock) { frames.clear() }
        wanted = positionMs
        val t = Thread {
            try {
                decode(path, positionMs, my)
            } catch (e: Throwable) {
                // unsupported audio format: the app falls back to a soft animation
            }
        }
        t.name = "spectrum"
        t.isDaemon = true
        t.start()
    }

    fun stop() {
        token++
        synchronized(lock) { frames.clear() }
    }

    // The 32 bands (0..255) for this playback position, or null if not ready.
    fun get(positionMs: Long): ByteArray? {
        wanted = positionMs
        synchronized(lock) {
            if (frames.isEmpty()) return null
            var best = -1
            for (i in frames.indices) {
                if (frames[i].ms <= positionMs) best = i else break
            }
            if (best < 0) return null
            val chosen = frames[best]
            if (best > 3) frames.subList(0, best - 2).clear() // forget the past
            if (positionMs - chosen.ms > 1500) return null // too old: position jumped
            return chosen.bands
        }
    }

    private fun decode(path: String, startMs: Long, my: Int) {
        val ex = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            ex.setDataSource(path)
            var track = -1
            var fmt: MediaFormat? = null
            for (i in 0 until ex.trackCount) {
                val f = ex.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    track = i
                    fmt = f
                    break
                }
            }
            if (track < 0 || fmt == null) return
            ex.selectTrack(track)
            ex.seekTo(startMs * 1000L, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val mime = fmt.getString(MediaFormat.KEY_MIME) ?: return
            val c = MediaCodec.createDecoderByType(mime)
            codec = c
            c.configure(fmt, null, null, 0)
            c.start()

            val n = 2048
            val window = DoubleArray(n) { 0.5 - 0.5 * cos(2.0 * PI * it / (n - 1)) } // Hann
            val ring = FloatArray(n)
            var ringPos = 0
            var total = 0L
            val re = DoubleArray(n)
            val im = DoubleArray(n)

            var sampleRate = if (fmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 44100
            var channels = if (fmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT) else 2
            var isFloat = false
            var hop = max(256, sampleRate / 30)
            var sinceHop = 0
            var latestMs = startMs

            val info = MediaCodec.BufferInfo()
            var inputDone = false

            while (my == token) {
                // do not decode far ahead of what is being played
                if (latestMs - wanted > 1800) {
                    Thread.sleep(30)
                    continue
                }
                if (!inputDone) {
                    val ii = c.dequeueInputBuffer(4000)
                    if (ii >= 0) {
                        val ib = c.getInputBuffer(ii)
                        val size = if (ib == null) -1 else ex.readSampleData(ib, 0)
                        if (size < 0) {
                            c.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            c.queueInputBuffer(ii, 0, size, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val oi = c.dequeueOutputBuffer(info, 4000)
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val of = c.outputFormat
                    if (of.containsKey(MediaFormat.KEY_SAMPLE_RATE)) sampleRate = of.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    if (of.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) channels = of.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    isFloat = Build.VERSION.SDK_INT >= 24 &&
                        of.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        of.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    hop = max(256, sampleRate / 30)
                } else if (oi >= 0) {
                    val ob = c.getOutputBuffer(oi)
                    if (ob != null && info.size > 0 && channels > 0) {
                        ob.position(info.offset)
                        ob.limit(info.offset + info.size)
                        ob.order(ByteOrder.nativeOrder())
                        val frameCount: Int
                        val sb = if (!isFloat) ob.asShortBuffer() else null
                        val fb = if (isFloat) ob.asFloatBuffer() else null
                        frameCount = (if (sb != null) sb.remaining() else fb!!.remaining()) / channels
                        for (k in 0 until frameCount) {
                            var sum = 0f
                            for (ch in 0 until channels) {
                                sum += if (sb != null) sb.get() / 32768f else fb!!.get()
                            }
                            ring[ringPos] = sum / channels
                            ringPos = (ringPos + 1) % n
                            total++
                            sinceHop++
                            if (sinceHop >= hop && total >= n) {
                                sinceHop = 0
                                val ms = info.presentationTimeUs / 1000L + (k * 1000L) / sampleRate
                                latestMs = ms
                                if (ms >= startMs - 150) {
                                    for (q in 0 until n) {
                                        re[q] = ring[(ringPos + q) % n] * window[q]
                                        im[q] = 0.0
                                    }
                                    fft(re, im)
                                    val bands = bandsOf(re, im, sampleRate)
                                    synchronized(lock) {
                                        if (my == token) {
                                            frames.add(Frame(ms, bands))
                                            if (frames.size > 220) frames.subList(0, 20).clear()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    c.releaseOutputBuffer(oi, false)
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) return
                }
            }
        } finally {
            try { codec?.stop() } catch (e: Throwable) {}
            try { codec?.release() } catch (e: Throwable) {}
            try { ex.release() } catch (e: Throwable) {}
        }
    }

    // 32 log-spaced bands from 40 Hz upward, as bytes 0..255
    private fun bandsOf(re: DoubleArray, im: DoubleArray, sampleRate: Int): ByteArray {
        val n = re.size
        val df = sampleRate.toDouble() / n
        val fLo = 40.0
        val fHi = min(16000.0, sampleRate / 2.0 * 0.95)
        val out = ByteArray(bandCount)
        for (b in 0 until bandCount) {
            val f0 = fLo * (fHi / fLo).pow(b.toDouble() / bandCount)
            val f1 = fLo * (fHi / fLo).pow((b + 1).toDouble() / bandCount)
            val lo = max(1, (f0 / df).toInt())
            val hi = max(lo, min(n / 2 - 1, (f1 / df).toInt()))
            var peak = 0.0
            for (k in lo..hi) {
                val m = sqrt(re[k] * re[k] + im[k] * im[k]) * 4.0 / n
                if (m > peak) peak = m
            }
            var db = 20.0 * log10(max(peak, 1e-6))
            val fc = sqrt(f0 * f1)
            if (fc > 250.0) db += 2.5 * (ln(fc / 250.0) / ln(2.0)) // lift the quiet highs
            val v = ((db + 78.0) / 60.0).coerceIn(0.0, 1.0)
            out[b] = (v * 255.0).toInt().toByte()
        }
        return out
    }

    private fun fft(re: DoubleArray, im: DoubleArray) {
        val n = re.size
        var j = 0
        for (i in 1 until n) {
            var bit = n shr 1
            while ((j and bit) != 0) {
                j = j xor bit
                bit = bit shr 1
            }
            j = j xor bit
            if (i < j) {
                val tr = re[i]; re[i] = re[j]; re[j] = tr
                val ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var len = 2
        while (len <= n) {
            val ang = -2.0 * PI / len
            val wr = cos(ang)
            val wi = sin(ang)
            var i = 0
            while (i < n) {
                var cr = 1.0
                var ci = 0.0
                val half = len / 2
                for (k in 0 until half) {
                    val ur = re[i + k]
                    val ui = im[i + k]
                    val xr = re[i + k + half]
                    val xi = im[i + k + half]
                    val vr = xr * cr - xi * ci
                    val vi = xr * ci + xi * cr
                    re[i + k] = ur + vr
                    im[i + k] = ui + vi
                    re[i + k + half] = ur - vr
                    im[i + k + half] = ui - vi
                    val ncr = cr * wr - ci * wi
                    ci = cr * wi + ci * wr
                    cr = ncr
                }
                i += len
            }
            len = len shl 1
        }
    }
}
