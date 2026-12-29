//
//  ChapterReadLogic.swift
//  Aidoku
//
//  Split vs combined chapters: some sources list both chapter 3 and
//  its parts 3.1 / 3.2. Reading the combined chapter means the parts
//  are read too, and reading every part means the combined chapter
//  is read. Continue-reading uses the same rules so it never sends
//  you back to a chapter (or part) you already finished.
//

import Foundation

enum ChapterReadLogic {
    struct Entry: Equatable, Sendable {
        let key: String
        let number: Float?
        let volume: Float?
        let locked: Bool

        init(key: String, number: Float?, volume: Float? = nil, locked: Bool = false) {
            self.key = key
            self.number = number
            self.volume = volume
            self.locked = locked
        }
    }

    private static let epsilon: Float = 0.0001

    static func isWholeNumber(_ number: Float) -> Bool {
        abs(number - number.rounded()) < epsilon
    }

    /// Same volume, or volume unknown on either side. A chapter 3 in
    /// volume 2 never covers parts from volume 1 (numbering resets).
    static func sameVolume(_ lhs: Entry, _ rhs: Entry) -> Bool {
        guard let lhsVolume = lhs.volume, let rhsVolume = rhs.volume else { return true }
        return abs(lhsVolume - rhsVolume) < epsilon
    }

    /// Combined chapter N covers fractional parts in (N, N + 1),
    /// e.g. 3 covers 3.1 and 3.2. Unnumbered chapters cover nothing.
    static func encompasses(combined: Entry, part: Entry) -> Bool {
        guard
            let combinedNumber = combined.number,
            let partNumber = part.number,
            isWholeNumber(combinedNumber),
            !isWholeNumber(partNumber),
            sameVolume(combined, part)
        else { return false }
        return partNumber > combinedNumber + epsilon
            && partNumber < combinedNumber + 1 - epsilon
    }

    /// Duplicate listings of the same chapter (another scanlator or
    /// language) count as the same read.
    static func isSameChapter(_ lhs: Entry, _ rhs: Entry) -> Bool {
        guard
            let lhsNumber = lhs.number,
            let rhsNumber = rhs.number,
            sameVolume(lhs, rhs)
        else { return false }
        return abs(lhsNumber - rhsNumber) < epsilon
    }

    /// Expand a set of read chapter keys with everything those reads
    /// imply: combined -> parts, all parts -> combined, duplicates.
    /// Only ever adds keys, never removes a read.
    static func expandedReadKeys(readKeys: Set<String>, all: [Entry]) -> Set<String> {
        var read = readKeys
        var changed = true
        while changed {
            changed = false
            let readEntries = all.filter { read.contains($0.key) }
            for entry in all where !read.contains(entry.key) {
                let covered = readEntries.contains {
                    isSameChapter($0, entry) || encompasses(combined: $0, part: entry)
                }
                if covered {
                    read.insert(entry.key)
                    changed = true
                    continue
                }
                // combined chapter whose parts are all read. needs at
                // least two distinct part numbers: a lone 3.1 might be
                // only the first half, with 3.2 not out yet.
                guard let number = entry.number, isWholeNumber(number) else { continue }
                let parts = all.filter { encompasses(combined: entry, part: $0) }
                let partNumbers = Set(parts.compactMap(\.number).map { Int(($0 * 100).rounded()) })
                if partNumbers.count >= 2, parts.allSatisfy({ read.contains($0.key) }) {
                    read.insert(entry.key)
                    changed = true
                }
            }
        }
        return read
    }

    /// Reading order: volume first (numbering can reset per volume),
    /// then chapter number. Unnumbered chapters keep their relative
    /// source order after the numbered ones.
    static func readingOrder(_ entries: [Entry], displayAscending: Bool) -> [Entry] {
        let numbered = entries.enumerated().filter { $0.element.number != nil }
        let unnumbered = entries.filter { $0.number == nil }
        let sortedNumbered = numbered.sorted { lhs, rhs in
            let lhsVolume = lhs.element.volume ?? 0
            let rhsVolume = rhs.element.volume ?? 0
            if abs(lhsVolume - rhsVolume) > epsilon { return lhsVolume < rhsVolume }
            let lhsNumber = lhs.element.number ?? 0
            let rhsNumber = rhs.element.number ?? 0
            if abs(lhsNumber - rhsNumber) > epsilon { return lhsNumber < rhsNumber }
            return lhs.offset < rhs.offset
        }.map(\.element)
        // entries arrive in display order; flip unnumbered back to
        // reading order when the list is shown newest first
        return sortedNumbered + (displayAscending ? unnumbered : unnumbered.reversed())
    }

    /// Pick the chapter continue-reading should open.
    ///
    /// - An in-progress chapter wins, unless a later chapter is
    ///   already read (you moved past it; reopening it was the bug)
    ///   or it is covered by a read combined chapter.
    /// - Otherwise the first unread chapter in reading order,
    ///   skipping parts covered by a read combined chapter.
    /// - `resumeLastOpened` may reopen a finished chapter only when
    ///   nothing unread comes after it.
    static func nextChapterKey(
        entries: [Entry],
        readingHistory: [String: (page: Int, date: Int)],
        displayAscending: Bool,
        resumeLastOpened: Bool,
        isAvailable: (Entry) -> Bool
    ) -> String? {
        let completedKeys = Set(entries.filter { readingHistory[$0.key]?.page == -1 }.map(\.key))
        let readKeys = expandedReadKeys(readKeys: completedKeys, all: entries)
        let ordered = readingOrder(entries, displayAscending: displayAscending)
        let orderIndex = Dictionary(
            ordered.enumerated().map { ($0.element.key, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        func hasReadAfter(_ entry: Entry) -> Bool {
            guard let index = orderIndex[entry.key] else { return false }
            return ordered[(index + 1)...].contains { readKeys.contains($0.key) }
        }
        func hasUnreadAfter(_ entry: Entry) -> Bool {
            guard let index = orderIndex[entry.key] else { return false }
            return ordered[(index + 1)...].contains { !readKeys.contains($0.key) && isAvailable($0) }
        }

        // resume the most recently touched unfinished chapter
        var resume: Entry?
        var resumeDate = -1
        for entry in entries {
            guard
                let history = readingHistory[entry.key],
                history.page != -1,
                !readKeys.contains(entry.key),
                !hasReadAfter(entry),
                isAvailable(entry),
                history.date > resumeDate
            else { continue }
            resume = entry
            resumeDate = history.date
        }
        if let resume { return resume.key }

        // first unread in reading order
        if let firstUnread = ordered.first(where: { !readKeys.contains($0.key) && isAvailable($0) }) {
            // resume-last-opened only beats an unread chapter that
            // comes before the last opened one, never one after it
            if resumeLastOpened,
               let lastOpened = entries
                   .filter({ readingHistory[$0.key] != nil && isAvailable($0) })
                   .max(by: { (readingHistory[$0.key]?.date ?? -1) < (readingHistory[$1.key]?.date ?? -1) }),
               !hasUnreadAfter(lastOpened) {
                return lastOpened.key
            }
            return firstUnread.key
        }

        // everything read: resume last opened if that setting is on
        if resumeLastOpened {
            return entries
                .filter { readingHistory[$0.key] != nil && isAvailable($0) }
                .max(by: { (readingHistory[$0.key]?.date ?? -1) < (readingHistory[$1.key]?.date ?? -1) })?
                .key
        }
        return nil
    }
}
