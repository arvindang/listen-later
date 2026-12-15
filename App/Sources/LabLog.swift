import Foundation
import UIKit

/// One JSON object per line in Documents/lab.jsonl, so results can be pulled off the phone.
@MainActor
final class LabLog {
    static let shared = LabLog()
    let url = URL.documentsDirectory.appending(path: "lab.jsonl")

    func write(_ event: String, _ fields: [String: Any] = [:]) {
        var row = fields
        row["event"] = event
        row["at"] = Date.now.ISO8601Format(.iso8601(timeZone: .current, includingFractionalSeconds: true))
        row["thermal"] = Self.thermal
        row["memoryMB"] = Self.memoryMB
        row["app"] = switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
        guard var data = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) else { return }
        data.append(0x0A)
        print(String(decoding: data, as: UTF8.self), terminator: "")
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .noFileProtection)
        }
    }

    static var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "normal"
        case .fair: "warm"
        case .serious: "hot"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    static var memoryMB: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}
