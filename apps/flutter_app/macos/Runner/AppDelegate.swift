import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let reply = super.applicationShouldTerminate(sender)
    guard reply == .terminateNow else { return reply }
    let finishing = (mainFlutterWindow as? MainFlutterWindow)?.finishPlayback {
      sender.reply(toApplicationShouldTerminate: true)
    } ?? false
    return finishing ? .terminateLater : .terminateNow
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
