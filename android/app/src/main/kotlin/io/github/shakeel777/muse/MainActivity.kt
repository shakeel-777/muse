package io.github.shakeel777.muse

import android.Manifest
import android.content.pm.PackageManager
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    companion object {
        private const val CHANNEL_NAME = "io.github.shakeel777.muse/native_audio"
        private const val REQ_AUDIO_PERMISSION = 47891
        private const val REQ_NOTIFICATION_PERMISSION = 47892
    }

    private var equalizer: Equalizer? = null
    private var bassBoost: BassBoost? = null

    private var pendingAudioPermResult: MethodChannel.Result? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getEqInfo" -> handleGetEqInfo(result)
                    "setEqEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        try {
                            ensureEffects()
                            equalizer?.enabled = enabled
                            try {
                                bassBoost?.enabled = enabled
                            } catch (_: Throwable) {}
                            result.success(equalizer != null)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "applyPreset" -> {
                        val levels = call.argument<List<Int>>("levels") ?: emptyList()
                        val bass = (call.argument<Int>("bass") ?: 0).coerceIn(0, 1000)
                        try {
                            ensureEffects()
                            val eq = equalizer
                            if (eq != null) {
                                val bands = eq.numberOfBands.toInt()
                                val range = eq.bandLevelRange
                                if (range.size >= 2) {
                                    val minL = range[0].toInt()
                                    val maxL = range[1].toInt()
                                    for (i in 0 until minOf(bands, levels.size)) {
                                        val clamped = levels[i].coerceIn(minL, maxL)
                                        eq.setBandLevel(i.toShort(), clamped.toShort())
                                    }
                                }
                            }
                            try {
                                bassBoost?.let { bb ->
                                    if (bb.strengthSupported) {
                                        bb.setStrength(bass.toShort())
                                    }
                                }
                            } catch (_: Throwable) {}
                            result.success(eq != null)
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                    "requestAudioPermission" -> handleAudioPermission(result)
                    "requestNotificationPermission" -> handleNotificationPermission(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun ensureEffects() {
        if (equalizer == null) {
            try {
                equalizer = Equalizer(0, 0)
            } catch (_: Throwable) {
                equalizer = null
            }
        }
        if (bassBoost == null) {
            try {
                bassBoost = BassBoost(0, 0)
            } catch (_: Throwable) {
                bassBoost = null
            }
        }
    }

    private fun handleGetEqInfo(result: MethodChannel.Result) {
        try {
            ensureEffects()
            val eq = equalizer
            if (eq == null) {
                result.success(mapOf("supported" to false))
                return
            }
            val bands = eq.numberOfBands.toInt()
            val range = eq.bandLevelRange
            if (bands <= 0 || range.size < 2) {
                result.success(mapOf("supported" to false))
                return
            }
            val freqs = mutableListOf<Int>()
            val levels = mutableListOf<Int>()
            for (i in 0 until bands) {
                freqs.add(eq.getCenterFreq(i.toShort()) / 1000)
                levels.add(eq.getBandLevel(i.toShort()).toInt())
            }
            val bass = try {
                bassBoost?.roundedStrength?.toInt() ?: 0
            } catch (_: Throwable) {
                0
            }
            result.success(
                mapOf(
                    "supported" to true,
                    "enabled" to eq.enabled,
                    "minLevel" to range[0].toInt(),
                    "maxLevel" to range[1].toInt(),
                    "bandFreqsHz" to freqs,
                    "bandLevels" to levels,
                    "bassStrength" to bass
                )
            )
        } catch (_: Throwable) {
            result.success(mapOf("supported" to false))
        }
    }

    private fun handleAudioPermission(result: MethodChannel.Result) {
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        if (ContextCompat.checkSelfPermission(this, perm) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingAudioPermResult?.let {
            try {
                it.success(false)
            } catch (_: Throwable) {}
        }
        pendingAudioPermResult = result
        ActivityCompat.requestPermissions(this, arrayOf(perm), REQ_AUDIO_PERMISSION)
    }

    private fun handleNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val perm = Manifest.permission.POST_NOTIFICATIONS
        if (ContextCompat.checkSelfPermission(this, perm) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingNotifPermResult?.let {
            try {
                it.success(false)
            } catch (_: Throwable) {}
        }
        pendingNotifPermResult = result
        ActivityCompat.requestPermissions(this, arrayOf(perm), REQ_NOTIFICATION_PERMISSION)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQ_AUDIO_PERMISSION -> {
                val res = pendingAudioPermResult
                pendingAudioPermResult = null
                try {
                    res?.success(granted)
                } catch (_: Throwable) {}
            }
            REQ_NOTIFICATION_PERMISSION -> {
                val res = pendingNotifPermResult
                pendingNotifPermResult = null
                try {
                    res?.success(granted)
                } catch (_: Throwable) {}
            }
        }
    }

    override fun onDestroy() {
        pendingAudioPermResult?.let { try { it.success(false) } catch (_: Throwable) {} }
        pendingNotifPermResult?.let { try { it.success(false) } catch (_: Throwable) {} }
        pendingAudioPermResult = null
        pendingNotifPermResult = null
        try {
            equalizer?.release()
        } catch (_: Throwable) {}
        try {
            bassBoost?.release()
        } catch (_: Throwable) {}
        equalizer = null
        bassBoost = null
        super.onDestroy()
    }
}
