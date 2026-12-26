import Foundation

/// 主程序与沙盒扩展之间的本地通道（127.0.0.1，一次连接一问一答，每条消息一行 JSON）。
///
/// 背景：macOS 27 强制访达扩展沙盒化后，扩展能发分布式通知但收不到，
/// 主程序也写不进扩展的容器（TCC），App Group 又需要正式签名。所以走本地 TCP：
/// - 主程序（未沙盒）在端口段内监听第一个可用端口；
/// - 扩展（需 com.apple.security.network.client）挨个端口去找。
enum LocalChannel {
    static let portRange: ClosedRange<UInt16> = 48623...48640
    /// 一次选中几万个文件时，光路径加起来就有几 MB
    private static let maxMessageBytes = 64 << 20

    // MARK: - 服务端（主程序）

    /// 连接的两端，用来查明对方是哪个进程
    struct Peer {
        let clientPort: UInt16
        let serverPort: UInt16
    }

    /// 开始监听，返回所用端口。accepts 在读取内容之前就决定理不理这个连接
    static func startServer(accepts: @escaping (Peer) -> Bool,
                            handler: @escaping (Data) -> Data?) -> UInt16? {
        // 对方已经断开时再往里写，默认会让整个主程序直接退出。
        // 只给连接设 SO_NOSIGPIPE 不够：连接要是已经断了，这个选项本身就设不上
        signal(SIGPIPE, SIG_IGN)
        for port in portRange {
            guard let fd = listen(on: port) else { continue }
            let thread = Thread { acceptLoop(fd: fd, port: port, accepts: accepts, handler: handler) }
            thread.name = "超右本地通道"
            // 用户正等着右键菜单弹出来，不能排在后台任务后面
            thread.qualityOfService = .userInteractive
            thread.start()
            return port
        }
        return nil
    }

    private static func listen(on port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = loopback(port)
        let bound = withSockaddr(&address) { Darwin.bind(fd, $0, $1) }
        guard bound == 0, Darwin.listen(fd, 64) == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func acceptLoop(fd: Int32, port: UInt16, accepts: @escaping (Peer) -> Bool,
                                   handler: @escaping (Data) -> Data?) {
        // 每个连接各用各的线程：谁连上来不说话，都不耽误别人
        let clients = DispatchQueue(label: "com.zxl.superrightclick.clients",
                                    qos: .userInteractive, attributes: .concurrent)
        while true {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(fd, $0, &length) }
            }
            guard client >= 0 else {
                // 对方刚好断开、句柄暂时用完，都只是一时的，监听要一直开着
                if errno != EINTR && errno != ECONNABORTED { usleep(50_000) }
                continue
            }
            let peer = Peer(clientPort: UInt16(bigEndian: address.sin_port), serverPort: port)
            clients.async {
                defer { Darwin.close(client) }
                configure(client)
                setTimeout(client, milliseconds: 2000)
                guard accepts(peer), let request = readLine(client), let response = handler(request) else { return }
                _ = sendLine(client, response)
            }
        }
    }

    // MARK: - 客户端（扩展）

    /// 发一条消息并等回复。先试上次通的端口，再挨个找；总共最多等 timeoutMs。
    /// - Parameter knownPort: 上次通的端口；这次没通会清空
    static func request(_ payload: Data, knownPort: inout UInt16?, timeoutMs: Int,
                        isValid: (Data) -> Bool) -> Data? {
        let deadline = DispatchTime.now() + .milliseconds(timeoutMs)
        // 单个端口最多用掉一多半时间，端口被别的程序占着不说话时还来得及试下一个
        let perPort = DispatchTimeInterval.milliseconds(timeoutMs * 6 / 10)
        for port in [knownPort].compactMap({ $0 }) + portRange.filter({ $0 != knownPort }) {
            guard DispatchTime.now() < deadline else { break }
            let limit = min(deadline, DispatchTime.now() + perPort)
            if let reply = exchange(payload, port: port, deadline: limit), isValid(reply) {
                knownPort = port
                return reply
            }
        }
        knownPort = nil
        return nil
    }

    private static func exchange(_ payload: Data, port: UInt16, deadline: DispatchTime) -> Data? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        configure(fd)
        guard connect(fd, to: port, deadline: deadline) else { return nil }
        setTimeout(fd, milliseconds: millisecondsLeft(until: deadline))
        guard sendLine(fd, payload) else { return nil }
        return readLine(fd)
    }

    /// 非阻塞连接 + 限时等待，免得找端口时卡住右键菜单
    private static func connect(_ fd: Int32, to port: UInt16, deadline: DispatchTime) -> Bool {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, flags) }
        var address = loopback(port)
        if withSockaddr(&address, { Darwin.connect(fd, $0, $1) }) == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, Int32(millisecondsLeft(until: deadline))) > 0 else { return false }
        var failure: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length)
        return failure == 0
    }

    // MARK: - 收发

    private static func sendLine(_ fd: Int32, _ message: Data) -> Bool {
        var line = message
        line.append(0x0A)
        return line.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                sent += n
            }
            return true
        }
    }

    private static func readLine(_ fd: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count < maxMessageBytes {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            if let end = buffer[..<n].firstIndex(of: 0x0A) {
                data.append(contentsOf: buffer[..<end])
                return data
            }
            data.append(contentsOf: buffer[..<n])
        }
        return nil
    }

    // MARK: - 套接字小工具

    private static func configure(_ fd: Int32) {
        var yes: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &yes, size)
        // 扩展这一侧：对方先断开时，往里写不能让访达扩展整个退出
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, size)
    }

    private static func setTimeout(_ fd: Int32, milliseconds: Int) {
        var time = timeval(tv_sec: milliseconds / 1000, tv_usec: Int32(milliseconds % 1000) * 1000)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, size)
    }

    /// 至少 1 毫秒：0 在 setsockopt 里表示永远等下去
    private static func millisecondsLeft(until deadline: DispatchTime) -> Int {
        let now = DispatchTime.now().uptimeNanoseconds
        let end = deadline.uptimeNanoseconds
        return end > now ? max(1, Int((end - now) / 1_000_000)) : 1
    }

    private static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        // INADDR_LOOPBACK 是主机序值，s_addr 需要网络序（小端机必须字节交换）
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        return address
    }

    private static func withSockaddr(_ address: inout sockaddr_in,
                                     _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
