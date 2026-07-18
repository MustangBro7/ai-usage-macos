import AppKit
import AIUsageCore
import Darwin
import Foundation

if CommandLine.arguments.dropFirst().contains("--diagnose") {
    Task {
        await Diagnose.run()
        exit(EXIT_SUCCESS)
    }
    dispatchMain()
} else {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.run()
}
