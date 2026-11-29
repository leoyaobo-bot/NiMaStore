import Darwin
import IOKit.pwr_mgt
import Foundation

var assertion = IOPMAssertionID()
guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                  IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                  "Independent focus session" as CFString, &assertion) == kIOReturnSuccess else { exit(1) }
var ready = UInt8(ascii: "R")
guard write(STDOUT_FILENO, &ready, 1) == 1 else { exit(1) }
var control = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
_ = poll(&control, 1, 25 * 60 * 1000)
IOPMAssertionRelease(assertion)
