// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

/// Decides whether a build can reuse the last linked executable instead of compiling.
public enum BuildReuse {
    public enum Decision: Equatable, Sendable {
        case compile
        case reuse(URL)
    }

    /// Reuses only when the last build succeeded from the same digest and its executable is still on disk. The path
    /// is project-relative; anything absolute or climbing out of the project is ignored.
    public static func decide(digest: String, last: LastBuild?, projectDirectory: URL,
                              executableExists: (URL) -> Bool) -> Decision {
        guard let last, last.succeeded, last.sourceDigest == digest, let path = last.executablePath,
              !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return .compile }
        let url = projectDirectory.appendingPathComponent(path)
        return executableExists(url) ? .reuse(url) : .compile
    }
}
