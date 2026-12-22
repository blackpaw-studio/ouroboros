// SPDX-License-Identifier: Apache-2.0
import Foundation
import AgentKit

extension ProjectStore {
    /// The sources `mode` compiles: the app's files, plus `Tests/` for a tests build; a preview build gets
    /// `snapshotPreview`'s files.
    public func snapshotSources(of id: UUID, to destination: URL, mode: BuildMode) throws -> [URL] {
        if case .preview(let file, let index) = mode {
            return try snapshotPreview(of: id, to: destination, file: file, index: index).urls
        }
        return try snapshotSources(of: id, to: destination, includeTests: mode.isTests)
    }
}
