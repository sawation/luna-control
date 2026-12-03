# Luna Control V4 开发分支

默认 Flutter 入口使用本机 SQLite。首次启动进入本地工作区。任务、记忆、应用时间及普通数据备份可在客户端使用。旧版设置导出的 JSON 可以在「数据」页导入并保存为只读的独立存档。

在 `apps/client` 下使用 Flutter 3.50.1。

```sh
flutter pub get
flutter analyze
flutter test
```

准备 JDK 21、Android SDK Platform 35 和 36、Build Tools 36.0.0、CMake 3.22.1、NDK 28.2.13676358 后，从仓库根目录运行 `bash scripts/build-android-arm64.sh`。脚本构建并验证 ARM64 调试包，输出在 `apps/client/build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk`。Windows 的 C++ 桌面工作负载和 Windows SDK 安装好后，从仓库根目录运行 `pwsh -NoProfile -File ./scripts/build-windows.ps1`。

查看 [进度](progress.json)、[使用说明](docs/USAGE.md)、[V4 架构](docs/ARCHITECTURE.md)、[测试报告](docs/TEST_REPORT.md)、[实机清单](docs/PLATFORM_TESTS.md)、[验收断点](docs/IMPLEMENTATION_STATUS.md)及[阻塞](docs/BLOCKERS.md)。

---

# 第一阶段兼容入口

Luna Control 是一个个人计划、任务审核和留言工具。Flutter 客户端目标为 Android、Windows 与 Web，FastAPI 提供同一套账号、数据与实时消息接口。管理台可独立打开。

## 本机启动

项目根目录为 `D:\锁盒\luna-control`。本机已准备项目内 Python 运行时。预编译 Web 文件存在时，后端同时提供用户端与管理台。

```powershell
cd 'D:\锁盒\luna-control'
pwsh -NoProfile -File .\scripts\start-local.ps1
```

- 用户端：http://localhost:8000/app/
- 管理台：http://localhost:8000/admin/
- API 文档：http://localhost:8000/docs

先在用户端创建账号，再用同一账号登录管理台。发一条留言，可在管理台发送人工回复，或生成明确标记的 Mock 回复。管理台也可发布任务，用户提交后审核计分。服务默认只监听本机，数据库和图片默认保存在项目的 `.local`。

新环境使用 Python 3.12 创建虚拟环境。

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r backend/requirements-dev.txt
pwsh -NoProfile -File .\scripts\start-local.ps1
```

首次启动生成本地 JWT 密钥。复制或部署项目时使用独立密钥。服务器的运行数据需要保留时请备份 `.local`。

## Codex 云端开发

在 Codex Cloud 中检出本仓库的 main 分支。Linux 云端工作区可用 Python 3.12 安装后端开发依赖并运行测试。

```bash
python3 -m venv .venv
.venv/bin/python -m pip install -r backend/requirements-dev.txt
.venv/bin/python -m pytest -q backend/tests
```

如果任务需要预览 Web 用户端，在 `apps/client` 安装 Flutter 3.50.1 所需依赖，运行 `flutter build web --base-href /app/ -t lib/legacy_main.dart`。从仓库根目录启动临时开发服务，预览端口可按云端环境的配置调整。

```bash
export LUNA_JWT_SECRET="$(.venv/bin/python -c 'import secrets; print(secrets.token_urlsafe(48))')"
.venv/bin/python -m alembic -c backend/alembic.ini upgrade head
.venv/bin/python -m uvicorn backend.app.main:app --host 0.0.0.0 --port 3000
```

预览用于开发测试。云端任务使用独立的数据目录，蓝牙硬件验证在连接实体锁盒的本地设备进行。在手机的 ChatGPT 里可以让 Dot 把改动交给这个项目的 Codex 云端环境，测试后通过 Pull Request 交付。

## Flutter 构建

项目使用 Flutter 3.50.1 / Dart 3.14。以下命令在 `apps/client` 执行。

```powershell
flutter pub get
flutter analyze
flutter test
flutter build web --base-href /app/ -t lib/legacy_main.dart
```

Web 产物位于 `apps/client/build/web`。如果要重新生成 Web SQLite 运行文件，运行 `dart run sqflite_common_ffi_web:setup`。运行 `flutter run -d web-server --web-port 7357 -t lib/legacy_main.dart` 可进行 Web 调试。

### Android

本机已生成 [Android 调试 APK](apps/client/build/app/outputs/flutter-apk/app-debug.apk)，并核对了签名和蓝牙权限。实体设备上的安装与连接联调待验证。

安装 Android SDK Platform 35 和 36、Build Tools 36.0.0、NDK 28.2.13676358，运行 `flutter doctor -v` 确认可用。开发环境可用 USB 调试或 Android 模拟器。

```powershell
flutter build apk --debug -t lib/legacy_main.dart
flutter build apk --release -t lib/legacy_main.dart '--dart-define=LUNA_API=https://your-luna-host.example'
```

模拟器默认连接 `10.0.2.2:8000`。手机需访问同一后端，登录页可配置服务器地址。使用 USB 调试机验证本机后端时，可运行 `adb reverse tcp:8000 tcp:8000`，再在调试版登录页输入 `http://127.0.0.1:8000`。正式安装包应使用自己的 Android 签名，发布环境使用 HTTPS。

### Windows

当前机器缺少 Visual Studio C++ 桌面工具链，Windows 原生构建待验证。

配置 Visual Studio 的 C++ 桌面开发工作负载及 Windows SDK，运行 `flutter doctor -v`。执行 `flutter build windows -t lib/legacy_main.dart`，分发时保留 Release 目录里的全部文件。

## 蓝牙锁盒

在「设备」打开扫描或系统选择器，选中设备后点击「连接」。断开操作也在同页。Windows 和 Android 使用系统 BLE，Web 需要支持 Web Bluetooth 的浏览器及 HTTPS 或 localhost。与旧锁盒第一次联调时，可以查看旧项目 `D:\quark\OpenCompanion\MCP\lock\server.py` 的 `DEVICE_ADDRESS`，在原生端设备页填写旧地址，在扫描结果中识别锁盒。Web 使用浏览器给出的设备名称和设备 ID。

电量以标准 GATT Battery Service 为准。锁盒若未提供标准电量特征，界面会显示电量不可用。「模拟设备」可以在没有硬件时验证连接、电量和日志。计时器只跟踪软件中的专注计划，设备页只管理 BLE 连接，实体手动开锁独立于软件。实际设备应在手动取物方式可用、人在现场时做连接和断开验证。

## Docker Compose 与 PostgreSQL

复制 `.env.example` 为 `.env`，填写 `LUNA_JWT_SECRET` 和 `POSTGRES_PASSWORD`，从项目根目录执行以下命令。

```powershell
docker compose config --quiet
docker compose up --build -d
docker compose ps
```

首次启动执行 Alembic 迁移。Compose 在本机发布后端端口，PostgreSQL 仅在 Compose 内网提供服务。Web 文件由先前构建的 `apps/client/build/web` 挂载。需跨设备访问时，通过 HTTPS 反向代理转发 HTTP 和 WebSocket 并保留 Host，独立 Web 域名填入 `LUNA_WEB_ORIGINS`。私有 S3 存储可通过 `LUNA_S3_BUCKET` 及相应凭据启用。

## 测试与实现范围

```powershell
.\.venv\Scripts\python.exe -m pytest -q backend/tests
```

后端 5 项工作流测试通过，Flutter 静态分析和 2 项测试通过。Chrome 上验证了 390 像素布局、留言和实时回复、图片上传、任务审核计分、计时器、模拟锁盒，以及通过浏览器测试替身完成的 Web Bluetooth 连接和电量读取。PostgreSQL 17 验证了迁移、Mock 投递、任务审核和积分，Docker Compose 配置解析通过。

查看 [验证状态](progress.json)、[接口](docs/api.md) 与 [架构](docs/legacy-architecture.md)。

第一阶段提供 Mock 事件通知与 Mock 回复。Dot、Codex、OpenAI、自定义 AI、Email、Slack 和 Webhook 属于后续接入项。第二阶段先在台架确认旧锁盒的名称、电量服务与断开行为，再决定设备协议是否需要扩展。自动提醒送出渠道应经实际验证后启用。
