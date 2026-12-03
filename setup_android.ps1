# ---------------------------------------------------------------
#  setup_android.ps1  -  one-time Android setup for my_player
#  Run it INSIDE the my_player folder:
#     powershell -ExecutionPolicy Bypass -File .\setup_android.ps1
#  It is safe to run more than once. Backups go to .\setup_backup
# ---------------------------------------------------------------
$ErrorActionPreference = 'Stop'

$manifestRel = 'android\app\src\main\AndroidManifest.xml'
if (-not (Test-Path $manifestRel)) {
    Write-Host 'ERROR: run this inside your my_player project folder.' -ForegroundColor Red
    exit 1
}
$manifest = (Resolve-Path $manifestRel).Path

New-Item -ItemType Directory -Force -Path 'setup_backup' | Out-Null
Copy-Item $manifest 'setup_backup\AndroidManifest.xml.bak' -Force

$xml = [System.IO.File]::ReadAllText($manifest)

# ---- 1) permissions (added only if missing) ----
$perms = @(
    'android.permission.READ_MEDIA_VIDEO',
    'android.permission.READ_MEDIA_AUDIO',
    'android.permission.INTERNET',
    'android.permission.WAKE_LOCK',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK',
    'android.permission.POST_NOTIFICATIONS'
)
$manifestTag = [regex]'(<manifest[^>]*>)'
foreach ($p in $perms) {
    if ($xml -notmatch [regex]::Escape($p)) {
        $line = '    <uses-permission android:name="' + $p + '"/>'
        $xml = $manifestTag.Replace($xml, { param($m) $m.Groups[1].Value + "`r`n" + $line }, 1)
        Write-Host "added permission: $p"
    }
}
if ($xml -notmatch 'READ_EXTERNAL_STORAGE') {
    $line = '    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>'
    $xml = $manifestTag.Replace($xml, { param($m) $m.Groups[1].Value + "`r`n" + $line }, 1)
    Write-Host 'added permission: READ_EXTERNAL_STORAGE'
}

# ---- 2) notification service + media button receiver ----
if ($xml -notmatch 'com\.ryanheise\.audioservice\.AudioService') {
    $svc = @'
        <service android:name="com.ryanheise.audioservice.AudioService"
            android:foregroundServiceType="mediaPlayback"
            android:exported="true">
            <intent-filter>
                <action android:name="android.media.browse.MediaBrowserService" />
            </intent-filter>
        </service>
        <receiver android:name="com.ryanheise.audioservice.MediaButtonReceiver"
            android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MEDIA_BUTTON" />
            </intent-filter>
        </receiver>
'@
    $xml = $xml.Replace('</application>', $svc + "`r`n    </application>")
    Write-Host 'added: notification service and media button receiver'
}

# ---- 3) floating window (picture-in-picture) ----
if ($xml -notmatch 'supportsPictureInPicture') {
    $xml = $xml.Replace('<activity', '<activity android:supportsPictureInPicture="true"')
    Write-Host 'added: floating window support'
}

# ---- 3b) turn off Impeller: it can draw video upside-down after a 180 degree screen turn ----
if ($xml -notmatch 'EnableImpeller') {
    $meta = '        <meta-data android:name="io.flutter.embedding.android.EnableImpeller" android:value="false" />'
    $xml = $xml.Replace('</application>', $meta + "`r`n    </application>")
    Write-Host 'added: Impeller off'
}

[System.IO.File]::WriteAllText($manifest, $xml)

# ---- 4) MainActivity.kt ----
$kt = Get-ChildItem -Path 'android\app\src\main' -Recurse -Filter 'MainActivity.kt' | Select-Object -First 1
if (-not $kt) {
    Write-Host 'ERROR: MainActivity.kt not found (is the project using Java?). Tell me and I will adapt.' -ForegroundColor Red
    exit 1
}
Copy-Item $kt.FullName 'setup_backup\MainActivity.kt.bak' -Force
$pkgLine = Get-Content $kt.FullName | Where-Object { $_ -match '^\s*package\s+' } | Select-Object -First 1

$body = @'
import android.app.PictureInPictureParams
import android.content.Context
import android.content.res.Configuration
import android.media.AudioManager
import android.os.Build
import android.provider.Settings
import android.util.Rational
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Extends AudioServiceActivity so the notification controls work, and
// adds volume / brightness / floating-window helpers for the player.
class MainActivity : AudioServiceActivity() {
    private var channel: MethodChannel? = null
    private var autoPip = false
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
                "setAutoPip" -> {
                    autoPip = call.arguments as Boolean
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun enterPip() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational(16, 9))
                .build()
            enterPictureInPictureMode(params)
        }
    }

    // Pressing Home while a video plays -> floating window
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPip) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pip", isInPictureInPictureMode)
    }
}
'@

[System.IO.File]::WriteAllText($kt.FullName, $pkgLine + "`r`n`r`n" + $body)
Write-Host "rewrote: $($kt.FullName)"

# prove the new code really is in the file
$check = Select-String -Path $kt.FullName -Pattern 'getRotation','setOrientation','startOrient' | ForEach-Object { $_.Pattern } | Sort-Object -Unique
if ($check.Count -ge 3) {
    Write-Host 'OK: MainActivity.kt now has getRotation + setOrientation + startOrient' -ForegroundColor Green
} else {
    Write-Host 'PROBLEM: new code is NOT in MainActivity.kt - tell me this line' -ForegroundColor Red
}

Write-Host ''
Write-Host '--- check: these lines must show up below ---' -ForegroundColor Cyan
Select-String -Path $manifest -Pattern 'uses-permission|AudioService|MediaButtonReceiver|supportsPictureInPicture' | ForEach-Object { $_.Line.Trim() }
Write-Host ''
Write-Host 'Done. Now run:  flutter clean   then   flutter pub get   then   flutter run   (full rebuild, NOT hot reload)' -ForegroundColor Green
