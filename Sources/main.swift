import Cocoa

// Single-instance guard for `open -n`; normal `open` hits applicationShouldHandleReopen.
let myBundleID = Bundle.main.bundleIdentifier ?? AGYLocator.bundleIdentifier
let myPid = ProcessInfo.processInfo.processIdentifier
if NSRunningApplication.runningApplications(withBundleIdentifier: myBundleID)
    .contains(where: { $0.processIdentifier != myPid }) {
    DistributedNotificationCenter.default().post(name: NSNotification.Name("\(myBundleID).show"), object: nil)
    Thread.sleep(forTimeInterval: 0.3)
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
