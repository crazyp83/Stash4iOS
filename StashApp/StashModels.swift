import Foundation

struct NamedRef: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var title: String?
    var imagePath: String?

    var display: String {
        let value = (name ?? title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Untitled" : value
    }
}

struct ScenePaths: Decodable, Hashable {
    var screenshot: String?
    var preview: String?
    var stream: String?
    var sprite: String?
    var vtt: String?
}

struct SceneFile: Decodable, Identifiable, Hashable {
    let id: String
    var path: String?
    var basename: String?
    var duration: Double?
    var width: Int?
    var height: Int?
    var videoCodec: String?
    var audioCodec: String?
    var format: String?

    var resolution: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width)×\(height)"
    }
}

struct StashMarker: Decodable, Identifiable, Hashable {
    let id: String
    var title: String?
    var seconds: Double?
    var endSeconds: Double?
    var primaryTag: NamedRef?
    var tags: [NamedRef]?
    var scene: NamedRef?
    var screenshot: String?
    var preview: String?
    var stream: String?
}

struct StreamEndpoint: Decodable, Hashable, Identifiable {
    var id: String { url }
    let url: String
    var mimeType: String?
    var label: String?
}

struct StashScene: Decodable, Identifiable, Hashable {
    let id: String
    var title: String?
    var code: String?
    var details: String?
    var date: String?
    var rating100: Int?
    var organized: Bool?
    var oCounter: Int?
    var resumeTime: Double?
    var playCount: Int?
    var playDuration: Double?
    var paths: ScenePaths?
    var studio: NamedRef?
    var tags: [NamedRef]?
    var performers: [NamedRef]?
    var groups: [SceneGroupRef]?
    var files: [SceneFile]?
    var sceneMarkers: [StashMarker]?

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Untitled scene" : trimmed
    }

    var subtitle: String {
        var parts: [String] = []
        if let name = studio?.name, !name.isEmpty { parts.append(name) }
        if let date, !date.isEmpty { parts.append(date) }
        if let duration = files?.compactMap(\.duration).first {
            parts.append(StashFormat.clock(duration))
        }
        if let rating100 { parts.append(StashFormat.stars(rating100)) }
        return parts.joined(separator: " · ")
    }
}

struct SceneGroupRef: Decodable, Hashable, Identifiable {
    var id: String { group.id }
    let group: NamedRef
    var sceneIndex: Int?
}

struct StashPerformer: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var disambiguation: String?
    var gender: String?
    var birthdate: String?
    var ethnicity: String?
    var country: String?
    var eyeColor: String?
    var hairColor: String?
    var heightCm: Int?
    var details: String?
    var favorite: Bool?
    var rating100: Int?
    var imagePath: String?
    var sceneCount: Int?
    var aliasList: [String]?
    var urls: [String]?
    var tags: [NamedRef]?

    var displayTitle: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed performer" : trimmed
    }

    var subtitle: String {
        var parts: [String] = []
        if let disambiguation, !disambiguation.isEmpty { parts.append(disambiguation) }
        if let country, !country.isEmpty { parts.append(country) }
        if let sceneCount { parts.append("\(sceneCount) scenes") }
        return parts.joined(separator: " · ")
    }
}

struct StashStudio: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var details: String?
    var rating100: Int?
    var favorite: Bool?
    var organized: Bool?
    var imagePath: String?
    var sceneCount: Int?
    var aliases: [String]?
    var urls: [String]?
    var parentStudio: NamedRef?

    var displayTitle: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed studio" : trimmed
    }
}

struct StashTag: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var sortName: String?
    var description: String?
    var favorite: Bool?
    var imagePath: String?
    var sceneCount: Int?
    var aliases: [String]?
    var parents: [NamedRef]?

    var displayTitle: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed tag" : trimmed
    }
}

struct StashGroup: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var synopsis: String?
    var date: String?
    var director: String?
    var duration: Int?
    var rating100: Int?
    var frontImagePath: String?
    var sceneCount: Int?
    var studio: NamedRef?
    var aliases: String?

    var displayTitle: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed group" : trimmed
    }
}

struct StashGallery: Decodable, Identifiable, Hashable {
    let id: String
    var title: String?
    var code: String?
    var details: String?
    var date: String?
    var photographer: String?
    var rating100: Int?
    var organized: Bool?
    var imageCount: Int?
    var paths: GalleryPaths?
    var studio: NamedRef?
    var tags: [NamedRef]?
    var performers: [NamedRef]?

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Untitled gallery" : trimmed
    }
}

struct GalleryPaths: Decodable, Hashable {
    var cover: String?
    var preview: String?
}

struct StashImage: Decodable, Identifiable, Hashable {
    let id: String
    var title: String?
    var code: String?
    var details: String?
    var date: String?
    var photographer: String?
    var rating100: Int?
    var organized: Bool?
    var oCounter: Int?
    var paths: ImagePaths?
    var studio: NamedRef?
    var tags: [NamedRef]?
    var performers: [NamedRef]?

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Untitled image" : trimmed
    }
}

struct ImagePaths: Decodable, Hashable {
    var thumbnail: String?
    var preview: String?
    var image: String?
}

struct StashJob: Decodable, Identifiable, Equatable {
    let id: String
    var status: String
    var description: String
    var progress: Double?
    var error: String?
    var subTasks: [String]?
}

struct StashLogLine: Identifiable, Equatable {
    let id: String
    let time: String
    let level: String
    let message: String
}

struct SavedFilterItem: Identifiable {
    let id: String
    let name: String
    let sort: String?
    let direction: String?
    let query: String?
    let objectFilter: [String: Any]
}

struct StashPluginTaskInfo: Decodable, Hashable {
    var name: String?
    var description: String?
}

struct PluginSettingDef: Decodable, Hashable, Identifiable {
    var id: String { name }
    var name: String
    var displayName: String?
    var description: String?
    var type: String?
}

struct StashPlugin: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
    var description: String?
    var version: String?
    var enabled: Bool?
    var tasks: [StashPluginTaskInfo]?
    var settings: [PluginSettingDef]?
}

struct StashPluginTask: Decodable, Identifiable, Hashable {
    var id: String { (plugin?.id ?? "") + ":" + (name ?? "") }
    var name: String?
    var description: String?
    var plugin: NamedRef?
}

struct StashScraper: Decodable, Identifiable, Hashable {
    let id: String
    var name: String?
}

struct StashBoxRef: Decodable, Identifiable, Hashable {
    var id: String { endpoint ?? name ?? "stash-box" }
    var name: String?
    var endpoint: String?
}

struct LibraryPath: Decodable, Identifiable, Hashable {
    var id: String { path ?? "" }
    var path: String?
    var excludeVideo: Bool?
    var excludeImage: Bool?
}

struct ServerConfig: Decodable {
    var general: General
    var interface: InterfaceSettings

    struct General: Decodable {
        var stashes: [LibraryPath]?
        var excludes: [String]?
        var imageExcludes: [String]?
        var databasePath: String?
        var generatedPath: String?
        var cachePath: String?
        var blobsPath: String?
        var metadataPath: String?
        var scrapersPath: String?
        var pluginsPath: String?
        var parallelTasks: Int?
        var calculateMD5: Bool?
        var videoFileNamingAlgorithm: String?
        var previewAudio: Bool?
        var previewSegments: Int?
        var previewSegmentDuration: Double?
        var previewExcludeStart: String?
        var previewExcludeEnd: String?
        var writeImageThumbnails: Bool?
        var createGalleriesFromFolders: Bool?
        var username: String?
        var maxSessionAge: Int?
        var logLevel: String?
        var logAccess: Bool?
        var logOut: Bool?
        var stashBoxes: [StashBoxRef]?
    }

    struct InterfaceSettings: Decodable {
        var language: String?
        var wallShowTitle: Bool?
        var soundOnPreview: Bool?
        var showScrubber: Bool?
        var maximumLoopDuration: Int?
        var autostartVideo: Bool?
        var showStudioAsText: Bool?
        var disableCustomizations: Bool?
        var noBrowser: Bool?
        var notificationsEnabled: Bool?
        var cssEnabled: Bool?
        var javascriptEnabled: Bool?
    }
}

enum StashFormat {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    static func stars(_ rating100: Int?) -> String {
        guard let rating100 else { return "Unrated" }
        return String(format: "%.1f / 5", Double(rating100) / 20.0)
    }

    static func validDay(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter.date(from: trimmed) != nil
    }
}

enum Nav: Hashable {
    case scene(String)
    case performer(String)
    case studio(String)
    case tag(String)
    case group(String)
    case gallery(String)
    case image(String)
    case serverSettings
    case tasks
    case logs
    case debug
}
