//
//  ChapterReadLogicTests.swift
//  Aidoku
//

import Foundation
import Testing
@testable import Aidoku

@Suite struct ChapterReadLogicTests {
    typealias Entry = ChapterReadLogic.Entry

    private func entries(_ numbers: [Float?]) -> [Entry] {
        numbers.enumerated().map { index, number in
            Entry(key: "c\(index)", number: number)
        }
    }

    @Test func combinedCoversParts() {
        let all = entries([3, 3.1, 3.2, 4])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c0"], all: all)
        #expect(read == ["c0", "c1", "c2"])
    }

    @Test func allPartsCoverCombined() {
        let all = entries([3, 3.1, 3.2, 4])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c1", "c2"], all: all)
        #expect(read == ["c0", "c1", "c2"])
    }

    @Test func onePartDoesNotCoverCombined() {
        let all = entries([3, 3.1, 3.2])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c1"], all: all)
        #expect(read == ["c1"])
    }

    @Test func lonePartDoesNotCoverCombined() {
        // only 3.1 exists so far; 3.2 may not be out yet
        let all = entries([3, 3.1])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c1"], all: all)
        #expect(read == ["c1"])
    }

    @Test func duplicateChapterCountsAsRead() {
        let all = entries([3, 3, 4])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c0"], all: all)
        #expect(read == ["c0", "c1"])
    }

    @Test func volumeResetDoesNotCrossVolumes() {
        let all = [
            Entry(key: "v1c3", number: 3, volume: 1),
            Entry(key: "v1p", number: 3.1, volume: 1),
            Entry(key: "v2c3", number: 3, volume: 2),
            Entry(key: "v2p", number: 3.1, volume: 2)
        ]
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["v1c3"], all: all)
        #expect(read == ["v1c3", "v1p"])
    }

    @Test func unnumberedNeverCovered() {
        let all = entries([3, nil, 4])
        let read = ChapterReadLogic.expandedReadKeys(readKeys: ["c0"], all: all)
        #expect(read == ["c0"])
    }

    @Test func continueSkipsCoveredParts() {
        // read combined 3, parts still marked unread in history
        let all = entries([3, 3.1, 3.2, 4])
        let history: [String: (page: Int, date: Int)] = ["c0": (page: -1, date: 100)]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { _ in true }
        #expect(next == "c3")
    }

    @Test func continueDoesNotReopenFinishedChapter() {
        // ch3 finished, ch4 unread: continue opens 4, not 3 again
        let all = entries([3, 4])
        let history: [String: (page: Int, date: Int)] = ["c0": (page: -1, date: 100)]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { _ in true }
        #expect(next == "c1")
    }

    @Test func continueResumesInProgress() {
        let all = entries([3, 4])
        let history: [String: (page: Int, date: Int)] = [
            "c0": (page: -1, date: 100),
            "c1": (page: 5, date: 200)
        ]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { _ in true }
        #expect(next == "c1")
    }

    @Test func inProgressSupersededByLaterRead() {
        // reopened ch3 after finishing ch4; continue should go to 5
        let all = entries([3, 4, 5])
        let history: [String: (page: Int, date: Int)] = [
            "c0": (page: 2, date: 300),
            "c1": (page: -1, date: 200)
        ]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { _ in true }
        #expect(next == "c2")
    }

    @Test func firstUnreadByNumberNotDisplayOrder() {
        // list shown newest first, nothing read
        let all = entries([5, 4, 3.2, 3.1, 3])
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: [:],
            displayAscending: false, resumeLastOpened: false
        ) { _ in true }
        #expect(next == "c4")
    }

    @Test func lockedChaptersSkipped() {
        let all = [
            Entry(key: "a", number: 1),
            Entry(key: "b", number: 2, locked: true),
            Entry(key: "c", number: 3)
        ]
        let history: [String: (page: Int, date: Int)] = ["a": (page: -1, date: 100)]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { !$0.locked }
        #expect(next == "c")
    }

    @Test func allReadReturnsNil() {
        let all = entries([3, 3.1, 3.2])
        let history: [String: (page: Int, date: Int)] = [
            "c1": (page: -1, date: 100),
            "c2": (page: -1, date: 200)
        ]
        let next = ChapterReadLogic.nextChapterKey(
            entries: all, readingHistory: history,
            displayAscending: true, resumeLastOpened: false
        ) { _ in true }
        #expect(next == nil)
    }
}
