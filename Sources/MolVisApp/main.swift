import AppKit

// SwiftPM builds a plain executable without a nib or Info.plist. With `@main` on the delegate,
// AppKit would start without ever assigning it, no delegate method would run, and headless
// invocations would hang. So assign the delegate here, then start the application.
let delegate = App()
NSApplication.shared.delegate = delegate
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
