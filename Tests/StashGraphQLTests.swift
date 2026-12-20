import XCTest
@testable import StashFraming

final class StashGraphQLTests: XCTestCase {
    func testEndpointsStayOnTheSavedHost() {
        let root = URL(string: "https://stash.example.com")!
        XCTAssertEqual(
            StashGraphQL.endpoint(root, suffix: "graphql").absoluteString,
            "https://stash.example.com/graphql"
        )
        XCTAssertEqual(
            StashGraphQL.endpoint(root, suffix: "login").absoluteString,
            "https://stash.example.com/login"
        )
        let prefixed = URL(string: "https://example.com/stash")!
        XCTAssertEqual(
            StashGraphQL.endpoint(prefixed, suffix: "graphql").absoluteString,
            "https://example.com/stash/graphql"
        )
        let already = URL(string: "https://stash.example.com/graphql")!
        XCTAssertEqual(StashGraphQL.endpoint(already, suffix: "graphql").absoluteString, already.absoluteString)
    }

    func testLoginFormDoesNotUseJSONAndEscapesThePassword() {
        let body = String(data: StashGraphQL.loginBody(username: "a b", password: "p&ss=word", returnURL: "/"), encoding: .utf8)
        XCTAssertEqual(body, "username=a%20b&password=p%26ss%3Dword&returnURL=%2F")
        XCTAssertFalse(body?.contains("{") == true)
    }

    func testSceneFilterUsesV032CriterionNames() throws {
        var query = StashGraphQL.SceneQuery()
        query.text = "night"
        query.page = 2
        query.sort = "duration"
        query.direction = "ASC"
        query.tagIDs = ["4"]
        query.includeChildTags = true
        query.performerIDs = ["9"]
        query.studioIDs = ["3"]
        query.ratingAtLeast = 80
        query.organized = true
        query.dateFrom = "2020-01-01"
        query.dateTo = "2020-12-31"
        query.resolution = "FULL_HD"
        query.durationMin = 60
        query.durationMax = 600
        query.oCounterGreaterThan = 2

        let variables = query.variables()
        let filter = variables["filter"] as? [String: Any]
        XCTAssertEqual(filter?["q"] as? String, "night")
        XCTAssertEqual(filter?["sort"] as? String, "duration")
        XCTAssertEqual(filter?["direction"] as? String, "ASC")

        let scene = try XCTUnwrap(variables["scene_filter"] as? [String: Any])
        let tags = try XCTUnwrap(scene["tags"] as? [String: Any])
        XCTAssertEqual(tags["modifier"] as? String, "INCLUDES")
        XCTAssertEqual(tags["depth"] as? Int, -1)
        XCTAssertEqual(tags["value"] as? [String], ["4"])
        let performers = try XCTUnwrap(scene["performers"] as? [String: Any])
        XCTAssertNil(performers["depth"])
        XCTAssertEqual(scene["organized"] as? Bool, true)
        let rating = try XCTUnwrap(scene["rating100"] as? [String: Any])
        XCTAssertEqual(rating["modifier"] as? String, "GREATER_THAN")
        XCTAssertEqual(rating["value"] as? Int, 79)
        let date = try XCTUnwrap(scene["date"] as? [String: Any])
        XCTAssertEqual(date["modifier"] as? String, "BETWEEN")
        let resolution = try XCTUnwrap(scene["resolution"] as? [String: Any])
        XCTAssertEqual(resolution["value"] as? String, "FULL_HD")
        let duration = try XCTUnwrap(scene["duration"] as? [String: Any])
        XCTAssertEqual(duration["value"] as? Int, 60)
        XCTAssertEqual(duration["value2"] as? Int, 600)
        XCTAssertEqual((scene["o_counter"] as? [String: Any])?["value"] as? Int, 2)
    }

    func testEmptySceneFilterIsOmitted() {
        let variables = StashGraphQL.SceneQuery().variables()
        XCTAssertNil(variables["scene_filter"])
    }

    func testTaskInputsMatchTheSchemaAndCleanRequiresDryRun() {
        let scan = StashGraphQL.scanInput(
            rescan: false, covers: true, previews: true, imagePreviews: true,
            sprites: true, phashes: true, imagePhashes: false, thumbnails: true, clipPreviews: false
        )
        XCTAssertEqual(scan["scanGenerateCovers"] as? Bool, true)
        XCTAssertEqual(scan["scanGeneratePhashes"] as? Bool, true)
        XCTAssertEqual(scan["rescan"] as? Bool, false)

        let clean = StashGraphQL.cleanInput(dryRun: true)
        XCTAssertEqual(clean["dryRun"] as? Bool, true)
        XCTAssertEqual(StashGraphQL.autoTagInput(performers: true, studios: false, tags: true)["performers"] as? [String], ["*"])
        XCTAssertNil(StashGraphQL.autoTagInput(performers: true, studios: false, tags: true)["studios"])

        let identify = StashGraphQL.identifyInput(scraperID: "scene-scraper", stashBoxEndpoint: nil)
        let sources = identify?["sources"] as? [[String: Any]]
        XCTAssertEqual((sources?.first?["source"] as? [String: Any])?["scraper_id"] as? String, "scene-scraper")
        XCTAssertNil(StashGraphQL.identifyInput(scraperID: nil, stashBoxEndpoint: "  "))
    }

    func testWebsocketFramesUseGraphqlTransportWS() throws {
        let open = StashGraphQL.wsConnectionInit()
        XCTAssertTrue(open.contains("connection_init"))
        XCTAssertEqual(StashGraphQL.parseWS(open), .ignored("connection_init"))
        XCTAssertEqual(StashGraphQL.parseWS(#"{"type":"connection_ack"}"#), .ack)
        XCTAssertEqual(StashGraphQL.parseWS(#"{"type":"ping"}"#), .ping)

        let subscribe = StashGraphQL.wsSubscribe(id: "jobs", query: StashGraphQL.jobsSubscription)
        let subscribeJSON = try JSONSerialization.jsonObject(with: Data(subscribe.utf8)) as? [String: Any]
        XCTAssertEqual(subscribeJSON?["type"] as? String, "subscribe")
        XCTAssertEqual(subscribeJSON?["id"] as? String, "jobs")
        XCTAssertTrue(((subscribeJSON?["payload"] as? [String: Any])?["query"] as? String)?.contains("jobsSubscribe") == true)

        let next = #"{"id":"jobs","type":"next","payload":{"data":{"jobsSubscribe":{"type":"UPDATE"}}}}"#
        guard case .next(let id, let payload) = StashGraphQL.parseWS(next) else {
            return XCTFail("expected a next event")
        }
        XCTAssertEqual(id, "jobs")
        let body = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
        XCTAssertNotNil((body?["data"] as? [String: Any])?["jobsSubscribe"])

        let denied = #"{"type":"error","payload":[{"message":"ApiKey: super-secret was denied"}]}"#
        guard case .error(let message) = StashGraphQL.parseWS(denied) else {
            return XCTFail("expected an error")
        }
        XCTAssertFalse(message.contains("super-secret"))
        XCTAssertTrue(message.contains("[redacted]"))
    }

    func testMediaPathsResolveAgainstTheServer() {
        let server = URL(string: "https://stash.example.com/stash")!
        XCTAssertEqual(
            StashGraphQL.resolveMedia("/scene/4/stream", server: server)?.absoluteString,
            "https://stash.example.com/stash/scene/4/stream"
        )
        XCTAssertEqual(
            StashGraphQL.resolveMedia("/stash/scene/4/stream", server: server)?.absoluteString,
            "https://stash.example.com/stash/scene/4/stream"
        )
        XCTAssertEqual(
            StashGraphQL.resolveMedia("/scene/4/stream?resolution=LOW", server: server)?.absoluteString,
            "https://stash.example.com/stash/scene/4/stream?resolution=LOW"
        )
        XCTAssertEqual(
            StashGraphQL.resolveMedia("https://cdn.example.com/a.jpg", server: server)?.absoluteString,
            "https://cdn.example.com/a.jpg"
        )
        let root = URL(string: "https://stash.example.com")!
        XCTAssertEqual(
            StashGraphQL.resolveMedia("/scene/4/stream", server: root)?.absoluteString,
            "https://stash.example.com/scene/4/stream"
        )
        XCTAssertEqual(
            StashGraphQL.resolveMedia("scene/4/screenshot", server: server)?.absoluteString,
            "https://stash.example.com/stash/scene/4/screenshot"
        )
    }
}
