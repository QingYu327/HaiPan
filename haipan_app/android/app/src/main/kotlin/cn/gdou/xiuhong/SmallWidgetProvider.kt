package cn.gdou.xiuhong

/**
 * 桌面小组件：2×2 紧凑版。
 *
 * 只显示大日期、下一节课程与今日剩余课程数，
 * 布局见 `widget_today_small.xml`，数据与刷新逻辑复用 [ScheduleWidgetBase]。
 */
class SmallWidgetProvider : ScheduleWidgetBase() {

    override val withExam: Boolean = false
    override val isSmall: Boolean = true
}
