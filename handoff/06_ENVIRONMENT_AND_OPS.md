# 06 · 环境、账号与运维命令

> 敏感信息（密码、密钥）不写进仓库；需要时向用户索取或查看其密码管理器。
> 本机 Windows + PowerShell 7。

## 1. 本地

| 项 | 值 |
|---|---|
| 项目根 | `d:\Lime\Documents\haipan app` |
| Flutter 工程 | `jw_app/` |
| Android SDK | `D:\DevTools\AndroidSDK`（build-tools 下有 `aapt.exe`） |
| 真机 | Redmi `d4b532b4`（HyperOS） |
| 模拟器 | `emulator-5554`（AVD `Pixel_7_API36`） |

常用命令：

```powershell
cd "d:\Lime\Documents\haipan app\jw_app"
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64 --build-number=4202
.\tool\check_version.ps1 -Tag v1.0.4+4202

# 真机装包（必须 --no-streaming）
adb -s d4b532b4 install --no-streaming -r "build\app\outputs\flutter-apk\app-release.apk"

# 看真机版本
adb -s d4b532b4 shell "dumpsys package cn.gdou.xiuhong | grep -E 'versionCode|versionName|lastUpdateTime'"

# 后端语法检查
cd ..\backend; node --check server.js
```

## 2. NAS（自托管后端）

| 项 | 值 |
|---|---|
| 地址 | `192.168.6.137` |
| 用户 | `lime` |
| 目录 | `/vol1/1000/docker/haipan-api` |
| 容器 | `haipan-api`（宿主 18080 → 容器 8080；TLS 8443；公网映射 18443/48644） |
| 数据 | `data/haipan.json`、`data/faults/faults-YYYY-MM-DD.jsonl`、`data/logs/haipan-YYYY-MM-DD.log` |

部署（paramiko 脚本，已存在于 `%TEMP%\nas_deploy.py`，也可自己写）：

```python
sftp.put('d:/Lime/Documents/haipan app/backend/server.js',
         '/vol1/1000/docker/haipan-api/server.js')
# sudo 需要从 stdin 喂密码
exec_command("sudo -S -p '' sh -c 'cd /vol1/1000/docker/haipan-api && docker compose up -d --build'")
```

验证：

```powershell
Invoke-RestMethod "http://192.168.6.137:18080/health"
```

排查隧道/白名单（NAS 侧日志）：

```
grep 'tunnel deny app' data/logs/haipan-YYYY-MM-DD.log | tail
grep -o 'tunnel open xh=[0-9]*' data/logs/haipan-YYYY-MM-DD.log | sort | uniq -c
```

## 3. Cloudflare Worker

| 项 | 值 |
|---|---|
| 地址 | `https://gdouapi.cjhong.top` |
| 读取故障日志 | `GET /logs?admin=<ADMIN学号>&secret=<PERM_SECRET>[&day=YYYYMMDD]` |
| 管理密钥 | `HAIPAN_PERM_0827`（在 `backend/worker.js` 里，`PERM_SECRET`） |
| 管理员学号 | `202411413203`（`backend/server.js` 的 `ADMIN`） |

> 云端故障日志只含 W/E 级，且按天分桶（`20261201` 这种格式）。

## 4. GitHub

- 仓库：`https://github.com/QingYu327/HaiPan`（`api.github.com` 可直连）。
- `github.com:443` 常被阻断；需要 `git push` 走代理时用临时 Node CONNECT 代理
  `C:\Users\Lime\AppData\Local\Temp\gh443-proxy.js`（127.0.0.1:7999 → 140.82.113.4）。
- 建 Release / 传资产建议用 Node `fetch` 或 `curl --data-binary`；
  传完记得 PATCH `make_latest` 并复查。

## 5. 账号

- 用户学号 `202411413203`（同时是后端 ADMIN，HTTP 隧道与 APP 准入都直接放行）。
- 其他密码/密钥请向用户索取，**不要**写进代码或文档。
