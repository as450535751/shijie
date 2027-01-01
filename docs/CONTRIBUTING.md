# 参与开发

## 提交前

- 用户能感知的改动在 `CHANGELOG.md` 当天日期（`## YYYY-MM-DD`）一节补一条，同一天合并到同一节。
- 界面改动不写 UI 单元测试；提交说明写清平台、页面和需要实机验收的内容。
- 不新增解释性代码注释，靠命名和模块边界表达意图。
- 不提交站源脚本、清单、示例包、真实订阅、签名材料、凭据、用户数据、诊断包或编译产物。测试请使用虚构数据。
- 先阅读[安全反馈与发布检查](SECURITY.md)。可运行 `python scripts/check_public.py --install-hooks` 为当前克隆启用提交和推送前检查。

## 代码检查

在包含 `pubspec.yaml` 的项目根目录执行：

```bash
python scripts/check_public.py
git diff --cached --name-status
python scripts/check_public.py --staged
git diff --cached --check
flutter analyze lib test
cd native && go build ./... && go test ./core
```

## 站源模块

本仓库维护播放器的扩展接口、管理界面和通用测试。站源文件和私有构建配置请保留在本机。未提供本地站源时，常规构建和核心测试应能独立完成。

- 约定见 [开发指南](DEVELOPMENT.md) 的「站源模块」一节。
- 模块只发同步调用，不能用 `async` / `Promise`。
- 剧集/分集 ID 发布后不要改，否则用户的追剧、记录、下载全部失效。
- 涉及站源协议的改动请用合成数据覆盖列表、详情和播放流程，反馈问题时不要附带真实模块或私人地址。
