import Foundation

/// Memory figures shown in Settings, to tell a slow disk from a Mac that is out of memory.
enum SystemInfo {
    static func memoryText() -> String {
        let gb = 1_073_741_824.0
        let ram = Double(ProcessInfo.processInfo.physicalMemory) / gb

        // This app's memory.
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        let app = kr == KERN_SUCCESS ? Double(info.resident_size) / gb : 0

        // Free memory (free + inactive pages).
        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let vr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        let page = Double(vm_kernel_page_size)
        let free = vr == KERN_SUCCESS ? Double(UInt64(vm.free_count) + UInt64(vm.inactive_count)) * page / gb : 0

        // Swap in use.
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let swapUsed = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? Double(swap.xsu_used) / gb : 0

        return String(format: "Memory: Mac %.0f GB, free %.1f GB, swap %.1f GB, Capture %.1f GB", ram, free, swapUsed, app)
    }
}
