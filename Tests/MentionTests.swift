import XCTest
@testable import Mergefox

final class MentionTests: XCTestCase {
    func testMentionAtCursorAndBoundaries() {
        XCTAssertEqual(MentionToken.at("Hi @team/sub", selection: NSRange(location: 12, length: 0))?.query, "team/sub")
        XCTAssertEqual(MentionToken.at("@", selection: NSRange(location: 1, length: 0))?.query, "")
        XCTAssertNil(MentionToken.at("a@b.com", selection: NSRange(location: 7, length: 0)))
        XCTAssertNil(MentionToken.at("@user ", selection: NSRange(location: 6, length: 0)))
        XCTAssertNil(MentionToken.at("@user", selection: NSRange(location: 1, length: 2)))
    }
    func testInsertionPreservesSuffixAndUnicode() {
        let draft = "🦊 Hi @al, thanks"
        let cursor = ("🦊 Hi @al" as NSString).length
        let token = MentionToken.at(draft, selection: NSRange(location: cursor, length: 0))!
        XCTAssertEqual((draft as NSString).replacingCharacters(in: token.range, with: "@alice "), "🦊 Hi @alice , thanks")
    }
    func testGitLabIdentityDecoding() throws {
        let data = Data(#"[{"id":1,"name":"Automation","username":"project_bot"},{"id":2,"name":"Team","full_path":"org/team"}]"#.utf8)
        let targets = try JSONDecoder.gitlab.decode([MentionTarget].self, from: data)
        XCTAssertEqual(targets.map(\.handle), ["project_bot", "org/team"])
        XCTAssertNotEqual(targets[0].key, targets[1].key)
    }
    func testProjectGroupAppearsAlongsideBotAndEnrichesIdentity() throws {
        let data = Data(#"[{"id":1,"name":"Greptile","username":"greptileai-bot"},{"id":10,"name":"Greptile","full_path":"greptile"},{"id":1,"name":"Greptile","username":"greptileai-bot","bot":true},{"id":11,"name":"Other","full_path":"other"}]"#.utf8)
        let targets = try JSONDecoder.gitlab.decode([MentionTarget].self, from: data)
        let matches = MentionTarget.matching(targets, query: "greptile")
        XCTAssertEqual(matches.map(\.handle), ["greptile", "greptileai-bot"])
        XCTAssertEqual(matches.map(\.kind), ["Group", "Bot / service account"])
        XCTAssertEqual(MentionTarget.matching(targets, query: "greptileai").map(\.handle), ["greptileai-bot"])
        XCTAssertTrue(MentionTarget.matching(targets, query: "missing").isEmpty)
    }

    func testServiceAccountAndGroupWithSameNumericIDRemainDistinct() throws {
        let data = Data(#"[{"id":1,"name":"App","username":"app","user_type":"service_account"},{"id":1,"name":"App team","full_path":"app/team"}]"#.utf8)
        let matches = MentionTarget.matching(try JSONDecoder.gitlab.decode([MentionTarget].self, from: data), query: "app")
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.first?.kind, "Service account")
    }
    func testCommitPayloadAndTimestampFormats() throws {
        for timestamp in ["2026-11-02T12:00:00Z", "2026-11-02T12:00:00.123Z"] {
            let data = Data("{\"id\":\"abcdef123456\",\"short_id\":\"abcdef12\",\"title\":\"Fix\",\"message\":\"Fix\\n\\nDetails\",\"author_name\":\"Alex\",\"authored_date\":\"\(timestamp)\"}".utf8)
            let commit = try JSONDecoder.gitlab.decode(MRCommit.self, from: data)
            XCTAssertEqual(commit.shortId, "abcdef12")
            XCTAssertEqual(commit.authorName, "Alex")
            XCTAssertEqual(commit.message, "Fix\n\nDetails")
            XCTAssertNotNil(commit.authoredAt)
        }
    }

}

private final class MentionScopeProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let payload: String
        if path.hasSuffix("/members/all") {
            payload = #"[{"id":1,"name":"Member","username":"member"}]"#
        } else if path.hasSuffix("/groups") && path.contains("/projects/") {
            payload = #"[{"id":2,"name":"Project team","full_path":"org/team"}]"#
        } else if path.hasSuffix("/participants") {
            payload = #"[{"id":3,"name":"App","username":"app-bot","bot":true}]"#
        } else if path.hasSuffix("/merge_requests/7") {
            payload = #"{"author":{"id":4,"name":"Author","username":"author"},"assignees":[{"id":5,"name":"Assignee","username":"assignee"}],"reviewers":[{"id":6,"name":"Reviewer","username":"reviewer"}]}"#
        } else {
            XCTFail("Unexpected, unscoped mention request: \(path)")
            payload = #"[{"id":99,"name":"Noise","username":"global-noise"}]"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension MentionTests {
    func testMentionRequestsStayInCurrentProjectAndMR() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MentionScopeProtocol.self]
        let api = GitLabAPI(configuration: config)
        let location = try MRLocation.parse("https://gitlab.example/org/project/-/merge_requests/7")
        let targets = try await api.mentionTargets(location: location, query: "")
        XCTAssertEqual(Set(targets.map(\.handle)), Set(["member", "org/team", "app-bot", "author", "assignee", "reviewer"]))
        let bots = try await api.mentionTargets(location: location, query: "app")
        XCTAssertEqual(bots.map(\.handle), ["app-bot"])
        XCTAssertEqual(bots.first?.kind, "Bot / service account")
        let missing = try await api.mentionTargets(location: location, query: "global")
        XCTAssertTrue(missing.isEmpty)
    }
}
