// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Words from a step that failed, kept exactly as the step gave them.
public struct ReloadMessage: Error, Equatable, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
}

public enum ReloadStep: String, Codable, Sendable { case compile, sign, load }

/// Milliseconds each step took; nil for a step that never ran.
public struct ReloadTimings: Codable, Equatable, Sendable {
    public var compileMs: Double?
    public var signMs: Double?
    public var loadMs: Double?
    public init(compileMs: Double? = nil, signMs: Double? = nil, loadMs: Double? = nil) {
        self.compileMs = compileMs; self.signMs = signMs; self.loadMs = loadMs
    }
}
