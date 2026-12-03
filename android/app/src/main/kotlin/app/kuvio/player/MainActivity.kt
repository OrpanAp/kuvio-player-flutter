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
