//
//  ChapterWindowTests.swift
//  Aidoku
//

import XCTest
@testable import Aidoku

final class ChapterWindowTests: XCTestCase {
    func testWindowCentersOnAnchor() {
        // last read chapter 500 of 1000, newest-first list:
        // anchor index 500, window covers 450..<550
        XCTAssertEqual(
            MangaView.ViewModel.chapterWindowRange(count: 1000, anchor: 500, size: 100),
            450..<550
        )
    }

    func testWindowClampsAtOldestEnd() {
        // never read: anchor is the oldest chapter, last index
        XCTAssertEqual(
            MangaView.ViewModel.chapterWindowRange(count: 1000, anchor: 999, size: 100),
            900..<1000
        )
    }

    func testWindowClampsAtNewestEnd() {
        XCTAssertEqual(
            MangaView.ViewModel.chapterWindowRange(count: 1000, anchor: 0, size: 100),
            0..<100
        )
    }

    func testSmallListIsWholeWindow() {
        XCTAssertEqual(
            MangaView.ViewModel.chapterWindowRange(count: 80, anchor: 79, size: 100),
            0..<80
        )
    }

    func testPartialEventDecodes() throws {
        let json = """
        {"type":"manga","manga":{"key":"pvry","title":"One Piece","cover":null,\
        "artists":null,"authors":["Eiichiro Oda"],"description":null,"url":null,\
        "tags":null,"status":"Ongoing","content_rating":"Safe","viewer":"RightToLeft",\
        "update_strategy":"Always","next_update_time":null,"chapters":[\
        {"key":"123","title":"Heroic Steps","chapter_number":1203,"volume_number":null,\
        "date_uploaded":1798500000,"scanlators":["Group"],"url":null,"language":null,\
        "thumbnail":null,"locked":false}]}}
        """
        let event = try JSONDecoder().decode(
            SumidokuStreamEvent.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(event.type, "manga")
        XCTAssertEqual(event.manga?.chapters?.count, 1)
        XCTAssertEqual(event.manga?.chapters?.first?.chapterNumber, 1203)
        let placeholder = event.manga?.chapters?.first?.intoPlaceholderChapter()
        XCTAssertEqual(placeholder?.key, "partial:123")
        XCTAssertEqual(placeholder?.locked, true)
    }

    func testFinalAndErrorEventsDecode() throws {
        let final = try JSONDecoder().decode(
            SumidokuStreamEvent.self,
            from: Data(#"{"type":"final","payload":{"id":48}}"#.utf8)
        )
        XCTAssertEqual(final.payload?.id, 48)
        let error = try JSONDecoder().decode(
            SumidokuStreamEvent.self,
            from: Data(#"{"type":"error","error":{"code":"source_error","message":"captcha"}}"#.utf8)
        )
        XCTAssertEqual(error.error?.message, "captcha")
    }
}
