package com.avpocket.av_pocket

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "av_pocket/system"
    private var multicastLock: WifiManager.MulticastLock? = null
    private var systemChannel: MethodChannel? = null
    private var noisyReceiverRegistered = false

    private val audioNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                runOnUiThread {
                    systemChannel?.invokeMethod("onAudioBecomingNoisy", null)
                }
            }
        }
    }

    private fun resolveDeviceDisplayName(): String {
        val manu = (Build.MANUFACTURER ?: "").trim()
        val model = (Build.MODEL ?: "").trim()
        if (model.isEmpty()) return if (manu.isNotEmpty()) manu else "Android 手机"
        if (manu.isEmpty() || model.lowercase().startsWith(manu.lowercase())) {
            return model
        }
        val prettyManu = manu.replaceFirstChar { it.uppercaseChar() }
        return "$prettyManu $model"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!noisyReceiverRegistered) {
            try {
                val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    registerReceiver(audioNoisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("DEPRECATION")
                    registerReceiver(audioNoisyReceiver, filter)
                }
                noisyReceiverRegistered = true
            } catch (_: Exception) {
            }
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        systemChannel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBrightness" -> {
                        val b = window.attributes.screenBrightness
                        if (b < 0f) {
                            result.success(0.5)
                        } else {
                            result.success(b.toDouble().coerceIn(0.0, 1.0))
                        }
                    }
                    "setBrightness" -> {
                        val value = (call.argument<Double>("value") ?: 0.5).toFloat().coerceIn(0.01f, 1.0f)
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = value
                            window.attributes = lp
                        }
                        result.success(true)
                    }
                    "resetBrightness" -> {
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            window.attributes = lp
                        }
                        result.success(true)
                    }
                    "getVolume" -> {
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val cur = am.getStreamVolume(AudioManager.STREAM_MUSIC)
                        result.success(cur.toDouble() / max.toDouble())
                    }
                    "setVolume" -> {
                        val value = (call.argument<Double>("value") ?: 0.5).coerceIn(0.0, 1.0)
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val target = (value * max).toInt().coerceIn(0, max)
                        am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                        result.success(target.toDouble() / max.toDouble())
                    }
                    "openExternal" -> {
                        val url = call.argument<String>("url") ?: ""
                        val mime = call.argument<String>("mimeType") ?: "video/*"
                        if (url.isEmpty()) {
                            result.error("ARG", "url is empty", null)
                        } else {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(Uri.parse(url), mime)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(Intent.createChooser(intent, "选择外部播放器"))
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("OPEN_ERR", e.message, null)
                            }
                        }
                    }
                    "getAppVersion" -> {
                        try {
                            val info = packageManager.getPackageInfo(packageName, 0)
                            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                info.longVersionCode.toInt()
                            } else {
                                @Suppress("DEPRECATION")
                                info.versionCode
                            }
                            result.success(
                                mapOf(
                                    "versionName" to (info.versionName ?: "1.0.0"),
                                    "versionCode" to code,
                                )
                            )
                        } catch (e: Exception) {
                            result.error("VER_ERR", e.message, null)
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        if (path.isEmpty()) {
                            result.error("ARG", "path is empty", null)
                        } else {
                            try {
                                val file = File(path)
                                if (!file.exists()) {
                                    result.error("NO_FILE", "APK file not found: $path", null)
                                } else {
                                    val uri = FileProvider.getUriForFile(
                                        this,
                                        "$packageName.fileprovider",
                                        file,
                                    )
                                    val intent = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(uri, "application/vnd.android.package-archive")
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    }
                                    startActivity(intent)
                                    result.success(true)
                                }
                            } catch (e: Exception) {
                                result.error("INSTALL_ERR", e.message, null)
                            }
                        }
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        if (url.isEmpty()) {
                            result.error("ARG", "url is empty", null)
                        } else {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("URL_ERR", e.message, null)
                            }
                        }
                    }
                    "acquireMulticastLock" -> {
                        try {
                            if (multicastLock == null) {
                                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                                multicastLock = wm.createMulticastLock("av_pocket_discovery").apply {
                                    setReferenceCounted(false)
                                }
                            }
                            multicastLock?.takeIf { !it.isHeld }?.acquire()
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "releaseMulticastLock" -> {
                        try {
                            multicastLock?.takeIf { it.isHeld }?.release()
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "setPrivacyScreen" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            }
                        }
                        result.success(true)
                    }
                    "getDeviceName" -> {
                        result.success(resolveDeviceDisplayName())
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        if (noisyReceiverRegistered) {
            try {
                unregisterReceiver(audioNoisyReceiver)
            } catch (_: Exception) {
            }
            noisyReceiverRegistered = false
        }
        systemChannel = null
        try {
            multicastLock?.takeIf { it.isHeld }?.release()
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}
