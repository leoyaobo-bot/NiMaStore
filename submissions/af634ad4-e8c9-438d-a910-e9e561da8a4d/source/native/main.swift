import Darwin
import Foundation
import IOKit.pwr_mgt

// Happy Horse owns the menu and permission prompt; this process owns the assertion.
func runWorker() -> Int32 {
    var assertions: [IOPMAssertionID] = []
    defer { assertions.forEach { IOPMAssertionRelease($0) } }

    // Match the legacy worker: keep both the system and display awake.
    for type in [kIOPMAssertionTypePreventUserIdleSystemSleep,
                 kIOPMAssertionTypePreventUserIdleDisplaySleep] {
        var assertion = IOPMAssertionID()
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Happy Horse Keep Awake" as CFString,
            &assertion
        )
        guard result == kIOReturnSuccess else {
            fputs("Could not prevent idle system or display sleep.\n", stderr)
            return 1
        }
        assertions.append(assertion)
    }

    // Signal ready only after the actual power assertion has been acquired.
    var byte = UInt8(ascii: "R")
    var written: Int
    repeat {
        written = write(STDOUT_FILENO, &byte, 1)
    } while written < 0 && errno == EINTR
    guard written == 1 else { return 1 }

    // The host closes stdin when switched off, disabled, revoked, or removed.
    while true {
        let count = read(STDIN_FILENO, &byte, 1)
        if count == 0 { return 0 }
        if count < 0 && errno != EINTR { return 1 }
    }
}

exit(runWorker())
