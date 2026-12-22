// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Foundation
import Testing
@testable import EditRunKit

/// What goes wrong between the app and the AI provider, from the error as it is thrown to the words in the pill and the Log.
@MainActor @Suite struct AIReasonTests {
    private nonisolated static let key = "sk-ant-api03-abcDEF123456_secret-tail"
    private nonisolated static let claude = BackendFailures(apiKey: key, unauthorizedStatuses: [401], overloadedStatuses: [529])

    private nonisolated static func http(_ status: Int, _ body: String) -> AgentError { .http(status: status, body: claude.scrub(body)) }
    private nonisolated static func url(_ code: URLError.Code) -> AgentError { claude.mapped(URLError(code)) }

    /// As an edit's session gets it from the agent.
    private func failure(_ error: any Error) throws -> EditSession.Failure {
        guard case .apiError(let reason) = AgentRunner.outcome(for: error, continuing: false) else {
            throw AgentError.invalidResponse("not an API error: \(error)")
        }
        return .apiError(reason)
    }

    private func shown(_ error: any Error) throws -> (pill: String, log: String) {
        let failure = try failure(error)
        return (try #require(EditStatus(phase: .failed(failure), message: nil)?.detail), EditCopy.message(for: failure))
    }

    private nonisolated static let html = "<!DOCTYPE html><html><head><title>502 Bad Gateway</title></head><body>cloudflare</body></html>"

    /// One of everything the backends throw, with a word the person has to find in it.
    nonisolated static let errors: [(error: AgentError, says: String)] = [
        (url(.notConnectedToInternet), "offline"), (url(.dataNotAllowed), "offline"),
        (url(.timedOut), "too long"),
        (url(.networkConnectionLost), "connection"), (url(.cannotConnectToHost), "connection"), (url(.cannotFindHost), "connection"),
        (url(.secureConnectionFailed), "connection"), (claude.mapped(CocoaError(.fileReadUnknown)), "connection"),
        (.rateLimited(retryAfter: 12), "limit"), (.overloaded, "few minutes"),
        (http(500, #"{"type":"error","error":{"type":"api_error","message":"Internal server error"},"request_id":"req_1"}"#), "few minutes"),
        (http(0, #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#), "few minutes"),
        (http(0, #"{"type":"error","error":{"type":"rate_limit_error","message":"Number of request tokens has exceeded"}}"#), "limit"),
        (http(0, #"{"error":{"message":"Provider returned error","code":502}}"#), "few minutes"),
        (http(0, #"{"error":{"message":"Rate limit reached for m","type":"tokens","code":"rate_limit_exceeded"}}"#), "limit"),
        (http(403, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#), "key was rejected"),
        (http(400, #"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}"#), "key was rejected"),
        (http(400, html), "Try again"), (http(404, ""), "Try again"), (http(400, #"{"detail":"nope"}"#), "Try again"),
        (http(400, #"{"error":{"message":"cut in the mi"#), "Try again"),
        (.invalidResponse("unparseable stream event"), "Try again"), (.invalidResponse("stream ended early"), "Try again"),
    ]
    private static let raw = ["URLError", "-100", "Network error", "HTTP", "{", "<", "\"", "API is", "by the API", "event", "stream", "request_id", "this device", "Something went wrong"]

    @Test(arguments: errors)
    func everyProblemIsInPlainWords(error: AgentError, says: String) throws {
        let (pill, log) = try shown(error)
        for text in [pill, log] {
            #expect(text.contains(says) && text.hasSuffix(".") && !Self.raw.contains { text.contains($0) }, "\(text)")
        }
        #expect(log == "The AI had a problem: \(pill)")
    }

    /// The provider says what is wrong better than the app can.
    @Test(arguments: ["Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits.",
                      "model: claude-x isn't available to your organization"])
    func aMessageFromTheProviderIsShownWithoutItsJSON(message: String) throws {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"\#(message)"},"request_id":"req_1"}"#
        #expect(try shown(Self.http(400, body)).pill == message)
    }

    /// What the agent says by itself when the model stops in a way it can't go on from.
    @Test(arguments: ["unexpected pause_turn", "unexpected stop reason: content_filter", "the model stopped for tool use without a tool call", "invalid thread"])
    func whatTheAgentSaysItselfIsNotShown(reason: String) {
        #expect(AIReason.words(for: reason) == AIReason.unknown)
    }

    @Test func anAnswerThatWasCutOffSaysWhatToDo() {
        #expect(AIReason.words(for: "output cut off").contains("smaller"))
    }

    // MARK: The system log

    @Test(arguments: errors)
    func theLogHasWhatTheScreenLeavesOut(error: AgentError, says: String) throws {
        guard case .apiError(let reason) = try failure(error), !reason.isEmpty else { return }
        #expect(AIReason.forLog(reason) != AIReason.words(for: reason) && !AIReason.forLog(reason).isEmpty)
    }

    @Test func theLogKeepsTheKindAndTheMessageOfAnError() {
        let logged = AIReason.forLog(#"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: 9 > 8"},"request_id":"req_1"}"#)
        #expect(logged.contains("invalid_request_error") && logged.contains("max_tokens: 9 > 8"))
        #expect(AIReason.forLog("Network error: The request timed out. (URLError -1001)").contains("-1001"))
    }

    /// A server can send back anything, so also the request it got.
    @Test(arguments: [
        #"{"error":{"message":"bad key \#(key)"}}"#,
        #"{"error":{"message":"Incorrect API key provided: sk-proj-abcd****wxyz. Find yours online."}}"#,
        #"{"error":{"message":"refused, headers: {\"x-api-key\": \"k-123456\", \"Authorization\": \"Bearer tok.en-99\"}"}}"#,
        #"{"error":{"message":"no"},"request":{"headers":{"authorization":"Bearer tok.en-99","x-api-key":"k-123456"}}}"#,
        #"{"headers":{"authorization":"Bearer tok.en-99","x-api-key":"k-123456"}}"#,
        "<html><pre>POST /v1/messages\nx-api-key: k-123456\nAuthorization: Bearer tok.en-99\nCookie: session=tok.en-99\n</pre></html>",
        "upstream said: Authorization=Bearer tok.en-99; x-api-key=k-123456",
        "{\"headers\": {\"x-api-key\": \"k-123456\", \"authorization\": \"Bearer tok.en-99\"",
    ])
    func noKeyOrRequestHeaderGetsIntoTheLog(body: String) async throws {
        let response = try #require(HTTPURLResponse(url: URL(fileURLWithPath: "/"), statusCode: 400, httpVersion: nil, headerFields: nil))
        let stream = AsyncThrowingStream<Data, Error> { $0.yield(Data(body.utf8)); $0.finish() }
        guard case .apiError(let reason) = try failure(await Self.claude.failure(for: response, body: stream)) else { return }
        let logged = AIReason.forLog(reason)
        for secret in [Self.key, "abcDEF", "sk-proj", "wxyz", "k-123456", "tok.en-99"] { #expect(!logged.contains(secret), "\(logged)") }
    }

    @Test func aWholeWebPageIsCutInTheLog() {
        #expect(AIReason.forLog(String(repeating: "x ", count: 50_000)).count <= AIReason.longestLogged + 1)
    }
}
