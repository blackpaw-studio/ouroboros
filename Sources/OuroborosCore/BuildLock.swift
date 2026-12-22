// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Lets one build at a time hold the compiler. The toolchain glue passes the lock its other compiler users share.
public protocol BuildLock: Sendable {
    /// True when the caller now holds the lock; false when someone else does. Never waits.
    func tryAcquire() -> Bool
    func release()
}

/// A lock for builds inside this process only.
public final class InProcessBuildLock: BuildLock, @unchecked Sendable {
    private let lock = NSLock()
    private var isHeld = false

    public init() {}

    public func tryAcquire() -> Bool {
        lock.withLock {
            guard !isHeld else { return false }
            isHeld = true
            return true
        }
    }

    public func release() { lock.withLock { isHeld = false } }
}
