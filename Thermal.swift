import Foundation
import IOKit

// The thermal guard's two inputs.
//
// The decision rides ProcessInfo.thermalState, the public signal macOS itself
// throttles on: nominal, fair, serious, critical. It needs no privileges, it
// moves only when the pressure genuinely moves (a single hot second cannot
// flap the sleep flag), and it means the same thing on every Mac, which no
// raw degree figure does. The degree figure is for the panel: read from the
// SMC the way every temperature utility does, through the AppleSMC user
// client, no root needed.

extension ProcessInfo.ThermalState {
    var label: String {
        switch self {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

/// CPU die temperatures from the SMC.
///
/// Sensor keys differ by chip: Apple Silicon publishes per-core sensors under
/// Tp (M1, M2) and Te/Tf (M3, M4); Intel Macs under TC. The set is discovered
/// once by walking the key table, after which every read is one IOKit call
/// per sensor. The figure reported is the hottest sensor: for "is it
/// overheating" an average hides exactly the number that matters.
final class SMCTemperature: @unchecked Sendable {
    private struct Sensor {
        let key: UInt32
        let info: SMCConnection.KeyInfo
    }

    private static let float32 = SMCConnection.fourCC("flt ")
    private static let fixed78 = SMCConnection.fourCC("sp78")
    private static let appleSiliconPrefixes = ["Tp", "Te", "Tf"]
    private static let intelPrefixes = ["TC"]

    private let smc: SMCConnection
    private let sensors: [Sensor]

    init?() {
        guard let smc = SMCConnection() else { return nil }
        let sensors = Self.discover(smc)
        guard !sensors.isEmpty else { return nil }
        self.smc = smc
        self.sensors = sensors
    }

    /// Hottest CPU sensor in °C, nil if nothing read sanely.
    func hottestCPU() -> Double? {
        sensors.compactMap { Self.read(smc, $0) }
            .filter { (1..<125).contains($0) }
            .max()
    }

    // MARK: - Discovery

    /// Walks the whole key table once. A couple of thousand calls, so callers
    /// run this off the main thread.
    private static func discover(_ smc: SMCConnection) -> [Sensor] {
        guard let count = smc.keyCount else { return [] }

        var appleSilicon: [Sensor] = []
        var intel: [Sensor] = []
        for index in 0..<count {
            guard let key = smc.key(at: index) else { continue }
            let name = SMCConnection.string(key)
            let isAppleSilicon = appleSiliconPrefixes.contains { name.hasPrefix($0) }
            let isIntel = intelPrefixes.contains { name.hasPrefix($0) }
            guard isAppleSilicon || isIntel,
                  let info = smc.info(key),
                  info.dataType == float32 && info.dataSize == 4
                    || info.dataType == fixed78 && info.dataSize == 2
            else { continue }
            let sensor = Sensor(key: key, info: info)
            if isAppleSilicon { appleSilicon.append(sensor) } else { intel.append(sensor) }
        }
        // A chip family publishes one set or the other; mixing them would let
        // an unrelated TC* sensor on Apple Silicon masquerade as a core.
        return appleSilicon.isEmpty ? intel : appleSilicon
    }

    private static func read(_ smc: SMCConnection, _ sensor: Sensor) -> Double? {
        guard let bytes = smc.read(sensor.key, sensor.info) else { return nil }
        switch sensor.info.dataType {
        case float32:
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case fixed78:
            // Signed 8.7 fixed point, big-endian: the Intel SMC's temperature type.
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            return Double(raw) / 256
        default:
            return nil
        }
    }
}
