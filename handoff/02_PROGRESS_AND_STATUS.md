# 02 · 进展与当前状态

> 更新时间：2026-12-02 17:10

## 1. 版本与产物

| 项 | 值 |
|---|---|
| `jw_app/pubspec.yaml` | `version: 1.0.4+4202` |
| 最新 tag | `v1.0.4+4202` |
| GitHub Release | id `464765046`，资产 `haipan-app-release.apk`（34.32MB，SHA-256 `713D25A6…716CFF`）|
| **该 Release 的包** | **20:44 构建，不含 Batch145 及之后的改动** |
| 本地最新正式包 | `jw_app/build/app/outputs/flutter-apk/app-release.apk`（34.4MB，含 Batch145–155） |
| 真机安装 | `versionCode=4202 / versionName=1.0.4`，正式签名，`lastUpdateTime 2026-12-02 17:03:23`，数据保留 |

> 结论：**用户手机上的包比 GitHub Release 新**。下次发版必须重新构建，把 Batch145–155 一起带上。

## 2. 当前进展（按主题）

### 已完成

- 权限收敛：只申请「通知 + 自启动」，其余权限全部移除。
- 校外访问：官方 WEBVPN 与自建隧道双通道；网络切换自愈；`reenterWfw` 免密续期。
- 登录体验：统一身份认证直连（无 WebView）、SSO 验证码/多因子流程、登录后探针三次重试。
- 空教室：选择器收纳（周次弹层 + 星期/节次单行格子）、进页面按当前时间预选、楼栋快捷筛选。
- 小组件：4×2 / 2×2、桌面宠物动画、考试倒计时、倒计时独立行、快照容错。
- 故障日志：客户端 W/E 级 → Worker + NAS 双写；管理员可从两端读取。
- 管理端：用户列表按加入时间排序（含日志回填历史时间）。
- 文档：`docs/modification_log.md` 记录到 Batch155；本次新增 `handoff/`。

### 进行中 / 待确认

- **隧道白名单**：4 个学号被 `allow_app` 拒绝（403），是否加白名单等用户确认（见 `07_OPEN_ISSUES.md`）。
- **下次发版**：决定发 4203 还是并入下个功能版本（用户已倾向「随下次功能版本」）。

## 3. 发布链路（照做即可）

```powershell
cd "d:\Lime\Documents\haipan app\jw_app"
flutter analyze
flutter test
.\tool\check_version.ps1 -Tag v1.0.4+4202          # tag 必须与 pubspec 一致
flutter build apk --release --target-platform android-arm64 --build-number=4202
aapt dump badging build\app\outputs\flutter-apk\app-release.apk   # 核对 versionCode/versionName
```

- 资产名固定 `haipan-app-release.apk`；**必须二进制上传**（Node fetch 或 curl，别用 PowerShell 表单）。
- 创建 Release 时 `make_latest` 对含 `+` 的 tag 不生效，**必须事后 PATCH** `/repos/QingYu327/HaiPan/releases/{id} {make_latest:"true"}` 并复查 `/releases/latest`。
- 已装正式包的用户靠 `releases/latest` 判断更新，构建号必须递增。

## 4. 真机状态

- 设备：Redmi，序列号 `d4b532b4`（HyperOS 3.0.307）。
- 已装正式签名包，登录态与本地数据保留。
- 装包命令：`adb -s d4b532b4 install --no-streaming -r <apk>`（**必须带 `--no-streaming`**，否则 MIUI 直接 `INSTALL_FAILED_USER_RESTRICTED`）。
- 若安装失败：原样重试一次通常就过；仍失败再考虑手动点安装或检查「USB安装」开关。
