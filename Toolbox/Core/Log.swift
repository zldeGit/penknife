import Foundation
import os

/// 简单的运行日志。从终端直接启动应用时能在终端里看到，也会进系统的"控制台"应用。
/// 内容会原样留在系统日志里，所以不要把用户选中、复制的文字和密钥写进来。
enum Log {
    private static let logger = Logger(subsystem: "com.local.toolbox", category: "Penknife")

    static func info(_ message: String) {
        // 不标 public 的话，系统日志里只剩 <private>，出了问题查不了。
        logger.notice("[Penknife] \(message, privacy: .public)")
        FileHandle.standardError.write(Data("[Penknife] \(message)\n".utf8))
    }
}
