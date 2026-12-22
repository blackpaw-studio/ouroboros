// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One reload's library. Every reload gets its own module
/// and file, so a new one never clashes with a version already loaded into the process (old ones stay loaded).
public struct ReloadEdit: Equatable, Sendable {
    /// 1 for the first reload. The app's own view is v1, so this is version `number + 1`.
    public let number: Int

    public init(number: Int) { self.number = number }

    public var moduleName: String { "Edit\(number)" }
    public var sourceFileName: String { "\(moduleName).swift" }
    public var objectFileName: String { "\(moduleName).o" }
    public var fileName: String { "\(moduleName).dylib" }
    public var installName: String { "@rpath/\(fileName)" }
    /// What this version is called.
    public var label: String { "v\(number + 1)" }
}

extension BuildArgs {
    /// The app's link (`link(objects:output:env:)`) as a dynamic library with its own install name.
    public static func linkDylib(objects: [String], installName: String, output: String, env: BuildEnvironment,
                                 options: BuildOptions = .none) -> [String] {
        ["-dylib", "-install_name", installName] + link(objects: objects, output: output, env: env, options: options)
    }
}
