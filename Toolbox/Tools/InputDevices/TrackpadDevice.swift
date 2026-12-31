import Foundation
import IOKit

/// 偏好用稳定标识，触点用 Multitouch ID，点击则用本次连接的 HID 服务编号。
struct TrackpadDevice: Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    let touchID: UInt64
    let senderIDs: Set<UInt64>
    /// 感应面的宽和高，单位毫米。读不到时按妙控板算。
    var surface = SIMD2<Float>(156, 110)

    static func connected() -> [Self] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [Self] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> CFTypeRef? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }
            // 妙控鼠标也会出现在 AppleMultitouchDevice 里。
            guard property("HIDPointerAccelerationType") as? String == "HIDTrackpadAcceleration",
                  let touchID = (property("Multitouch ID") as? NSNumber)?.uint64Value, touchID != 0
            else { continue }
            let builtIn = property("MT Built-In") as? Bool == true
            let serial = (property("SerialNumber") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let id: String
            if builtIn {
                id = "built-in"
            } else if let serial, serial.contains(where: { !"0-:".contains($0) }) {
                id = "serial/\(serial)"
            } else {
                id = "multitouch/\(touchID)"
            }
            let product = (property("Product") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = builtIn ? String(localized: "内建触控板") : (product.isEmpty ? String(localized: "外接妙控板") : product)
            var device = Self(id: id, name: name, touchID: touchID, senderIDs: senderIDs(of: service))
            // 系统以百分之一毫米为单位。
            if let width = (property("Sensor Surface Width") as? NSNumber)?.floatValue, width > 0,
               let height = (property("Sensor Surface Height") as? NSNumber)?.floatValue, height > 0 {
                device.surface = SIMD2(width, height) / 100
            }
            result.append(device)
        }
        var seen: Set<String> = []
        let list = result.sorted { $0.id < $1.id }.filter { seen.insert($0.id).inserted }
        return list.map { device in
            var display = device
            if list.filter({ $0.name == device.name }).count > 1 {
                display.name = String(localized: "\(device.name)（\(String(device.id.suffix(4)))）")
            }
            return display
        }
    }

    // 不同连接方式可能指向触控板服务、驱动或其 HID 设备，绝不追溯到共享总线。
    private static func senderIDs(of service: io_service_t) -> Set<UInt64> {
        var ids = Set<UInt64>()
        var current = service
        defer { if current != service { IOObjectRelease(current) } }
        for _ in 0..<4 {
            var value: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(current, &value) == KERN_SUCCESS { ids.insert(value) }
            if IOObjectConformsTo(current, "IOHIDDevice") != 0 { break }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            if current != service { IOObjectRelease(current) }
            current = parent
        }
        return ids
    }
}
