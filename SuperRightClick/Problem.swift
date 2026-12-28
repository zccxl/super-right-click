import Foundation

/// 一项没办成的原因，直接写给人看
struct Problem: Error, Equatable {
    /// 不带句号，可以接在「没有移动：」后面
    var reason: String
    /// 被 macOS 的隐私保护挡住了（不是文件夹本身的读写权限）：
    /// 值得交给访达再试一次，还不行就引导授权
    var isPrivacyBlock = false
    /// 原来的东西已经没了，重试没有意义
    var isGone = false
    var isWriteDenied = false
    /// 跨卷移动的副本已经发布，再次粘贴会多出一个副本。
    var isPartialMove = false
    var canRetryTransfer: Bool { !isGone && !isPartialMove }
    /// 隔离操作失败时的实际恢复位置，可能是另一个编号名。
    var recoveryURL: URL?

    static var gone: Problem { Problem(reason: L10n.text("原文件已经不在了"), isGone: true) }
    static var noPermission: Problem { Problem(reason: L10n.text("没有权限"), isWriteDenied: true) }
    static var parentChanged: Problem {
        Problem(reason: L10n.text("原来的文件夹已变化或暂时不可用，请恢复原文件夹后重试"))
    }
    static var cannotDeleteForever: Problem {
        Problem(reason: L10n.text("只支持彻底删除普通文件或符号链接，文件夹和包请移到废纸篓"))
    }

    static func cannotWrite(_ folder: URL) -> Problem {
        Problem(reason: L10n.text("「%@」里没有写入权限", folder.lastPathComponent), isWriteDenied: true)
    }
}

extension Problem {
    /// 把系统错误翻译成原因；认不出的用系统自己的说明
    init(_ error: Error) {
        if let problem = error as? Problem {
            self = problem
            return
        }
        AppLog.write(L10n.text("系统错误"), error: error)
        switch Self.code(of: error) {
        case ENOSPC, EDQUOT: self.init(reason: L10n.text("磁盘空间不够"))
        case EROFS: self.init(reason: L10n.text("这个磁盘是只读的"))
        case EACCES: self = .noPermission
        case EPERM: self.init(reason: L10n.text("macOS 不让超右访问它"), isPrivacyBlock: true)
        case ENOENT: self = .gone
        case EEXIST: self.init(reason: L10n.text("那里已经有同名的文件"))
        case ENAMETOOLONG: self.init(reason: L10n.text("文件名太长"))
        case EFBIG: self.init(reason: L10n.text("文件太大，这个磁盘放不下单个这么大的文件"))
        case EBUSY, ETXTBSY: self.init(reason: L10n.text("文件正在被使用"))
        case EIO: self.init(reason: L10n.text("磁盘读写出错"))
        case ENXIO, ENODEV, ESTALE, ETIMEDOUT: self.init(reason: L10n.text("磁盘已经断开"))
        default: self.init(reason: error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "。.")))
        }
    }

    static func isNameTaken(_ error: Error) -> Bool {
        [EEXIST, ENOTEMPTY].contains(code(of: error)) || (error as? CocoaError)?.code == .fileWriteFileExists
    }

    /// 错误往往包了几层，取最里面的系统错误码；没有就按外层的含义折算
    static func code(of error: Error) -> Int32? {
        var current: NSError? = error as NSError
        while let layer = current {
            if layer.domain == NSPOSIXErrorDomain { return Int32(layer.code) }
            current = layer.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        switch (error as? CocoaError)?.code {
        case .fileNoSuchFile?, .fileReadNoSuchFile?: return ENOENT
        case .fileReadNoPermission?, .fileWriteNoPermission?: return EPERM
        case .fileWriteFileExists?: return EEXIST
        case .fileWriteOutOfSpace?: return ENOSPC
        case .fileWriteVolumeReadOnly?: return EROFS
        case .fileWriteInvalidFileName?: return ENAMETOOLONG
        default: return nil
        }
    }
}
