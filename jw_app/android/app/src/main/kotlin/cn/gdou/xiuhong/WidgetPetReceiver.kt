package cn.gdou.xiuhong

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * 宠物动作闹钟：开启「播放动作」后每 15 秒触发一次。
 *
 * 每次触发做两件事：
 * 1. 跨过 6 分钟档位时重排位置（其余时候跳过，避免整块组件重建）；
 * 2. 把当前动作完整播一遍（约 2.1 秒），只局部替换宠物图片。
 */
class WidgetPetReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val pending = goAsync()
        if (!ScheduleWidgetBase.onPetTick(app)) {
            pending.finish()
            return
        }
        PetAnimator.playOnce(app) { pending.finish() }
    }
}
