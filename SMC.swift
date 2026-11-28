import Foundation
import IOKit

/// The AppleSMC user client: the key table every temperature and battery
/// utility reads. Reads need no privileges. Writes need root (the kernel
/// answers kIOReturnNotPrivileged otherwise), which is why only the
/// stayawake-led helper ever writes, and only the MagSafe LED key.
final class SMCConnection {
    struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var attributes: UInt8 = 0
    }

    // Wire layout of SMCKeyData_t, 80 bytes. Field order and sizes matter.
    private struct Version {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }
    private struct Limits {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0
    }
    private struct Param {
        var key: UInt32 = 0
        var version = Version()
        var limits = Limits()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var selector: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private enum Selector: UInt8 {
        case readKey = 5, writeKey = 6, keyFromIndex = 8, keyInfo = 9
    }

    private let connection: io_connect_t

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        var connection: io_connect_t = 0
        let opened = IOServiceOpen(service, mach_task_self_, 0, &connection)
        IOObjectRelease(service)
        guard opened == kIOReturnSuccess else { return nil }
        self.connection = connection
    }

    deinit {
        IOServiceClose(connection)
    }

    /// How many keys the table holds, for walking it with `key(at:)`.
    var keyCount: UInt32? {
        let count = Self.fourCC("#KEY")
        guard let info = info(count), let raw = read(count, info), raw.count >= 4 else { return nil }
        return UInt32(raw[0]) << 24 | UInt32(raw[1]) << 16 | UInt32(raw[2]) << 8 | UInt32(raw[3])
    }

    func key(at index: UInt32) -> UInt32? {
        var param = Param()
        param.selector = Selector.keyFromIndex.rawValue
        param.index = index
        return call(&param)?.key
    }

    func info(_ key: UInt32) -> KeyInfo? {
        var param = Param()
        param.key = key
        param.selector = Selector.keyInfo.rawValue
        return call(&param)?.keyInfo
    }

    func read(_ key: UInt32, _ info: KeyInfo) -> [UInt8]? {
        var param = Param()
        param.key = key
        param.keyInfo = info
        param.selector = Selector.readKey.rawValue
        guard let out = call(&param) else { return nil }
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(Int(info.dataSize))) }
    }

    /// Root only. Bytes beyond the key's declared size are ignored.
    @discardableResult
    func write(_ key: UInt32, _ info: KeyInfo, _ bytes: [UInt8]) -> Bool {
        var param = Param()
        param.key = key
        param.keyInfo = info
        param.selector = Selector.writeKey.rawValue
        withUnsafeMutableBytes(of: &param.bytes) { buffer in
            for (index, byte) in bytes.prefix(min(Int(info.dataSize), buffer.count)).enumerated() {
                buffer[index] = byte
            }
        }
        return call(&param) != nil
    }

    private func call(_ input: inout Param) -> Param? {
        var output = Param()
        var size = MemoryLayout<Param>.size
        let status = IOConnectCallStructMethod(
            connection, 2, &input, MemoryLayout<Param>.size, &output, &size)
        return status == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func string(_ code: UInt32) -> String {
        let bytes = [UInt8(code >> 24), UInt8(code >> 16 & 0xff), UInt8(code >> 8 & 0xff), UInt8(code & 0xff)]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
