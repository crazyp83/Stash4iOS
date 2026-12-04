import UIKit

enum StashAPIError: LocalizedError {
    case noServer
    case message(String)

    var errorDescription: String? {
        switch self {
        case .noServer:
            return "Set a server in Settings first."
        case .message(let message):
            return message
        }
    }
}

enum StashMediaURL {
    static func resolve(_ raw: String?, server: URL) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let absolute = URL(string: raw), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        if let mark = raw.firstIndex(of: "?") {
            let path = String(raw[..<mark])
            components.percentEncodedPath = path.hasPrefix("/") ? path : "/" + path
            components.percentEncodedQuery = String(raw[raw.index(after: mark)...])
        } else {
            components.percentEncodedPath = raw.hasPrefix("/") ? raw : "/" + raw
            components.percentEncodedQuery = nil
        }
        return components.url
    }
}

final class StashAPI {
    static let shared = StashAPI()
    private let pageSize = 40

    func findScenes(matching query: String, page: Int, completion: @escaping (Result<(items: [StashScene], count: Int), Error>) -> Void) {
        let requestQuery = """
        query FindScenes($filter: FindFilterType) {
          findScenes(filter: $filter) {
            count
            scenes {
              id
              title
              date
              rating100
              studio { name }
              files { duration }
              paths { screenshot }
            }
          }
        }
        """
        var filter: [String: Any] = ["page": page, "per_page": pageSize, "sort": "date", "direction": "DESC"]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { filter["q"] = trimmed }
        perform(query: requestQuery, variables: ["filter": filter]) { result in
            completion(result.flatMap { data in
                Self.decode(data, path: ["findScenes"]) { (payload: ScenePayload) in
                    (payload.scenes, payload.count)
                }
            })
        }
    }

    func findPerformers(matching query: String, page: Int, completion: @escaping (Result<(items: [StashPerformer], count: Int), Error>) -> Void) {
        let requestQuery = """
        query FindPerformers($filter: FindFilterType) {
          findPerformers(filter: $filter) {
            count
            performers {
              id
              name
              disambiguation
              birthdate
              image_path
              scene_count
            }
          }
        }
        """
        var filter: [String: Any] = ["page": page, "per_page": pageSize, "sort": "name", "direction": "ASC"]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { filter["q"] = trimmed }
        perform(query: requestQuery, variables: ["filter": filter]) { result in
            completion(result.flatMap { data in
                Self.decode(data, path: ["findPerformers"]) { (payload: PerformerPayload) in
                    (payload.performers, payload.count)
                }
            })
        }
    }

    private struct ScenePayload: Decodable {
        let count: Int
        let scenes: [StashScene]
    }

    private struct PerformerPayload: Decodable {
        let count: Int
        let performers: [StashPerformer]
    }

    private func perform(query: String, variables: [String: Any], completion: @escaping (Result<Data, Error>) -> Void) {
        guard let server = StashSettings.serverURL.flatMap({ StashSettings.validatedServerURL(from: $0) }) else {
            completion(.failure(StashAPIError.noServer))
            return
        }
        let endpoint = graphqlURL(for: server)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let apiKey = StashSettings.apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        } catch {
            completion(.failure(error))
            return
        }

        let delegate = StashTrustDelegate(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request) { data, response, error in
            session.finishTasksAndInvalidate()
            if let error {
                completion(.failure(error))
                return
            }
            guard let data, !data.isEmpty else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                completion(.failure(StashAPIError.message("The server returned an empty response (HTTP \(status)).")))
                return
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errors = json["errors"] as? [[String: Any]],
               let message = errors.first?["message"] as? String,
               !message.isEmpty {
                let dataObject = json["data"] as? [String: Any]
                let hasPayload = dataObject?.contains { _, value in !(value is NSNull) } == true
                if !hasPayload {
                    completion(.failure(StashAPIError.message(message)))
                    return
                }
            }
            completion(.success(data))
        }
        task.resume()
    }

    private func graphqlURL(for server: URL) -> URL {
        let path = server.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path == "graphql" || path.hasSuffix("/graphql") {
            return server
        }
        return server.appendingPathComponent("graphql")
    }

    private static func decode<Payload: Decodable, Output>(_ data: Data, path: [String], transform: (Payload) -> Output) -> Result<Output, Error> {
        do {
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            var current: Any = json?["data"] ?? [:]
            for key in path {
                guard let next = (current as? [String: Any])?[key] else {
                    if let errors = json?["errors"] as? [[String: Any]], let message = errors.first?["message"] as? String {
                        return .failure(StashAPIError.message(message))
                    }
                    return .failure(StashAPIError.message("Stash didn't return the expected list."))
                }
                current = next
            }
            let payloadData = try JSONSerialization.data(withJSONObject: current)
            let payload = try JSONDecoder().decode(Payload.self, from: payloadData)
            return .success(transform(payload))
        } catch {
            return .failure(StashAPIError.message("The server reply could not be read."))
        }
    }
}

final class StashImageLoader {
    static let shared = StashImageLoader()
    private let cache = NSCache<NSURL, UIImage>()
    private var session: URLSession?
    private var sessionServer: String?
    private var retainedDelegate: StashTrustDelegate?

    private init() {
        cache.countLimit = 80
    }

    func load(_ url: URL, server: URL, completion: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        if let cached = cache.object(forKey: url as NSURL) {
            completion(cached)
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if let apiKey = StashSettings.apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "ApiKey")
        }
        let task = session(for: server).dataTask(with: request) { [weak self] data, _, _ in
            let image = data.flatMap { UIImage(data: $0) }
            if let image {
                self?.cache.setObject(image, forKey: url as NSURL)
            }
            DispatchQueue.main.async {
                completion(image)
            }
        }
        task.resume()
        return task
    }

    private func session(for server: URL) -> URLSession {
        let key = "\(server.absoluteString)|\(StashSettings.apiKey ?? "")|\(StashSettings.trustServerCertificate)"
        if key == sessionServer, let session {
            return session
        }
        session?.invalidateAndCancel()
        let delegate = StashTrustDelegate(server: server, allowUntrusted: StashSettings.trustServerCertificate)
        let created = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        retainedDelegate = delegate
        session = created
        sessionServer = key
        return created
    }
}
