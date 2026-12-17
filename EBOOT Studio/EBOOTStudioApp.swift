//
//  EBOOTStudioApp.swift
//  EBOOT Studio
//
//  Created by David Becker on 7/7/26.
//

import SwiftUI

@main
struct EBOOTStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        // No title bar: the content runs to the top of the window, with only
        // the traffic lights over it.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 640, height: 700)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // The app is its window: closing the last one quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let deferred = SaveActivity.deferQuitIfBusy {
            sender.reply(toApplicationShouldTerminate: CloseGuard.allowQuit(sender))
        }
        if deferred { return .terminateLater }
        return CloseGuard.allowQuit(sender) ? .terminateNow : .terminateCancel
    }
}
