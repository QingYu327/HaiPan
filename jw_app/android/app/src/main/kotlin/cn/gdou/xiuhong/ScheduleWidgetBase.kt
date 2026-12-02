package cn.gdou.xiuhong

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.SystemClock
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar

/**
 * 今日课表小组件基类。
 *
 * 两个子类共用同一套数据与刷新逻辑：
 * - [TodayWidgetProvider]：4×2 宽版，课表 + 考试倒计时
 * - [SmallWidgetProvider]：2×2 紧凑版，显示日期、最近两节课、下课倒计时与剩余课程数
 *
 * 字号、内边距与可见行数都按桌面实际给的尺寸（OPTION_APPWIDGET_MIN_WIDTH /
 * MIN_HEIGHT，单位 dp）实时计算，因此在不同空余空间里都能自动放大或收缩。
 *
 * 数据由 Flutter 侧（HomeWidgetSync）写入 FlutterSharedPreferences 的
 * `flutter.widget.payload`，这里只负责按当前时间筛选并渲染，
 * 因此不打开 App 也能在跨天后通过 updatePeriodMillis 自动刷新。
 */
abstract class ScheduleWidgetBase : AppWidgetProvider() {

    /** 是否展示考试倒计时区块 */
    protected abstract val withExam: Boolean

    /** 2×2 紧凑布局：使用独立 XML 与渲染逻辑，其余数据逻辑复用 */
    protected open val isSmall: Boolean = false

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (id in appWidgetIds) {
            appWidgetManager.updateAppWidget(id, build(context, appWidgetManager, id))
        }
    }

    /** 用户拖动改变组件大小后立即按新尺寸重排 */
    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle?
    ) {
        appWidgetManager.updateAppWidget(appWidgetId, build(context, appWidgetManager, appWidgetId))
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action != ACTION_REFRESH) return
        val manager = AppWidgetManager.getInstance(context)
        val ids = manager.getAppWidgetIds(ComponentName(context, javaClass))
        for (id in ids) {
            manager.updateAppWidget(id, build(context, manager, id))
        }
        // 设置变化后同步宠物动作闹钟；重复设置同一 PendingIntent 是幂等的
        syncPetAlarm(context)
    }

    private fun openIntent(context: Context, page: Int, code: Int): PendingIntent {
        val i = Intent(context, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
            putExtra("page", page)
        }
        return PendingIntent.getActivity(
            context, code, i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun build(
        context: Context,
        manager: AppWidgetManager,
        widgetId: Int
    ): RemoteViews {
        if (isSmall) return buildSmall(context, manager, widgetId)
        val views = RemoteViews(context.packageName, R.layout.widget_today)
        // 深浅色始终跟随系统，用户只调不透明度
        applySkin(views, context)
        views.setOnClickPendingIntent(R.id.widget_root, openIntent(context, 0, 8801))
        views.setOnClickPendingIntent(R.id.exam_section, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_exam, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_exam_sub, openIntent(context, 2, 8802))

        val (widthDp, heightDp) = widgetSize(context, manager, widgetId)
        val m = metrics(widthDp, heightDp)
        // RemoteViews 的 padding 单位是像素，这里把 dp 排版参数换算过去
        val density = context.resources.displayMetrics.density
        val fontScale = context.resources.configuration.fontScale
        fun px(value: Int): Int = (value * density).toInt()

        views.setViewPadding(
            R.id.widget_content, px(m.padH), px(m.padV), px(m.padH), px(m.padV)
        )
        views.setTextViewTextSize(R.id.wide_day, SP, m.day)
        views.setTextViewTextSize(R.id.wide_empty, SP, m.name)
        views.setTextViewTextSize(R.id.wide_more, SP, m.footer)

        val payload = loadPayload(context)
        val times = loadSectionTimes(context)
        val cal = Calendar.getInstance()
        val weekday = ((cal.get(Calendar.DAY_OF_WEEK) + 5) % 7) + 1 // 周一=1 … 周日=7
        val dayNames = arrayOf("周一", "周二", "周三", "周四", "周五", "周六", "周日")
        val weekLabel = payload?.let { weekOf(it) } ?: 0

        views.setTextViewText(R.id.wide_day, "${cal.get(Calendar.DAY_OF_MONTH)}")
        val weekText =
            if (weekLabel > 0) "第${weekLabel}周" else "${cal.get(Calendar.MONTH) + 1}月"
        val metaText = "${dayNames[weekday - 1]} · $weekText"
        views.setTextViewText(R.id.wide_date_meta, metaText)
        // 日期栏固定 78dp：周次胶囊放不下时缩字号，避免顶进右侧课程
        views.setTextViewTextSize(
            R.id.wide_date_meta, SP,
            fitTextSize(metaText, m.week, 66f, 8.5f, fontScale)
        )
        val allCourses = payload?.let { coursesFor(it, weekday, weekLabel) } ?: emptyList()
        val nowMin = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        // 已到下课时间的课程自动移除
        val courses = allCourses.filter { c ->
            val end = minutesOf(times[c.optInt("e")]?.second)
            end == null || end > nowMin
        }
        val exams = payload?.let { upcomingExams(it) } ?: emptyList()

        // 正在上的课：用 Chronometer 做实时下课倒计时（无需每分钟刷新）。
        // 倒计时单独占一行（与 2×2 组件一致），不再挤在课程行右侧——
        // 否则倒计时从「距下课 59:59」涨到「1:00:00」时会把左侧教室地点挤成省略号。
        val ongoingIndex = courses.indexOfFirst { c ->
            val s = minutesOf(times[c.optInt("s")]?.first) ?: return@indexOfFirst false
            val e = minutesOf(times[c.optInt("e")]?.second) ?: return@indexOfFirst false
            nowMin >= s && nowMin < e
        }
        val ongoing = courses.getOrNull(ongoingIndex)
        val hasHead = ongoing != null
        views.setViewVisibility(R.id.wide_head, if (hasHead) View.VISIBLE else View.GONE)
        if (hasHead) {
            views.setTextViewTextSize(R.id.wide_state, SP, m.examLabel)
            views.setTextViewTextSize(R.id.chrono_countdown, SP, m.examLabel)
        }
        bindCountdown(views, cal, times, ongoing, nowMin)


        // 考试区块：有考试时显示分隔线 + 两行考试信息；没有考试就把空间留给课程
        val hasExam = withExam && exams.isNotEmpty()
        views.setViewVisibility(R.id.wide_rule, if (hasExam) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.exam_section, if (hasExam) View.VISIBLE else View.GONE)
        if (hasExam) {
            views.setTextViewTextSize(R.id.tv_exam_label, SP, m.examLabel)
            views.setTextViewTextSize(R.id.tv_exam, SP, m.exam)
            views.setTextViewTextSize(R.id.tv_exam_sub, SP, m.examSub)
            bindExam(views, exams)
        }

        // 右侧课程列表：一行一门，行高随字号变化，避免不同分辨率下挤在一起
        val examH = if (hasExam) m.exam * 1.36f + m.examSub * 1.36f + 14f else 0f
        val headH = if (hasHead) m.examLabel * 1.9f + 2f else 0f
        var avail = heightDp - m.padV * 2 - examH - headH
        val rowH = rowHeight(m)
        val footerH = m.footer * 1.9f
        // 4×2 只放 3 门课：再多会压到考试区或被字号撑破
        var rows = (avail / rowH).toInt().coerceIn(1, 3)
        if (courses.size > rows) {
            avail -= footerH
            rows = (avail / rowH).toInt().coerceIn(1, 3)
        }
        val visible = courses.size.coerceAtMost(rows)
        // 宠物位置依赖实际可见行数与考试区高度，放在排版参数确定后再计算
        applyPet(views, context, widthDp, heightDp, visible, hasExam, m, rowH, examH, headH)
        val dark = skin(context).first
        val accent = context.getColor(
            if (dark) R.color.widget_liq_accent_dark else R.color.widget_liq_accent_light
        )
        // 课程列表可用宽度：去掉左右内边距、日期栏、色条与间距
        val textAvail = (widthDp - m.padH * 2 - 92 - 13).toFloat()
        for (i in ROW_IDS.indices) {
            if (i >= visible) {
                views.setViewVisibility(ROW_IDS[i], View.GONE)
                continue
            }
            views.setViewVisibility(ROW_IDS[i], View.VISIBLE)
            val c = courses[i]
            val name = c.optString("n")
            views.setTextViewText(NAME_IDS[i], name)

            val start = times[c.optInt("s")]?.first ?: ""
            val end = times[c.optInt("e")]?.second ?: ""
            val range = when {
                start.isNotEmpty() && end.isNotEmpty() -> "$start–$end"
                start.isNotEmpty() -> start
                else -> end
            }
            // 同一门课多个教室会带「(多)」后缀，组件宽度有限，直接去掉
            val room = c.optString("r")
                .replace("（多）", "")
                .replace("(多)", "")
                .trim()
            // 时间与地点并行显示，中间用间隔点分隔
            val meta = listOf(range, room)
                .filter { it.isNotEmpty() }
                .joinToString(" · ")
            views.setTextViewText(TIME_IDS[i], meta)
            views.setViewVisibility(
                TIME_IDS[i], if (meta.isEmpty()) View.GONE else View.VISIBLE
            )
            // 不同分辨率下课程名 / 时间长度差异很大，按可用宽度自动缩字号
            views.setTextViewTextSize(
                NAME_IDS[i], SP,
                fitTextSize(name, m.name, textAvail, 10.5f, fontScale)
            )
            views.setTextViewTextSize(
                TIME_IDS[i], SP,
                fitTextSize(meta, m.time, textAvail, 8.5f, fontScale)
            )

            // 课程色条：与课表页配色一致，旧快照回退到主题强调色
            val bar = c.optInt(if (dark) "cd" else "cl", accent)
            views.setInt(BAR_IDS[i], "setColorFilter", bar)
        }

        views.setTextViewText(
            R.id.wide_empty,
            if (allCourses.isNotEmpty() && courses.isEmpty()) "今日课程已结束" else "今日无课"
        )
        views.setViewVisibility(
            R.id.wide_empty,
            if (courses.isEmpty()) View.VISIBLE else View.GONE
        )

        val overflow = courses.size - visible
        // 只展示今天的课表，跨天的「明天第一节课」容易让人误以为今天有课
        val footer = if (overflow > 0) "其他 $overflow 节课程 · 点开查看" else ""
        views.setTextViewText(R.id.wide_more, footer)
        views.setTextViewTextSize(
            R.id.wide_more, SP,
            fitTextSize(footer, m.footer, (widthDp - m.padH * 2 - 92).toFloat(), 8.5f, fontScale)
        )
        views.setViewVisibility(
            R.id.wide_more, if (footer.isEmpty()) View.GONE else View.VISIBLE
        )

        scheduleNextRefresh(context, times, allCourses)
        return views
    }

    /**
     * 2×2 紧凑布局：大日期 + 下一节课程 + 今日剩余课程数。
     *
     * 与宽版共用数据快照、节次作息与「已结束课程过滤」规则；
     * 展示顺序优先当前正在上的课，其次今天下一节，最后回退到明天第一节。
     */
    private fun buildSmall(
        context: Context,
        manager: AppWidgetManager,
        widgetId: Int
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_today_small)
        val (dark, opacity) = skin(context)
        applySkinSmall(views, context, dark, opacity)
        views.setOnClickPendingIntent(R.id.widget_root, openIntent(context, 0, 8803))

        val (widthDp, heightDp) = widgetSize(context, manager, widgetId)
        // 2×2 在不同桌面 / 分辨率下的实际尺寸差异很大，字号按宽高连续缩放，
        // 不再用 dense / roomy 三档，避免窄卡片上「成本控制与管理」这类课名放不下。
        val w = widthDp.coerceIn(110, 300).toFloat()
        val h = heightDp.coerceIn(110, 320).toFloat()
        val k = minOf((w / 160f).coerceIn(0.80f, 1.18f), (h / 160f).coerceIn(0.88f, 1.12f))
        fun f(base: Float, power: Float, min: Float): Float =
            (base * Math.pow(k.toDouble(), power.toDouble())).toFloat().coerceAtLeast(min)
        val density = context.resources.displayMetrics.density
        val fontScale = context.resources.configuration.fontScale
        fun px(value: Int): Int = (value * density).toInt()
        val padH = (w * 0.10f).toInt().coerceIn(10, 18)
        val padV = (h * 0.085f).toInt().coerceIn(9, 16)
        views.setViewPadding(
            R.id.widget_content, px(padH), px(padV), px(padH), px(padV)
        )

        val payload = loadPayload(context)
        val times = loadSectionTimes(context)
        val cal = Calendar.getInstance()
        val weekday = ((cal.get(Calendar.DAY_OF_WEEK) + 5) % 7) + 1 // 周一=1 … 周日=7
        val dayNames = arrayOf("周一", "周二", "周三", "周四", "周五", "周六", "周日")
        val weekLabel = payload?.let { weekOf(it) } ?: 0

        // 2×2 现在要放两节课，字号比单节课时再收一点
        val nameSize = f(13f, 0.5f, 10f)
        val timeSize = f(10f, 0.45f, 8.2f)
        val moreSize = f(10f, 0.45f, 8.2f)
        views.setTextViewTextSize(R.id.small_date, SP, f(27f, 0.85f, 20f))
        views.setTextViewTextSize(R.id.small_weekday, SP, f(11.5f, 0.5f, 9.2f))
        views.setTextViewTextSize(R.id.small_week, SP, f(9.5f, 0.5f, 8.2f))
        views.setTextViewTextSize(R.id.small_label, SP, f(10f, 0.4f, 8.2f))
        views.setTextViewTextSize(R.id.small_chrono, SP, f(9.5f, 0.4f, 8f))
        views.setTextViewTextSize(R.id.small_name, SP, nameSize)
        views.setTextViewTextSize(R.id.small_name2, SP, nameSize)
        views.setTextViewTextSize(R.id.small_time, SP, timeSize)
        views.setTextViewTextSize(R.id.small_time2, SP, timeSize)
        views.setTextViewTextSize(R.id.small_more, SP, moreSize)

        views.setTextViewText(R.id.small_date, "${cal.get(Calendar.DAY_OF_MONTH)}")
        views.setTextViewText(R.id.small_weekday, dayNames[weekday - 1])
        views.setTextViewText(
            R.id.small_week,
            if (weekLabel > 0) "第${weekLabel}周"
            else "${cal.get(Calendar.MONTH) + 1}月"
        )

        val allCourses = payload?.let { coursesFor(it, weekday, weekLabel) } ?: emptyList()
        val nowMin = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        val courses = allCourses.filter { c ->
            val end = minutesOf(times[c.optInt("e")]?.second)
            end == null || end > nowMin
        }
        val ongoingIndex = courses.indexOfFirst { c ->
            val s = minutesOf(times[c.optInt("s")]?.first) ?: return@indexOfFirst false
            val e = minutesOf(times[c.optInt("e")]?.second) ?: return@indexOfFirst false
            nowMin >= s && nowMin < e
        }
        val nextIndex = courses.indexOfFirst { c ->
            val s = minutesOf(times[c.optInt("s")]?.first) ?: return@indexOfFirst false
            s > nowMin
        }
        val shownIndex = if (ongoingIndex >= 0) ongoingIndex else nextIndex
        // 只看今天：从「正在上 / 下一节」往后取最多两节，没课就显示空状态
        val firstIndex = if (shownIndex >= 0) shownIndex else 0
        val shownList = courses.drop(firstIndex).take(2)
        val remain = courses.size - firstIndex - shownList.size

        val label = when {
            shownList.isEmpty() -> "今天"
            ongoingIndex >= 0 -> "正在上课"
            else -> "下一节"
        }
        views.setTextViewText(R.id.small_label, label)
        // 正在上的课显示实时下课倒计时，放在「正在上课」标签右侧
        bindCountdown(
            views, cal, times,
            if (ongoingIndex >= 0) courses[ongoingIndex] else null,
            nowMin, R.id.small_chrono
        )

        // 没有课程时，不再显示「今天」标签和两行占位，只在空白区域居中一句话
        val empty = shownList.isEmpty()
        views.setViewVisibility(R.id.small_focus, if (empty) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.small_spring_top, if (empty) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.small_spring_bottom, if (empty) View.GONE else View.VISIBLE)
        views.setViewVisibility(R.id.small_empty, if (empty) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.small_more, if (empty) View.GONE else View.VISIBLE)
        if (empty) {
            val text = if (allCourses.isNotEmpty()) "今日课程已结束" else "今日无课"
            views.setTextViewText(R.id.small_empty, text)
            views.setTextViewTextSize(
                R.id.small_empty, SP,
                fitTextSize(text, f(12f, 0.4f, 10f), w - padH * 2f, 9.5f, fontScale)
            )
            return views
        }

        // 2×2 宽度有限：去掉左右内边距与色条后就是文字可用宽度
        val textAvail = (w - padH * 2 - 13f).coerceAtLeast(40f)
        val accent = context.getColor(
            if (dark) R.color.widget_liq_accent_dark else R.color.widget_liq_accent_light
        )

        fun bindRow(
            rowId: Int,
            barId: Int,
            nameId: Int,
            timeId: Int,
            course: JSONObject?
        ) {
            if (course == null) {
                views.setViewVisibility(rowId, View.GONE)
                return
            }
            views.setViewVisibility(rowId, View.VISIBLE)
            val name = course.optString("n")
            views.setTextViewText(nameId, name)
            views.setTextViewTextSize(
                nameId, SP,
                fitTextSize(name, nameSize, textAvail, 9.2f, fontScale)
            )
            val start = times[course.optInt("s")]?.first ?: ""
            val end = times[course.optInt("e")]?.second ?: ""
            val range = when {
                start.isNotEmpty() && end.isNotEmpty() -> "$start–$end"
                start.isNotEmpty() -> start
                else -> end
            }
            // 去掉教室名里的「(多)」后缀，尽量让时间与地点在同一行
            val room = course.optString("r")
                .replace("（多）", "")
                .replace("(多)", "")
                .trim()
            val meta = listOf(range, room)
                .filter { it.isNotEmpty() }
                .joinToString(" · ")
            views.setTextViewText(timeId, meta)
            views.setTextViewTextSize(
                timeId, SP,
                fitTextSize(meta, timeSize, textAvail, 8f, fontScale)
            )
            views.setViewVisibility(
                timeId, if (meta.isEmpty()) View.GONE else View.VISIBLE
            )
            // 课程色条跟随课表配色；旧快照没有配色字段时回退主题强调色
            views.setInt(
                barId, "setColorFilter",
                course.optInt(if (dark) "cd" else "cl", accent)
            )
        }

        bindRow(
            R.id.small_course_row, R.id.small_bar,
            R.id.small_name, R.id.small_time, shownList.getOrNull(0)
        )
        bindRow(
            R.id.small_course_row2, R.id.small_bar2,
            R.id.small_name2, R.id.small_time2, shownList.getOrNull(1)
        )

        // 只统计今天的课，跨天的信息不展示，避免误以为今天还有课
        val more = if (remain > 0) "今天还有 $remain 节课程" else "这是今天最后一节"
        views.setTextViewText(R.id.small_more, more)
        views.setTextViewTextSize(
            R.id.small_more, SP,
            fitTextSize(more, moreSize, w - padH * 2f, 8.2f, fontScale)
        )
        return views
    }

    /**
     * 覆盖整张卡片的像素宠物。
     *
     * 宠物形象、是否显示、是否播放动作都来自 App 设置；
     * 开启「播放动作」后由 [syncPetAlarm] 的 15 秒闹钟驱动。
     *
     * 位置优先落在两块空白区（日期下方 / 课程列表下方），
     * 只有约 12% 的档位会跑到文字区域；每种宠物有独立的动作表。
     * 动作画面由动画 WebP 自己在桌面进程内播放，这里只决定位置与左右翻转。
     */
    private fun applyPet(
        views: RemoteViews,
        context: Context,
        widthDp: Int,
        heightDp: Int,
        visibleRows: Int,
        hasExam: Boolean,
        m: M,
        rowH: Float,
        examH: Float,
        headH: Float = 0f
    ) {
        val sp = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        val enabled = (sp.all["flutter.settings_pet_enabled"] as? Boolean) ?: true
        if (!enabled) {
            views.setViewVisibility(R.id.pet_anim, View.GONE)
            return
        }
        val typePref = (sp.all["flutter.settings_pet_type"] as? Number)?.toInt() ?: 0
        val cal = Calendar.getInstance()
        // 0 = 随机：按当天日期固定一只，避免每次刷新都换物种
        val type = petTypeOf(typePref, cal.get(Calendar.DAY_OF_YEAR))
        views.setViewVisibility(R.id.pet_anim, View.VISIBLE)

        val motion = (sp.all["flutter.settings_pet_motion"] as? Boolean) ?: false
        val density = context.resources.displayMetrics.density
        val area = petArea(widthDp, heightDp, visibleRows, hasExam, m, rowH, examH, headH)
        val pose: PetPose
        if (motion) {
            // 动作按固定顺序轮播；位置按 6 分钟一档变化，一小时内只重建 10 次
            val bucket = cal.get(Calendar.HOUR_OF_DAY) * 60 +
                cal.get(Calendar.MINUTE) / PET_BUCKET_MINUTES
            val seq = (sp.all["flutter.widget_pet_anim_seq"] as? Number)?.toInt() ?: 0
            val action = actionAt(type, seq)
            views.setImageViewResource(
                R.id.pet_anim, PetAnimator.first(type, action)
            )
            pose = petAction(action, bucket, area)
        } else {
            // 未开启动画：显示静态首帧，每半小时在空白区换一次位置
            views.setImageViewResource(R.id.pet_anim, petStaticRes(type))
            val slot = cal.get(Calendar.HOUR_OF_DAY) * 2 +
                cal.get(Calendar.MINUTE) / 30
            val r = java.util.Random(slot.toLong())
            val z = area.pickBlank(r)
            pose = PetPose(z.x(r), z.y(r), r.nextBoolean())
        }
        views.setFloat(R.id.pet_anim, "setTranslationX", pose.x * density)
        views.setFloat(R.id.pet_anim, "setTranslationY", pose.y * density)
        // 动画本身带动作，这里只保留左右翻转
        views.setFloat(R.id.pet_anim, "setScaleX", if (pose.flip) -1f else 1f)
    }

    /** 关闭动画时显示的静态首帧 */
    private fun petStaticRes(type: Int): Int = when (type) {
        1 -> R.drawable.pet_gull
        2 -> R.drawable.pet_cat
        3 -> R.drawable.pet_whale
        else -> R.drawable.pet_crab
    }

    /** 计算可活动区域：整张卡片 + 两块空白区（比课程文字低、避开考试区）。 */
    private fun petArea(
        widthDp: Int,
        heightDp: Int,
        visibleRows: Int,
        hasExam: Boolean,
        m: M,
        rowH: Float,
        examH: Float,
        headH: Float = 0f
    ): PetArea {
        val size = PET_SIZE_DP
        val full = Zone(4, (widthDp - size - 4).coerceAtLeast(4), 4, (heightDp - size - 4).coerceAtLeast(4))
        // 考试区高度随字号变化；没有考试时只留边距
        val bottomReserve = if (hasExam) examH + 4f else 6f
        val bodyBottom = (heightDp - m.padV - bottomReserve - size).toInt()
            .coerceAtLeast(m.padV)
        // 左侧：固定在日期栏底部、考试区上方，避免放大后的宠物挡住日期数字
        val left = Zone(
            4,
            (m.padH + 78 - size - 4).coerceAtLeast(4),
            bodyBottom,
            bodyBottom
        )
        // 课程列表右侧：跳过日期栏与可见课程行 + 提示行
        val rightMinX = (m.padH + 92).coerceAtMost(widthDp - size - 4).coerceAtLeast(4)
        val rightTop = (m.padV + headH + visibleRows * rowH + 20f).toInt()
            .coerceAtMost(bodyBottom)
        val right = Zone(
            rightMinX,
            (widthDp - size - 4).coerceAtLeast(rightMinX),
            rightTop,
            bodyBottom
        )
        return PetArea(full, left, right)
    }

    /**
     * 按动作决定 6 分钟一档的静止位置；动画本身由 WebP 负责，
     * 这里只让打盹、潜游、探头等动作停在不同高度，看起来更自然。
     */
    private fun petAction(action: PetAction, bucket: Int, area: PetArea): PetPose {
        val r = java.util.Random(bucket.toLong() * 31 + action.ordinal)
        val overText = r.nextFloat() < 0.12f
        val z = if (overText) area.full else area.pickBlank(r)
        val x = z.x(r)
        val baseY = z.y(r)
        val y = when (action) {
            PetAction.SPOUT -> (baseY - 8).coerceAtLeast(z.minY)
            PetAction.SLEEP, PetAction.DIVE -> z.maxY
            PetAction.CRAWL -> (z.maxY - r.nextInt(7)).coerceAtLeast(z.minY)
            PetAction.SHELL -> (z.maxY - 4).coerceAtLeast(z.minY)
            else -> baseY
        }
        return PetPose(x, y, r.nextBoolean())
    }

    /** 轴对齐区域；随机取点并防止越界 */
    private class Zone(val minX: Int, val maxX: Int, val minY: Int, val maxY: Int) {
        val width: Int get() = (maxX - minX).coerceAtLeast(0)
        val height: Int get() = (maxY - minY).coerceAtLeast(0)

        fun x(r: java.util.Random): Int =
            if (width <= 0) minX else minX + r.nextInt(width + 1)

        fun y(r: java.util.Random): Int =
            if (height <= 0) minY else minY + r.nextInt(height + 1)
    }

    /** 整张卡片 + 两块空白区；空白区太小时退回整张卡片 */
    private class PetArea(val full: Zone, val left: Zone, val right: Zone) {
        fun pickBlank(r: java.util.Random): Zone {
            // 允许高度为 0 的窄条区域（宠物被固定在某一行的底部）
            val blanks = listOf(left, right).filter { it.width >= 8 }
            if (blanks.isEmpty()) return full
            return blanks[r.nextInt(blanks.size)]
        }
    }

    private class PetPose(val x: Int, val y: Int, val flip: Boolean)

    /** 读取外观设置：深浅色始终跟随系统，只保留用户可调的不透明度（0~100） */
    private fun skin(context: Context): Pair<Boolean, Int> {
        val sp = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        val dark = (context.resources.configuration.uiMode and
            Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        val opacity = ((sp.all["flutter.settings_widget_opacity"] as? Number)
            ?.toInt() ?: 60).coerceIn(0, 100)
        return dark to opacity
    }

    /** 2×2 布局的配色：只设置该布局实际存在的控件 */
    private fun applySkinSmall(
        views: RemoteViews,
        context: Context,
        dark: Boolean,
        opacity: Int
    ) {
        views.setInt(
            R.id.widget_root, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_dark else R.drawable.widget_liquid_light
        )
        views.setInt(
            R.id.widget_glass_tint, "setBackgroundResource",
            if (dark) R.drawable.widget_glass_tint_dark
            else R.drawable.widget_glass_tint_light
        )
        views.setFloat(R.id.widget_glass_tint, "setAlpha", 0.55f * opacity / 100f)
        views.setInt(
            R.id.widget_glass_gloss, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_gloss_dark
            else R.drawable.widget_liquid_gloss_light
        )
        val text = context.getColor(
            if (dark) R.color.widget_liq_text_dark else R.color.widget_liq_text_light
        )
        val muted = context.getColor(
            if (dark) R.color.widget_liq_muted_dark else R.color.widget_liq_muted_light
        )
        val accent = context.getColor(
            if (dark) R.color.widget_liq_accent_dark else R.color.widget_liq_accent_light
        )
        views.setTextColor(R.id.small_date, text)
        views.setTextColor(R.id.small_name, text)
        views.setTextColor(R.id.small_name2, text)
        views.setTextColor(R.id.small_week, text)
        views.setTextColor(R.id.small_time, muted)
        views.setTextColor(R.id.small_time2, muted)
        views.setTextColor(R.id.small_more, muted)
        views.setTextColor(R.id.small_empty, muted)
        views.setTextColor(R.id.small_weekday, text)
        views.setTextColor(R.id.small_label, accent)
        views.setTextColor(R.id.small_chrono, accent)
    }

    /**
     * 按系统深浅色切换液态玻璃配色。
     * 用户不再手动选择浅色 / 深色，只保留不透明度调节。
     */
    private fun applySkin(views: RemoteViews, context: Context) {
        val (dark, opacity) = skin(context)
        views.setInt(
            R.id.widget_root, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_dark else R.drawable.widget_liquid_light
        )
        views.setInt(
            R.id.wide_rule, "setBackgroundResource",
            if (dark) R.drawable.widget_rule_dark else R.drawable.widget_rule_light
        )
        views.setInt(
            R.id.wide_date_meta, "setBackgroundResource",
            if (dark) R.drawable.widget_accent_tint_dark
            else R.drawable.widget_accent_tint_light
        )
        // 不透明度叠加层：0 最通透，100 最厚实，不改变圆角与文字
        views.setInt(
            R.id.widget_glass_tint, "setBackgroundResource",
            if (dark) R.drawable.widget_glass_tint_dark
            else R.drawable.widget_glass_tint_light
        )
        views.setFloat(R.id.widget_glass_tint, "setAlpha", 0.55f * opacity / 100f)
        views.setInt(
            R.id.widget_glass_gloss, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_gloss_dark
            else R.drawable.widget_liquid_gloss_light
        )
        val text = context.getColor(
            if (dark) R.color.widget_liq_text_dark else R.color.widget_liq_text_light
        )
        val muted = context.getColor(
            if (dark) R.color.widget_liq_muted_dark else R.color.widget_liq_muted_light
        )
        val accent = context.getColor(
            if (dark) R.color.widget_liq_accent_dark else R.color.widget_liq_accent_light
        )

        val strongIds = intArrayOf(
            R.id.wide_day, R.id.wide_date_meta, R.id.wide_empty,
            R.id.tv_exam_label, R.id.tv_exam, R.id.tv_exam_sub
        ) + NAME_IDS
        for (id in strongIds) views.setTextColor(id, text)
        val mutedIds = intArrayOf(R.id.wide_more) + TIME_IDS
        for (id in mutedIds) views.setTextColor(id, muted)
        views.setTextColor(R.id.chrono_countdown, accent)
        for (id in BAR_IDS) views.setInt(id, "setColorFilter", accent)
    }

    private fun bindExam(views: RemoteViews, exams: List<JSONObject>) {
        val exam = exams.firstOrNull()
        if (exam == null) {
            views.setTextViewText(R.id.tv_exam, "暂无考试安排")
            views.setTextViewText(R.id.tv_exam_sub, "")
            return
        }
        val at = exam.optLong("at")
        val days = daysLeft(at)
        val whenText = when {
            days < 0 -> "已结束"
            days == 0 -> "今天"
            else -> "$days 天后"
        }
        views.setTextViewText(R.id.tv_exam, "${exam.optString("n")} · $whenText")
        val c = Calendar.getInstance().apply { timeInMillis = at }
        val hm = String.format(
            "%02d:%02d",
            c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE)
        )
        val place = exam.optString("p")
            .replace("（多）", "")
            .replace("(多)", "")
            .trim()
        views.setTextViewText(
            R.id.tv_exam_sub,
            "${c.get(Calendar.MONTH) + 1}月${c.get(Calendar.DAY_OF_MONTH)}日 $hm" +
                if (place.isEmpty()) "" else " · $place"
        )
    }

    /** 桌面实际分配尺寸（dp），个别桌面拿不到时退回 provider 的最小尺寸 */
    private fun widgetSize(context: Context, manager: AppWidgetManager, widgetId: Int): Pair<Int, Int> {
        val options = manager.getAppWidgetOptions(widgetId)
        val minW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
        val maxW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 0)
        val minH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        val maxH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)
        // 竖屏时当前宽度取 minWidth、当前高度取 maxHeight（横屏相反）
        val portrait = context.resources.configuration.orientation ==
            android.content.res.Configuration.ORIENTATION_PORTRAIT
        var w = if (portrait) minW else maxW
        var h = if (portrait) maxH else minH
        if (w <= 0) w = if (portrait) maxW else minW
        if (h <= 0) h = if (portrait) minH else maxH
        if (w <= 0 || h <= 0) {
            val info = manager.getAppWidgetInfo(widgetId)
            if (info != null) {
                if (w <= 0) w = info.minWidth
                if (h <= 0) h = info.minHeight
            }
        }
        if (w <= 0) w = 250
        if (h <= 0) h = 180
        return w to h
    }

    /**
     * 字号与内边距按桌面实际给的宽度连续插值。
     *
     * 不同手机 / 模拟器给 4×2 组件的宽度从 ~240dp 到 ~430dp 不等，
     * 固定三档会在中间尺寸突然跳变甚至溢出；这里以 330dp 为基准做幂函数缩放，
     * 日期最大、正文次之、辅助文字变化最小，并设下限防止过小。
     */
    private fun metrics(widthDp: Int, heightDp: Int): M {
        val w = widthDp.coerceIn(200, 520).toFloat()
        val k = (w / 330f).coerceIn(0.76f, 1.30f)
        // 高度很矮时整体再收一点，避免三行课程把考试区顶出去
        val hk = if (heightDp > 0) (heightDp / 175f).coerceIn(0.88f, 1.06f) else 1f
        fun f(base: Float, power: Float, min: Float): Float =
            (base * Math.pow(k.toDouble(), power.toDouble())).toFloat()
                .times(hk).coerceAtLeast(min)
        return M(
            day = f(42f, 1.05f, 30f),
            week = f(11f, 0.55f, 9f),
            name = f(14.5f, 0.5f, 11.5f),
            time = f(11f, 0.45f, 9.2f),
            footer = f(11f, 0.4f, 9.2f),
            examLabel = f(9.5f, 0.3f, 8.5f),
            exam = f(13f, 0.45f, 11f),
            examSub = f(10f, 0.45f, 9f),
            padH = (w * 0.054f).toInt().coerceIn(12, 24),
            padV = (w * 0.036f).toInt().coerceIn(9, 17)
        )
    }

    /** 单行课程的实际高度：课名 + 时间两行文字，最低保留 30dp 让色条放得下 */
    private fun rowHeight(m: M): Float =
        (m.name * 1.26f + m.time * 1.26f + 4f).coerceAtLeast(30f)

    /**
     * 按可用宽度估算能放下的字号：中文按 1 个字号宽、西文按 0.56 个字号宽。
     * RemoteViews 无法测量文本，只能用字数近似，避免窄组件上课程名被截断。
     */
    private fun fitTextSize(
        text: String,
        base: Float,
        availDp: Float,
        minSp: Float,
        fontScale: Float
    ): Float {
        if (text.isEmpty() || availDp <= 0f) return base
        var width = 0f
        for (ch in text) {
            width += if (ch.code >= 0x2E80) base else base * 0.56f
        }
        width *= fontScale
        if (width <= availDp) return base
        return (base * availDp / width).coerceAtLeast(minSp)
    }

    private fun loadPayload(context: Context): JSONObject? {
        val sp = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        val raw = sp.getString("flutter.widget.payload", null) ?: return null
        return try {
            JSONObject(raw)
        } catch (_: Exception) {
            null
        }
    }

    /** 当前周次 = 快照周次 + 距快照周一经过的周数 */
    private fun weekOf(payload: JSONObject): Int {
        val base = payload.optInt("week", 0)
        val monday = payload.optLong("monday", 0L)
        if (base <= 0 || monday <= 0L) return base
        val today = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val days = ((today.timeInMillis - monday) / 86400000L).toInt()
        return base + (if (days > 0) days / 7 else 0)
    }

    /** 指定星期与周次的课程，按节次升序 */
    private fun coursesFor(
        payload: JSONObject,
        weekday: Int,
        week: Int
    ): List<JSONObject> {
        val out = mutableListOf<JSONObject>()
        val arr = payload.optJSONArray("courses") ?: JSONArray()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            if (o.optInt("w") != weekday) continue
            val ws = o.optJSONArray("ws")
            if (ws != null && ws.length() > 0 && week > 0) {
                var hit = false
                for (j in 0 until ws.length()) {
                    if (ws.optInt(j) == week) {
                        hit = true
                        break
                    }
                }
                if (!hit) continue
            }
            out.add(o)
        }
        out.sortBy { it.optInt("s") }
        return out
    }

    /** 未结束的考试，按时间升序（第一场给主展示，第二场填补充信息） */
    private fun upcomingExams(payload: JSONObject): List<JSONObject> {
        val arr = payload.optJSONArray("exams") ?: return emptyList()
        val now = System.currentTimeMillis()
        val out = mutableListOf<JSONObject>()
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val at = o.optLong("at", 0L)
            if (at <= 0L) continue
            if (at + 2 * 60 * 60 * 1000L < now) continue // 结束超过 2 小时不再展示
            out.add(o)
        }
        out.sortBy { it.optLong("at") }
        return out
    }

    private fun daysLeft(at: Long): Int {
        val exam = Calendar.getInstance().apply {
            timeInMillis = at
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        val today = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        return ((exam.timeInMillis - today.timeInMillis) / 86400000L).toInt()
    }

    /** 读取 Flutter 设置中的节次作息；未配置时回退到默认表。 */
    private fun loadSectionTimes(context: Context): Map<Int, Pair<String, String>> {
        val out = defaultSectionTimes().toMutableMap()
        val sp = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val raw = sp.getString("flutter.settings_section_times", null) ?: return out
        for (token in raw.split(';')) {
            val parts = token.split('=', limit = 2)
            if (parts.size != 2) continue
            val section = parts[0].trim().toIntOrNull() ?: continue
            if (section !in 1..20) continue
            val value = parts[1].trim()
            if (value.isEmpty()) {
                out.remove(section)
                continue
            }
            val range = value.split('-')
            if (range.size != 2) continue
            val start = normalizeHm(range[0])
            val end = normalizeHm(range[1])
            if (start != null && end != null && end > start) {
                out[section] = start to end
            }
        }
        return out
    }

    private fun defaultSectionTimes(): Map<Int, Pair<String, String>> = mapOf(
        1 to ("08:10" to "08:55"),
        2 to ("09:00" to "09:45"),
        3 to ("10:15" to "11:00"),
        4 to ("11:05" to "11:50"),
        5 to ("14:30" to "15:15"),
        6 to ("15:20" to "16:05"),
        7 to ("16:30" to "17:15"),
        8 to ("17:20" to "18:05"),
        9 to ("19:30" to "20:15"),
        10 to ("20:25" to "21:10")
    )

    private fun normalizeHm(raw: String): String? {
        val parts = raw.trim().split(':')
        if (parts.size != 2) return null
        val h = parts[0].toIntOrNull() ?: return null
        val m = parts[1].toIntOrNull() ?: return null
        if (h !in 0..23 || m !in 0..59) return null
        return String.format("%02d:%02d", h, m)
    }

    private fun minutesOf(hm: String?): Int? {
        if (hm.isNullOrEmpty()) return null
        val parts = hm.split(':')
        val h = parts.getOrNull(0)?.toIntOrNull() ?: return null
        val m = parts.getOrNull(1)?.toIntOrNull() ?: return null
        return h * 60 + m
    }

    /** 正在上课时显示实时下课倒计时；低版本系统退化为隐藏。 */
    private fun bindCountdown(
        views: RemoteViews,
        cal: Calendar,
        times: Map<Int, Pair<String, String>>,
        ongoing: JSONObject?,
        nowMin: Int,
        viewId: Int = R.id.chrono_countdown
    ) {
        val endMin = ongoing?.let { minutesOf(times[it.optInt("e")]?.second) }
        val nowMs = nowMin * 60_000L +
            cal.get(Calendar.SECOND) * 1_000L +
            cal.get(Calendar.MILLISECOND)
        val remainMs = if (endMin == null) 0L else endMin * 60_000L - nowMs
        if (remainMs <= 0L) {
            views.setViewVisibility(viewId, View.GONE)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            views.setChronometer(
                viewId,
                SystemClock.elapsedRealtime() + remainMs,
                "距下课 %s",
                true
            )
            views.setChronometerCountDown(viewId, true)
            views.setViewVisibility(viewId, View.VISIBLE)
        } else {
            views.setViewVisibility(viewId, View.GONE)
        }
    }

    /** 在下一次上课 / 下课 / 零点时唤醒组件，及时移除已结束课程并刷新日期。 */
    private fun scheduleNextRefresh(
        context: Context,
        times: Map<Int, Pair<String, String>>,
        courses: List<JSONObject>
    ) {
        val nowCal = Calendar.getInstance()
        val now = nowCal.timeInMillis
        var next = Long.MAX_VALUE

        fun consider(minutes: Int?) {
            if (minutes == null) return
            val c = Calendar.getInstance().apply {
                timeInMillis = now
                set(Calendar.HOUR_OF_DAY, minutes / 60)
                set(Calendar.MINUTE, minutes % 60)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }
            if (c.timeInMillis > now + 1_000L) next = minOf(next, c.timeInMillis)
        }

        for (c in courses) {
            consider(minutesOf(times[c.optInt("s")]?.first))
            consider(minutesOf(times[c.optInt("e")]?.second))
        }
        val midnight = Calendar.getInstance().apply {
            timeInMillis = now
            add(Calendar.DAY_OF_YEAR, 1)
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 1)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
        if (midnight > now) next = minOf(next, midnight)
        if (next == Long.MAX_VALUE) return

        val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
        val manager = AppWidgetManager.getInstance(context)
        for ((cls, code) in arrayOf(
            TodayWidgetProvider::class.java to 9101,
            SmallWidgetProvider::class.java to 9103
        )) {
            if (manager.getAppWidgetIds(ComponentName(context, cls)).isEmpty()) continue
            val intent = Intent(context, cls).apply { action = ACTION_REFRESH }
            val pi = PendingIntent.getBroadcast(
                context,
                code,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            try {
                val canExact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                    am.canScheduleExactAlarms()
                if (canExact) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        am.setExactAndAllowWhileIdle(AlarmManager.RTC, next, pi)
                    } else {
                        am.setExact(AlarmManager.RTC, next, pi)
                    }
                } else {
                    am.set(AlarmManager.RTC, next, pi)
                }
            } catch (_: Exception) {
                try {
                    am.set(AlarmManager.RTC, next, pi)
                } catch (_: Exception) {
                    // 系统限制后台闹钟时交给 30 分钟周期刷新兜底
                }
            }
        }
    }

    /** 一组排版参数（字号单位 sp，间距单位 dp） */
    private class M(
        val day: Float,
        val week: Float,
        val name: Float,
        val time: Float,
        val footer: Float,
        val examLabel: Float,
        val exam: Float,
        val examSub: Float,
        val padH: Int,
        val padV: Int
    )

    companion object {
        const val ACTION_REFRESH = "cn.gdou.xiuhong.widget.REFRESH"
        const val ACTION_PET_TICK = "cn.gdou.xiuhong.widget.PET_TICK"
        private const val PET_ALARM_CODE = 9901
        private const val PET_SIZE_DP = 64

        /** 宠物动作播放间隔 */
        private const val PET_TICK_INTERVAL_MS = 15_000L

        /** 宠物动作 / 位置的变化粒度（分钟），与宠物动作表保持一致 */
        // 位置换档间隔：动画每 15 秒一轮，6 分钟只有 24 轮，
        // 边界处容易正好卡在动画播放中；放宽到 10 分钟（40 轮）后明显更稳。
        const val PET_BUCKET_MINUTES = 10

        /**
         * 15 秒一次的宠物闹钟（链式精确闹钟）。
         *
         * 每次自增动作序号，按固定顺序轮播动作；只有跨过 6 分钟档位时才重排位置，
         * 其余时候只让 [PetAnimator] 局部替换图片播一遍，避免整块组件闪一下。
         *
         * @return 这次是否需要播放一遍动作
         */
        fun onPetTick(context: Context): Boolean {
            // 先排下一次，保证即使这次跳过（熄屏 / 打盹）也能继续
            scheduleNextPetTick(context)
            val sp = context.getSharedPreferences(
                "FlutterSharedPreferences", Context.MODE_PRIVATE
            )
            val enabled = (sp.all["flutter.settings_pet_enabled"] as? Boolean) ?: true
            val motion = (sp.all["flutter.settings_pet_motion"] as? Boolean) ?: false
            if (!enabled || !motion) return false
            // 熄屏时不再推帧，省电；亮屏后会按下一次闹钟接着播
            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isInteractive) return false
            val cal = Calendar.getInstance()
            val bucket = cal.get(Calendar.HOUR_OF_DAY) * 60 +
                cal.get(Calendar.MINUTE) / PET_BUCKET_MINUTES
            val last = sp.getInt("flutter.widget_pet_bucket", -1)
            val changed = last != bucket
            // 动作严格按固定顺序轮播：序号每次推进一格，不会被「打盹」卡住
            val seq = sp.getInt("flutter.widget_pet_anim_seq", 0) + 1
            sp.edit().putInt("flutter.widget_pet_anim_seq", seq).apply()
            if (changed) {
                sp.edit().putInt("flutter.widget_pet_bucket", bucket).apply()
                refreshAll(context)
            }
            return true
        }

        /** 排下一次宠物闹钟：15 秒后触发，非唤醒闹钟，熄屏时不吵醒设备 */
        private fun scheduleNextPetTick(context: Context) {
            val sp = context.getSharedPreferences(
                "FlutterSharedPreferences", Context.MODE_PRIVATE
            )
            val enabled = (sp.all["flutter.settings_pet_enabled"] as? Boolean) ?: true
            val motion = (sp.all["flutter.settings_pet_motion"] as? Boolean) ?: false
            if (!enabled || !motion) return
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pi = petPendingIntent(context)
            val at = SystemClock.elapsedRealtime() + PET_TICK_INTERVAL_MS
            try {
                am.setExact(AlarmManager.ELAPSED_REALTIME, at, pi)
            } catch (e: SecurityException) {
                am.set(AlarmManager.ELAPSED_REALTIME, at, pi)
            }
        }

        private fun petPendingIntent(context: Context): PendingIntent =
            PendingIntent.getBroadcast(
                context, PET_ALARM_CODE,
                Intent(context, WidgetPetReceiver::class.java).setAction(ACTION_PET_TICK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

        /** 按设置开启 / 关闭 15 秒一次的宠物动作闹钟 */
        fun syncPetAlarm(context: Context) {
            val sp = context.getSharedPreferences(
                "FlutterSharedPreferences", Context.MODE_PRIVATE
            )
            val enabled = (sp.all["flutter.settings_pet_enabled"] as? Boolean) ?: true
            val motion = (sp.all["flutter.settings_pet_motion"] as? Boolean) ?: false
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pi = petPendingIntent(context)
            // 先清掉旧版本留下的 60 秒重复闹钟
            am.cancel(pi)
            if (enabled && motion) {
                scheduleNextPetTick(context)
            } else {
                pi.cancel()
            }
        }

        private const val SP = TypedValue.COMPLEX_UNIT_SP

        private val ROW_IDS = intArrayOf(R.id.row1, R.id.row2, R.id.row3)
        private val BAR_IDS = intArrayOf(R.id.bar1, R.id.bar2, R.id.bar3)
        private val TIME_IDS = intArrayOf(R.id.time1, R.id.time2, R.id.time3)
        private val NAME_IDS = intArrayOf(R.id.name1, R.id.name2, R.id.name3)

        /** 由 Flutter 调用：数据更新后主动刷新所有小组件 */
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (cls in arrayOf(
                TodayWidgetProvider::class.java,
                SmallWidgetProvider::class.java
            )) {
                val ids = manager.getAppWidgetIds(ComponentName(context, cls))
                if (ids.isEmpty()) continue
                val intent = Intent(context, cls).apply {
                    action = ACTION_REFRESH
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
                }
                context.sendBroadcast(intent)
            }
        }

        /** 通过长按图标快捷方式请求把「课表 + 考试」组件固定到桌面（API 26+）。
         *  桌面不支持时回调 [onManual]，由界面引导手动添加。 */
        fun requestPin(activity: android.app.Activity, onManual: () -> Unit) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                onManual()
                return
            }
            // MIUI/HyperOS 桌面虽然声称支持 requestPinAppWidget，但调用后只会回到桌面，
            // 既不弹确认框也不会真正添加组件，因此直接给出手动引导。
            val brand = (Build.MANUFACTURER + Build.BRAND).lowercase()
            if (brand.contains("xiaomi") || brand.contains("redmi") || brand.contains("poco")) {
                android.util.Log.i("HaipanWidget", "requestPin miui=true -> manual")
                onManual()
                return
            }
            val manager = AppWidgetManager.getInstance(activity)
            val supported = manager.isRequestPinAppWidgetSupported
            android.util.Log.i("HaipanWidget", "requestPin supported=$supported")
            if (!supported) {
                onManual()
                return
            }
            val ok = try {
                manager.requestPinAppWidget(
                    ComponentName(activity, TodayWidgetProvider::class.java),
                    null,
                    null
                )
            } catch (e: Exception) {
                android.util.Log.w("HaipanWidget", "requestPin failed", e)
                false
            }
            android.util.Log.i("HaipanWidget", "requestPin result=$ok")
            if (!ok) {
                onManual()
                return
            }
            // 部分桌面（如 MIUI）会返回成功但不弹任何界面：
            // 短暂等待后若 Activity 仍持有焦点，说明系统确认框没有出现，改用手动引导。
            activity.window.decorView.postDelayed({
                if (activity.isFinishing) return@postDelayed
                if (!activity.hasWindowFocus()) return@postDelayed
                onManual()
            }, 1500)
        }
    }
}
