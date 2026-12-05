package io.github.leospacelab.spacelink

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import io.flutter.plugin.common.EventChannel

class WatchNotificationListenerService : NotificationListenerService() {

    companion object {
        private const val TAG = "WatchNotifService"

        // EventSink per inviare notifiche in tempo reale a Flutter
        var eventSink: EventChannel.EventSink? = null
        private val mainHandler = Handler(Looper.getMainLooper())
        private var isListenerConnected = false

        // Cache anti-duplicato per evitare doppi popup ravvicinati su aggiornamenti di stato Android
        private var lastPkg: String = ""
        private var lastTitle: String = ""
        private var lastText: String = ""
        private var lastPostMs: Long = 0L

        fun isPermissionGranted(context: Context): Boolean {
            val packageName = context.packageName
            val flat = android.provider.Settings.Secure.getString(
                context.contentResolver,
                "enabled_notification_listeners"
            )
            return flat != null && flat.contains(packageName)
        }

        fun ensureServiceBound(context: Context) {
            if (!isPermissionGranted(context)) return
            try {
                val cn = ComponentName(context, WatchNotificationListenerService::class.java)
                if (!isListenerConnected) {
                    val pm = context.packageManager
                    pm.setComponentEnabledSetting(
                        cn,
                        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                        PackageManager.DONT_KILL_APP
                    )
                    pm.setComponentEnabledSetting(
                        cn,
                        PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                        PackageManager.DONT_KILL_APP
                    )
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    requestRebind(cn)
                }
            } catch (e: Exception) {
                Log.w(TAG, "ensureServiceBound warning: ${e.message}")
            }
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        isListenerConnected = true
        Log.d(TAG, "NotificationListenerService connected")
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        isListenerConnected = false
        Log.d(TAG, "NotificationListenerService disconnected")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                requestRebind(ComponentName(applicationContext, WatchNotificationListenerService::class.java))
            } catch (_: Exception) {}
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        super.onNotificationPosted(sbn)
        if (sbn == null) return

        try {
            val packageName = sbn.packageName ?: return

            // Ignoriamo le notifiche generate dalla companion app stessa (es. Foreground Service)
            if (packageName == applicationContext.packageName) return

            val notification = sbn.notification ?: return
            val extras = notification.extras ?: return

            // Ignora notifiche riepilogative di gruppo (FLAG_GROUP_SUMMARY) per evitare doppi invii
            val isGroupSummary = (notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0
            if (isGroupSummary) {
                return
            }

            // Consenti sempre le chiamate in arrivo (CATEGORY_CALL) anche se hanno il flag ONGOING attivo
            val isCall = notification.category == Notification.CATEGORY_CALL
            val isOngoing = sbn.isOngoing || ((notification.flags and Notification.FLAG_ONGOING_EVENT) != 0)
            if (isOngoing && !isCall) {
                return
            }

            // Filtro Barre di Avanzamento (upload/download continui, progress bar)
            val progressMax = extras.getInt(Notification.EXTRA_PROGRESS_MAX, 0)
            val hasIndeterminateProgress = extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE, false)
            if ((progressMax > 0 || hasIndeterminateProgress) && !isCall) {
                return
            }

            val title = (extras.getCharSequence(Notification.EXTRA_TITLE)
                ?: extras.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE))?.toString()?.trim() ?: ""
            val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim() ?: ""
            val subText = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString()?.trim() ?: ""
            val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()?.trim() ?: ""
            val ticker = notification.tickerText?.toString()?.trim() ?: ""

            // Preferiamo bigText se presente, altrimenti text o ticker
            val messageContent = when {
                bigText.isNotEmpty() -> bigText
                text.isNotEmpty() -> text
                else -> ticker
            }

            // Non inoltrare notifiche prive di qualsiasi contenuto testuale
            if (title.isEmpty() && messageContent.isEmpty()) return

            // Deduplica notifiche identiche postate dal sistema a distanza < 1500ms
            val nowMs = System.currentTimeMillis()
            if (packageName == lastPkg && title == lastTitle && messageContent == lastText && (nowMs - lastPostMs) < 1500L) {
                return
            }
            lastPkg = packageName
            lastTitle = title
            lastText = messageContent
            lastPostMs = nowMs

            val data = HashMap<String, Any>()
            data["packageName"] = packageName
            data["title"] = title
            data["text"] = messageContent
            data["subText"] = subText
            data["timestamp"] = sbn.postTime
            data["isOngoing"] = false

            // Privacy: non scrivere titolo o contenuto della notifica nei log di sistema
            Log.d(TAG, "Notification forwarded from $packageName")

            // Instradamento thread-safe su MainLooper per EventChannel di Flutter
            mainHandler.post {
                try {
                    eventSink?.success(data)
                } catch (e: Exception) {
                    Log.e(TAG, "Error posting notification to Flutter EventSink: ${e.message}")
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error handling notification: ${e.message}")
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        super.onNotificationRemoved(sbn)
    }
}

