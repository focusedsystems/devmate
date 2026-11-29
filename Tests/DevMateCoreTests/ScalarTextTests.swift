import Foundation
import XCTest
@testable import DevMateCore

final class ScalarTextTests: XCTestCase {
    private let marks = ["\u{301}", "\u{FE0F}", "\u{338}", "\u{20E3}", "\u{200D}"]

    func testEveryApostropheIsDoubled() {
        XCTAssertEqual("plain".doublingSingleQuotes, "plain")
        XCTAssertEqual("".doublingSingleQuotes, "")
        XCTAssertEqual("O'Brien".doublingSingleQuotes, "O''Brien")
        XCTAssertEqual("Café".doublingSingleQuotes, "Café")
        for mark in marks {
            let input = "a'\(mark)b"
            let output = input.doublingSingleQuotes
            XCTAssertEqual(output.unicodeScalars.filter { $0 == "'" }.count, 2, "mark \(mark.unicodeScalars.first!.value)")
            XCTAssertEqual(output, "a''\(mark)b")
        }
    }

    func testScalarChecksSeeThroughMarks() {
        for mark in marks {
            XCTAssertTrue("x/\(mark)y".containsScalar("/"))
            XCTAssertTrue("-\(mark)x".hasScalarPrefix("-"))
            XCTAssertFalse("x\(mark)y".containsScalar("/"))
            XCTAssertFalse("x-".hasScalarPrefix("-"))
        }
    }

    func testCacheAndRegistryNamesRefuseASlashBehindAMark() {
        for mark in marks {
            XCTAssertFalse(DiskCache.isSafeName("a/\(mark)b"))
            XCTAssertFalse(DiskCache.isSafeName("a\\\(mark)b"))
            XCTAssertFalse(RegistryRepoSource.isSafeFileName("a/\(mark)b"))
        }
        XCTAssertTrue(DiskCache.isSafeName("Café"))
        XCTAssertTrue(RegistryRepoSource.isSafeFileName("com.example.App"))
    }
}
