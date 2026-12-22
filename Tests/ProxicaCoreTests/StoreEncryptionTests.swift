import XCTest
@testable import ProxicaCore

final class StoreEncryptionTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })
    private let otherKey = Data((0..<32).map { UInt8(255 - $0) })

    private func header(_ url: URL) throws -> Data {
        try Data(contentsOf: url).prefix(16)
    }

    private let plaintextHeader = Data("SQLite format 3\u{0}".utf8)

    func testEncryptedStoreRoundTripsAndIsUnreadableWithoutTheKey() throws {
        let home = try FakeHome()
        let url = home.root.appendingPathComponent("e.sqlite")
        var store: MetadataStore? = try MetadataStore(url: url, key: key)
        var meta = MetadataStore.SessionMeta()
        meta.customName = "Secret project"
        try store!.setMeta(meta, for: "claude:x")
        store!.addGeminiRoots(["h": "/Users/u/work/secret"])
        store = nil

        // Nothing on disk is readable: not the header, not the text.
        XCTAssertNotEqual(try header(url), plaintextHeader)
        let bytes = try Data(contentsOf: url)
        XCTAssertNil(bytes.range(of: Data("Secret project".utf8)))
        XCTAssertNil(bytes.range(of: Data("/Users/u/work/secret".utf8)))

        store = try MetadataStore(url: url, key: key)
        XCTAssertEqual(store!.allMeta()["claude:x"], meta)
        XCTAssertEqual(store!.geminiRoots(), ["h": "/Users/u/work/secret"])
        store = nil

        XCTAssertThrowsError(try MetadataStore(url: url, key: otherKey)) { error in
            XCTAssertEqual(error as? MetadataStore.StoreError, .cannotDecrypt)
        }
        XCTAssertThrowsError(try MetadataStore(url: url, key: nil)) { error in
            XCTAssertEqual(error as? MetadataStore.StoreError, .cannotDecrypt)
        }
    }

    func testPlainFileDoesNotOpenWithAKey() throws {
        // No migration: a store from before encryption is not readable as an
        // encrypted one (the app then sets it aside and starts fresh).
        let home = try FakeHome()
        let url = home.root.appendingPathComponent("m.sqlite")
        var store: MetadataStore? = try MetadataStore(url: url)
        try store!.setMeta(MetadataStore.SessionMeta(customName: "Old"), for: "codex:y")
        store = nil
        XCTAssertEqual(try header(url), plaintextHeader)
        XCTAssertThrowsError(try MetadataStore(url: url, key: key)) { error in
            XCTAssertEqual(error as? MetadataStore.StoreError, .cannotDecrypt)
        }
    }

    func testKeyHexIsLowercaseAndComplete() {
        XCTAssertEqual(MetadataStore.hex(Data([0x00, 0x0f, 0xab, 0xff])), "000fabff")
    }
}
