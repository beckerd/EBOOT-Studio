//
//  EBOOTStudioApp.swift
//  EBOOT Studio
//
//  Created by David Becker on 7/7/26.
//

import SwiftUI

@main
struct EBOOTStudioApp: App {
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
