// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

/// Loads a library into this process and finds one symbol in it. The library is never closed: its views may still be on
/// screen, so old versions stay loaded until the app restarts.
public enum DynamicLibrary {
    /// `dlopen` with RTLD_NOW | RTLD_LOCAL, then `dlsym`. A failure carries `dlerror()` word for word.
    public static func open(_ path: String, symbol: String) -> Result<UnsafeMutableRawPointer, ReloadMessage> {
        _ = dlerror()   // clear anything an earlier call left
        guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return .failure(lastError("dlopen failed")) }
        guard let address = dlsym(handle, symbol) else { return .failure(lastError("dlsym found no \(symbol)")) }
        return .success(address)
    }

    private static func lastError(_ fallback: String) -> ReloadMessage {
        ReloadMessage(dlerror().map { String(cString: $0) } ?? fallback)
    }
}

/// How the host and a reloaded library pass values, using only the standard library's `Any`, so neither side needs the
/// other's types: the host boxes its input in an `Any`, the library's `ouro_root` reads it and returns a new `Any` box (an
/// `AnyView`), which the host takes and frees.
public enum ReloadHandshake {
    public static let symbol = "ouro_root"
    public typealias Factory = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer

    /// Calls the factory at `entry` with `input` and returns what it made.
    public static func call(_ entry: UnsafeMutableRawPointer, input: Any) -> Any {
        let factory = unsafeBitCast(entry, to: Factory.self)
        let box = UnsafeMutablePointer<Any>.allocate(capacity: 1)
        box.initialize(to: input)
        defer { box.deinitialize(count: 1); box.deallocate() }
        let made = factory(UnsafeMutableRawPointer(box)).assumingMemoryBound(to: Any.self)
        defer { made.deallocate() }
        return made.move()
    }
}
