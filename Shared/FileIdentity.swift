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

    static func capture(_ url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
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

    /// 同一个文件且大小、修改时间都没变（用于判断产物是否被二次修改）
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
        path = url.path
        identity = snapshot
    }
}
