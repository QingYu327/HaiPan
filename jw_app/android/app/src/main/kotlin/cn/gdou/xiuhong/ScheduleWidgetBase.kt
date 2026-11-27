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
 * 两个子类共用同一套布局与渲染逻辑：
 * - [TodayWidgetProvider]：课表 + 考试倒计时（完整信息）
 * - [ScheduleOnlyWidgetProvider]：仅课表，不显示考试
 *
 * 字号、内边距与可见行数都按桌面实际给的尺寸（OPTION_APPWIDGET_MIN_WIDTH /
 * MIN_HEIGHT，单位 dp）实时计算，因此在 2x2、4x3、4x5 等不同空余空间里
 * 都能自动放大或收缩，尽量把当天课程完整显示出来。
 *
 * 数据由 Flutter 侧（HomeWidgetSync）写入 FlutterSharedPreferences 的
 * `flutter.widget.payload`，这里只负责按当前时间筛选并渲染，
 * 因此不打开 App 也能在跨天后通过 updatePeriodMillis 自动刷新。
 */
abstract class ScheduleWidgetBase : AppWidgetProvider() {

    /** 是否展示考试倒计时区块 */
    protected abstract val withExam: Boolean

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
        for (id in ids) manager.updateAppWidget(id, build(context, manager, id))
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
        val views = RemoteViews(context.packageName, R.layout.widget_today)
        // 外观由 App 内「小组件外观」控制：跟随系统 / 浅色玻璃 / 深色玻璃
        applySkin(views, context)
        views.setOnClickPendingIntent(R.id.widget_root, openIntent(context, 0, 8801))
        views.setOnClickPendingIntent(R.id.exam_section, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_exam, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_exam_sub, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_exam2, openIntent(context, 2, 8802))
        views.setOnClickPendingIntent(R.id.tv_tomorrow, openIntent(context, 0, 8801))

        val (widthDp, heightDp) = widgetSize(context, manager, widgetId)
        val m = metrics(widthDp)
        // RemoteViews 的 padding 单位是像素，这里把 dp 排版参数换算过去
        val density = context.resources.displayMetrics.density
        fun px(value: Int): Int = (value * density).toInt()

        // 整体排版参数
        views.setViewPadding(
            R.id.widget_content, px(m.padH), px(m.padV), px(m.padH), px(m.padV)
        )
        views.setTextViewTextSize(R.id.tv_title, SP, m.title)
        views.setTextViewTextSize(R.id.tv_meta, SP, m.meta)
        views.setTextViewTextSize(R.id.tv_date, SP, m.meta)

        val payload = loadPayload(context)
        val times = loadSectionTimes(context)
        val cal = Calendar.getInstance()
        val weekday = ((cal.get(Calendar.DAY_OF_WEEK) + 5) % 7) + 1 // 周一=1 … 周日=7
        val dayNames = arrayOf("周一", "周二", "周三", "周四", "周五", "周六", "周日")
        val weekLabel = payload?.let { weekOf(it) } ?: 0
        val date = "${cal.get(Calendar.YEAR)}年${cal.get(Calendar.MONTH) + 1}月" +
            "${cal.get(Calendar.DAY_OF_MONTH)}日"
        views.setTextViewText(R.id.tv_title, "今日课表")
        views.setTextViewText(R.id.tv_meta, "")
        views.setTextViewText(
            R.id.tv_date,
            "$date ${dayNames[weekday - 1]}" +
                (if (weekLabel > 0) " · 第${weekLabel}周" else "")
        )
        views.setTextViewTextSize(R.id.chrono_countdown, SP, m.meta)

        // 明天的课与之后要考的试，用于填充空余高度
        val allCourses = payload?.let { coursesFor(it, weekday, weekLabel) } ?: emptyList()
        val nowMin = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        // 已到下课时间的课程自动移除
        val courses = allCourses.filter { c ->
            val end = minutesOf(times[c.optInt("e")]?.second)
            end == null || end > nowMin
        }
        val tomorrowWeekday = if (weekday == 7) 1 else weekday + 1
        val tomorrowWeek = if (weekday == 7) weekLabel + 1 else weekLabel
        val tomorrow = payload?.let { coursesFor(it, tomorrowWeekday, tomorrowWeek) } ?: emptyList()
        val exams = payload?.let { upcomingExams(it) } ?: emptyList()

        // 正在上的课：用 Chronometer 做实时下课倒计时（无需每分钟刷新）
        val ongoing = courses.firstOrNull { c ->
            val s = minutesOf(times[c.optInt("s")]?.first) ?: return@firstOrNull false
            val e = minutesOf(times[c.optInt("e")]?.second) ?: return@firstOrNull false
            nowMin >= s && nowMin < e
        }
        bindCountdown(views, cal, times, ongoing, nowMin)


        // 高度预算（dp 近似）：先按一行考试估算可见课程行数
        // 头部把日期并到标题同一行，只按一行高度计算；考试区预留主考试与面板内边距
        val headerH = m.title * 1.35f + 6f
        val rowH = m.name * 1.22f + m.room * 1.18f + m.gap * 2f + 1f
        val moreH = m.meta * 1.45f + 2f
        val extraH = m.meta * 1.45f + 4f
        val examH = if (withExam) {
            m.examLabel * 1.3f + m.exam * 1.4f + m.examSub * 1.25f + 22f
        } else 0f
        val avail = heightDp - m.padV * 2f - headerH - examH - 4f

        // 每两门课之间额外占 1dp 分隔线
        val rowBlock = rowH + 1f
        var rows = (avail / rowBlock).toInt().coerceIn(1, MAX_ROWS)
        if (courses.isNotEmpty() && courses.size > rows) {
            rows = ((avail - moreH) / rowBlock).toInt().coerceIn(1, MAX_ROWS)
        }
        val visible = courses.size.coerceAtMost(rows)
        val overflow = courses.size > visible
        var rest = avail - visible * rowH -
            (visible - 1).coerceAtLeast(0) -
            (if (overflow) moreH else 0f)

        // 空余区域依次补充：明天第一门课 → 下一场考试
        val showTomorrow = rest >= extraH
        if (showTomorrow) rest -= extraH
        val showExam2 = withExam && exams.size >= 2 && rest >= extraH

        // 考试区块：仅「完整」组件显示
        views.setViewVisibility(R.id.exam_section, if (withExam) View.VISIBLE else View.GONE)
        if (withExam) {
            views.setTextViewTextSize(R.id.tv_exam_label, SP, m.examLabel)
            views.setTextViewTextSize(R.id.tv_exam, SP, m.exam)
            views.setTextViewTextSize(R.id.tv_exam_sub, SP, m.examSub)
            views.setTextViewTextSize(R.id.tv_exam2, SP, m.room)
            bindExam(views, exams, showExam2)
        }

        for (i in 0 until MAX_ROWS) {
            if (i >= visible) {
                views.setViewVisibility(ROW_IDS[i], View.GONE)
                continue
            }
            val c = courses[i]
            views.setViewVisibility(ROW_IDS[i], View.VISIBLE)
            views.setViewPadding(ROW_IDS[i], 0, px(m.gap), 0, px(m.gap))
            views.setTextViewTextSize(TIME_IDS[i], SP, m.time)
            views.setTextViewTextSize(NAME_IDS[i], SP, m.name)
            views.setTextViewTextSize(ROOM_IDS[i], SP, m.room)
            views.setTextViewText(NAME_IDS[i], c.optString("n"))

            val start = times[c.optInt("s")]?.first ?: ""
            val end = times[c.optInt("e")]?.second ?: ""
            val range = when {
                start.isNotEmpty() && end.isNotEmpty() -> "$start-$end"
                start.isNotEmpty() -> start
                else -> end
            }
            val room = c.optString("r")
            if (m.showTime) {
                // 时间栏上下两行显示起止时间，如 08:10 / 08:55
                val column = when {
                    start.isNotEmpty() && end.isNotEmpty() -> "$start\n$end"
                    else -> range
                }
                views.setViewVisibility(
                    TIME_IDS[i], if (column.isEmpty()) View.GONE else View.VISIBLE
                )
                views.setTextViewText(TIME_IDS[i], column)
                views.setTextViewText(ROOM_IDS[i], room)
                views.setViewVisibility(
                    ROOM_IDS[i], if (room.isEmpty()) View.GONE else View.VISIBLE
                )
            } else {
                // 窄组件把时间范围并入地点一行，把整行宽度留给课程名
                views.setViewVisibility(TIME_IDS[i], View.GONE)
                val line = listOf(range, room)
                    .filter { it.isNotEmpty() }
                    .joinToString(" · ")
                views.setTextViewText(ROOM_IDS[i], line)
                views.setViewVisibility(
                    ROOM_IDS[i], if (line.isEmpty()) View.GONE else View.VISIBLE
                )
            }
        }

        // 只在前两门相邻课程之间画细线
        for (i in 0 until MAX_ROWS - 1) {
            views.setViewVisibility(
                DIVIDER_IDS[i], if (i < visible - 1) View.VISIBLE else View.GONE
            )
        }

        views.setTextViewTextSize(R.id.tv_empty, SP, m.name)
        views.setTextViewText(
            R.id.tv_empty,
            if (allCourses.isNotEmpty() && courses.isEmpty()) "今日课程已结束" else "今日无课"
        )
        views.setViewVisibility(
            R.id.tv_empty,
            if (courses.isEmpty()) View.VISIBLE else View.GONE
        )

        views.setTextViewTextSize(R.id.tv_more, SP, m.meta)
        if (overflow) {
            views.setViewVisibility(R.id.tv_more, View.VISIBLE)
            views.setTextViewText(
                R.id.tv_more, "还有 ${courses.size - visible} 门课 · 点开查看"
            )
        } else {
            views.setViewVisibility(R.id.tv_more, View.GONE)
        }

        views.setTextViewTextSize(R.id.tv_tomorrow, SP, m.room)
        if (showTomorrow) {
            val text = if (tomorrow.isEmpty()) {
                "明天无课"
            } else {
                val first = tomorrow.first()
                val extra = if (tomorrow.size > 1) " 等${tomorrow.size}门" else ""
                val start = times[first.optInt("s")]?.first ?: ""
                val prefix = if (start.isEmpty()) "" else "$start "
                "明天 $prefix${first.optString("n")}$extra"
            }
            views.setTextViewText(R.id.tv_tomorrow, text)
            views.setViewVisibility(R.id.tv_tomorrow, View.VISIBLE)
        } else {
            views.setViewVisibility(R.id.tv_tomorrow, View.GONE)
        }
        scheduleNextRefresh(context, times, allCourses)
        return views
    }

    /**
     * 按 App 设置切换液态玻璃配色。
     * RemoteViews 只能修改资源与颜色，不能实时模糊，因此外观用两套分层玻璃 drawable 实现。
     */
    private fun applySkin(views: RemoteViews, context: Context) {
        val sp = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        // Flutter 侧把 int 存为 Long，直接 getInt 会抛 ClassCastException
        val mode = (sp.all["flutter.settings_widget_skin"] as? Number)?.toInt() ?: 0
        val dark = when (mode) {
            1 -> false
            2 -> true
            else -> (context.resources.configuration.uiMode and
                Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
        }
        views.setInt(
            R.id.widget_root, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_dark else R.drawable.widget_liquid_light
        )
        views.setInt(
            R.id.exam_section, "setBackgroundResource",
            if (dark) R.drawable.widget_liquid_panel_dark
            else R.drawable.widget_liquid_panel_light
        )
        // 不透明度叠加层：0 最通透，100 最厚实，不改变圆角与文字
        views.setInt(
            R.id.widget_glass_tint, "setBackgroundResource",
            if (dark) R.drawable.widget_glass_tint_dark
            else R.drawable.widget_glass_tint_light
        )
        val opacity = ((sp.all["flutter.settings_widget_opacity"] as? Number)
            ?.toInt() ?: 60).coerceIn(0, 100)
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
        val divider = context.getColor(
            if (dark) R.color.widget_liq_divider_dark else R.color.widget_liq_divider_light
        )

        val strongIds = intArrayOf(R.id.tv_title, R.id.tv_empty) + NAME_IDS
        for (id in strongIds) views.setTextColor(id, text)
        val mutedIds = intArrayOf(
            R.id.tv_date, R.id.tv_meta, R.id.tv_more, R.id.tv_tomorrow,
            R.id.tv_exam_label, R.id.tv_exam_sub, R.id.tv_exam2
        ) + TIME_IDS + ROOM_IDS
        for (id in mutedIds) views.setTextColor(id, muted)
        views.setTextColor(R.id.chrono_countdown, accent)
        views.setTextColor(R.id.tv_exam, accent)
        for (id in DIVIDER_IDS) views.setInt(id, "setBackgroundColor", divider)
    }

    private fun bindExam(views: RemoteViews, exams: List<JSONObject>, showSecond: Boolean) {
        val exam = exams.firstOrNull()
        if (exam == null) {
            views.setTextViewText(R.id.tv_exam, "暂无考试安排")
            views.setTextViewText(R.id.tv_exam_sub, "")
            views.setTextViewText(R.id.tv_exam2, "")
            views.setViewVisibility(R.id.tv_exam2, View.GONE)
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
        // 年份已在顶部日期显示，这里只留月日，避免重复信息
        views.setTextViewText(
            R.id.tv_exam_sub,
            "${c.get(Calendar.MONTH) + 1}月${c.get(Calendar.DAY_OF_MONTH)}日 $hm" +
                if (place.isEmpty()) "" else " · $place"
        )

        val second = if (showSecond) exams.getOrNull(1) else null
        if (second == null) {
            views.setTextViewText(R.id.tv_exam2, "")
            views.setViewVisibility(R.id.tv_exam2, View.GONE)
        } else {
            val c2 = Calendar.getInstance().apply { timeInMillis = second.optLong("at") }
            val hm2 = String.format(
                "%02d:%02d",
                c2.get(Calendar.HOUR_OF_DAY), c2.get(Calendar.MINUTE)
            )
            views.setTextViewText(
                R.id.tv_exam2,
                "下一场 ${c2.get(Calendar.MONTH) + 1}月" +
                    "${c2.get(Calendar.DAY_OF_MONTH)}日 $hm2 ${second.optString("n")}"
            )
            views.setViewVisibility(R.id.tv_exam2, View.VISIBLE)
        }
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
     * 三档字号：只由宽度（列数）决定，保证同宽的「仅课表」与「课表 + 考试」字号完全一致；
     * 高度只影响能显示多少行、是否补充明天与下一场考试。
     */
    private fun metrics(widthDp: Int): M {
        return when {
            widthDp < 210 -> M(
                title = 14f, meta = 10.5f, time = 11f, name = 14f, room = 10.5f,
                examLabel = 10.5f, exam = 13f, examSub = 10.5f,
                padH = 12, padV = 10, gap = 2, showTime = widthDp >= 190
            )
            widthDp >= 420 -> M(
                title = 18f, meta = 13.5f, time = 14f, name = 18.5f, room = 13.5f,
                examLabel = 13f, exam = 17f, examSub = 13.5f,
                padH = 18, padV = 14, gap = 5, showTime = true
            )
            else -> M(
                title = 15f, meta = 12f, time = 12f, name = 15.5f, room = 12f,
                examLabel = 12f, exam = 14.5f, examSub = 12f,
                padH = 16, padV = 12, gap = 3, showTime = true
            )
        }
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

    /** 正在上课时显示实时下课倒计时；低版本系统退化为静态分钟数。 */
    private fun bindCountdown(
        views: RemoteViews,
        cal: Calendar,
        times: Map<Int, Pair<String, String>>,
        ongoing: JSONObject?,
        nowMin: Int
    ) {
        val endMin = ongoing?.let { minutesOf(times[it.optInt("e")]?.second) }
        val nowMs = nowMin * 60_000L +
            cal.get(Calendar.SECOND) * 1_000L +
            cal.get(Calendar.MILLISECOND)
        val remainMs = if (endMin == null) 0L else endMin * 60_000L - nowMs
        if (remainMs <= 0L) {
            views.setViewVisibility(R.id.chrono_countdown, View.GONE)
            views.setViewVisibility(R.id.tv_meta, View.GONE)
            views.setViewVisibility(R.id.tv_date, View.VISIBLE)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            views.setChronometer(
                R.id.chrono_countdown,
                SystemClock.elapsedRealtime() + remainMs,
                "距下课 %s",
                true
            )
            views.setChronometerCountDown(R.id.chrono_countdown, true)
            views.setViewVisibility(R.id.chrono_countdown, View.VISIBLE)
            views.setViewVisibility(R.id.tv_meta, View.GONE)
            // 倒计时接管右上角，避免与日期文字重叠
            views.setViewVisibility(R.id.tv_date, View.GONE)
        } else {
            val mins = ((remainMs + 59_999L) / 60_000L).toInt().coerceAtLeast(1)
            views.setViewVisibility(R.id.chrono_countdown, View.GONE)
            views.setTextViewText(R.id.tv_meta, "距下课 $mins 分")
            views.setViewVisibility(R.id.tv_meta, View.VISIBLE)
            views.setViewVisibility(R.id.tv_date, View.GONE)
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
            ScheduleOnlyWidgetProvider::class.java to 9102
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
        val title: Float,
        val meta: Float,
        val time: Float,
        val name: Float,
        val room: Float,
        val examLabel: Float,
        val exam: Float,
        val examSub: Float,
        val padH: Int,
        val padV: Int,
        val gap: Int,
        val showTime: Boolean
    )

    companion object {
        const val ACTION_REFRESH = "cn.gdou.xiuhong.widget.REFRESH"

        private const val MAX_ROWS = 8
        private const val SP = TypedValue.COMPLEX_UNIT_SP

        private val ROW_IDS = intArrayOf(
            R.id.row1, R.id.row2, R.id.row3, R.id.row4,
            R.id.row5, R.id.row6, R.id.row7, R.id.row8
        )
        private val TIME_IDS = intArrayOf(
            R.id.time1, R.id.time2, R.id.time3, R.id.time4,
            R.id.time5, R.id.time6, R.id.time7, R.id.time8
        )
        private val NAME_IDS = intArrayOf(
            R.id.name1, R.id.name2, R.id.name3, R.id.name4,
            R.id.name5, R.id.name6, R.id.name7, R.id.name8
        )
        private val ROOM_IDS = intArrayOf(
            R.id.room1, R.id.room2, R.id.room3, R.id.room4,
            R.id.room5, R.id.room6, R.id.room7, R.id.room8
        )
        private val DIVIDER_IDS = intArrayOf(
            R.id.divider1, R.id.divider2, R.id.divider3, R.id.divider4,
            R.id.divider5, R.id.divider6, R.id.divider7
        )

        /** 由 Flutter 调用：数据更新后主动刷新所有小组件 */
        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (cls in arrayOf(
                TodayWidgetProvider::class.java,
                ScheduleOnlyWidgetProvider::class.java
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
