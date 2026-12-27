package com.carriez.flutter_hbb

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import rikka.shizuku.Shizuku
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Coordinates Android remote-session privacy protection (P4) and Shizuku hardware keyboard
 * injection (P7):
 *  1. Tracks active incoming interactive session IDs (`activeSessions`) so multiple simultaneous
 *     controllers never disrupt each other when one controller disconnects.
 *  2. When Shizuku is running, authorized, and enabled by user: uses DisplayPowerUserService
 *     (UID 2000/0) to invoke SurfaceControl.setDisplayPowerMode(POWER_MODE_OFF = 0) for true
 *     physical screen-off + touch panel power-down.
 *  3. Automatic graceful fallback (when Shizuku is inactive/unauthorized/unsupported by ROM):
 *     attaches a 1x1 non-touchable transparent overlay with `screenBrightness = 0.004f` to dim
 *     the physical backlight without affecting MediaProjection capture or Accessibility input.
 *  4. [P7] Hardware keyboard injection via DisplayPowerUserService.injectKeyEvent (UID 2000)
 *     so PC keyboard & numpad input works natively on FLAG_SECURE lock screen PIN pads,
 *     Alipay/WeChat/bank payment keypads, and Android 13-15 screens without InputConnection.
 */
object AndroidPrivacyHelper {
    private const val TAG = "AndroidPrivacyHelper"
    private const val PREFS_NAME = "rustdesk_custom_privacy"
    private const val KEY_SHIZUKU_ENABLED = "shizuku_screen_off_enabled"
    const val SHIZUKU_PERMISSION_REQUEST_CODE = 42071

    private const val POWER_MODE_OFF = 0
    private const val POWER_MODE_NORMAL = 2

    private val mainHandler = Handler(Looper.getMainLooper())
    private val blindInputExecutor = Executors.newSingleThreadExecutor()
    private val activeSessions: MutableSet<String> = Collections.synchronizedSet(mutableSetOf())
    private val bindLock = Any()
    private var dimOverlayView: View? = null

    @Volatile
    private var powerService: IDisplayPowerService? = null

    @Volatile
    private var isBinding: Boolean = false

    @Volatile
    private var bindLatch: CountDownLatch? = null

    @Volatile
    private var pendingPowerMode: Int? = null

    @Volatile
    private var boundArgs: Shizuku.UserServiceArgs? = null

    @Volatile
    private var appContextRef: Context? = null

    private val virtualKeyMap: KeyCharacterMap? by lazy {
        try {
            KeyCharacterMap.load(KeyCharacterMap.VIRTUAL_KEYBOARD)
        } catch (_: Throwable) {
            null
        }
    }

    private val serviceConnection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            val svc = if (binder != null && binder.pingBinder()) {
                IDisplayPowerService.Stub.asInterface(binder)
            } else {
                null
            }
            synchronized(bindLock) {
                isBinding = false
                powerService = svc
                bindLatch?.countDown()
                bindLatch = null
            }
            val mode = pendingPowerMode
            pendingPowerMode = null
            if (svc != null && mode != null) {
                try {
                    val ok = svc.setDisplayPowerMode(mode)
                    Log.i(TAG, "Shizuku setDisplayPowerMode($mode) => $ok (uid=${svc.uid})")
                    if (ok && mode == POWER_MODE_OFF) {
                        appContextRef?.let { removeDimOverlay(it) }
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "Shizuku setDisplayPowerMode($mode) failed: ${t.message}")
                }
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            synchronized(bindLock) {
                isBinding = false
                powerService = null
                bindLatch?.countDown()
                bindLatch = null
            }
        }
    }

    fun isShizukuRunning(): Boolean {
        return try {
            Shizuku.pingBinder()
        } catch (_: Throwable) {
            false
        }
    }

    fun isShizukuGranted(): Boolean {
        return try {
            if (!Shizuku.pingBinder()) return false
            if (Shizuku.isPreV11()) return false
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        } catch (_: Throwable) {
            false
        }
    }

    fun isShizukuScreenOffEnabled(context: Context): Boolean {
        val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return prefs.getBoolean(KEY_SHIZUKU_ENABLED, true)
    }

    fun setShizukuScreenOffEnabled(context: Context, enabled: Boolean) {
        val appCtx = context.applicationContext
        appContextRef = appCtx
        val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putBoolean(KEY_SHIZUKU_ENABLED, enabled).apply()

        // Sync live session cleanly if a remote session is currently active
        if (activeSessions.isNotEmpty()) {
            if (enabled && isShizukuGranted()) {
                applyShizukuPowerMode(appCtx, POWER_MODE_OFF)
            } else if (!enabled) {
                pendingPowerMode = null
                val svc = powerService
                if (svc != null) {
                    try {
                        svc.setDisplayPowerMode(POWER_MODE_NORMAL)
                    } catch (t: Throwable) {
                        Log.w(TAG, "Restore POWER_MODE_NORMAL on toggle off failed: ${t.message}")
                    }
                }
                attachDimOverlay(appCtx)
            }
        }
    }

    fun requestShizukuPermission(): Boolean {
        return try {
            if (!Shizuku.pingBinder() || Shizuku.isPreV11()) return false
            if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) return true
            if (Shizuku.shouldShowRequestPermissionRationale()) {
                Log.i(TAG, "User previously denied Shizuku permission")
            }
            Shizuku.requestPermission(SHIZUKU_PERMISSION_REQUEST_CODE)
            true
        } catch (t: Throwable) {
            Log.w(TAG, "requestShizukuPermission error: ${t.message}")
            false
        }
    }

    fun getStatusMap(context: Context): Map<String, Any> {
        val running = isShizukuRunning()
        val granted = running && isShizukuGranted()
        val enabled = isShizukuScreenOffEnabled(context)
        return mapOf(
            "running" to running,
            "granted" to granted,
            "enabled" to enabled,
            "activeSessions" to activeSessions.size
        )
    }

    fun enterPrivacyMode(context: Context, sessionId: String = "default") {
        val appCtx = context.applicationContext
        appContextRef = appCtx
        activeSessions.add(sessionId.ifEmpty { "default" })

        // Always apply zero-latency ultra-dim backlight fallback first; if Shizuku succeeds in
        // powering off the physical panel, the dim overlay is removed automatically.
        attachDimOverlay(appCtx)

        if (isShizukuGranted()) {
            if (isShizukuScreenOffEnabled(appCtx)) {
                applyShizukuPowerMode(appCtx, POWER_MODE_OFF)
            } else {
                // Pre-bind UserService even when screen-off is paused so [P7] hardware keyboard
                // injection has 0ms latency on lock screen & payment keypads.
                ensureServiceBound(appCtx, null)
            }
        }
    }

    fun exitPrivacyMode(context: Context, keepScreenOff: Boolean, sessionId: String? = null) {
        val appCtx = context.applicationContext
        if (sessionId.isNullOrEmpty()) {
            activeSessions.clear()
        } else {
            activeSessions.remove(sessionId)
            if (activeSessions.isNotEmpty()) {
                Log.d(
                    TAG,
                    "Keeping privacy mode active: ${activeSessions.size} other remote session(s) remain"
                )
                return
            }
        }

        removeDimOverlay(appCtx)
        pendingPowerMode = null

        val svc = powerService
        if (!keepScreenOff && svc != null) {
            try {
                svc.setDisplayPowerMode(POWER_MODE_NORMAL)
            } catch (t: Throwable) {
                Log.w(TAG, "Restore POWER_MODE_NORMAL failed: ${t.message}")
            }
        }
        unbindShizukuService()
    }

    /**
     * [P7] Normalize Numpad keycodes to primary digit/enter keycodes so PIN pads and
     * Alipay/WeChat/bank payment keypads accept right-hand PC numpad input reliably.
     */
    private fun normalizeKeyCode(keyCode: Int): Int {
        return when (keyCode) {
            KeyEvent.KEYCODE_NUMPAD_0 -> KeyEvent.KEYCODE_0
            KeyEvent.KEYCODE_NUMPAD_1 -> KeyEvent.KEYCODE_1
            KeyEvent.KEYCODE_NUMPAD_2 -> KeyEvent.KEYCODE_2
            KeyEvent.KEYCODE_NUMPAD_3 -> KeyEvent.KEYCODE_3
            KeyEvent.KEYCODE_NUMPAD_4 -> KeyEvent.KEYCODE_4
            KeyEvent.KEYCODE_NUMPAD_5 -> KeyEvent.KEYCODE_5
            KeyEvent.KEYCODE_NUMPAD_6 -> KeyEvent.KEYCODE_6
            KeyEvent.KEYCODE_NUMPAD_7 -> KeyEvent.KEYCODE_7
            KeyEvent.KEYCODE_NUMPAD_8 -> KeyEvent.KEYCODE_8
            KeyEvent.KEYCODE_NUMPAD_9 -> KeyEvent.KEYCODE_9
            KeyEvent.KEYCODE_NUMPAD_ENTER -> KeyEvent.KEYCODE_ENTER
            KeyEvent.KEYCODE_NUMPAD_DOT -> KeyEvent.KEYCODE_PERIOD
            KeyEvent.KEYCODE_NUMPAD_SUBTRACT -> KeyEvent.KEYCODE_MINUS
            KeyEvent.KEYCODE_NUMPAD_ADD -> KeyEvent.KEYCODE_PLUS
            KeyEvent.KEYCODE_NUMPAD_DIVIDE -> KeyEvent.KEYCODE_SLASH
            KeyEvent.KEYCODE_NUMPAD_MULTIPLY -> KeyEvent.KEYCODE_STAR
            else -> keyCode
        }
    }

    /**
     * [P7] Inject a single hardware KeyEvent through Shizuku UserService (UID 2000).
     */
    fun injectKeyEvent(context: Context, action: Int, keyCode: Int, metaState: Int): Boolean {
        val normalized = normalizeKeyCode(keyCode)
        if (normalized <= 0 || !isShizukuGranted()) return false
        val svc = getOrBindService(context.applicationContext) ?: return false
        return try {
            svc.injectKeyEvent(action, normalized, metaState)
        } catch (t: Throwable) {
            Log.w(TAG, "Shizuku injectKeyEvent($action, $normalized) failed: ${t.message}")
            powerService = null
            false
        }
    }

    /**
     * [P7] Convert pure printable ASCII text into hardware KeyEvents and inject via Shizuku.
     */
    fun injectAsciiText(context: Context, text: String): Boolean {
        if (text.isEmpty() || !isShizukuGranted()) return false
        val kcm = virtualKeyMap ?: return false
        val events = kcm.getEvents(text.toCharArray()) ?: return false
        if (events.isEmpty()) return false
        val svc = getOrBindService(context.applicationContext) ?: return false
        return try {
            var allOk = true
            for (ev in events) {
                val ok = svc.injectKeyEvent(ev.action, normalizeKeyCode(ev.keyCode), ev.metaState)
                if (!ok) {
                    allOk = false
                    break
                }
            }
            allOk
        } catch (t: Throwable) {
            Log.w(TAG, "Shizuku injectAsciiText failed: ${t.message}")
            powerService = null
            false
        }
    }

    /**
     * [P7] Wireless blind PIN/payment input & lock-screen wake+swipe+unlock via Shizuku
     * (UID 2000). Runs asynchronously on a single background worker so Rust FFI / UI threads
     * never block, and never logs any keyCodes or secrets.
     */
    fun runBlindInputAsync(
        context: Context,
        unlockMode: Boolean,
        keyCodes: IntArray,
        pressEnter: Boolean,
        delayMs: Int
    ): Boolean {
        if (!isShizukuGranted()) {
            Log.w(TAG, "runBlindInputAsync ignored: Shizuku not running or not granted")
            return false
        }
        val appCtx = context.applicationContext
        val normalized = IntArray(keyCodes.size) { idx -> normalizeKeyCode(keyCodes[idx]) }
        val safeDelay = delayMs.coerceIn(0, 400)
        blindInputExecutor.execute {
            try {
                val svc = getOrBindService(appCtx, waitMs = 1200L)
                if (svc == null) {
                    Log.w(TAG, "runBlindInputAsync: failed to bind DisplayPowerUserService")
                    return@execute
                }
                val ok = svc.runBlindInput(unlockMode, normalized, pressEnter, safeDelay)
                Log.i(TAG, "Shizuku runBlindInput(unlock=$unlockMode, len=${normalized.size}) => $ok")
            } catch (t: Throwable) {
                Log.w(TAG, "Shizuku runBlindInput failed: ${t.message}")
                powerService = null
            } finally {
                normalized.fill(0)
            }
        }
        return true
    }

    private fun getOrBindService(appCtx: Context, waitMs: Long = 350L): IDisplayPowerService? {
        val cached = powerService
        if (cached != null && cached.asBinder().pingBinder()) {
            return cached
        }
        val latch = ensureServiceBound(appCtx, null)
        // Never block the Android UI main thread; Rust FFI key callbacks & blindInputExecutor run off-main.
        if (latch != null && Looper.myLooper() != Looper.getMainLooper()) {
            try {
                latch.await(waitMs, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
            }
        }
        val ready = powerService
        return if (ready != null && ready.asBinder().pingBinder()) ready else null
    }

    private fun ensureServiceBound(context: Context, mode: Int?): CountDownLatch? {
        synchronized(bindLock) {
            if (mode != null) {
                pendingPowerMode = mode
            }
            val cached = powerService
            if (cached != null && cached.asBinder().pingBinder()) {
                return null
            }
            if (isBinding) {
                return bindLatch
            }
            val latch = CountDownLatch(1)
            bindLatch = latch
            try {
                val args = Shizuku.UserServiceArgs(
                    ComponentName(context.packageName, DisplayPowerUserService::class.java.name)
                )
                    .tag("rustdesk_display_power")
                    .daemon(false)
                    .processNameSuffix("display_power")
                    .debuggable(false)
                    .version(3)
                boundArgs = args
                isBinding = true
                Shizuku.bindUserService(args, serviceConnection)
                return latch
            } catch (t: Throwable) {
                isBinding = false
                bindLatch = null
                if (mode != null) pendingPowerMode = null
                Log.w(TAG, "Shizuku.bindUserService failed: ${t.message}")
                return null
            }
        }
    }

    private fun applyShizukuPowerMode(context: Context, mode: Int) {
        val svc = powerService
        if (svc != null && svc.asBinder().pingBinder()) {
            try {
                val ok = svc.setDisplayPowerMode(mode)
                Log.i(TAG, "Shizuku setDisplayPowerMode($mode) => $ok")
                if (ok && mode == POWER_MODE_OFF) {
                    removeDimOverlay(context)
                }
                return
            } catch (t: Throwable) {
                Log.w(TAG, "Cached Shizuku service call failed, rebinding: ${t.message}")
                powerService = null
            }
        }
        ensureServiceBound(context, mode)
    }

    private fun unbindShizukuService() {
        val args: Shizuku.UserServiceArgs?
        synchronized(bindLock) {
            args = boundArgs
            boundArgs = null
            powerService = null
            isBinding = false
            bindLatch?.countDown()
            bindLatch = null
        }
        if (args == null) return
        try {
            if (isShizukuRunning()) {
                Shizuku.unbindUserService(args, serviceConnection, true)
            }
        } catch (_: Throwable) {
        }
    }

    private fun attachDimOverlay(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(context)) {
            return
        }
        mainHandler.post {
            if (dimOverlayView != null) return@post
            try {
                val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                } else {
                    @Suppress("DEPRECATION")
                    WindowManager.LayoutParams.TYPE_PHONE
                }
                val lp = WindowManager.LayoutParams(
                    1,
                    1,
                    type,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP or Gravity.START
                    screenBrightness = 0.004f
                }
                val view = View(context)
                wm.addView(view, lp)
                dimOverlayView = view
                Log.d(TAG, "Ultra-dim anti-peeking overlay attached")
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to attach ultra-dim overlay: ${t.message}")
            }
        }
    }

    private fun removeDimOverlay(context: Context) {
        mainHandler.post {
            val view = dimOverlayView ?: return@post
            dimOverlayView = null
            try {
                val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.removeViewImmediate(view)
                Log.d(TAG, "Ultra-dim anti-peeking overlay removed")
            } catch (t: Throwable) {
                Log.w(TAG, "Failed to remove ultra-dim overlay: ${t.message}")
            }
        }
    }
}
