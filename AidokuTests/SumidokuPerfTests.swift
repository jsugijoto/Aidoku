//
//  SumidokuPerfTests.swift
//  Aidoku
//
//  hot-path benchmarks for the sumidoku/translation code that runs
//  per listing entry or per page. run with the test target; the
//  release workflow only compile-checks them. live server timings
//  come from scripts/perf-sumidoku.py instead.
//

import XCTest
@testable import Aidoku

final class SumidokuPerfTests: XCTestCase {
    private let titles = (0..<500).map {
        "The Eminence in Shadow \($0) (Manga) [Webtoon]"
    }

    func testNormalizedTitlePerf() {
        measure {
            for title in titles {
                _ = SumidokuDuplicates.normalizedTitle(title)
            }
        }
    }

    func testAdultFilterPerf() {
        let entries = titles.map {
            SumidokuManga(
                id: nil, sourceId: 3, inLibrary: nil, key: "k", title: $0,
                cover: nil, artists: nil, authors: nil, description: nil,
                url: nil, tags: ["Action", "Fantasy"], status: "Ongoing",
                contentRating: "Unknown", viewer: nil
            )
        }
        measure {
            for entry in entries {
                _ = entry.isAdult
            }
        }
    }

    func testChapterUnionPerf() {
        // 4 sources x 300 chapters, mostly overlapping numbers
        let groups: [[SumidokuMerged.MergedChapter]] = (0..<4).map { source in
            (0..<300).map { number in
                SumidokuMerged.MergedChapter(
                    chapter: .init(
                        id: source * 1000 + number, title: nil,
                        chapterNumber: Double(number), volumeNumber: nil,
                        dateUploaded: number, scanlators: ["Group"],
                        language: "en", locked: false, isRead: false,
                        isDownloaded: source == 0, lastPageRead: 0,
                        pageCount: 20
                    ),
                    sourceName: "Source \(source)",
                    isCanonical: source == 0, sourceChapterCount: 300
                )
            }
        }
        measure {
            _ = SumidokuMerged.union(groups)
        }
    }
}
