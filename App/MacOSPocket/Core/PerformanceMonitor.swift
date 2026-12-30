import Foundation
import UIKit
import PocketCore

/// Samples real runtime metrics once per second: render FPS, server update rate, bandwidth,
/// protocol latency, decode time, app CPU and memory footprint, thermal state and battery.
/// With adaptive quality enabled it lowers the update rate under thermal pressure / Low Power Mode.
@MainActor
final class PerformanceMonitor: ObservableObject {
    struct Snapshot {
        var renderFPS: Double = 0
        var serverUpdatesPerSecond: Double = 0
        var downlinkKbps: Double = 0
        var uplinkKbps: Double = 0
        var latencyMs: Double = 0
        var decodeMs: Double = 0
        var cpuPercent: Double = 0
        var memoryMB: Double = 0
        var thermal: ProcessInfo.ThermalState = .nominal
        var lowPower = false
        var battery: Float = -1
        var effectiveMaxFPS: Double = 60
        var framebuffer = ""
    }

    @Published private(set) var snapshot = Snapshot()

    private var timer: Timer?
    private var lastStats: RFBStatistics?
    private var lastTime = Date()
    private var framesRendered = 0
    private weak var client: RFBClient?
    private var requestedFPS: Double = 60
    private var adaptive = true

    func attach(client: RFBClient, requestedFPS: Double, adaptive: Bool) {
        self.client = client
        self.requestedFPS = requestedFPS
        self.adaptive = adaptive
        lastStats = nil
        UIDevice.current.isBatteryMonitoringEnabled = true
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    func detach() {
        timer?.invalidate()
        timer = nil
        client = nil
    }

    func update(requestedFPS: Double, adaptive: Bool) {
        self.requestedFPS = requestedFPS
        self.adaptive = adaptive
    }

    /// Called by the renderer for every presented frame.
    nonisolated func frameRendered() {
        Task { @MainActor in self.framesRendered += 1 }
    }

    private func sample() {
        guard let client else { return }
        let now = Date()
        let dt = max(0.001, now.timeIntervalSince(lastTime))
        let s = client.statistics
        var snap = Snapshot()
        if let last = lastStats {
            snap.serverUpdatesPerSecond = Double(s.framebufferUpdates - last.framebufferUpdates) / dt
            snap.downlinkKbps = Double(s.bytesReceived - last.bytesReceived) * 8 / 1000 / dt
            snap.uplinkKbps = Double(s.bytesSent - last.bytesSent) * 8 / 1000 / dt
        }
        snap.renderFPS = Double(framesRendered) / dt
        snap.latencyMs = s.updateLatency * 1000
        snap.decodeMs = s.decodeTime * 1000
        snap.cpuPercent = Self.appCPUUsage()
        snap.memoryMB = Self.memoryFootprintMB()
        snap.thermal = ProcessInfo.processInfo.thermalState
        snap.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        snap.battery = UIDevice.current.batteryLevel
        snap.framebuffer = "\(client.framebuffer.width)×\(client.framebuffer.height) \(client.pixelFormat.bitsPerPixel)-bit"

        // Adaptive frame pacing (battery / thermal).
        var target = requestedFPS
        if adaptive {
            switch snap.thermal {
            case .serious: target = min(target, 30)
            case .critical: target = min(target, 15)
            default: break
            }
            if snap.lowPower { target = min(target, 30) }
        }
        if client.maxUpdatesPerSecond != target { client.maxUpdatesPerSecond = target }
        snap.effectiveMaxFPS = target

        snapshot = snap
        lastStats = s
        lastTime = now
        framesRendered = 0
    }

    // MARK: Mach metrics

    static func appCPUUsage() -> Double {
        var threads: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
        }
        var total = 0.0
        for i in 0..<Int(count) {
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(THREAD_INFO_MAX)
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) {
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), $0, &infoCount)
                }
            }
            if kr == KERN_SUCCESS && info.flags & TH_FLAGS_IDLE == 0 {
                total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
            }
        }
        return total
    }

    static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
