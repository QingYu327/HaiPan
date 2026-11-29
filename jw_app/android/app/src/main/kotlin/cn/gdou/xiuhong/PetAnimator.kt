package cn.gdou.xiuhong

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.widget.RemoteViews
import java.util.Calendar

/**
 * 桌面宠物的逐帧播放器。
 *
 * RemoteViews 里的 ImageView 不会自己播放动图（GIF / 动画 WebP 都只显示首帧），
 * 所以帧必须由 App 侧推进：每次只下发一条 `setImageViewResource`，
 * 用 [AppWidgetManager.partiallyUpdateAppWidget] 局部替换宠物图片。
 *
 * 不重建整个组件、不经过 AdapterViewFlipper，避免 HyperOS 为每一帧新建
 * `AdapterChildHostView` 导致整块组件闪烁。
 */
object PetAnimator {

    /** 单帧时长：约 7.7 fps，和素材设计节奏一致 */
    private const val FRAME_MS = 130L

    private val handler = Handler(Looper.getMainLooper())
    private var running: (() -> Unit)? = null

    /**
     * 把当前动作完整播一遍；播完回调 [onDone]。
     * 打盹（[PetAction.SLEEP]）停在最后一帧表示已经睡着，其余动作回到首帧。
     */
    fun playOnce(context: Context, onDone: () -> Unit) {
        // 上一轮还没播完（例如两个闹钟挨得很近）：先收尾再从头播
        running?.invoke()
        running = null
        handler.removeCallbacksAndMessages(null)

        val sp = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        val enabled = (sp.all["flutter.settings_pet_enabled"] as? Boolean) ?: true
        val motion = (sp.all["flutter.settings_pet_motion"] as? Boolean) ?: false
        if (!enabled || !motion) {
            onDone()
            return
        }
        val typePref = (sp.all["flutter.settings_pet_type"] as? Number)?.toInt() ?: 0
        val cal = Calendar.getInstance()
        val type = petTypeOf(typePref, cal.get(Calendar.DAY_OF_YEAR))
        // 动作由 onPetTick 每次自增 seq 决定，按固定顺序轮播
        val seq = (sp.all["flutter.widget_pet_anim_seq"] as? Number)?.toInt() ?: 0
        val action = actionAt(type, seq)

        val app = context.applicationContext
        val manager = AppWidgetManager.getInstance(app)
        val ids = manager.getAppWidgetIds(
            ComponentName(app, TodayWidgetProvider::class.java)
        )
        val frames = frames(type, action)
        if (ids.isEmpty() || frames.isEmpty()) {
            onDone()
            return
        }

        running = onDone
        var index = 0
        val tick = object : Runnable {
            override fun run() {
                if (index >= frames.size) {
                    if (action != PetAction.SLEEP) apply(app, manager, ids, frames[0])
                    finish()
                    return
                }
                apply(app, manager, ids, frames[index])
                index++
                handler.postDelayed(this, FRAME_MS)
            }
        }
        handler.post(tick)
    }

    /** 动作首帧：完整刷新时先把宠物定格在动作起点 */
    fun first(type: Int, action: PetAction): Int {
        val f = frames(type, action)
        return if (f.isEmpty()) 0 else f[0]
    }

    private fun finish() {
        val done = running
        running = null
        handler.removeCallbacksAndMessages(null)
        done?.invoke()
    }

    /** 某只宠物某个动作的 16 帧资源 */
    private fun frames(type: Int, action: PetAction): IntArray = when (type) {
        1 -> if (action == PetAction.FLAP) GULL_FLAP else GULL_PREEN
        2 -> if (action == PetAction.SLEEP) CAT_DOZE else CAT_WALK
        3 -> if (action == PetAction.SPOUT) WHALE_SPOUT else WHALE_DIVE
        else -> when (action) {
            PetAction.PEEK -> CRAB_PEEK
            PetAction.SHELL -> CRAB_SHELL
            else -> CRAB_CRAWL
        }
    }

    private fun apply(
        context: Context,
        manager: AppWidgetManager,
        ids: IntArray,
        res: Int
    ) {
        if (res == 0) return
        for (id in ids) {
            val rv = RemoteViews(context.packageName, R.layout.widget_today)
            rv.setImageViewResource(R.id.pet_anim, res)
            manager.partiallyUpdateAppWidget(id, rv)
        }
    }

    private val GULL_PREEN = intArrayOf(
        R.drawable.pet_gull_preen_0,
        R.drawable.pet_gull_preen_1,
        R.drawable.pet_gull_preen_2,
        R.drawable.pet_gull_preen_3,
        R.drawable.pet_gull_preen_4,
        R.drawable.pet_gull_preen_5,
        R.drawable.pet_gull_preen_6,
        R.drawable.pet_gull_preen_7,
        R.drawable.pet_gull_preen_8,
        R.drawable.pet_gull_preen_9,
        R.drawable.pet_gull_preen_10,
        R.drawable.pet_gull_preen_11,
        R.drawable.pet_gull_preen_12,
        R.drawable.pet_gull_preen_13,
        R.drawable.pet_gull_preen_14,
        R.drawable.pet_gull_preen_15
    )

    private val GULL_FLAP = intArrayOf(
        R.drawable.pet_gull_flap_0,
        R.drawable.pet_gull_flap_1,
        R.drawable.pet_gull_flap_2,
        R.drawable.pet_gull_flap_3,
        R.drawable.pet_gull_flap_4,
        R.drawable.pet_gull_flap_5,
        R.drawable.pet_gull_flap_6,
        R.drawable.pet_gull_flap_7,
        R.drawable.pet_gull_flap_8,
        R.drawable.pet_gull_flap_9,
        R.drawable.pet_gull_flap_10,
        R.drawable.pet_gull_flap_11,
        R.drawable.pet_gull_flap_12,
        R.drawable.pet_gull_flap_13,
        R.drawable.pet_gull_flap_14,
        R.drawable.pet_gull_flap_15
    )

    private val CAT_WALK = intArrayOf(
        R.drawable.pet_cat_walk_0,
        R.drawable.pet_cat_walk_1,
        R.drawable.pet_cat_walk_2,
        R.drawable.pet_cat_walk_3,
        R.drawable.pet_cat_walk_4,
        R.drawable.pet_cat_walk_5,
        R.drawable.pet_cat_walk_6,
        R.drawable.pet_cat_walk_7,
        R.drawable.pet_cat_walk_8,
        R.drawable.pet_cat_walk_9,
        R.drawable.pet_cat_walk_10,
        R.drawable.pet_cat_walk_11,
        R.drawable.pet_cat_walk_12,
        R.drawable.pet_cat_walk_13,
        R.drawable.pet_cat_walk_14,
        R.drawable.pet_cat_walk_15
    )

    private val CAT_DOZE = intArrayOf(
        R.drawable.pet_cat_doze_0,
        R.drawable.pet_cat_doze_1,
        R.drawable.pet_cat_doze_2,
        R.drawable.pet_cat_doze_3,
        R.drawable.pet_cat_doze_4,
        R.drawable.pet_cat_doze_5,
        R.drawable.pet_cat_doze_6,
        R.drawable.pet_cat_doze_7,
        R.drawable.pet_cat_doze_8,
        R.drawable.pet_cat_doze_9,
        R.drawable.pet_cat_doze_10,
        R.drawable.pet_cat_doze_11,
        R.drawable.pet_cat_doze_12,
        R.drawable.pet_cat_doze_13,
        R.drawable.pet_cat_doze_14,
        R.drawable.pet_cat_doze_15
    )

    private val WHALE_SPOUT = intArrayOf(
        R.drawable.pet_whale_spout_0,
        R.drawable.pet_whale_spout_1,
        R.drawable.pet_whale_spout_2,
        R.drawable.pet_whale_spout_3,
        R.drawable.pet_whale_spout_4,
        R.drawable.pet_whale_spout_5,
        R.drawable.pet_whale_spout_6,
        R.drawable.pet_whale_spout_7,
        R.drawable.pet_whale_spout_8,
        R.drawable.pet_whale_spout_9,
        R.drawable.pet_whale_spout_10,
        R.drawable.pet_whale_spout_11,
        R.drawable.pet_whale_spout_12,
        R.drawable.pet_whale_spout_13,
        R.drawable.pet_whale_spout_14,
        R.drawable.pet_whale_spout_15
    )

    private val WHALE_DIVE = intArrayOf(
        R.drawable.pet_whale_dive_0,
        R.drawable.pet_whale_dive_1,
        R.drawable.pet_whale_dive_2,
        R.drawable.pet_whale_dive_3,
        R.drawable.pet_whale_dive_4,
        R.drawable.pet_whale_dive_5,
        R.drawable.pet_whale_dive_6,
        R.drawable.pet_whale_dive_7,
        R.drawable.pet_whale_dive_8,
        R.drawable.pet_whale_dive_9,
        R.drawable.pet_whale_dive_10,
        R.drawable.pet_whale_dive_11,
        R.drawable.pet_whale_dive_12,
        R.drawable.pet_whale_dive_13,
        R.drawable.pet_whale_dive_14,
        R.drawable.pet_whale_dive_15
    )

    private val CRAB_CRAWL = intArrayOf(
        R.drawable.pet_crab_crawl_0,
        R.drawable.pet_crab_crawl_1,
        R.drawable.pet_crab_crawl_2,
        R.drawable.pet_crab_crawl_3,
        R.drawable.pet_crab_crawl_4,
        R.drawable.pet_crab_crawl_5,
        R.drawable.pet_crab_crawl_6,
        R.drawable.pet_crab_crawl_7,
        R.drawable.pet_crab_crawl_8,
        R.drawable.pet_crab_crawl_9,
        R.drawable.pet_crab_crawl_10,
        R.drawable.pet_crab_crawl_11,
        R.drawable.pet_crab_crawl_12,
        R.drawable.pet_crab_crawl_13,
        R.drawable.pet_crab_crawl_14,
        R.drawable.pet_crab_crawl_15
    )

    private val CRAB_PEEK = intArrayOf(
        R.drawable.pet_crab_peek_0,
        R.drawable.pet_crab_peek_1,
        R.drawable.pet_crab_peek_2,
        R.drawable.pet_crab_peek_3,
        R.drawable.pet_crab_peek_4,
        R.drawable.pet_crab_peek_5,
        R.drawable.pet_crab_peek_6,
        R.drawable.pet_crab_peek_7,
        R.drawable.pet_crab_peek_8,
        R.drawable.pet_crab_peek_9,
        R.drawable.pet_crab_peek_10,
        R.drawable.pet_crab_peek_11,
        R.drawable.pet_crab_peek_12,
        R.drawable.pet_crab_peek_13,
        R.drawable.pet_crab_peek_14,
        R.drawable.pet_crab_peek_15
    )

    private val CRAB_SHELL = intArrayOf(
        R.drawable.pet_crab_shell_0,
        R.drawable.pet_crab_shell_1,
        R.drawable.pet_crab_shell_2,
        R.drawable.pet_crab_shell_3,
        R.drawable.pet_crab_shell_4,
        R.drawable.pet_crab_shell_5,
        R.drawable.pet_crab_shell_6,
        R.drawable.pet_crab_shell_7,
        R.drawable.pet_crab_shell_8,
        R.drawable.pet_crab_shell_9,
        R.drawable.pet_crab_shell_10,
        R.drawable.pet_crab_shell_11,
        R.drawable.pet_crab_shell_12,
        R.drawable.pet_crab_shell_13,
        R.drawable.pet_crab_shell_14,
        R.drawable.pet_crab_shell_15
    )
}
