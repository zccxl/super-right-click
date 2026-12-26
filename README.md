<p align="center">
  <img src="docs/icon.png" width="96" alt="超右应用图标">
</p>

# 超右 · SuperRightClick

[English](README.en.md) · [使用与权限](PRIVACY.md) · [参与开发](CONTRIBUTING.md) · [更新记录](CHANGELOG.md)

在访达里选中文件，按 **⌥R**。接着按 `R` 预览批量改名，按 `F` 压缩图片或合并 PDF，按 `Z` 撤销最近一次支持撤销的操作。常用动作也可以从访达右键菜单打开。

<p align="center">
  <img src="docs/quick-panel.png" width="532" alt="访达选中三张演示图片后，快捷面板突出显示 F 键，可转换或压缩图片">
</p>

超右用 Swift、AppKit 和 SwiftUI 编写。文件处理在本机进行。部署目标为 **macOS 14+**，可构建 Apple Silicon 和 Intel 通用应用，当前界面为简体中文。

## 获取与安装

当前公开的是基于 3.0.1 的源码。请按下方步骤编译，或查看 [Releases](https://github.com/zccxl/super-right-click/releases) 中已发布的安装包。GitHub 的 **Code → Download ZIP** 提供项目源码。

### 从源码运行

准备完整的 Xcode 和 XcodeGen。编译与核心测试可以在没有签名证书的情况下完成。

```sh
git clone https://github.com/zccxl/super-right-click.git
cd super-right-click
brew install xcodegen
make build
make test
```

运行访达扩展时，主程序与扩展要使用同一本机代码签名身份。可以用「钥匙串访问」创建自己的本地测试证书。执行 `security find-identity -v -p codesigning` 查看可用身份。

将下面的证书名换成自己的。此命令会替换「应用程序」中的超右并重启访达，请先等访达完成文件操作。

```sh
SIGN_IDENTITY="SuperRightClick Local" make install
```

详见[本机签名、测试和打包](CONTRIBUTING.md)。

### 安装本地签名的测试包

如果某个版本提供了未经 Apple 公证的 DMG，请先核对发布来源与 SHA-256。将 DMG 和对应的 `.dmg.sha256` 放在同一目录，在该目录执行 `shasum -a 256 -c 文件名.dmg.sha256`，确认结果为 `OK`。

1. 打开 DMG，将超右拖入「应用程序」，推出映像，再从「应用程序」启动超右。
2. 如果 macOS 提示无法验证开发者，确认文件可信且完整后，前往「系统设置 → 隐私与安全性」，在系统提供该选项时点按超右对应的「仍要打开」。请保留系统全局安全检查。若提示文件已损坏或含有恶意软件，请停止安装并核对来源。[Apple 安装说明](https://support.apple.com/zh-cn/102445)
3. 打开菜单栏的超右 → 设置 → 通用 → 访达扩展，按系统提示启用。回到访达，在临时文件夹中检查右键菜单。首次使用 ⌥R 时允许超右控制访达，授权完成后如果看到重试提示就按 `R`。

本机签名的测试包在其他 Mac 上可能受到系统安全策略限制。主程序成功打开后，还需要单独验证访达菜单。**完整磁盘访问权限可选**，仅在访问受保护位置遇到限制时再考虑开启。[权限、日志与卸载](PRIVACY.md)

## 第一次试用

先复制几份测试文件到空文件夹。全选，按 `⌥R` 再按 `R`，添加编号并检查预览，按 `⌘↩` 执行。回到访达后按 `⌥R` 再按 `Z`，文件应恢复原名。

| 打开面板后 | 操作 |
| --- | --- |
| `W` | 新建文本、Markdown、Office 或自定义后缀文件 |
| `R` | 批量改名，预览冲突和扩展名 |
| `F` | 图片转 JPG、PNG、HEIC 或压缩，多份 PDF 可以排序合并 |
| `Q` | 复制绝对路径、主目录简写、终端转义或 Markdown 链接 |
| `S` / `C` / `G` | 移动、复制到目录或打开常用目录 |
| `1` – `5` | 移动到面板上对应的最近或固定目录 |
| `A` | 压缩文件或解压 ZIP |
| `空格` | 搜索动作 |
| `Z` | 撤销最近一次可撤销的操作 |

**撤销只保留一笔，退出主程序后清空。** 文件名冲突、同名替换或操作后内容被修改时，超右会检查文件身份和状态，部分操作可能被拒绝。彻底删除无法撤销。

## 参与项目

- 构建、测试、代码结构与本机验收见[贡献指南](CONTRIBUTING.md)。
- 提交问题时请提供可复现步骤并使用虚构文件名。[问题反馈与功能建议](https://github.com/zccxl/super-right-click/issues/new/choose)
- 涉及文件丢失、隐私或权限的问题请使用[私密安全报告](SECURITY.md)。

[MIT License](LICENSE) · Copyright © 2026 zccxl
