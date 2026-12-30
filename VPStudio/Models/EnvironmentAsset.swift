import Foundation
import GRDB

enum EnvironmentAssetSourceType: String, Codable, Sendable, CaseIterable {
    case bundled
    case imported
}

enum EnvironmentRenamePolicy {
    static let maximumNameLength = 80

    static func normalizedName(_ raw: String) -> String? {
        guard raw.utf8.count <= 512,
              !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !raw.contains("/"), !raw.contains("\\"), !raw.contains(":") else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.count <= maximumNameLength ? name : nil
    }

    enum Failure: LocalizedError, Equatable {
        case invalidName, changedRoom

        var errorDescription: String? {
            switch self {
            case .invalidName: "Enter a room name with up to 80 characters, without path separators."
            case .changedRoom: "This room was removed or renamed. Close this editor and check the current list."
            }
        }
    }
}

struct EnvironmentAsset: Codable, Sendable, Identifiable, Equatable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "environment_assets"

    var id: String
    var name: String
    var sourceType: EnvironmentAssetSourceType
    var assetPath: String
    var thumbnailPath: String?
    var licenseName: String?
    var sourceAttributionURL: String?
    var previewImagePath: String?
    var hdriYawOffset: Float?
    /// Stable, policy-assigned tag (e.g. genre/mood key) used to auto-resolve an
    /// installed environment for a given title. Nullable + additive (migration v17).
    var environmentTag: String?
    var createdAt: Date
    var isActive: Bool

    enum Columns: String, ColumnExpression {
        case id, name, sourceType, assetPath, thumbnailPath
        case licenseName, sourceAttributionURL, previewImagePath
        case hdriYawOffset, environmentTag, createdAt, isActive
    }

    func encode(to container: inout PersistenceContainer) {
        container[Columns.id] = id
        container[Columns.name] = name
        container[Columns.sourceType] = sourceType.rawValue
        container[Columns.assetPath] = assetPath
        container[Columns.thumbnailPath] = thumbnailPath
        container[Columns.licenseName] = licenseName
        container[Columns.sourceAttributionURL] = sourceAttributionURL
        container[Columns.previewImagePath] = previewImagePath
        container[Columns.hdriYawOffset] = hdriYawOffset.map { Double($0) }
        container[Columns.environmentTag] = environmentTag
        container[Columns.createdAt] = createdAt
        container[Columns.isActive] = isActive
    }

    init(row: Row) {
        id = row[Columns.id]
        name = row[Columns.name]
        sourceType = EnvironmentAssetSourceType(rawValue: row[Columns.sourceType]) ?? .bundled
        assetPath = row[Columns.assetPath]
        thumbnailPath = row[Columns.thumbnailPath]
        licenseName = row[Columns.licenseName]
        sourceAttributionURL = row[Columns.sourceAttributionURL]
        previewImagePath = row[Columns.previewImagePath]
        hdriYawOffset = (row[Columns.hdriYawOffset] as Double?).map { Float($0) }
        environmentTag = row[Columns.environmentTag]
        createdAt = row[Columns.createdAt]
        isActive = row[Columns.isActive]
    }

    init(
        id: String,
        name: String,
        sourceType: EnvironmentAssetSourceType,
        assetPath: String,
        thumbnailPath: String? = nil,
        licenseName: String? = nil,
        sourceAttributionURL: String? = nil,
        previewImagePath: String? = nil,
        hdriYawOffset: Float? = nil,
        environmentTag: String? = nil,
        createdAt: Date = Date(),
        isActive: Bool = false
    ) {
        self.id = id
        self.name = name
        self.sourceType = sourceType
        self.assetPath = assetPath
        self.thumbnailPath = thumbnailPath
        self.licenseName = licenseName
        self.sourceAttributionURL = sourceAttributionURL
        self.previewImagePath = previewImagePath
        self.hdriYawOffset = hdriYawOffset
        self.environmentTag = environmentTag
        self.createdAt = createdAt
        self.isActive = isActive
    }
}
