//
//  SumidokuMergedTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct SumidokuMergedTests {
    @Test func exactTitleOnly() {
        #expect(SumidokuMerged.isTitleMatch("Solo Leveling", "Solo Leveling [Webtoon]"))
        #expect(!SumidokuMerged.isTitleMatch("Solo Leveling", "Solo Leveling: Ragnarok"))
        #expect(!SumidokuMerged.isTitleMatch("Solo Leveling", "Solo Leveling (Volume)"))
        #expect(!SumidokuMerged.isTitleMatch("One Piece", "One Piece Academy"))
    }

    @Test func authorGuard() {
        #expect(
            SumidokuMerged.authorVerdict(
                canonical: ["Chugong"],
                candidate: ["추공 (Chugong)"]
            ) == "High"
        )
        #expect(
            SumidokuMerged.authorVerdict(canonical: ["Chugong"], candidate: ["Someone Else"]) == nil
        )
        #expect(SumidokuMerged.authorVerdict(canonical: [], candidate: ["Chugong"]) == "Medium")
    }

    private func merged(
        id: Int,
        number: Double?,
        source: String,
        canonical: Bool = false,
        count: Int = 100,
        downloaded: Bool = false,
        language: String? = "en"
    ) -> SumidokuMerged.MergedChapter {
        .init(
            chapter: .init(
                id: id,
                title: nil,
                chapterNumber: number,
                volumeNumber: nil,
                dateUploaded: 1000,
                scanlators: nil,
                language: language,
                locked: false,
                isRead: false,
                isDownloaded: downloaded,
                lastPageRead: 0,
                pageCount: 20
            ),
            sourceName: source,
            isCanonical: canonical,
            sourceChapterCount: count
        )
    }

    @Test func unionPrefersCanonicalAndKeepsExtras() {
        let canonical = [
            merged(id: 1, number: 2, source: "Flame Comics", canonical: true, count: 200),
            merged(id: 2, number: 1, source: "Flame Comics", canonical: true, count: 200)
        ]
        let other = [
            merged(id: 3, number: 3, source: "Asura Scans", count: 201),
            merged(id: 4, number: 2, source: "Asura Scans", count: 201),
            merged(id: 5, number: 0, source: "Asura Scans", count: 201)
        ]
        let result = SumidokuMerged.union([canonical, other])
        #expect(result.map(\.chapter.id) == [3, 1, 2, 5])
    }

    @Test func downloadedCopyWins() {
        let canonical = [merged(id: 1, number: 2, source: "Flame Comics", canonical: true)]
        let other = [merged(id: 2, number: 2, source: "Comix", downloaded: true)]
        #expect(SumidokuMerged.union([canonical, other]).first?.chapter.id == 2)
    }

    @Test func unnumberedOnlyFromCanonical() {
        let canonical = [merged(id: 1, number: nil, source: "Flame Comics", canonical: true)]
        let other = [merged(id: 2, number: nil, source: "Comix")]
        #expect(SumidokuMerged.union([canonical, other]).map(\.chapter.id) == [1])
    }

    @Test func splitChaptersStaySeparate() {
        let canonical = [merged(id: 1, number: 3, source: "Flame Comics", canonical: true)]
        let other = [
            merged(id: 2, number: 3.1, source: "Comix"),
            merged(id: 3, number: 3.2, source: "Comix")
        ]
        #expect(SumidokuMerged.union([canonical, other]).count == 3)
    }
}
