//
//  SumidokuDuplicates.swift
//  Aidoku
//
//  duplicate cleanup for the sumidoku library: same series added
//  from multiple sources, and duplicate chapters within a series
//  (reuploads / multiple scanlators). nothing is removed or
//  hidden without an explicit confirm tap. series removal uses
//  the server library endpoint; the server has no chapter-hide
//  endpoint, so extra chapters are hidden in-app (persisted per
//  series) and optionally marked read on the server
//

import Foundation
import SwiftUI

enum SumidokuDuplicates {
    static func duplicatesLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-duplicates?sourceKey=\(sourceKey)"
    }

    // MARK: Models

    struct LibraryEntry: Decodable, Sendable, Identifiable {
        let id: Int
        let title: String
        let sourceId: Int?
        let chapterCount: Int?
        let unreadCount: Int?
        let status: String?
    }

    struct Chapter: Decodable, Sendable, Identifiable {
        let id: Int
        let title: String?
        let chapterNumber: Double?
        let volumeNumber: Double?
        let dateUploaded: Int?
        let scanlators: [String]?
        let language: String?
        let locked: Bool?
        let isRead: Bool?
        let isDownloaded: Bool?
        let lastPageRead: Int?
        let pageCount: Int?

        enum CodingKeys: String, CodingKey {
            case id, title, scanlators, language, locked, isRead, isDownloaded, lastPageRead, pageCount
            case chapterNumber = "chapter_number"
            case volumeNumber = "volume_number"
            case dateUploaded = "date_uploaded"
        }

        var isOfficial: Bool {
            (scanlators ?? []).contains { $0.lowercased().contains("official") }
        }

        // higher is a better keeper: downloaded/read/official first,
        // then more pages. ties break toward the earliest upload
        // (the original, not the reupload)
        var keeperScore: Int {
            var score = 0
            if isDownloaded == true { score += 40 }
            if isRead == true { score += 30 }
            if (lastPageRead ?? 0) > 0 { score += 20 }
            if isOfficial { score += 25 }
            if locked == true { score -= 15 }
            score += min(pageCount ?? 0, 200) / 20
            return score
        }

        var detailLine: String {
            var parts: [String] = []
            if let scanlators, !scanlators.isEmpty {
                parts.append(scanlators.joined(separator: ", "))
            }
            if isDownloaded == true { parts.append("downloaded") }
            if isRead == true {
                parts.append("read")
            } else if (lastPageRead ?? 0) > 0 {
                parts.append("started")
            }
            if locked == true { parts.append("locked") }
            if let pageCount, pageCount > 0 { parts.append("\(pageCount) pages") }
            if let dateUploaded {
                let formatter = DateFormatter()
                formatter.dateStyle = .medium
                parts.append(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(dateUploaded))))
            }
            return parts.isEmpty ? "no scanlator info" : parts.joined(separator: " · ")
        }
    }

    struct SeriesGroup: Identifiable, Sendable {
        let normalizedTitle: String
        let entries: [SeriesEntry]
        var id: String { normalizedTitle }
        var suggestedKeeperId: Int? {
            entries.max { $0.keeperScore < $1.keeperScore }?.entry.id
        }
    }

    struct SeriesEntry: Identifiable, Sendable {
        let entry: LibraryEntry
        let sourceName: String
        let downloadedCount: Int
        let readCount: Int
        var id: Int { entry.id }
        var keeperScore: Int {
            (entry.chapterCount ?? 0) + readCount * 2 + downloadedCount * 3
        }
        var detailLine: String {
            var parts = [sourceName]
            if let chapterCount = entry.chapterCount {
                parts.append("\(chapterCount) chapters")
            }
            if readCount > 0 { parts.append("\(readCount) read") }
            if downloadedCount > 0 { parts.append("\(downloadedCount) downloaded") }
            if let status = entry.status { parts.append(status) }
            return parts.joined(separator: " · ")
        }
    }

    struct ChapterGroup: Identifiable, Sendable {
        let mangaId: Int
        let mangaTitle: String
        let chapterNumber: Double
        let chapters: [Chapter]
        var id: String { "\(mangaId)-\(chapterNumber)" }
        var suggestedKeeperId: Int? {
            chapters.sorted { lhs, rhs in
                if lhs.keeperScore != rhs.keeperScore {
                    return lhs.keeperScore > rhs.keeperScore
                }
                return (lhs.dateUploaded ?? .max) < (rhs.dateUploaded ?? .max)
            }.first?.id
        }
        var extras: [Chapter] {
            chapters.filter { $0.id != suggestedKeeperId }
        }
        var numberLabel: String {
            chapterNumber == chapterNumber.rounded()
                ? "Chapter \(Int(chapterNumber))"
                : "Chapter \(chapterNumber)"
        }
    }

    struct HiddenSeries: Identifiable, Sendable {
        let mangaId: Int
        let title: String
        let count: Int
        var id: Int { mangaId }
    }

    struct Report: Sendable {
        var seriesGroups: [SeriesGroup] = []
        var chapterGroups: [ChapterGroup] = []
        var hidden: [HiddenSeries] = []
        var libraryCount: Int = 0
        var isEmpty: Bool { seriesGroups.isEmpty && chapterGroups.isEmpty }
    }

    // MARK: Title matching

    private static let formatWords: Set<String> = [
        "manga", "manhwa", "manhua", "webtoon", "comic", "comics"
    ]

    // fold case/diacritics/punctuation, drop bracketed suffixes and
    // format words so "The Eminence in Shadow (Manga)" matches
    // "Eminence in Shadow"
    static func normalizedTitle(_ title: String) -> String {
        var text = title.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: .current
        ).lowercased()
        // drop (...) and [...] segments
        for (open, close) in [("(", ")"), ("[", "]")] {
            while let start = text.range(of: open),
                  let end = text.range(of: close, range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        let scalars = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        var words = String(scalars).split(separator: " ").map(String.init)
        while let last = words.last, Self.formatWords.contains(last) {
            words.removeLast()
        }
        if let first = words.first, ["the", "a", "an"].contains(first) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    static func seriesGroups(entries: [SeriesEntry]) -> [SeriesGroup] {
        Dictionary(grouping: entries) { normalizedTitle($0.entry.title) }
            .filter { !$0.key.isEmpty && $0.value.count > 1 }
            .map { SeriesGroup(normalizedTitle: $0.key, entries: $0.value.sorted { $0.keeperScore > $1.keeperScore }) }
            .sorted { $0.normalizedTitle < $1.normalizedTitle }
    }

    static func chapterGroups(mangaId: Int, mangaTitle: String, chapters: [Chapter]) -> [ChapterGroup] {
        // same number + same language = duplicate; different
        // languages of one chapter are not
        let keyed = chapters.compactMap { chapter -> (String, Chapter)? in
            guard let number = chapter.chapterNumber else { return nil }
            let rounded = (number * 1000).rounded() / 1000
            return ("\(rounded)|\(chapter.language ?? "")", chapter)
        }
        return Dictionary(grouping: keyed, by: { $0.0 })
            .values
            .filter { $0.count > 1 }
            .compactMap { pairs -> ChapterGroup? in
                guard let number = pairs.first?.1.chapterNumber else { return nil }
                let sorted = pairs.map(\.1).sorted { lhs, rhs in
                    if lhs.keeperScore != rhs.keeperScore {
                        return lhs.keeperScore > rhs.keeperScore
                    }
                    return (lhs.dateUploaded ?? .max) < (rhs.dateUploaded ?? .max)
                }
                return ChapterGroup(
                    mangaId: mangaId,
                    mangaTitle: mangaTitle,
                    chapterNumber: number,
                    chapters: sorted
                )
            }
            .sorted { $0.chapterNumber < $1.chapterNumber }
    }

    // MARK: Hidden chapters (in-app, server has no hide endpoint)

    private static func ignoredKey(sourceKey: String) -> String {
        "\(sourceKey).ignoredDuplicateChapters"
    }

    static func ignoredChapterIds(sourceKey: String, mangaId: Int) -> Set<Int> {
        let stored = UserDefaults.standard.dictionary(forKey: ignoredKey(sourceKey: sourceKey)) ?? [:]
        let ids = stored[String(mangaId)] as? [Int] ?? []
        return Set(ids)
    }

    static func setIgnored(sourceKey: String, mangaId: Int, chapterIds: Set<Int>) {
        var stored = UserDefaults.standard.dictionary(forKey: ignoredKey(sourceKey: sourceKey)) ?? [:]
        if chapterIds.isEmpty {
            stored.removeValue(forKey: String(mangaId))
        } else {
            stored[String(mangaId)] = Array(chapterIds).sorted()
        }
        UserDefaults.standard.set(stored, forKey: ignoredKey(sourceKey: sourceKey))
    }

    static func hideChapters(sourceKey: String, mangaId: Int, chapterIds: [Int]) {
        var ignored = ignoredChapterIds(sourceKey: sourceKey, mangaId: mangaId)
        ignored.formUnion(chapterIds)
        setIgnored(sourceKey: sourceKey, mangaId: mangaId, chapterIds: ignored)
    }

    // MARK: Server calls

    private struct LibraryResponse: Decodable, Sendable {
        let entries: [LibraryEntry]
    }

    static func fetchReport(sourceKey: String) async throws -> Report {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let library: LibraryResponse = try await helper.request(path: "api/v1/library")
        let sources: [SumidokuServerSource] = (try? await helper.request(path: "api/v1/sources")) ?? []
        let sourceNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.displayName) })

        var perSeries: [(SeriesEntry, [ChapterGroup])?] = Array(repeating: nil, count: library.entries.count)
        await withTaskGroup(of: (Int, SeriesEntry, [ChapterGroup]).self) { group in
            for (index, entry) in library.entries.enumerated() {
                group.addTask {
                    let chapters: [Chapter] = (try? await helper.request(
                        path: "api/v1/manga/\(entry.id)/chapters"
                    )) ?? []
                    let ignored = ignoredChapterIds(sourceKey: sourceKey, mangaId: entry.id)
                    let visible = chapters.filter { !ignored.contains($0.id) }
                    let seriesEntry = SeriesEntry(
                        entry: entry,
                        sourceName: entry.sourceId.flatMap { sourceNames[$0] } ?? "Unknown source",
                        downloadedCount: chapters.filter { $0.isDownloaded == true }.count,
                        readCount: chapters.filter { $0.isRead == true }.count
                    )
                    return (index, seriesEntry, chapterGroups(
                        mangaId: entry.id,
                        mangaTitle: entry.title,
                        chapters: visible
                    ))
                }
            }
            for await (index, seriesEntry, groups) in group {
                perSeries[index] = (seriesEntry, groups)
            }
        }

        let resolved = perSeries.compactMap { $0 }
        var report = Report()
        report.libraryCount = library.entries.count
        report.seriesGroups = seriesGroups(entries: resolved.map(\.0))
        report.chapterGroups = resolved.flatMap(\.1)
            .sorted {
                if $0.mangaTitle != $1.mangaTitle { return $0.mangaTitle < $1.mangaTitle }
                return $0.chapterNumber < $1.chapterNumber
            }
        report.hidden = library.entries.compactMap { entry in
            let count = ignoredChapterIds(sourceKey: sourceKey, mangaId: entry.id).count
            return count > 0 ? HiddenSeries(mangaId: entry.id, title: entry.title, count: count) : nil
        }
        return report
    }

    // removes from the server library only; downloads and progress
    // stay on the server and come back if it's re-added
    static func removeFromLibrary(sourceKey: String, mangaId: Int) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        try await helper.requestData(
            path: "api/v1/library/\(mangaId)",
            method: "DELETE",
            body: Optional<SumidokuHelper.EmptyBody>.none
        )
    }

    static func markChaptersRead(sourceKey: String, chapterIds: [Int]) async throws {
        struct BatchBody: Encodable, Sendable {
            let chapterIds: [Int]
            let isRead: Bool
        }
        let helper = SumidokuHelper(sourceKey: sourceKey)
        try await helper.requestData(
            path: "api/v1/chapter/batch",
            method: "POST",
            body: BatchBody(chapterIds: chapterIds, isRead: true)
        )
    }
}

// MARK: - View

struct SumidokuDuplicatesView: View {
    let sourceKey: String

    @State private var report: SumidokuDuplicates.Report?
    @State private var failed = false
    @State private var working = false
    @State private var pending: PendingAction?
    @State private var errorMessage: String?

    private struct PendingAction: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmLabel: String
        let action: () async throws -> Void
    }

    var body: some View {
        List {
            if let report {
                if report.isEmpty {
                    Section {
                        Label(
                            "No duplicates found in \(report.libraryCount) library series.",
                            systemImage: "checkmark.circle"
                        )
                        .foregroundStyle(.secondary)
                    }
                }
                if !report.seriesGroups.isEmpty {
                    Section {
                        ForEach(report.seriesGroups) { group in
                            seriesGroupView(group)
                        }
                    } header: {
                        Text("Duplicate Series")
                    } footer: {
                        Text("Same title from more than one source. Removing takes a series out of the server library; its downloads and progress stay on the Pi and come back if you re-add it.")
                    }
                }
                if !report.chapterGroups.isEmpty {
                    Section {
                        ForEach(report.chapterGroups) { group in
                            chapterGroupView(group)
                        }
                    } header: {
                        Text("Duplicate Chapters")
                    } footer: {
                        Text("Same chapter number more than once, usually reuploads or multiple scanlators. Hiding keeps the suggested copy and hides the extras in Aidoku+; the server has no chapter-hide, so they still exist on the Pi. Marking extras read also deletes their downloads if delete-after-read is on.")
                    }
                }
                if !report.hidden.isEmpty {
                    Section("Hidden Chapters") {
                        ForEach(report.hidden) { hidden in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hidden.title).lineLimit(1)
                                    Text("\(hidden.count) hidden").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Restore") {
                                    SumidokuDuplicates.setIgnored(
                                        sourceKey: sourceKey,
                                        mangaId: hidden.mangaId,
                                        chapterIds: []
                                    )
                                    Task { await load() }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            } else if failed {
                Text("Couldn't reach Sumidoku. Check that the server is running.")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
        .navigationTitle("Duplicates")
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending {
                Button(pending.confirmLabel, role: .destructive) {
                    self.pending = nil
                    run(pending.action)
                }
                Button("Cancel", role: .cancel) {
                    self.pending = nil
                }
            }
        } message: {
            Text(pending?.message ?? "")
        }
        .alert(
            "Duplicates",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func seriesGroupView(_ group: SumidokuDuplicates.SeriesGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.entries.first?.entry.title ?? group.normalizedTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            ForEach(group.entries) { item in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.sourceName).font(.subheadline)
                            if item.entry.id == group.suggestedKeeperId {
                                Text("suggested keep")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.green.opacity(0.2))
                                    .clipShape(Capsule())
                            }
                        }
                        Text(item.detailLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Keep this") {
                        confirmKeepSeries(group: group, keeper: item)
                    }
                    .buttonStyle(.bordered)
                    .disabled(working)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func chapterGroupView(_ group: SumidokuDuplicates.ChapterGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(group.mangaTitle) · \(group.numberLabel)")
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            ForEach(group.chapters) { chapter in
                HStack(spacing: 6) {
                    Image(systemName: chapter.id == group.suggestedKeeperId ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chapter.id == group.suggestedKeeperId ? Color.green : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chapter.title?.isEmpty == false ? chapter.title! : group.numberLabel)
                            .font(.subheadline)
                            .lineLimit(1)
                        Text(chapter.detailLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if chapter.id == group.suggestedKeeperId {
                        Text("keep")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }
            HStack {
                Button("Hide \(group.extras.count) extra\(group.extras.count == 1 ? "" : "s")") {
                    confirmHideExtras(group: group, markRead: false)
                }
                .buttonStyle(.bordered)
                .disabled(working)
                Button("Hide + mark read") {
                    confirmHideExtras(group: group, markRead: true)
                }
                .buttonStyle(.bordered)
                .disabled(working)
            }
        }
        .padding(.vertical, 4)
    }

    private func confirmKeepSeries(
        group: SumidokuDuplicates.SeriesGroup,
        keeper: SumidokuDuplicates.SeriesEntry
    ) {
        let removals = group.entries.filter { $0.entry.id != keeper.entry.id }
        let names = removals.map { "\($0.entry.title) (\($0.sourceName))" }.joined(separator: "\n")
        pending = PendingAction(
            title: "Keep \(keeper.sourceName) copy?",
            message: "Remove from the server library:\n\(names)\n\nDownloads and progress stay on the Pi.",
            confirmLabel: "Remove \(removals.count)"
        ) {
            for removal in removals {
                try await SumidokuDuplicates.removeFromLibrary(
                    sourceKey: sourceKey,
                    mangaId: removal.entry.id
                )
            }
        }
    }

    private func confirmHideExtras(group: SumidokuDuplicates.ChapterGroup, markRead: Bool) {
        let extraIds = group.extras.map(\.id)
        pending = PendingAction(
            title: "Hide \(extraIds.count) extra\(extraIds.count == 1 ? "" : "s")?",
            message: markRead
                ? "\(group.mangaTitle) \(group.numberLabel): extras get hidden in Aidoku+ and marked read on the server. Their downloads may be deleted by delete-after-read."
                : "\(group.mangaTitle) \(group.numberLabel): extras get hidden in Aidoku+ only. Restore them anytime from Hidden Chapters below.",
            confirmLabel: markRead ? "Hide + mark read" : "Hide extras"
        ) {
            SumidokuDuplicates.hideChapters(
                sourceKey: sourceKey,
                mangaId: group.mangaId,
                chapterIds: extraIds
            )
            if markRead {
                try await SumidokuDuplicates.markChaptersRead(
                    sourceKey: sourceKey,
                    chapterIds: extraIds
                )
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        working = true
        Task {
            do {
                try await action()
            } catch {
                errorMessage = "That didn't go through. Check the server and try again."
            }
            working = false
            await load()
        }
    }

    private func load() async {
        do {
            report = try await SumidokuDuplicates.fetchReport(sourceKey: sourceKey)
            failed = false
        } catch {
            if report == nil {
                failed = true
            }
        }
    }
}
