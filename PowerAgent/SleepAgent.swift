import Foundation

/// 内嵌在 Penknife 里的用户级登录项。启动、异常退出后的重启和注销由 launchd 管理。
@main @MainActor
enum SleepAgent {
    static func main() {
        let controller = SleepController()
        let signals = [SIGTERM, SIGINT, SIGHUP].map { value in
            signal(value, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: value, queue: .main)
            source.setEventHandler {
                controller.stop()
                exit(EXIT_SUCCESS)
            }
            source.resume()
            return source
        }
        do {
            try controller.start()
            withExtendedLifetime((controller, signals)) { RunLoop.main.run() }
        } catch {
            NSLog("防休眠监听启动失败 %@", error.localizedDescription)
            controller.stop()
            exit(EXIT_FAILURE)
        }
        controller.stop()
    }
}
