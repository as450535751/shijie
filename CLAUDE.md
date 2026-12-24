# CLAUDE.md

本文件给自动化助手提供本仓库的约定。

## 版本与变更日志

- 改版本时同时递增 `pubspec.yaml` 的版本号与构建号。
- 更新内容写在 `CHANGELOG.md`，标题用完整版本号（如 `## 2.0.4+116`），每节不超过 3500 字。
- 每条只写简单描述，不写实现细节。
- 未实机验证的改动标「开发快照」，验证通过后移除标记。

## 代码风格

- 不新增解释性注释，必要的编译或工具指令除外。用清晰命名和模块边界表达意图。
- 不为 UI 内容写单元测试，直接打开界面查看。

## 架构

- 界面在 `lib/`，原生能力在 `native/core/`（Go），两者通过 `lib/core_bridge.dart`
  的 FFI 桥接通信。新增原生能力时，`AppRepository` 抽象类要带默认实现，
  这样测试替身不必同步修改。
- 站源是运行时加载的 JS 模块（`native/core/module_*.go`），默认不随包内置；
  需要内置时用 `scripts/build_native.py --bundle modules/<标识>` 显式复制进
  `native/core/bundled/` 再 `go:embed` 打进核心。该目录不入库。
- 分集标题里 ` · `（空格 + U+00B7 + 空格）是线路分隔符，App 靠它把分集拆成线路分组。

## 站源模块约定

- 模块只发同步调用，不能用 `async` / `Promise`。
- ID 格式 `<sourceId>:<key>`（剧集）/ `<sourceId>:<key>:<chapterKey>`（分集），发布后不要改，
  否则用户的追剧、记录、下载全部失效。
- 跨调用状态走 `host.saveState` / `host.cacheSet`，不要依赖顶层变量（多实例不共享）。
- 模块可声明 `customAction`，长按站源时挂自定义面板（换源、设置等）。
- 新增站点前先在本地验证列表、详情、取流三段都通，再打包。
- 新建或修复的站源及安装 ZIP 归档到 `E:\Project\影视模块\我的源`。
