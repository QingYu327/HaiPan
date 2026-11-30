# 官方 WebVPN（wfw）通道：从排查到跑通的完整记录

> 日期：2026-11-30
> 结论：**官方通道已在校外（4G/5G）环境跑通**，课表、成绩、考试、空教室、学籍信息全部 200。
> 关键前提：**校园网下网关不代理教务**，只有校外 IP 才代理。这一条是前期所有失败的根源。

---

## 1. 一句话结论

`wfw.gdou.edu.cn` 是学校的统一身份认证 + 门户网关，但它的行为**按客户端网络位置分流**：

- **校园网**：对教务路径一律 `302` 回裸 `https://jw.gdou.edu.cn/...`（直连本来可达，省代理）；
- **校外（4G/5G）**：真实代理教务，未登录时返回 `200` +「统一身份认证平台」登录页（含 `pwdEncryptSalt`）。

所以"发个请求看是不是 200"必须在**校外网络**下做，否则你看到的永远是 302，会得出"网关不代理教务"的错误结论——我们在这个坑里绕了很久。

---

## 2. 证据链（可复核）

### 2.1 网络位置差异（同一 URL，未登录）

| 网络 | 请求 | 结果 |
|---|---|---|
| 校园网 | `GET https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/` | `302 → https://jw.gdou.edu.cn/sso/jziotlogin` |
| 电信流量 | 同上 | `200`，`len≈18501`，标题「统一身份认证平台」，`pwdEncryptSalt=true` |

复现命令（PowerShell，注意先切到非校园网）：

```powershell
$r = Invoke-WebRequest -Uri "https://wfw.gdou.edu.cn/https://jw.gdou.edu.cn/" `
  -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 20
$r.StatusCode; $r.Headers.Location
```

### 2.2 跑通后的完整链路（日志）

```
门户激活：HTTP 302 → wfw.gdou.edu.cn/
第1跳 Set-Cookie：urlss,urlss_file
门户激活落点：HTTP 200 len=20408 @wfw.gdou.edu.cn/

教务换票：HTTP 302 → wfw.gdou.edu.cn/xtgl/index_initMenu.html
第1跳 Set-Cookie：_path,ADCCookie-47873-sg_210.38.137.108,urlss,urlss_jw
教务换票落点：HTTP 200 len=75749 @wfw.gdou.edu.cn/xtgl/index_initMenu.html

官方通道预热 200 /https://jw.gdou.edu.cn/
登录态探针：已登录
官方通道登录成功 371ms

[准入] 官方通道已启用，跳过隧道公网名单校验
学籍信息已补全：岑嘉鸿 20********03
POST /kbcx/xskbcx_cxXsgrkb.html → 200
POST /kwgl/kscx_cxXsksxxIndex.html?doType=query → 200
POST /kbcx/xskbcxZccx_cxZcByXnxq.html?gnmkdm=N2154 → 200
```

关键点：`ADCCookie-47873-sg_210.38.137.108` 是教务后端（`210.38.137.108`）的负载均衡 Cookie，它出现就说明**网关确实把请求转发到了教务服务器**。

---

## 3. 四个根因（按发现顺序）

### 根因 1｜校园网下网关不代理（属于环境事实，不是 bug）

- 现象：所有探测都得到 `302 Location: https://jw.gdou.edu.cn/...`，`jw.gdou.edu.cn` 域零 Cookie。
- 处理：**只在校园网外启用官方通道**。校内继续走直连。

### 根因 2｜Dio 自动跟随 3xx 会丢掉中间 `Set-Cookie`

- 机制：`followRedirects: true` 时由 Dart 的 `HttpClient` 在内部完成跳转，Dio 拦截器只看到最终响应，
  中间每一跳的 `Set-Cookie` 全部丢失；而教务的 `JSESSIONID` 正是在 `sso/jziotlogin?ticket=...` 这一跳下发的。
- 证据：修复前 `jw.gdou.edu.cn` 域只有 `urlss/urlss_jw`，没有任何 `JSESSIONID`；登录总是"票据换到了但教务不认"。
- 修复：
  - `CasAuth._doPrepare()` 的预检 GET 在官方通道下改 `followRedirects: false`，交给 `_followRedirects`（已有）逐跳跟随；
  - `JwClient` 新增 `_followHealed()`，`getHtml/postData` 在官方通道下同样逐跳跟随；
  - 每跳都是独立 Dio 请求，`CookieManager` 才能保存每一跳的 Cookie。

### 根因 3｜相对 `Referer` 被网关 WAF 判 403

- 现象：登录成功后所有教务 `POST` 返回 `403`（不是 302）。
- 原因：业务层传的 `referer` 是 `/kbcx/xskbcx_cxXsgrkbIndex.html?...` 这种**相对路径**，HTTP 规范要求绝对 URI。
- 修复：`JwClient._absoluteReferer()` 补成绝对地址（官方通道下自动带 `/https://jw.gdou.edu.cn` 前缀）。

### 根因 4｜App 自己的「公网通道白名单」把官方通道用户挡在门外

- 现象：数据全 200，但界面停在「使用权限未开放 / 当前账号未开通公网通道」。
- 原因：`appAccessProvider` 在 `isPublicNetwork` 时会向自建隧道的云端名单校验，官方通道与那套名单无关。
- 修复：`appAccessProvider` 在 `jwClient.wfwMode == true` 时直接放行（官方通道由学校授权，不占自建隧道额度）。

---

## 4. 正式实现（已删除全部调试探针）

### 4.1 认证侧 `lib/api/cas_auth.dart`

| 位置 | 作用 |
|---|---|
| `setWfwMode(bool)` | 认证根切到 `wfw.gdou.edu.cn`，路径仍是 `/authserver/...`（保证 `Path=/authserver` 的 Cookie 附带） |
| `activateWfwPortal()` | 用 `service=https://wfw.gdou.edu.cn/` 换一次门户票据，激活 `WFWSESSID` 的门户权限（`urlss_file`） |
| `_mintJwTicket()` | 门户激活后再用 `service=裸 jw SSO` 换一次教务票据（顺序反了教务会话不会建立） |
| `_followRedirects()` | 手动逐跳跟随 + 每跳打印 `Set-Cookie` 名 + wfw 地址修复链 |
| `_isSessionLanding()` | 官方通道下认 `/https://jw...`、`/xtgl/`、`/kbcx/` 三种落点 |
| `_sessionCookies()` | 合并 `/`、`/authserver`、`/xtgl`、`/kbcx`、`/https://jw...` 五个作用域的 Cookie |

### 4.2 数据侧 `lib/api/jw_client.dart`

| 位置 | 作用 |
|---|---|
| `onRequest` 拦截器 | 官方通道下给所有请求加 `/https://jw.gdou.edu.cn` 前缀并切 `baseUrl` |
| `_followHealed()` | 手动逐跳跟随：重写 `Location` 留在网关内 + 每跳独立请求保存 `Set-Cookie` |
| `_healLocation()` | 六条规则：裸 jw / 裸 authserver / 嵌套 authserver / 相对路径（前缀形态与直通形态分别处理） |
| `_absoluteReferer()` | 相对 `Referer` 补绝对 URL（修 403） |
| `postData()` / `getHtml()` | 官方通道下 `followRedirects: false` + `_followHealed`；403 时把响应体片段打进日志 |
| `warmWfwSession()` | 预热一次网关跳转，让教务子会话落地 |

### 4.3 会话与准入

- `session_provider.loginWithWfw()`：`enableWfw(cookies) → warmWfwSession() → probeLoggedIn()`；
  失败时 `clearCookies()`（会复位 wfw 开关），若检测到校园网则提示「已切回直连，请重新登录」。
- `session_provider.mergeStudent()`：任意一次课表拉取成功后，用返回的 `xsxx` 补全姓名/学号/班级/学院/年级。
- `data_providers.appAccessProvider`：官方通道启用时跳过自建隧道白名单。

---

## 5. 已知限制（下次改动前务必看）

1. **校园网下官方通道不可用**：网关不代理，会 302 回裸域。当前逻辑会在探针失败时自动关闭 wfw 并提示切回直连，但不会自动重登。
2. **官方通道是"手动选择"**：登录页需点「官方通道登录」。若要做成校外自动首选，需要在 `login_page._configureNetwork` 里按 `isPublicNetwork` 预选，并保留隧道兜底。
3. **Cookie 是持久化的**（30 天），换网/长期不用后可能半失效；探针失败会清 Cookie 并提示重登。
4. **403 排查**：若后续再遇 403，先看日志里 `POST ... 失败：... [HTTP 403] <响应片段>`，多数是 Referer / Origin / 请求头形态问题。

---

## 6. 排错手册（按日志关键字）

| 日志 | 含义 | 下一步 |
|---|---|---|
| `诊断 /https://jw... → 302 location=https://jw...` | 当前在校园网，网关不代理 | 切到 4G/5G 再试 |
| `教务换票落点：HTTP 200 len=75749 @wfw/xtgl/index_initMenu.html` | 教务会话已建立 | 正常 |
| `登录态探针：已登录` | 可以取数 | 正常 |
| `POST ... [HTTP 403]` | 请求头被 WAF 拒 | 查 `_absoluteReferer`、`X-Requested-With`、Origin |
| `跳转回到同一地址，停止跟随` | 网关把同一地址反复 302 | 基本等于会话无效，清 Cookie 重登 |
| `第N跳 Set-Cookie：...` | 手动跟随命中了会话 Cookie | 这正是自动跟随会丢的部分 |

相关日志归档：
- `docs/logs/2026-11-30_wfw_campus_fail.log`（校园网下反复 302 的失败样本）
- `docs/logs/2026-11-30_wfw_offcampus_success.log`（电信流量下跑通的样本）

---

## 7. 验证清单（发布前必跑）

1. 电信流量 + 官方通道登录 → 课表、成绩、考试、空教室均 200。
2. 「我的」页显示真实姓名、学号、班级、学院、年级。
3. 校园网 + 官方通道登录 → 提示「已切回直连」，重新登录后走直连正常。
4. 校园网 + 直连 → 行为与改造前一致（回归）。
5. `flutter analyze` 无问题、`flutter test test/wfw_url_heal_test.dart` 12 条通过。
