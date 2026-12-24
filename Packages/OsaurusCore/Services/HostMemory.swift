//
//  HostMemory.swift
//  osaurus
//
//  How much memory this Mac could hand out without swapping, read from the
//  kernel's page counts. Shared by the system monitor's gauge and the launch
//  prewarms.
//

import Darwin
import Foundation

enum HostMemory {
    /// Host capacity available without swapping non-purgeable anonymous state.
    /// Includes file-backed pages on either active or inactive queues. This is
    /// an estimate of reclaimable capacity.
    static func availableMemoryBytes() -> Int64 {
        sampledAvailableMemoryBytes() ?? 0
    }

    /// Preserve failure separately from a successful zero-headroom sample.
    static func sampledAvailableMemoryBytes() -> Int64? {
        var vmInfo = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        )
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let kr = withUnsafeMutablePointer(to: &vmInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        var rawPage: vm_size_t = 0
        guard host_page_size(host, &rawPage) == KERN_SUCCESS, rawPage > 0 else { return nil }
        return reclaimableMemoryBytes(
            physicalBytes: Int64(ProcessInfo.processInfo.physicalMemory),
            pageSize: Int64(rawPage),
            freePages: Int64(vmInfo.free_count),
            fileBackedPages: Int64(vmInfo.external_page_count),
            purgeablePages: Int64(vmInfo.purgeable_count),
            speculativePages: Int64(vmInfo.speculative_count)
        )
    }

    /// Count the reclaimable page classes directly. HOST_VM_INFO64's free
    /// count includes speculative pages, which are also file-backed: subtract
    /// that overlap once. Purgeable pages are unwired anonymous pages, separate
    /// from file-backed pages. Inactive anonymous pages are not free capacity.
    ///
    /// Deriving this as physical - wired - compressed - internal can report
    /// zero on hosts whose internal aggregate exceeds physical RAM. Neither
    /// queue totals nor a guessed scale factor repair that aggregate.
    /// Malformed/overflowing snapshots retain the existing zero-capacity result.
    static func reclaimableMemoryBytes(
        physicalBytes: Int64,
        pageSize: Int64,
        freePages: Int64,
        fileBackedPages: Int64,
        purgeablePages: Int64,
        speculativePages: Int64
    ) -> Int64 {
        guard physicalBytes > 0, pageSize > 0,
            freePages >= 0, fileBackedPages >= 0, purgeablePages >= 0,
            speculativePages >= 0,
            speculativePages <= freePages,
            speculativePages <= fileBackedPages
        else { return 0 }
        let (first, overflow1) = (freePages - speculativePages)
            .addingReportingOverflow(fileBackedPages)
        let (availablePages, overflow2) = first.addingReportingOverflow(purgeablePages)
        let (availableBytes, overflow3) = availablePages.multipliedReportingOverflow(by: pageSize)
        guard !overflow1, !overflow2, !overflow3, availableBytes <= physicalBytes else { return 0 }
        return availableBytes
    }
}
