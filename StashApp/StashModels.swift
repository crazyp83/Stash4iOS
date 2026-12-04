import Foundation

struct StashScene: Decodable, Identifiable {
    let id: String
    let title: String?
    let date: String?
    let rating100: Int?
    let studio: Studio?
    let files: [MediaFile]?
    let paths: Paths?

    struct Studio: Decodable {
        let name: String?
    }

    struct MediaFile: Decodable {
        let duration: Double?

        private enum CodingKeys: String, CodingKey { case duration }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if (try? container.decodeNil(forKey: .duration)) == true {
                duration = nil
                return
            }
            if let value = try? container.decode(Double.self, forKey: .duration) {
                duration = value
            } else if let value = try? container.decode(Int.self, forKey: .duration) {
                duration = Double(value)
            } else {
                duration = nil
            }
        }
    }

    struct Paths: Decodable {
        let screenshot: String?
    }

    var displayTitle: String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Untitled scene" : trimmed
    }

    var subtitle: String {
        var parts: [String] = []
        if let name = studio?.name, !name.isEmpty { parts.append(name) }
        if let date, !date.isEmpty { parts.append(date) }
        if let duration = files?.compactMap(\.duration).first {
            parts.append(Self.format(duration: duration))
        }
        if let rating100 { parts.append("Rating \(rating100)") }
        return parts.joined(separator: " · ")
    }

    private static func format(duration: Double) -> String {
        let total = Int(duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}

struct StashPerformer: Decodable, Identifiable {
    let id: String
    let name: String?
    let disambiguation: String?
    let birthdate: String?
    let imagePath: String?
    let sceneCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, disambiguation, birthdate
        case imagePath = "image_path"
        case sceneCount = "scene_count"
    }

    var displayTitle: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed performer" : trimmed
    }

    var subtitle: String {
        var parts: [String] = []
        if let disambiguation, !disambiguation.isEmpty { parts.append(disambiguation) }
        if let birthdate, !birthdate.isEmpty { parts.append(birthdate) }
        if let sceneCount { parts.append("\(sceneCount) scenes") }
        return parts.joined(separator: " · ")
    }
}
