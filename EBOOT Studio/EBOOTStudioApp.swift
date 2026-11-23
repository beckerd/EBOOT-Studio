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

    // A file that's being written is finished first. Quitting halfway would
    // leave it broken, and an ISO saved over itself is the only copy.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard SaveActivity.isUnderWay else { return .terminateNow }
        SaveActivity.quitsWhenDone = true
        return .terminateLater
    }
}

// The saves under way, in any window, for the app to wait for before it
// quits.
enum SaveActivity {
    private static var count = 0
    static var quitsWhenDone = false

    static var isUnderWay: Bool { count > 0 }

    static func begin() {
        count += 1
    }

    static func end() {
        count -= 1
        if count == 0, quitsWhenDone {
            quitsWhenDone = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }
}
