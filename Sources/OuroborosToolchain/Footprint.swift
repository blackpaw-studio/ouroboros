// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

/// The process's memory as jetsam sees it (the kernel's footprint ledger), sampled while a toolchain stage runs.
final class FootprintSampler: @unchecked Sendable {
    private let interval: TimeInterval
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var isRunning = false

    init(intervalMs: Double = 5) { interval = intervalMs / 1000 }

    func start() {
        lock.withLock { peak = 0; isRunning = true }
        let thread = Thread { [weak self] in self?.loop() }
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Stops sampling and returns the peak phys_footprint in bytes.
    func stop() -> UInt64 {
        sample()
        return lock.withLock {
            isRunning = false
            return peak
        }
    }

    private func loop() {
        while lock.withLock({ isRunning }) {
            sample()
            Thread.sleep(forTimeInterval: interval)
        }
    }

    private func sample() {
        let footprint = Self.physFootprint()
        lock.withLock { peak = max(peak, footprint) }
    }

    static func physFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// The process's memory as jetsam sees it, for callers outside the toolchain (the simulator E2E records its peak).
public enum ProcessMemory {
    public static var footprintBytes: UInt64 { FootprintSampler.physFootprint() }
}
