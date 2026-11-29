import XCTest
@testable import DiehaoManager

final class ManagerCoreTests: XCTestCase {
    func testCookieValidationMatchesOriginalDomainsAndFormats() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let source = """
        [{"name":"first","value":"1","path":"/","domain":"muse.ai"},
         {"name":"second","value":"2","path":"/","domain":".META.COM","secure":true,"sameSite":"none"}]
        """
        let muse = try ManagerCookieCodec.parse(source, provider: "muse", now: now)
        XCTAssertEqual(muse.map(\.host), ["muse.ai", "meta.com"])
        XCTAssertEqual(muse.last?.sameSite, "None")
        XCTAssertThrowsError(try ManagerCookieCodec.parse(source, provider: "hark", now: now))
        XCTAssertThrowsError(try ManagerCookieCodec.parse("first=1; first=2", provider: "muse", now: now))
        let netscape = "#HttpOnly_.muse.ai\tTRUE\t/\tTRUE\t1700000001\tfixture\t1"
        XCTAssertTrue(try XCTUnwrap(ManagerCookieCodec.parse(netscape, provider: "muse", now: now).first).httpOnly)
        let (export, count, skipped) = try ManagerCookieCodec.prepareExport(source, provider: "muse", now: now)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(skipped, 0)
        XCTAssertEqual(try ManagerCookieCodec.parse(export, provider: "muse", now: now).map(\.key), muse.map(\.key))
    }

    func testSwiftSnapshotReadsLegacyStoreWithoutExposingProxyReference() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = "8915f479-4e7e-42b3-b313-83430010883d"
        let data = Data("""
            {"accounts":[{"id":"\(id)","name":"Fixture","auth_state":"authenticated",
              "hasUnreadReply":true,"proxy":{"enabled":true,"credentialRef":"private-reference"}}],
             "lastOpened":"\(id)","pending_cleanup":[]}
            """.utf8)
        let file = folder.appending(path: "accounts.json")
        try data.write(to: file)
        let snapshot = try ManagerSnapshot.load(from: file).payload
        let row = try XCTUnwrap((snapshot["accounts"] as? [[String: Any]])?.first)
        XCTAssertEqual(row["providerId"] as? String, "muse")
        XCTAssertEqual(row["hasUnreadReply"] as? Bool, true)
        XCTAssertEqual((row["proxy"] as? [String: Any])?["enabled"] as? Bool, true)
        XCTAssertNil((row["proxy"] as? [String: Any])?["credentialRef"])
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    // Fixed salt and nonce in test vectors only. Production uses SecRandomCopyBytes.
    func testOriginalEncryptedBackupVersions() throws {
        let metadata = "TUFBTUJBSzEAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRob27JPOHOK4DWyWHhAJhw08zfyJJAyersvc0hlXo+lgpDzkispiMjeN3a5HbV9PHe8MPkggrlS60cUTjcfGhZQYUl09k+QPUiGZBcY9oFhNGpjZN1FC5ZCr7tvgbLZjD9X6/0+Z24MYCscYtE0b6lcR+th4wFoSk3MaNL0o1UTS0xSgqQebEFlFNkkgUMlEZx5I9GrTNLrII4puVhpA75WSW8gdN3Wf9mL5x8jPp3l3UIncH7hjDCi7F2UJIEOG4IA4hxIOFoTMpV0QZWItja3D9busoy7XOC1p15mM1VfxW/pyHPhw2N0tyHdXEEzqqOTx80KALMQpvkzYlDlQBBRsv8PBctIC9QEY/HbA43YUXdp7ttPqvHZ"
        let withCookies = "TUFBTUJBSzIAAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRob27JPOHOK4DWyWHhAJhw08zfyJJAyersvc0hlXo+lgpDzkispiMjeN3a5HbV9PHe8MPkggrlS60cUTjcfGhZQYUl09k+QPUiGZBcY9oFhNGpjZN1FC5ZCr7tvgbLZjD9X6/0+Z24MYCscYtE0b6lcR+th4wFoSk3MaNL0o1UTS0xSgqQebEFlFNkkgUMlEZx5I9GrTNLrII4puVhpA75WSW8gdN3Wf9mL5x8jPp3l3UIncH7hjDCi7F2UJIEOG4IA4hxIOFoTMpV0QZWItja3D9busoy7XOC1p15mM1VfxW/pyHPhw2N0tyHdXEEzqqOTx80KALMQpvkzYlDlQBBRsv8PBctIC4XPMN2q7phc4YKNXf4p0WGH2YwotPErC5pSlZjKpVAvqVYd2PropEIXKfLN7yO/uO8cppC16wI4/26DQtItMhdEvJ/9dQB465HgNo/s2JHyQSLOp5OxxEI8uPEuOh8vERjEHDdP+u4Y+RH2aQ5x3buve8faefV6u34lDfIPo9J8i7RqGXlfRpiuAOx9NoWbtJTbRqmij4uJkNUGhyKjVCrGyJE60BWC5bw3lfgRbOlNWyizZsYPWIRqQqng0qqaL6OprvVzJxlNqhE="
        let password = "fixture-password"
        let original = try ManagerBackupCodec.decrypt(metadata, password: password)
        XCTAssertEqual(original.accounts.first?.alias, "Fixture")
        XCTAssertTrue(original.credentials?.isEmpty == true)
        let restored = try ManagerBackupCodec.decrypt(withCookies, password: password)
        XCTAssertEqual(restored.credentials?.first?.cookies.first?.host, "muse.ai")
        let encrypted = try ManagerBackupCodec.encrypt(restored, password: password)
        XCTAssertEqual(try ManagerBackupCodec.decrypt(encrypted, password: password).accounts.first?.uuid, original.accounts.first?.uuid)
        XCTAssertThrowsError(try ManagerBackupCodec.decrypt(metadata, password: "wrong-password"))
        var damaged = try XCTUnwrap(Data(base64Encoded: withCookies))
        damaged[damaged.index(before: damaged.endIndex)] ^= 1
        XCTAssertThrowsError(try ManagerBackupCodec.decrypt(damaged.base64EncodedString(), password: password))
    }
}
