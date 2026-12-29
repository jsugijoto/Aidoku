//
//  SumidokuDownloadsView.swift
//  Aidoku
//
//  live view of the sumidoku server download queue, grouped by
//  series. refreshes itself while anything is active
//

import SwiftUI

struct SumidokuDownloadsView: View {
    let sourceKey: String

    @State private var entries: [SumidokuDownloads.Entry] = []
    @State private var loaded = false
    @State private var loadFailed = false

    private var active: [SumidokuDownloads.Entry] {
        entries.filter(\.isActive)
    }

    private var failed: [SumidokuDownloads.Entry] {
        entries.filter { $0.status == "error" }
    }

    private var finished: [SumidokuDownloads.Entry] {
        entries.filter { $0.status == "finished" }
    }

    // series with active or failed downloads first, then finished
    private var groups: [(mangaId: Int, title: String, entries: [SumidokuDownloads.Entry])] {
        let grouped = Dictionary(grouping: entries, by: \.mangaId)
        return grouped.values
            .map { group in
                (
                    mangaId: group[0].mangaId,
                    title: group[0].mangaTitle,
                    entries: group.sorted {
                        ($0.chapterNumber ?? .infinity) < ($1.chapterNumber ?? .infinity)
                    }
                )
            }
            .sorted { lhs, rhs in
                let lhsActive = lhs.entries.contains { $0.isActive || $0.status == "error" }
                let rhsActive = rhs.entries.contains { $0.isActive || $0.status == "error" }
                if lhsActive != rhsActive { return lhsActive }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    var body: some View {
        List {
            if !loaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if loadFailed && entries.isEmpty {
                ContentUnavailableViewPlease(
                    "Couldn't Reach Server",
                    systemImage: "server.rack",
                    description: "Check that Sumidoku is running and Tailscale is on."
                )
            } else if entries.isEmpty {
                ContentUnavailableViewPlease(
                    "No Server Downloads",
                    systemImage: "arrow.down.to.line.compact",
                    description: "Queue chapters with Download to Server on a manga page."
                )
            } else {
                Section {
                    summaryRow
                }

                ForEach(groups, id: \.mangaId) { group in
                    Section {
                        ForEach(group.entries) { entry in
                            entryRow(entry)
                        }
                    } header: {
                        groupHeader(group)
                    }
                }

                if !finished.isEmpty || !failed.isEmpty {
                    Section {
                        Button("Clear Finished & Failed") {
                            Task {
                                try? await SumidokuDownloads.clearFinished(sourceKey: sourceKey)
                                await refresh()
                            }
                        }
                    } footer: {
                        Text("Removes them from this list. Downloaded files stay on the server.")
                    }
                }
            }
        }
        .navigationTitle("Server Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await refresh()
        }
        .task {
            await refresh()
            // keep polling while the queue is moving
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                if !active.isEmpty {
                    await refresh()
                }
            }
        }
    }

    private var summaryRow: some View {
        let downloading = entries.filter { $0.status == "downloading" }.count
        let queued = entries.filter { $0.status == "queued" || $0.status == "paused" }.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                summaryCount(downloading, "downloading", color: .blue)
                summaryCount(queued, "queued", color: .secondary)
                summaryCount(finished.count, "finished", color: .green)
                if !failed.isEmpty {
                    summaryCount(failed.count, "failed", color: .red)
                }
            }
            if !active.isEmpty {
                let total = active.count + finished.count
                ProgressView(value: Double(finished.count), total: Double(max(total, 1)))
            }
        }
        .padding(.vertical, 4)
    }

    private func summaryCount(_ count: Int, _ label: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(count)")
                .font(.headline)
                .foregroundStyle(color)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func groupHeader(
        _ group: (mangaId: Int, title: String, entries: [SumidokuDownloads.Entry])
    ) -> some View {
        let done = group.entries.filter { $0.status == "finished" }.count
        let groupActive = group.entries.filter(\.isActive).count
        let groupFailed = group.entries.filter { $0.status == "error" }.count
        var detail = "\(done)/\(group.entries.count) on server"
        if groupActive > 0 {
            detail += " · \(groupActive) in queue"
        }
        if groupFailed > 0 {
            detail += " · \(groupFailed) failed"
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(group.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .textCase(nil)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: SumidokuDownloads.Entry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                statusIcon(entry)
                Text(entry.chapterLabel)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer()
                statusText(entry)
            }
            if entry.status == "downloading",
               let downloaded = entry.downloaded,
               let total = entry.total,
               total > 0 {
                ProgressView(value: Double(downloaded), total: Double(total))
                Text("\(downloaded)/\(total) pages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if entry.status == "error", let error = entry.error, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
        .swipeActions(edge: .trailing) {
            if entry.status == "error" {
                Button("Retry") {
                    Task {
                        try? await SumidokuDownloads.retry(
                            sourceKey: sourceKey,
                            chapterIds: [entry.chapterId]
                        )
                        await refresh()
                    }
                }
                .tint(.blue)
            }
            if entry.status != "downloading" {
                Button("Remove", role: .destructive) {
                    Task {
                        try? await SumidokuDownloads.delete(
                            sourceKey: sourceKey,
                            chapterId: entry.chapterId
                        )
                        await refresh()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusIcon(_ entry: SumidokuDownloads.Entry) -> some View {
        switch entry.status {
            case "finished":
                Image(systemName: "server.rack")
                    .foregroundStyle(.green)
            case "downloading":
                ProgressView()
                    .controlSize(.small)
            case "error":
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            case "paused":
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
            default:
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
        }
    }

    private func statusText(_ entry: SumidokuDownloads.Entry) -> some View {
        let text: String
        switch entry.status {
            case "finished": text = "On server"
            case "downloading": text = "Downloading"
            case "error": text = entry.retries > 0 ? "Failed · \(entry.retries) retries" : "Failed"
            case "paused": text = "Paused"
            default: text = "Queued"
        }
        return Text(text)
            .font(.caption)
            .foregroundStyle(entry.status == "error" ? .red : .secondary)
    }

    private func refresh() async {
        do {
            entries = try await SumidokuDownloads.entries(sourceKey: sourceKey)
            loadFailed = false
        } catch {
            loadFailed = true
        }
        loaded = true
    }
}

// content unavailable view with a fallback for older ios
private struct ContentUnavailableViewPlease: View {
    let title: String
    let systemImage: String
    let description: String

    init(_ title: String, systemImage: String, description: String) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
    }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .listRowSeparator(.hidden)
    }
}
