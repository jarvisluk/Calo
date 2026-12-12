import Foundation

/// 胶片色彩流派分类
public enum FilmBrandInspiration: String, Codable, CaseIterable, Sendable {
    case ricohGR = "Ricoh GR"
    case fujifilm = "Fujifilm"
    case kodak = "Kodak"
    case customUser = "Custom"
}

/// 可持久化的相机直出预设（既可为内置胶片基准，也可由用户拍完一张照片微调后一键保存）
public struct FilmPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var inspiration: FilmBrandInspiration
    public var isBuiltIn: Bool
    public var createdAt: Date
    public var updatedAt: Date
    /// 拍照调色时的参考照片文件名（可选，便于回顾该预设由哪张实拍图调出）
    public var referencePhotoFilename: String?
    public var recipe: FilmRecipe

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String = "",
        inspiration: FilmBrandInspiration = .customUser,
        isBuiltIn: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        referencePhotoFilename: String? = nil,
        recipe: FilmRecipe
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.inspiration = inspiration
        self.isBuiltIn = isBuiltIn
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.referencePhotoFilename = referencePhotoFilename
        self.recipe = recipe
    }
}
