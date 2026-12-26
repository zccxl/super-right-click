import Darwin
import Foundation
import Security

/// 只听自家访达扩展的话。
///
/// 本机任何程序都能连上那个端口，而超右能移动、删除文件，还可能有完整磁盘访问权限，
/// 所以每个连接都先查明是哪个进程连过来的，再核对它的签名。
enum PeerCheck {
    /// 同一个进程号可能先后属于不同的程序，要连启动时间一起认
    private struct Identity: Hashable {
        let pid: pid_t
        let startedAt: UInt64

        init?(_ pid: pid_t) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            self.pid = pid
            startedAt = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }
    }

    private static let lock = NSLock()
    /// 访达一个，其他 App 的「打开 / 存储」面板可能还各有一个
    private static var verified: Set<Identity> = []
    private static var rejections = 0

    static func isOurExtension(_ peer: LocalChannel.Peer) -> Bool {
        // 几乎所有请求都来自已经核对过的那个扩展进程，先看它（不到 0.1 毫秒）
        lock.lock()
        let known = verified
        lock.unlock()
        if known.contains(where: { Identity($0.pid) == $0 && ownsConnection($0.pid, peer) }) { return true }

        for pid in extensionProcesses() where ownsConnection(pid, peer) {
            guard let identity = Identity(pid), signatureStatus(pid) == errSecSuccess else { break }
            lock.lock()
            verified = verified.filter { Identity($0.pid) == $0 }.union([identity])
            lock.unlock()
            AppLog.write(L10n.text("访达扩展已连接（进程 %@）", pid))
            return true
        }

        lock.lock()
        rejections += 1
        let count = rejections
        lock.unlock()
        // 有程序不停来连时，不让日志被刷屏
        if count <= 20 { AppLog.write(L10n.text("拒绝了一个不是来自超右访达扩展的连接")) }
        return false
    }

    /// 换新版之后，访达里还跑着旧扩展：它的文件已经被替换，签名对不上，请求一律会被拒绝。
    /// 让它退出，访达随后会启动新的
    static func retireStaleExtension() {
        for pid in extensionProcesses() where signatureStatus(pid) == errSecCSStaticCodeChanged {
            AppLog.write(L10n.text("旧版访达扩展已退出（进程 %@），访达会启动新版", pid))
            kill(pid, SIGTERM)
        }
    }

    // MARK: - 签名

    /// 和主程序同一张证书签出来的访达扩展。照着自己的签名要求改一下标识符，换证书也不用改代码
    private static let requirement: SecRequirement? = {
        var me: SecCode?
        var onDisk: SecStaticCode?
        var mine: SecRequirement?
        var text: CFString?
        var theirs: SecRequirement?
        let id = Bundle.main.bundleIdentifier ?? ""
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopyDesignatedRequirement(onDisk, [], &mine) == errSecSuccess, let mine,
              SecRequirementCopyString(mine, [], &text) == errSecSuccess, let text = text as String?,
              text.contains("identifier \"\(id)\"") else {
            AppLog.write(L10n.text("读不到自己的签名，访达扩展的请求都会被拒绝"))
            return nil
        }
        let wanted = text.replacingOccurrences(of: "identifier \"\(id)\"",
                                               with: "identifier \"\(id).FinderExtension\"")
        SecRequirementCreateWithString(wanted as CFString, [], &theirs)
        return theirs
    }()

    /// 启动时先算好，第一次右键就不用等
    static func prepare() {
        _ = requirement
    }

    private static func signatureStatus(_ pid: pid_t) -> OSStatus {
        guard let requirement else { return errSecCSReqFailed }
        var code: SecCode?
        let found = SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code)
        guard found == errSecSuccess, let code else { return found }
        return SecCodeCheckValidity(code, [], requirement)
    }

    // MARK: - 进程与连接

    private static func extensionProcesses() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 16_384)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        guard count > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(count).filter { pid in
            proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
                && String(cString: buffer).hasSuffix("/FinderExtension.appex/Contents/MacOS/FinderExtension")
        }
    }

    /// 这个连接的另一头是不是握在 pid 手里
    private static func ownsConnection(_ pid: pid_t, _ peer: LocalChannel.Peer) -> Bool {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        guard filled > 0 else { return false }

        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        for descriptor in descriptors.prefix(Int(filled) / stride)
        where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let ends = info.psi.soi_proto.pri_tcp.tcpsi_ini
            let local = UInt16(bigEndian: UInt16(truncatingIfNeeded: ends.insi_lport))
            let remote = UInt16(bigEndian: UInt16(truncatingIfNeeded: ends.insi_fport))
            if local == peer.clientPort && remote == peer.serverPort { return true }
        }
        return false
    }
}
