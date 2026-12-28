import AppKit

/// The app owns the network request and schedule, even while SettingsUI is unloaded.
@MainActor
final class UpdateController: NSObject {
    private let defaults = UserDefaults.standard
    private let installed = UpdatePreferences.installedVersion
    private let lastAttemptKey = "updates.lastAttempt"
    private let skippedKey = "updates.skipped"
    private let cachedKey = "updates.available"
    private var timer: Timer?
    private var request: Task<Void, Never>?
    private var manual = false
    private var available: UpdateRelease?
    private var automatic: Bool { defaults.bool(forKey: UpdatePreferences.automatic) }

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(checkNow(_:)), name: .srcCheckForUpdates, object: nil)
        center.addObserver(self, selector: #selector(preferencesChanged(_:)), name: .srcAutomaticUpdatesChanged, object: nil)
        center.addObserver(self, selector: #selector(statusRequested(_:)), name: .srcRequestUpdateStatus, object: nil)
        if let data = defaults.data(forKey: cachedKey),
           let release = try? JSONDecoder().decode(UpdateRelease.self, from: data),
           (try? release.isNewer(than: installed)) == true,
           release.version != defaults.string(forKey: skippedKey) {
            available = release
        } else {
            defaults.removeObject(forKey: cachedKey)
        }
        publish()
        schedule()
    }

    func stop() {
        timer?.invalidate()
        request?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func statusRequested(_ notification: Notification) { publish() }
    @objc private func preferencesChanged(_ notification: Notification) { schedule() }

    private func publish() {
        StatusBarController.shared.updateStatus(version: available?.version, checking: request != nil)
        var state: [String: Any] = ["checking": request != nil]
        state["version"] = available?.version
        NotificationCenter.default.post(name: .srcUpdateStatusChanged, object: nil, userInfo: state)
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard automatic else {
            if !manual {
                request?.cancel()
                request = nil
                publish()
            }
            return
        }
        guard request == nil else { return }
        let now = Date()
        let last = defaults.object(forKey: lastAttemptKey) as? Date
        let next = UpdateRelease.nextCheck(after: last, now: now)
        if next <= now {
            check()
        } else {
            timer = Timer.scheduledTimer(withTimeInterval: next.timeIntervalSince(now), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedule() }
            }
            timer?.tolerance = 60
        }
    }

    @objc private func checkNow(_ notification: Notification) {
        if let available, request == nil, notification.userInfo?["refresh"] as? Bool != true {
            present(available)
            return
        }
        // A user-initiated check can join an in-flight automatic check.
        guard !manual else { return }
        HUD.shared.show(Notice(kind: .info, title: L10n.text("正在检查更新…"), seconds: 1))
        manual = true
        guard request == nil else { return }
        check()
    }

    private func check() {
        timer?.invalidate()
        defaults.set(Date(), forKey: lastAttemptKey)
        request = Task {
            do {
                let release = try await UpdateRelease.fetch()
                guard !Task.isCancelled else { return }
                let newer = try release.isNewer(than: installed)
                let skipped = defaults.string(forKey: skippedKey) == release.version
                save(newer && !skipped ? release : nil)
                if manual {
                    if newer {
                        present(release)
                    } else {
                        HUD.shared.show(Notice(kind: .success, title: L10n.text("已是最新版本 %@", installed),
                                               isQueryResult: true))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if manual {
                    HUD.shared.show(Notice(kind: .failure, title: L10n.text("未能检查更新"),
                                           detail: L10n.text("请检查网络连接，稍后重试或查看 GitHub 发布页。"),
                                           isQueryResult: true))
                }
            }
            request = nil
            manual = false
            publish()
            schedule()
        }
        publish()
    }

    private func save(_ release: UpdateRelease?) {
        available = release
        if let release, let data = try? JSONEncoder().encode(release) {
            defaults.set(data, forKey: cachedKey)
        } else {
            defaults.removeObject(forKey: cachedKey)
        }
    }

    private func present(_ release: UpdateRelease) {
        // Enter the modal loop outside the main dispatch queue, as in Dialogs.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.showRelease(release) }
        }
    }

    private func showRelease(_ release: UpdateRelease) {
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = L10n.text("发现新版本 %@", release.version)
        alert.informativeText = L10n.text("当前版本 %@。在 GitHub 下载并手动安装新版。", installed)
        if let body = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 175))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let notes = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
            notes.isEditable = false
            notes.isRichText = false
            notes.font = .systemFont(ofSize: 13)
            notes.textContainerInset = NSSize(width: 8, height: 8)
            notes.autoresizingMask = [.width]
            notes.textContainer?.widthTracksTextView = true
            notes.string = body
            scroll.documentView = notes
            alert.accessoryView = scroll
            // NSAlert lays out the accessory when the modal loop starts.
            RunLoop.main.perform(inModes: [.modalPanel]) {
                notes.setSelectedRange(NSRange(location: 0, length: 0))
                notes.scrollToBeginningOfDocument(nil)
            }
        }
        alert.addButton(withTitle: L10n.text("前往下载"))
        alert.addButton(withTitle: L10n.text("稍后提醒")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.text("跳过此版本"))
        alert.addButton(withTitle: L10n.text("重新检查"))
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if !NSWorkspace.shared.open(release.page) {
                HUD.shared.show(Notice(kind: .failure, title: L10n.text("没能打开"), detail: release.page.absoluteString))
            } else {
                save(nil)
                publish()
            }
            return
        case .alertThirdButtonReturn:
            defaults.set(release.version, forKey: skippedKey)
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3):
            checkNow(Notification(name: .srcCheckForUpdates, userInfo: ["refresh": true]))
            return
        default:
            defaults.removeObject(forKey: skippedKey)
            defaults.set(Date(), forKey: lastAttemptKey)
            schedule()
        }
        save(nil)
        publish()
        if let previous, previous != .current { previous.activate(from: .current) }
    }
}
