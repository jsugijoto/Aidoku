//
//  MangaView.swift
//  Aidoku
//
//  Created by Skitty on 8/14/23.
//

import AidokuRunner
import NukeUI
import SwiftUI

struct MangaView: View {
    @StateObject private var viewModel: ViewModel

    @State private var targetChapterKey: String?
    @State private var openAction: OpenAction?

    @State private var editMode = EditMode.inactive
    @State private var selectedChapters = Set<String>()

    @State private var showingCoverView = false
    @State private var showRemoveAllConfirm = false
    @State private var showRemoveSelectedConfirm = false
    @State private var showConnectionAlert = false
    @State private var serverDownloadStatuses: [Int: String] = [:]
    @State private var serverDownloadEntries: [SumidokuDownloads.Entry] = []
    @State private var showServerDownloads = false
    @State private var showServerCategories = false
    @State private var serverDownloadMessage: String?
    @State private var showServerRangePrompt = false
    @State private var serverRangeText = ""

    @State private var detailsLoaded = false
    @State private var descriptionExpanded = false
    // edge sentinels only auto-expand after the initial
    // anchor scroll settles, not on first render
    @State private var windowExpansionArmed = false

    @State private var loadingAlert: UIAlertController?

    @State private var openChapter: AidokuRunner.Chapter?
    @State private var lockedChapter: AidokuRunner.Chapter?

    @StateObject private var refreshController = RefreshController()

    private var path: NavigationCoordinator

    @Namespace private var transitionNamespace

    enum OpenAction: String {
        case read
        case readNext
        case readLatest
    }

    init(
        source: AidokuRunner.Source? = nil,
        manga: AidokuRunner.Manga,
        path: NavigationCoordinator,
        chapterKey: String? = nil,
        openAction: OpenAction? = nil
    ) {
        let source = source ?? SourceManager.shared.store.source(for: manga.sourceKey)
        self._viewModel = StateObject(wrappedValue: ViewModel(source: source, manga: manga))
        self.path = path
        self._targetChapterKey = State(initialValue: chapterKey)
        self._openAction = State(initialValue: openAction)
    }

    var body: some View {
        let list = ScrollViewReader { proxy in
            List(selection: $selectedChapters) {
                headerView

                serverDownloadBanner

                upcomingChapterLine

                if let error = viewModel.error {
                    ErrorView(
                        error: error,
                        restart: { try await viewModel.source?.restart() },
                        retry: {
                            viewModel.error = nil
                            await viewModel.fetchData()
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    // huge chapter lists render a window around
                    // the last-read chapter; scrolling to either
                    // edge grows it by another window
                    if viewModel.chapterWindowActive,
                       viewModel.visibleChapterIndices.lowerBound > 0 {
                        chapterWindowSentinel(up: true, proxy: proxy)
                    }
                    ForEach(Array(viewModel.visibleChapterIndices), id: \.self) { index in
                        let chapter = viewModel.chapters[index]
                        viewForChapter(chapter, index: index)
                    }
                    if viewModel.chapterWindowActive,
                       viewModel.visibleChapterIndices.upperBound < viewModel.chapters.count {
                        chapterWindowSentinel(up: false, proxy: proxy)
                    }

                    // hide the separator if there are no chapters, or all the chapters are filtered and the other section is shown
                    if !viewModel.chapters.isEmpty || (!(viewModel.manga.chapters?.isEmpty ?? true) && !viewModel.otherDownloadedChapters.isEmpty) {
                        bottomSeparator
                    }
                }

                if !viewModel.otherDownloadedChapters.isEmpty {
                    VStack {
                        HStack {
                            Text(NSLocalizedString("DOWNLOADED_CHAPTERS"))
                                .font(.headline)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        ListDivider()
                    }
                    .listRowInsets(.zero)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    ForEach(viewModel.otherDownloadedChapters.indices, id: \.self) { index in
                        let chapter = viewModel.otherDownloadedChapters[index]
                        viewForChapter(chapter, index: index, secondSection: true)
                    }

                    bottomSeparator
                }
            }
            // decrease the min row height for the bottom separator/spacing
            .environment(\.defaultMinListRowHeight, 10)
            .transition(.opacity)
            .listStyle(.plain)
            .refreshable {
                await viewModel.refresh()
            }
            .introspect(.list, on: .iOS(.v18, .v26, .v27)) { list in
                refreshController.list = list
            }
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialogOrAlert(
                NSLocalizedString("REMOVE_ALL_DOWNLOADS"),
                isPresented: $showRemoveAllConfirm,
                actions: {
                    Button(NSLocalizedString("CANCEL"), role: .cancel) {}
                    Button(NSLocalizedString("REMOVE"), role: .destructive) {
                        Task {
                            await DownloadManager.shared.deleteChapters(for: viewModel.manga.identifier)
                        }
                    }
                },
                message: {
                    Text(NSLocalizedString("REMOVE_ALL_DOWNLOADS_CONFIRM"))
                }
            )
            .confirmationDialogOrAlert(
                NSLocalizedString("REMOVE_DOWNLOADS"),
                isPresented: $showRemoveSelectedConfirm,
                actions: {
                    Button(NSLocalizedString("CANCEL"), role: .cancel) {}
                    Button(NSLocalizedString("REMOVE"), role: .destructive) {
                        Task {
                            await DownloadManager.shared.delete(chapters: selectedChapters.map {
                                .init(
                                    sourceKey: viewModel.manga.sourceKey,
                                    mangaKey: viewModel.manga.key,
                                    chapterKey: $0
                                )
                            })
                            withAnimation {
                                editMode = .inactive
                            }
                        }
                    }
                },
                message: {
                    Text(NSLocalizedString("REMOVE_DOWNLOADS_CONFIRM"))
                }
            )
            .alert(
                NSLocalizedString("NO_WIFI_ALERT_TITLE"),
                isPresented: $showConnectionAlert,
                actions: {
                    Button(NSLocalizedString("OK"), role: .cancel) {}
                },
                message: {
                    Text(NSLocalizedString("NO_WIFI_ALERT_MESSAGE"))
                }
            )
            .alert(
                "Download to Server",
                isPresented: Binding(
                    get: { serverDownloadMessage != nil },
                    set: { if !$0 { serverDownloadMessage = nil } }
                ),
                actions: {
                    Button(NSLocalizedString("OK"), role: .cancel) {}
                },
                message: {
                    Text(serverDownloadMessage ?? "")
                }
            )
            .alert(
                "Chapter Unavailable",
                isPresented: Binding(
                    get: { lockedChapter != nil },
                    set: { if !$0 { lockedChapter = nil } }
                ),
                actions: {
                    if let url = lockedChapter?.url {
                        Button("Open Chapter Page") {
                            UIApplication.shared.open(url)
                        }
                    }
                    Button(NSLocalizedString("OK"), role: .cancel) {}
                },
                message: {
                    Text(
                        "This chapter was removed from the source (on MangaDex, usually a DMCA takedown), "
                        + "so its pages are no longer hosted there and it can't be unlocked. "
                        + "If another source has this chapter, the merged list uses that copy automatically. "
                        + "To hide these, turn off Show Unavailable Chapters in the MangaDex source settings."
                    )
                }
            )
            .alert("Download Range to Server", isPresented: $showServerRangePrompt) {
                TextField("e.g. 1-50", text: $serverRangeText)
                    .keyboardType(.numbersAndPunctuation)
                Button(NSLocalizedString("CANCEL"), role: .cancel) {}
                Button("Queue") {
                    queueServerRange()
                }
            } message: {
                Text("Chapter numbers to download on the server, like 1-50 or 12.")
            }
            .scrollBackgroundHiddenPlease()
            .navigationBarBackButtonHidden(editMode == .active)
            .fullScreenCover(isPresented: $showingCoverView) {
                MangaCoverPageView(
                    source: viewModel.source,
                    manga: viewModel.manga
                )
                .navigationTransitionZoom(sourceID: viewModel.manga.identifier, in: transitionNamespace)
            }
            .task {
                guard !detailsLoaded else { return }

                await viewModel.checkForCategories()
                await viewModel.markUpdatesViewed()
                await viewModel.fetchDetails()

                if let openAction {
                    switch openAction {
                        case .read:
                            if let targetChapterKey, let chapter = viewModel.chapters.first(where: { $0.key == targetChapterKey }) {
                                openChapter = chapter
                            }
                        case .readNext:
                            if let nextChapter = viewModel.nextChapter {
                                openChapter = nextChapter
                            }
                        case .readLatest:
                            if let latestChapter = viewModel.chapters.first {
                                openChapter = latestChapter
                            }
                    }
                } else if let targetChapterKey {
                    withAnimation {
                        proxy.scrollTo(targetChapterKey, anchor: .center)
                    }
                } else if viewModel.chapterWindowActive,
                          let anchorKey = viewModel.chapterWindowAnchorKey {
                    // start at the last-read chapter (or the
                    // oldest chapter when never read)
                    proxy.scrollTo(anchorKey, anchor: .center)
                }
                self.openAction = nil
                self.targetChapterKey = nil
                try? await Task.sleep(nanoseconds: 600_000_000)
                windowExpansionArmed = true

                await viewModel.syncTrackerProgress()

                detailsLoaded = true
            }
            .onAppear {
                viewModel.refreshReadButtonState()
            }
            .onDisappear {
                Task { await viewModel.removePartialSink() }
            }
            .task {
                // live server download badges/banner while this page
                // is open; polls faster only while downloads move
                guard SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey) else { return }
                await refreshServerDownloadStatuses()
                while !Task.isCancelled {
                    let active = serverDownloadEntries.contains(where: \.isActive)
                    try? await Task.sleep(nanoseconds: active ? 3_000_000_000 : 15_000_000_000)
                    if Task.isCancelled { break }
                    await refreshServerDownloadStatuses()
                }
            }
            .sheet(isPresented: $showServerDownloads) {
                PlatformNavigationStack {
                    SumidokuDownloadsView(sourceKey: viewModel.manga.sourceKey)
                }
            }
            .sheet(isPresented: $showServerCategories) {
                PlatformNavigationStack {
                    if let mangaId = serverMangaId {
                        SumidokuAssignCategoriesView(
                            sourceKey: viewModel.manga.sourceKey,
                            mangaId: mangaId,
                            mangaIdentifier: viewModel.manga.identifier
                        )
                    }
                }
            }
            .onChange(of: editMode) { mode in
                guard let navigationController = path.rootViewController?.navigationController
                else { return }
                if mode == .active {
                    navigationController.setDismissGesturesEnabled(false)
                    UIView.animate(withDuration: 0.3) {
                        navigationController.isToolbarHidden = false
                        navigationController.toolbar.alpha = 1
                        if #available(iOS 26.0, *) {
                            navigationController.tabBarController?.isTabBarHidden = true
                        }
                    }
                } else {
                    navigationController.setDismissGesturesEnabled(true)
                    UIView.animate(withDuration: 0.3) {
                        navigationController.toolbar.alpha = 0
                        if #available(iOS 26.0, *) {
                            navigationController.tabBarController?.isTabBarHidden = false
                        }
                    } completion: { _ in
                        navigationController.isToolbarHidden = true
                    }
                }
            }
            .fullScreenCover(item: $openChapter) { chapter in
                SwiftUIReaderNavigationController(
                    source: viewModel.source,
                    manga: {
                        var mangaWithFilteredChapters = viewModel.manga
                        mangaWithFilteredChapters.chapters = if viewModel.chapterSortAscending {
                            viewModel.chapters.reversed()
                        } else {
                            viewModel.chapters
                        }
                        return mangaWithFilteredChapters
                    }(),
                    chapter: chapter
                )
                .ignoresSafeArea()
                .navigationTransitionZoom(sourceID: chapter, in: transitionNamespace)
            }
            .environment(\.editMode, $editMode)
            .clearsStaleListSelection(selectedChapters)
        }

        if #available(iOS 26.0, *) {
            list
                .toolbar {
                    toolbarContentiOS26
                }
        } else {
            list
                .toolbar {
                    toolbarContentBase

                    ToolbarItemGroup(placement: .bottomBar) {
                        if editMode == .active {
                            toolbar
                        }
                    }
                }
        }
    }
}

extension MangaView {
    var headerView: some View {
        ZStack {
            MangaDetailsHeaderView(
                source: $viewModel.source,
                manga: $viewModel.manga,
                chapters: $viewModel.chapters,
                nextChapter: $viewModel.nextChapter,
                readingInProgress: $viewModel.readingInProgress,
                allChaptersLocked: $viewModel.allChaptersLocked,
                allChaptersRead: $viewModel.allChaptersRead,
                initialDataLoaded: $viewModel.initialDataLoaded,
                bookmarked: $viewModel.bookmarked,
                hasCategories: $viewModel.hasCategories,
                coverPressed: $showingCoverView,
                chapterSortOption: $viewModel.chapterSortOption,
                chapterSortAscending: $viewModel.chapterSortAscending,
                filters: $viewModel.chapterFilters,
                langFilter: $viewModel.chapterLangFilter,
                scanlatorFilter: $viewModel.chapterScanlatorFilter,
                descriptionExpanded: $descriptionExpanded,
                chapterTitleDisplayMode: $viewModel.chapterTitleDisplayMode,
                hasOtherDownloads: !viewModel.otherDownloadedChapters.isEmpty,
                transitionNamespace: transitionNamespace,
                onTitlePressed: {
                    guard let tabBarController = path.rootViewController?.tabBarController as? TabBarController else {
                        return
                    }
                    tabBarController.search(for: viewModel.manga.title)
                },
                onTrackerButtonPressed: {
                    let vc = TrackerModalViewController(manga: viewModel.manga)
                    vc.modalPresentationStyle = .overFullScreen
                    path.present(vc, animated: false)
                },
                onReadButtonPressed: {
                    if let nextChapter = viewModel.nextChapter {
                        openChapter = nextChapter
                    }
                }
            )
            .environmentObject(path)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        }
        .listRowInsets(.zero)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // edge row of the chapter window: scrolling to it (or
    // tapping it) loads the next window of chapters. growing
    // upward restores the scroll position to the row that was
    // at the top so the list doesn't jump
    func chapterWindowSentinel(up: Bool, proxy: ScrollViewProxy) -> some View {
        let hiddenCount = up
            ? viewModel.visibleChapterIndices.lowerBound
            : viewModel.chapters.count - viewModel.visibleChapterIndices.upperBound
        return Button {
            expandChapterWindow(up: up, proxy: proxy)
        } label: {
            HStack {
                Spacer()
                if up {
                    Image(systemName: "chevron.up")
                }
                Text("\(hiddenCount) more chapters")
                    .font(.subheadline)
                if !up {
                    Image(systemName: "chevron.down")
                }
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .listRowInsets(.zero)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .onAppear {
            guard windowExpansionArmed else { return }
            expandChapterWindow(up: up, proxy: proxy)
        }
    }

    func expandChapterWindow(up: Bool, proxy: ScrollViewProxy) {
        let restoreKey = up
            ? viewModel.chapters[viewModel.visibleChapterIndices.lowerBound].key
            : nil
        viewModel.expandChapterWindow(up: up)
        if let restoreKey {
            // let the new rows lay out, then put the previous
            // top row back at the top
            DispatchQueue.main.async {
                proxy.scrollTo(restoreKey, anchor: .top)
            }
        }
    }

    var bottomSeparator: some View {
        VStack {
            ListDivider() // final, full width separator
            Color.clear.frame(height: 28) // padding for bottom of list
        }
        .padding(.top, {
            // add a little spacing above on ios 15, since the separator ends up hidden
            if #available(iOS 16.0, *) { 0 } else { 0.5 }
        }())
        .listRowSeparator(.hidden)
        .listRowInsets(.zero)
    }

    @ContentBuilder
    func viewForChapter(_ chapter: AidokuRunner.Chapter, index: Int, secondSection: Bool = false) -> some View {
        let last = if viewModel.chapterSortAscending {
            index == 0
        } else {
            index == (secondSection ? viewModel.otherDownloadedChapters : viewModel.chapters).count - 1
        }
        let downloadStatus = viewModel.downloadStatus[chapter.key, default: .none]
        let downloaded = downloadStatus == .finished
        let locked = chapter.locked && !downloaded
        let opacity: Double = if #available(iOS 17.0, *), locked {
            0.5
        } else {
            1
        }

        ChapterCellView(
            source: viewModel.source,
            sourceKey: viewModel.manga.sourceKey,
            chapter: chapter,
            read: viewModel.readingHistory[chapter.key]?.page == -1,
            page: viewModel.readingHistory[chapter.key]?.page,
            downloadStatus: downloadStatus,
            downloadProgress: viewModel.downloadProgress[chapter.key],
            displayMode: viewModel.chapterTitleDisplayMode,
            isEditing: editMode == .active
        ) {
            if editMode == .inactive {
                if locked {
                    // removed from the source; jump to an unlocked
                    // copy of the same chapter if the merged list
                    // has one, otherwise explain
                    let copy = (viewModel.chapters + viewModel.otherDownloadedChapters).first {
                        !$0.locked
                            && $0.key != chapter.key
                            && $0.chapterNumber != nil
                            && $0.chapterNumber == chapter.chapterNumber
                            && ($0.language == nil || chapter.language == nil || $0.language == chapter.language)
                    }
                    if let copy {
                        openChapter = copy
                    } else {
                        lockedChapter = chapter
                    }
                } else {
                    openChapter = chapter
                }
            } else {
                if selectedChapters.contains(chapter.key) {
                    selectedChapters.remove(chapter.key)
                } else {
                    selectedChapters.insert(chapter.key)
                }
            }
        } contextMenu: {
            contextMenu(
                chapter: chapter,
                downloadStatus: downloadStatus,
                index: index,
                last: last,
                secondSection: secondSection
            )
        }
        // use equatableview to determine when to refresh the view
        // improves the scrolling performance of the list
        .equatable()
        .overlay(alignment: .trailing) {
            if let status = Int(chapter.key).flatMap({ serverDownloadStatuses[$0] }) {
                Image(systemName: status == "finished"
                    ? "server.rack"
                    : status == "error"
                        ? "exclamationmark.triangle.fill"
                        : status == "downloading"
                            ? "arrow.down.circle.fill"
                            : "arrow.down.to.line.compact")
                    .font(.caption2)
                    .foregroundStyle(status == "finished"
                        ? Color.green
                        : status == "error"
                            ? Color.red
                            : status == "downloading"
                                ? Color.blue
                                : Color.secondary)
                    .padding(.trailing, 44)
                    .accessibilityLabel(status == "finished"
                        ? "Downloaded on server"
                        : status == "error"
                            ? "Server download failed"
                            : status == "downloading"
                                ? "Downloading on server"
                                : "Queued on server")
            }
        }
        .listRowInsets(.zero)
        .opacity(opacity)
        .id(chapter.key)
        .tag(chapter.key, selectable: !locked)
        .matchedTransitionSourcePlease(id: chapter, in: transitionNamespace)
    }

    @ContentBuilder
    func contextMenu(
        chapter: AidokuRunner.Chapter,
        downloadStatus: DownloadStatus,
        index: Int,
        last: Bool,
        secondSection: Bool
    ) -> some View {
        let identifier = ChapterIdentifier(
            sourceKey: viewModel.manga.sourceKey,
            mangaKey: viewModel.manga.key,
            chapterKey: chapter.key
        )

        let hasDownloadButton = viewModel.source != nil && !viewModel.manga.isLocal() && downloadStatus != .finished && downloadStatus != .downloading
        let hasShareButton = downloadStatus == .finished || chapter.url != nil
        Section {
            let inControlGroup = hasDownloadButton && hasShareButton
            let buttons = Group {
                if hasDownloadButton {
                    Button {
                        let downloadOnlyOnWifi = AppSettings.downloads.downloadOnlyOnWifi.get()
                        if
                            downloadOnlyOnWifi && Reachability.getConnectionType() == .wifi
                                || !downloadOnlyOnWifi
                        {
                            Task {
                                await DownloadManager.shared.download(
                                    manga: viewModel.manga,
                                    chapters: [chapter]
                                )
                            }
                        } else {
                            showConnectionAlert = true
                        }
                    } label: {
                        Label(
                            NSLocalizedString("DOWNLOAD"),
                            systemImage: inControlGroup ? "arrow.down.circle.fill" : "arrow.down.circle"
                        )
                    }
                }
                if hasShareButton {
                    Button {
                        showShareSheet(chapter: chapter)
                    } label: {
                        Label(
                            NSLocalizedString("SHARE"),
                            systemImage: inControlGroup ? "square.and.arrow.up.fill" : "square.and.arrow.up"
                        )
                    }
                }
            }
            if inControlGroup {
                ControlGroup {
                    buttons
                }
            } else {
                buttons
            }
        }

        if SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey) {
            Section {
                Button {
                    queueServerDownloads(chapters: [chapter])
                } label: {
                    Label("Download to Server", systemImage: "server.rack")
                }
            }
        }

        Section {
            if viewModel.readingHistory[chapter.key]?.page != nil {
                Button {
                    Task {
                        await viewModel.markUnread(chapters: [chapter])
                    }
                } label: {
                    Label(NSLocalizedString("MARK_UNREAD"), systemImage: "minus.circle")
                }
            }
            if viewModel.readingHistory[chapter.key]?.page != -1 {
                Button {
                    Task {
                        await viewModel.markRead(chapters: [chapter])
                    }
                } label: {
                    Label(NSLocalizedString("MARK_READ"), systemImage: "checkmark.circle")
                }
            }
            if !last && !secondSection {
                let previousRange = viewModel.chapterSortAscending ? 0..<index : index + 1..<viewModel.chapters.count
                Menu(NSLocalizedString("MARK_PREVIOUS")) {
                    Button {
                        let chapters = [AidokuRunner.Chapter](viewModel.chapters[previousRange])
                        Task {
                            await viewModel.markRead(chapters: chapters)
                        }
                    } label: {
                        Label(NSLocalizedString("READ"), systemImage: "checkmark.circle")
                    }
                    Button {
                        let chapters = [AidokuRunner.Chapter](viewModel.chapters[previousRange])
                        Task {
                            await viewModel.markUnread(chapters: chapters)
                        }
                    } label: {
                        Label(NSLocalizedString("UNREAD"), systemImage: "minus.circle")
                    }
                }
            }
        }

        Section {
            if viewModel.manga.isLocal() {
                // if the chapter is from the local source, add a button to remove it instead of download
                Button(role: .destructive) {
                    Task {
                        await LocalFileManager.shared.removeChapter(
                            mangaId: viewModel.manga.key,
                            chapterId: chapter.key
                        )
                        if let index = viewModel.chapters.firstIndex(of: chapter) {
                            withAnimation {
                                _ = viewModel.chapters.remove(at: index)
                            }
                        }
                    }
                } label: {
                    Label(NSLocalizedString("REMOVE"), systemImage: "trash")
                }
            } else {
                // a failed download leaves a partial chapter on disk, so it is removable in the same
                // way a complete one is; it keeps the download button as well, which retries it
                if downloadStatus == .finished || downloadStatus == .failed {
                    Button(role: .destructive) {
                        Task {
                            await DownloadManager.shared.delete(chapters: [identifier])
                        }
                    } label: {
                        Label(NSLocalizedString("REMOVE_DOWNLOAD"), systemImage: "trash")
                    }
                } else if downloadStatus == .downloading {
                    Button {
                        Task {
                            await DownloadManager.shared.cancelDownload(for: identifier)
                        }
                    } label: {
                        Label(NSLocalizedString("CANCEL_DOWNLOAD"), systemImage: "xmark")
                    }
                }
            }
        }
    }

    @ContentBuilder
    var rightNavbarButton: some View {
        RightNavbarButton(
            viewModel: viewModel,
            refreshController: refreshController,
            markAllRead: {
                let chapters = viewModel.listedChapters
                // only show loading indicator for a larger number of chapters
                if chapters.count > 100 {
                    showLoadingIndicator()
                }
                Task {
                    await viewModel.markRead(chapters: chapters)
                    hideLoadingIndicator()
                }
            },
            markAllUnread: {
                let chapters = viewModel.listedChapters
                if chapters.count > 100 {
                    showLoadingIndicator()
                }
                Task {
                    await viewModel.markUnread(chapters: chapters)
                    hideLoadingIndicator()
                }
            },
            downloadAll: {
                downloadChapters(unread: false)
            },
            downloadUnread: { limit in
                downloadChapters(unread: true, limit: limit)
            },
            editCategories: {
                path.present(
                    UINavigationController(
                        rootViewController: CategorySelectViewController(
                            manga: viewModel.manga
                        )
                    )
                )
            },
            migrate: {
                let migrateView = MigrateSelectDestinationView(
                    selectedSeries: [viewModel.manga],
                    selectedSources: viewModel.source.flatMap { [$0.toInfo()] } ?? []
                )
                let viewController = SwiftUINavigationViewController(rootView: migrateView)
                path.present(viewController)
            },
            showShareSheet: showShareSheet(item:),
            removeDownloads: {
                showRemoveAllConfirm = true
            },
            isSumidoku: SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey),
            editServerCategories: {
                showServerCategories = true
            },
            downloadToServer: { selection in
                switch selection {
                    case .all:
                        queueServerDownloads(chapters: viewModel.listedChapters)
                    case .unread:
                        queueServerDownloads(chapters: viewModel.listedChapters.filter {
                            viewModel.readingHistory[$0.key]?.page != -1
                        })
                    case .latest:
                        queueServerDownloads(chapters: Array(viewModel.listedChapters.prefix(10)))
                    case .range:
                        serverRangeText = ""
                        showServerRangePrompt = true
                }
            },
            editMode: $editMode
        ).equatable()
    }

    // sumidoku series id from the manga key (m:<id>), or from
    // the description notes for s: keys registered on open
    var serverMangaId: Int? {
        let key = viewModel.manga.key
        if key.hasPrefix("m:"), let id = Int(key.dropFirst(2)) {
            return id
        }
        if let description = viewModel.manga.description,
           let range = description.range(of: "Sumidoku ID: ") {
            let digits = description[range.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        return nil
    }

    func refreshServerDownloadStatuses() async {
        guard SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey) else { return }
        guard let entries = try? await SumidokuDownloads.entries(
            sourceKey: viewModel.manga.sourceKey
        ) else { return }
        serverDownloadEntries = entries
        serverDownloadStatuses = Dictionary(
            entries.map { ($0.chapterId, $0.status) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    // this series' server downloads, matched by chapter id
    var seriesServerDownloads: [SumidokuDownloads.Entry] {
        let chapterIds = Set(viewModel.listedChapters.compactMap { Int($0.key) })
        guard !chapterIds.isEmpty else { return [] }
        return serverDownloadEntries.filter { chapterIds.contains($0.chapterId) }
    }

    @ViewBuilder
    var serverDownloadBanner: some View {
        let entries = seriesServerDownloads
        let active = entries.filter(\.isActive)
        let failed = entries.filter { $0.status == "error" }
        if !active.isEmpty || !failed.isEmpty {
            let finished = entries.filter { $0.status == "finished" }.count
            let downloading = entries.first { $0.status == "downloading" }
            Button {
            showServerDownloads = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if active.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(
                        active.isEmpty
                            ? "\(failed.count) server download\(failed.count == 1 ? "" : "s") failed"
                            : "Downloading to server · \(finished)/\(entries.count)"
                    )
                    .font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !active.isEmpty {
                    ProgressView(
                        value: Double(finished),
                        total: Double(max(entries.count, 1))
                    )
                    if let downloading {
                        Text(
                            downloading.downloaded != nil && downloading.total != nil
                                ? "\(downloading.chapterLabel) · \(downloading.downloaded!)/\(downloading.total!) pages"
                                : downloading.chapterLabel
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .listRowInsets(.zero)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // expected next chapter from upload cadence, sumidoku series only
    @ViewBuilder
    var upcomingChapterLine: some View {
        if SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey) {
            let dates = viewModel.listedChapters.compactMap(\.dateUploaded)
            if let estimate = SumidokuUpcoming.estimate(
                dates: dates,
                completed: viewModel.manga.status == .completed
            ) {
                HStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock")
                        .foregroundStyle(estimate.isOverdue ? .orange : .secondary)
                    Text(estimate.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .listRowInsets(.zero)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    func queueServerDownloads(chapters: [AidokuRunner.Chapter]) {
        // queue oldest first so chapter 1 lands on the server before the
        // latest chapter; the server downloads in the order it receives
        let sorted = chapters.enumerated().sorted { lhs, rhs in
            let a = lhs.element
            let b = rhs.element
            let aNumber = a.chapterNumber ?? .infinity
            let bNumber = b.chapterNumber ?? .infinity
            if aNumber != bNumber { return aNumber < bNumber }
            let aVolume = a.volumeNumber ?? .infinity
            let bVolume = b.volumeNumber ?? .infinity
            if aVolume != bVolume { return aVolume < bVolume }
            let aDate = a.dateUploaded ?? .distantFuture
            let bDate = b.dateUploaded ?? .distantFuture
            if aDate != bDate { return aDate < bDate }
            return lhs.offset < rhs.offset
        }.map { $0.element }
        let ids = sorted.compactMap { Int($0.key) }
        guard !ids.isEmpty else {
            serverDownloadMessage = "No chapters to queue."
            return
        }
        Task {
            do {
                let queued = try await SumidokuDownloads.enqueue(
                    sourceKey: viewModel.manga.sourceKey,
                    chapterIds: ids
                )
                await refreshServerDownloadStatuses()
                serverDownloadMessage = queued == 1
                    ? "Queued 1 chapter on the server."
                    : "Queued \(queued) chapters on the server."
            } catch {
                serverDownloadMessage = "Couldn't reach the server. Check that Sumidoku is running."
            }
        }
    }

    func queueServerRange() {
        let text = serverRangeText.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: "-").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first else {
            serverDownloadMessage = "Enter a range like 1-50."
            return
        }
        let low = min(first, parts.last ?? first)
        let high = max(first, parts.last ?? first)
        let chapters = viewModel.listedChapters.filter { chapter in
            guard let number = chapter.chapterNumber else { return false }
            return Double(number) >= low && Double(number) <= high
        }
        queueServerDownloads(chapters: chapters)
    }

    func downloadChapters(unread: Bool, limit: Int? = nil) {
        if AppSettings.downloads.downloadOnlyOnWifi.get(), Reachability.getConnectionType() != .wifi {
            showConnectionAlert = true
            return
        }

        Task {
            if unread {
                await DownloadManager.shared.downloadUnread(manga: viewModel.manga, limit: limit)
            } else {
                await DownloadManager.shared.downloadAll(manga: viewModel.manga)
            }
        }
    }
}

extension MangaView {
    @ContentBuilder
    var toolbarContentBase: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            rightNavbarButton
        }

        ToolbarItem(placement: .topBarLeading) {
            if editMode == .active {
                // the downloaded chapters section is selectable too, so it has to be counted here
                let selectableCount = viewModel.listedChapters.count
                let allSelected = selectedChapters.count == selectableCount
                Button {
                    if allSelected {
                        selectedChapters = Set()
                    } else {
                        selectedChapters = Set(viewModel.listedChapters.map { $0.key })
                    }
                } label: {
                    if allSelected {
                        Text(NSLocalizedString("DESELECT_ALL"))
                    } else {
                        Text(NSLocalizedString("SELECT_ALL"))
                    }
                }
                .disabled(selectableCount == 0)
            }
        }
    }

    @available(iOS 26.0, *)
    @ContentBuilder
    var toolbarContentiOS26: some ToolbarContent {
        toolbarContentBase

        if editMode == .active {
            ToolbarItem(placement: .bottomBar) {
                toolbarMarkMenu
            }

            ToolbarSpacer(.flexible, placement: .bottomBar)

            if !viewModel.manga.isLocal() {
                ToolbarItem(placement: .bottomBar) {
                    toolbarDownloadButton
                }
            }
        }
    }

    var toolbar: some View {
        HStack {
            toolbarMarkMenu

            Spacer()

            if SumidokuDownloads.isSumidoku(sourceKey: viewModel.manga.sourceKey) {
                Button("To Server") {
                    queueServerDownloads(chapters: viewModel.chapters(forKeys: selectedChapters))
                    withAnimation {
                        editMode = .inactive
                    }
                }
                .disabled(selectedChapters.isEmpty)

                Spacer()
            }

            toolbarDownloadButton
        }
    }

    var toolbarMarkMenu: some View {
        Menu(NSLocalizedString("MARK")) {
            let title = if selectedChapters.count == 1 {
                NSLocalizedString("1_CHAPTER")
            } else {
                String(format: NSLocalizedString("%i_CHAPTERS"), selectedChapters.count)
            }
            Section(title) {
                Button {
                    let markChapters = viewModel.chapters(forKeys: selectedChapters)
                    Task {
                        await viewModel.markUnread(chapters: markChapters)
                    }
                    withAnimation {
                        editMode = .inactive
                    }
                } label: {
                    Label(NSLocalizedString("UNREAD"), systemImage: "minus.circle")
                }
                Button {
                    let markChapters = viewModel.chapters(forKeys: selectedChapters)
                    Task {
                        await viewModel.markRead(chapters: markChapters)
                    }
                    withAnimation {
                        editMode = .inactive
                    }
                } label: {
                    Label(NSLocalizedString("READ"), systemImage: "checkmark.circle")
                }
            }
        }
        .disabled(selectedChapters.isEmpty)
    }

    @ContentBuilder
    var toolbarDownloadButton: some View {
        let allChaptersQueued = !selectedChapters.contains(where: {
            viewModel.downloadStatus[$0] != .queued
        })
        let allChaptersDownloaded = !selectedChapters.contains(where: {
            viewModel.downloadStatus[$0] != .finished
        })
        if !selectedChapters.isEmpty && allChaptersQueued {
            Button(NSLocalizedString("CANCEL")) {
                Task { [selectedChapters] in
                    await DownloadManager.shared.cancelDownloads(for: selectedChapters.map {
                        .init(
                            sourceKey: viewModel.manga.sourceKey,
                            mangaKey: viewModel.manga.key,
                            chapterKey: $0
                        )
                    })
                }
                withAnimation {
                    editMode = .inactive
                }
            }
        } else if !selectedChapters.isEmpty && allChaptersDownloaded {
            Button(NSLocalizedString("REMOVE")) {
                showRemoveSelectedConfirm = true
            }
        } else {
            Button(NSLocalizedString("DOWNLOAD")) {
                let downloadChapters = (viewModel.manga.chapters ?? viewModel.chapters)
                    .filter { chapter in
                        let isSelected = selectedChapters.contains(chapter.key)
                        guard isSelected else { return false }
                        let isDownloaded = viewModel.downloadStatus[chapter.key] == .finished
                        let isDownloading = viewModel.downloadStatus[chapter.key] == .downloading
                        let isQueued = viewModel.downloadStatus[chapter.key] == .queued
                        guard !isDownloaded, !isDownloading, !isQueued else { return false }
                        return true
                    }
                    .reversed()

                let downloadOnlyOnWifi = AppSettings.downloads.downloadOnlyOnWifi.get()
                if
                    downloadOnlyOnWifi && Reachability.getConnectionType() == .wifi
                        || !downloadOnlyOnWifi
                {
                    Task {
                        await DownloadManager.shared.download(
                            manga: viewModel.manga,
                            chapters: Array(downloadChapters)
                        )
                    }
                } else {
                    showConnectionAlert = true
                }
                withAnimation {
                    editMode = .inactive
                }
            }
            .disabled(viewModel.source == nil || viewModel.manga.isLocal() || selectedChapters.isEmpty)
        }
    }
}

extension MangaView {
    func showShareSheet(chapter: AidokuRunner.Chapter) {
        if viewModel.downloadStatus[chapter.key] == .finished {
            Task {
                let identifier = ChapterIdentifier(
                    sourceKey: viewModel.manga.sourceKey,
                    mangaKey: viewModel.manga.key,
                    chapterKey: chapter.key
                )
                if let url = await DownloadManager.shared.getCompressedFile(for: identifier) {
                    showShareSheet(item: url)
                }
            }
        } else if let url = chapter.url {
            showShareSheet(item: url)
        }
    }

    func showShareSheet(item: Any) {
        let activityViewController = UIActivityViewController(
            activityItems: [item],
            applicationActivities: nil
        )
        guard let sourceView = path.rootViewController?.view else { return }
        activityViewController.popoverPresentationController?.sourceView = sourceView
        // manually positioned in top right of screen, near the right navigation bar button
        activityViewController.popoverPresentationController?.sourceRect = CGRect(
            x: sourceView.bounds.width - 30,
            y: 60,
            width: 0,
            height: 0
        )
        path.present(activityViewController)
    }

    func showLoadingIndicator() {
        UIApplication.shared.appDelegate?.showLoadingIndicator()
    }

    func hideLoadingIndicator() {
        Task {
            await UIApplication.shared.appDelegate?.hideLoadingIndicator()
        }
    }
}

private struct ChapterCellView<T: View>: View, Equatable {
    let source: AidokuRunner.Source?
    let sourceKey: String
    let chapter: AidokuRunner.Chapter
    let read: Bool
    let page: Int?
    let downloadStatus: DownloadStatus
    let downloadProgress: Float?
    let displayMode: ChapterTitleDisplayMode
    let isEditing: Bool

    var onPressed: (() -> Void)?
    var contextMenu: (() -> T)?

    private var locked: Bool {
        chapter.locked && !(downloadStatus == .finished)
    }

    var body: some View {
        let view = HStack {
            ChapterTableCell(
                source: source,
                sourceKey: sourceKey,
                chapter: chapter,
                read: read,
                page: page,
                downloadStatus: downloadStatus,
                downloadProgress: downloadProgress,
                displayMode: displayMode
            )
        }
        if isEditing {
            view
        } else {
            Button {
                onPressed?()
            } label: {
                view
            }
            .tint(.primary)
            .contextMenu {
                if !locked {
                    contextMenu?()
                }
            }
        }
    }

    static nonisolated func == (lhs: ChapterCellView<T>, rhs: ChapterCellView<T>) -> Bool {
        lhs.chapter == rhs.chapter
            && lhs.read == rhs.read
            && lhs.page == rhs.page
            && lhs.downloadStatus == rhs.downloadStatus
            && lhs.downloadProgress == rhs.downloadProgress
            && lhs.displayMode == rhs.displayMode
            && lhs.isEditing == rhs.isEditing
    }
}

private struct RightNavbarButton: View, Equatable {
    private let bookmarked: Bool
    private let hasCategories: Bool
    private let url: URL?
    private let hasDownloads: Bool
    private let canDownload: Bool
    private let isEditing: Bool
    private let refresh: () async -> Void

    let markAllRead: () -> Void
    let markAllUnread: () -> Void
    let downloadAll: () -> Void
    let downloadUnread: (Int?) -> Void
    let editCategories: () -> Void
    let migrate: () -> Void
    let showShareSheet: (URL) -> Void
    let removeDownloads: () -> Void
    let isSumidoku: Bool
    let editServerCategories: () -> Void
    let downloadToServer: (ServerDownloadSelection) -> Void

    enum ServerDownloadSelection {
        case all
        case unread
        case latest
        case range
    }

    @Binding var editMode: EditMode

    init(
        viewModel: MangaView.ViewModel,
        refreshController: RefreshController,
        markAllRead: @escaping () -> Void,
        markAllUnread: @escaping () -> Void,
        downloadAll: @escaping () -> Void,
        downloadUnread: @escaping (Int?) -> Void,
        editCategories: @escaping () -> Void,
        migrate: @escaping () -> Void,
        showShareSheet: @escaping (URL) -> Void,
        removeDownloads: @escaping () -> Void,
        isSumidoku: Bool = false,
        editServerCategories: @escaping () -> Void = {},
        downloadToServer: @escaping (ServerDownloadSelection) -> Void = { _ in },
        editMode: Binding<EditMode>
    ) {
        self.bookmarked = viewModel.bookmarked
        self.hasCategories = viewModel.hasCategories
        self.url = viewModel.manga.url
        self.hasDownloads = viewModel.downloadStatus.contains(where: { $0.value == .finished || $0.value == .failed })
        self.canDownload = viewModel.source != nil
            && !viewModel.manga.isLocal()
            && !(viewModel.manga.chapters?.isEmpty ?? true)
        self.refresh = refreshController.refresh

        self.markAllRead = markAllRead
        self.markAllUnread = markAllUnread
        self.downloadAll = downloadAll
        self.downloadUnread = downloadUnread
        self.editCategories = editCategories
        self.migrate = migrate
        self.showShareSheet = showShareSheet
        self.removeDownloads = removeDownloads
        self.isSumidoku = isSumidoku
        self.editServerCategories = editServerCategories
        self.downloadToServer = downloadToServer

        self.isEditing = editMode.wrappedValue == .active
        self._editMode = editMode
    }

    var body: some View {
        if editMode == .inactive {
            Menu {
                if let url {
                    Section {
                        Button {
                            showShareSheet(url)
                        } label: {
                            Label(NSLocalizedString("SHARE"), systemImage: "square.and.arrow.up")
                        }
                    }
                }

                Section {
                    Menu(NSLocalizedString("MARK_ALL")) {
                        Button {
                            markAllRead()
                        } label: {
                            Label(NSLocalizedString("READ"), systemImage: "checkmark.circle")
                        }
                        Button {
                            markAllUnread()
                        } label: {
                            Label(NSLocalizedString("UNREAD"), systemImage: "minus.circle")
                        }
                    }
                    if canDownload {
                        Menu {
                            Button(NSLocalizedString("NEXT_UNREAD")) {
                                downloadUnread(1)
                            }
                            ForEach([5, 10], id: \.self) { limit in
                                Button(String(format: NSLocalizedString("NEXT_%i_UNREAD"), limit)) {
                                    downloadUnread(limit)
                                }
                            }
                            Button(NSLocalizedString("UNREAD")) {
                                downloadUnread(nil)
                            }
                            Button(NSLocalizedString("ALL")) {
                                downloadAll()
                            }
                        } label: {
                            Label(NSLocalizedString("DOWNLOAD"), systemImage: "arrow.down.circle")
                        }
                    }
                    if isSumidoku {
                        Button {
                            editServerCategories()
                        } label: {
                            Label("Server Categories", systemImage: "folder")
                        }
                        Menu {
                            Button("All Chapters") {
                                downloadToServer(.all)
                            }
                            Button("Unread Chapters") {
                                downloadToServer(.unread)
                            }
                            Button("Latest 10") {
                                downloadToServer(.latest)
                            }
                            Button("Custom Range...") {
                                downloadToServer(.range)
                            }
                        } label: {
                            Label("Download to Server", systemImage: "server.rack")
                        }
                    }
                    Button {
                        withAnimation {
                            editMode = .active
                        }
                    } label: {
                        Label(NSLocalizedString("SELECT_CHAPTERS"), systemImage: "checkmark.circle")
                    }
                    if bookmarked {
                        if hasCategories {
                            Button {
                                editCategories()
                            } label: {
                                Label(NSLocalizedString("EDIT_CATEGORIES"), systemImage: "folder.badge.gearshape")
                            }
                        }
                        Button {
                            migrate()
                        } label: {
                            Label(NSLocalizedString("MIGRATE"), systemImage: "arrow.left.arrow.right")
                        }
                        if #available(iOS 18.0, *) { // only for system versions supporting swipe down to dismiss
                            Button {
                                Task {
                                    await refresh()
                                }
                            } label: {
                                Label(NSLocalizedString("REFRESH_DETAILS"), systemImage: "arrow.clockwise")
                            }
                        }
                    }
                }

                if hasDownloads {
                    Section {
                        Button(role: .destructive) {
                            removeDownloads()
                        } label: {
                            Label(
                                NSLocalizedString("REMOVE_ALL_DOWNLOADS"),
                                systemImage: "trash"
                            )
                        }
                    }
                }
            } label: {
                MoreIcon()
            }
        } else {
            DoneButton {
                withAnimation {
                    editMode = .inactive
                }
            }
        }

    }

    static nonisolated func == (lhs: RightNavbarButton, rhs: RightNavbarButton) -> Bool {
        lhs.bookmarked == rhs.bookmarked
            && lhs.hasCategories == rhs.hasCategories
            && lhs.url == rhs.url
            && lhs.hasDownloads == rhs.hasDownloads
            && lhs.canDownload == rhs.canDownload
            && lhs.isEditing == rhs.isEditing
    }
}

// hack for programmatically starting the refresh control from swiftui
@MainActor
private class RefreshController: ObservableObject {
    weak var list: UIScrollView?

    func refresh() {
        guard let list, let refreshControl = list.refreshControl else { return }
        if #available(iOS 17.4, *) {
            list.stopScrollingAndZooming() // fixes not scrolling down after refresh finishes
        }
        list.setContentOffset(CGPoint(x: 0, y: -list.safeAreaInsets.top - refreshControl.frame.height), animated: true)
        refreshControl.beginRefreshing()
        refreshControl.sendActions(for: .valueChanged)
    }
}
