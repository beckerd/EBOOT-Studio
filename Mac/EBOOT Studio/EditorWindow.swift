//
//  EditorWindow.swift
//  EBOOT Studio
//

import SwiftUI
import AppKit

// Keep SwiftUI's own window delegate for all events except the close decision.
// A sheet or an overlay alone cannot intercept the red button or Command-W.
struct EditorWindow: NSViewRepresentable {
    let edited: Bool
    let hasPendingChanges: () -> Bool
    let saving: () -> Bool

    func makeNSView(context: Context) -> Observer { Observer() }

    func updateNSView(_ view: Observer, context: Context) {
        view.edited = edited
        view.guardDelegate.hasPendingChanges = hasPendingChanges
        view.guardDelegate.saving = saving
        view.connect()
    }

    static func dismantleNSView(_ view: Observer, coordinator: ()) {
        view.disconnect()
    }

    final class Observer: NSView {
        let guardDelegate = CloseGuard()
        var edited = false

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            disconnect()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            connect()
        }

        func connect() {
            guard let window else { return }
            if window.delegate !== guardDelegate {
                // SwiftUI may install a replacement view before removing
                // its predecessor. Always retain the original forwarding path.
                if let previous = window.delegate as? CloseGuard {
                    guardDelegate.original = previous.original
                } else {
                    guardDelegate.original = window.delegate
                }
                window.delegate = guardDelegate
            }
            if window.isDocumentEdited != edited { window.isDocumentEdited = edited }
        }

        func disconnect() {
            guard let window, window.delegate === guardDelegate else { return }
            window.delegate = guardDelegate.original
        }
    }
}

@MainActor
final class CloseGuard: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?
    var hasPendingChanges = { false }
    var saving = { false }
    var confirmClose = { CloseGuard.confirmDiscard() }
    private var closing = false

    nonisolated override func responds(to selector: Selector!) -> Bool {
        if super.responds(to: selector) { return true }
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { original?.responds(to: selector) == true }
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { original }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !saving(), original?.windowShouldClose?(sender) ?? true else { return false }
        guard !hasPendingChanges() || confirmClose() else { return false }
        closing = true
        return true
    }

    static func allowQuit(_ app: NSApplication) -> Bool {
        let count = unsavedCount(in: app.windows)
        return count == 0 || confirmDiscard(count: count)
    }

    static func unsavedCount(in windows: [NSWindow]) -> Int {
        windows.compactMap { $0.delegate as? CloseGuard }
            .count { !$0.closing && $0.hasPendingChanges() }
    }

    static func confirmDiscard(count: Int = 1) -> Bool {
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Discard unsaved changes?" : "Discard changes in \(count) windows?"
        alert.informativeText = "Unsaved edits will be lost. Choose Keep Editing to return and save them."
        alert.addButton(withTitle: "Keep Editing").keyEquivalent = "\r"
        let discard = alert.addButton(withTitle: "Discard Changes")
        discard.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
