# 参与超右开发 · Contributing

欢迎用中文或英文讨论。请用临时文件复现问题，并说明 macOS 版本、芯片、超右版本或提交号、入口、预期结果与实际结果。涉及文件泄露、越权或数据丢失的报告走[私密渠道](SECURITY.md)。

## 从哪里开始读代码

| 目录 | 职责与入口 |
| --- | --- |
| [FinderExtension](FinderExtension) | Finder Sync 沙盒扩展，由 `FinderSync.swift` 构建右键菜单，`ExtensionState.swift` 负责同步与动作投递 |
| [SuperRightClick](SuperRightClick) | 菜单栏主程序。`QuickPanel.swift` 处理快捷面板，`ActionServer.swift` 分发动作，`FileOps.swift`、`MediaOps.swift` 与 `UndoCenter.swift` 执行文件操作和撤销 |
| [Shared](Shared) | 配置模型、文件身份、菜单定义、批量改名规划与本机通信 |
| [SettingsUI](SettingsUI) | 按需加载的 SwiftUI 设置界面和批量改名窗口 |
| [scripts](scripts) | 编译、测试、安装、DMG 排版与图标生成 |

## 在本机验证

安装完整 Xcode 和 XcodeGen。工程以 [project.yml](project.yml) 为准。`make setup` 可以单独生成 Xcode 工程。参考环境为 Xcode 27.1、XcodeGen 2.46.0、macOS 27.3。部署目标为 macOS 14。

```sh
brew install xcodegen
make build
make test
```

- `make build` 生成工程并编译三个 Release 目标，产物位于 `build/DerivedData/Build/Products/Release/`。默认只验证编译。运行带访达扩展的应用需要本机签名。
- `make test` 在临时目录运行 16 组中文测试和一组独立的英文回归测试，含旧版配置、更新检查、双语切换、访达菜单、改名回滚、同名替换、撤销、图片及 PDF。测试进程关闭了应用日志写入，使用临时回收目录。
- `make test-integration` 额外把一个新建的测试文件移入系统废纸篓，检查实际落点并恢复。需要当前账户能访问自己的废纸篓。
- GitHub Actions 在标准 macOS 执行器上运行编译和核心测试。真实访达、权限交互、系统废纸篓及 DMG 布局在本机单独验收。

## 本机签名和运行

主程序从自己的签名要求推导出访达扩展的签名要求。主程序、扩展和设置框架使用同一身份。访达扩展在部分系统上需要有效的本机证书才能注册。可以使用已有的代码签名证书，也可以用「钥匙串访问 → 证书助理 → 创建证书」创建自己的本地代码签名身份。仅在本机开发使用自己的证书，私钥留在自己的钥匙串中。[Apple 证书助理说明](https://support.apple.com/guide/keychain-access/kyca8916/mac)

```sh
security find-identity -v -p codesigning
```

将对应身份的完整名称或指纹填入 `SIGN_IDENTITY`。以下示例假定证书名称为 `SuperRightClick Local`。选择符合你目的的一条命令运行。

```sh
SIGN_IDENTITY="SuperRightClick Local" make build
SIGN_IDENTITY="SuperRightClick Local" make install
SIGN_IDENTITY="SuperRightClick Local" make dmg
SIGN_IDENTITY="SuperRightClick Local" make release
```

- `build` 使用指定身份签名 Release 产物并检查嵌套签名。
- `install` 构建 Debug 版，退出正在运行的超右，替换 `/Applications/SuperRightClick.app`，注册扩展、重启访达并启动应用。请先等访达完成文件操作。开发版与现有版本共用应用标识和配置。
- `dmg` 通过访达排版安装窗口，需要图形会话和自动化权限。输出 `dist/SuperRightClick-<版本>.dmg` 和 `.dmg.sha256`。它直接使用 Release 产物，安装单独执行。
- `release` 先执行核心测试再制作本地签名的 DMG。当前安装包未经 Apple 公证。向 GitHub 发布版本由维护者单独处理。

默认版本取自 `project.yml`，构建号取本机时间。打包遇到同名 DMG 时会停止。需要重做本机包时，先检查版本，再使用 `SIGN_IDENTITY="SuperRightClick Local" ./scripts/release.sh --force`。

正式版标签采用 `v主版本.次版本.补丁版本`。发布时将 DMG、校验文件和 `update.json` 一起附到 GitHub Release。后者在匿名 API 限流时提供同一份发布信息。从正式版草稿生成附件时，确认版本号和说明与最终发布内容一致，字段包括 `tag_name`、`body`、`draft: false`、`prerelease: false`。

## 双语界面

用 `L10n.text("已选 %@ 项", count)` 传入界面文案和参数，在 [Localizable.strings](Shared/en.lproj/Localizable.strings) 维护对应英文。英文语序有变化时可以用 `%2$@`、`%1$@` 调整参数顺序。用户输入的名称和路径只作为参数。修改界面后，分别检查中文和英文下的窄窗口、按键提示和权限说明。

## 提交修改

1. 从 `main` 新建分支。一次 PR 聚焦一个问题，说明如何触发它以及如何验证修复。
2. 文件操作变更请覆盖会受影响的边界，例如同名冲突、跨卷移动、操作后文件已修改。配置新增字段要兼容已有的 `config.json`。
3. 运行 `make build` 和 `make test`。改动访达菜单时，用临时文件检查右键菜单与 ⌥R 两个入口，确认落点和撤销结果。界面变更请附使用示例文件的截图。
4. 提交源码和工程定义。请将生成工程、构建物、证书、日志、个人路径和用户配置留在本机。

## English quick start

Use full Xcode and XcodeGen. Run `make build` and `make test` before opening a pull request. The default build checks compilation without a signing identity. `make test-integration` also restores a disposable file from the real system Trash.

To run the Finder extension, set `SIGN_IDENTITY` to your own local code-signing identity. `make install` replaces the app in Applications, restarts Finder and opens the Debug build. It shares configuration with any installed copy. `make dmg` packages the signed Release build locally. `make release` runs the tests first. Both packaging commands require a graphical session and Finder automation permission.

Use `L10n.text` for interface copy and update [the English strings](Shared/en.lproj/Localizable.strings). Pass file names and paths as arguments. Check layouts in both languages. Submit focused pull requests against `main`. Include reproducible steps, test results and screenshots with fictional data for UI changes. Contributions are accepted under the project's [MIT license](LICENSE).
