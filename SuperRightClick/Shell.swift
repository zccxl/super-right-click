import Foundation

/// 运行系统自带的命令行工具，等它结束
enum Shell {
    struct Result {
        let code: Int32
        /// 标准输出和报错混在一起，只留开头一段
        let output: String
        var succeeded: Bool { code == 0 }
    }

    static func run(_ tool: String, _ arguments: [String], in folder: URL? = nil,
                    environment: [String: String]? = nil) -> Result {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if let folder { process.currentDirectoryURL = folder }
        if let environment { process.environment = environment }
        // 不接键盘：工具要是想问什么，直接当作没有回答，而不是一直等下去
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            AppLog.write(L10n.text("没能运行 %@", (tool as NSString).lastPathComponent), error: error)
            return Result(code: -1, output: error.localizedDescription)
        }
        var kept = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            if kept.count < 16 * 1024 { kept.append(chunk) }
        }
        process.waitUntilExit()
        let output = String(decoding: kept.prefix(16 * 1024), as: UTF8.self)
        if process.terminationStatus != 0 {
            AppLog.write(L10n.text("%@ 返回 %@", (tool as NSString).lastPathComponent, process.terminationStatus))
        }
        return Result(code: process.terminationStatus, output: output)
    }
}
