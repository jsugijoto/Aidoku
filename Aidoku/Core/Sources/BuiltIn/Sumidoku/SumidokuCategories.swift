//
//  SumidokuCategories.swift
//  Aidoku
//
//  sumidoku library categories: list/create/rename/delete on the
//  server, assign series, and mirror them into aidoku's own
//  library categories so the library tab filters by them too
//

import Foundation

enum SumidokuCategories {
    // home links can't push native views, same trick as downloads
    static func categoriesLinkURL(sourceKey: String) -> String {
        "aidokuplus://sumidoku-categories?sourceKey=\(sourceKey)"
    }

    struct Category: Decodable, Sendable, Identifiable, Equatable {
        let id: Int
        let name: String
        let sortOrder: Int
        let isDefault: Bool
        let mangaCount: Int
    }

    struct LibraryEntry: Decodable, Sendable, Identifiable {
        let id: Int
        let title: String
        let categoryIds: [Int]
        let chapterCount: Int?
        let unreadCount: Int?
        let cover: String?
    }

    private struct LibraryResponse: Decodable, Sendable {
        let entries: [LibraryEntry]
    }

    private struct NameBody: Encodable, Sendable {
        let name: String
    }

    private struct SetBody: Encodable, Sendable {
        let categoryIds: [Int]
    }

    static func categories(sourceKey: String) async throws -> [Category] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let categories: [Category] = try await helper.request(path: "api/v1/categories")
        return categories.sorted { $0.sortOrder < $1.sortOrder }
    }

    static func library(sourceKey: String) async throws -> [LibraryEntry] {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        let response: LibraryResponse = try await helper.request(path: "api/v1/library")
        return response.entries
    }

    @discardableResult
    static func create(sourceKey: String, name: String) async throws -> Category {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        return try await helper.request(
            path: "api/v1/categories",
            method: "POST",
            body: NameBody(name: name)
        )
    }

    static func rename(sourceKey: String, id: Int, name: String) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        _ = try await helper.requestData(
            path: "api/v1/categories/\(id)",
            method: "PATCH",
            body: NameBody(name: name)
        )
    }

    static func delete(sourceKey: String, id: Int) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        _ = try await helper.requestData(
            path: "api/v1/categories/\(id)",
            method: "DELETE",
            body: Optional<SumidokuHelper.EmptyBody>.none
        )
    }

    // replace a series' category memberships on the server
    static func setCategories(sourceKey: String, mangaId: Int, categoryIds: [Int]) async throws {
        let helper = SumidokuHelper(sourceKey: sourceKey)
        _ = try await helper.requestData(
            path: "api/v1/manga/\(mangaId)/categories",
            method: "PUT",
            body: SetBody(categoryIds: categoryIds)
        )
    }

    // current memberships for one series, from the library list
    static func categoryIds(sourceKey: String, mangaId: Int) async throws -> [Int] {
        let entries = try await library(sourceKey: sourceKey)
        return entries.first { $0.id == mangaId }?.categoryIds ?? []
    }

    // MARK: mirror into aidoku's native library categories

    // create native categories matching the server names and add
    // library series to them. add-only here so native-only
    // organization isn't clobbered; exact removal happens from
    // the manga page where the identifier is known
    static func mirrorToNative(
        sourceKey: String,
        categories: [Category],
        entries: [LibraryEntry]
    ) async {
        let namesById = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        await MainActor.run {
            let context = CoreDataManager.shared.context
            for category in categories
            where !CoreDataManager.shared.hasCategory(title: category.name, context: context) {
                _ = CoreDataManager.shared.createCategory(title: category.name, context: context)
            }
            try? context.save()
        }
        for entry in entries {
            let names = entry.categoryIds.compactMap { namesById[$0] }
            guard !names.isEmpty else { continue }
            // series shelved from home/library carry the m:<id> key;
            // if this series isn't in the aidoku library under that
            // key the add is a no-op
            await CoreDataManager.shared.addCategoriesToManga(
                mangaId: MangaIdentifier(sourceKey: sourceKey, mangaKey: "m:\(entry.id)"),
                categories: names
            )
        }
    }

    // exact mirror for one series from its manga page: native
    // categories matching server names become exactly the selected
    // set, other native categories are left alone
    static func mirrorAssignment(
        mangaId: MangaIdentifier,
        allServerNames: [String],
        selectedNames: [String]
    ) async {
        await MainActor.run {
            let context = CoreDataManager.shared.context
            for name in allServerNames
            where !CoreDataManager.shared.hasCategory(title: name, context: context) {
                _ = CoreDataManager.shared.createCategory(title: name, context: context)
            }
            try? context.save()
        }
        let current = await CoreDataManager.shared.container.performBackgroundTask { context in
            CoreDataManager.shared.getCategories(mangaId: mangaId, context: context)
                .compactMap(\.title)
        }
        let kept = current.filter { !allServerNames.contains($0) }
        await CoreDataManager.shared.setMangaCategories(
            mangaId: mangaId,
            categories: kept + selectedNames
        )
    }
}
