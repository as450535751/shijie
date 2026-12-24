# 视界

Flutter 多端影视播放器，适配手机、平板、电脑与电视。

- 包名：`com.shijie.player`
- 版本：见 `pubspec.yaml`
- 技术栈：Flutter（UI）+ Go（原生核心，c-shared 通过 FFI 调用）

## 目录

```
lib/              Flutter 界面与状态
  ui/             页面（发现/详情/播放/搜索/设置/我的）
  core_bridge.dart  FFI 桥接与 AppRepository 契约
native/           Go 原生核心
  core/           站源调度、播放、下载、网盘、订阅
  bridge/         c-shared 入口
modules/          JS 站源模块样例（默认不内置，可用 --bundle 显式打包）
scripts/          构建脚本
packages/         本地 patch 的第三方 package
android/ ios/ macos/ windows/   各平台工程
```

## 构建

前置：Flutter 3.47.9、Go 1.24+、Android SDK + NDK 28.2、JDK 21。

```bash
# 依赖
flutter pub get

# Go 核心（arm64-v8a）
export ANDROID_HOME=/path/to/Android-SDK
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/28.2.13676358
python scripts/build_native.py --platform android --abi arm64-v8a

# APK
flutter build apk --release --target-platform android-arm64
```

默认不内置任何站源模块，也不预置在线模块仓库：应用安装后为空壳，由用户在
「我的 › 模块」里自行添加仓库或本地安装模块。如需随包内置，构建时显式指定
`--bundle <模块目录>` 或 `BUNDLED_MODULES=<模块目录>`，脚本会复制到
`native/core/bundled/`，再由 Go 的 `go:embed` 打进核心。该目录不入库。

常用辅助参数：

| 参数 | 说明 |
|---|---|
| `-PemuAbi=x86_64` | 构建模拟器可用的包（`build.gradle.kts` 读取） |
| `PACKAGE_NAME` 环境变量 | 覆盖 applicationId |
| `PROJECT_URL` / `UPDATE_SERVER_URL` | 构建期 `-X` 注入 |

## 站源模块

模块是运行时加载的 JS（两个文件：`manifest.json` + `main.js`）。默认不随包
内置；需要在构建时用 `--bundle modules/<标识>` 或 `BUNDLED_MODULES` 显式指定。

模块可声明 `customAction`，在长按站源时挂一个自定义面板（换源、设置等），
契约见 `modules/` 内已有实现。

## 目录约定

- 站源统一走 `native/core/module_*.go` 的加载器，不在 Dart 侧直接拼请求。
- 播放取流走 `resolveMedia`，播放地址不受模块 `hosts` 限制。
- 分集标题里 ` · `（空格+U+00B7+空格）会被拆成线路分组。

## 许可

GNU General Public License v3.0，见 `LICENSE`。

本仓库基于 [guoapp](https://github.com/Xanerix/guoapp)（作者 Xanerix，GPL-3.0）
持续开发，保留原项目版权声明，并在其之上做了品牌、界面、原生核心与站源模块的改造。
上游仓库以只读远端 `upstream` 跟踪，合并方式见 `DEVELOPMENT.md`。
