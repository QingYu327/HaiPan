# 海畔 · 交接索引（给下一位助手）

> 生成时间：2026-12-02 17:10（北京时间）
> 交接人：上一轮 AI 助手
> 项目根目录：`d:\Lime\Documents\haipan app`

---

## 0. 先看这里（30 秒版）

- **项目**：Flutter 安卓客户端「海畔」，广油（广东石油化工学院）教务系统第三方客户端，含桌面小组件、提醒、空教室、学业统计等。
- **当前版本**：`1.0.4+4202`（versionName 1.0.4 / versionCode 4202）。
- **GitHub Release**：`v1.0.4+4202`（资产 `haipan-app-release.apk`）**不含** Batch145 之后的改动。
- **真机**：Redmi（`d4b532b4`）已装**正式签名**的 1.0.4+4202，**包含** Batch145–155 全部代码，数据未清。
- **下一步最要紧的事**：下次发版时把 Batch145–155 一起打进包（见 `07_OPEN_ISSUES.md`）。

## 1. 阅读顺序

| 顺序 | 文件 | 内容 |
|---|---|---|
| 1 | [01_PROJECT_OVERVIEW.md](01_PROJECT_OVERVIEW.md) | 项目是什么、技术栈、目录结构、关键模块 |
| 2 | [02_PROGRESS_AND_STATUS.md](02_PROGRESS_AND_STATUS.md) | 版本/发布链/真机状态、已完成与进行中 |
| 3 | [03_CHANGES_SUMMARY.md](03_CHANGES_SUMMARY.md) | **截至现在全部改动汇总**（Batch145–155 细节） |
| 4 | [04_USER_PREFERENCES.md](04_USER_PREFERENCES.md) | **用户开发习惯与喜好**（务必先读，避免返工） |
| 5 | [05_LESSONS_LEARNED.md](05_LESSONS_LEARNED.md) | 踩过的坑与结论（省时间） |
| 6 | [06_ENVIRONMENT_AND_OPS.md](06_ENVIRONMENT_AND_OPS.md) | 环境、命令、NAS/Worker、真机安装、GitHub |
| 7 | [07_OPEN_ISSUES.md](07_OPEN_ISSUES.md) | 未决问题、待办、建议方案 |

## 2. 权威文档在哪

- **改动流水账（最全）**：`docs/modification_log.md`（最新在最上面，每次改动必写）
- **架构**：`docs/ARCHITECTURE.md`
- **历史经验**：`docs/LESSONS_LEARNED.md`
- **接口说明**：`docs/empty_classroom_api.md`、`docs/select_course_api.md`、`docs/tcp_tunnel.md`、`docs/wfw_official_channel_final.md`
- **发版说明**：`docs/release_notes_v1.0.x.md`

> 交接文档只做「索引 + 结论」，细节以 `docs/modification_log.md` 为准。

## 3. 三条硬规则（别踩）

1. **不要随手加灰色说明小字**（用户明确要求，已写入项目记忆；只有必要的操作指引可以）。
2. **versionName 固定 1.0.4，只有构建号递增**；发版前跑 `tool/check_version.ps1`，上传 Release 后必须确认 `releases/latest` 指向新 tag。
3. **真机装包统一用 `adb install --no-streaming -r`**；debug/release 签名不同，互装必须先卸载（会清数据）。
