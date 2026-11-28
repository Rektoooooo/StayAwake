import Foundation

/// The app's side of the MagSafe light: keeps one `sudo -n stayawake-led
/// blink` running while the LED should blink, and stops it by closing its
/// stdin. The helper hands the LED back to macOS on that end of input, which
/// the kernel also delivers if this app crashes, so a dead app can never
/// leave the light blinking.
@MainActor
final class MagSafeLight {
    /// When the light blinks at all. `defaults write cz.sebastiankucera.stayawake
    /// magSafeBlink always` (or off, lidClosed).
    enum Mode: String {
        case off, lidClosed, always
    }

    static var mode: Mode {
        Mode(rawValue: UserDefaults.standard.string(forKey: "magSafeBlink") ?? "") ?? .lidClosed
    }

    private var helper: Process?
    private var input: Pipe?
    /// Set when the helper could not start or died on its own: no sudoers
    /// rule, a stale helper, an SMC that refused. Without it a missing rule
    /// would spawn sudo on every tick. Cleared when setup changes.
    private var unavailable = false

    func set(blinking: Bool) {
        blinking ? start() : stop()
    }

    func setupChanged() {
        unavailable = false
    }

    private func start() {
        guard helper == nil, !unavailable else { return }
        guard FileManager.default.isExecutableFile(atPath: MagSafeLED.helperPath) else {
            unavailable = true
            return
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments = ["-n", MagSafeLED.helperPath, "blink"]
        let pipe = Pipe()
        task.standardInput = pipe
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { [weak self] finished in
            Task { @MainActor in self?.exited(finished) }
        }
        do {
            try task.run()
        } catch {
            unavailable = true
            return
        }
        helper = task
        input = pipe
    }

    private func stop() {
        guard helper != nil else { return }
        try? input?.fileHandleForWriting.close()
        helper = nil
        input = nil
    }

    private func exited(_ task: Process) {
        // One we stopped ourselves has already been forgotten.
        guard task === helper else { return }
        helper = nil
        input = nil
        unavailable = true
    }
}
