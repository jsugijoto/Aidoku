//
//  SumidokuMerged.swift
//  Aidoku
//
//  merged series view: the same manga/manhwa often exists on
//  several server sources with different chapter counts (comix
//  may be ahead of flame, asura has a chapter 0, etc). when a
//  series opens, exact-title matches on other enabled sources
//  are linked and their chapters unioned into one list, each
//  chapter badged with its origin source. reading streams from
//  whichever source that chapter came from. links are cached
//  per series and can be unlinked from the merged series view;
//  unlinked matches are never re-linked automatically
//

import AidokuRunner
import Foundation
import SwiftUI

enum SumidokuMerged {
    static func mergedLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-merged?sourceKey=\(sourceKey)"
    }

    static func isEnabled(sourceKey: String) -> Bool {
        UserDefaults.standard.object(forKey: "\(sourceKey).mergeSources") as? Bool ?? true
    }

    // MARK: Models

    struct Link: Codable, Sendable, Identifiable {
        let mangaId: Int
        let sourceId: Int
        let sourceName: String
        let title: String
        var chapterCount: Int
        let confidence: String // "High" or "Medium"
        var linkedAt: Int // epoch seconds, discovery cache stamp

        var id: Int { mangaId }
    }

    struct MergedChapter: Sendable {
        let chapter: SumidokuDuplicates.Chapter
        let sourceName: String
        let isCanonical: Bool
        let sourceChapterCount: Int

        // higher wins when two sources have the same chapter:
        // downloaded/read copies first, then the series' own
        // source, then the source with the most chapters
        var score: Int {
            var score = 0
            if chapter.isDownloaded == true { score += 100 }
            if chapter.isRead == true { score += 60 }
            if (chapter.lastPageRead ?? 0) > 0 { score += 30 }
            if isCanonical { score += 40 }
            if chapter.isOfficial { score += 25 }
            if chapter.locked == true { score -= 50 }
            score += min(sourceChapterCount, 500) / 25
            return score
        }

        func intoChapter() -> AidokuRunner.Chapter {
            // origin badge rides in the scanlator line, which the
            // chapter list already shows
            var scanlators = sourceName.isEmpty ? [] : [sourceName]
            for name in chapter.scanlators ?? [] where !scanlators.contains(name) {
                scanlators.append(name)
            }
            return .init(
                key: "\(chapter.id)",
                title: chapter.title?.isEmpty == false ? chapter.title : nil,
                chapterNumber: chapter.chapterNumber.map { Float($0) },
                volumeNumber: chapter.volumeNumber.map { Float($0) },
                dateUploaded: chapter.dateUploaded.map {
                    Date(timeIntervalSince1970: TimeInterval($0))
                },
                scanlators: scanlators.isEmpty ? nil : scanlators,
                url: nil,
                language: chapter.language?.isEmpty == false ? chapter.language : nil,
                locked: chapter.locked ?? false
            )
        }
    }

    struct Result: Sendable {
        let chapters: [MergedChapter]
        let links: [Link]
        let canonicalCount: Int

        var summary: String? {
            guard !links.isEmpty else { return nil }
            let parts = links.map { "\($0.sourceName) (\($0.chapterCount) chapters)" }
            return "Merged from \(links.count + 1) sources: this source (\(canonicalCount) chapters), "
                + parts.joined(separator: ", ")
                + ". Chapters are badged with their origin source."
        }
    }

    // MARK: Matching (pure, tested)

    // exact normalized title only. "Solo Leveling" matches
    // "Solo Leveling [Webtoon]" but never "Solo Leveling:
    // Ragnarok" or "Solo Leveling (Volume)"
    static func isTitleMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = SumidokuDuplicates.normalizedTitle(lhs)
        let b = SumidokuDuplicates.normalizedTitle(rhs)
        return !a.isEmpty && a == b
    }

    // author guard: when both sides list authors, at least one
    // name token must overlap, so same-title different-series
    // don't merge. missing author data doesn't block the match,
    // it just lowers confidence
    static func authorVerdict(canonical: [String], candidate: [String]) -> String? {
        let a = authorTokens(canonical)
        let b = authorTokens(candidate)
        if a.isEmpty || b.isEmpty { return "Medium" }
        return a.isDisjoint(with: b) ? nil : "High"
    }

    private static func authorTokens(_ authors: [String]) -> Set<String> {
        var tokens: Set<String> = []
        for author in authors {
            let folded = author.folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: .current
            ).lowercased()
            for word in folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                if word.count >= 3 {
                    tokens.insert(String(word))
                }
            }
        }
        return tokens
    }

    // union by chapter number + language. unnumbered chapters
    // only come from the canonical source: without a number
    // there's no safe way to tell duplicates from extras
    static func union(_ groups: [[MergedChapter]]) -> [MergedChapter] {
        var best: [String: MergedChapter] = [:]
        var unnumbered: [MergedChapter] = []
        for group in groups {
            for item in group {
                guard let number = item.chapter.chapterNumber else {
                    if item.isCanonical { unnumbered.append(item) }
                    continue
                }
                let rounded = (number * 1000).rounded() / 1000
                let key = "\(rounded)|\(item.chapter.language ?? "en")"
                if let existing = best[key] {
                    if item.score > existing.score
                        || (item.score == existing.score
                            && (item.chapter.dateUploaded ?? 0) > (existing.chapter.dateUploaded ?? 0)) {
                        best[key] = item
                    }
                } else {
                    best[key] = item
                }
            }
        }
        return (Array(best.values) + unnumbered).sorted {
            ($0.chapter.chapterNumber ?? -1) > ($1.chapter.chapterNumber ?? -1)
        }
    }

    // MARK: Link storage

    private static func linksKey(sourceKey: String) -> String { "\(sourceKey).mergedLinks" }
    private static func blacklistKey(sourceKey: String) -> String { "\(sourceKey).mergedBlacklist" }

    static func links(sourceKey: String, mangaId: Int) -> [Link] {
        let stored = UserDefaults.standard.dictionary(forKey: linksKey(sourceKey: sourceKey)) ?? [:]
        guard let data = stored[String(mangaId)] as? Data else { return [] }
        return (try? JSONDecoder().decode([Link].self, from: data)) ?? []
    }

    static func allLinks(sourceKey: String) -> [(mangaId: Int, links: [Link])] {
        // decode from the one dictionary read; calling links() per
        // key re-read the whole defaults dict every time
        let stored = UserDefaults.standard.dictionary(forKey: linksKey(sourceKey: sourceKey)) ?? [:]
        let decoder = JSONDecoder()
        return stored.compactMap { key, value in
            guard let mangaId = Int(key), let data = value as? Data,
                  let found = try? decoder.decode([Link].self, from: data),
                  !found.isEmpty
            else { return nil }
            return (mangaId, found)
        }.sorted { $0.mangaId < $1.mangaId }
    }

    private static func saveLinks(sourceKey: String, mangaId: Int, links: [Link]) {
        var stored = UserDefaults.standard.dictionary(forKey: linksKey(sourceKey: sourceKey)) ?? [:]
        if links.isEmpty {
            stored.removeValue(forKey: String(mangaId))
        } else if let data = try? JSONEncoder().encode(links) {
            stored[String(mangaId)] = data
        }
        UserDefaults.standard.set(stored, forKey: linksKey(sourceKey: sourceKey))
    }

    static func blacklist(sourceKey: String, mangaId: Int) -> Set<Int> {
        let stored = UserDefaults.standard.dictionary(forKey: blacklistKey(sourceKey: sourceKey)) ?? [:]
        return Set(stored[String(mangaId)] as? [Int] ?? [])
    }

    // unlink = drop the link and remember not to re-link it
    static func unlink(sourceKey: String, mangaId: Int, linkedMangaId: Int) {
        saveLinks(
            sourceKey: sourceKey,
            mangaId: mangaId,
            links: links(sourceKey: sourceKey, mangaId: mangaId).filter { $0.mangaId != linkedMangaId }
        )
        var stored = UserDefaults.standard.dictionary(forKey: blacklistKey(sourceKey: sourceKey)) ?? [:]
        var ids = Set(stored[String(mangaId)] as? [Int] ?? [])
        ids.insert(linkedMangaId)
        stored[String(mangaId)] = Array(ids).sorted()
        UserDefaults.standard.set(stored, forKey: blacklistKey(sourceKey: sourceKey))
    }

    // MARK: Server flow

    private struct SearchBody: Encodable, Sendable {
        let query: String
        let page: Int
        let sourceIds: [Int]
    }

    private struct RegisterBody: Encodable, Sendable {
        let sourceId: Int
        let mangaKey: String
    }

    // discovery (global search + register) is the slow part, so
    // links are reused for a week; chapter lists for linked
    // series come from the server cache without a refresh
    private static let discoveryTTL: TimeInterval = 7 * 24 * 3600

    static func mergedChapters(
        sourceKey: String,
        helper: SumidokuHelper,
        mangaId: Int,
        title: String,
        canonicalSourceId: Int?,
        canonicalAuthors: [String],
        canonicalChapters: [SumidokuDuplicates.Chapter],
        canonicalSourceName: String,
        enabledSources: [SumidokuServerSource]
    ) async -> Result {
        let canonical = canonicalChapters.map {
            MergedChapter(
                chapter: $0,
                sourceName: canonicalSourceName,
                isCanonical: true,
                sourceChapterCount: canonicalChapters.count
            )
        }
        let fallback = Result(
            chapters: union([canonical]),
            links: [],
            canonicalCount: canonicalChapters.count
        )
        guard isEnabled(sourceKey: sourceKey), !title.isEmpty else { return fallback }

        let blocked = blacklist(sourceKey: sourceKey, mangaId: mangaId)
        var currentLinks = links(sourceKey: sourceKey, mangaId: mangaId)
            .filter { !blocked.contains($0.mangaId) }
        let fresh = currentLinks.allSatisfy {
            Date().timeIntervalSince1970 - TimeInterval($0.linkedAt) < discoveryTTL
        }
        if currentLinks.isEmpty || !fresh {
            // discovery registers copies on other sources, and
            // registering can be very slow (comix paces chapter
            // pagination, ~37s measured for one series). never
            // block the chapter list on it: give it a few
            // seconds, otherwise show this source's chapters now
            // and let discovery finish in the background, saving
            // links so the next open merges instantly
            let discovered = await withTimeout(seconds: 4) {
                let found = await discover(
                    helper: helper,
                    title: title,
                    canonicalSourceId: canonicalSourceId,
                    canonicalAuthors: canonicalAuthors,
                    enabledSources: enabledSources,
                    blocked: blocked
                )
                if !found.isEmpty {
                    saveLinks(sourceKey: sourceKey, mangaId: mangaId, links: found)
                }
                return found
            }
            // a failed or slow discovery keeps whatever links
            // we already had
            if let discovered, !discovered.isEmpty {
                currentLinks = discovered
            }
        }
        guard !currentLinks.isEmpty else { return fallback }

        // linked chapter lists come from the server cache and
        // are normally fast; cap the wait anyway so a slow
        // source can't hold the page hostage
        let linksToFetch = currentLinks
        let fetched = await withTimeout(seconds: 8) {
            var groups: [[MergedChapter]] = [canonical]
            var resolvedLinks: [Link] = []
            await withTaskGroup(of: (Link, [MergedChapter])?.self) { group in
                for link in linksToFetch {
                    group.addTask {
                        let chapters: [SumidokuDuplicates.Chapter]? = try? await helper.request(
                            path: "api/v1/manga/\(link.mangaId)/chapters"
                        )
                        guard let chapters, !chapters.isEmpty else { return nil }
                        var updated = link
                        updated.chapterCount = chapters.count
                        return (updated, chapters.map {
                            MergedChapter(
                                chapter: $0,
                                sourceName: link.sourceName,
                                isCanonical: false,
                                sourceChapterCount: chapters.count
                            )
                        })
                    }
                }
                for await item in group {
                    if let item {
                        resolvedLinks.append(item.0)
                        groups.append(item.1)
                    }
                }
            }
            return (groups: groups, links: resolvedLinks)
        }
        guard let fetched, !fetched.links.isEmpty else { return fallback }
        let groups = fetched.groups
        var resolvedLinks = fetched.links
        resolvedLinks.sort { $0.chapterCount > $1.chapterCount }
        saveLinks(sourceKey: sourceKey, mangaId: mangaId, links: resolvedLinks)
        return Result(
            chapters: union(groups),
            links: resolvedLinks,
            canonicalCount: canonicalChapters.count
        )
    }

    // run an operation with a deadline; on timeout return nil
    // and let the operation finish in the background (its side
    // effects, like saving discovered links, still land)
    static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let box = ResumeBox(continuation)
            Task {
                box.resume(await operation())
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                box.resume(nil)
            }
        }
    }

    private final class ResumeBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: T?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    private static func discover(
        helper: SumidokuHelper,
        title: String,
        canonicalSourceId: Int?,
        canonicalAuthors: [String],
        enabledSources: [SumidokuServerSource],
        blocked: Set<Int>
    ) async -> [Link] {
        let sourceIds = enabledSources.map(\.id).filter { $0 != canonicalSourceId }
        guard !sourceIds.isEmpty else { return [] }
        let search: SumidokuGlobalSearch? = try? await helper.request(
            path: "api/v1/search",
            method: "POST",
            body: SearchBody(query: title, page: 1, sourceIds: sourceIds)
        )
        guard let search else { return [] }
        let sourceNames = Dictionary(uniqueKeysWithValues: enabledSources.map { ($0.id, $0.name) })

        // one exact-title candidate per source, first hit wins
        var candidates: [SumidokuManga] = []
        var seenSources: Set<Int> = []
        for entry in search.sources.flatMap({ $0.entries ?? [] }) {
            guard let sourceId = entry.sourceId,
                  sourceId != canonicalSourceId,
                  !seenSources.contains(sourceId),
                  isTitleMatch(entry.title, title)
            else { continue }
            seenSources.insert(sourceId)
            candidates.append(entry)
            if candidates.count >= 8 { break }
        }

        var found: [Link] = []
        await withTaskGroup(of: Link?.self) { group in
            for candidate in candidates {
                group.addTask {
                    guard let sourceId = candidate.sourceId else { return nil }
                    // registering does not add to the library; a
                    // waf-blocked source (comix) just fails here
                    // and is skipped until it can register
                    let registered: SumidokuIdResponse? = try? await helper.request(
                        path: "api/v1/manga",
                        method: "POST",
                        body: RegisterBody(sourceId: sourceId, mangaKey: candidate.key)
                    )
                    guard let registered, !blocked.contains(registered.id) else { return nil }
                    let details: SumidokuManga? = try? await helper.request(
                        path: "api/v1/manga/\(registered.id)"
                    )
                    guard let confidence = authorVerdict(
                        canonical: canonicalAuthors,
                        candidate: details?.authors ?? candidate.authors ?? []
                    ) else { return nil }
                    return Link(
                        mangaId: registered.id,
                        sourceId: sourceId,
                        sourceName: sourceNames[sourceId] ?? "Source \(sourceId)",
                        title: candidate.title,
                        chapterCount: 0,
                        confidence: confidence,
                        linkedAt: Int(Date().timeIntervalSince1970)
                    )
                }
            }
            for await link in group {
                if let link { found.append(link) }
            }
        }
        return found
    }

    // MARK: Progress sync

    // finishing a chapter marks the same chapter number read on
    // every linked copy, so unread counts agree everywhere
    static func syncProgress(
        sourceKey: String,
        helper: SumidokuHelper,
        mangaId: Int,
        chapterNumber: Double
    ) async {
        let linked = links(sourceKey: sourceKey, mangaId: mangaId)
        guard !linked.isEmpty else { return }
        struct BatchBody: Encodable, Sendable {
            let chapterIds: [Int]
            let isRead: Bool
        }
        await withTaskGroup(of: Void.self) { group in
            for link in linked {
                group.addTask {
                    let chapters: [SumidokuDuplicates.Chapter]? = try? await helper.request(
                        path: "api/v1/manga/\(link.mangaId)/chapters"
                    )
                    let ids = (chapters ?? []).filter {
                        $0.isRead != true
                            && $0.chapterNumber.map { abs($0 - chapterNumber) < 0.001 } == true
                    }.map(\.id)
                    guard !ids.isEmpty else { return }
                    _ = try? await helper.requestData(
                        path: "api/v1/chapter/batch",
                        method: "POST",
                        body: BatchBody(chapterIds: ids, isRead: true)
                    )
                }
            }
        }
    }
}

// MARK: - View

struct SumidokuMergedView: View {
    let sourceKey: String

    @State private var groups: [(mangaId: Int, links: [SumidokuMerged.Link])] = []
    @State private var titles: [Int: String] = [:]

    var body: some View {
        List {
            if groups.isEmpty {
                Section {
                    Label(
                        "No merged series yet. Open a series that exists on more than one source and its chapters get merged automatically.",
                        systemImage: "square.stack.3d.up"
                    )
                    .foregroundStyle(.secondary)
                }
            }
            ForEach(groups, id: \.mangaId) { group in
                Section(titles[group.mangaId] ?? "Sumidoku ID \(group.mangaId)") {
                    ForEach(group.links) { link in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.sourceName).font(.subheadline)
                                Text("\(link.chapterCount) chapters · \(link.confidence) confidence match")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Unlink", role: .destructive) {
                                SumidokuMerged.unlink(
                                    sourceKey: sourceKey,
                                    mangaId: group.mangaId,
                                    linkedMangaId: link.mangaId
                                )
                                reload()
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            Section {
            } footer: {
                Text("Matches need the exact same title on another enabled source; when both sides list authors, a name must overlap. Unlinking is remembered, that copy won't be re-linked. Turn merging off in the Sumidoku source settings under Other Settings.")
            }
        }
        .navigationTitle("Merged Series")
        .task {
            reload()
            await loadTitles()
        }
        .refreshable {
            reload()
            await loadTitles()
        }
    }

    private func reload() {
        groups = SumidokuMerged.allLinks(sourceKey: sourceKey)
    }

    private func loadTitles() async {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        for group in groups where titles[group.mangaId] == nil {
            if let manga: SumidokuManga = try? await helper.request(
                path: "api/v1/manga/\(group.mangaId)"
            ) {
                titles[group.mangaId] = manga.title
            }
        }
    }
}
