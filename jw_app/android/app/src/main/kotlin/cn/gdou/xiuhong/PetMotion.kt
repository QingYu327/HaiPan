package cn.gdou.xiuhong

/**
 * 小组件宠物的动作枚举与调度。
 *
 * 动作与 `桌面/新动作（按你的要求）` 的标准素材一一对应：
 * 每只宠物只有 2~3 个动作，每个动作 16 帧，按固定顺序轮播（不再随机挑动作）。
 * 帧由 [PetAnimator] 逐帧下发，只替换宠物图片，避免整块组件重建造成闪烁。
 */
enum class PetAction {
    PREEN, FLAP,         // 海鸥
    WALK, SLEEP,         // 橘猫
    SPOUT, DIVE,         // 小鲸鱼
    CRAWL, SHELL, PEEK   // 寄居蟹
}

/** 宠物形象：1 海鸥 / 2 橘猫 / 3 鲸鱼 / 4 寄居蟹；0 按当天日期随机固定一只 */
fun petTypeOf(typePref: Int, dayOfYear: Int): Int =
    if (typePref in 1..4) typePref else (dayOfYear % 4) + 1

/** 每只宠物的动作轮播顺序：写死成固定循环，依次播放 */
fun actionCycle(type: Int): List<PetAction> = when (type) {
    1 -> listOf(PetAction.PREEN, PetAction.FLAP)
    // 橘猫多走几轮再打盹，避免刚趴下就起来
    2 -> listOf(PetAction.WALK, PetAction.WALK, PetAction.WALK, PetAction.SLEEP)
    3 -> listOf(PetAction.DIVE, PetAction.SPOUT)
    else -> listOf(PetAction.CRAWL, PetAction.PEEK, PetAction.SHELL)
}

/** 第 [seq] 次播放该用哪个动作：按 [actionCycle] 依次轮播 */
fun actionAt(type: Int, seq: Int): PetAction {
    val cycle = actionCycle(type)
    val i = ((seq % cycle.size) + cycle.size) % cycle.size
    return cycle[i]
}
