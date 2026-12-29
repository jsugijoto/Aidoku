//
//  SumidokuSource.swift
//  Aidoku
//

import AidokuRunner
import Foundation
import UIKit

extension AidokuRunner.Source {
    static func sumidoku(
        key: String = "sumidoku",
        name: String,
        server: String
    ) -> AidokuRunner.Source {
        .init(
            url: nil,
            key: key,
            name: name,
            version: 1,
            languages: ["multi"],
            urls: UserDefaults.standard.string(forKey: "\(key).server")
                .flatMap { URL(string: $0) }
                .flatMap { [$0] } ?? [],
            contentRating: .safe,
            config: .init(
                languageSelectType: .single
            ),
            staticListings: [],
            staticFilters: [],
            staticSettings: [],
            runner: SumidokuSourceRunner(sourceKey: key, name: name, server: server)
        )
    }
}

actor SumidokuSourceRunner: Runner {
    static let sourceKeyPrefix = "sumidoku"

    let sourceKey: String
    let helper: SumidokuHelper

    let features: SourceFeatures = .init(
        providesListings: true,
        providesHome: true,
        dynamicFilters: true,
        dynamicSettings: true,
        dynamicListings: true,
        providesImageRequests: true,
        providesBaseUrl: true,
        handlesNotifications: true,
        handlesBasicLogin: true
    )

    private var name: String
    private var server: String

    init(sourceKey: String, name: String, server: String) {
        self.sourceKey = sourceKey
        self.helper = .init(sourceKey: sourceKey)
        self.name = name
        self.server = server
    }

    private func getServerSources() async throws -> [SumidokuServerSource] {
        let sources: [SumidokuServerSource] = try await helper.request(path: "api/v1/sources")
        return sources.filter { $0.enabled ?? true }
    }

    // one tab per server source, using its first listing. sources without
    // listings are search-only, which keeps the tab bar short
    func getListings() async throws -> [AidokuRunner.Listing] {
        let sources = try await getServerSources()
        var listings: [(Int, AidokuRunner.Listing)?] = Array(repeating: nil, count: sources.count)
        await withTaskGroup(of: (Int, (Int, AidokuRunner.Listing)?).self) { [helper] taskGroup in
            for (index, source) in sources.enumerated() {
                taskGroup.addTask {
                    let sourceListings: [SumidokuListing]? = try? await helper.request(
                        path: "api/v1/sources/\(source.id)/listings"
                    )
                    guard let listing = sourceListings?.first else {
                        return (index, nil)
                    }
                    return (index, (sourceListings?.count ?? 1, .init(
                        id: "\(source.id)|\(listing.id)",
                        name: source.displayName,
                        kind: listing.kind == "list" ? .list : .default
                    )))
                }
            }
            for await (index, listing) in taskGroup {
                listings[index] = listing
            }
        }
        // multi-listing sources first, so the listing filters are
        // what you see when the source opens instead of a plain grid
        return listings.compactMap { $0 }
            .sorted { $0.0 > $1.0 }
            .map { $0.1 }
    }

    func getMangaList(listing: AidokuRunner.Listing, page: Int) async throws -> AidokuRunner.MangaPageResult {
        let parts = listing.id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { throw SourceError.message("INVALID_LISTING") }
        let listingId = String(parts[1])
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(parts[1])
        let baseUrl = try helper.getConfiguredServer()
        let result: SumidokuMangaPage = try await helper.request(
            path: "api/v1/sources/\(parts[0])/listings/\(listingId)?page=\(page)"
        )
        return .init(
            entries: result.entries.map { $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl) },
            hasNextPage: result.hasNextPage ?? false
        )
    }

    // a source tab shows its built-in listings (popular, hot, ranking...)
    // as filter buttons on top plus a preview row each, instead of
    // flattening every listing into the top tab bar. tapping a button
    // or a row title opens that listing full screen
    // home tab: every source with multiple built-in listings gets
    // its listings as filter buttons, plus a preview row. this is
    // the default tab when the source opens
    func getHome() async throws -> Home {
        let sources = try await getServerSources()
        let baseUrl = try helper.getConfiguredServer()
        var perSource: [[HomeComponent]?] = Array(repeating: nil, count: sources.count)
        await withTaskGroup(of: (Int, [HomeComponent]?).self) { [helper, sourceKey] taskGroup in
            for (index, source) in sources.enumerated() {
                taskGroup.addTask {
                    let sourceListings: [SumidokuListing]? = try? await helper.request(
                        path: "api/v1/sources/\(source.id)/listings"
                    )
                    guard let sourceListings, sourceListings.count > 1,
                          let first = sourceListings.first
                    else {
                        return (index, nil)
                    }
                    var components: [HomeComponent] = [
                        .init(
                            title: source.displayName,
                            value: .filters(sourceListings.map { sourceListing in
                                .init(
                                    title: sourceListing.name ?? sourceListing.id,
                                    values: [.select(id: "listing", value: "\(source.id)|\(sourceListing.id)")]
                                )
                            })
                        )
                    ]
                    let listingId = first.id
                        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? first.id
                    let result: SumidokuMangaPage? = try? await helper.request(
                        path: "api/v1/sources/\(source.id)/listings/\(listingId)?page=1"
                    )
                    if let result, !result.entries.isEmpty {
                        components.append(.init(
                            title: first.name ?? first.id,
                            value: .scroller(
                                entries: result.entries.map {
                                    $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl).intoLink()
                                },
                                listing: .init(
                                    id: "\(source.id)|\(first.id)",
                                    name: first.name ?? first.id,
                                    kind: first.kind == "list" ? .list : .default
                                )
                            )
                        ))
                    }
                    return (index, components)
                }
            }
            for await (index, components) in taskGroup {
                perSource[index] = components
            }
        }
        return .init(components: perSource.compactMap { $0 }.flatMap { $0 })
    }

    func getListingHome(listing: AidokuRunner.Listing) async throws -> Home? {
        let parts = listing.id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let sourceId = String(parts[0])
        let sourceListings: [SumidokuListing] = try await helper.request(
            path: "api/v1/sources/\(sourceId)/listings"
        )
        guard sourceListings.count > 1 else { return nil }

        let baseUrl = try helper.getConfiguredServer()
        var sections: [HomeComponent?] = Array(repeating: nil, count: sourceListings.count)
        await withTaskGroup(of: (Int, HomeComponent?).self) { [helper, sourceKey] taskGroup in
            for (index, sourceListing) in sourceListings.enumerated() {
                taskGroup.addTask {
                    let listingId = sourceListing.id
                        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sourceListing.id
                    let result: SumidokuMangaPage? = try? await helper.request(
                        path: "api/v1/sources/\(sourceId)/listings/\(listingId)?page=1"
                    )
                    guard let result, !result.entries.isEmpty else {
                        return (index, nil)
                    }
                    let name = sourceListing.name ?? sourceListing.id
                    return (index, .init(
                        title: name,
                        value: .scroller(
                            entries: result.entries.map {
                                $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl).intoLink()
                            },
                            listing: .init(
                                id: "\(sourceId)|\(sourceListing.id)",
                                name: name,
                                kind: sourceListing.kind == "list" ? .list : .default
                            )
                        )
                    ))
                }
            }
            for await (index, section) in taskGroup {
                sections[index] = section
            }
        }

        let filters = HomeComponent(
            title: nil,
            value: .filters(sourceListings.map { sourceListing in
                .init(
                    title: sourceListing.name ?? sourceListing.id,
                    values: [.select(id: "listing", value: "\(sourceId)|\(sourceListing.id)")]
                )
            })
        )
        return .init(components: [filters] + sections.compactMap { $0 })
    }

    func getSearchFilters() async throws -> [AidokuRunner.Filter] {
        let sources = try await getServerSources()
        return [
            .init(
                id: "source",
                title: NSLocalizedString("SOURCE"),
                value: .select(.init(
                    options: sources.map(\.displayName) + [NSLocalizedString("ALL_SOURCES")],
                    ids: sources.map { String($0.id) } + ["all"]
                ))
            )
        ]
    }

    func getSearchMangaList(query: String?, page: Int, filters: [AidokuRunner.FilterValue]) async throws -> AidokuRunner.MangaPageResult {
        var selected: String?
        for filter in filters {
            if case let .select(id, value) = filter, !value.isEmpty {
                if id == "listing" {
                    // from the listing filter buttons on a source tab
                    return try await getMangaList(
                        listing: .init(id: value, name: ""),
                        page: page
                    )
                }
                if id == "source" {
                    selected = value
                }
            }
        }
        let query = (query?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) ? nil : query
        let baseUrl = try helper.getConfiguredServer()

        struct SearchBody: Encodable, Sendable {
            let query: String?
            let page: Int
        }
        struct GlobalSearchBody: Encodable, Sendable {
            let query: String
            let page: Int
            let sourceIds: [Int]
        }

        if selected == "all" {
            guard let query else {
                throw SourceError.message("SEARCH_TERM_REQUIRED")
            }
            let sourceIds = try await getServerSources().map(\.id)
            let result: SumidokuGlobalSearch = try await helper.request(
                path: "api/v1/search",
                method: "POST",
                body: GlobalSearchBody(query: query, page: page, sourceIds: sourceIds)
            )
            return .init(
                entries: result.sources.flatMap { section in
                    (section.entries ?? []).map { $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl) }
                },
                hasNextPage: result.sources.contains { $0.hasNextPage ?? false }
            )
        }

        let sourceId: Int
        if let selected, let parsed = Int(selected) {
            sourceId = parsed
        } else if let first = try await getServerSources().first {
            sourceId = first.id
        } else {
            throw SourceError.message("NO_SOURCES_ON_SERVER")
        }
        let result: SumidokuMangaPage = try await helper.request(
            path: "api/v1/sources/\(sourceId)/search",
            method: "POST",
            body: SearchBody(query: query, page: page)
        )
        return .init(
            entries: result.entries.map { $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl) },
            hasNextPage: result.hasNextPage ?? false
        )
    }

    // series from listings/search aren't registered on the server yet,
    // opening one registers it so chapters/downloads/progress work
    private func resolveMangaId(key: String) async throws -> Int {
        if key.hasPrefix("m:"), let id = Int(key.dropFirst(2)) {
            return id
        }
        if key.hasPrefix("s:") {
            let rest = key.dropFirst(2)
            guard let separator = rest.firstIndex(of: ":"),
                  let sourceId = Int(rest[..<separator])
            else {
                throw SourceError.message("INVALID_KEY")
            }
            struct RegisterBody: Encodable, Sendable {
                let sourceId: Int
                let mangaKey: String
            }
            let response: SumidokuIdResponse = try await helper.request(
                path: "api/v1/manga",
                method: "POST",
                body: RegisterBody(sourceId: sourceId, mangaKey: String(rest[rest.index(after: separator)...]))
            )
            return response.id
        }
        throw SourceError.message("INVALID_KEY")
    }

    func getMangaUpdate(manga: AidokuRunner.Manga, needsDetails: Bool, needsChapters: Bool) async throws -> AidokuRunner.Manga {
        let mangaId = try await resolveMangaId(key: manga.key)
        let baseUrl = try helper.getConfiguredServer()
        var manga = manga

        if needsDetails {
            let dto: SumidokuManga = try await helper.request(path: "api/v1/manga/\(mangaId)?refresh=1")
            var inLibrary = dto.inLibrary ?? false
            let addOnOpen = UserDefaults.standard.object(forKey: "\(sourceKey).addToLibrary") as? Bool ?? true
            if addOnOpen && !inLibrary {
                struct LibraryBody: Encodable, Sendable {
                    let mangaId: Int
                }
                if let response: SumidokuManga = try? await helper.request(
                    path: "api/v1/library",
                    method: "POST",
                    body: LibraryBody(mangaId: mangaId)
                ) {
                    inLibrary = response.inLibrary ?? true
                }
            }

            let chapters = manga.chapters
            let originalKey = manga.key
            // keep the key aidoku already knows this series by
            manga = dto.intoManga(sourceKey: sourceKey, baseUrl: baseUrl, keyOverride: originalKey)
            manga.chapters = chapters

            var notes = "Sumidoku ID: \(mangaId)"
            if inLibrary {
                notes = "✓ In your Sumidoku library\n\(notes)"
            }
            if let description = manga.description, !description.isEmpty {
                manga.description = "\(description)\n\n\(notes)"
            } else {
                manga.description = notes
            }
        }

        if needsChapters {
            let chapters: [SumidokuChapter] = try await helper.request(
                path: "api/v1/manga/\(mangaId)/chapters?refresh=1"
            )
            manga.chapters = chapters.map { $0.intoChapter() }
        }
        return manga
    }

    func getPageList(manga: AidokuRunner.Manga, chapter: AidokuRunner.Chapter) async throws -> [AidokuRunner.Page] {
        guard let chapterId = Int(chapter.key) else { throw SourceError.message("INVALID_KEY") }
        let baseUrl = try helper.getConfiguredServer()
        let pages: [SumidokuPage] = try await helper.request(path: "api/v1/chapter/\(chapterId)/pages")
        let total = pages.count
        return pages.enumerated().compactMap { index, page in
            if case let .text(text) = page.content {
                return .init(content: .text(text))
            }
            guard let url = URL(string: "api/v1/chapter/\(chapterId)/page/\(page.index)", relativeTo: baseUrl) else {
                return nil
            }
            return .init(content: .url(url: url, context: [
                "chapterId": "\(chapterId)",
                "pageIndex": "\(index)",
                "pageTotal": "\(total)"
            ]))
        }
    }

    func getImageRequest(url: String, context: PageContext?) async throws -> URLRequest {
        // page requests double as progress reports, throttled like the
        // .aix source did. best effort, never block reading on it
        let writeBack = UserDefaults.standard.object(forKey: "\(sourceKey).progressWriteBack") as? Bool ?? true
        if writeBack,
           let context,
           let chapterId = context["chapterId"],
           let index = context["pageIndex"].flatMap(Int.init),
           let total = context["pageTotal"].flatMap(Int.init),
           total > 0,
           index % 5 == 0 || index == total - 1
        {
            struct ProgressBody: Encodable, Sendable {
                let lastPageRead: Int
                let isRead: Bool
            }
            let helper = helper
            Task {
                _ = try? await helper.requestData(
                    path: "api/v1/chapter/\(chapterId)",
                    method: "PATCH",
                    body: ProgressBody(lastPageRead: index, isRead: index == total - 1)
                )
            }
        }

        guard let url = URL(string: url) else { throw SourceError.message("INVALID_URL") }
        var request = URLRequest(url: url)
        helper.authorize(request: &request)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    func getSettings() async throws -> [Setting] {
        // toggles that default on
        UserDefaults.standard.register(defaults: [
            "\(sourceKey).addToLibrary": true,
            "\(sourceKey).progressWriteBack": true
        ])

        var settings: [Setting] = [
            .init(
                title: "SOURCE_NAME",
                value: .group(.init(
                    footer: "SOURCE_NAME_INFO",
                    items: [
                        .init(
                            key: "name",
                            notification: "name_change",
                            value: .text(.init(
                                placeholder: NSLocalizedString("SUMIDOKU"),
                                returnKeyType: UIReturnKeyType.done.rawValue,
                                autocorrectionDisabled: true,
                                defaultValue: name
                            ))
                        )
                    ]
                ))
            ),
            .init(
                title: "SERVER_URL",
                value: .group(.init(
                    footer: "SERVER_URL_INFO",
                    items: [
                        .init(
                            key: "server",
                            notification: "server_change",
                            refreshes: ["settings", "listings", "content", "filters"],
                            value: .text(.init(
                                placeholder: "http://127.0.0.1:3000",
                                autocapitalizationType: UITextAutocapitalizationType.none.rawValue,
                                keyboardType: UIKeyboardType.URL.rawValue,
                                returnKeyType: UIReturnKeyType.done.rawValue,
                                autocorrectionDisabled: true,
                                defaultValue: server
                            ))
                        )
                    ]
                ))
            ),
            .init(
                title: "API_KEY",
                value: .group(.init(
                    footer: "SUMIDOKU_API_KEY_INFO",
                    items: [
                        .init(
                            key: "apiKey",
                            refreshes: ["listings", "content", "filters"],
                            value: .text(.init(
                                placeholder: NSLocalizedString("API_KEY"),
                                autocapitalizationType: UITextAutocapitalizationType.none.rawValue,
                                returnKeyType: UIReturnKeyType.done.rawValue,
                                autocorrectionDisabled: true
                            ))
                        )
                    ]
                ))
            ),
            .init(
                title: "OTHER_SETTINGS",
                value: .group(.init(
                    items: [
                        .init(
                            key: "addToLibrary",
                            title: "SUMIDOKU_ADD_TO_LIBRARY",
                            value: .toggle(.init(subtitle: "SUMIDOKU_ADD_TO_LIBRARY_INFO"))
                        ),
                        .init(
                            key: "progressWriteBack",
                            title: "SUMIDOKU_PROGRESS_WRITE_BACK",
                            value: .toggle(.init(subtitle: "SUMIDOKU_PROGRESS_WRITE_BACK_INFO"))
                        )
                    ]
                ))
            )
        ]

        let isLoggedIn = UserDefaults.standard.value(forKey: "\(sourceKey).login") != nil
        var shouldShowLogin = isLoggedIn
        if !shouldShowLogin, let serverUrl = try? helper.getConfiguredServer() {
            shouldShowLogin = await SumidokuHelper.checkServer(server: serverUrl) ?? false
        }
        if shouldShowLogin {
            settings.append(
                .init(
                    value: .group(.init(
                        items: [
                            .init(
                                key: "login",
                                title: "LOGIN",
                                notification: "login",
                                requires: "server",
                                refreshes: ["content", "listings", "filters"],
                                value: .login(.init(method: .basic))
                            )
                        ]
                    ))
                )
            )
        }
        return settings
    }

    func getBaseUrl() async throws -> URL? {
        try helper.getConfiguredServer()
    }

    func handleBasicLogin(key _: String, username: String, password: String) async throws -> Bool {
        let server = try helper.getConfiguredServer()
        guard let token = await SumidokuHelper.login(server: server, username: username, password: password) else {
            return false
        }
        UserDefaults.standard.setValue(token, forKey: "\(sourceKey).token")
        return true
    }

    func handleNotification(notification: String) async throws {
        switch notification {
            case "login":
                let isLoggedIn = UserDefaults.standard.value(forKey: "\(sourceKey).login") != nil
                if !isLoggedIn {
                    UserDefaults.standard.removeObject(forKey: "\(sourceKey).token")
                }

            case "name_change":
                let key = "\(sourceKey).name"
                let newValue = UserDefaults.standard.string(forKey: key) ?? ""
                let normalizedValue = newValue.trimmingCharacters(in: .whitespaces)
                if newValue != normalizedValue {
                    UserDefaults.standard.set(normalizedValue, forKey: key)
                    return
                }
                if newValue != name {
                    name = newValue
                    Task {
                        await updateSourceConfig(updateSourceList: true)
                    }
                }

            case "server_change":
                let key = "\(sourceKey).server"
                let newValue = UserDefaults.standard.string(forKey: key) ?? ""
                let normalizedValue = (newValue.last == "/" ? String(newValue[..<newValue.index(before: newValue.endIndex)]) : newValue)
                    .trimmingCharacters(in: .whitespaces)
                if newValue != normalizedValue {
                    UserDefaults.standard.set(normalizedValue, forKey: key)
                    return
                }
                if newValue != server {
                    server = newValue
                    Task {
                        await updateSourceConfig()
                    }
                }

            default:
                break
        }
    }

    private func updateSourceConfig(updateSourceList: Bool = false) async {
        let config = CustomSourceConfig.sumidoku(.init(key: sourceKey, name: name, server: server))
        await SourceManager.shared.updateCustomSource(key: sourceKey, config: config, updateSourceList: updateSourceList)
    }
}
