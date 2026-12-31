import AppKit
import SwiftUI

/// S2 · 批量改名工作台（棱光风格，实时双栏对照、差异青色高亮、独立灰显扩展名、冲突预警与主程序通知闭环）
struct BatchRenameWindowView: View {
    let urls: [URL]
    let onClose: () -> Void

    enum RuleFocus: Hashable {
        case find, prefix, startNumber
    }

    @State private var rules = BatchRenameRules()
    @State private var startNumberText = "01"
    @State private var activeRequestID: String?
    @State private var completedCount = 0
    @State private var totalCount = 0
    @State private var session = BatchRenameSession()
    @State private var locationError: String?
    @State private var permissionDeniedFolder: String?
    @State private var privacyBlockedPath: String?
    @FocusState private var focusedField: RuleFocus?
    @Environment(\.colorScheme) private var colorScheme

    private var isRunning: Bool { activeRequestID != nil }
    private var rulesDisabled: Bool { isRunning || session.isFinished || session.resultError != nil }

    private var numberValidationError: String? {
        guard rules.numberEnabled else { return nil }
        let trimmed = startNumberText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        guard trimmed.allSatisfy(\.isNumber), let val = Int(trimmed), val >= 0, val <= 9_999_999 else {
            return L10n.text("起始编号请输入 0 到 9999999 之间的整数")
        }
        return nil
    }

    private var effectiveRules: BatchRenameRules {
        var r = rules
        let trimmed = startNumberText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            r.numberEnabled = false
        } else if let val = Int(trimmed) {
            r.startNumber = max(0, min(val, 9_999_999))
        }
        return r
    }

    @State private var plannedRules: BatchRenameRules?
    @State private var lastRuleEdit: TimeInterval = 0
    @State private var selection: (files: [FileSelection], sources: BatchRenamePlan.Sources)?
    @State private var selectionError: String?

    private var topErrorMessage: String? {
        selectionError ?? session.resultError ?? numberValidationError ?? session.blockingConflict?.message
    }

    private var canSubmit: Bool {
        !rulesDisabled && plannedRules == effectiveRules && topErrorMessage == nil && session.plan.changedCount > 0
    }

    // 只在打开工作台时采集一次。改动规则只取消预览计算，不重新认领同名文件。
    private func captureSelection() async {
        guard selection == nil else { return }
        let input = urls
        let snapshot = await Task.detached(priority: .userInitiated) {
            let files = input.compactMap(FileSelection.init)
            return (files: files, sources: BatchRenamePlan.Sources(urls: input))
        }.value
        guard !Task.isCancelled else { return }
        guard snapshot.files.count == input.count else {
            selectionError = L10n.text("无法核实选区，请在访达中重新选择")
            return
        }
        selection = snapshot
    }

    private func updatePreview(for requested: BatchRenameRules) async {
        guard !rulesDisabled, let sources = selection?.sources, plannedRules != requested else { return }
        if plannedRules != nil {
            // 单次编辑立即预览，连续输入时只计算最后一次修改。
            let now = ProcessInfo.processInfo.systemUptime
            let isTyping = now - lastRuleEdit < 0.1
            lastRuleEdit = now
            if isTyping { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard !Task.isCancelled else { return }
        let current = session
        let preview = Task.detached(priority: .userInitiated) {
            current.preview(sources: sources, rules: requested)
        }
        let result = await withTaskCancellationHandler {
            await preview.value
        } onCancel: {
            preview.cancel()
        }
        guard !isRunning, !Task.isCancelled, requested == effectiveRules else { return }
        session.updatePreview(result)
        plannedRules = requested
        locationError = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(PrismUI.line)
            if !session.isFinished {
                rulesSection.disabled(rulesDisabled)
            }
            previewTable
                .padding(.horizontal, 16)
            troubleSection
            bottomBar(session.plan)
        }
        .background(PrismUI.windowBg)
        .frame(minWidth: 608, idealWidth: 740, maxWidth: .infinity,
               minHeight: 510, idealHeight: 536, maxHeight: .infinity)
        // 隐藏快捷键按钮：⌘1/2/3 跳到对应规则并自动启用，⌘↩ 提交，Esc 关窗
        .background {
            Group {
                Button("") { jumpToRule(1) }.keyboardShortcut("1", modifiers: .command)
                Button("") { jumpToRule(2) }.keyboardShortcut("2", modifiers: .command)
                Button("") { jumpToRule(3) }.keyboardShortcut("3", modifiers: .command)
                Button("") { submitRename() }.keyboardShortcut(.return, modifiers: .command)
                Button("") { if !isRunning { onClose() } }.keyboardShortcut(.escape, modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .task { await captureSelection() }
        .task(id: selection == nil ? nil : effectiveRules) { await updatePreview(for: effectiveRules) }
        .onAppear {
            focusedField = .prefix
        }
        .onReceive(NotificationCenter.default.publisher(for: .srcBatchRenameProgress)) { note in
            handleProgress(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .srcBatchRenameFinish)) { note in
            handleFinish(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .srcBatchRenameUndone)) { note in
            guard let id = note.userInfo?["requestID"] as? String,
                  let paths = note.userInfo?["paths"] as? [String] else { return }
            session.didUndo(requestID: id, paths: paths)
        }
    }

    // MARK: - 顶部标题栏（49pt + 锁形「扩展名不变」）

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(nsImage: MenuIconFactory.prismIcon("rename", size: 20, isDark: colorScheme == .dark))
                .frame(width: 20, height: 20)
            Text(session.hasResults ? L10n.text("本次结果") : L10n.text("批量改名"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PrismUI.ink)
            Text(session.hasResults && !session.isFinished
                 ? L10n.text("修改规则只影响待处理项")
                 : L10n.text("已选 %@ 项", urls.count))
                .font(.system(size: 12))
                .foregroundStyle(PrismUI.muted)
            Spacer()
            Button {
                rules.keepExtension.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: rules.keepExtension ? "lock.fill" : "lock.open")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(rules.keepExtension ? PrismUI.blue : PrismUI.muted)
                    Text(rules.keepExtension ? L10n.text("扩展名不变") : L10n.text("连同扩展名一起改"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(rules.keepExtension ? PrismUI.ink : PrismUI.warn)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(PrismUI.cardBg, in: Capsule())
                .overlay { Capsule().strokeBorder(PrismUI.line, lineWidth: 1) }
            }
            .buttonStyle(.plain)
            .disabled(rulesDisabled)
            .help(L10n.text("开启时只修改主文件名，保护最后一个扩展名不被误改"))
        }
        .padding(.leading, 78)
        .padding(.trailing, 17)
        .frame(height: 49)
        .background(
            LinearGradient(
                colors: [Color.cyan.opacity(0.08), Color.clear, Color.purple.opacity(0.08)],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }

    // MARK: - 3 条叠加规则行（替换文字 → 加前后缀 → 编号）

    private var rulesSection: some View {
        VStack(spacing: 7) {
            // 规则 1：替换文字
            HStack(spacing: 10) {
                Toggle(L10n.text("替换文字"), isOn: $rules.replaceEnabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PrismUI.ink)
                    .frame(width: 112, alignment: .leading)
                    .disabled(isRunning)

                HStack(spacing: 7) {
                    ruleField(L10n.text("查找文字"), text: $rules.findText, enabled: rules.replaceEnabled,
                              isBad: rules.replaceEnabled && hasInvalidChars(rules.findText))
                        .focused($focusedField, equals: .find)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismUI.dim)
                    ruleField(L10n.text("替换为"), text: $rules.replaceText, enabled: rules.replaceEnabled,
                              isBad: rules.replaceEnabled && hasInvalidChars(rules.replaceText))
                }
                .opacity(rules.replaceEnabled ? 1 : 0.5)

                Text("⌘1")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(PrismUI.dim)
                    .frame(width: 24, alignment: .trailing)
            }
            .frame(height: 35)

            // 规则 2：加前缀后缀
            HStack(spacing: 10) {
                Toggle(L10n.text("加前缀后缀"), isOn: $rules.affixEnabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PrismUI.ink)
                    .frame(width: 112, alignment: .leading)
                    .disabled(isRunning)

                HStack(spacing: 7) {
                    ruleField(L10n.text("前缀（例如 交付_）"), text: $rules.prefix, enabled: rules.affixEnabled,
                              isBad: rules.affixEnabled && hasInvalidChars(rules.prefix))
                        .focused($focusedField, equals: .prefix)
                    Text(L10n.text("文件名"))
                        .font(.system(size: 12))
                        .foregroundStyle(PrismUI.muted)
                    ruleField(L10n.text("后缀"), text: $rules.suffix, enabled: rules.affixEnabled,
                              isBad: rules.affixEnabled && hasInvalidChars(rules.suffix))
                }
                .opacity(rules.affixEnabled ? 1 : 0.5)

                Text("⌘2")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(PrismUI.dim)
                    .frame(width: 24, alignment: .trailing)
            }
            .frame(height: 35)

            // 规则 3：编号
            HStack(spacing: 10) {
                Toggle(L10n.text("编号"), isOn: $rules.numberEnabled)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PrismUI.ink)
                    .frame(width: 112, alignment: .leading)
                    .disabled(isRunning)

                HStack(spacing: 7) {
                    Text(L10n.text("从")).font(.system(size: 12)).foregroundStyle(PrismUI.muted)
                    ruleField("01", text: $startNumberText, enabled: rules.numberEnabled,
                              isBad: numberValidationError != nil)
                        .frame(width: 64)
                        .focused($focusedField, equals: .startNumber)
                    Text(L10n.text("开始")).font(.system(size: 12)).foregroundStyle(PrismUI.muted)

                    Picker(L10n.text("位数"), selection: $rules.digits) {
                        ForEach(1...4, id: \.self) { d in
                            Text(L10n.text("%@ 位", d)).tag(d)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 68)
                    .disabled(!rules.numberEnabled || isRunning)

                    Picker(L10n.text("位置"), selection: $rules.numberPosition) {
                        Text(L10n.text("放末尾")).tag(BatchRenameRules.NumberPosition.suffix)
                        Text(L10n.text("放开头")).tag(BatchRenameRules.NumberPosition.prefix)
                    }
                    .labelsHidden()
                    .frame(width: 84)
                    .disabled(!rules.numberEnabled || isRunning)

                    Text(L10n.text("分隔")).font(.system(size: 12)).foregroundStyle(PrismUI.muted)
                    ruleField(L10n.text("无"), text: $rules.separator, enabled: rules.numberEnabled,
                              isBad: rules.numberEnabled && hasInvalidChars(rules.separator))
                        .frame(width: 52)
                    Spacer(minLength: 0)
                }
                .opacity(rules.numberEnabled ? 1 : 0.5)

                Text("⌘3")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(PrismUI.dim)
                    .frame(width: 24, alignment: .trailing)
            }
            .frame(height: 35)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func ruleField(_ placeholder: String, text: Binding<String>, enabled: Bool, isBad: Bool) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(PrismUI.ink)
            .padding(.horizontal, 8)
            .frame(height: 29)
            .background(PrismUI.fieldBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isBad ? PrismUI.warn : PrismUI.line, lineWidth: isBad ? 1.5 : 1)
            }
            .disabled(!enabled || isRunning)
    }

    // MARK: - 双栏实时对照表（旧名:新名 ≈ 1:1.16，变化段青色高亮，扩展名独立灰显）

    private var previewTable: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let usable = max(200, geo.size.width - 22 - 24 - 12)
                let oldW = usable * (1.0 / 2.16)
                let newW = usable - oldW

                VStack(spacing: 0) {
                    // 固定表头（31pt）
                    HStack(spacing: 6) {
                        Text(L10n.text("原文件名"))
                            .frame(width: oldW, alignment: .leading)
                        Spacer().frame(width: 24)
                        Text(L10n.text("新文件名"))
                            .frame(width: newW, alignment: .leading)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PrismUI.muted)
                    .padding(.horizontal, 11)
                    .frame(height: 31)
                    .background(PrismUI.cardBg)

                    Divider().overlay(PrismUI.line)

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(session.rows.indices, id: \.self) { idx in
                                renameRow(item: session.rows[idx], index: idx, oldW: oldW, newW: newW)
                            }
                        }
                    }
                }
            }
        }
        .frame(minHeight: 230)
        .background(PrismUI.shadeBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(PrismUI.line, lineWidth: 1)
        }
    }

    private func renameRow(item: BatchRenameItem, index: Int, oldW: CGFloat, newW: CGFloat) -> some View {
        let sourcePath = item.sourceURL.path
        let destination = session.completedDestinations[sourcePath]
        let location = destination.map { URL(fileURLWithPath: $0, isDirectory: item.isDirectory) } ?? item.sourceURL
        let failure = !isRunning && session.lastRules == plannedRules ? session.failures[sourcePath] : nil
        let newName = destination == nil ? item.newName : location.lastPathComponent
        let conflict = destination == nil && failure == nil ? item.conflict : nil
        return HStack(spacing: 6) {
            // 左栏：原文件名 + 独立扩展名
            HStack(spacing: 6) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: location.path))
                    .resizable()
                    .frame(width: 18, height: 18)
                Group {
                    Text(item.originalBase).foregroundStyle(PrismUI.ink)
                    + (item.originalExt.isEmpty ? Text("") : Text(".\(item.originalExt)").foregroundStyle(PrismUI.dim))
                }
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.middle)
            }
            .frame(width: oldW, alignment: .leading)
            .help(sourcePath)

            Image(systemName: "arrow.right")
                .font(.system(size: 11))
                .foregroundStyle(PrismUI.dim)
                .frame(width: 24)

            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if session.undonePaths.contains(sourcePath) {
                            Text(L10n.text("已撤销")).foregroundStyle(PrismUI.muted)
                            Text(item.originalName).foregroundStyle(PrismUI.ink)
                        } else if destination != nil {
                            Text(L10n.text("已完成")).foregroundStyle(PrismUI.cyan)
                            Text(location.lastPathComponent).foregroundStyle(PrismUI.ink)
                        } else if let conflict {
                            Text(shortConflictTag(conflict))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PrismUI.warn)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                            Text(item.newName).foregroundStyle(PrismUI.warn)
                        } else if item.changed {
                            if failure != nil { Text(L10n.text("失败")).foregroundStyle(PrismUI.warn) }
                            highlightedNewName(for: item)
                        } else {
                            if session.hasResults { Text(L10n.text("无需改名")).foregroundStyle(PrismUI.muted) }
                            Text(item.newBase).foregroundStyle(PrismUI.dim)
                            + (item.newExt.isEmpty ? Text("") : Text(".\(item.newExt)").foregroundStyle(PrismUI.dim.opacity(0.85)))
                        }
                    }
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(newName)
                    if let failure {
                        Text(failure)
                            .font(.system(size: 11.5))
                            .foregroundStyle(PrismUI.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 5)
                if session.hasResults {
                    Spacer(minLength: 0)
                    Button(L10n.text("定位")) { reveal(location, sourcePath: sourcePath) }
                        .controlSize(.small)
                        .disabled(isRunning)
                        .help(location.path)
                        .accessibilityLabel(L10n.text("在访达中定位「%@」", location.lastPathComponent))
                }
            }
            .frame(width: newW, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 33)
        .background(index.isMultiple(of: 2) ? Color.clear : PrismUI.cardBg)
        .accessibilityElement(children: session.hasResults ? .contain : .ignore)
        .accessibilityLabel(L10n.text("原名 %@，新名 %@", item.originalName, newName)
                            + (conflict.map { L10n.text("，冲突：%@", $0.message) } ?? ""))
    }

    private func reveal(_ location: URL, sourcePath: String) {
        guard let original = selection?.files.first(where: { $0.path == sourcePath }) else { return }
        Task {
            let matches = await Task.detached(priority: .userInitiated) {
                FileIdentity.capture(location)?.sameFile(as: original.identity) == true
            }.value
            guard !isRunning else { return }
            guard matches else {
                locationError = L10n.text("「%@」的位置或身份已变化，请在访达中核对", location.lastPathComponent)
                return
            }
            locationError = nil
            NSWorkspace.shared.activateFileViewerSelecting([location])
        }
    }

    /// 精确计算旧主名与新主名的公共前后缀，对变化部分用青色粗体高亮，扩展名独立灰显
    private func highlightedNewName(for item: BatchRenameItem) -> Text {
        let oldChars = Array(item.originalBase)
        let newChars = Array(item.newBase)

        var prefixLen = 0
        while prefixLen < oldChars.count && prefixLen < newChars.count && oldChars[prefixLen] == newChars[prefixLen] {
            prefixLen += 1
        }
        var suffixLen = 0
        while suffixLen < (oldChars.count - prefixLen) && suffixLen < (newChars.count - prefixLen)
                && oldChars[oldChars.count - 1 - suffixLen] == newChars[newChars.count - 1 - suffixLen] {
            suffixLen += 1
        }

        let unchangedPrefix = String(newChars.prefix(prefixLen))
        let changedMid = String(newChars[prefixLen..<(newChars.count - suffixLen)])
        let unchangedSuffix = suffixLen > 0 ? String(newChars.suffix(suffixLen)) : ""

        var t = Text(unchangedPrefix).foregroundColor(PrismUI.ink)
        if !changedMid.isEmpty {
            t = t + Text(changedMid).foregroundColor(PrismUI.cyan).bold()
        }
        if !unchangedSuffix.isEmpty {
            t = t + Text(unchangedSuffix).foregroundColor(PrismUI.ink)
        }
        if !item.newExt.isEmpty {
            let extColor = item.newExt == item.originalExt ? PrismUI.dim : PrismUI.cyan
            t = t + Text(".\(item.newExt)").foregroundColor(extColor)
        }
        return t
    }

    // MARK: - 冲突与执行失败提示区

    @ViewBuilder
    private var troubleSection: some View {
        if let err = topErrorMessage ?? locationError {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(err)
                Spacer()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(PrismUI.warn)
            .padding(.horizontal, 18)
            .padding(.top, 8)
        } else if let folder = permissionDeniedFolder, session.lastRules == plannedRules {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").foregroundStyle(PrismUI.warn)
                Text(L10n.text("「%@」里没有写入权限，请在访达检查权限或前往系统设置授权。", folder))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismUI.warn)
                Spacer()
                if privacyBlockedPath != nil {
                    Button(L10n.text("打开系统设置")) { SystemSettings.open(.filesAndFolders) }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        } else if session.hasResults && session.plan.hasErrors {
            Text(L10n.text("已有同名文件，重试时会逐组检查"))
                .font(.system(size: 12))
                .foregroundStyle(PrismUI.warn)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 8)
        }
    }

    // MARK: - 底栏（56pt）

    private func bottomBar(_ currentPlan: BatchRenamePlan) -> some View {
        HStack(spacing: 10) {
            if isRunning {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("正在改名（%@/%@）…", completedCount, max(totalCount, currentPlan.changedCount)))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(PrismUI.ink)
                    GeometryReader { geo in
                        let frac = totalCount > 0 ? min(1, max(0.08, Double(completedCount) / Double(totalCount))) : 0.35
                        ZStack(alignment: .leading) {
                            Capsule().fill(PrismUI.line)
                            Capsule()
                                .fill(LinearGradient(colors: [.cyan, .blue, .purple], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * frac)
                        }
                    }
                    .frame(width: 210, height: 5)
                }
            } else if selectionError == nil && plannedRules != effectiveRules {
                Text(L10n.text("正在更新预览…")).foregroundStyle(PrismUI.muted)
            } else if topErrorMessage != nil {
                Text(L10n.text("先解决上方问题"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(PrismUI.warn)
            } else if session.hasResults {
                Text(session.isFinished
                     ? L10n.text("已改名 %@ 项", session.completedDestinations.count)
                     : L10n.text("已完成 %@ 项，%@ 项待处理", session.completedDestinations.count, session.failures.count))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PrismUI.ink)
            } else if currentPlan.changedCount > 0 {
                Text(L10n.text("将改名 %@ 项", currentPlan.changedCount))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PrismUI.ink)
            } else {
                Text(L10n.text("设置上面的规则后，右侧实时显示新名字"))
                    .font(.system(size: 12))
                    .foregroundStyle(PrismUI.muted)
            }

            Spacer()

            Button(session.hasResults ? L10n.text("关闭") : L10n.text("取消")) { onClose() }
                .disabled(isRunning)

            if !session.isFinished && session.resultError == nil {
                Button(submitTitle) { submitRename() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    // MARK: - 快捷键与主程序闭环通信

    private var submitTitle: String {
        if session.lastRules == effectiveRules { return L10n.text("仅重试失败项  ⌘↩") }
        return session.plan.changedCount > 0
            ? L10n.text("改名 %@ 项  ⌘↩", session.plan.changedCount)
            : L10n.text("改名  ⌘↩")
    }

    private func jumpToRule(_ index: Int) {
        guard !rulesDisabled else { return }
        switch index {
        case 1:
            rules.replaceEnabled = true
            focusedField = .find
        case 2:
            rules.affixEnabled = true
            focusedField = .prefix
        case 3:
            rules.numberEnabled = true
            focusedField = .startNumber
        default:
            break
        }
    }

    private func submitRename() {
        guard canSubmit, let selection else { return }
        let req = session.request(files: selection.files, rules: effectiveRules)
        guard let data = try? JSONEncoder().encode(req) else { return }
        activeRequestID = req.requestID
        completedCount = 0
        totalCount = session.plan.changedCount
        locationError = nil
        permissionDeniedFolder = nil
        privacyBlockedPath = nil
        NotificationCenter.default.post(
            name: .srcBatchRenameExecute,
            object: nil,
            userInfo: ["data": data]
        )
    }

    private func handleProgress(_ note: Notification) {
        guard let reqID = activeRequestID,
              let data = note.userInfo?["data"] as? Data,
              let payload = try? JSONDecoder().decode(BatchRenameProgressPayload.self, from: data),
              payload.requestID == reqID else { return }
        completedCount = payload.completed
        totalCount = payload.total
    }

    private func handleFinish(_ note: Notification) {
        guard let reqID = activeRequestID, let plannedRules,
              let data = note.userInfo?["data"] as? Data,
              let payload = try? JSONDecoder().decode(BatchRenameFinishPayload.self, from: data),
              payload.requestID == reqID else { return }
        session.finish(payload, rules: plannedRules,
                       completedPaths: note.userInfo?["completedPaths"] as? [String],
                       destinations: note.userInfo?["completedDestinations"] as? [String: String])
        permissionDeniedFolder = payload.permissionDeniedFolder
        privacyBlockedPath = payload.privacyBlockedPath
        activeRequestID = nil
    }

    private func hasInvalidChars(_ str: String) -> Bool {
        str.contains("/") || str.contains(":")
    }

    private func shortConflictTag(_ conflict: BatchRenameConflict) -> String {
        switch conflict {
        case .invalidCharacters: return L10n.text("非法字符")
        case .emptyName: return L10n.text("空名称")
        case .overlappingSelection: return L10n.text("父子重叠")
        case .duplicateTarget: return L10n.text("重名")
        case .occupiedByUnselected: return L10n.text("已有同名")
        }
    }
}
