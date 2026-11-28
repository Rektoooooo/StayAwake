import Foundation

// Shared by the app and the stayawake-led helper: where the helper lives, the
// contract between them, and the SMC key it drives.
//
// The MagSafe LED is SMC key ACLC, one byte. 0x00 hands it back to macOS
// (orange while charging, green once charged or held at a charge limit);
// other values override it until the SMC or macOS rewrites it, which they do
// on every charger reconnect, sleep and charge-state change. Only root may
// write it.
enum MagSafeLED {
    /// Root-owned, so nothing running as the user can swap the binary that
    /// sudo runs as root. Installed there by Setup, never run from the bundle.
    static let helperPath = "/Library/PrivilegedHelperTools/stayawake-led"

    /// Bumped whenever the helper's behaviour changes, so Setup reinstalls
    /// it. Setup compares it with the installed helper's `version` output;
    /// comparing bytes would not do, since signing timestamps every build and
    /// would ask for the admin password after every update.
    static let helperVersion = "3"

    static let key = SMCConnection.fourCC("ACLC")

    enum Value: UInt8 {
        case system = 0x00, off = 0x01, green = 0x03, orange = 0x04
    }
}
