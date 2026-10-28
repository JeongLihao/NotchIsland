import Foundation
import Darwin

/// 展开时才采样 CPU、内存、网速，收起后停止
@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var cpu: Double = 0
    @Published private(set) var memUsed: UInt64 = 0
    @Published private(set) var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var downRate: Double = 0
    @Published private(set) var upRate: Double = 0

    private var timer: Timer?
    private var lastTicks: (UInt32, UInt32, UInt32, UInt32)?
    private var lastNet: [String: (UInt32, UInt32)] = [:]
    private var lastNetTime: Date?

    func setActive(_ active: Bool) {
        timer?.invalidate()
        timer = nil
        guard active else { return }
        // CPU 和网速要两次采样才能算出差值：先取基准，0.5 秒后出第一个数，之后每秒一次
        lastTicks = nil
        lastNet = [:]
        lastNetTime = nil
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sample()
                self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sample() }
                }
            }
        }
    }

    private func sample() {
        if let value = sampleCPU() { cpu = value }
        if let value = sampleMemory() { memUsed = value }
        sampleNetwork()
    }

    private func sampleCPU() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        // 顺序：user, system, idle, nice
        let t = info.cpu_ticks
        defer { lastTicks = t }
        guard let l = lastTicks else { return nil }
        let busy = Double(t.0 &- l.0) + Double(t.1 &- l.1) + Double(t.3 &- l.3)
        let total = busy + Double(t.2 &- l.2)
        return total > 0 ? busy / total : nil
    }

    /// 和活动监视器的「已使用内存」口径一致：App 内存 + 联动 + 压缩
    private func sampleMemory() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let pages = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
            + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return UInt64(max(0, pages)) * UInt64(vm_kernel_page_size)
    }

    /// 只统计 en* 物理网卡，避免代理 / VPN 的 utun 把流量算两遍
    private func sampleNetwork() {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return }
        defer { freeifaddrs(ifap) }

        var current: [String: (UInt32, UInt32)] = [:]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (d.ifi_ibytes, d.ifi_obytes)
        }

        let now = Date()
        if let lastTime = lastNetTime {
            let elapsed = now.timeIntervalSince(lastTime)
            var down: UInt64 = 0, up: UInt64 = 0
            for (name, value) in current {
                guard let old = lastNet[name] else { continue }
                // 计数器是 32 位，用溢出减法处理回绕
                down += UInt64(value.0 &- old.0)
                up += UInt64(value.1 &- old.1)
            }
            if elapsed > 0 {
                downRate = Double(down) / elapsed
                upRate = Double(up) / elapsed
            }
        }
        lastNet = current
        lastNetTime = now
    }
}
