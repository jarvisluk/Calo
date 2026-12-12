import Foundation

public enum FilmBrandInspiration: String, Codable, CaseIterable, Sendable {
    case apple = "Apple"
    case ricohGR = "Ricoh GR"
    case fujifilm = "Fujifilm"
    case kodak = "Kodak"
    case customUser = "Custom"
}

public struct FilmPreset: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var inspiration: FilmBrandInspiration
    public var isBuiltIn: Bool
    public var createdAt: Date
    public var updatedAt: Date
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
