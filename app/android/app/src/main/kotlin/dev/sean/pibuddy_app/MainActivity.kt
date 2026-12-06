package dev.sean.pibuddy_app

import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 触感反馈原生通道 `pibuddy/haptics`,直接调 Vibrator。
 * 不用 Flutter 内置 HapticFeedback:它在 Android 上映射成最弱档系统常量(发送=CLOCK_TICK),
 * 且被系统「触摸反馈」开关整体静默。这里用预置 CLICK / HEAVY_CLICK,只听 App 内开关;
 * 强度仍跟随系统「触感强度」。
 */
class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pibuddy/haptics")
            .setMethodCallHandler { call, result ->
                if (call.method != "vibrate") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val vib = vibrator()
                if (vib == null || !vib.hasVibrator()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                play(vib, call.argument<String>("effect"))
                result.success(true)
            }
    }

    /// effect: light(发送/轻交互) | medium(重要到达) | heavy(告警,双击)
    private fun play(vib: Vibrator, kind: String?) {
        val medium = kind == "medium"
        val heavy = kind == "heavy"
        val sdk = Build.VERSION.SDK_INT
        when {
            sdk >= Build.VERSION_CODES.Q -> vib.vibrate(
                when {
                    // 预置效果只有单击,告警用「停-震-停-震」凑双击
                    heavy -> VibrationEffect.createWaveform(longArrayOf(0, 40, 80, 40), -1)
                    medium -> VibrationEffect.createPredefined(VibrationEffect.EFFECT_HEAVY_CLICK)
                    else -> VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
                }
            )
            // API 26-28 没有预置效果,用短波形近似
            sdk >= Build.VERSION_CODES.O ->
                vib.vibrate(VibrationEffect.createWaveform(longArrayOf(0, if (medium || heavy) 40 else 15), -1))
            else -> {
                @Suppress("DEPRECATION")
                vib.vibrate(if (medium || heavy) 40L else 15L)
            }
        }
    }

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(VIBRATOR_SERVICE) as? Vibrator
        }
}
