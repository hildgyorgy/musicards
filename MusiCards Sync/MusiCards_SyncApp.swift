import AppKit
import SwiftUI

@main
struct MusiCards_SyncApp: App {
    @NSApplicationDelegateAdaptor(SyncApplicationDelegate.self) private var appDelegate

    var body: some Scene {
        Window("MusiCards Sync", id: "sync") {
            if !HostedTestProcess.isRunning {
                ContentView(model: appDelegate.model)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(HostedTestProcess.isRunning ? .suppressed : .automatic)
    }
}

@MainActor
final class SyncApplicationDelegate: NSObject, NSApplicationDelegate {
    lazy var model = SyncViewModel()
    private var isConfirmingQuit = false
    private var isWaitingToQuit = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if HostedTestProcess.isRunning { return .terminateNow }
        if isWaitingToQuit { return .terminateLater }
        if isConfirmingQuit { return .terminateCancel }
        guard model.hasWorkToFinish else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "Stop the current operation and quit?"
        alert.informativeText = "MusiCards Sync will wait for its processes to stop before quitting."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Stop and Quit")
        isConfirmingQuit = true
        let response = alert.runModal()
        isConfirmingQuit = false
        guard response == .alertSecondButtonReturn else { return .terminateCancel }

        isWaitingToQuit = true
        Task {
            await model.stopAndWaitForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
