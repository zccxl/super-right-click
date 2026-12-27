<p align="center">
  <img src="docs/icon.png" width="96" alt="超右应用图标">
</p>

# 超右 · SuperRightClick

[English](README.en.md) · [官网](https://zccxl.github.io/super-right-click/) · [隐私与权限](PRIVACY.md) · [贡献指南](CONTRIBUTING.md) · [更新记录](CHANGELOG.md)

在访达中选中文件，按 **⌥R**。接着按 `R` 预览批量改名，按 `F` 压缩图片或合并 PDF，按 `Z` 撤销最近一笔支持的操作。常用动作也可以从右键菜单打开。

**[下载 3.1.2 通用版 DMG](https://github.com/zccxl/super-right-click/releases/download/v3.1.2/SuperRightClick-3.1.2.dmg)** · [SHA-256 校验文件](https://github.com/zccxl/super-right-click/releases/download/v3.1.2/SuperRightClick-3.1.2.dmg.sha256) · [所有版本](https://github.com/zccxl/super-right-click/releases)

支持 **macOS 14 及以上**、Apple Silicon 与 Intel。超右用 Swift、AppKit 和 SwiftUI 编写，文件处理在本机完成。界面跟随系统语言，支持简体中文和英文。

<p align="center">
  <img src="docs/demo.gif" width="640" alt="真实操作演示：在快捷面板按 F 比较图片输出体积，将三张 PNG 转为 JPG，点击撤销后只保留原图">
</p>

[查看静态快捷面板截图](docs/quick-panel.png)

## 安装 3.1.2

安装包使用本地代码签名，未经 Apple 公证。下载使用无需开发者账号。部分 Mac 的安全策略可能会限制应用或访达扩展。

1. 下载上面的 DMG 和校验文件，放到同一个文件夹。打开终端，进入该文件夹，运行下列命令并确认结果为 `OK`。

   ```sh
   shasum -a 256 -c SuperRightClick-3.1.2.dmg.sha256
   ```

2. 打开 DMG，将超右拖入「应用程序」，推出映像，再从「应用程序」启动。升级时，先等文件操作完成并退出旧版。
3. 若 macOS 提示无法验证开发者，确认来源与校验值后，在「系统设置 → 隐私与安全性」中查看超右对应的「仍要打开」。如系统提供该选项，可只对超右确认打开，保留系统全局安全检查。若提示文件损坏或含有恶意软件，请停止安装并核对来源。[Apple 安装说明](https://support.apple.com/zh-cn/102445)
4. 首次启动打开「使用入门」，按提示启用访达扩展，在临时文件夹里试一下右键。随时可以从菜单栏的「超右 → 设置 → 使用入门」回到这里。
5. 在访达按 `⌥R`，首次使用时允许超右控制访达以读取选区。若看到重试提示，按 `R`。开机启动、辅助功能和完整磁盘访问权限均可按需开启。[权限用途与卸载](PRIVACY.md)

### 检查更新

从 3.1.1 起，可在菜单栏点击「检查更新…」，或打开「设置 → 通用 → 软件更新」。自动检查默认关闭，开启后每 24 小时最多检查一次 GitHub 正式版。发现新版时菜单栏图标会出现提示点。可以查看发布说明、稍后提醒、跳过该版本，或点「前往下载」并手动安装。使用 3.1.0 的用户可按上面的步骤直接安装 3.1.2。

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

### 从源码试用 3.2.1 交付清单

1. 在访达选好 PDF 或单张静态图片，右键选「加入交付清单」，或按 `⌥R` 再按 `J`。换到别的文件夹可以继续加入。关闭窗口后，从菜单栏或访达空白处重新打开。
2. 用「新建材料」列出待补项，选择文件并调整顺序。取消勾选「纳入合并」可单独保留签名原件。导出前核对来源、缺件、重复项和页码。
3. 填写文件名与大小上限，默认 5 MB，留空表示不限。选择目录后先生成临时副本。若实际超限且开启压缩，超右会尝试压缩图片页，保留原 PDF 中的文字。仍超限时会显示差额。
4. 收到修订件时选中对应材料，点「换件…」检查页码和体积变化，再另存新版。遇到同名文件时请改名或另选目录。撤销本次导出会将该版移到废纸篓。

导出过程中可以取消。遇到同名表单字段时，请将冲突的 PDF 单独保留，以免改动填写内容。照片页会移除定位、作者和说明信息，HEIC 会转成高质量 JPEG。原 PDF 页面中仍可能含有元数据和批注。

清单只在超右运行期间保留。选择「更多 → 清空文件引用」可以沿用材料名称和顺序。清单使用独立的本地记录，系统剪贴板可照常使用。

## 参与项目

- 构建、测试、代码结构与本机验收见[贡献指南](CONTRIBUTING.md)。
- 提交问题时请提供可复现步骤并使用虚构文件名。[问题反馈与功能建议](https://github.com/zccxl/super-right-click/issues/new/choose)
- 涉及文件丢失、隐私或权限的问题请使用[私密安全报告](SECURITY.md)。

[MIT License](LICENSE) · Copyright © 2026 zccxl
