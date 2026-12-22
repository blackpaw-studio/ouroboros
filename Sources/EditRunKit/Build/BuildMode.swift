// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What a build produces. `.tests` compiles the project's `Tests/` folder into the app module and links Swift Testing;
/// the generated `main` then runs the tests when the launch sets `OSW_TEST_EVENTS`, and the app otherwise.
/// `.preview` compiles the app with one `#Preview` as the root of its scene (`GuestPreviewMain`).
public enum BuildMode: Equatable, Sendable {
    case app
    /// Which tests run is chosen at launch (`OSW_TEST_FILTER`), so one tests build serves every filter.
    case tests
    /// The `index`th `#Preview` of `file` (a project file name), counted as `PreviewScanner` does.
    case preview(file: String, index: Int)
    /// The app's own sources compiled and linked exactly like `.app`, only to warm the compiler and its caches, then
    /// thrown away: nothing is packaged, installed or recorded, and no executable is kept or reused. It yields to a
    /// real edit like a preview does.
    case warmUp

    public static let testsFolder = "Tests"
    /// What the app's own entry point (`@main` or top-level code) is renamed to in a tests build.
    public static let appEntryPoint = "__appwright_app_main"
    public static let testMainFileName = "__AppwrightTestMain.swift"
    public static let previewMainFileName = "__AppwrightPreviewMain.swift"
    /// Env vars the generated main reads: where to write the JSONL event stream, and an optional filter naming one test
    /// or suite (a name, never a regex: see `GuestTestMain.filterPattern(for:)`).
    public static let eventsEnvironmentKey = "OSW_TEST_EVENTS"
    public static let filterEnvironmentKey = "OSW_TEST_FILTER"

    /// Which place in line the build takes for the compiler: only a preview refresh yields to the others.
    public var slotKind: BuildSlot.Kind {
        if case .preview = self { return .preview }
        if self == .warmUp { return .preview }
        return .foreground
    }

    public var isTests: Bool { self == .tests }
    /// A generated `main` takes the app's place, so the app's own entry point is renamed out of its way.
    /// A warm-up compiles the app unchanged, so its entry point keeps its name.
    public var renamesEntryPoint: Bool { self != .app && self != .warmUp }
    /// LastBuild, and the project's "Built #N" line, describe the app alone.
    public var recordsLastBuild: Bool { self == .app }
    /// Whether the build may reuse the last build's executable and leave its own for the next one. Only app builds share one.
    public var mayReuseExecutable: Bool { self == .app }

    /// Whether the build's products (run folder, executable) are deleted once it ends, and it never packages or installs.
    public var isDisposable: Bool { self == .warmUp }

    /// Where this build installs. Tests and previews have their own slots (and data containers), so they never replace
    /// the user's app or touch its data.
    public func bundleID(for appID: String) -> String {
        switch self {
        case .app: appID
        case .tests: Self.testsBundleID(for: appID)
        case .preview: Self.previewBundleID(for: appID)
        case .warmUp: Self.warmUpBundleID(for: appID)
        }
    }

    /// The tests guest installs in its own slot (and data container), so a test run never replaces the user's app or
    /// touches its data.
    public static let testsBundleSuffix = ".appwright-tests"
    public static func testsBundleID(for appID: String) -> String { appID + testsBundleSuffix }
    public static let previewBundleSuffix = ".appwright-preview"
    public static func previewBundleID(for appID: String) -> String { appID + previewBundleSuffix }
    /// Never installed (a warm-up doesn't package), but named so that nothing could mistake it for the app's own slot.
    public static let warmUpBundleSuffix = ".appwright-warmup"
    public static func warmUpBundleID(for appID: String) -> String { appID + warmUpBundleSuffix }
    public static func isTestsBundleID(_ bundleID: String) -> Bool { bundleID.hasSuffix(testsBundleSuffix) }
    public static func isPreviewBundleID(_ bundleID: String) -> Bool { bundleID.hasSuffix(previewBundleSuffix) }
    private static let derivedSuffixes = [testsBundleSuffix, previewBundleSuffix, warmUpBundleSuffix]
    /// Whether `bundleID` is a tests or preview slot. Both run the project's own (guest-writable) code, so neither is
    /// ever trusted for container ownership, and both belong to the project whose app they derive from.
    public static func isDerivedSlot(_ bundleID: String) -> Bool { derivedSuffixes.contains { bundleID.hasSuffix($0) } }
    /// The app's bundle ID for a derived slot; any other ID is its own owner.
    public static func ownerBundleID(of bundleID: String) -> String {
        guard let suffix = derivedSuffixes.first(where: bundleID.hasSuffix) else { return bundleID }
        return String(bundleID.dropLast(suffix.count))
    }

    /// Whether `source` belongs only to a tests build: anything under `Tests/`, and the generated main.
    static func isTestOnly(_ source: URL) -> Bool {
        source.lastPathComponent == testMainFileName || source.deletingLastPathComponent().lastPathComponent == testsFolder
    }

    /// Whether this build compiles `source`.
    func compiles(_ source: URL) -> Bool {
        if source.lastPathComponent == Self.previewMainFileName { return isPreview }
        return isTests || !Self.isTestOnly(source)
    }

    var isPreview: Bool { if case .preview = self { true } else { false } }
}

/// The `main` a tests build adds. Experimental: Swift Testing's ABI v0 entry point is SPI and changes between releases, so it is
/// looked up by name and the run fails closed (exit 2) when it is missing.
///
/// Exit codes of a tests run: 0 every test passed, 1 a test failed, 2 the runner itself failed. A runner failure is
/// written to stderr and, once the event stream is open, as an `appwrightRunnerError` record in it.
public enum GuestTestMain {
    /// Swift Testing matches a filter as a regex anywhere in a test ID (`Module.Suite/test(labels:)/File.swift:1:2`).
    /// The filter is escaped and anchored to whole name components: `evenSplit` selects `evenSplit()` but not
    /// `evenSplit2()`, and `SplitTests` selects that suite and its tests but not `SplitTestsMore`.
    static let filterPatternPrefix = #"(^|[./])"#
    static let filterPatternSuffix = #"(\([^/]*\))?(/|$)"#

    public static func filterPattern(for filter: String) -> String {
        filterPatternPrefix + NSRegularExpression.escapedPattern(for: filter) + filterPatternSuffix
    }

    public static func source() -> String {
        """
        // Generated for a tests build. Do not edit.
        import Foundation

        private typealias __AppwrightCMain = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

        /// RTLD_DEFAULT, not dlopen(nil): under LiveContainer the guest is dlopen'ed, so the main image is LiveProcess.
        private func __appwrightSymbol(_ name: String) -> UnsafeMutableRawPointer? {
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
        }

        private typealias __AppwrightEntryPoint = @convention(thin) @Sendable (
            UnsafeRawBufferPointer?, @escaping @Sendable (UnsafeRawBufferPointer) -> Void) async throws -> Bool

        private final class __AppwrightEventSink: @unchecked Sendable {
            private let lock = NSLock()
            private let handle: FileHandle
            init?(path: String) {
                guard FileManager.default.createFile(atPath: path, contents: nil),
                      let handle = FileHandle(forWritingAtPath: path) else { return nil }
                self.handle = handle
            }
            func write(_ record: UnsafeRawBufferPointer) {
                var line = Data(record)
                line.append(0x0A)
                lock.lock(); defer { lock.unlock() }
                handle.write(line)
            }
            func close() { lock.lock(); defer { lock.unlock() }; try? handle.close() }
        }

        /// A runner failure (exit 2): on stderr, and in the event stream when one is open.
        private func __appwrightFail(_ message: String, sink: __AppwrightEventSink? = nil) -> Int32 {
            FileHandle.standardError.write(Data("test runner: \\(message)\\n".utf8))
            if let sink {
                if let record = try? JSONSerialization.data(withJSONObject: ["kind": "appwrightRunnerError", "message": message]) {
                    record.withUnsafeBytes { sink.write($0) }
                }
                sink.close()
            }
            return 2
        }

        @_cdecl("main")
        public func __appwrightMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32 {
            let env = ProcessInfo.processInfo.environment
            guard let path = env["\(BuildMode.eventsEnvironmentKey)"], !path.isEmpty else {
                // The app's own entry point, renamed by -entry-point-function-name (declaring it here would clash).
                guard let app = __appwrightSymbol("\(BuildMode.appEntryPoint)") else {
                    return __appwrightFail("the app's entry point is missing")
                }
                return unsafeBitCast(app, to: __AppwrightCMain.self)(argc, argv)
            }
            guard let sink = __AppwrightEventSink(path: path) else {
                return __appwrightFail("can't write the test events to \\(path)")
            }
            guard let symbol = __appwrightSymbol("swt_abiv0_getEntryPoint") else {
                return __appwrightFail("tests unavailable: no Swift Testing entry point", sink: sink)
            }
            typealias GetEntryPoint = @convention(c) () -> UnsafeRawPointer
            // swift-testing 6.4.2 ABIEntryPoint.swift: the getter returns the thin function itself, bit-cast to a pointer.
            let entryPoint = unsafeBitCast(unsafeBitCast(symbol, to: GetEntryPoint.self)(), to: __AppwrightEntryPoint.self)
            var config: [String: Any] = ["eventStreamSchemaVersion": "0", "verbosity": 0]
            if let filter = env["\(BuildMode.filterEnvironmentKey)"], !filter.isEmpty {
                // Same pattern as GuestTestMain.filterPattern(for:): the filter is a name, never a regex.
                config["filter"] = [\(String(reflecting: filterPatternPrefix)) + NSRegularExpression.escapedPattern(for: filter)
                    + \(String(reflecting: filterPatternSuffix))]
            }
            let json: Data
            do { json = try JSONSerialization.data(withJSONObject: config) } catch {
                return __appwrightFail("couldn't encode the test configuration: \\(error)", sink: sink)
            }
            Task.detached {
                let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: json.count, alignment: 1)
                json.copyBytes(to: bytes)
                let code: Int32
                do {
                    let passed = try await entryPoint(UnsafeRawBufferPointer(bytes), { sink.write($0) })
                    sink.close()
                    code = passed ? 0 : 1
                } catch {
                    code = __appwrightFail("the test runner failed: \\(error)", sink: sink)
                }
                bytes.deallocate()
                exit(code)
            }
            // The main run loop rather than dispatchMain(): it drains the main queue (@MainActor) and also runs Timers,
            // RunLoop.main work and what UIKit and SwiftUI schedule on it.
            CFRunLoopRun()
            return 2  // not reached: the task above always exits
        }
        """
    }
}
