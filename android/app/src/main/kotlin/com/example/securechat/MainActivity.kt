package com.example.securechat

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.view.WindowManager
import android.content.ClipboardManager
import android.content.Context
import android.accessibilityservice.AccessibilityServiceInfo
import android.view.accessibility.AccessibilityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import io.flutter.plugins.GeneratedPluginRegistrant

class MainActivity : FlutterFragmentActivity() {
    private val CHANNEL = "com.securechat/security"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        GeneratedPluginRegistrant.registerWith(flutterEngine)

        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        // Create notification channel for background service (required Android 8+)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                "securechat_bg",
                "SecureChat Background Service",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps SecureChat connected to receive messages"
                setShowBadge(false)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "clearClipboard" -> {
                        val clipboard =
                            getSystemService(Context.CLIPBOARD_SERVICE)
                                as ClipboardManager
                        clipboard.clearPrimaryClip()
                        result.success(true)
                    }
                    "checkAccessibilityServices" -> {
                        val am = getSystemService(Context.ACCESSIBILITY_SERVICE)
                                as AccessibilityManager
                        val services = am.getEnabledAccessibilityServiceList(
                            AccessibilityServiceInfo.FEEDBACK_ALL_MASK
                        )
                        val suspicious = services.filter { service ->
                            val pkg = service.resolveInfo.serviceInfo.packageName
                            !pkg.startsWith("com.google") &&
                            !pkg.startsWith("com.android") &&
                            !pkg.startsWith("com.samsung") &&
                            !pkg.startsWith("com.tecno") &&
                            !pkg.startsWith("com.transsion") &&
                            pkg != packageName
                        }
                        result.success(suspicious.size)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}