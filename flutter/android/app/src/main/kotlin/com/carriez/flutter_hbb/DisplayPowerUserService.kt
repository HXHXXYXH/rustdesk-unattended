package com.carriez.flutter_hbb

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.os.IBinder
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.Display
import android.view.InputDevice
import android.view.InputEvent
import android.view.KeyCharacterMap
import android.view.KeyEvent
import androidx.annotation.Keep
import dalvik.system.PathClassLoader
import java.lang.reflect.Method
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess

/**
 * Shizuku UserService running with elevated shell (UID 2000) or root (UID 0) privilege.
 * 1. [P4] Mirrors scrcpy's DisplayControl / SurfaceControl reflection across Android 9-15+
 *    so RustDesk can cut power to the physical screen panel (`POWER_MODE_OFF = 0`) while
 *    keeping the OS awake and virtual display streaming cleanly.
 * 2. [P7] Injects hardware-level KeyEvents via InputManagerGlobal / InputManager (with
 *    setDisplayId(0), FLAG_FROM_SYSTEM, matching downTime, WAIT_FOR_FINISH + /system/bin/input
 *    fallback) AND supports wireless one-shot blind PIN/payment input & lock-screen unlock
 *    (`runBlindInput`) without requiring USB ADB.
 */
@Keep
@SuppressLint("PrivateApi", "BlockedPrivateApi", "SoonBlockedPrivateApi", "DiscouragedPrivateApi")
class DisplayPowerUserService : IDisplayPowerService.Stub {

    @Volatile
    private var cachedInputManager: Any? = null

    @Volatile
    private var cachedInjectMethod: Method? = null

    @Volatile
    private var cachedSetDisplayIdMethod: Method? = null

    @Volatile
    private var setDisplayIdResolved: Boolean = false

    @Volatile
    private var lastKeyDownTime: Long = 0L

    @Keep
    constructor() : super()

    @Keep
    constructor(@Suppress("UNUSED_PARAMETER") context: Context) : super()

    override fun destroy() {
        exitProcess(0)
    }

    override fun getUid(): Int {
        return Process.myUid()
    }

    override fun injectKeyEvent(action: Int, keyCode: Int, metaState: Int): Boolean {
        if (keyCode <= 0) return false
        val now = SystemClock.uptimeMillis()
        val downTime = if (action == KeyEvent.ACTION_DOWN) {
            lastKeyDownTime = now
            now
        } else {
            val prev = lastKeyDownTime
            if (prev > 0L && now - prev < 10_000L) prev else now
        }
        val ok = injectSingleKeyEventInternal(downTime, now, action, keyCode, metaState)
        if (ok) return true

        // Fallback to UID 2000 `/system/bin/input keyevent` on ACTION_DOWN if direct
        // InputManager reflection is blocked on a specific ROM (e.g. HarmonyOS / HyperOS).
        if (action == KeyEvent.ACTION_DOWN && metaState == 0) {
            return execShellInput("keyevent", keyCode.toString())
        }
        return false
    }

    override fun runBlindInput(
        unlockMode: Boolean,
        keyCodes: IntArray?,
        pressEnter: Boolean,
        delayMs: Int
    ): Boolean {
        val codes = keyCodes ?: IntArray(0)
        val clampedDelay = delayMs.coerceIn(0, 400).toLong()
        return try {
            if (unlockMode) {
                // Wake logical screen (KEYCODE_WAKEUP = 224) and swipe up to reveal lock PIN pad.
                if (!injectKeyTap(KeyEvent.KEYCODE_WAKEUP)) {
                    execShellInput("keyevent", "224")
                }
                Thread.sleep(400L)
                execShellInput("swipe", "500", "1800", "500", "600", "300")
                Thread.sleep(500L)
            }

            var allOk = true
            for (idx in codes.indices) {
                val kc = codes[idx]
                if (kc <= 0) continue
                val ok = injectKeyTap(kc) || execShellInput("keyevent", kc.toString())
                if (!ok) {
                    allOk = false
                }
                if (clampedDelay > 0L && idx + 1 < codes.size) {
                    Thread.sleep(clampedDelay)
                }
            }

            if (pressEnter) {
                if (clampedDelay > 0L) {
                    Thread.sleep(80L)
                }
                val okEnter = injectKeyTap(KeyEvent.KEYCODE_ENTER) ||
                    execShellInput("keyevent", KeyEvent.KEYCODE_ENTER.toString())
                if (!okEnter) {
                    allOk = false
                }
            }
            allOk
        } catch (t: Throwable) {
            Log.w(TAG, "runBlindInput(unlock=$unlockMode, len=${codes.size}) error: ${t.message}")
            false
        }
    }

    private fun injectKeyTap(keyCode: Int, metaState: Int = 0): Boolean {
        val downTime = SystemClock.uptimeMillis()
        val downOk = injectSingleKeyEventInternal(
            downTime,
            downTime,
            KeyEvent.ACTION_DOWN,
            keyCode,
            metaState
        )
        if (!downOk) return false
        try {
            Thread.sleep(15L)
        } catch (_: InterruptedException) {
        }
        val upTime = SystemClock.uptimeMillis()
        return injectSingleKeyEventInternal(
            downTime,
            upTime,
            KeyEvent.ACTION_UP,
            keyCode,
            metaState
        )
    }

    private fun injectSingleKeyEventInternal(
        downTime: Long,
        eventTime: Long,
        action: Int,
        keyCode: Int,
        metaState: Int
    ): Boolean {
        return try {
            val pair = ensureInputManager() ?: return false
            val event = KeyEvent(
                downTime,
                eventTime,
                action,
                keyCode,
                0,
                metaState,
                KeyCharacterMap.VIRTUAL_KEYBOARD,
                0,
                KeyEvent.FLAG_FROM_SYSTEM,
                InputDevice.SOURCE_KEYBOARD
            )
            applyDefaultDisplayId(event)
            // Mode 2 = INJECT_INPUT_EVENT_MODE_WAIT_FOR_FINISH (matches `/system/bin/input`).
            val okSync = try {
                (pair.second.invoke(pair.first, event, INJECT_MODE_WAIT_FOR_FINISH) as? Boolean)
                    ?: false
            } catch (_: Throwable) {
                false
            }
            if (okSync) return true
            (pair.second.invoke(pair.first, event, INJECT_MODE_ASYNC) as? Boolean) ?: false
        } catch (t: Throwable) {
            Log.w(TAG, "injectSingleKeyEventInternal(action=$action, keyCode=$keyCode) failed: ${t.message}")
            false
        }
    }

    private fun applyDefaultDisplayId(event: InputEvent) {
        if (!setDisplayIdResolved) {
            setDisplayIdResolved = true
            cachedSetDisplayIdMethod = try {
                InputEvent::class.java.getMethod("setDisplayId", java.lang.Integer.TYPE)
            } catch (_: Throwable) {
                null
            }
        }
        try {
            cachedSetDisplayIdMethod?.invoke(event, Display.DEFAULT_DISPLAY)
        } catch (_: Throwable) {
        }
    }

    private fun execShellInput(vararg args: String): Boolean {
        return try {
            val cmd = ArrayList<String>(args.size + 1)
            cmd.add("/system/bin/input")
            for (a in args) cmd.add(a)
            val proc = ProcessBuilder(cmd).redirectErrorStream(true).start()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val finished = proc.waitFor(4, TimeUnit.SECONDS)
                if (!finished) {
                    proc.destroyForcibly()
                    false
                } else {
                    proc.exitValue() == 0
                }
            } else {
                proc.waitFor() == 0
            }
        } catch (t: Throwable) {
            Log.w(TAG, "execShellInput failed: ${t.message}")
            false
        }
    }

    private fun ensureInputManager(): Pair<Any, Method>? {
        val mgr = cachedInputManager
        val method = cachedInjectMethod
        if (mgr != null && method != null) return Pair(mgr, method)

        // Android 14+ (API 34+) moved getInstance() to InputManagerGlobal.
        val classNames = if (Build.VERSION.SDK_INT >= 34) {
            listOf(
                "android.hardware.input.InputManagerGlobal",
                "android.hardware.input.InputManager"
            )
        } else {
            listOf(
                "android.hardware.input.InputManager",
                "android.hardware.input.InputManagerGlobal"
            )
        }
        for (clsName in classNames) {
            try {
                val cls = Class.forName(clsName)
                val getInstance = cls.getMethod("getInstance")
                val instance = getInstance.invoke(null) ?: continue
                val inject = cls.getMethod(
                    "injectInputEvent",
                    InputEvent::class.java,
                    java.lang.Integer.TYPE
                )
                cachedInputManager = instance
                cachedInjectMethod = inject
                return Pair(instance, inject)
            } catch (_: Throwable) {
            }
        }
        return null
    }

    override fun setDisplayPowerMode(mode: Int): Boolean {
        return try {
            val surfaceControl = Class.forName("android.view.SurfaceControl")
            val setPowerMethod = surfaceControl.getMethod(
                "setDisplayPowerMode",
                IBinder::class.java,
                java.lang.Integer.TYPE
            )
            val tokens = getPhysicalDisplayTokens(surfaceControl)
            if (tokens.isEmpty()) {
                Log.w(TAG, "No physical display token found on SDK ${Build.VERSION.SDK_INT}")
                return false
            }
            var ok = false
            for (token in tokens) {
                try {
                    setPowerMethod.invoke(null, token, mode)
                    ok = true
                } catch (t: Throwable) {
                    Log.w(TAG, "setDisplayPowerMode($mode) failed for token: ${t.message}")
                }
            }
            ok
        } catch (t: Throwable) {
            Log.e(TAG, "setDisplayPowerMode($mode) error: ${t.message}", t)
            false
        }
    }

    private fun getPhysicalDisplayTokens(surfaceControl: Class<*>): List<IBinder> {
        val tokens = mutableListOf<IBinder>()

        // 1. Android 14+ (API 34+): com.android.server.display.DisplayControl in services.jar
        if (Build.VERSION.SDK_INT >= 34) {
            try {
                val displayControl = loadDisplayControlClass()
                if (displayControl != null) {
                    val getIds = displayControl.getMethod("getPhysicalDisplayIds")
                    val getToken = displayControl.getMethod(
                        "getPhysicalDisplayToken",
                        java.lang.Long.TYPE
                    )
                    val ids = getIds.invoke(null) as? LongArray
                    if (ids != null && ids.isNotEmpty()) {
                        for (id in ids) {
                            (getToken.invoke(null, id) as? IBinder)?.let { tokens.add(it) }
                        }
                    }
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Android 14+ DisplayControl reflection failed: ${t.message}")
            }
            if (tokens.isNotEmpty()) return tokens
        }

        // 2. Android 10-13 (API 29-33): SurfaceControl.getPhysicalDisplayIds / getInternalDisplayToken
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val getIds = surfaceControl.getMethod("getPhysicalDisplayIds")
                val getToken = surfaceControl.getMethod(
                    "getPhysicalDisplayToken",
                    java.lang.Long.TYPE
                )
                val ids = getIds.invoke(null) as? LongArray
                if (ids != null && ids.isNotEmpty()) {
                    for (id in ids) {
                        (getToken.invoke(null, id) as? IBinder)?.let { tokens.add(it) }
                    }
                }
            } catch (_: Throwable) {
            }
            if (tokens.isNotEmpty()) return tokens

            try {
                val getInternal = surfaceControl.getMethod("getInternalDisplayToken")
                (getInternal.invoke(null) as? IBinder)?.let { tokens.add(it) }
            } catch (_: Throwable) {
            }
            if (tokens.isNotEmpty()) return tokens
        }

        // 3. Android 9 (API 28) fallback: SurfaceControl.getBuiltInDisplay(0)
        try {
            val getBuiltIn = surfaceControl.getMethod("getBuiltInDisplay", java.lang.Integer.TYPE)
            (getBuiltIn.invoke(null, 0) as? IBinder)?.let { tokens.add(it) }
        } catch (_: Throwable) {
        }

        return tokens
    }

    private fun loadDisplayControlClass(): Class<*>? {
        // Preferred scrcpy trick: com.android.internal.os.ClassLoaderFactory
        try {
            val factory = Class.forName("com.android.internal.os.ClassLoaderFactory")
            val create = factory.getDeclaredMethod(
                "createClassLoader",
                String::class.java,
                String::class.java,
                String::class.java,
                ClassLoader::class.java,
                java.lang.Integer.TYPE,
                java.lang.Boolean.TYPE,
                String::class.java
            )
            val cl = create.invoke(
                null,
                "/system/framework/services.jar",
                null,
                null,
                ClassLoader.getSystemClassLoader(),
                0,
                true,
                null
            ) as? ClassLoader
            if (cl != null) {
                return cl.loadClass("com.android.server.display.DisplayControl")
            }
        } catch (_: Throwable) {
        }

        // Fallback 1: PathClassLoader
        try {
            val cl = PathClassLoader(
                "/system/framework/services.jar",
                ClassLoader.getSystemClassLoader()
            )
            return cl.loadClass("com.android.server.display.DisplayControl")
        } catch (_: Throwable) {
        }

        // Fallback 2: direct Class.forName
        return try {
            Class.forName("com.android.server.display.DisplayControl")
        } catch (_: Throwable) {
            null
        }
    }

    companion object {
        private const val TAG = "DisplayPowerUserSvc"
        private const val INJECT_MODE_ASYNC = 0
        private const val INJECT_MODE_WAIT_FOR_FINISH = 2
    }
}
