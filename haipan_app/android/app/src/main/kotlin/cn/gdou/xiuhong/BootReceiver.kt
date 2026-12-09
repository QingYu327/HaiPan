package cn.gdou.xiuhong

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** 开机 / 应用更新 / 系统时间变化后，按持久化清单重建闹钟 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED -> {
                try {
                    NotificationHelper.rescheduleAll(context.applicationContext)
                } catch (_: Exception) {
                }
                // 重启 / 覆盖安装后桌面可能仍停在「载入中」，主动重推一次 RemoteViews
                try {
                    ScheduleWidgetBase.refreshAll(context.applicationContext)
                } catch (_: Exception) {
                }
            }
        }
    }
}
