//
//  SumidokuDuplicatesTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct SumidokuDuplicatesTests {
    @Test func normalizedTitleMatchesAcrossSources() {
        #expect(
            SumidokuDuplicates.normalizedTitle("The Eminence in Shadow (Manga)")
                == SumidokuDuplicates.normalizedTitle("Eminence in Shadow")
        )
        #expect(
            SumidokuDuplicates.normalizedTitle("I'm a Part-Timer for the Gods")
                == "i m a part timer for the gods"
        )
        #expect(
            SumidokuDuplicates.normalizedTitle("Solo Leveling [Webtoon]")
                == SumidokuDuplicates.normalizedTitle("solo leveling")
        )
        #expect(
            SumidokuDuplicates.normalizedTitle("One Piece")
                != SumidokuDuplicates.normalizedTitle("One Piece Academy")
        )
    }

    private func chapter(
        id: Int,
        number: Double?,
        downloaded: Bool = false,
        read: Bool = false,
        scanlators: [String]? = nil,
        language: String? = "en",
        uploaded: Int = 1000
    ) -> SumidokuDuplicates.Chapter {
        .init(
            id: id,
            title: nil,
            chapterNumber: number,
            volumeNumber: nil,
            dateUploaded: uploaded,
            scanlators: scanlators,
            language: language,
            locked: false,
            isRead: read,
            isDownloaded: downloaded,
            lastPageRead: 0,
            pageCount: 20
        )
    }

    @Test func duplicateChaptersGroupByNumberAndLanguage() {
        let groups = SumidokuDuplicates.chapterGroups(
            mangaId: 1,
            mangaTitle: "Test",
            chapters: [
                chapter(id: 1, number: 3),
                chapter(id: 2, number: 3, downloaded: true),
                chapter(id: 3, number: 3, language: "ja"),
                chapter(id: 4, number: 3.1),
                chapter(id: 5, number: nil),
                chapter(id: 6, number: nil)
            ]
        )
        #expect(groups.count == 1)
        #expect(groups.first?.chapters.count == 2)
        // downloaded copy is the suggested keeper
        #expect(groups.first?.suggestedKeeperId == 2)
        #expect(groups.first?.extras.map(\.id) == [1])
    }

    @Test func keeperPrefersOfficialAndRead() {
        let groups = SumidokuDuplicates.chapterGroups(
            mangaId: 1,
            mangaTitle: "Test",
            chapters: [
                chapter(id: 1, number: 10, scanlators: ["Some Group"], uploaded: 500),
                chapter(id: 2, number: 10, read: true, scanlators: ["Official"], uploaded: 900)
            ]
        )
        #expect(groups.first?.suggestedKeeperId == 2)
    }
}
