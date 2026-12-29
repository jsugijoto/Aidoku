//
//  SumidokuUpcoming.swift
//  Aidoku
//
//  expected next chapter dates for library series, estimated from
//  chapter upload cadence on the sumidoku server. no fake
//  precision: batches, hiatus and irregular series say so
//

import Foundation
import SwiftUI

enum SumidokuUpcoming {
    static func upcomingLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-upcoming?sourceKey=\(sourceKey)"
    }

    struct Estimate: Sendable {
        let lastChapterDate: Date
        let expectedDate: Date?
        let rangeStart: Date?
        let rangeEnd: Date?
        let cadenceLabel: String
        let isOverdue: Bool
        let isCompleted: Bool

        var summary: String {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            if isCompleted {
                return "Completed · last chapter \(formatter.string(from: lastChapterDate))"
            }
            guard let expectedDate else {
                return "Release schedule irregular · last chapter \(formatter.string(from: lastChapterDate))"
            }
            if isOverdue {
                return "Overdue, may be on hiatus · last chapter \(formatter.string(from: lastChapterDate)), usually \(cadenceLabel)"
            }
            if let rangeStart, let rangeEnd,
               Calendar.current.dateComponents([.day], from: rangeStart, to: rangeEnd).day ?? 0 > 3 {
                return "Next chapter expected \(formatter.string(from: rangeStart))–\(formatter.string(from: rangeEnd)), usually \(cadenceLabel)"
            }
            return "Next chapter expected ~\(formatter.string(from: expectedDate)), usually \(cadenceLabel)"
        }
    }

    // estimate from chapter upload dates. uploads on the same day
    // count as one release (batch drops), intervals are between
    // release days, median of the last 10
    static func estimate(dates: [Date], completed: Bool, now: Date = Date()) -> Estimate? {
        let calendar = Calendar.current
        let releaseDays = Array(Set(dates.map { calendar.startOfDay(for: $0) })).sorted()
        guard let last = dates.max() else { return nil }
        if completed {
            return .init(
                lastChapterDate: last, expectedDate: nil, rangeStart: nil, rangeEnd: nil,
                cadenceLabel: "", isOverdue: false, isCompleted: true
            )
        }
        let intervals = zip(releaseDays, releaseDays.dropFirst()).map {
            $1.timeIntervalSince($0) / 86400
        }
        let recent = Array(intervals.suffix(10))
        guard recent.count >= 2 else {
            return .init(
                lastChapterDate: last, expectedDate: nil, rangeStart: nil, rangeEnd: nil,
                cadenceLabel: "irregular", isOverdue: false, isCompleted: false
            )
        }
        let sorted = recent.sorted()
        let median = percentile(sorted, 0.5)
        let low = percentile(sorted, 0.25)
        let high = percentile(sorted, 0.75)
        // wild variance means no honest date
        if high > median * 3 && high - low > 30 {
            return .init(
                lastChapterDate: last, expectedDate: nil, rangeStart: nil, rangeEnd: nil,
                cadenceLabel: "irregular", isOverdue: false, isCompleted: false
            )
        }
        let lastDay = calendar.startOfDay(for: last)
        let expected = lastDay.addingTimeInterval(median * 86400)
        let overdue = now > expected.addingTimeInterval(max(median, high - low) * 86400)
        return .init(
            lastChapterDate: last,
            expectedDate: expected,
            rangeStart: lastDay.addingTimeInterval(low * 86400),
            rangeEnd: lastDay.addingTimeInterval(high * 86400),
            cadenceLabel: cadenceLabel(medianDays: median),
            isOverdue: overdue,
            isCompleted: false
        )
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = p * Double(sorted.count - 1)
        let lower = Int(index.rounded(.down))
        let upper = Int(index.rounded(.up))
        if lower == upper { return sorted[lower] }
        return sorted[lower] + (sorted[upper] - sorted[lower]) * (index - Double(lower))
    }

    private static func cadenceLabel(medianDays: Double) -> String {
        switch medianDays {
            case ..<2: return "daily"
            case ..<4: return "every few days"
            case ..<10: return "weekly"
            case ..<18: return "every two weeks"
            case ..<40: return "monthly"
            default: return "every ~\(Int(medianDays.rounded())) days"
        }
    }

    struct LibraryEntry: Decodable, Sendable {
        let id: Int
        let title: String
        let status: String?
        let cover: String?
        let chapterCount: Int?
    }

    private struct LibraryResponse: Decodable, Sendable {
        let entries: [LibraryEntry]
    }

    private struct ChapterDate: Decodable, Sendable {
        let dateUploaded: Int?
        enum CodingKeys: String, CodingKey {
            case dateUploaded = "date_uploaded"
        }
    }

    struct UpcomingSeries: Identifiable, Sendable {
        let entry: LibraryEntry
        let estimate: Estimate?
        var id: Int { entry.id }
    }

    static func fetchUpcoming(sourceKey: String) async throws -> [UpcomingSeries] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let library: LibraryResponse = try await helper.request(path: "api/v1/library")
        var results: [UpcomingSeries?] = Array(repeating: nil, count: library.entries.count)
        await withTaskGroup(of: (Int, UpcomingSeries).self) { group in
            for (index, entry) in library.entries.enumerated() {
                group.addTask {
                    let chapters: [ChapterDate] = (try? await helper.request(
                        path: "api/v1/manga/\(entry.id)/chapters"
                    )) ?? []
                    let dates = chapters.compactMap { chapter in
                        chapter.dateUploaded.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                    }
                    let completed = entry.status?.lowercased() == "completed"
                    return (index, UpcomingSeries(
                        entry: entry,
                        estimate: estimate(dates: dates, completed: completed)
                    ))
                }
            }
            for await (index, series) in group {
                results[index] = series
            }
        }
        return results.compactMap { $0 }.sorted { lhs, rhs in
            let a = lhs.estimate?.expectedDate ?? .distantFuture
            let b = rhs.estimate?.expectedDate ?? .distantFuture
            if a != b { return a < b }
            return lhs.entry.title < rhs.entry.title
        }
    }
}

struct SumidokuUpcomingView: View {
    let sourceKey: String

    @State private var series: [SumidokuUpcoming.UpcomingSeries] = []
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
            } else if failed {
                Text("Couldn't reach Sumidoku. Check that the server is running.")
                    .foregroundStyle(.secondary)
            } else if series.isEmpty {
                Text("No library series on the server yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(series) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.entry.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(item.estimate?.summary ?? "No chapter dates on the server")
                            .font(.caption)
                            .foregroundStyle(
                                item.estimate?.isOverdue == true ? Color.orange : Color.secondary
                            )
                    }
                    .padding(.vertical, 2)
                }
                Text("Estimates come from each series' recent upload cadence on the server. Batch releases and hiatuses make them rough.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Upcoming Chapters")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            series = try await SumidokuUpcoming.fetchUpcoming(sourceKey: sourceKey)
            failed = false
        } catch {
            failed = true
        }
        loaded = true
    }
}
