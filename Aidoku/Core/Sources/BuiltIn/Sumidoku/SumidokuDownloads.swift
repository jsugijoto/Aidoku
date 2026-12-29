//
//  SumidokuDownloads.swift
//  Aidoku
//
//  queue chapter downloads on the sumidoku server (the pi) from
//  the manga page, instead of downloading to the phone
//

import Foundation

enum SumidokuDownloads {
    static func isSumidoku(sourceKey: String) -> Bool {
        sourceKey == SumidokuSourceRunner.sourceKeyPrefix
            || sourceKey.hasPrefix("\(SumidokuSourceRunner.sourceKeyPrefix).")
    }

    private struct EnqueueBody: Encodable, Sendable {
        let chapterIds: [Int]
    }

    private struct EnqueueResponse: Decodable, Sendable {
        let queued: [Int]
    }

    struct DownloadEntry: Decodable, Sendable {
        let chapterId: Int
        let status: String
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

    // chapter id -> status (queued/downloading/finished/failed)
    static func statuses(sourceKey: String) async -> [Int: String] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        guard let entries: [DownloadEntry] = try? await helper.request(path: "api/v1/downloads") else {
            return [:]
        }
        return Dictionary(entries.map { ($0.chapterId, $0.status) }, uniquingKeysWith: { first, _ in first })
    }
}
