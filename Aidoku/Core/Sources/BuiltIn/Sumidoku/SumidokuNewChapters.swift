//
//  SumidokuNewChapters.swift
//  Aidoku
//
//  new chapters since last seen, from the sumidoku library. two
//  baselines in user defaults, both "highest chapter id seen per
//  series" (server ids only ever grow, backfills included):
//  seen = what the new chapters view has shown, notified = what a
//  local notification already covered. first sight of a series is
//  a silent baseline in both, never a flood. push while the app is
//  closed is the pi watcher's job (ntfy), ios won't poll for us
//

import AidokuRunner
import Foundation
import SwiftUI

enum SumidokuNewChapters {
    static func newChaptersLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-new-chapters?sourceKey=\(sourceKey)"
    }

    struct LibraryEntry: Decodable, Sendable, Identifiable {
        let id: Int
        let title: String
        let chapterCount: Int?
        let unreadCount: Int?
    }

    private struct LibraryResponse: Decodable, Sendable {
        let entries: [LibraryEntry]
        let hasNextPage: Bool?
    }

    struct Chapter: Decodable, Sendable, Identifiable {
        let id: Int
        let chapterNumber: Double?
        let title: String?
        let dateUploaded: Int?
        let isRead: Bool?
        let locked: Bool?
        let trashed: Bool?

        enum CodingKeys: String, CodingKey {
            case id
            case chapterNumber = "chapter_number"
            case title
            case dateUploaded = "date_uploaded"
            case isRead
            case locked
            case trashed
        }

        var label: String {
            let name = title?.trimmingCharacters(in: .whitespaces) ?? ""
            if let chapterNumber {
                let number = chapterNumber == chapterNumber.rounded()
                    ? String(Int(chapterNumber))
                    : String(chapterNumber)
                return name.isEmpty ? "Ch. \(number)" : "Ch. \(number) — \(name)"
            }
            return name.isEmpty ? "Chapter \(id)" : name
        }
    }

    struct SeriesUpdate: Identifiable, Sendable {
        let entry: LibraryEntry
        let newChapters: [Chapter]
        let maxChapterId: Int
        // chapter fetch failed: keep the old floor, never record
        // a first-sight baseline we didn't actually see
        var fetchFailed = false
        var id: Int { entry.id }
    }

    // MARK: - baselines

    private static func seenKey(sourceKey: String) -> String {
        "\(sourceKey).sumidokuNewChapters.seen"
    }

    private static func notifiedKey(sourceKey: String) -> String {
        "\(sourceKey).sumidokuNewChapters.notified"
    }

    // [mangaId: highest chapter id] as a plist-friendly dict.
    // nil means never recorded (first run)
    private static func baseline(forKey key: String) -> [String: Int]? {
        UserDefaults.standard.dictionary(forKey: key) as? [String: Int]
    }

    private static func saveBaseline(_ baseline: [String: Int], forKey key: String) {
        UserDefaults.standard.set(baseline, forKey: key)
    }

    // MARK: - fetch

    // every library series with its chapters newer than the given
    // baseline. series missing from the baseline come back with no
    // new chapters (silent first sight) but do report their max id
    // so the caller can record them
    static func fetchUpdates(
        sourceKey: String,
        baseline: [String: Int]
    ) async throws -> [SeriesUpdate] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let library: LibraryResponse = try await helper.request(path: "api/v1/library")
        var results: [SeriesUpdate?] = Array(repeating: nil, count: library.entries.count)
        await withTaskGroup(of: (Int, SeriesUpdate?).self) { group in
            for (index, entry) in library.entries.enumerated() {
                group.addTask {
                    guard let chapters: [Chapter] = try? await helper.request(
                        path: "api/v1/manga/\(entry.id)/chapters"
                    ) else {
                        return (index, SeriesUpdate(
                            entry: entry, newChapters: [], maxChapterId: 0,
                            fetchFailed: true
                        ))
                    }
                    let live = chapters.filter { $0.trashed != true }
                    let maxId = live.map(\.id).max() ?? 0
                    let floor = baseline[String(entry.id)]
                    let fresh = floor.map { seen in
                        live.filter { $0.id > seen }.sorted {
                            ($0.chapterNumber ?? .infinity, $0.id)
                                < ($1.chapterNumber ?? .infinity, $1.id)
                        }
                    } ?? []
                    return (index, SeriesUpdate(
                        entry: entry, newChapters: fresh, maxChapterId: maxId
                    ))
                }
            }
            for await (index, update) in group {
                results[index] = update
            }
        }
        return results.compactMap { $0 }
    }

    // fold fetched max ids into a baseline, pruning series that
    // left the library. only series in `updates` move; a failed
    // chapter fetch keeps its old floor so nothing is skipped
    private static func advancedBaseline(
        _ baseline: [String: Int],
        updates: [SeriesUpdate],
        onlyIds: Set<Int>? = nil,
        prune: Bool = true
    ) -> [String: Int] {
        var next = baseline
        for update in updates
        where !update.fetchFailed && (onlyIds?.contains(update.entry.id) ?? true) {
            let key = String(update.entry.id)
            next[key] = max(next[key] ?? 0, update.maxChapterId)
        }
        guard prune else { return next }
        let liveIds = Set(updates.map { String($0.entry.id) })
        return next.filter { liveIds.contains($0.key) }
    }

    // MARK: - view data

    // what the new chapters view shows. records first-sight series
    // into the seen baseline right away, but leaves series with
    // genuinely new chapters un-seen until markSeen
    static func loadForView(sourceKey: String) async throws -> [SeriesUpdate] {
        let key = seenKey(sourceKey: sourceKey)
        let stored = baseline(forKey: key)
        let updates = try await fetchUpdates(sourceKey: sourceKey, baseline: stored ?? [:])
        if stored == nil {
            // first open ever: everything is baseline, nothing is new
            saveBaseline(advancedBaseline([:], updates: updates), forKey: key)
            return []
        }
        let firstSight = updates.filter {
            !$0.fetchFailed && stored?[String($0.entry.id)] == nil
        }
        if !firstSight.isEmpty {
            saveBaseline(
                advancedBaseline(stored ?? [:], updates: updates,
                                 onlyIds: Set(firstSight.map(\.entry.id))),
                forKey: key
            )
        }
        return updates
            .filter { !$0.newChapters.isEmpty }
            .sorted { lhs, rhs in
                let a = lhs.newChapters.compactMap(\.dateUploaded).max() ?? 0
                let b = rhs.newChapters.compactMap(\.dateUploaded).max() ?? 0
                if a != b { return a > b }
                return lhs.entry.title < rhs.entry.title
            }
    }

    static func markSeen(sourceKey: String, updates: [SeriesUpdate]) {
        let key = seenKey(sourceKey: sourceKey)
        saveBaseline(
            advancedBaseline(baseline(forKey: key) ?? [:], updates: updates,
                             prune: false),
            forKey: key
        )
    }

    // MARK: - local notifications

    // throttle + single-flight: home links re-render a lot
    private actor CheckGate {
        private var running = false
        private var lastRun: Date?

        func tryBegin(minInterval: TimeInterval) -> Bool {
            if running { return false }
            if let lastRun, Date().timeIntervalSince(lastRun) < minInterval {
                return false
            }
            running = true
            lastRun = Date()
            return true
        }

        func end() { running = false }
    }

    private static let gate = CheckGate()

    // called when the sumidoku home renders. compares against the
    // notified baseline and fires the existing library notification
    // (which itself respects the notify-new-chapters setting).
    // the baseline advances even when the setting is off, so turning
    // it on later doesn't replay old chapters
    static func checkAndNotify(sourceKey: String) async {
        guard await gate.tryBegin(minInterval: 15 * 60) else { return }
        defer { Task { await gate.end() } }

        let key = notifiedKey(sourceKey: sourceKey)
        let stored = baseline(forKey: key)
        guard let updates = try? await fetchUpdates(
            sourceKey: sourceKey, baseline: stored ?? [:]
        ) else { return }

        if stored != nil {
            let summaries = updates
                .filter { !$0.newChapters.isEmpty }
                .map { update in
                    NotificationManager.NewChaptersSummary(
                        mangaIdentifier: MangaIdentifier(
                            sourceKey: sourceKey,
                            mangaKey: "m:\(update.entry.id)"
                        ),
                        mangaTitle: update.entry.title,
                        chapterCount: update.newChapters.count
                    )
                }
            if !summaries.isEmpty {
                await NotificationManager.shared.notifyNewChapters(summaries)
            }
        }
        saveBaseline(advancedBaseline(stored ?? [:], updates: updates), forKey: key)
    }
}

struct SumidokuNewChaptersView: View {
    let sourceKey: String

    @EnvironmentObject private var path: NavigationCoordinator

    @State private var updates: [SumidokuNewChapters.SeriesUpdate] = []
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        List {
            if !loaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if failed {
                Text("Couldn't reach Sumidoku. Check that the server is running and Tailscale is on.")
                    .foregroundStyle(.secondary)
            } else if updates.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("All caught up")
                        .font(.headline)
                    Text("No new chapters since you last checked. Sumidoku checks your library every few hours.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowSeparator(.hidden)
            } else {
                ForEach(updates) { update in
                    Button {
                        open(update)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(update.entry.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer()
                                Text("\(update.newChapters.count) new")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.accentColor)
                            }
                            ForEach(update.newChapters.suffix(3)) { chapter in
                                Text(chapter.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if update.newChapters.count > 3 {
                                Text("+\(update.newChapters.count - 3) more")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let unread = update.entry.unreadCount, unread > 0 {
                                Text("\(unread) unread on the server")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                Text("Local alerts follow Settings → Library → New Chapter Notifications. For a push when the app is closed, the Pi watcher sends one via ntfy.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("New Chapters")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !updates.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Mark All Seen") {
                        SumidokuNewChapters.markSeen(sourceKey: sourceKey, updates: updates)
                        updates = []
                    }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            updates = try await SumidokuNewChapters.loadForView(sourceKey: sourceKey)
            failed = false
        } catch {
            failed = true
        }
        loaded = true
    }

    private func open(_ update: SumidokuNewChapters.SeriesUpdate) {
        // opening a series counts as seeing its new chapters
        SumidokuNewChapters.markSeen(sourceKey: sourceKey, updates: [update])
        updates.removeAll { $0.id == update.id }
        guard let source = SourceManager.shared.store.source(for: sourceKey) else { return }
        let manga = AidokuRunner.Manga(
            sourceKey: sourceKey,
            key: "m:\(update.entry.id)",
            title: update.entry.title
        )
        path.push(MangaViewController(source: source, manga: manga, parent: path.rootViewController))
    }
}
