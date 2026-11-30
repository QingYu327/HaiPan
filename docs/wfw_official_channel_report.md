# 广东海洋大学官方 WebVPN（wfw）通道实测与结论

> 实测日期：2026-11-30　｜　App 版本：debug 构建（1.0.3 分支工作副本）
> 实测设备：Android 模拟器 Pixel_7_API36（Android 16），校外网络（移动数据）
> 相关代码：`jw_app/lib/ui/login/sso_login_page.dart`、`jw_app/lib/api/jw_client.dart`、`jw_app/lib/providers/session_provider.dart`
> 日志时间均为**设备本地时间（UTC）**，加 8 小时即北京时间。

---

## 1. 结论（TL;DR）

1. **官方 WebVPN 在"未登录"状态下能正常代理教务**：`https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/...` 的任意教务路径都会返回 200，且 URL 保持在 wfw 域名下（宿主机可复现，见 §5）。
2. **一旦统一身份认证通过，网关就不再代理教务**：它把教务系统返回的绝对地址 `https://jw.gdou.edu.cn/sso/jziotlogin?ticket=...` 原样透传给浏览器，浏览器跳出 wfw → 校外直连 → `ERR_CONNECTION_RESET`。
3. 我校账号在 wfw 登录成功后的落地页是**「文件管理」**（`<title>文件管理</title>`，页面内 `a=0`、`iframe=0`，只有 `index.vsb.css`、`vsbscreen.min.js`、`counter.js` 等静态资源），**没有任何"教务"应用入口**（脚本探测结果 `no-entry`）。
4. 因此缺失的环节不是客户端能补的：**需要学校在零信任门户里给该账号开通"教务"应用**，由网关完成教务单点登录并注入会话，代理才会稳定。在此之前，客户端无论怎么改前缀、UA、Cookie 都无法通过。

**结论：wfw 路线暂不可用，App 继续使用现有自建隧道（已线上验证可用）。代码与探测能力保留，等学校侧确认后再启用。**

---

## 2. 目标与背景

现有校外方案是自建隧道：App 在手机本地起 CONNECT 代理，经 NAS 的 WebSocket 转发到 `jw.gdou.edu.cn:443`。维护成本包括：NAS 容器、云服务器、域名、Cloudflare、准入白名单。

学校本身提供零信任 WebVPN，参考项目（ShiGuangSchedule / shiguang_warehouse）的 `GDOU_02` 适配器声称用它"校内外均可"访问教务。若能改用学校网关，可去掉自建隧道这一层。

本次目标：验证 `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/` 能否直接承载我们的教务数据请求，从而不再需要自建通道。

---

## 3. 实测环境与方法

| 项 | 内容 |
|---|---|
| 设备 | Pixel_7_API36 模拟器，Android 16（API 36） |
| 网络 | 模拟器移动数据（非校园网），出口为家宽/移动公网 |
| App | debug APK，`cn.gdou.xiuhong`，每次改动后 `flutter build apk --debug` + `adb install -r` |
| 日志读取 | 模拟器可 `adb root`，直接读 `/data/data/cn.gdou.xiuhong/files/app.log` |
| 截图 | `adb exec-out screencap -p` |
| 宿主机复核 | `curl.exe -k -sL` 直接访问 wfw 代理地址（无 Cookie） |

> 说明：模拟器时区为 UTC，日志里的 `05:xx` 对应北京时间 `13:xx`。

---

## 4. 实测时间线（5 轮）

### 第 1 轮：从 CAS + `service=wfw根` 登录（05:37–05:38 UTC）

```
05:37:11  authserver/login                       密码框=1
05:37:46  authserver/reAuthCheck/reAuthLoginView 密码框=1   ← 二次认证页
05:38:17  wfw.gdou.edu.cn/                       标题=文件管理 ← 门户登录成功
05:38:17  官方通道第一段已完成，进入教务入口建立子会话
05:38:24  认证页开始加载：jw.gdou.edu.cn/sso/jziotlogin     ← 被甩回裸域
05:38:24  net::ERR_CONNECTION_RESET
```

**观察**：CAS 登录本身成功，但落地的是「文件管理」，随后加载教务入口被 302 到裸域。

### 第 2 轮：只取门户 Cookie，交给 Dio 探针（05:54 UTC）

```
05:54:36  官方通道回填 Cookie：4 个
05:54:36  已切换到官方 WebVPN 通道（4 个 Cookie）
05:54:36  登录态探针：302 未登录
（每 ~80ms 重复一次，共 8 轮）
```

**观察**：门户 Cookie 不足以让教务请求通过；且失败重试逻辑存在立即递归、刷日志的问题（已修）。

### 第 3 轮：加"预热跟随跳转 + 四入口自诊断"（06:00–06:01 UTC）

```
06:01:05  官方通道预热 200 /https://jw.gdou.edu.cn/
06:01:05  登录态探针：302 → https://jw.gdou.edu.cn/kbcx/xskbcx_cxXsgrkbIndex.html?...
06:01:05  诊断 /https://jw.gdou.edu.cn/                        → 302 location=https://jw.gdou.edu.cn/sso/jziotlogin
06:01:05  诊断 /https://jw.gdou.edu.cn/kbcx/xskbcx_cxXskbcxIndex.html → 302 location=https://jw.gdou.edu.cn/kbcx/...
06:01:05  诊断 /https://jw.gdou.edu.cn/xtgl/index_initMenu.html → 302 location=https://jw.gdou.edu.cn/xtgl/...
06:01:05  诊断 /https://jw.gdou.edu.cn/xtgl/index_cxAllApp.html → 302 location=https://jw.gdou.edu.cn/xtgl/...
```

**观察**：四个候选入口**全部 302 到裸 `jw.gdou.edu.cn`**，且 Location 是绝对地址（不带 wfw 前缀）。

### 第 4 轮：抓门户页里的真实代理前缀（06:09 UTC）

```
06:09:00  官方通道页面：wfw.gdou.edu.cn/ 密码框|多因子|教务=0|0|0|
06:09:00  门户代理候选 0 条：
```

**观察**：门户首页没有任何静态 `/http/<哈希>` 链接，页面是纯 JS 渲染。

### 第 5 轮：改为代理教务入口 + 清 Cookie + 模拟点击（06:15–06:18 UTC）

```
06:15:29  门户代理候选 7 条：--- | index.vsb.css | vsbscreen.min.js | counter.js | logo... | base64.js | META title=文件管理 a=0 iframe=0
06:15:29  门户教务入口点击：no-entry
```

```
06:18:47  认证页开始加载：wfw.gdou.edu.cn/https://jw.gdou.edu.cn/
06:18:48  官方通道页面：authserver.gdou.edu.cn/authserver/login  密码框=1   ← 账号密码已通过
06:18:48  官方通道页面：jw.gdou.edu.cn/sso/jziotlogin            密码框=1   ← 又回裸域
06:18:48  拦截裸教务地址，改写为官方通道：wfw.gdou.edu.cn/https://jw.gdou.edu.cn/sso/jziotlogin
06:18:48  官方通道页面：jw.gdou.edu.cn/sso/jziotlogin                       ← 再次被甩回
06:18:48  官方通道重定向循环，已停止改写：jw.gdou.edu.cn/sso/jziotlogin
```

**观察**：换成"代理后的教务入口"进入后，CAS 认证可以通过，但网关仍然把教务的绝对跳转透传出去，形成"裸域 ↔ wfw"来回弹，最终触发客户端循环保护。

---

## 5. 宿主机对照实验（无 Cookie，未登录）

```bash
curl.exe -k -s -o NUL -w "%{http_code} %{url_effective}\n" -L --max-time 20 <URL>
```

| URL | 结果 |
|---|---|
| `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/` | **200**，`final` 仍是 wfw 地址 |
| `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/kbcx/xskbcx_cxXskbcxIndex.html?gnmkdm=N2151&layout=default` | **200**，`final` 仍是 wfw 地址 |
| `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/sso/jziotlogin` | **200**，`final` 仍是 wfw 地址 |

返回内容为**经网关代理的统一身份认证页**（`<title>统一身份认证平台</title>`），页面内资源全部是：

```
https://wfw.gdou.edu.cn/https://authserver.gdou.edu.cn/authserver/...
```

**含义**：`/https://<域名>/` 拼接前缀在本校网关是**正确且可用**的；代理在"认证前"工作正常。问题只出现在"认证后"。

---

## 6. 根因分析

网关的行为可以概括为两段式：

| 阶段 | 行为 |
|---|---|
| 未认证 | 网关拦截请求，返回**经代理的 CAS 登录页**（200，URL 留在 wfw） |
| 已认证 | 网关透传到教务；教务返回绝对地址 `Location: https://jw.gdou.edu.cn/...`，网关**不改写**，浏览器跳出 wfw |

正常产品里，第二阶段之所以不跳走，是因为**网关在门户里替你完成教务单点登录**（用户点击门户里的"教务"应用 → 网关带着门户会话向后端换取教务 Cookie → 之后再代理时教务不再要求登录，也就不会 302）。

而我们的账号登录 wfw 后，门户只提供**文件管理**能力：

```
META title=文件管理 a=0 iframe=0
门户教务入口点击：no-entry
```

没有"教务"应用 → 网关从未代为登录教务 → 教务每次请求都要求认证 → 每次都是绝对地址 302 → 校外必 reset。

**因此排除的因素**：

- ❌ 不是前缀格式问题：`/https://jw.gdou.edu.cn` 未登录时 200 正常（§5）。
- ❌ 不是桌面 UA 问题：本轮已统一桌面 UA（`JwClient.desktopUserAgent`），认证页渲染正常、账号密码可提交。
- ❌ 不是 Cookie 作用域问题：门户 Cookie 已成功回填（4 个）并被 Dio 携带，仍是 302。
- ❌ 不是 WebView 渲染问题：改用 Dio 直连同样 302，与是否渲染无关。
- ✅ 是**门户侧没有授权"教务"应用**，网关不会为教务建立 SSO 会话。

---

## 7. 需要学校/网络中心确认的问题

1. 学生账号的零信任门户（`wfw.gdou.edu.cn`）能否开通"教务系统"应用？当前账号只有文件管理类应用。
2. 若能开通：应用入口 URL 是什么形态（`/https://jw.gdou.edu.cn/`，还是 `/http/<哈希>/...`）？
3. 是否所有学生账号默认具备该应用，还是需要按账号/角色/部门白名单开通？
4. 教务应用是否有并发/频率限制（参考项目提到 wfw 并发拉资源会 503，需要串行 + 重试）。
5. 校外访问是否要求学生先完成设备绑定/客户端准入（部分零信任产品会校验设备指纹）。

只要第 1 条为"可以"，客户端侧剩下的工作量很小（见 §8）。

---

## 8. 若学校开通教务应用后的实施步骤

客户端代码已经打好基础，届时只需：

1. **入口**：登录页「官方通道登录」→ `SsoLoginPage(wfw: true)`，入口保持 `https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/`。
2. **前缀**：`JwClient` 已支持运行期动态前缀（`setWfwPrefix()` + 持久化）。若门户里抓到的是 `/http/<哈希>`，会自动切换；否则沿用 `/https://jw.gdou.edu.cn`。
3. **会话同步**：门户登录完成后，`_tryRead` 会读取 wfw 域 Cookie 交给 Dio，`warmWfwSession()` 跟随一次跳转，`probeLoggedIn()` 校验；成功即走 `loginWithWfw()`。
4. **验证清单**（照此顺序）：
   - 日志出现 `门户代理候选 ...` 且含有效代理地址（或直接出现 `/http/` 前缀被持久化）；
   - `官方通道预热 200`；
   - `登录态探针` 不再是 302；
   - `官方通道登录成功 XXXXms`；
   - 课表页能正常出数据；
   - `stat report` 在 NAS 日志里能看到（说明业务流程闭环）。
5. **准入联动**：`campus_tunnel.isPublicNetwork` 已把 wfw 计入公网，wfw 用户照常走 `allow_app` 白名单，不会绕过准入。

**如果学校明确不能开通**：建议把登录页的「官方通道登录」入口隐藏，仅保留代码，避免用户白试。

---

## 9. 本次涉及的后端/客户端改动清单

| 文件 | 改动 | 目的 |
|---|---|---|
| `jw_app/lib/api/jw_client.dart` | 桌面 UA 常量；`_wfwPrefix` 改为可动态设置并持久化；`warmWfwSession()`；`diagnoseWfw()`；302 时记录 Location；`clearCookies()` 重置诊断标记 | 官方通道可用性探测与前缀适配 |
| `jw_app/lib/ui/login/sso_login_page.dart` | wfw 入口改为代理教务地址；进入前清 WebView Cookie；`onNavigationRequest` 改写裸域并做循环保护；门户链接/入口探测（`_probeWfwLinks`、`_clickWfwTimetable`、`_learnPrefix`）；`_isPostLoginJw` 支持哈希前缀形态 | 尝试打通 wfw → 教务 |
| `jw_app/lib/providers/session_provider.dart` | `loginWithWfw` 增加预热、诊断、耗时日志 | 定位失败环节 |
| `jw_app/lib/util/campus_tunnel.dart` | `isPublicNetwork` 计入 wfw 模式 | 防止 wfw 用户绕过 APP 准入白名单 |

> 这些改动**不影响**现有隧道链路：不使用官方通道时行为与之前一致（仅新增日志与探测）。

---

## 10. 附录：日志关键字速查

在 App「我的 → 调试 → 运行日志」里搜索下列关键字即可定位官方通道进度：

| 关键字 | 含义 |
|---|---|
| `认证页开始加载` | WebView 每次主框架导航 |
| `官方通道页面` | 页面诊断：`密码框\|多因子\|教务=0\|0\|0\|标题` |
| `门户代理候选` | 门户页里抓到的代理地址候选 |
| `门户教务入口点击` | 是否找到并点击了"教务"入口（`no-entry` = 没找到） |
| `拦截裸教务地址` | 把 `jw.gdou.edu.cn` 改写为 wfw 前缀 |
| `官方通道重定向循环，已停止改写` | 网关来回甩，触发保护 |
| `官方通道预热` | Dio 跟随一次代理跳转的结果 |
| `登录态探针` | 教务会话是否有效（302 即无效，并打印 Location） |
| `诊断 ...` | 四个候选入口的状态码与跳转目标 |
| `官方通道登录成功 XXXXms` | 成功（当前未出现） |

宿主机快速复核命令（无需登录）：

```powershell
curl.exe -k -s -o NUL -w "http=%{http_code} final=%{url_effective}`n" -L --max-time 20 "https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/"
```

预期：`http=200` 且 `final` 仍为 wfw 地址、页面标题「统一身份认证平台」。若这一步就失败，说明网关整体变更，与客户端无关。
