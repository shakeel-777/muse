package io.github.shakeel777.muse

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Application-scoped native audio bridge so CPU/Wi-Fi wake locks and optional
 * hardware EQ survive Activity destruction while AudioService keeps the cached
 * FlutterEngine playing in the background.
 */
object MuseNativeAudioBridge {
    private const val CHANNEL_NAME = "io.github.shakeel777.muse/native_audio"
    const val REQ_AUDIO_PERMISSION = 47891
    const val REQ_NOTIFICATION_PERMISSION = 47892

    private val eqLock = Any()
    private val wakeLockMonitor = Any()
    private val permLock = Any()

    @Volatile
    private var appContext: Context? = null
    @Volatile
    private var activityRef: WeakReference<MainActivity>? = null

    private var equalizer: Equalizer? = null
    private var bassBoost: BassBoost? = null
    private var lastBassStrength: Int = 0
    private var cpuWakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private var pendingAudioPermResult: MethodChannel.Result? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null

    fun bindActivity(activity: MainActivity) {
        appContext = activity.applicationContext
        activityRef = WeakReference(activity)
    }

    fun attach(activity: MainActivity, flutterEngine: FlutterEngine) {
        bindActivity(activity)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getEqInfo" -> handleGetEqInfo(result)
                    "setEqEnabled" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val ok = synchronized(eqLock) {
                            try {
                                if (enabled) {
                                    ensureEffectsLocked()
                                    equalizer?.enabled = true
                                    try {
                                        bassBoost?.enabled = lastBassStrength > 0
                                    } catch (_: Throwable) {}
                                    equalizer != null
                                } else {
                                    releaseEffectsLocked()
                                    true
                                }
                            } catch (_: Throwable) {
                                false
                            }
                        }
                        result.success(ok)
                    }
                    "applyPreset" -> {
                        val rawLevels = call.argument<List<*>>("levels") ?: emptyList<Any>()
                        val levels = rawLevels.mapNotNull { (it as? Number)?.toInt() }
                        val bass = (call.argument<Number>("bass")?.toInt() ?: 0).coerceIn(0, 1000)
                        val ok = synchronized(eqLock) {
                            try {
                                ensureEffectsLocked()
                                lastBassStrength = bass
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
                                        if (eq?.enabled == true) {
                                            bb.enabled = bass > 0
                                        }
                                    }
                                } catch (_: Throwable) {}
                                eq != null
                            } catch (_: Throwable) {
                                false
                            }
                        }
                        result.success(ok)
                    }
                    "requestAudioPermission" -> handleAudioPermission(result)
                    "requestNotificationPermission" -> handleNotificationPermission(result)
                    "setPlaybackWakeLock" -> {
                        val active = call.argument<Boolean>("active") ?: false
                        result.success(setPlaybackWakeLock(active))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    fun detach(activity: MainActivity) {
        if (activityRef?.get() === activity) {
            activityRef = null
            var audioRes: MethodChannel.Result? = null
            var notifRes: MethodChannel.Result? = null
            synchronized(permLock) {
                audioRes = pendingAudioPermResult
                notifRes = pendingNotifPermResult
                pendingAudioPermResult = null
                pendingNotifPermResult = null
            }
            audioRes?.let { try { it.success(false) } catch (_: Throwable) {} }
            notifRes?.let { try { it.success(false) } catch (_: Throwable) {} }
        }
        // Intentionally do NOT release cpuWakeLock, wifiLock, or active EQ here:
        // AudioService keeps playback alive after Activity.onDestroy().
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray
    ) {
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQ_AUDIO_PERMISSION -> {
                val res = synchronized(permLock) {
                    val r = pendingAudioPermResult
                    pendingAudioPermResult = null
                    r
                }
                try {
                    res?.success(granted)
                } catch (_: Throwable) {}
            }
            REQ_NOTIFICATION_PERMISSION -> {
                val res = synchronized(permLock) {
                    val r = pendingNotifPermResult
                    pendingNotifPermResult = null
                    r
                }
                try {
                    res?.success(granted)
                } catch (_: Throwable) {}
            }
        }
    }

    private fun ensureEffectsLocked() {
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

    private fun releaseEffectsLocked() {
        try {
            equalizer?.enabled = false
            equalizer?.release()
        } catch (_: Throwable) {}
        try {
            bassBoost?.enabled = false
            bassBoost?.release()
        } catch (_: Throwable) {}
        equalizer = null
        bassBoost = null
    }

    private fun handleGetEqInfo(result: MethodChannel.Result) {
        val payload = synchronized(eqLock) {
            try {
                ensureEffectsLocked()
                val eq = equalizer
                if (eq == null) {
                    mapOf("supported" to false)
                } else {
                    val bands = eq.numberOfBands.toInt()
                    val range = eq.bandLevelRange
                    if (bands <= 0 || range.size < 2) {
                        mapOf("supported" to false)
                    } else {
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
                        mapOf(
                            "supported" to true,
                            "enabled" to eq.enabled,
                            "minLevel" to range[0].toInt(),
                            "maxLevel" to range[1].toInt(),
                            "bandFreqsHz" to freqs,
                            "bandLevels" to levels,
                            "bassStrength" to bass
                        )
                    }
                }
            } catch (_: Throwable) {
                mapOf("supported" to false)
            }
        }
        result.success(payload)
    }

    private fun handleAudioPermission(result: MethodChannel.Result) {
        val ctx = appContext
        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        if (ctx != null &&
            ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            result.success(false)
            return
        }
        val prev = synchronized(permLock) {
            val old = pendingAudioPermResult
            pendingAudioPermResult = result
            old
        }
        prev?.let {
            try {
                it.success(false)
            } catch (_: Throwable) {}
        }
        try {
            ActivityCompat.requestPermissions(act, arrayOf(perm), REQ_AUDIO_PERMISSION)
        } catch (_: Throwable) {
            val failed = synchronized(permLock) {
                val cur = pendingAudioPermResult
                if (cur === result) {
                    pendingAudioPermResult = null
                    cur
                } else {
                    null
                }
            }
            try {
                failed?.success(false)
            } catch (_: Throwable) {}
        }
    }

    private fun handleNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val ctx = appContext
        val perm = Manifest.permission.POST_NOTIFICATIONS
        if (ctx != null &&
            ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        val act = activityRef?.get()
        if (act == null || act.isFinishing || act.isDestroyed) {
            result.success(false)
            return
        }
        val prev = synchronized(permLock) {
            val old = pendingNotifPermResult
            pendingNotifPermResult = result
            old
        }
        prev?.let {
            try {
                it.success(false)
            } catch (_: Throwable) {}
        }
        try {
            ActivityCompat.requestPermissions(act, arrayOf(perm), REQ_NOTIFICATION_PERMISSION)
        } catch (_: Throwable) {
            val failed = synchronized(permLock) {
                val cur = pendingNotifPermResult
                if (cur === result) {
                    pendingNotifPermResult = null
                    cur
                } else {
                    null
                }
            }
            try {
                failed?.success(false)
            } catch (_: Throwable) {}
        }
    }

    private fun setPlaybackWakeLock(active: Boolean): Boolean {
        return synchronized(wakeLockMonitor) {
            val ctx = appContext ?: return@synchronized false
            if (active) {
                var acquired = false
                try {
                    if (cpuWakeLock == null) {
                        val pm = ctx.getSystemService(Context.POWER_SERVICE) as? PowerManager
                        cpuWakeLock = pm?.newWakeLock(
                            PowerManager.PARTIAL_WAKE_LOCK,
                            "Muse::PlaybackWakeLock"
                        )?.apply { setReferenceCounted(false) }
                    }
                    // Refresh bounded 6-hour wake lock so screen-off streaming never sleeps
                    // while preventing unbounded drain if the process is killed externally.
                    cpuWakeLock?.let { wl ->
                        wl.acquire(6L * 60L * 60L * 1000L)
                        acquired = wl.isHeld
                    }
                } catch (_: Throwable) {}
                try {
                    if (wifiLock == null) {
                        val wm = ctx.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                        val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                        } else {
                            @Suppress("DEPRECATION")
                            WifiManager.WIFI_MODE_FULL_HIGH_PERF
                        }
                        wifiLock = wm?.createWifiLock(mode, "Muse::PlaybackWifiLock")?.apply {
                            setReferenceCounted(false)
                        }
                    }
                    if (wifiLock?.isHeld == false) {
                        wifiLock?.acquire()
                    }
                } catch (_: Throwable) {}
                acquired
            } else {
                releasePlaybackWakeLocksLocked()
                true
            }
        }
    }

    private fun releasePlaybackWakeLocksLocked() {
        try {
            if (cpuWakeLock?.isHeld == true) {
                cpuWakeLock?.release()
            }
        } catch (_: Throwable) {}
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (_: Throwable) {}
    }
}

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MuseNativeAudioBridge.attach(this, flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        MuseNativeAudioBridge.bindActivity(this)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        MuseNativeAudioBridge.onRequestPermissionsResult(requestCode, grantResults)
    }

    override fun onDestroy() {
        MuseNativeAudioBridge.detach(this)
        super.onDestroy()
    }
}
