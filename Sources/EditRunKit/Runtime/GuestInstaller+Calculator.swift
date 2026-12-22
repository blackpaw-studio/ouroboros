// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What Ouroboros asks about its one calculator.
extension GuestInstaller {
    /// What is installed under `bundleId`, its data, and the untouched builds kept beside it.
    func calculatorState(bundleId: String) throws -> CalculatorInstallation.State {
        guard Self.isSafeBundleId(bundleId) else { throw GuestInstallerError.invalidBundleId }
        let app = applicationsURL.appendingPathComponent("\(bundleId).app", isDirectory: true)
        let installed = try? installed(bundleId: bundleId)
        return CalculatorInstallation.State(
            isInstalled: installed != nil, build: installed?.buildNumber,
            container: ownedDataUUID(bundleId: bundleId, appURL: app).map { dataURL.appendingPathComponent($0, isDirectory: true) },
            pristine: try snapshot(in: pristineRootURL, bundleId: bundleId)?.appURL,
            stepOnePrevious: try snapshot(in: previousRootURL, bundleId: bundleId)?.appURL)
    }

    /// `<root>/Previous`: the build from before the last swap. Only the app before it kept versions wrote it.
    var previousRootURL: URL { root.appendingPathComponent("Previous", isDirectory: true) }

    func removePrevious(bundleId: String) throws {
        try removeSnapshot(previousRootURL.appendingPathComponent("\(bundleId).app", isDirectory: true))
    }
}
