# 参与开发

## 提交前

- 用户能感知的改动在 `CHANGELOG.md` 当前版本一节补一条。
- 界面改动不写单元测试，在提交说明里写清在哪个平台、哪个页面验证过。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 不要提交 `android/app/src/main/jniLibs` 里的核心库，也不要提交
  `native/core/bundled/`（仅显式 `--bundle` 时生成）。

## 代码检查

```bash
flutter analyze
cd native && go build ./... && go test ./core
```

## 站源模块

站源是运行时加载的 JS 模块，放在 `modules/<标识>/`，一个目录一个模块，
包含 `manifest.json` 与 `main.js`。

- 写法见 `DEVELOPMENT.md` 的「站源模块」一节，模板见
  `native/module_example/jsexample`。
- 模块只发同步调用，不能用 `async` / `Promise`。
- 剧集/分集 ID 发布后不要改，否则用户的追剧、记录、下载全部失效。
- 新增模块前先在本地把列表、详情、取流三段都验证一遍。
