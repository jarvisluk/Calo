#if os(iOS)
import Foundation
import GRFilmCore

public enum L10n {
    public nonisolated static func tr(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    public nonisolated static func fmt(_ key: String, _ args: CVarArg...) -> String {
        let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        return String(format: format, locale: Locale.autoupdatingCurrent, arguments: args)
    }

    public nonisolated static func presetDisplayName(_ rawName: String) -> String {
        if rawName == "无预设" || rawName == BuiltinPresets.neutral.name {
            return BuiltinPresets.neutral.name
        }
        return rawName
    }
}
#endif
