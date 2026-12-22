// SPDX-License-Identifier: Apache-2.0
#if os(iOS)   // the toolchain and UIKit are iOS only; macOS builds this target empty of them for `swift test`
import AgentKit
import EditRunKit
import Foundation
import UIKit

extension SDKLibrary {
    /// The app's SDK library: the catalog's indexes from the bundle's `SDKIndex`, SDKs downloaded from Apple or imported
    /// from a Mac into `Application Support/SDK`. A port of Ouroboros's `SDKLibrary.live`; deleting an SDK waits for
    /// `lock`. The app has one working copy and it builds with the newest installed SDK, so no SDK is "in use".
    public static func ouroboros(toolchain: OuroborosToolchain, lock: CompilerLock = .shared,
                                   defaults: UserDefaults = .standard) -> SDKLibrary {
        let locator = toolchain.layout.sdks
        let bundleResources = toolchain.layout.resources
        func loader(_ pin: SDKCatalog.Pin) -> SDKIndexLoader {
            let index = bundleResources.appendingPathComponent("SDKIndex/\(pin.resourceName).json")
            return SDKIndexLoader(bundled: FileIndexSource(url: index), remote: nil, pin: pin)
        }
        let gate = lock.gate
        return SDKLibrary(
            catalog: toolchain.catalog, locator: locator, buildPlatform: toolchain.platform,
            defaults: SDKDefaults(storage: defaults, catalog: toolchain.catalog),
            makeInstaller: { pin, session in
                SDKInstaller.live(loader: loader(pin), testingLoader: SDKCatalog.testing(for: pin).map(loader), session: session,
                                  sdkRoot: locator.sdkRoot, toolchain: gate)
            },
            loadSizes: { pin in
                guard let sdk = try? await loader(pin).load() else { return nil }
                var testing: SDKIndex?
                if let testingPin = SDKCatalog.testing(for: pin) { testing = try? await loader(testingPin).load() }
                return SDKSetupModel.Sizes(download: sdk.totals.downloadBytes + (testing?.totals.downloadBytes ?? 0),
                                           installed: sdk.totals.installedBytes + (testing?.totals.installedBytes ?? 0),
                                           xipURL: sdk.xip.url, testingDownload: testing?.totals.downloadBytes ?? 0)
            },
            setIdleTimerDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 },
            testingPin: SDKCatalog.testing)
    }
}
#endif
