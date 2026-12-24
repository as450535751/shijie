# 参与开发

## 环境

- Flutter 3.47.9（`pubspec.yaml` 的 `environment.sdk` 见实际约束）
- Go 1.24+
- Android：SDK 36 + NDK 28.2.13676358、JDK 21
- 可选：Xcode 15+（iOS/macOS）、Visual Studio 2022 + MinGW-w64（Windows）

## 构建

```bash
flutter pub get

# Go 核心
export ANDROID_HOME=/path/to/Android-SDK
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/28.2.13676358
python scripts/build_native.py --platform android --abi arm64-v8a

# 安装包
flutter build apk --release --target-platform android-arm64
```

`scripts/build_native.py --platform windows --abi` 同理可出桌面核心。
Go 核心产物不入库（`android/app/src/main/jniLibs/`、`windows/runner/*.dll`）。

## 结构

| 目录 | 内容 |
|---|---|
| `lib/` | Flutter 界面与状态；`core_bridge.dart` 是与 Go 的 FFI 契约 |
| `native/core/` | Go 原生核心：站源调度、播放、下载、网盘、订阅 |
| `native/bridge/` | c-shared 入口，导出 `DuanjuRequest` / `DuanjuFree` |
| `modules/` | JS 站源模块，构建时复制进 `native/core/bundled/` |
| `packages/` | 本地 patch 过的第三方 package（`dependency_overrides`） |
| `scripts/` | 构建与打包脚本 |

## 改动约定

- 用户能感知的改动在 `CHANGELOG.md` 当前版本一节补一条。
- 界面改动不写单元测试，在 PR 里写清在哪个平台、哪个页面验证过。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 不要提交 `android/app/src/main/jniLibs` 里的核心库。
- 新增 `AppRepository` 方法时带默认实现，避免所有测试替身同步修改。

## 合并上游

上游 `Xanerix/guoapp` 只能 fetch，不能 push：

```bash
git remote add upstream https://github.com/Xanerix/guoapp.git
git config remote.upstream.pushurl no_push
```

每次合并单独开分支，解决冲突并验证后再合回 `main`：

```bash
git switch main && git fetch upstream
git tag pre-upstream-$(date +%Y%m%d)
git switch -c merge-upstream-$(date +%Y%m%d)
git merge upstream/main
```

固定用 merge，不要 rebase：`main` 有大量合并提交和已发布 tag，rewrite 会让
所有下游失效。合并后按顺序验证：

```bash
cd native && go test ./... -count=1     # Go 核心
flutter analyze                          # Dart
flutter build windows --debug            # 改了 C++ 必须过这一步
```

冲突集中在这些被上游频繁改动、同时我们又改过行为的文件：

`native/core/{network_browser,network_transport,app_runtime,app_stream,app_downloads,app_download_transfer}.go`、
`lib/{playback_session,resource_settings,danmaku_controller,app_language_en}.dart`、
`lib/ui/{player/playback_sheets,settings/settings_sections,modules/modules_page}.dart`。

这些文件只改行为，不动格式、行尾和注释，减少无意义冲突。仓库根 `.gitattributes`
统一 LF，提交前跑 `git diff --check`。

上游 `.github/workflows` 依赖其 Release 变量和预编译依赖，未移植到本仓库，
需要时单独适配后再启用。

## 站源模块

站源是运行时加载的 JS 模块，放在 `modules/<标识>/`，两个文件：
`manifest.json` + `main.js`。写法参考 `native/module_example/jsexample`
和已有模块。改动模块后重新跑 `build_native.py` 才会随包内置；

调试时也可以直接把模块目录放进设备数据目录的 `modules/` 下热加载。

模块接口为第 1 版（`api: 1`），不兼容的改动需升级 `api` 版本号。
