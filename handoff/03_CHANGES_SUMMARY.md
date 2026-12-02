# 03 · 改动汇总（Batch145–155，截至 2026-12-02 17:10）

> 更早的批次（≤144）见 `docs/modification_log.md`。
> 下表是「这一轮对话」的全部改动，按时间倒序排列（最新在上）。

| Batch | 主题 | 关键文件 | 状态 |
|---|---|---|---|
| 155 | 隧道 403 真因是白名单，不再逐节点空等 | `lib/util/campus_tunnel.dart` | 已装真机 |
| 154 | 学期自动回退时弹提示 + W 级日志；小组件空考试不再覆盖 | `ui/widgets/common.dart`、`ui/exam/exam_page.dart`、`ui/grade/grade_page.dart`、`util/home_widget.dart` | 已装真机 |
| 153 | 考试/成绩把登录页当空数据 → 误回退学期（自愈重试 + 明确报错 + 空结果不落盘） | `api/jw_apis.dart`、`providers/data_providers.dart` | 已装真机 |
| 152 | 4×2 小组件倒计时改为独立状态行 | `android/.../ScheduleWidgetBase.kt`、`res/layout/widget_today.xml` | 已装真机 |
| 151 | 用户列表按加入时间排序（后端 `joined` + 日志回填；客户端显示 `MM-DD 加入`） | `backend/server.js`、`api/usage_api.dart`、`ui/profile/usage_page.dart` | 后端已部署 |
| 150 | 小组件快照缺考试（任一数据即同步、缺失沿用上次、失败补拉） | `util/home_widget.dart`、`providers/data_providers.dart` | 已装真机 |
| 149 | 去掉空教室结果区展开按钮与灰色小字；正式包装机；写入「禁止灰色小字」约定 | `ui/profile/favorite_rooms_page.dart`、`ui/widgets/ink_page.dart`、`ui/widgets/app_icons.dart` | 已装真机 |
| 148 | 周次下拉与 `InkSelect` 视觉对齐；楼栋快捷筛选；教室行去楼名前缀 | 同上 | 已装真机 |
| 147 | 空教室选择器收纳（周次一行摘要 + 4×5 弹层；星期/节次单行格子）+ 按当前时间预选 | 同上 | 已装真机 |
| 146 | SSO 登录后探针误判「未建立会话」→ 重试 3 次 + 探针留痕 | `providers/session_provider.dart`、`api/jw_client.dart` | 已装真机 |
| 145 | 故障日志双端备份（NAS `POST /report`、`GET /faults`）；真机改用 `--no-streaming` | `backend/server.js`、`api/usage_api.dart`、`util/error_reporter.dart` | 后端已部署 |

## 关键实现要点（便于快速接手）

### 故障日志双端（145）
- 服务端：`FAULT_DIR=$DATA_DIR/faults`，按天文件，保留 30 天；`POST /report` 限流 `RATE.report`；`GET /faults?day=` 仅管理员。
- 客户端：`UsageTracker.reportFaults` 用 `Future.wait` 同时写 Worker 与 NAS，任一成功即成功；失败只记 **D 级**日志（避免上报回环）。
- 已验证：真机上 21:21 的 E 级日志两端都能查到。

### 登录探针（146）
- `loginWithSso`：回填 Cookie 后探针失败会重试 3 次（1s/2s 退避），网络异常也先重试。
- `probeLoggedIn`：非瞬时错误的分支补了 D 级日志（打印 HTTP 码/异常类型）。

### 空教室页（147/148/149）
- 周次一行摘要（`第 14 周（本周）` / `第 3–8 周` / `已选 10 周（1、3、5…）`），点击开 `showInkSheet`：本周/单周/双周/全部 + 4×5 网格 + 取消/确定（确认才写回）。
- 星期 7 格、节次 10 格，各一行等分格子。
- 进页面预选：当前教学周（`TermUtils.estimatedCurrentWeek`）+ 今天 + 按作息表算出的当前节次（`SectionTimes`，课间取下一节、课后取最后一节）。
- 结果区：楼栋快捷筛选胶囊（带数量，选中自动展开）、搜索、只看可借；教室名去掉楼栋前缀；星标按钮 34×30。
- **不要**再加「展开/收起」全局按钮、不要加灰色条件摘要（用户明确否掉）。

### 小组件（150/152）
- `HomeWidgetSync.update({timetable, exams})` 都是可选：缺哪边就沿用上一次快照；考试为空也沿用（过期项由原生按时间过滤）。
- 同步 provider 只要任一边有数据就写；考试拉取失败会补拉 2 次（3s 间隔）。
- 4×2 倒计时从课程行右侧移到顶部独立行 `wide_head`（`正在上课 距下课 mm:ss`）；`petArea/applyPet` 增加 `headH` 参数。

### 用户列表排序（151）
- `state.joined` 记录学号首次上报时间；`GET /` 按它升序，老账号用 `users` 数组下标参与排序。
- 启动时从按天日志的 `stat report xh=` 回填（本次补了 15 个账号）。
- 客户端 `fetchCount` 多解析 `joined`，行右侧标签显示 `12-01 加入`。

### 考试/成绩误回退学期（153/154）
- 根因：会话未就绪时教务返回 **302 + HTML**，`tryDecode` 得非 Map → 被当成空列表 → 页面 `autoFallbackTerm` 回退学期；空列表还落盘 10 分钟。
- 修复：非 Map 抛异常 → `_rewarmJwSession`（probe + `reenterWfw`）→ 重试一次；仍失败显示重试；空结果不落盘。
- 回退时弹 toast：`2026-上 暂无考试数据，已自动切到 2025-下`，日志提到 W 级。

### 隧道 403（155）
- 403 来自后端 `enterUserTunnel` 的 `appAllowed(xh)`（`xh===ADMIN || allow_app` 白名单），**与节点无关**。
- 客户端收到 403 立即停止轮询所有入口，抛「该学号未开通公网通道（403）」。
