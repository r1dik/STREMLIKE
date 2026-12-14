package com.stremlike.stream_player

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.speech.RecognizerIntent
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The few things the Dart side can't do itself: tell a TV from a phone,
 * open links, show notifications, and install app updates.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var launchPayload: String? = null
    private var multicastLock: android.net.wifi.WifiManager.MulticastLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        launchPayload = intent?.getStringExtra(EXTRA_PAYLOAD)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "streamplayer/device")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "info" -> result.success(
                        mapOf(
                            "tv" to isTv(),
                            "files" to filesDir.absolutePath,
                            "cache" to cacheDir.absolutePath,
                            "videos" to (getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: filesDir).absolutePath,
                            "sdk" to Build.VERSION.SDK_INT,
                            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                        )
                    )
                    "openUrl" -> {
                        val i = Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")))
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }
                    "backgroundAlerts" -> {
                        AlertsJobService.configure(
                            this,
                            call.argument<Boolean>("enabled") ?: false,
                            call.argument<String>("url") ?: "",
                            call.argument<String>("token") ?: "",
                            call.argument<Int>("profile") ?: 1,
                            call.argument<String>("key") ?: "",
                        )
                        if (call.argument<Boolean>("enabled") == true) AlertsJobService.checkSoon(this)
                        result.success(true)
                    }
                    "notify" -> {
                        notify(
                            call.argument<Int>("id") ?: 1,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("body") ?: "",
                            call.argument<String>("payload"),
                        )
                        result.success(true)
                    }
                    "askNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 7)
                        }
                        result.success(true)
                    }
                    "canInstall" -> result.success(
                        if (Build.VERSION.SDK_INT >= 26) packageManager.canRequestPackageInstalls() else true
                    )
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            val i = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(i)
                        }
                        result.success(true)
                    }
                    "installApk" -> {
                        installApk(call.argument<String>("path")!!)
                        result.success(true)
                    }
                    "pipReady" -> {
                        pipReady = call.argument<Boolean>("ready") ?: false
                        if (Build.VERSION.SDK_INT >= 26 && !isTv()) {
                            try {
                                setPictureInPictureParams(pipParams())
                            } catch (_: Exception) {
                            }
                        }
                        result.success(true)
                    }
                    "canListen" -> result.success(
                        packageManager.queryIntentActivities(
                            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH), 0
                        ).isNotEmpty()
                    )
                    "listen" -> {
                        // Android's own speech-to-text screen; the answer comes back below.
                        pendingListen?.success(null)
                        pendingListen = result
                        val i = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                        i.putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_WEB_SEARCH)
                        i.putExtra(RecognizerIntent.EXTRA_PROMPT, "Say a movie or show")
                        i.putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(i, LISTEN_REQUEST)
                        } catch (e: Exception) {
                            pendingListen = null
                            result.success(null)
                        }
                    }
                    "multicast" -> {
                        // Finding TVs to cast to: let Wi-Fi hand this app
                        // multicast answers while it looks.
                        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as android.net.wifi.WifiManager
                        if (call.argument<Boolean>("on") == true) {
                            if (multicastLock == null) {
                                multicastLock = wifi.createMulticastLock("cast").apply { setReferenceCounted(false) }
                            }
                            multicastLock?.acquire()
                        } else {
                            multicastLock?.release()
                        }
                        result.success(true)
                    }
                    "frameRate" -> {
                        // 0 = back to the TV's normal rate (a moment later, so
                        // the next episode can keep the same rate without a
                        // second blank screen).
                        val fps = call.argument<Double>("fps") ?: 0.0
                        result.success(if (fps > 0) matchFrameRate(fps) else { resetFrameRateSoon(); null })
                    }
                    "takeLaunchPayload" -> {
                        result.success(launchPayload)
                        launchPayload = null
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("failed", e.message, null)
            }
        }
    }

    private var pendingListen: MethodChannel.Result? = null

    @Deprecated("Uses the simple activity result call")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == LISTEN_REQUEST) {
            val heard = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
            pendingListen?.success(if (resultCode == RESULT_OK) heard else null)
            pendingListen = null
        }
    }

    // ---- picture-in-picture (phones): keep playing in a small window ----
    private var pipReady = false

    private fun pipParams(): PictureInPictureParams {
        val b = PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9))
        if (Build.VERSION.SDK_INT >= 31) {
            b.setAutoEnterEnabled(pipReady)
            b.setSeamlessResizeEnabled(true)
        }
        return b.build()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Android 12+ enters by itself (auto-enter); older versions need this.
        if (pipReady && Build.VERSION.SDK_INT in 26..30 && !isTv()) {
            try {
                enterPictureInPictureMode(pipParams())
            } catch (_: Exception) {
            }
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pipChanged", isInPictureInPictureMode)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == ACTION_INSTALL_STATUS) {
            handleInstallStatus(intent)
            return
        }
        intent.getStringExtra(EXTRA_PAYLOAD)?.let { channel?.invokeMethod("notificationTap", it) }
    }

    // ---- frame rate matching (TV): 24 Hz for 24 fps films and so on ----
    private val frameRateHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val resetFrameRate = Runnable { wantedModeId = 0; setDisplayMode(0) }
    /** The mode the player asked for (0 = none), asked again on coming back. */
    private var wantedModeId = 0

    @Suppress("DEPRECATION")
    private fun currentDisplay(): android.view.Display? =
        if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay

    /**
     * Asks for the display mode with the same resolution whose refresh rate
     * fits [fps] (equal, or a whole multiple). Keeps the current mode when it
     * already fits or nothing does. Returns the rate in use afterwards, or
     * null when nothing changed. Fire TV only follows this with "Match
     * Original Frame Rate" on in its Display settings.
     */
    private fun matchFrameRate(fps: Double): Double? {
        frameRateHandler.removeCallbacks(resetFrameRate)
        if (Build.VERSION.SDK_INT < 23) return null
        val d = currentDisplay() ?: return null
        val cur = d.mode
        fun fits(rate: Float): Int? {
            for (k in 1..5) {
                val want = fps * k
                // 23.976 and 24 are different rates; allow only rounding.
                if (Math.abs(rate - want) <= 0.01 * k) return k
            }
            return null
        }
        if (fits(cur.refreshRate) != null) {
            wantedModeId = if (window.attributes.preferredDisplayModeId != 0) cur.modeId else 0
            return cur.refreshRate.toDouble()
        }
        val best = d.supportedModes
            .filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
            .mapNotNull { m -> fits(m.refreshRate)?.let { k -> m to k } }
            .minByOrNull { it.second }
            ?.first
        if (best == null) {
            // Nothing fits: the TV's normal rate (not the last video's).
            wantedModeId = 0
            setDisplayMode(0)
            return null
        }
        wantedModeId = best.modeId
        setDisplayMode(best.modeId)
        return best.refreshRate.toDouble()
    }

    private fun resetFrameRateSoon() {
        frameRateHandler.removeCallbacks(resetFrameRate)
        frameRateHandler.postDelayed(resetFrameRate, 8000)
    }

    private fun setDisplayMode(id: Int) {
        if (Build.VERSION.SDK_INT < 23) return
        val attrs = window.attributes
        if (attrs.preferredDisplayModeId == id) return
        attrs.preferredDisplayModeId = id
        window.attributes = attrs
    }

    override fun onPause() {
        super.onPause()
        // Leaving the app: give the TV its own rate back.
        frameRateHandler.removeCallbacks(resetFrameRate)
        setDisplayMode(0)
    }

    override fun onResume() {
        super.onResume()
        if (wantedModeId != 0) setDisplayMode(wantedModeId)
    }

    private fun isTv(): Boolean {
        val ui = getSystemService(Context.UI_MODE_SERVICE) as UiModeManager
        return ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature("amazon.hardware.fire_tv") ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    private fun notify(id: Int, title: String, body: String, payload: String?) =
        Notifier.show(this, id, title, body, payload)

    /** Installs an update with Android's package installer (asks to confirm). */
    private fun installApk(path: String) {
        val file = File(path)
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            file.inputStream().use { input ->
                session.openWrite("update.apk", 0, file.length()).use { out ->
                    input.copyTo(out)
                    session.fsync(out)
                }
            }
            val status = Intent(this, MainActivity::class.java)
            status.action = ACTION_INSTALL_STATUS
            status.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val pi = PendingIntent.getActivity(this, sessionId, status, flags)
            session.commit(pi.intentSender)
        }
    }

    private fun handleInstallStatus(intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -999)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (confirm != null) {
                    confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(confirm)
                }
            }
            PackageInstaller.STATUS_SUCCESS -> channel?.invokeMethod("installResult", "installed")
            else -> {
                val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: "error $status"
                channel?.invokeMethod("installResult", "failed: $msg")
            }
        }
    }

    companion object {
        private const val EXTRA_PAYLOAD = "payload"
        private const val LISTEN_REQUEST = 9001
        private const val ACTION_INSTALL_STATUS = "com.stremlike.stream_player.INSTALL_STATUS"
    }
}
