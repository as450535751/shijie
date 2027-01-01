# 开发

## 环境

- Flutter 3.47.9（`pubspec.yaml` 的 `environment.sdk` 见实际约束）
- Go 1.26.10+（见 `native/go.mod`），Python 3.10+，Git
- Android：SDK 36 + NDK 28.2.13676358、JDK 21
- Windows：Visual Studio 2022 C++ 工具链、MinGW-w64、Inno Setup 6
- iOS/macOS：完整 Xcode 和 CocoaPods；Linux：桌面开发依赖和 `appimagetool`

## 构建

在包含 `pubspec.yaml` 的项目根目录执行：

```bash
flutter pub get

# Android Go 核心
export ANDROID_HOME=/path/to/Android-SDK
export ANDROID_NDK_HOME=$ANDROID_HOME/ndk/28.2.13676358
python scripts/build_native.py --platform android --abi arm64-v8a --no-bundle

# APK
flutter build apk --release --target-platform android-arm64

# Windows 安装包
python scripts/build_windows.py --no-bundle

# Android APK（脚本会构建 Go 核心并复制到 dist/android）
python scripts/build_android.py --abi arm64-v8a --no-bundle
```

只生成 Windows 核心时运行 `python scripts/build_native.py --platform windows --no-bundle`。
Go 核心产物不入库（包括 `android/app/src/main/jniLibs/` 和 `windows/runner/*.dll`）。
`flutter build` 和 `package_release.py` 会使用现有构建产物，不能单独保证排除旧版本内置的模块。
正式发布请使用干净的源码目录和带 `--no-bundle` 的平台脚本。

Android 默认包名为 `com.shijie.player`，可用 `PACKAGE_NAME` 覆盖。签名优先读取本地
`android/key.properties`；没有此文件时可通过安全的构建环境提供 `ANDROID_KEYSTORE_PATH`、
`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS` 和 `ANDROID_KEY_PASSWORD`。
未配置正式签名时采用调试签名。不要将签名材料或实际值写进仓库、构建参数示例和公开日志。

## 结构

| 目录 | 内容 |
|---|---|
| `lib/` | Flutter 界面与状态；`core_bridge.dart` 是与 Go 的 FFI 契约 |
| `lib/assets/` | 共享的 `danmaku_emoji/`、界面 `shaders/`、`video_shaders/` 和图标母版 `brand/` |
| `native/core/` | Go 原生核心：站源调度、播放、下载、网盘、订阅 |
| `native/bridge/` | c-shared 入口，导出 `DuanjuRequest` / `DuanjuFree` |
| `native/modules/` | 本地站源目录，已由 Git 忽略，公开源码不附带 |
| `lib/ui/modules/` | 模块安装、管理与调试界面，仅包含 Dart 代码 |
| `packages/` | 本地 patch 过的第三方 package（`dependency_overrides`） |
| `scripts/` | 构建与打包脚本 |

Flutter 按 `pubspec.yaml` 声明的资源路径加载。视频着色器还由 Android Gradle 和 Windows CMake 从同一份目录复制，运行时路径仍是 `video_shaders/` 和 `data/video_shaders/`。`brand/` 只供生成各平台图标使用，不整体打进 Flutter 资源包。

## 改动约定

- 用户能感知的改动在 `CHANGELOG.md` 当天日期（`## YYYY-MM-DD`）一节补一条，同一天合并到同一节。
- 界面改动不写 UI 单元测试，在 PR 里写清平台、页面和需要实机验收的内容。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 请遵循[安全反馈与发布检查](SECURITY.md)，不提交站源、私密配置、用户数据或核心库。
- 新增 `AppRepository` 方法时带默认实现，避免所有测试替身同步修改。

## 提交前检查

在项目根目录检查代码与暂存内容：

```bash
flutter analyze lib test
flutter test
go -C native test ./... -count=1
git diff --cached --check
python scripts/check_public.py --staged
```

修改 Windows C++ 代码后，还需在 Windows 上运行 `python scripts/build_windows.py --no-bundle` 验证构建。仓库通过 `.gitattributes` 统一使用 LF 行尾，请避免无关的整文件格式变化。

## 站源模块

站源是运行时加载的 JS 模块，包含 `manifest.json` 和 `main.js`。仓库保留扩展接口与使用合成数据的测试，不提供可安装模块。调试时仅使用本地有权使用的文件。

本地站源放在 `native/modules/<模块标识>/`。平台脚本不会自动扫描此目录。私有构建可通过 `BUNDLED_MODULES`（多个路径用逗号分隔）或 `build_native.py`、`build_ios.py` 的 `--bundle` 参数指定模块，例如 `--bundle native/modules/demo`。相对路径从项目根目录算起。

只有显式指定模块时，构建脚本才会启用 `shijie_bundle` 构建标签。`--no-bundle` 优先于上述配置。普通 Go 构建不读取 `native/core/bundled/`；该临时目录会被覆盖，禁止存放原件。

加载器支持 `api: 1` 和 `api: 2`，以 `native/core/module_loader.go` 的约束为准。模块使用同步调用，跨调用状态由宿主保存。剧集和分集标识必须稳定，避免历史、追剧和下载记录失效。

`categories(force)` 支持用 `parent` 表示父子关系，也支持用 `children` 嵌套子分类，例如
`[{ id: "movie", name: "电影", children: [{ id: "movie_action", name: "动作" }] }]`。
两种写法都可用于 `api: 1` 和 `api: 2`，也可放在 `{ items, incomplete: true }` 中返回部分结果。
`children` 只读取一层。同一站源内分类 ID 应唯一；重复时优先使用显式列出的扁平项。
嵌套写法的父子 ID 最长 128 字节，不含首尾空白、`|`、斜杠、反斜杠或换行，且不能以 `app:` 或 `local:` 开头。
`validCategory(category)` 和 `catalogPage(page, category)` 都应接受父、子分类的原始 ID；总分类「全部」传空字符串。
子分类也可以声明 `numberedPagination: true`。搜索分类仍由清单中的 `searchCategories` 单独定义。

`resolveMedia` 返回值及 `variants` 可提供 `mediaTransform`，用于处理 PNG 包装的 HLS：
`playlist` 使用 `pngChunk:<四字符块名>`，`segment` 使用同样的规则或 `pngPrefix`。
PNG 私有块数据的首字节为 `0`（原文）或 `1`（zlib）。包装规则也可传给
`prepareWebMedia`、`finishMedia` 和 `fetchPlaylist`；普通 M3U8 与 TS 可混用。

```js
const media = {
  url: "https://cdn.example/entry",
  mediaTransform: { playlist: "pngChunk:roUd", segment: "pngPrefix" }
};
return host.finishMedia(media);
```

清单规则同样适用于子清单，入口地址可以没有后缀。已取得的 M3U8 文本放入 `media.playlist`
即可复用。块名须为四个英文字母，第二个小写、第三个大写。`pngPrefix` 只用于分片，
表示完整 PNG 之后紧跟 MPEG-TS。按字节范围引用的分片、加密分片和带初始化映射的分片
保留原始数据。清单与分片在解包前后分别限 4 MiB 和 16 MiB。
