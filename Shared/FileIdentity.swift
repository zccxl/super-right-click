import Darwin
import Foundation

/// 文件身份快照：撤销与批量改名执行前用它确认「还是同一个文件」。
/// 用 lstat 记录符号链接本身，不跟随到目标；mtime 精确到纳秒，便于识别二次修改。
struct FileIdentity: Codable, Equatable {
    let volume: dev_t
    let inode: ino_t
    let size: Int64
    let mtimeSec: Int64
    let mtimeNsec: Int64
    let birthSec: Int64
    let birthNsec: Int64
    let type: mode_t

    var isDirectory: Bool { type == S_IFDIR }
    var canDeleteForever: Bool { type == S_IFREG || type == S_IFLNK }

    static func capture(_ url: URL) -> FileIdentity? {
        try? read(url)
    }

    /// 改动文件或决定能否重试时保留原始错误，不把无权限和磁盘离线当成文件消失。
    static func read(_ url: URL) throws -> FileIdentity {
        try version(of: url).identity
    }

    /// ctime 仅用于本机核验，不增加大选区 IPC 消息和持久剪切记录的开销。
    struct Version {
        let identity: FileIdentity
        let changed: timespec

        func unchangedContent(comparedTo other: Version, afterRename: Bool = false) -> Bool {
            guard identity.unchangedContent(comparedTo: other.identity) else { return false }
            // 改名会刷新根项 ctime。目录允许解压后恢复权限，子项另有完整清单。
            return afterRename || identity.isDirectory ||
                (changed.tv_sec == other.changed.tv_sec && changed.tv_nsec == other.changed.tv_nsec)
        }
    }

    static func version(of url: URL, requireRemovable: Bool = false) throws -> Version {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if requireRemovable, info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0 {
            throw POSIXError(.EACCES)
        }
        return Version(identity: fromStat(info), changed: info.st_ctimespec)
    }

    static func read(descriptor: Int32) throws -> FileIdentity {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return fromStat(info)
    }

    private static func fromStat(_ info: stat) -> FileIdentity {
        return FileIdentity(
            volume: info.st_dev,
            inode: info.st_ino,
            size: Int64(info.st_size),
            mtimeSec: Int64(info.st_mtimespec.tv_sec),
            mtimeNsec: Int64(info.st_mtimespec.tv_nsec),
            birthSec: Int64(info.st_birthtimespec.tv_sec),
            birthNsec: Int64(info.st_birthtimespec.tv_nsec),
            type: info.st_mode & S_IFMT
        )
    }

    /// 同一个磁盘上的同一个 inode（改名、移动、编辑内容后仍然成立）
    func sameFile(as other: FileIdentity) -> Bool {
        volume == other.volume && inode == other.inode && type == other.type
            && birthSec == other.birthSec && birthNsec == other.birthNsec
    }

    func unchangedContent(comparedTo other: FileIdentity) -> Bool {
        sameFile(as: other) && size == other.size
            && mtimeSec == other.mtimeSec && mtimeNsec == other.mtimeNsec
    }
}

/// 路径仅用于定位，执行时还要核对选取时的文件身份。
struct FileSelection: Codable, Equatable {
    let path: String
    let identity: FileIdentity

    init?(_ url: URL) {
        guard let snapshot = FileIdentity.capture(url) else { return nil }
        self.init(url, identity: snapshot)
    }

    init(_ url: URL, identity: FileIdentity) {
        path = url.path
        self.identity = identity
    }
}
