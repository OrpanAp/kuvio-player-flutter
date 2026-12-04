package app.kuvio.player

import android.app.PictureInPictureParams
import android.content.Context
import android.content.res.Configuration
import android.media.AudioManager
import android.os.Build
import android.provider.Settings
import android.util.Rational
import android.app.PendingIntent
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.content.IntentFilter
import android.graphics.drawable.Icon
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Extends AudioServiceActivity so the notification controls work, and
// adds volume / brightness / floating-window helpers for the player.
class MainActivity : AudioServiceActivity() {
    private var channel: MethodChannel? = null
    private var autoPip = false
    private val spectrum = SpectrumEngine()
    private var pipPlaying = true
    private var pipReceiver: BroadcastReceiver? = null
    private val pipActionName = "app.kuvio.player.PIP_ACTION"
    private var orientListener: android.view.OrientationEventListener? = null
    private var lastBucket = ""

    // A video/song another app asked us to open (path we can play).
    private var pendingOpen: String? = null
    private val openFds = ArrayList<ParcelFileDescriptor>()

    // Thumbnails and cover art are made on 2 background threads, then saved in cache.
    private val thumbPool = java.util.concurrent.Executors.newFixedThreadPool(2)

    // Let the video use the full screen in BOTH landscape directions.
    // Without this, when the camera notch ends up on the other side
    // (landscape turned the opposite way) Android can letterbox the window.
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val lp = window.attributes
            lp.layoutInDisplayCutoutMode =
                android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            window.attributes = lp
        }
        if (savedInstanceState == null) deliverOpen(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        deliverOpen(intent)
    }

    // ---- Thumbnails (video) and cover art (music) ---------------------------
    private fun cacheFile(kind: String, path: String, w: Int): File {
        val f = File(path)
        val raw = kind + "|" + path + "|" + f.length() + "|" + f.lastModified() + "|" + w
        val sha = MessageDigest.getInstance("SHA-1").digest(raw.toByteArray())
        val name = sha.joinToString("") { "%02x".format(it) }.take(24)
        val dir = File(cacheDir, "thumbs")
        dir.mkdirs()
        return File(dir, "$kind-$name.jpg")
    }

    private fun toJpeg(src: Bitmap, w: Int): ByteArray {
        val tw = Math.min(w, src.width)
        val th = Math.max(1, (tw.toLong() * src.height / src.width).toInt())
        val scaled = if (src.width == tw) src else Bitmap.createScaledBitmap(src, tw, th, true)
        val out = ByteArrayOutputStream()
        scaled.compress(Bitmap.CompressFormat.JPEG, 82, out)
        return out.toByteArray()
    }

    // true when the picture is (almost) all black, e.g. a fade-in at the start
    private fun mostlyBlack(b: Bitmap): Boolean {
        var sum = 0L
        var n = 0
        val sx = Math.max(1, b.width / 12)
        val sy = Math.max(1, b.height / 12)
        var y = 0
        while (y < b.height) {
            var x = 0
            while (x < b.width) {
                val p = b.getPixel(x, y)
                val r = (p shr 16) and 0xff
                val g = (p shr 8) and 0xff
                val bl = p and 0xff
                sum += (r * 3 + g * 6 + bl) / 10
                n++
                x += sx
            }
            y += sy
        }
        return n > 0 && sum / n < 18
    }

    // Picks a frame near 10% of the video; tries other spots if it is black
    // or if Android cannot give a frame at that spot.
    private fun makeVideoThumb(path: String, w: Int): ByteArray? {
        val cache = cacheFile("v", path, w)
        if (cache.exists() && cache.length() > 0) return cache.readBytes()
        val mmr = MediaMetadataRetriever()
        try {
            mmr.setDataSource(path)
            val durMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            // times to try, in microseconds
            val tries = ArrayList<Long>()
            if (durMs > 0) {
                for (f in doubleArrayOf(0.10, 0.25, 0.5, 0.02)) {
                    tries.add((durMs * 1000L * f).toLong())
                }
            }
            for (sec in longArrayOf(5L, 30L, 90L)) tries.add(sec * 1_000_000L)
            tries.add(0L)

            var pick: Bitmap? = null
            var misses = 0
            loop@ for (t in tries) {
                var got: Bitmap? = null
                for (opt in intArrayOf(
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    MediaMetadataRetriever.OPTION_CLOSEST
                )) {
                    got = try {
                        mmr.getFrameAtTime(t, opt)
                    } catch (e: Throwable) {
                        android.util.Log.w("KuvioThumb", "frame error: " + e)
                        null
                    }
                    if (got != null) break
                }
                if (got == null) {
                    misses++
                    if (misses >= 4) break@loop // this phone cannot decode this file
                    continue
                }
                if (pick == null) pick = got
                if (!mostlyBlack(got)) {
                    pick = got
                    break@loop
                }
            }
            val bmp = pick
            if (bmp == null) {
                android.util.Log.w(
                    "KuvioThumb",
                    "no frame for " + path + " (duration " + durMs + " ms)"
                )
                return null
            }
            val bytes = toJpeg(bmp, w)
            cache.writeBytes(bytes)
            return bytes
        } catch (e: Throwable) {
            android.util.Log.w("KuvioThumb", "cannot read " + path + ": " + e)
            return null
        } finally {
            try { mmr.release() } catch (_: Throwable) {}
        }
    }

    private fun storeThumb(path: String, w: Int, data: ByteArray): ByteArray? {
        val bounds = BitmapFactory.Options()
        bounds.inJustDecodeBounds = true
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= w) sample *= 2
        val opts = BitmapFactory.Options()
        opts.inSampleSize = sample
        val bmp = BitmapFactory.decodeByteArray(data, 0, data.size, opts) ?: return null
        val bytes = toJpeg(bmp, w)
        cacheFile("v", path, w).writeBytes(bytes)
        return bytes
    }

    // Cover picture inside the song, or cover.jpg / folder.jpg next to it.
    // A "no picture" answer is remembered too (empty file) so we do not retry.
    private fun makeAudioArt(path: String, w: Int): ByteArray? {
        val cache = cacheFile("a", path, w)
        if (cache.exists()) return if (cache.length() > 0) cache.readBytes() else null
        var raw: ByteArray? = null
        val mmr = MediaMetadataRetriever()
        try {
            mmr.setDataSource(path)
            raw = mmr.embeddedPicture
        } catch (_: Throwable) {
        } finally {
            try { mmr.release() } catch (_: Throwable) {}
        }
        if (raw == null) {
            val names = setOf("cover.jpg", "cover.png", "folder.jpg", "folder.png",
                "album.jpg", "albumart.jpg", "front.jpg")
            val f = File(path).parentFile?.listFiles()
                ?.firstOrNull { it.name.lowercase() in names && it.length() < 8_000_000 }
            if (f != null) raw = f.readBytes()
        }
        val data = raw
        if (data == null) {
            cache.writeBytes(ByteArray(0))
            return null
        }
        val bounds = BitmapFactory.Options()
        bounds.inJustDecodeBounds = true
        BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= w) sample *= 2
        val opts = BitmapFactory.Options()
        opts.inSampleSize = sample
        val bmp = BitmapFactory.decodeByteArray(data, 0, data.size, opts)
        if (bmp == null) {
            cache.writeBytes(ByteArray(0))
            return null
        }
        val bytes = toJpeg(bmp, w)
        cache.writeBytes(bytes)
        return bytes
    }

    // ---- "Open with Kuvio" ------------------------------------------------
    // Turns the address another app gives us into a file path our player can read.
    private fun resolveViewIntent(i: Intent?): String? {
        if (i == null || i.action != Intent.ACTION_VIEW) return null
        val uri: Uri = i.data ?: return null
        try {
            if (uri.scheme == "file") return uri.path
            if (uri.scheme != "content") return null

            var name: String? = null
            contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DATA, OpenableColumns.DISPLAY_NAME),
                null, null, null
            )?.use { c ->
                if (c.moveToFirst()) {
                    val di = c.getColumnIndex(MediaStore.MediaColumns.DATA)
                    if (di >= 0) {
                        val real = c.getString(di)
                        // best case: the real file (keeps its folder name)
                        if (real != null && File(real).canRead()) return real
                    }
                    val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (ni >= 0) name = c.getString(ni)
                }
            }

            // Otherwise: open the file through Android and make a short-named
            // link to it (no copy, so big videos open instantly).
            var fileName = (name ?: uri.lastPathSegment ?: "video")
                .substringAfterLast('/')
                .replace(Regex("[^A-Za-z0-9._ \\-()\\[\\]]"), "_")
            if (!fileName.contains('.')) {
                val ext = MimeTypeMap.getSingleton()
                    .getExtensionFromMimeType(contentResolver.getType(uri))
                fileName += "." + (ext ?: "mp4")
            }
            val pfd = contentResolver.openFileDescriptor(uri, "r") ?: return null
            val dir = File(cacheDir, "open")
            dir.mkdirs()
            dir.listFiles()?.forEach { it.delete() }
            openFds.forEach { try { it.close() } catch (_: Exception) {} }
            openFds.clear()
            openFds.add(pfd)
            val link = File(dir, fileName)
            android.system.Os.symlink("/proc/self/fd/" + pfd.fd, link.absolutePath)
            return link.absolutePath
        } catch (e: Exception) {
            return null
        }
    }

    // Cold start: Dart is not ready yet, so the path waits in pendingOpen and
    // Dart asks for it ("takeOpenFile"). App already open: we tell Dart now.
    private fun deliverOpen(i: Intent?) {
        val p = resolveViewIntent(i) ?: return
        pendingOpen = p
        channel?.invokeMethod("openFile", p, object : MethodChannel.Result {
            override fun success(result: Any?) { pendingOpen = null }
            override fun error(code: String, msg: String?, details: Any?) {}
            override fun notImplemented() {}
        })
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "my_player/system")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            when (call.method) {
                "getVolume" -> {
                    val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    val cur = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                    result.success(if (max > 0) cur.toDouble() / max.toDouble() else 0.0)
                }
                "setVolume" -> {
                    val v = (call.arguments as Number).toDouble()
                    val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                    am.setStreamVolume(AudioManager.STREAM_MUSIC, (v * max).toInt().coerceIn(0, max), 0)
                    result.success(null)
                }
                "getBrightness" -> {
                    val b = window.attributes.screenBrightness
                    if (b >= 0f) {
                        result.success(b.toDouble())
                    } else {
                        val sys = try {
                            Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255.0
                        } catch (e: Exception) {
                            0.5
                        }
                        result.success(sys)
                    }
                }
                "setBrightness" -> {
                    val v = (call.arguments as Number).toFloat().coerceIn(0.02f, 1f)
                    val lp = window.attributes
                    lp.screenBrightness = v
                    window.attributes = lp
                    result.success(null)
                }
                "enterPip" -> {
                    enterPip()
                    result.success(null)
                }
                "setOrientation" -> {
                    requestedOrientation = when (call.arguments as String) {
                        "landscape" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        "portrait" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                        else -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR
                    }
                    result.success(null)
                }
                "getRotation" -> {
                    result.success(windowManager.defaultDisplay.rotation)
                }
                "startOrient" -> {
                    if (orientListener == null) {
                        orientListener = object : android.view.OrientationEventListener(this@MainActivity) {
                            override fun onOrientationChanged(deg: Int) {
                                if (deg == android.view.OrientationEventListener.ORIENTATION_UNKNOWN) return
                                val b = when {
                                    deg <= 40 || deg >= 320 -> "portrait"
                                    deg in 70..110 || deg in 250..290 -> "landscape"
                                    else -> return
                                }
                                if (b != lastBucket) {
                                    lastBucket = b
                                    channel?.invokeMethod("orient", b)
                                }
                            }
                        }
                    }
                    lastBucket = ""
                    if (orientListener!!.canDetectOrientation()) orientListener!!.enable()
                    result.success(null)
                }
                "stopOrient" -> {
                    orientListener?.disable()
                    result.success(null)
                }
                "thumb", "audioArt" -> {
                    val a = call.arguments as List<*>
                    val p = a[0] as String
                    val w = (a[1] as Number).toInt().coerceIn(64, 1024)
                    val isVideo = call.method == "thumb"
                    thumbPool.execute {
                        val bytes: ByteArray? = try {
                            if (isVideo) makeVideoThumb(p, w) else makeAudioArt(p, w)
                        } catch (_: Throwable) {
                            null
                        }
                        runOnUiThread { result.success(bytes) }
                    }
                }
                "thumbStore" -> {
                    // a full-size picture made by the video engine: shrink + save it
                    val a = call.arguments as List<*>
                    val p = a[0] as String
                    val w = (a[1] as Number).toInt().coerceIn(64, 1024)
                    val data = a[2] as ByteArray
                    thumbPool.execute {
                        val bytes: ByteArray? = try {
                            storeThumb(p, w, data)
                        } catch (_: Throwable) {
                            null
                        }
                        runOnUiThread { result.success(bytes) }
                    }
                }
                "takeOpenFile" -> {
                    val p = pendingOpen
                    pendingOpen = null
                    result.success(p)
                }
                "spectrumStart" -> {
                    val a = call.arguments as List<*>
                    spectrum.start(a[0] as String, (a[1] as Number).toLong())
                    result.success(true)
                }
                "spectrumGet" -> {
                    result.success(spectrum.get((call.arguments as Number).toLong()))
                }
                "spectrumStop" -> {
                    spectrum.stop()
                    result.success(null)
                }
                "setPipPlaying" -> {
                    pipPlaying = call.arguments as Boolean
                    refreshPipParams()
                    result.success(null)
                }
                "setAutoPip" -> {
                    autoPip = call.arguments as Boolean
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // Buttons shown inside the floating window: back 10s, play/pause, forward 10s
    @android.annotation.SuppressLint("NewApi")
    private fun pipAction(icon: Int, title: String, code: String, req: Int): RemoteAction {
        val intent = Intent(pipActionName).setPackage(packageName).putExtra("code", code)
        val pi = PendingIntent.getBroadcast(
            this, req, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return RemoteAction(Icon.createWithResource(this, icon), title, title, pi)
    }

    @android.annotation.SuppressLint("NewApi")
    private fun pipParams(): PictureInPictureParams {
        val actions = listOf(
            pipAction(android.R.drawable.ic_media_rew, "Back 10 seconds", "back", 1),
            pipAction(
                if (pipPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (pipPlaying) "Pause" else "Play", "toggle", 2
            ),
            pipAction(android.R.drawable.ic_media_ff, "Forward 10 seconds", "fwd", 3)
        )
        return PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, 9))
            .setActions(actions)
            .build()
    }

    // keep the buttons (and the play/pause icon) up to date, also for auto-PiP
    private fun refreshPipParams() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try { setPictureInPictureParams(pipParams()) } catch (e: Exception) {}
        }
    }

    private fun registerPipReceiver() {
        if (pipReceiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) {
                val code = i?.getStringExtra("code") ?: return
                channel?.invokeMethod("pipAction", code)
            }
        }
        pipReceiver = r
        val f = IntentFilter(pipActionName)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(r, f)
        }
    }

    private fun unregisterPipReceiver() {
        pipReceiver?.let { try { unregisterReceiver(it) } catch (e: Exception) {} }
        pipReceiver = null
    }

    override fun onDestroy() {
        spectrum.stop()
        unregisterPipReceiver()
        super.onDestroy()
    }

    private fun enterPip() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            enterPictureInPictureMode(pipParams())
        }
    }

    // Pressing Home while a video plays -> floating window
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPip) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (isInPictureInPictureMode) registerPipReceiver() else unregisterPipReceiver()
        channel?.invokeMethod("pip", isInPictureInPictureMode)
    }
}
