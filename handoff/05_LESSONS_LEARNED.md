# 05 · 经验教训（踩过的坑）

> 按「症状 → 原因 → 正确做法」组织，直接照做可以少走几小时弯路。

## 1. 真机安装

| 症状 | 原因 | 做法 |
|---|---|---|
| `INSTALL_FAILED_USER_RESTRICTED: Install canceled by user` | MIUI 拦截的是**流式安装（Streamed Install）**，与签名/用户限制无关 | `adb install --no-streaming -r <apk>`；失败原样重试一次通常就过 |
| debug 装不上正式包（反之亦然） | 签名不同 | 先 `adb uninstall`（**会清数据**），再装 |
| logcat 里 `AdbInstallActivity` 一闪而过 | 同上，MIUI 的确认页自动拒绝 | 同上，别浪费时间点「继续安装」 |

## 2. GitHub Release

- tag 含 `+`（如 `v1.0.4+4202`）时，创建 Release 带的 `make_latest=true` **不生效**，
  `/releases/latest` 仍指旧版；必须 `PATCH /repos/{owner}/{repo}/releases/{id}` 并复查。
- 资产必须二进制上传；PowerShell 表单上传会得到损坏/被包裹的文件。
- 本机 `github.com:443` 常被阻断：`api.github.com` 可直连（建 Release/传资产用它），
  `git push` 有时可用；需要时用临时 Node CONNECT 代理（脚本见 `06_ENVIRONMENT_AND_OPS.md`）。

## 3. 教务接口与会话

- **会话未就绪时，教务可能返回 302 或 HTTP 200 + HTML 登录页**。
  如果解析层把「非 JSON」当成空列表，界面就会「没数据 → 自动回退学期」，并且空结果还会被缓存 10 分钟。
  正确做法：非 Map 一律抛异常 → 自愈（`probeLoggedIn` / `reenterWfw`）→ 重试一次 → 仍失败显示重试；
  **空结果不落盘**。
- 直连（jw 域）与官方 WEBVPN（wfw 域 + `WFWSESSID`）是**两套独立会话**，无法共享；
  能做到的是「各登录一次后永久免登录」。
- `reenterWfw()` 可以在没有密码/验证码的情况下重新拿到教务子会话（门户会话还在时），
  比让用户重新登录划算得多。
- 多因子（短信/企业微信）是学校策略，客户端只能照流程走；
  「信任设备」靠按通道落盘的 CAS Cookie，换通道等于换设备指纹。

## 4. 小组件

- `RemoteViews` 只能用受支持控件；普通 `View` 会让布局 inflate 失败。
- 桌面进程不会自动播放动图：动画要用 `partiallyUpdateAppWidget` 逐帧替换图片（见 `PetAnimator.kt`）。
- 快照同步不要要求「课表和考试都齐了才写」：先到的一边会被另一边拖住，
  考试区就会长期缺失。改为可选参数 + 缺失沿用上次。
- 倒计时用 `Chronometer` 时**不要**放在课程文字右侧：文字变长（59:59 → 1:00:00）会把左侧挤成省略号；
  放到独立一行（与 2×2 一致）。

## 5. 本仓库的坑

- `AppLog` 写文件是「**新在前**」（倒序），读 `app.log` 时别按时间正序误判。
- 正式包不可调试：`run-as` 读不到私有目录。要拿 D 级日志只能让用户用 App 内
  「设置 → 错误修复 → 导出日志」。
- 后端改完必须 `docker compose up -d --build`（只重启容器不生效）；NAS 上 `sudo -n` 不可用，
  需要把密码从 stdin 喂给 `sudo -S`（见 `nas_deploy.py`）。
- `backend/server.js` 的 `state` 结构变更新增字段时，记得同时改 `load()` 的默认值，
  否则重启后字段丢失。
- 云端故障日志只收 W/E 级，且 `error_reporter.dart` 的 `_skipTags` 会过滤「提醒诊断」「学期回退」；
  想让某类事件上报，要么用 W 且不在 skipTags，要么调整 skipTags。
- 多用户日志是混在一起的：同一份 `/logs` 里有不同学号的设备，看 `xh` 字段区分，
  不要把别人的 403 当成自己的问题。
