import Foundation
import Testing
@testable import WispadCore

struct NetworkTests {
    @Test func theSessionKeepsNothing() {
        let configuration = Network.session.configuration
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        let live = TextCleaner.sharedSession.configuration
        #expect(live.urlCache == nil && live.httpCookieStorage == nil)
    }

    @Test func tracesOfFormerVersionsAreErasedAndNothingElse() throws {
        let files = FileManager.default
        let library = files.temporaryDirectory.appendingPathComponent("wispad-traces-\(UUID().uuidString)")
        defer { try? files.removeItem(at: library) }
        let caches = library.appendingPathComponent("Caches/org.exemple.app")
        let other = library.appendingPathComponent("Caches/org.exemple.autre")
        try files.createDirectory(at: caches.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createDirectory(at: library.appendingPathComponent("HTTPStorages"), withIntermediateDirectories: true)
        for name in ["Cache.db", "Cache.db-wal", "fsCachedData/reponse", "garde.txt"] {
            try Data("x".utf8).write(to: caches.appendingPathComponent(name))
        }
        try Data("x".utf8).write(to: other.appendingPathComponent("Cache.db"))
        try Data("x".utf8).write(to: library.appendingPathComponent("HTTPStorages/org.exemple.app.binarycookies"))

        #expect(Network.forgetTraces(bundleIDs: ["org.exemple.app", ""], library: library) == 4)
        #expect(try files.contentsOfDirectory(atPath: caches.path) == ["garde.txt"])
        #expect(files.fileExists(atPath: other.appendingPathComponent("Cache.db").path))
        #expect(Network.forgetTraces(bundleIDs: ["org.exemple.app"], library: library) == 0)
        #expect(URLCache.shared.diskCapacity == 0)
    }
}
