// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The scripted agent's side of the simulator E2E: the prompts a person sends and, for each, the turns the backend
/// answers with. An app hands its own as JSON (`-ouroboros-e2e-script <file>`); the demo's is built in code.
///
/// Each turn is either tool calls or a closing text reply. A turn that calls `build` says which kind of build it is
/// (`change`, `broken` or `fix`), and the E2E judges each build against that kind.
public struct OuroborosE2EScript: Codable, Equatable, Sendable {
    public typealias Kind = OuroborosE2EObservations.Edit.Kind

    public struct ToolCall: Codable, Equatable, Sendable {
        public var name: String
        public var input: JSONValue

        public init(name: String, input: JSONValue) {
            self.name = name; self.input = input
        }
    }

    public struct Turn: Codable, Equatable, Sendable {
        public var tools: [ToolCall]?
        public var text: String?
        public var build: Kind?

        public init(tools: [ToolCall]? = nil, text: String? = nil, build: Kind? = nil) {
            self.tools = tools; self.text = text; self.build = build
        }

        /// The backend's turn; tool call ids are `<id>-1`, `<id>-2`… in order.
        public func agentTurn(id: String, model: String) -> AgentTurn {
            guard let tools else {
                return AgentTurn(content: [.text(text ?? "")], stopReason: .endTurn, usage: TokenUsage(), servedModel: model)
            }
            let blocks = tools.enumerated().map { index, call in
                ContentBlock.toolUse(id: "\(id)-\(index + 1)", name: call.name, input: call.input, rawInput: call.input.serialized())
            }
            return AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: model)
        }
    }

    public struct Request: Codable, Equatable, Sendable {
        public var prompt: String
        public var turns: [Turn]

        public init(prompt: String, turns: [Turn]) {
            self.prompt = prompt; self.turns = turns
        }
    }

    public struct Invalid: LocalizedError, Equatable {
        public let reason: String
        public var errorDescription: String? { "The E2E script is invalid: \(reason)" }
    }

    public static let buildToolName = "build"

    public var requests: [Request]

    public init(requests: [Request]) {
        self.requests = requests
    }

    /// The kinds of the builds the script makes, in order.
    public var buildKinds: [Kind] { requests.flatMap(\.turns).compactMap(\.build) }

    /// Every build except a broken one must reach the screen.
    public var requiredEditsOnScreen: Int { buildKinds.filter { $0 != .broken }.count }

    /// Every backend turn, in order, with ids unique across the script.
    public func turns(model: String) -> [AgentTurn] {
        requests.enumerated().flatMap { r, request in
            request.turns.enumerated().map { t, turn in turn.agentTurn(id: "r\(r + 1)t\(t + 1)", model: model) }
        }
    }

    public static func decode(_ data: Data) throws -> OuroborosE2EScript {
        let script = try JSONDecoder().decode(OuroborosE2EScript.self, from: data)
        try script.validate()
        return script
    }

    func validate() throws(Invalid) {
        guard !requests.isEmpty else { throw Invalid(reason: "no requests") }
        for (r, request) in requests.enumerated() {
            for (t, turn) in request.turns.enumerated() {
                let label = "request \(r + 1), turn \(t + 1)"
                switch (turn.tools, turn.text) {
                case (nil, nil), (_?, _?): throw Invalid(reason: "\(label) needs either tools or text")
                case (nil, _?):
                    if turn.build != nil { throw Invalid(reason: "\(label) is text but names a build") }
                case (let tools?, nil):
                    let builds = tools.filter { $0.name == Self.buildToolName }.count
                    if builds > 1 { throw Invalid(reason: "\(label) builds more than once") }
                    if (builds == 1) != (turn.build != nil) {
                        throw Invalid(reason: "\(label): a turn names its build kind exactly when it calls build")
                    }
                }
            }
        }
    }
}
