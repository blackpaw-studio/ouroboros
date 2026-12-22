// SPDX-License-Identifier: Apache-2.0
import EditRunKit
import Foundation

/// How a real app's edits compile, in the app's terms: the frameworks they import from the app (compiled against the
/// `.swiftinterface`s the bundle script copies into `OuroborosInterfaces/`, linked against the app's own copies in
/// `Frameworks/`) and the App target's language settings. `.none` is the demo: the SDK alone, today's arguments.
public struct EditCompileOptions: Equatable, Sendable {
    /// The bundle folder the bundle script fills with interfaces (`SE_FRAMEWORKS`).
    public static let interfacesFolderName = "OuroborosInterfaces"
    /// Where the app finds its embedded frameworks at run time, so the edit library loads the same copies.
    public static let appFrameworksRpath = "@executable_path/Frameworks"

    /// The app's frameworks an edit links (`-framework`). Packages linked statically inside them need
    /// only their interface, found in the same folder.
    public let frameworks: [String]
    public let swiftVersion: Int?
    public let defines: [String]
    public let upcomingFeatures: [String]
    public let defaultIsolation: String?
    /// The App target's deployment target, when the device-derived one won't do.
    public let minOS: String?
    /// The frontend's `-num-threads`; nil compiles on one thread.
    public let threads: Int?

    public static let none = EditCompileOptions()

    public init(frameworks: [String] = [], swiftVersion: Int? = nil, defines: [String] = [],
                upcomingFeatures: [String] = [], defaultIsolation: String? = nil, minOS: String? = nil,
                threads: Int? = nil) {
        self.frameworks = frameworks; self.swiftVersion = swiftVersion; self.defines = defines
        self.upcomingFeatures = upcomingFeatures; self.defaultIsolation = defaultIsolation; self.minOS = minOS
        self.threads = threads
    }

    /// The build options for an app bundle whose resources and Frameworks folders are `resources` and `frameworks`.
    public func buildOptions(resources: URL, frameworks folder: URL) -> BuildOptions {
        let interfaces = frameworks.isEmpty ? [] : [resources.appendingPathComponent(Self.interfacesFolderName).path]
        return BuildOptions(frameworkSearchPaths: interfaces, importSearchPaths: interfaces,
                            linkFrameworkSearchPaths: frameworks.isEmpty ? [] : [folder.path], frameworks: frameworks,
                            rpaths: frameworks.isEmpty ? [] : [Self.appFrameworksRpath], minOS: minOS,
                            swiftVersion: swiftVersion, defines: defines, upcomingFeatures: upcomingFeatures,
                            defaultIsolation: defaultIsolation, threads: threads)
    }

    public enum Failure: Error, LocalizedError {
        case missingBundleFolders
        public var errorDescription: String? { "The app bundle has no resources or Frameworks folder to compile edits against." }
    }

    /// `buildOptions` for `bundle` (the app's main bundle).
    public func buildOptions(in bundle: Bundle) throws -> BuildOptions {
        guard let resources = bundle.resourceURL, let folder = bundle.privateFrameworksURL else {
            throw Failure.missingBundleFolders
        }
        return buildOptions(resources: resources, frameworks: folder)
    }
}
