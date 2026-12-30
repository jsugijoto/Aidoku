//
//  HistoryManager.swift
//  Aidoku
//
//  Created by Skitty on 1/9/23.
//

import AidokuRunner
import CoreData

final class HistoryManager: Sendable {
    static let shared = HistoryManager()
}

extension HistoryManager {
    func setProgress(
        chapterId: ChapterIdentifier,
        chapter: AidokuRunner.Chapter,
        progress: Int,
        totalPages: Int? = nil,
        scrollPosition: Double? = nil,
        completed: Bool
    ) async {
        let mangaId = chapterId.mangaIdentifier
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.setRead(mangaId: mangaId, context: context)
            CoreDataManager.shared.setProgress(
                progress,
                chapterId: chapterId,
                totalPages: totalPages,
                scrollPosition: scrollPosition,
                context: context
            )
            do {
                try context.save()
            } catch {
                LogManager.logger.error("HistoryManager.setProgress: \(error)")
            }
        }
        NotificationCenter.default.post(name: .historySet, object: (chapterId, progress))
        if !completed {
            Task {
                // update page trackers with progress
                await TrackerManager.shared.setProgress(
                    mangaId: mangaId,
                    chapter: chapter,
                    progress: .init(completed: false, page: progress)
                )
            }
        }
    }

    struct ReadingSessionData {
        let startDate: Date
        let endDate: Date
        let pagesRead: Int
    }

    func addSession(chapterId: ChapterIdentifier, data: ReadingSessionData) async {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.createSession(
                chapterId: chapterId,
                data: data,
                context: context
            )
            do {
                try context.save()
            } catch {
                LogManager.logger.error("HistoryManager.addSession: \(error)")
            }
        }
    }

    func addHistory(
        mangaId: MangaIdentifier,
        chapters: [AidokuRunner.Chapter],
        date: Date = Date(),
        skipTracker: Tracker? = nil
    ) async {
        // expand split/combined chapters: reading combined ch3 also
        // marks 3.1/3.2, reading all parts marks ch3 (ChapterReadLogic)
        let storedChapters = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getChapters(mangaId: mangaId, context: context)
                .map { $0.toNewChapter() }
        }
        var allChapters = storedChapters
        for chapter in chapters where !allChapters.contains(where: { $0.key == chapter.key }) {
            allChapters.append(chapter)
        }
        let history = await CoreDataManager.shared.getReadingHistory(mangaId: mangaId)
        let alreadyRead = Set(history.filter { $0.value.page == -1 }.map(\.key))
        let expandedKeys = ChapterReadLogic.expandedReadKeys(
            readKeys: alreadyRead.union(chapters.map(\.key)),
            all: allChapters.map {
                .init(key: $0.key, number: $0.chapterNumber, volume: $0.volumeNumber, locked: $0.locked)
            }
        )
        let chapters = allChapters.filter { expandedKeys.contains($0.key) && !alreadyRead.contains($0.key) }

        // mark each manga as read
        let success = await CoreDataManager.shared.container.performBackgroundTask { context in
            // mark chapters as read
            let success = CoreDataManager.shared.setCompleted(
                chapterIds: chapters.map {
                    .init(sourceKey: mangaId.sourceKey, mangaKey: mangaId.mangaKey, chapterKey: $0.key)
                },
                date: date,
                context: context
            )
            if success {
                CoreDataManager.shared.setRead(
                    mangaId: mangaId,
                    date: date,
                    context: context
                )
                do {
                    try context.save()
                } catch {
                    LogManager.logger.error("HistoryManager.addHistory: \(error.localizedDescription)")
                }
            }
            return success
        }
        guard success else { return }
        NotificationCenter.default.post(
            name: .historyAdded,
            object: chapters.map {
                ChapterIdentifier(sourceKey: mangaId.sourceKey, mangaKey: mangaId.mangaKey, chapterKey: $0.key)
            }
        )
        Task {
            if AppSettings.tracking.updateAfterReading.get() {
                // update tracker with chapter with largest number
                if let maxChapter = chapters.max(by: { $0.chapterNumber ?? 0 < $1.chapterNumber ?? 0 }) {
                    await TrackerManager.shared.setCompleted(
                        mangaId: mangaId,
                        chapter: maxChapter,
                        skipTracker: skipTracker
                    )
                }
            }

            await TrackerManager.shared.setProgress(
                mangaId: mangaId,
                chapters: chapters,
                progress: .init(completed: true, page: 0)
            )

            // sumidoku progress normally syncs via image requests;
            // text chapters have none, so report completion here
            if mangaId.sourceKey.hasPrefix(SumidokuSourceRunner.sourceKeyPrefix) {
                await SumidokuSourceRunner.syncReadChapters(
                    sourceKey: mangaId.sourceKey,
                    chapterKeys: chapters.map(\.key)
                )
            }
        }
    }

    func removeHistory(chapterIds: [ChapterIdentifier]) async {
        guard !chapterIds.isEmpty else { return }
        await CoreDataManager.shared.removeHistory(chapterIds: chapterIds)
        NotificationCenter.default.post(name: .historyRemoved, object: chapterIds)
        Task {
            await TrackerManager.shared.setProgress(
                mangaId: chapterIds[0].mangaIdentifier,
                chapters: chapterIds.map { .init(key: $0.chapterKey) },
                progress: .init(completed: false, page: 0)
            )
        }
    }

    func removeHistory(mangaId: MangaIdentifier) async {
        await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.removeHistory(mangaId: mangaId, context: context)
            try? context.save()
        }
        NotificationCenter.default.post(name: .historyRemoved, object: mangaId)
        Task {
            let chapters = await CoreDataManager.shared.getChapters(mangaId: mangaId)
            await TrackerManager.shared.setProgress(
                mangaId: mangaId,
                chapters: chapters.map { $0.toNew() },
                progress: .init(completed: false, page: 0)
            )
        }
    }
}
