#if os(iOS)
import Foundation
import GRFilmCore

/// App 主工程原生本地化辅助工具（线程安全、Swift 6 兼容）
public enum L10n {
    public nonisolated static func tr(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    public nonisolated static func fmt(_ key: String, _ args: CVarArg...) -> String {
        let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        return String(format: format, locale: Locale.autoupdatingCurrent, arguments: args)
    }

    /// 兼容早期版本落盘清单中的历史名称“无预设”，统一映射为当前语言下的「原色 / Original」名称
    public nonisolated static func presetDisplayName(_ rawName: String) -> String {
        if rawName == "无预设" || rawName == BuiltinPresets.neutral.name {
            return BuiltinPresets.neutral.name
        }
        return rawName
    }
}
#endif
