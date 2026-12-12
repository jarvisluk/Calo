import Foundation

internal enum CoreL10n {
    nonisolated static func tr(_ key: String) -> String {
        Bundle.module.localizedString(forKey: key, value: nil, table: nil)
    }

    nonisolated static func fmt(_ key: String, _ args: CVarArg...) -> String {
        let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        return String(format: format, locale: Locale.autoupdatingCurrent, arguments: args)
    }
}
