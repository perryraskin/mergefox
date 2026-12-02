import XCTest
@testable import Mergefox

private final class PipelineTransport: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let root = "/api/v4/projects/11"
        var status = 200
        let payload: String
        switch (request.httpMethod, url.path) {
        case ("GET", root + "/jobs/71/trace"):
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/plain")
            payload = "\u{001B}[32mcompile ✓\u{001B}[0m\n"
        case ("POST", root + "/pipeline"):
            let stream = request.httpBodyStream
            stream?.open()
            defer { stream?.close() }
            var buffer = [UInt8](repeating: 0, count: 256)
            let length = stream?.read(&buffer, maxLength: buffer.count) ?? 0
            let data = request.httpBody ?? Data(buffer.prefix(max(0, length)))
            XCTAssertEqual(try? JSONDecoder().decode([String: String].self, from: data), ["ref": "release/demo"])
            payload = #"{"id":8,"project_id":11,"status":"pending"}"#
        case ("POST", root + "/merge_requests/7/pipelines"):
            payload = #"{"id":9,"project_id":11,"status":"pending"}"#
        case ("POST", root + "/jobs/70/play"), ("POST", root + "/jobs/71/retry"):
            payload = #"{"id":72,"stage":"build","name":"compile","status":"pending"}"#
        case ("GET", root + "/jobs/72/trace"):
            status = 403
            payload = ""
        default:
            XCTFail("Unexpected pipeline request \(request.httpMethod ?? "") \(url.path)")
            status = 404
            payload = ""
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class PipelineTests: XCTestCase {
    private let host = URL(string: "https://gitlab.example")!
    private func api() -> GitLabAPI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PipelineTransport.self]
        return GitLabAPI(configuration: config)
    }

    func testProjectAndMRStartDifferentPipelineTypes() async throws {
        let client = api()
        let project = try await client.startPipeline(host: host, project: "11", mrIID: nil, ref: " release/demo ")
        let mr = try await client.startPipeline(host: host, project: "11", mrIID: 7, ref: "")
        XCTAssertEqual(project.id, 8)
        XCTAssertEqual(mr.id, 9)
        do {
            _ = try await client.startPipeline(host: host, project: "11", mrIID: nil, ref: " ")
            XCTFail("Expected a missing ref error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("branch")) }
    }

    func testJobActionsAndRetryIdentity() async throws {
        let client = api()
        for (id, status, action) in [(70, "manual", JobAction.play), (71, "failed", .retry)] {
            let job = PipelineJob(id: id, name: "compile", stage: "build", status: status, downstreamPipeline: nil, webUrl: nil)
            let next = try await client.perform(action, host: host, project: "11", job: job)
            XCTAssertEqual(next.id, 72)
            XCTAssertNil(next.action)
            do {
                _ = try await client.perform(.play, host: host, project: "11", job: next)
                XCTFail("Pending jobs cannot be played")
            } catch { XCTAssertTrue(error.localizedDescription.contains("Refresh")) }
        }
    }

    func testJobTraceIsPlainTextAndPreservesPermissionErrors() async throws {
        let client = api()
        let text = try await client.jobTrace(host: host, project: "11", jobID: 71)
        XCTAssertEqual(text, "compile ✓\n")
        do {
            _ = try await client.jobTrace(host: host, project: "11", jobID: 72)
            XCTFail("Expected access denied")
        } catch { XCTAssertTrue(error.localizedDescription.contains("denied")) }
    }
}
