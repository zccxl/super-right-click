# 隐私与权限 · Privacy

超右在 Mac 本机处理文件。应用无需注册账户，当前源码无遥测或崩溃上报服务。选择用其他应用打开文件、使用系统剪贴板或在云盘目录中操作时，相关系统服务和目标应用按各自的设置处理数据。

## 什么时候会用到权限

| 功能 | 用途 | 可以怎样选择 |
| --- | --- | --- |
| 访达扩展 | 显示右键菜单，向主程序传递用户选择的动作和文件路径 | 只用快捷面板时可以关闭扩展 |
| 自动化 → 访达 | 打开快捷面板时读取选中项与当前目录，选中新文件，必要时请访达移动或恢复文件 | 拒绝后部分动作受限，仍可使用扩展直接提供的文件操作 |
| 辅助功能 | 给访达发送按键，例如新建后进入改名、立即切换隐藏文件显示 | 可以手动改名。缺少权限时切换隐藏文件显示可能会重启访达 |
| 文件与文件夹 | 读取或写入用户选择的受保护目录 | 按具体目录授权，或选择其他目录 |
| 完整磁盘访问权限 | 部分受保护位置、从废纸篓移回时可能需要 | 可选。操作受阻时先检查文件读写和目录授权，也可以在访达里手动移回 |
| 登录项 | 登录后自动运行主程序，以便使用快捷键 | 新安装默认关闭。在「使用入门」或「通用」中自行开启。升级沿用系统现有设置 |

「仍要打开」是 macOS 对特定下载应用的启动例外。文件权限控制程序运行之后可以访问的位置。可以在「系统设置 → 隐私与安全性」中检查和撤销已授予的权限。

## 数据保存在什么地方

- 主程序配置位于 `~/Library/Application Support/SuperRightClick/`。`config.json` 和 `config.backup.json` 保存目录、最近选择、模板正文、菜单、打开方式和快捷键等信息。解析异常时会保留带时间戳的配置副本。
- 访达扩展在自己的沙盒偏好设置中缓存最近一次同步的配置（`lastConfig`），包括目录和模板的菜单信息。自 3.4.2 起，主程序在同步前会移除模板正文及自定义模板的源文件路径。首次打开菜单时可以先显示缓存内容。扩展容器路径为 `~/Library/Containers/com.zxl.superrightclick.FinderExtension/`。
- `cutboard.json` 暂存剪切文件的路径和文件身份信息。粘贴成功、取消剪切或重新剪切时更新或清除。部分失败的项目可能保留待重试，退出应用后仍可存在。
- 交付清单的材料路径、分件设置和换版记录保存在本次运行的内存中。选择「清空文件引用」可保留材料名称和分配规则，退出应用后清除清单。导出的成品保存在你选择的目录中。
- 撤销记录存于主程序内存，记录最近一笔可撤销操作。执行撤销、被新记录替换或退出应用时清除。原文件与输出仍保存在用户选择的文件系统位置。
- 主程序日志位于 `~/Library/Logs/SuperRightClick/超右.log`。达到约 512 KiB 后轮换，另保留一份较早日志。扩展日志位于 `~/Library/Containers/com.zxl.superrightclick.FinderExtension/Data/Library/Logs/SuperRightClick/`。日志含时间、运行状态、进程号、端口和错误代码。旧版本日志可能含真实路径。反馈时请仅摘录必要内容并检查个人信息。
- 复制路径、文件名或文件时使用系统剪贴板。剪贴板内容由系统管理。切换隐藏文件显示会修改访达偏好设置。

## 分件交付的隐私提醒

超右在本机检查所选材料的部分元数据、PDF 批注、已填表单和签名等信息。隐私提醒只列出风险类别。标为「仅限内部」的材料及其硬链接会阻止对外导出。另存的副本需要单独标记。

直接合并的照片页会清理定位、作者和说明。PDF 页面仍可能保留批注、表单内容和内嵌照片的信息。单独附件按原样复制，可能带有下载地址、访达注释或其他个人信息。对外发送前请核对成品内容和附件。

## 检查更新

手动检查或开启自动检查后，主程序通过 HTTPS 向 GitHub 查询本项目最新正式版。自动检查默认关闭，开启后每 24 小时最多检查一次。接口不可用时会尝试读取该版本的 `update.json` 附件。GitHub 及其下载服务会收到 IP 地址和常规请求头。请求不包含选中文件、路径、设置、设备标识或账户凭据。

自动检查开关、最近检查时间、跳过的版本和待查看的发布说明保存在本机应用偏好设置中。点击「前往下载」后，系统浏览器打开 GitHub 对应版本的页面。下载与安装由你完成。

## 本机通信

沙盒中的访达扩展通过 IPv4 回环地址 `127.0.0.1` 与主程序交换菜单配置、选区路径、剪切状态、撤销标题和操作请求。主程序从 `48623–48640` 中选用一个可用端口。它在处理请求前核对连接所属进程以及扩展签名。实现见 [LocalChannel.swift](Shared/LocalChannel.swift) 和 [PeerCheck.swift](SuperRightClick/PeerCheck.swift)。

## 删除本地数据

在通用设置中关闭开机启动与访达扩展，等待文件操作完成后退出超右。将应用移到废纸篓。若要清除偏好、模板、剪切记录和日志，在访达「前往文件夹」中检查并移除上述专属目录。删配置前先另存需要保留的模板，系统剪贴板可通过复制另一段文本覆盖。

## English

Checklist paths, split settings and revision history stay in memory for the session. Exports remain in the folder you select. Split Delivery checks selected metadata, PDF annotations, completed forms and signatures locally. Notices describe categories of information. Mark internal files explicitly. This also blocks their hard links from external export. Mark independent copies separately.

Photo pages remove location, author and description metadata. PDF pages may retain annotations, form values and embedded photo metadata. Attachments are copied as originals and may carry download URLs, Finder comments and personal information. Review the finished files before sharing them.

Manual checks and optional background checks contact GitHub over HTTPS for the latest stable release. The app falls back to the release’s `update.json` attachment if the API is unavailable. Background checks are off by default and run at most once every 24 hours when enabled. GitHub and its download service receive your IP address and normal request headers. The app sends no selected files, paths, preferences, device IDs or account credentials. Update preferences, the last attempt, skipped version and pending release notes are stored locally. Downloads open in your browser for manual installation.

Processing runs locally. There are no accounts, analytics or automatic crash uploads. The sandboxed Finder extension sends action requests and paths to the app over IPv4 loopback. The app checks the connecting process and its signature. Configured folders, templates, preferences and pending cuts persist in Application Support. The extension caches the last configuration in its sandbox preferences. Starting in 3.4.2, the app removes template contents and custom template source paths before syncing with the extension. The latest undo record lives in memory. Logs rotate locally. Remove private details before sharing excerpts, especially from older builds.

Finder automation reads selections on demand. Accessibility supports Finder keystrokes. Full Disk Access is optional for protected locations and some Trash restores. Open at Login is opt-in on new installations. Upgrades keep your existing login item setting. To uninstall, disable login and the extension, finish pending operations, quit and remove the app. The paths above identify its local configuration and logs. External apps, cloud folders and the system clipboard follow their own settings.
