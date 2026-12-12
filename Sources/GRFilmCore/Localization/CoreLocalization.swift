import Foundation

/// SwiftPM 资源包本地化辅助工具（线程安全、Swift 6 兼容）
internal enum CoreL10n {
    nonisolated static func tr(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: nil, table: nil)
    }

    nonisolated static func fmt(_ key: String, _ args: CVarArg...) -> String {
        let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        return String(format: format, locale: Locale.autoupdatingCurrent, arguments: args)
    }
}
