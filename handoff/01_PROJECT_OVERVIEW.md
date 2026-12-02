# 01 · 项目概览

## 1. 是什么

「海畔」是**广东石油化工学院（广油）教务系统**的非官方安卓客户端，Flutter 实现。
核心能力：

- 课表（含实践课、情侣课表 Beta）、成绩与绩点、考试日程、学业进度
- 空教室查询与常用教室收藏
- 上课 / 考试提醒（精确闹钟 + 通知直达）
- 桌面小组件（4×2 宽版、2×2 紧凑版，含桌面宠物动画）
- 校外访问（学校官方 WEBVPN / 自建隧道）、APP 准入、公告、更新

## 2. 技术栈

| 层 | 选型 |
|---|---|
| 客户端 | Flutter 3.35+/Dart 3.7，Riverpod 状态管理 |
| 原生 | Kotlin（小组件 AppWidget、AlarmManager、MethodChannel、WebView 代理） |
| 网络 | Dio + Cookie 会话；自签 TLS + SPKI 指纹固定 |
| 缓存 | 本地 JSON 缓存（`LocalCache`），离线优先 |
| 后端 | Node 18 无依赖 `backend/server.js`，Docker 部署在 NAS |
| 备用后端 | Cloudflare Worker `backend/worker.js` |
| 官网 | `site/`（静态站） |

## 3. 目录结构

```
haipan app/
├─ jw_app/                 # Flutter 客户端（主工程）
│  ├─ lib/
│  │  ├─ api/              # jw_client、jw_apis、cas_auth、usage_api
│  │  ├─ providers/        # session / data / settings
│  │  ├─ ui/               # 页面（timetable、grade、exam、profile、widgets…）
│  │  ├─ theme/            # ink_tokens 设计令牌、页面转场
│  │  └─ util/             # 隧道、通知、小组件同步、日志、学期工具
│  ├─ android/             # 原生：小组件、闹钟、Channel
│  ├─ tool/check_version.ps1
│  └─ pubspec.yaml         # version: 1.0.4+4202
├─ backend/
│  ├─ server.js            # NAS 自托管 API（设备认证/隧道/公告/统计/故障日志）
│  └─ worker.js            # Cloudflare Worker（备用 + /logs 读取）
├─ docs/                   # 项目文档（modification_log 最重要）
├─ site/                   # 官网
├─ handoff/                # ← 本交接文件夹
└─ design/、dist/、.screenshots/ 等
```

## 4. 三条访问通道（理解这个才能读懂会话逻辑）

| 通道 | 说明 | Cookie 域 |
|---|---|---|
| 校园网直连 | 校内直连 `jw.gdou.edu.cn` | `jw.gdou.edu.cn` |
| 官方 WEBVPN（wfw） | `wfw.gdou.edu.cn/https://jw.gdou.edu.cn/...` 反代 | `wfw.gdou.edu.cn`（另有网关会话 `WFWSESSID`） |
| 自建隧道（公网通道） | 手机本地 CONNECT 代理 → NAS → 校园网内转发到教务 | 与直连相同（透明） |

要点：
- **直连与 wfw 是两套独立会话，不能共享**（详见 `03_CHANGES_SUMMARY.md` Batch150 结论）。
- 自建隧道是透明代理，**不需要二次登录**，但需要 `allow_app` 白名单。
- 每条通道各自登录过一次后，来回切换可以免登录（`switchToOtherChannelIfAlive` + `reenterWfw`）。

## 5. 云端服务

- NAS：`192.168.6.137`，容器 `haipan-api`，宿主 `18080 → 容器 8080`（另有 TLS 8443）。
- Worker：`https://gdouapi.cjhong.top`（统计上报、故障日志、公告、/gates）。
- 数据文件：`/vol1/1000/docker/haipan-api/data/haipan.json`；
  故障日志 `data/faults/faults-YYYY-MM-DD.jsonl`；服务日志 `data/logs/haipan-YYYY-MM-DD.log`。
