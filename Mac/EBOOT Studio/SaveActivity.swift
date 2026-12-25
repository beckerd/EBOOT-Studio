//
//  SaveActivity.swift
//  EBOOT Studio
//

// Editor saves and PSX conversions in every window share the same quit
// barrier. A cancelled writer is still active until its draft is cleaned up.
@MainActor
enum SaveActivity {
    private static var count = 0
    private static var pendingQuit: (() -> Void)?

    static func begin() {
        count += 1
    }

    static func deferQuitIfBusy(_ reply: @escaping () -> Void) -> Bool {
        guard count > 0 else { return false }
        pendingQuit = reply
        return true
    }

    static func end() {
        count -= 1
        guard count == 0 else { return }
        let reply = pendingQuit
        pendingQuit = nil
        reply?()
    }
}
