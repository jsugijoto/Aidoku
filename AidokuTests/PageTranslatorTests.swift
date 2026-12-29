//
//  PageTranslatorTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct PageTranslatorTests {
    @Test func googleRequestShape() throws {
        let request = PageTranslator.googleRequest(
            texts: ["こんにちは", "ありがとう"],
            apiKey: "test-key",
            source: "auto",
            target: "en"
        )
        #expect(request.url?.absoluteString.contains("translation.googleapis.com/language/translate/v2") == true)
        #expect(request.url?.absoluteString.contains("key=test-key") == true)
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["q"] as? [String] == ["こんにちは", "ありがとう"])
        #expect(json["target"] as? String == "en")
        #expect(json["source"] == nil)
    }

    @Test func deeplFreeKeyUsesFreeEndpoint() {
        let request = PageTranslator.deeplRequest(
            texts: ["안녕하세요"],
            apiKey: "abc:fx",
            source: "ko",
            target: "en"
        )
        #expect(request.url?.host == "api-free.deepl.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "DeepL-Auth-Key abc:fx")
    }

    @Test func skipsAlreadyEnglish() {
        #expect(PageTranslator.shouldTranslate("HELLO THERE", targetLanguage: "en") == false)
        #expect(PageTranslator.shouldTranslate("こんにちは世界", targetLanguage: "en") == true)
        #expect(PageTranslator.shouldTranslate("!", targetLanguage: "en") == false)
    }

    @Test func groupsNearbyLines() {
        let lines = [
            PageTranslator.OCRBlock(text: "line one", rect: CGRect(x: 0.3, y: 0.80, width: 0.3, height: 0.03)),
            PageTranslator.OCRBlock(text: "line two", rect: CGRect(x: 0.3, y: 0.76, width: 0.3, height: 0.03)),
            PageTranslator.OCRBlock(text: "far away", rect: CGRect(x: 0.3, y: 0.20, width: 0.3, height: 0.03))
        ]
        let blocks = PageTranslator.group(lines)
        #expect(blocks.count == 2)
        #expect(blocks[0].text == "line one line two")
    }

    @Test func koreanIsTranslatable() {
        #expect(PageTranslator.shouldTranslate("안녕하세요 잘 지내세요", targetLanguage: "en") == true)
        #expect(PageTranslator.recognitionLanguages(for: "ko") == ["ko-KR"])
        #expect(PageTranslator.recognitionLanguages(for: "auto").contains("ko-KR"))
    }

    @Test @MainActor func chapterPagesFilter() {
        let pages = [
            Page(type: .imagePage, sourceId: "s", chapterId: "c", index: 0, imageURL: "https://x/1.jpg"),
            Page(type: .imagePage, sourceId: "s", chapterId: "c", index: 1, text: "novel"),
            Page(type: .nextInfoPage, sourceId: "s", chapterId: "c", index: 2, imageURL: "https://x/2.jpg")
        ]
        let targets = ChapterTranslationController.translatablePages(pages)
        #expect(targets.count == 1)
        #expect(ChapterTranslationController.pageIdentity(for: targets[0]) == "https://x/1.jpg")
    }

    @Test func decodesEntities() {
        #expect(PageTranslator.decodeHTMLEntities("it&#39;s &quot;fine&quot; &amp; ok") == "it's \"fine\" & ok")
    }
}
