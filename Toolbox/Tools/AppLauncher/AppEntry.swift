import AppKit

/// 不是应用形式的系统功能。它们没有可以直接打开的入口，只能由 Penknife 替你按键来呼出。
/// 以后要加别的系统功能：在这里加一项，再在 AppLauncherStore 里写它要按哪些键。
enum SystemFunction: String, Codable, CaseIterable, Sendable {
    /// 系统搜索框"聚焦"里的剪贴板历史。
    case clipboardHistory

    var name: String {
        switch self {
        // Penknife 现在有自己的"剪贴板历史"工具，这里的名字写明是系统那一份，免得混淆。
        case .clipboardHistory: String(localized: "系统的粘贴板历史（聚焦）")
        }
    }

    var symbolName: String {
        switch self {
        case .clipboardHistory: "list.clipboard"
        }
    }
}

/// 列表里的一项（一个应用，或一个系统功能），以及给它设的快捷键（没设时为 nil）。
struct AppEntry: Codable, Identifiable, Hashable, Sendable {
    /// 显示用的名称。
    var name: String
    /// 应用的唯一标识（例如 com.apple.calculator）。
    var bundleIdentifier: String?
    /// 应用所在的路径。系统功能没有路径，为空。
    var path: String
    var combo: ShortcutBindings?
    /// 不为 nil 时，这一项是系统功能而不是应用。
    var systemFunction: SystemFunction?

    /// 用来区分各项：系统功能用它的名字，应用优先用唯一标识，没有标识的用路径。
    var id: String {
        if let systemFunction {
            return "system-function." + systemFunction.rawValue
        }
        return bundleIdentifier ?? path
    }

    init(systemFunction: SystemFunction) {
        self.name = systemFunction.name
        self.path = ""
        self.systemFunction = systemFunction
    }

    init(appURL: URL) {
        var name = FileManager.default.displayName(atPath: appURL.path)
        if name.hasSuffix(".app") {
            name.removeLast(4)
        }
        self.name = name
        self.bundleIdentifier = Bundle(url: appURL)?.bundleIdentifier
        self.path = appURL.path
    }

    /// 应用现在所在的位置：原路径还在就用原路径，被挪走了就按唯一标识去找。
    var resolvedURL: URL {
        if !FileManager.default.fileExists(atPath: path),
           let bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return url
        }
        return URL(fileURLWithPath: path)
    }
}

extension [AppEntry] {
    /// 按关键字搜索。中文名和英文文件名都能搜到，例如"计算器"和"Calculator"。
    /// 名称和关键字完全一样的排最前，其次是以关键字开头的，其余保持原来的顺序。
    func matching(_ keyword: String) -> [AppEntry] {
        let keyword = keyword.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return self }

        var exact: [AppEntry] = []
        var prefixed: [AppEntry] = []
        var others: [AppEntry] = []
        for entry in self {
            // 文件名要去掉 .app 后缀再比：每个应用的文件名都以 .app 结尾，不去掉的话搜"App"会搜出全部应用。
            let fileName = URL(fileURLWithPath: entry.path).deletingPathExtension().lastPathComponent
            let names = entry.path.isEmpty ? [entry.name] : [entry.name, fileName]
            if names.contains(where: { $0.localizedCaseInsensitiveCompare(keyword) == .orderedSame }) {
                exact.append(entry)
            } else if names.contains(where: { $0.lowercased().hasPrefix(keyword.lowercased()) }) {
                prefixed.append(entry)
            } else if names.contains(where: { $0.localizedCaseInsensitiveContains(keyword) }) {
                others.append(entry)
            }
        }
        return exact + prefixed + others
    }
}

/// 找出本机已安装的应用。
enum InstalledApps {
    /// 扫描"应用程序"文件夹（系统的、所有用户共用的、当前用户自己的），外加访达。
    /// 系统自带的功能只要是应用形式的（App、调度中心、截屏、系统设置等）都在系统的文件夹里，会一并列出。
    /// 文件夹里再套文件夹的（例如"实用工具"）往下找两层。
    static func scan() -> [AppEntry] {
        let fileManager = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            // 系统自带的一些小工具（钥匙串访问、归档实用工具、关于本机等）放在这里。
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ]

        var found: [AppEntry] = []
        var seen: Set<String> = []

        func add(_ url: URL) {
            let entry = AppEntry(appURL: url)
            if seen.insert(entry.id).inserted {
                found.append(entry)
            }
        }

        func visit(_ directory: URL, depth: Int) {
            let items = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for item in items {
                if item.pathExtension == "app" {
                    add(item)
                } else if depth < 2,
                          (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    visit(item, depth: depth + 1)
                }
            }
        }

        for root in roots {
            visit(root, depth: 0)
        }
        // 访达不在"应用程序"文件夹里，单独加上。
        add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))

        return found
    }
}
