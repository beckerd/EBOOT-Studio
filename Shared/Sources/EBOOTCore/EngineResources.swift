//
//  EngineResources.swift
//  EBOOT Studio
//

import Foundation

// The Mac app and its tests compile these files directly and carry the
// resources themselves. Built as a package, the engine brings its own.
nonisolated enum EngineResources {
    private final class Marker {}

    static func url(_ name: String, _ type: String) -> URL? {
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: name, withExtension: type)
        #else
        return Bundle(for: Marker.self).url(forResource: name, withExtension: type)
        #endif
    }
}
