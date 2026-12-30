import Foundation

/// 简单的运行日志。从终端直接启动应用时能在终端里看到，也会进系统的"控制台"应用。
enum Log {
    static func info(_ message: String) {
        NSLog("[Penknife] %@", message)
    }
}
