# 更新记录 · Changelog

## 3.4.2 · 2026-12-31

- **批量改名**在单次编辑后立即更新预览，连续输入时自动合并请求。移动或复制大量文件时，超右会并行核对文件，再按选取顺序处理重名。
- **PDF 合并列表**按需加载可见行。纯照片导出 PDF 时逐页写入，降低峰值内存。分件调序时会复用同一文件版本的隐私检查结果，手动检查会重新读取材料。
- **访达右键菜单**减少了重复的配置传输。解压前分块读取 ZIP 目录，降低大压缩包预检的内存占用。
- 在「设置 → 打开方式」中将 **Winc** 设为主力编辑器，即可在快捷面板按 `E` 打开选中项。

- **Batch rename and transfers.** A single edit updates the preview immediately. Rapid edits are grouped together. SuperRightClick checks large selections in parallel and resolves name conflicts in selection order.
- **PDFs and Delivery Checklist.** Long PDF lists load rows as you scroll. Photo-only PDF exports write one page at a time to reduce peak memory use. Reordering a split delivery reuses privacy checks for unchanged files. Run a manual check to scan them again.
- **Finder and ZIP files.** Context menus send less configuration data. SuperRightClick reads the ZIP directory in chunks to reduce memory use before extraction.
- **Winc.** Choose Winc as your default editor in **Settings → Open With** and press `E` in the Quick Panel to open your selection.

## 3.4.1 · 2026-12-28

在「设置 → 通用」中可以调整两项偏好。

- **界面语言**可选「跟随系统」「简体中文」或 English。设置页即时切换，访达下次打开右键菜单时同步。自定义模板和目录名称会保留。
- **操作提示**默认「全部显示」。选「仅显示异常」可隐藏成功和进度浮窗，选「全部关闭」可关闭操作反馈浮窗。仍可从菜单栏或快捷面板撤销操作。删除确认、选中项信息和手动检查更新的结果仍会显示。

Two new options are available in **Settings → General**.

- **Language** lets you choose System Default, 简体中文 or English. Settings switches immediately, and Finder uses your choice the next time you open a context menu. Custom template and folder names are preserved.
- **Action Feedback** defaults to Show All. Choose Issues Only to hide success and progress messages, or Off to silence action feedback. Undo remains available from the menu bar and Quick Panel. Delete confirmations, Selection Info and manual update results still appear.

## 3.4.0 · 2026-12-28

- 在交付清单中打开「分件交付」，将同一批材料分配给对外版和内部版。两版可以分别设置顺序、附件、文件名、大小上限和图片压缩。
- 标为「仅限内部」的材料及其硬链接会阻止对外导出。导出前在本机检查批注、表单、照片定位等信息，对外版有提醒时需要确认。
- 只生成有变化的版本。每版按 PDF 与附件的实际总大小验收，全部通过后一次保存本批目录。撤销会移走本批成品，保留早先的版本。

Use **Split…** in the Delivery Checklist to prepare external and internal versions from shared files. Each version has its own order, attachments, PDF name, size limit and compression setting. Internal-only files and their hard links block external export. Review local privacy notices before exporting. The app saves changed versions together after checking the actual size of each PDF and its attachments. Undo applies to that batch.

## 3.3.0 · 随 3.4.0 发布 / Included in 3.4.0

- 移动、复制和粘贴遇到重名、跨卷或文件变化时可逐项预览，核对目标路径并选择要执行的文件。落盘时独占创建并按批次撤销。
- 交付清单支持拖放换件、行间插入和同名补件建议。换件后可直接查看页码变化。

Preview conflicts, cross-volume transfers and changed items before moving, copying or pasting. Drop files onto checklist rows to replace them, insert between rows and confirm matches for missing documents.

## 3.2.1 · 随 3.4.0 发布 / Included in 3.4.0

- 跨卷移动在发布副本前后核对文件，成功后将原件移到源卷废纸篓。检测到并发改动时保留原件，提示核对两处文件。目录复制会复核子项，移动、复制、剪切和移到废纸篓会拦截父子重叠选区。
- 普通合并和交付清单都会检查不同 PDF 之间的同名表单字段。交付清单支持取消导出，发布前重查必需附件，更新换版、移除和撤销状态。
- 减少竖拍照片导出的大小与长文档的内存占用。清理照片页的定位、作者和说明信息，改善白底扫描件的页序核验。优化清单换序、快捷面板切换和大批量隐藏操作。
- 修复批量改名撤销后的统计和硬链接冲突，单独提示设置备份失败。

Cross-volume moves now verify the copy and retain the source in the original volume’s Trash. Changes detected during publication leave the source recoverable. Both PDF workflows check for conflicting form fields. Delivery exports support cancellation, recheck required attachments, remove photo location and author information, and use less memory for long text PDFs. This version also improves keyboard navigation, rename retries and backup reporting.

## 3.2.0 · 随 3.4.0 发布 / Included in 3.4.0

- 新增交付清单。通过访达右键、快捷面板 `J` 或菜单栏跨目录收集 PDF 和图片，检查缺件与重复项，按顺序导出。换件时比较页码与大小，另存新版后可撤销本次导出。
- 3.1.3 安全与性能修复同步纳入。文件夹和包改用废纸篓，移动、剪切和撤销核对文件与目录身份。批量改名保留失败项的原序号，图片处理识别多帧和多页文件。
- 优化大选区的访达读取和剪切状态同步、慢目录查询、PDF 调序和图片预估。

Collect PDFs and images from multiple Finder folders with the Delivery Checklist, review missing documents and revisions, and export a size-checked PDF. This build includes the 3.1.3 file safety and responsiveness fixes, including identity checks for file actions, retryable batch renames, and faster selection, PDF and image previews.

## 3.1.2 · 2026-12-27

- 优化访达右键菜单和快捷面板对大批量选区的处理。扩展按菜单回收旧动作，减少保留的文件路径。
- 图片预估复用相同格式和质量的采样结果，关闭面板时释放缩略图。每次预览仍检查输出文件重名。
- 批量改名复用源文件信息，输入新规则时取消过期预览，执行前重新检查目标冲突和文件身份。
- 将启动时的扩展扫描移到后台，首次登记访达快捷键时再预热 AppleScript。

Finder menus and the Quick Panel handle large selections faster. Image previews reuse size estimates and release thumbnails when closed. Batch rename cancels superseded previews and rechecks conflicts before execution. Extension checks now run in the background during startup.

## 3.1.1 · 2026-12-26

- 从菜单栏或「设置 → 通用 → 软件更新」检查 GitHub 正式版，阅读发布说明并前往对应版本下载页。
- 自动检查默认关闭，开启后每 24 小时最多检查一次。发现新版时菜单栏显示提示点，可稍后提醒或跳过该版本。安装由用户手动完成。

Check for stable releases from the menu bar or Settings → General. View release notes, open the GitHub download page, skip a version or wait until the next check. Background checks are opt-in and run at most once every 24 hours.

## 3.1.0 · 2026-12-26

- 首次公开发布通用 DMG，支持 Apple Silicon 与 Intel。安装包使用本地签名，未经 Apple 公证。
- 主程序、访达扩展、设置和批量改名窗口支持简体中文和英文。内置模板随系统语言切换，保留自定义名称。
- 首次启动显示「使用入门」，提供访达扩展、自动化授权和快捷键指引。新安装由用户决定是否开机启动。
- 修复短任务完成后撤销按钮被裁切、快速切换面板后高度回跳、多选预览误报缺少模板的问题。批量改名通过结构化错误识别写入权限。
- 新增中英文演示、产品网站和安装指南。Release 构建清理二进制中的本机调试路径。

This first public DMG adds English and Simplified Chinese interfaces, an opt-in login item and a setup guide for Finder. It fixes clipped undo buttons, panel resizing during quick input and incorrect template warnings when previewing a multi-file selection.

### 开源准备

- 以 3.0.1 为起点发布 MIT 授权的源码，同时提供中英文说明、贡献指南和隐私说明。
- 移除敏感文件权限探测，首次使用面板时再读取访达选区。区分访达自动化授权与文件访问授权。
- 日志收敛为运行状态和错误代码，避免写入选中文件名、完整路径、命令输出及操作提示原文。
- 拆分构建、测试、本地安装与 DMG 制作。发布脚本在打包时生成 SHA-256 校验文件。
- 在 GitHub Actions 上编译三个目标并运行核心测试。真实废纸篓移回可在本机单独验证。

## 3.0.1 · 2026-12-26

- 为剪切、删除、批量改名和撤销增加文件身份检查，避免操作同名替换件。
- 加强目录产物的修改保护、部分失败重试与访达落点记录。
- 修复图片压缩、撤销快照、混合选区、停用目录和面板联动问题。

## 3.0.0 · 2026-12-25

- 新增 ⌥R 快捷面板、批量改名、图片处理、PDF 合并及最近一次操作撤销。
- 更新访达菜单、状态栏与设置界面，并保留旧版配置兼容性。
