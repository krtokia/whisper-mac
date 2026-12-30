import XCTest
@testable import WhisperCore

final class ZipArchiveTests: XCTestCase {
    func testChecksumMatchesTheStandardValue() {
        XCTAssertEqual(ZipArchive.crc32(Data("123456789".utf8)), 0xcbf4_3926)
    }

    func testNamesAreComposedAndMarkedAsUTF8() {
        let decomposed = "강의_01주차.txt".decomposedStringWithCanonicalMapping
        let archive = ZipArchive.data(for: [(decomposed, Data("가나다".utf8))])
        let composed = Data("강의_01주차.txt".utf8)

        XCTAssertEqual(Array(archive.prefix(4)), [0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(archive[6], 0x00)
        XCTAssertEqual(archive[7], 0x08, "the UTF-8 name flag")
        XCTAssertEqual(archive.subdata(in: 30..<(30 + composed.count)), composed)
        XCTAssertNil(archive.range(of: Data(decomposed.utf8)))
    }
}
