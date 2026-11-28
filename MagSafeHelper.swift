import Foundation
import IOKit.ps

// `stayawake-led <blink|reset|version>`, run as root through a sudoers rule
// that grants exactly `blink` and `reset`.
//
// blink: alternates the MagSafe LED between its charge colour and off, one
// second each, until told to stop. The colour follows the rule macOS itself
// applies: orange while the battery is actually charging, green on power
// otherwise, which covers both full and held at a charge limit. So the blink
// adds "agents are working" without changing what the colour says. Every
// tick rewrites the key, which is what survives the SMC and macOS rewriting
// it on their own.
//
// It cannot just hand the lit half back to macOS (0x00): the system only
// reapplies its colour every few seconds, so that "blink" came out as a
// short flash every four seconds or so.
//
// The app says stop by closing this process's stdin. A crashed or killed app
// closes it too, as does anything that orphans this process, so the LED can
// never be left blinking for work that is over. Every way out hands the LED
// back to macOS first.
@main
struct MagSafeHelper {
    static func main() {
        switch CommandLine.arguments.dropFirst().first {
        case "version":
            print(MagSafeLED.helperVersion)
            exit(0)
        case "reset":
            guard let led = LED() else { exit(1) }
            exit(led.set(.system) ? 0 : 1)
        case "blink":
            blink()
        default:
            FileHandle.standardError.write(Data("usage: stayawake-led blink|reset|version\n".utf8))
            exit(64)
        }
    }

    private static func blink() -> Never {
        // Not root, or no such key: exit at once, so the app stops asking
        // rather than respawning a helper that can never work.
        guard let led = LED(), led.set(.system) else { exit(1) }

        let queue = DispatchQueue(label: "stayawake-led")
        var sources: [DispatchSourceProtocol] = []

        func stop() -> Never {
            led.set(.system)
            exit(0)
        }

        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { stop() }
            source.resume()
            sources.append(source)
        }

        // stdin carries nothing; its end is the stop signal.
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
        input.setEventHandler {
            var scratch = [UInt8](repeating: 0, count: 64)
            if read(STDIN_FILENO, &scratch, scratch.count) <= 0 { stop() }
        }
        input.resume()
        sources.append(input)

        var lit = false
        let ticker = DispatchSource.makeTimerSource(queue: queue)
        ticker.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(50))
        ticker.setEventHandler {
            // Reparented to launchd: whatever started this is gone.
            if getppid() == 1 { stop() }
            guard let colour = chargeColour() else {
                // On battery the LED is unpowered; leave the key to macOS.
                led.set(.system)
                return
            }
            lit.toggle()
            led.set(lit ? colour : .off)
        }
        ticker.resume()
        sources.append(ticker)

        withExtendedLifetime(sources) { dispatchMain() }
    }

    /// Orange while charging, green on power otherwise: what macOS shows,
    /// including green at a charge limit. nil on battery, where the LED is
    /// dark whatever the key says.
    private static func chargeColour() -> MagSafeLED.Value? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? == kIOPSACPowerValue
        else { return nil }
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let charging = sources.contains {
            let description = IOPSGetPowerSourceDescription(snapshot, $0)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
                && (description?[kIOPSIsChargingKey] as? NSNumber)?.boolValue == true
        }
        return charging ? .orange : .green
    }
}

/// The one key this helper ever writes.
private struct LED {
    let smc: SMCConnection
    let info: SMCConnection.KeyInfo

    init?() {
        guard let smc = SMCConnection(), let info = smc.info(MagSafeLED.key) else { return nil }
        self.smc = smc
        self.info = info
    }

    @discardableResult
    func set(_ value: MagSafeLED.Value) -> Bool {
        smc.write(MagSafeLED.key, info, [value.rawValue])
    }
}
