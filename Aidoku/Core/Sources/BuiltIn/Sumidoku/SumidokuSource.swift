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

extension Notification.Name {
    static let sumidokuPartialManga = Self("sumidokuPartialManga")
}

actor SumidokuSourceRunner: Runner {
    static let sourceKeyPrefix = "sumidoku"

    static func postPartial(_ manga: AidokuRunner.Manga) {
        NotificationCenter.default.post(
            name: .sumidokuPartialManga,
            object: manga
        )
    }

    let sourceKey: String
    let helper: SumidokuHelper

    // partial manga snapshots while a series registers or
    // refreshes server-side go out as notifications (the
    // runner partial publisher can't be created outside
    // AidokuRunner), so the chapter list fills in page by
    // page instead of after the whole scrape
    // series with a background chapter refresh already running,
    // and when each last refreshed, so library-wide update
    // checks don't turn into a scrape storm
    private var backgroundRefreshing: Set<String> = []
    private var lastBackgroundRefresh: [String: Date] = [:]

    let features: SourceFeatures = .init(
        providesListings: true,
        providesHome: true,
        dynamicFilters: true,
        dynamicSettings: true,
        dynamicListings: true,
        providesImageRequests: true,
        providesBaseUrl: true,
        handlesNotifications: true,
        handlesBasicLogin: true,
        handlesWebLogin: true
    )

    private var name: String
    private var server: String
    // last source picked in search, so the filter list can show
    // that source's own filters
    private var selectedSearchSource: String?
    var trackedSettings: [String: TrackedSetting] = [:]
    // every screen asks for the source list; cache it briefly
    // instead of a round trip per tab/search/settings open
    private var sourcesCache: (key: String, at: Date, sources: [SumidokuServerSource])?

    init(sourceKey: String, name: String, server: String) {
        self.sourceKey = sourceKey
        self.helper = .init(sourceKey: sourceKey)
        self.name = name
        self.server = server
    }

    private var hideAdult: Bool {
        UserDefaults.standard.object(forKey: "\(sourceKey).hideAdult") as? Bool ?? true
    }

    private var englishOnly: Bool {
        UserDefaults.standard.object(forKey: "\(sourceKey).englishOnly") as? Bool ?? true
    }

    func getServerSources() async throws -> [SumidokuServerSource] {
        let cacheKey = "\(server)|\(hideAdult)|\(englishOnly)"
        if let cached = sourcesCache, cached.key == cacheKey,
           Date().timeIntervalSince(cached.at) < 60 {
            return cached.sources
        }
        if sourcesCache == nil,
           let disk: (age: TimeInterval, value: [SumidokuServerSource]) =
               Self.diskGet("sources.\(cacheKey)"),
           disk.age < 86400 {
            sourcesCache = (cacheKey, Date(timeIntervalSinceNow: -disk.age), disk.value)
            // refresh in background for next time
            Task { _ = try? await self.refreshServerSources(cacheKey: cacheKey) }
            return disk.value
        }
        return try await refreshServerSources(cacheKey: cacheKey)
    }

    private func refreshServerSources(cacheKey: String) async throws -> [SumidokuServerSource] {
        let sources: [SumidokuServerSource] = try await helper.request(path: "api/v1/sources")
        let visible = sources.filter { source in
            guard source.enabled ?? true else { return false }
            // primarily-nsfw sources (contentRating 2, e.g. toonily)
            // have no per-entry rating/tags to filter on, so hide
            // the whole source from tabs, home and search
            if hideAdult, (source.contentRating ?? 0) >= 2 {
                return false
            }
            if englishOnly {
                let languages = source.languages ?? []
                // multi-language sources stay: the server-side
                // language setting defaults to english for them
                if !languages.isEmpty && !languages.contains("en") {
                    return false
                }
            }
            return true
        }
        sourcesCache = (cacheKey, Date(), visible)
        Self.diskSet("sources.\(cacheKey)", visible)
        return visible
    }

    private func visible(_ entries: [SumidokuManga]) -> [SumidokuManga] {
        guard hideAdult else { return entries }
        return entries.filter { !$0.isAdult }
    }

    // persistent stale-while-revalidate cache: home/tabs render
    // instantly from disk on relaunch, fresh data lands in the
    // background for the next open. server scrapes are the slow
    // part, so never block first paint on them when we have a
    // recent-enough copy
    struct DiskCached<T: Codable>: Codable {
        let at: Double
        let value: T
    }

    static func diskGet<T: Codable>(_ key: String) -> (age: TimeInterval, value: T)? {
        guard let data = UserDefaults.standard.data(forKey: "sumidokuCache.\(key)"),
              let cached = try? JSONDecoder().decode(DiskCached<T>.self, from: data)
        else { return nil }
        return (Date().timeIntervalSince1970 - cached.at, cached.value)
    }

    static func diskSet<T: Codable>(_ key: String, _ value: T) {
        let cached = DiskCached(at: Date().timeIntervalSince1970, value: value)
        if let data = try? JSONEncoder().encode(cached) {
            UserDefaults.standard.set(data, forKey: "sumidokuCache.\(key)")
        }
    }


    // a browse option for a server source: either a real listing, or
    // a sort order served through search (for sources with one or no
    // listings, like asura, weeb central and toonily)
    struct ListingOption: Codable, Sendable {
        let id: String // listing id, or "sort:<filterId>:<index>"
        let name: String
        let isList: Bool
    }

    // listings + filters per source change rarely, but every
    // tab/home/settings open used to refetch both, sequentially,
    // for every source. cache options for 10 minutes and fetch
    // the two metadata calls in parallel on a miss
    private static let optionsCache = OptionsCache()

    final class OptionsCache: @unchecked Sendable {
        private var cache: [Int: (at: Date, options: [ListingOption])] = [:]
        private let lock = NSLock()

        func get(_ sourceId: Int) -> [ListingOption]? {
            lock.lock()
            defer { lock.unlock() }
            guard let hit = cache[sourceId],
                  Date().timeIntervalSince(hit.at) < 600 else { return nil }
            return hit.options
        }

        func set(_ sourceId: Int, _ options: [ListingOption]) {
            lock.lock()
            defer { lock.unlock() }
            cache[sourceId] = (Date(), options)
        }
    }

    static func listingOptions(helper: SumidokuHelper, sourceId: Int) async -> [ListingOption] {
        if let cached = optionsCache.get(sourceId) {
            return cached
        }
        if let disk: (age: TimeInterval, value: [ListingOption]) =
            diskGet("options.\(sourceId)"), disk.age < 86400 {
            optionsCache.set(sourceId, disk.value)
            Task { _ = await fetchListingOptions(helper: helper, sourceId: sourceId) }
            return disk.value
        }
        return await fetchListingOptions(helper: helper, sourceId: sourceId)
    }

    private static func fetchListingOptions(
        helper: SumidokuHelper,
        sourceId: Int
    ) async -> [ListingOption] {
        var options: [ListingOption] = []
        async let listingsTask: [SumidokuListing]? = try? await helper.request(
            path: "api/v1/sources/\(sourceId)/listings"
        )
        async let filtersTask = cachedFilters(helper: helper, sourceId: sourceId)
        let listings = await listingsTask
        for listing in listings ?? [] {
            options.append(.init(
                id: listing.id,
                name: listing.name ?? listing.id,
                isList: listing.kind == "list"
            ))
        }
        let filters = await filtersTask
        for filter in filters ?? [] where filter.type == "sort" {
            for (index, name) in (filter.options ?? []).enumerated() {
                // relevance sorts are meaningless without a query, and
                // skip names a real listing already covers
                if ["best match", "relevence", "relevance"].contains(name.lowercased()) {
                    continue
                }
                if options.contains(where: { $0.name.lowercased() == name.lowercased() }) {
                    continue
                }
                options.append(.init(
                    id: "sort:\(filter.id):\(index)",
                    name: name,
                    isList: false
                ))
            }
        }
        if !options.isEmpty {
            optionsCache.set(sourceId, options)
            diskSet("options.\(sourceId)", options)
        }
        return options
    }

    // shared filter metadata cache (adult exclusions, listing
    // options, search filters all need the same doc)
    static func cachedFilters(helper: SumidokuHelper, sourceId: Int) async -> [SumidokuFilter] {
        if let cached = filterCache.get(sourceId) {
            return cached
        }
        let filters: [SumidokuFilter] = (try? await helper.request(
            path: "api/v1/sources/\(sourceId)/filters"
        )) ?? []
        if !filters.isEmpty {
            filterCache.set(sourceId, filters)
        }
        return filters
    }

    // listing pages are server-side scrapes (webtoon latest is
    // 600+ entries and seconds slow); cache each page briefly so
    // home, tab and back-navigation don't rescrape it
    private static let pageCache = PageCache()

    final class PageCache: @unchecked Sendable {
        private var cache: [String: (at: Date, page: SumidokuMangaPage)] = [:]
        private let lock = NSLock()

        func get(_ key: String) -> SumidokuMangaPage? {
            lock.lock()
            defer { lock.unlock() }
            guard let hit = cache[key],
                  Date().timeIntervalSince(hit.at) < 300 else { return nil }
            return hit.page
        }

        func set(_ key: String, _ page: SumidokuMangaPage) {
            lock.lock()
            defer { lock.unlock() }
            if cache.count > 64 {
                cache.removeAll()
            }
            cache[key] = (Date(), page)
        }
    }

    static func fetchOptionPage(
        helper: SumidokuHelper,
        sourceId: String,
        optionId: String,
        page: Int,
        hideAdult: Bool = false
    ) async throws -> SumidokuMangaPage {
        let cacheKey = "\(sourceId)|\(optionId)|\(page)|\(hideAdult)"
        if let cached = pageCache.get(cacheKey) {
            return cached
        }
        if let disk: (age: TimeInterval, value: SumidokuMangaPage) =
            diskGet("page.\(cacheKey)"), disk.age < 86400 {
            pageCache.set(cacheKey, disk.value)
            // stale copy renders now, scrape refreshes behind it
            Task {
                _ = try? await refreshOptionPage(
                    helper: helper, sourceId: sourceId, optionId: optionId,
                    page: page, hideAdult: hideAdult, cacheKey: cacheKey
                )
            }
            return disk.value
        }
        return try await refreshOptionPage(
            helper: helper, sourceId: sourceId, optionId: optionId,
            page: page, hideAdult: hideAdult, cacheKey: cacheKey
        )
    }

    private static func refreshOptionPage(
        helper: SumidokuHelper,
        sourceId: String,
        optionId: String,
        page: Int,
        hideAdult: Bool,
        cacheKey: String
    ) async throws -> SumidokuMangaPage {
        let result = try await fetchOptionPageUncached(
            helper: helper,
            sourceId: sourceId,
            optionId: optionId,
            page: page,
            hideAdult: hideAdult
        )
        pageCache.set(cacheKey, result)
        // disk copy capped: webtoon listings are 600+ entries,
        // the full page stays in memory, disk keeps a preview
        diskSet("page.\(cacheKey)", SumidokuMangaPage(
            entries: Array(result.entries.prefix(100)),
            hasNextPage: result.hasNextPage
        ))
        return result
    }

    private static func fetchOptionPageUncached(
        helper: SumidokuHelper,
        sourceId: String,
        optionId: String,
        page: Int,
        hideAdult: Bool = false
    ) async throws -> SumidokuMangaPage {
        if optionId.hasPrefix("sort:") {
            let parts = optionId.split(separator: ":")
            guard parts.count == 3, let index = Int(parts[2]) else {
                throw SourceError.message("INVALID_LISTING")
            }
            struct SearchBody: Encodable, Sendable {
                let query: String?
                let page: Int
                let filters: [SumidokuFilterValue]
            }
            var filters: [SumidokuFilterValue] = [
                .sort(id: String(parts[1]), index: index, ascending: false)
            ]
            if hideAdult, let sourceIdInt = Int(sourceId) {
                filters = await adultExclusions(
                    helper: helper,
                    sourceId: sourceIdInt,
                    existing: filters
                )
            }
            return try await helper.request(
                path: "api/v1/sources/\(sourceId)/search",
                method: "POST",
                body: SearchBody(
                    query: nil,
                    page: page,
                    filters: filters
                )
            )
        }
        let listingId = optionId
            .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? optionId
        return try await helper.request(
            path: "api/v1/sources/\(sourceId)/listings/\(listingId)?page=\(page)"
        )
    }

    // one tab per server source. sources without listings get a tab
    // backed by their first sort order instead of being search-only
    func getListings() async throws -> [AidokuRunner.Listing] {
        let sources = try await getServerSources()
        var listings: [(Int, AidokuRunner.Listing)?] = Array(repeating: nil, count: sources.count)
        await withTaskGroup(of: (Int, (Int, AidokuRunner.Listing)?).self) { [helper] taskGroup in
            for (index, source) in sources.enumerated() {
                taskGroup.addTask {
                    let options = await Self.listingOptions(helper: helper, sourceId: source.id)
                    guard let first = options.first else {
                        return (index, nil)
                    }
                    return (index, (options.count, .init(
                        id: "\(source.id)|\(first.id)",
                        name: source.displayName,
                        kind: first.isList ? .list : .default
                    )))
                }
            }
            for await (index, listing) in taskGroup {
                listings[index] = listing
            }
        }
        // warm the home/tab first pages in the background so
        // opening the source isn't the first scrape
        let hideAdult = hideAdult
        Task.detached { [helper] in
            await withTaskGroup(of: Void.self) { group in
                for source in sources {
                    group.addTask {
                        let options = await Self.listingOptions(helper: helper, sourceId: source.id)
                        guard let first = options.first else { return }
                        _ = try? await Self.fetchOptionPage(
                            helper: helper,
                            sourceId: String(source.id),
                            optionId: first.id,
                            page: 1,
                            hideAdult: hideAdult
                        )
                    }
                }
            }
        }
        // sources with the most browse options first, so the listing
        // filters are what you see when the source opens
        return listings.compactMap { $0 }
            .sorted { $0.0 > $1.0 }
            .map { $0.1 }
    }

    func getMangaList(listing: AidokuRunner.Listing, page: Int) async throws -> AidokuRunner.MangaPageResult {
        let parts = listing.id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { throw SourceError.message("INVALID_LISTING") }
        let baseUrl = try helper.getConfiguredServer()
        let result = try await Self.fetchOptionPage(
            helper: helper,
            sourceId: String(parts[0]),
            optionId: String(parts[1]),
            page: page,
            hideAdult: hideAdult
        )
        return .init(
            entries: visible(result.entries).map { $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl) },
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
        let hideAdult = hideAdult
        await withTaskGroup(of: (Int, [HomeComponent]?).self) { [helper, sourceKey] taskGroup in
            for (index, source) in sources.enumerated() {
                taskGroup.addTask {
                    let options = await Self.listingOptions(helper: helper, sourceId: source.id)
                    guard options.count > 1, let first = options.first else {
                        return (index, nil)
                    }
                    var components: [HomeComponent] = [
                        .init(
                            title: source.displayName,
                            value: .filters(options.map { option in
                                .init(
                                    title: option.name,
                                    values: [.select(id: "listing", value: "\(source.id)|\(option.id)")]
                                )
                            })
                        )
                    ]
                    // one slow source (webtoon scrape, comix waf)
                    // must not hold the whole home tab hostage:
                    // after 5s show filters only, the fetch keeps
                    // running and fills the page cache for next time
                    let result = await SumidokuMerged.withTimeout(seconds: 5) {
                        try? await Self.fetchOptionPage(
                            helper: helper,
                            sourceId: String(source.id),
                            optionId: first.id,
                            page: 1,
                            hideAdult: hideAdult
                        )
                    } ?? nil
                    if let result, !result.entries.isEmpty {
                        components.append(.init(
                            title: first.name,
                            value: .scroller(
                                entries: Array(result.entries.prefix(25))
                                    .filter { !hideAdult || !$0.isAdult }
                                    .map {
                                        $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl).intoLink()
                                    },
                                listing: .init(
                                    id: "\(source.id)|\(first.id)",
                                    name: first.name,
                                    kind: first.isList ? .list : .default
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
        var components: [HomeComponent] = []
        if let serverUrl = try? helper.getConfiguredServer() {
            components.append(.init(
                title: "Sumidoku",
                value: .links([
                    .init(
                        title: "Server Downloads",
                        subtitle: "Queue and progress on the Pi",
                        value: .url(SumidokuDownloads.downloadsLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "Server Categories",
                        subtitle: "Library categories on the Pi",
                        value: .url(SumidokuCategories.categoriesLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "New Chapters",
                        subtitle: "New since you last checked",
                        value: .url(SumidokuNewChapters.newChaptersLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "Upcoming Chapters",
                        subtitle: "Expected release dates for library series",
                        value: .url(SumidokuUpcoming.upcomingLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "Merged Series",
                        subtitle: "Same series merged across sources",
                        value: .url(SumidokuMerged.mergedLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "Duplicates",
                        subtitle: "Same series or chapter more than once",
                        value: .url(SumidokuDuplicates.duplicatesLinkURL(sourceKey: sourceKey))
                    ),
                    .init(
                        title: "Server Settings",
                        subtitle: "Downloads, library updates, backups",
                        value: .url(URL(string: "settings", relativeTo: serverUrl)?.absoluteString ?? serverUrl.absoluteString)
                    ),
                    .init(
                        title: "Open Sumidoku",
                        subtitle: serverUrl.host ?? serverUrl.absoluteString,
                        value: .url(serverUrl.absoluteString)
                    )
                ])
            ))
        }
        components.append(contentsOf: perSource.compactMap { $0 }.flatMap { $0 })
        return .init(components: components)
    }

    func getListingHome(listing: AidokuRunner.Listing) async throws -> Home? {
        let parts = listing.id.split(separator: "|", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let sourceId = String(parts[0])
        guard let sourceIdInt = Int(sourceId) else { return nil }
        let options = await Self.listingOptions(helper: helper, sourceId: sourceIdInt)
        guard options.count > 1 else { return nil }

        let baseUrl = try helper.getConfiguredServer()
        var sections: [HomeComponent?] = Array(repeating: nil, count: options.count)
        let hideAdult = hideAdult
        await withTaskGroup(of: (Int, HomeComponent?).self) { [helper, sourceKey] taskGroup in
            for (index, option) in options.enumerated() {
                taskGroup.addTask {
                    let result = await SumidokuMerged.withTimeout(seconds: 6) {
                        try? await Self.fetchOptionPage(
                            helper: helper,
                            sourceId: sourceId,
                            optionId: option.id,
                            page: 1,
                            hideAdult: hideAdult
                        )
                    } ?? nil
                    guard let result, !result.entries.isEmpty else {
                        return (index, nil)
                    }
                    let name = option.name
                    return (index, .init(
                        title: name,
                        value: .scroller(
                            entries: Array(result.entries.prefix(25))
                                .filter { !hideAdult || !$0.isAdult }
                                .map {
                                    $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl).intoLink()
                                },
                            listing: .init(
                                id: "\(sourceId)|\(option.id)",
                                name: name,
                                kind: option.isList ? .list : .default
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
            value: .filters(options.map { option in
                .init(
                    title: option.name,
                    values: [.select(id: "listing", value: "\(sourceId)|\(option.id)")]
                )
            })
        )
        return .init(components: [filters] + sections.compactMap { $0 })
    }

    // source picker on top, then the picked source's own filters
    // (genres, status, type, rating, sort...) straight from the
    // server. ids are prefixed with the source id so stale values
    // from another source never get applied. all sources gets
    // just the picker, there are no common filters to fake
    func getSearchFilters() async throws -> [AidokuRunner.Filter] {
        let sources = try await getServerSources()
        var filters: [AidokuRunner.Filter] = [
            .init(
                id: "source",
                title: NSLocalizedString("SOURCE"),
                value: .select(.init(
                    options: sources.map(\.displayName) + [NSLocalizedString("ALL_SOURCES")],
                    ids: sources.map { String($0.id) } + ["all"]
                ))
            )
        ]
        let selectedId = selectedSearchSource.flatMap(Int.init) ?? sources.first?.id
        guard selectedSearchSource != "all", let selectedId,
              sources.contains(where: { $0.id == selectedId })
        else {
            return filters
        }
        let serverFilters = await Self.cachedFilters(helper: helper, sourceId: selectedId)
        filters.append(contentsOf: serverFilters.compactMap { Self.intoFilter($0, sourceId: selectedId) })
        return filters
    }

    static func intoFilter(_ filter: SumidokuFilter, sourceId: Int) -> AidokuRunner.Filter? {
        let id = "\(sourceId)|\(filter.id)"
        let title = filter.title ?? filter.name
        let options = filter.options ?? []
        let value: AidokuRunner.Filter.Value
        switch filter.type {
            case "text":
                value = .text(placeholder: filter.placeholder)
            case "sort":
                guard !options.isEmpty else { return nil }
                var defaultValue: AidokuRunner.Filter.SortDefault?
                if case let .sort(index, ascending) = filter.defaultValue {
                    defaultValue = .init(index: index, ascending: ascending)
                }
                value = .sort(
                    canAscend: filter.canAscend ?? false,
                    options: options,
                    defaultValue: defaultValue
                )
            case "check":
                value = .check(
                    name: filter.name ?? filter.title,
                    canExclude: filter.canExclude ?? false,
                    defaultValue: filter.defaultValue?.boolValue
                )
            case "select":
                guard !options.isEmpty else { return nil }
                value = .select(.init(
                    isGenre: filter.isGenre ?? false,
                    usesTagStyle: filter.usesTagStyle,
                    options: options,
                    ids: filter.ids,
                    defaultValue: filter.defaultValue?.stringValue
                ))
            case "multi-select":
                guard !options.isEmpty else { return nil }
                value = .multiselect(.init(
                    isGenre: filter.isGenre ?? false,
                    canExclude: filter.canExclude ?? false,
                    usesTagStyle: filter.usesTagStyle,
                    options: options,
                    ids: filter.ids,
                    defaultIncluded: filter.defaultIncluded,
                    defaultExcluded: filter.defaultExcluded
                ))
            case "note":
                guard let text = filter.text, !text.isEmpty else { return nil }
                value = .note(text)
            case "range":
                value = .range(min: filter.min, max: filter.max, decimal: filter.decimal ?? false)
            default:
                return nil
        }
        return .init(id: id, title: title, hideFromHeader: filter.hideFromHeader, value: value)
    }

    // aidoku filter values for one server source, in server shape.
    // values prefixed for a different source are dropped
    static func serverFilterValues(
        _ filters: [AidokuRunner.FilterValue],
        sourceId: Int
    ) -> [SumidokuFilterValue] {
        let prefix = "\(sourceId)|"
        return filters.compactMap { filter in
            guard filter.id.hasPrefix(prefix) else { return nil }
            let id = String(filter.id.dropFirst(prefix.count))
            switch filter {
                case let .text(_, value):
                    return value.isEmpty ? nil : .text(id: id, value: value)
                case let .sort(value):
                    return .sort(id: id, index: Int(value.index), ascending: value.ascending)
                case let .check(_, value):
                    return value == 0 ? nil : .check(id: id, value: value)
                case let .select(_, value):
                    return .select(id: id, value: value)
                case let .multiselect(_, included, excluded):
                    let included = included.filter { !$0.isEmpty }
                    let excluded = excluded.filter { !$0.isEmpty }
                    return included.isEmpty && excluded.isEmpty
                        ? nil
                        : .multiselect(id: id, included: included, excluded: excluded)
                case let .range(_, from, to):
                    return from == nil && to == nil ? nil : .range(id: id, from: from, to: to)
            }
        }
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
        if let selected, selected != selectedSearchSource {
            selectedSearchSource = selected
            // filter list shows this source's own filters now
            NotificationCenter.default.post(name: .init("refresh-filters"), object: nil)
        }
        let query = (query?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) ? nil : query
        let baseUrl = try helper.getConfiguredServer()

        struct SearchBody: Encodable, Sendable {
            let query: String?
            let page: Int
            let filters: [SumidokuFilterValue]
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
            // group exact-title duplicates across sources into
            // one card; opening it merges their chapters
            var grouped: [AidokuRunner.Manga] = []
            var groupIndex: [String: Int] = [:]
            var groupSources: [String: Set<Int>] = [:]
            for entry in visible(result.sources.flatMap { $0.entries ?? [] }) {
                let normalized = SumidokuDuplicates.normalizedTitle(entry.title)
                if SumidokuMerged.isEnabled(sourceKey: sourceKey),
                   !normalized.isEmpty,
                   let index = groupIndex[normalized] {
                    groupSources[normalized, default: []].insert(entry.sourceId ?? -1)
                    let count = groupSources[normalized]?.count ?? 1
                    if count > 1 {
                        grouped[index].title = "\(entry.title) · \(count) sources"
                    }
                    continue
                }
                groupIndex[normalized] = grouped.count
                groupSources[normalized] = [entry.sourceId ?? -1]
                grouped.append(entry.intoManga(sourceKey: sourceKey, baseUrl: baseUrl))
            }
            return .init(
                entries: grouped,
                hasNextPage: result.sources.contains { $0.hasNextPage ?? false }
            )
        }

        let sources = try await getServerSources()
        let sourceId: Int
        if let selected, let parsed = Int(selected), sources.contains(where: { $0.id == parsed }) {
            sourceId = parsed
        } else if let first = sources.first {
            sourceId = first.id
        } else {
            throw SourceError.message("NO_SOURCES_ON_SERVER")
        }
        var serverFilters = Self.serverFilterValues(filters, sourceId: sourceId)
        if hideAdult {
            serverFilters = await Self.adultExclusions(helper: helper, sourceId: sourceId, existing: serverFilters)
        }
        let result: SumidokuMangaPage = try await helper.request(
            path: "api/v1/sources/\(sourceId)/search",
            method: "POST",
            body: SearchBody(query: query, page: page, filters: serverFilters)
        )
        return .init(
            entries: visible(result.entries).map { $0.intoManga(sourceKey: sourceKey, baseUrl: baseUrl) },
            hasNextPage: result.hasNextPage ?? false
        )
    }

    // hide 18+ at the source too where the source can: exclude
    // adult genres, and on rating filters only ask for
    // safe/suggestive unless the user picked ratings themself.
    // entry-level filtering still runs on whatever comes back.
    // note: the server never sets canExclude in filter metadata,
    // but sources honor excluded genres anyway (verified live:
    // weeb central and comix drop adult titles), so don't gate
    // on it. rating filters are found by their options, since
    // ids vary (rating, content_ratings[])
    private static let filterCache = FilterCache()

    final class FilterCache: @unchecked Sendable {
        private var cache: [Int: (at: Date, filters: [SumidokuFilter])] = [:]
        private let lock = NSLock()

        func get(_ sourceId: Int) -> [SumidokuFilter]? {
            lock.lock()
            defer { lock.unlock() }
            guard let hit = cache[sourceId],
                  Date().timeIntervalSince(hit.at) < 600 else { return nil }
            return hit.filters
        }

        func set(_ sourceId: Int, _ filters: [SumidokuFilter]) {
            lock.lock()
            defer { lock.unlock() }
            cache[sourceId] = (Date(), filters)
        }
    }

    static func adultExclusions(
        helper: SumidokuHelper,
        sourceId: Int,
        existing: [SumidokuFilterValue]
    ) async -> [SumidokuFilterValue] {
        let serverFilters = await cachedFilters(helper: helper, sourceId: sourceId)
        var result = existing
        let adultNames: Set<String> = [
            "adult", "hentai", "pornographic", "erotica", "smut", "mature"
        ]
        for filter in serverFilters where filter.type == "multi-select" {
            let options = filter.options ?? []
            let ids = if let filterIds = filter.ids, filterIds.count == options.count {
                filterIds
            } else {
                options
            }
            let lowerOptions = options.map { $0.lowercased() }
            let alreadySet = result.contains { value in
                switch value {
                    case let .text(id, _), let .sort(id, _, _), let .check(id, _),
                         let .select(id, _), let .multiselect(id, _, _), let .range(id, _, _):
                        id == filter.id
                }
            }
            let isRatingFilter = lowerOptions.contains("safe")
                && (lowerOptions.contains("erotica") || lowerOptions.contains("pornographic"))
            if isRatingFilter {
                if !alreadySet {
                    let safeIds = zip(lowerOptions, ids)
                        .filter { ["safe", "suggestive"].contains($0.0) }
                        .map(\.1)
                    if !safeIds.isEmpty, safeIds.count < options.count {
                        result.append(.multiselect(id: filter.id, included: safeIds, excluded: []))
                    }
                }
                continue
            }
            let adultIds = zip(lowerOptions, ids)
                .filter { adultNames.contains($0.0) }
                .map(\.1)
            if !adultIds.isEmpty {
                if alreadySet {
                    result = result.map { value in
                        if case let .multiselect(id, included, excluded) = value, id == filter.id {
                            let kept = adultIds.filter { !included.contains($0) && !excluded.contains($0) }
                            return .multiselect(id: id, included: included, excluded: excluded + kept)
                        }
                        return value
                    }
                } else {
                    result.append(.multiselect(id: filter.id, included: [], excluded: adultIds))
                }
            }
        }
        return result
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
            // registering scrapes details+chapters server-side;
            // comix chapter pacing makes huge series take ~50s,
            // past the default 30s cap but inside the server's 60s
            let response: SumidokuIdResponse = try await helper.request(
                path: "api/v1/manga",
                method: "POST",
                body: RegisterBody(sourceId: sourceId, mangaKey: String(rest[rest.index(after: separator)...])),
                timeout: 65
            )
            return response.id
        }
        throw SourceError.message("INVALID_KEY")
    }

    // register a listing/search series, streaming partial
    // snapshots to the manga view as the source scrapes.
    // fresh is true when the server actually scraped (partial
    // events arrived); an already-registered series answers
    // with a plain id and no scrape
    private func registerStreaming(manga: AidokuRunner.Manga) async throws -> (id: Int, fresh: Bool) {
        let rest = manga.key.dropFirst(2)
        guard let separator = rest.firstIndex(of: ":"),
              let sourceId = Int(rest[..<separator])
        else {
            throw SourceError.message("INVALID_KEY")
        }
        struct RegisterBody: Encodable, Sendable {
            let sourceId: Int
            let mangaKey: String
        }
        let baseUrl = try helper.getConfiguredServer()
        let lines = try await helper.streamLines(
            path: "api/v1/manga",
            method: "POST",
            body: RegisterBody(
                sourceId: sourceId,
                mangaKey: String(rest[rest.index(after: separator)...])
            )
        )
        var fresh = false
        for try await line in lines {
            if let event = try? SumidokuHelper.decoder.decode(SumidokuStreamEvent.self, from: line) {
                switch event.type {
                    case "manga":
                        fresh = true
                        if let partial = event.manga {
                            Self.postPartial(partial.intoManga(
                                sourceKey: sourceKey,
                                serverSourceId: sourceId,
                                baseUrl: baseUrl,
                                keyOverride: manga.key,
                                fallbackTitle: manga.title
                            ))
                        }
                    case "final":
                        if let id = event.payload?.id {
                            return (id, fresh)
                        }
                    case "error":
                        throw SourceError.message(SumidokuCaptcha.streamErrorMessage(
                            code: event.error?.code,
                            message: event.error?.message
                        ))
                    default:
                        break
                }
            } else if let response = try? SumidokuHelper.decoder.decode(SumidokuIdResponse.self, from: line) {
                // already registered: buffered id, no scrape ran
                return (response.id, false)
            }
        }
        throw SourceError.message("INVALID_RESPONSE")
    }

    func getMangaUpdate(manga: AidokuRunner.Manga, needsDetails: Bool, needsChapters: Bool) async throws -> AidokuRunner.Manga {
        let baseUrl = try helper.getConfiguredServer()
        var manga = manga

        // opening a series registers it server-side, streaming
        // partial chapters into the view as pages land. after
        // that the db copy is complete, so details/chapters
        // come straight from the db; re-scraping here used to
        // double the wait on huge series. known series render
        // the db copy immediately and refresh in the
        // background, publishing the updated list when it
        // lands (library checks also run every 6h server side)
        let mangaId: Int
        let justScraped: Bool
        if manga.key.hasPrefix("m:"), let id = Int(manga.key.dropFirst(2)) {
            mangaId = id
            justScraped = false
        } else if manga.key.hasPrefix("s:") {
            // registering scrapes server-side, so this is where a
            // captcha/waf challenge surfaces on first open: prompt
            // for the web login and retry the register once
            let registered: (id: Int, fresh: Bool)
            do {
                registered = try await registerStreaming(manga: manga)
            } catch {
                guard SumidokuCaptcha.isCaptchaError(error) else { throw error }
                let prompt = await promptForCaptcha(manga: manga, chapter: nil)
                guard prompt.solved else { throw error }
                do {
                    registered = try await registerStreaming(manga: manga)
                } catch {
                    if SumidokuCaptcha.isCaptchaError(error), let key = prompt.key {
                        await SumidokuCaptchaPrompt.shared.noteRetryFailed(key: key)
                    }
                    throw error
                }
            }
            mangaId = registered.id
            justScraped = registered.fresh
        } else {
            throw SourceError.message("INVALID_KEY")
        }
        if !justScraped && (needsDetails || needsChapters) {
            refreshChaptersInBackground(manga: manga, mangaId: mangaId)
        }
        async let detailsTask: SumidokuManga? = needsDetails
            ? try await helper.request(path: "api/v1/manga/\(mangaId)", timeout: 65)
            : nil
        async let chaptersTask: [SumidokuDuplicates.Chapter]? = needsChapters
            ? try await helper.request(path: "api/v1/manga/\(mangaId)/chapters", timeout: 65)
            : nil
        let detailsDto = try await detailsTask
        let fetchedChapters = try await chaptersTask

        if needsDetails, let dto = detailsDto {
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

        if needsChapters, let chapters = fetchedChapters {
            // duplicate extras hidden from the duplicates view
            let ignored = SumidokuDuplicates.ignoredChapterIds(sourceKey: sourceKey, mangaId: mangaId)
            let visibleChapters = chapters.filter { !ignored.contains($0.id) }
            if SumidokuMerged.isEnabled(sourceKey: sourceKey) {
                // union chapters from exact-title copies on other
                // sources; failures fall back to this source only
                let dto: SumidokuManga? = if let detailsDto {
                    detailsDto
                } else {
                    try? await helper.request(path: "api/v1/manga/\(mangaId)")
                }
                let sources = (try? await getServerSources()) ?? []
                let canonicalName = sources
                    .first { $0.id == dto?.sourceId }?.name ?? "This source"
                let merged = await SumidokuMerged.mergedChapters(
                    sourceKey: sourceKey,
                    helper: helper,
                    mangaId: mangaId,
                    title: dto?.title ?? manga.title,
                    canonicalSourceId: dto?.sourceId,
                    canonicalAuthors: dto?.authors ?? manga.authors ?? [],
                    canonicalChapters: visibleChapters,
                    canonicalSourceName: canonicalName,
                    enabledSources: sources
                )
                manga.chapters = merged.chapters.map { $0.intoChapter() }
                if let summary = merged.summary,
                   manga.description?.contains("Merged from") != true {
                    manga.description = [manga.description, summary]
                        .compactMap { $0?.isEmpty == false ? $0 : nil }
                        .joined(separator: "\n\n")
                }
            } else {
                manga.chapters = visibleChapters.map {
                    SumidokuMerged.MergedChapter(
                        chapter: $0,
                        sourceName: "",
                        isCanonical: true,
                        sourceChapterCount: visibleChapters.count
                    ).intoChapter()
                }
            }
        }
        return manga
    }

    // scrape fresh chapters server-side without blocking the
    // open, then publish the updated manga so an open view
    // picks up new chapters when they land
    private func refreshChaptersInBackground(manga: AidokuRunner.Manga, mangaId: Int) {
        guard !backgroundRefreshing.contains(manga.key) else { return }
        if let last = lastBackgroundRefresh[manga.key],
           Date().timeIntervalSince(last) < 600 {
            return
        }
        backgroundRefreshing.insert(manga.key)
        lastBackgroundRefresh[manga.key] = Date()
        let helper = helper
        Task {
            defer { backgroundRefreshing.remove(manga.key) }
            // comix refreshes pace chapter pages and can take
            // most of a minute; the old 30s cap abandoned them
            guard (try? await helper.requestData(
                path: "api/v1/manga/\(mangaId)/chapters?refresh=1",
                method: "GET",
                body: Optional<SumidokuHelper.EmptyBody>.none,
                timeout: 120
            )) != nil else { return }
            if let updated = try? await getMangaUpdate(
                manga: manga,
                needsDetails: false,
                needsChapters: true
            ) {
                Self.postPartial(updated)
            }
        }
    }

    func getPageList(manga: AidokuRunner.Manga, chapter: AidokuRunner.Chapter) async throws -> [AidokuRunner.Page] {
        guard let chapterId = Int(chapter.key) else { throw SourceError.message("INVALID_KEY") }
        let baseUrl = try helper.getConfiguredServer()
        let pages: [SumidokuPage]
        do {
            pages = try await helper.request(path: "api/v1/chapter/\(chapterId)/pages")
        } catch {
            // captcha/waf challenge (e.g. comix waf_pass expired):
            // present the source's web login over the reader and
            // retry once. the reader just awaits this call with no
            // timeout, so suspending here keeps it on its loading
            // state until the sheet resolves
            guard SumidokuCaptcha.isCaptchaError(error) else { throw error }
            let prompt = await promptForCaptcha(manga: manga, chapter: chapter)
            guard prompt.solved else { throw error }
            do {
                pages = try await helper.request(path: "api/v1/chapter/\(chapterId)/pages")
            } catch {
                if SumidokuCaptcha.isCaptchaError(error), let key = prompt.key {
                    await SumidokuCaptchaPrompt.shared.noteRetryFailed(key: key)
                }
                throw error
            }
        }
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
                "mangaKey": manga.key,
                "pageIndex": "\(index)",
                "pageTotal": "\(total)",
                "chapterNumber": chapter.chapterNumber.map { "\($0)" } ?? ""
            ]))
        }
    }

    // present the web login for the server source behind this
    // manga/chapter and wait for the user to solve it. solved
    // means retry the failed fetch once; key identifies the
    // prompt for cooldown bookkeeping if that retry still fails.
    // note the background chapter refresh deliberately doesn't
    // prompt: it also runs from library update checks, and a
    // sheet appearing unprompted there would be a surprise. the
    // chapter tap that follows prompts through getPageList
    private func promptForCaptcha(
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter?
    ) async -> (solved: Bool, key: String?) {
        guard let sourceId = await captchaSourceId(manga: manga, chapter: chapter),
              let doc: SumidokuSourceSettingsDoc = try? await helper.request(
                  path: "api/v1/sources/\(sourceId)/settings"
              ),
              let item = SumidokuCaptcha.webLoginItem(from: doc)
        else {
            return (false, nil)
        }
        let loginKey = "src\(sourceId).\(item.key)"
        let promptKey = "\(sourceKey)|\(loginKey)"
        let defaultsKey = "\(sourceKey).\(loginKey)"
        let solved = await SumidokuCaptchaPrompt.shared.prompt(
            key: promptKey,
            sourceKey: sourceKey,
            item: item
        ) { cookies in
            guard (try? await self.handleWebLogin(key: loginKey, cookies: cookies)) == true else {
                return false
            }
            // mirror the settings sheet's logged-in marker and
            // stored cookies, so the settings row agrees
            let keys = Array(cookies.keys)
            UserDefaults.standard.set(keys, forKey: defaultsKey + ".keys")
            UserDefaults.standard.set(keys.map { cookies[$0]! }, forKey: defaultsKey + ".values")
            UserDefaults.standard.set("logged_in", forKey: defaultsKey)
            return true
        }
        return (solved, promptKey)
    }

    // which server source a manga/chapter belongs to. chapter
    // keys are bare server chapter ids with no source encoded,
    // so: unregistered series carry the source in their key,
    // registered ones resolve through the manga dto, and a
    // merged chapter from a linked copy is identified by its
    // origin badge (first scanlator) matching a saved link
    private func captchaSourceId(
        manga: AidokuRunner.Manga,
        chapter: AidokuRunner.Chapter?
    ) async -> Int? {
        if manga.key.hasPrefix("s:") {
            let rest = manga.key.dropFirst(2)
            guard let separator = rest.firstIndex(of: ":") else { return nil }
            return Int(rest[..<separator])
        }
        guard manga.key.hasPrefix("m:"), let mangaId = Int(manga.key.dropFirst(2)) else {
            return nil
        }
        if let badge = chapter?.scanlators?.first,
           SumidokuMerged.isEnabled(sourceKey: sourceKey),
           let link = SumidokuMerged.links(sourceKey: sourceKey, mangaId: mangaId)
               .first(where: { $0.sourceName == badge }) {
            return link.sourceId
        }
        let dto: SumidokuManga? = try? await helper.request(path: "api/v1/manga/\(mangaId)")
        return dto?.sourceId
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
            let mangaKey = context["mangaKey"]
            let finishedNumber = context["chapterNumber"].flatMap(Double.init)
            Task {
                _ = try? await helper.requestData(
                    path: "api/v1/chapter/\(chapterId)",
                    method: "PATCH",
                    body: ProgressBody(lastPageRead: index, isRead: index == total - 1)
                )
                // finishing a chapter also marks split parts it covers
                // (or the combined chapter when all parts are read) on
                // the server, so its unread counts agree with the app
                if index == total - 1, let mangaKey {
                    await self.markCoveredChaptersRead(
                        mangaKey: mangaKey,
                        finishedChapterId: chapterId
                    )
                    // same chapter number read on merged copies too
                    if let number = finishedNumber,
                       let mangaId = try? await self.resolveMangaId(key: mangaKey) {
                        await SumidokuMerged.syncProgress(
                            sourceKey: self.sourceKey,
                            helper: helper,
                            mangaId: mangaId,
                            chapterNumber: number
                        )
                    }
                }
            }
        }

        guard let url = URL(string: url) else { throw SourceError.message("INVALID_URL") }
        var request = URLRequest(url: url)
        helper.authorize(request: &request)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    /// After finishing a chapter, mark split parts it covers (or the
    /// combined chapter once all parts are read) read on the server.
    private func markCoveredChaptersRead(mangaKey: String, finishedChapterId: String) async {
        struct ReadBody: Encodable, Sendable {
            let isRead: Bool
        }
        do {
            let mangaId = try await resolveMangaId(key: mangaKey)
            let chapters: [SumidokuChapter] = try await helper.request(
                path: "api/v1/manga/\(mangaId)/chapters"
            )
            let entries = chapters.map {
                ChapterReadLogic.Entry(
                    key: "\($0.id)",
                    number: $0.chapterNumber,
                    volume: $0.volumeNumber,
                    locked: $0.locked ?? false
                )
            }
            let alreadyRead = Set(chapters.filter { $0.isRead == true }.map { "\($0.id)" })
            let expanded = ChapterReadLogic.expandedReadKeys(
                readKeys: alreadyRead.union([finishedChapterId]),
                all: entries
            )
            for chapterId in expanded.subtracting(alreadyRead).subtracting([finishedChapterId]) {
                _ = try? await helper.requestData(
                    path: "api/v1/chapter/\(chapterId)",
                    method: "PATCH",
                    body: ReadBody(isRead: true)
                )
            }
        } catch {
            // best effort, same as progress write-back
        }
    }

    // progress write-back rides on image requests, so text chapters
    // (one text page, no images) never reported completion to the
    // server. HistoryManager calls this when chapters are marked
    // read locally, which covers finishing a text chapter and
    // manual mark-as-read; image chapters just re-send isRead.
    static func syncReadChapters(sourceKey: String, chapterKeys: [String]) async {
        let writeBack = UserDefaults.standard.object(forKey: "\(sourceKey).progressWriteBack") as? Bool ?? true
        guard writeBack else { return }
        struct ReadBody: Encodable, Sendable {
            let isRead: Bool
        }
        let helper = SumidokuHelper(sourceKey: sourceKey)
        for key in chapterKeys where Int(key) != nil {
            _ = try? await helper.requestData(
                path: "api/v1/chapter/\(key)",
                method: "PATCH",
                body: ReadBody(isRead: true)
            )
        }
    }

    func getSettings() async throws -> [Setting] {
        // toggles that default on
        UserDefaults.standard.register(defaults: [
            "\(sourceKey).addToLibrary": true,
            "\(sourceKey).progressWriteBack": true,
            "\(sourceKey).hideAdult": true,
            "\(sourceKey).englishOnly": true,
            "\(sourceKey).mergeSources": true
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
                        ),
                        .init(
                            key: "hideAdult",
                            title: "SUMIDOKU_HIDE_ADULT",
                            refreshes: ["listings", "content", "filters"],
                            value: .toggle(.init(subtitle: "SUMIDOKU_HIDE_ADULT_INFO"))
                        ),
                        .init(
                            key: "mergeSources",
                            title: "SUMIDOKU_MERGE_SOURCES",
                            refreshes: ["content"],
                            value: .toggle(.init(subtitle: "SUMIDOKU_MERGE_SOURCES_INFO"))
                        ),
                        .init(
                            key: "englishOnly",
                            title: "SUMIDOKU_ENGLISH_ONLY",
                            refreshes: ["listings", "content", "filters"],
                            value: .toggle(.init(subtitle: "SUMIDOKU_ENGLISH_ONLY_INFO"))
                        )
                    ]
                ))
            )
        ]

        // sumidoku's own settings: global server page plus a page
        // per installed source, written back on change. fetched
        // once, in parallel (this used to run twice, sequentially)
        async let serverPageTask = globalSettingsPage()
        async let sourcePagesTask = sourceSettingsPages()
        if let serverPage = await serverPageTask {
            settings.append(serverPage)
        }
        settings.append(contentsOf: await sourcePagesTask)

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

    // web login for a server source (key is "src<id>.<serverKey>"):
    // the in-app webview captured the site's cookies, forward them
    // to sumidoku, which stores them on that source and lets the
    // source validate. used for comix's verify captcha, where the
    // waf_pass cookie then rides along on server-side requests
    func handleWebLogin(key: String, cookies: [String: String]) async throws -> Bool {
        guard let (sourceId, serverKey) = Self.parseSourceLoginKey(key) else {
            return false
        }
        var forward = cookies
        if serverKey == "login" {
            // account logins (e.g. reaper novels): cookie changes
            // fire for every cookie the page sets, only forward
            // fresh wordpress session cookies so junk updates can't
            // clobber a good login stored on the server. wordpress
            // sets two: logged_in for the front end and sec for
            // /wp-admin, and admin-ajax chapter delivery only
            // authenticates the sec one, so wait until it shows up
            // before forwarding. the source then validates the
            // session live before we close the webview
            forward = cookies.filter {
                ($0.key.hasPrefix("wordpress_logged_in_")
                    || $0.key.hasPrefix("wordpress_sec_"))
                    && Self.webLoginCookieFresh(name: $0.key, value: $0.value)
            }
            guard forward.keys.contains(where: { $0.hasPrefix("wordpress_sec_") }) else {
                return false
            }
        }
        if serverKey == "verify" {
            // cookie changes fire for every cookie the page sets;
            // only forward once a fresh waf_pass exists, so a junk
            // update can't clobber a good one stored on the server
            guard let pass = cookies["waf_pass"],
                  let timestamp = pass.split(separator: ".").first
                      .flatMap({ TimeInterval($0) }),
                  Date().timeIntervalSince1970 - timestamp < 30 * 60
            else {
                return false
            }
            forward = ["waf_pass": pass]
        }
        guard !forward.isEmpty else { return false }
        struct Payload: Encodable, Sendable {
            let key: String
            let cookies: [String: String]
        }
        do {
            _ = try await helper.requestData(
                path: "api/v1/sources/\(sourceId)/login/web",
                method: "POST",
                body: Payload(key: serverKey, cookies: forward)
            )
            // chapters opened before signing in may be cached as
            // locked/preview pages; drop this source's chapter
            // cache so they refetch with the new session
            struct ClearCachePayload: Encodable, Sendable {
                let sourceId: Int
            }
            _ = try? await helper.requestData(
                path: "api/v1/cache/chapters/clear",
                method: "POST",
                body: ClearCachePayload(sourceId: sourceId)
            )
            return true
        } catch {
            // sumidoku stores the cookies even when the source
            // rejects them; clear them back out so a failed login
            // doesn't leave a dead session on the server
            struct ClearPayload: Encodable, Sendable {
                let key: String
                let clearCookies: Bool
            }
            _ = try? await helper.requestData(
                path: "api/v1/sources/\(sourceId)/login/logout",
                method: "POST",
                body: ClearPayload(key: serverKey, clearCookies: true)
            )
            return false
        }
    }

    // is a stored web-login cookie still usable? comix's waf_pass
    // starts with its issue timestamp and lasts 30 minutes;
    // wordpress session cookies are username|expiry|token|hmac
    static func webLoginCookieFresh(name: String, value: String) -> Bool {
        if name == "waf_pass" {
            guard let timestamp = value.split(separator: ".").first
                .flatMap({ TimeInterval($0) })
            else {
                return false
            }
            return Date().timeIntervalSince1970 - timestamp < 30 * 60
        }
        if name.hasPrefix("wordpress_logged_in_") || name.hasPrefix("wordpress_sec_") {
            let decoded = value
                .replacingOccurrences(of: "%7C", with: "|")
                .replacingOccurrences(of: "%7c", with: "|")
            let parts = decoded.split(separator: "|")
            guard parts.count >= 2, let expiry = TimeInterval(parts[1]) else {
                return false
            }
            return expiry > Date().timeIntervalSince1970
        }
        return false
    }

    static func parseSourceLoginKey(_ key: String) -> (Int, String)? {
        // "src19.verify" -> (19, "verify")
        guard key.hasPrefix("src"),
              let dot = key.firstIndex(of: "."),
              let sourceId = Int(key[key.index(key.startIndex, offsetBy: 3)..<dot])
        else {
            return nil
        }
        return (sourceId, String(key[key.index(after: dot)...]))
    }

    func handleNotification(notification: String) async throws {
        // logging out of a server source's web login in the app
        // also clears the cookies stored on sumidoku
        if notification.hasPrefix("src_login:") {
            let parts = notification.split(separator: ":")
            guard parts.count == 3, let sourceId = Int(parts[1]) else { return }
            let serverKey = String(parts[2])
            let localKey = "\(sourceKey).src\(sourceId).\(serverKey)"
            if UserDefaults.standard.string(forKey: localKey) == nil {
                struct Payload: Encodable, Sendable {
                    let key: String
                    let clearCookies: Bool
                }
                _ = try? await helper.requestData(
                    path: "api/v1/sources/\(sourceId)/login/logout",
                    method: "POST",
                    body: Payload(key: serverKey, clearCookies: true)
                )
                if serverKey == "login" {
                    // also drop any manually pasted cookie fallback
                    _ = try? await helper.requestData(
                        path: "api/v1/sources/\(sourceId)/settings",
                        method: "PUT",
                        body: ["cookie": ""]
                    )
                }
            }
            return
        }
        switch notification {
            case "server_setting":
                await pushServerSettings()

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
