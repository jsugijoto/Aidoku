//
//  SumidokuDownloads.swift
//  Aidoku
//
//  queue chapter downloads on the sumidoku server (the pi) from
//  the manga page, instead of downloading to the phone, and watch
//  them progress
//

import Foundation

enum SumidokuDownloads {
    static func isSumidoku(sourceKey: String) -> Bool {
        sourceKey == SumidokuSourceRunner.sourceKeyPrefix
            || sourceKey.hasPrefix("\(SumidokuSourceRunner.sourceKeyPrefix).")
    }

    // home links can't push native views, so the downloads link
    // uses this url and HomeLinksView intercepts it
    static func downloadsLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-downloads?sourceKey=\(sourceKey)"
    }

    private struct EnqueueBody: Encodable, Sendable {
        let chapterIds: [Int]
    }

    private struct EnqueueResponse: Decodable, Sendable {
        let queued: [Int]
    }

    struct Entry: Decodable, Sendable, Identifiable {
        let chapterId: Int
        let mangaId: Int
        let mangaTitle: String
        let chapterTitle: String?
        let chapterNumber: Double?
        let volumeNumber: Double?
        let status: String // queued/downloading/paused/error/finished
        let error: String?
        let retries: Int
        // pages done / total pages, only while downloading
        let downloaded: Int?
        let total: Int?
        let createdAt: Int
        let updatedAt: Int

        var id: Int { chapterId }

        var isActive: Bool {
            status == "queued" || status == "downloading" || status == "paused"
        }

        var chapterLabel: String {
            if let chapterNumber {
                let number = chapterNumber == chapterNumber.rounded()
                    ? String(Int(chapterNumber))
                    : String(chapterNumber)
                if let chapterTitle, !chapterTitle.isEmpty {
                    return "Chapter \(number) · \(chapterTitle)"
                }
                return "Chapter \(number)"
            }
            return chapterTitle ?? "Chapter"
        }
    }

    // returns how many chapters were newly queued
    static func enqueue(sourceKey: String, chapterIds: [Int]) async throws -> Int {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let response: EnqueueResponse = try await helper.request(
            path: "api/v1/downloads",
            method: "POST",
            body: EnqueueBody(chapterIds: chapterIds)
        )
        return response.queued.count
    }

    static func entries(sourceKey: String) async throws -> [Entry] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        return try await helper.request(path: "api/v1/downloads")
    }

    // chapter id -> status (queued/downloading/finished/error)
    static func statuses(sourceKey: String) async -> [Int: String] {
        guard let entries = try? await entries(sourceKey: sourceKey) else {
            return [:]
        }
        return Dictionary(entries.map { ($0.chapterId, $0.status) }, uniquingKeysWith: { first, _ in first })
    }

    // retry = queue the chapter again; the server dedupes active
    // rows, so this only revives errored ones
    static func retry(sourceKey: String, chapterIds: [Int]) async throws {
        _ = try await enqueue(sourceKey: sourceKey, chapterIds: chapterIds)
    }

    // dismiss finished + errored rows from the list (files stay)
    static func clearFinished(sourceKey: String) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        _ = try await helper.requestData(
            path: "api/v1/downloads/clear",
            method: "POST",
            body: SumidokuHelper.EmptyBody()
        )
    }

    // remove a download row; for a finished chapter this deletes
    // the file on the server too
    static func delete(sourceKey: String, chapterId: Int) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        _ = try await helper.requestData(
            path: "api/v1/downloads/\(chapterId)",
            method: "DELETE",
            body: Optional<SumidokuHelper.EmptyBody>.none
        )
    }
}
