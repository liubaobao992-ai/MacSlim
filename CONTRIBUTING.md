# 参与开发

请使用 Apple 芯片 Mac、macOS 14 或更高版本，以及带 macOS SDK 和 Swift 5.10 或更高版本的开发工具。Swift 包没有第三方依赖。

## 修改与验证

- `Sources/SlimCore` 负责扫描、筛选、重复核对和移动前的验证。调整这些规则时，请用临时目录覆盖允许操作和拒绝操作的情况。
- `Sources/SlimApp` 负责 SwiftUI 界面与任务状态。修改界面时，请在窄窗口和浅色、深色外观下检查路径显示、键盘操作、取消和禁用状态。
- 请保留默认不勾选、逐项复核和只移入系统废纸篓的行为。无法确认文件身份时应跳过处理。

从仓库根目录运行以下检查。

```bash
swift test
swift test -c release
bash scripts/build.sh
```

默认测试跳过真实废纸篓操作。想单独核对系统行为时，可运行以下命令。它会把专门创建的临时样本移到系统废纸篓，再尝试放回。

```bash
SLIM_TEST_SYSTEM_TRASH=1 swift test --filter ReviewTests.testSystemTrashAndRestore
```

提交拉取请求时，请说明验证环境、复现步骤和剩余限制。只提供虚构样本或脱敏截图。可能引起文件误移或隐私泄露的问题请按 [安全反馈](SECURITY.md) 私下报告。

## 检查源码包

运行 `python3 scripts/package_source.py` 可从当前工作目录下的文件生成 `build/MacSlim-<版本>-source.zip`。需要 Python 3.9 或更高版本及其标准库。脚本会读取白名单中的**未提交文件**，不包含 Git 历史、构建目录或本机扫描记录。公开前请检查压缩包清单和每张演示图。新增模块、资源或构建脚本时，请同步更新白名单。

CI 在 Apple 芯片 macOS 环境运行测试，核对两次导出的源码包是否一致，并从解压后的源码进行发布配置测试和应用构建。工作流不会上传或发布应用。

## 原生界面截图

在已具备屏幕录制权限的图形登录会话中运行 `bash scripts/screenshots.sh`。脚本编译独立的 SwiftUI 演示窗口，只截取该窗口，将 sRGB PNG 写入 `build/ui-qa/screens/`。路径、容量和文件均为内存中的演示数据，不会启动真实扫描或移动文件。截图依赖系统外观与窗口环境，不参与 CI 的像素比对。

可传入状态名仅更新部分图片，例如 `bash scripts/screenshots.sh welcome overview detail-dark review`。确认标题标为「演示数据」、路径与容量来自样本，且文字和按钮完整后，再把对应图片复制到 `docs/images/`。

默认窗口在后台，系统可能将按钮绘制为非活动状态。拍摄用于文档的界面时，可设置 `SLIM_FOCUS_DEMO=1` 请求临时聚焦演示窗口，此时不接收键盘输入。系统是否允许切换焦点取决于当前会话。
