//
//  SumidokuAdultFilterTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct SumidokuAdultFilterTests {
    private func manga(
        title: String = "Solo Leveling",
        tags: [String]? = nil,
        rating: String? = "Unknown"
    ) -> SumidokuManga {
        .init(
            id: nil,
            sourceId: 1,
            inLibrary: nil,
            key: "k",
            title: title,
            cover: nil,
            artists: nil,
            authors: nil,
            description: nil,
            url: nil,
            tags: tags,
            status: nil,
            contentRating: rating,
            viewer: nil
        )
    }

    @Test func nsfwRatingHidden() {
        #expect(manga(rating: "NSFW").isAdult)
        #expect(manga(rating: "nsfw").isAdult)
        #expect(!manga(rating: "Safe").isAdult)
        #expect(!manga(rating: "Suggestive").isAdult)
        #expect(!manga(rating: "Unknown").isAdult)
    }

    @Test func adultTagsHidden() {
        #expect(manga(tags: ["Action", "Hentai"]).isAdult)
        #expect(manga(tags: [" mature "]).isAdult)
        // exact tags only: descriptive tags mentioning adults stay
        #expect(!manga(tags: ["Adult Female Lead", "Action"]).isAdult)
        #expect(!manga(tags: ["Action", "Drama", "Fantasy"]).isAdult)
    }

    @Test func obviousTitlesHiddenSafeTitlesKept() {
        #expect(manga(title: "HENTAI").isAdult)
        #expect(manga(title: "Hentai Kamen Returns").isAdult)
        #expect(!manga(title: "I'm a Part-Timer for the Gods").isAdult)
        #expect(!manga(title: "Solo Leveling").isAdult)
        #expect(!manga(title: "One Piece").isAdult)
    }
}
