// SPDX-License-Identifier: Apache-2.0
// Slice-coverage sample for self-editing a real app (an example app): touches the minimal API of every
// framework that app's edit set and its framework interfaces import, so tracing it pulls their interfaces,
// headers and .tbd files into the SDK slice. Compiled and linked, never run. Each framework has its own
// `#if !OMIT_<FW>` block so its marginal slice cost can be measured.
import SwiftUI
import UIKit
import Observation
import CoreGraphics
import QuartzCore
import CoreLocation
import MapKit
import CoreMotion
import Contacts
import CloudKit
import Darwin
import SQLite3

@Observable final class SEModel { var count = 0 }

func seBounds(_ view: UIView) -> CGRect { view.layer.bounds }
func seDisplayLink(_ target: Any, _ sel: Selector) -> CADisplayLink { CADisplayLink(target: target, selector: sel) }
func seDistance(_ a: CLLocation, _ b: CLLocation) -> CLLocationDistance { a.distance(from: b) }
func seMapRect(_ c: CLLocationCoordinate2D) -> MKMapRect { MKMapRect(origin: MKMapPoint(c), size: MKMapSize(width: 1, height: 1)) }
func seMotion() -> CMMotionManager { CMMotionManager() }
func seContact() -> CNMutableContact { CNMutableContact() }
func seContainer() -> CKContainer { CKContainer(identifier: "iCloud.se") }
func seSQLite(_ path: String) -> Int32 {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    return sqlite3_open(path, &db)
}
func seMonotonic() -> UInt64 { mach_absolute_time() }

#if !OMIT_UIKIT
func seHaptic() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
#endif

#if !OMIT_APPINTENTS
import AppIntents
struct SEIntent: AppIntent {
    static var title: LocalizedStringResource { "Open" }
    func perform() async throws -> some IntentResult { .result() }
}
#endif

#if !OMIT_INTENTS
import Intents
func seDonate(_ activity: NSUserActivity) { activity.isEligibleForSearch = true; _ = INInteraction.self }
#endif

#if !OMIT_STOREKIT
import StoreKit
func seProducts(_ ids: [String]) async throws -> [Product] { try await Product.products(for: ids) }
#endif

#if !OMIT_SAFARISERVICES
import SafariServices
func seSafari(_ url: URL) -> SFSafariViewController { SFSafariViewController(url: url) }
#endif

@main struct SEApp: App {
    var body: some Scene { WindowGroup { Map() } }
}
