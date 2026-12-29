//
//  SumidokuCategoriesView.swift
//  Aidoku
//
//  browse and manage sumidoku library categories from the app:
//  create/rename/delete, see what's in each, and assign series
//  from their manga page
//

import AidokuRunner
import SwiftUI

struct SumidokuCategoriesView: View {
    let sourceKey: String

    @State private var categories: [SumidokuCategories.Category] = []
    @State private var entries: [SumidokuCategories.LibraryEntry] = []
    @State private var loaded = false
    @State private var loadFailed = false
    @State private var newCategoryName = ""
    @State private var showCreate = false
    @State private var renaming: SumidokuCategories.Category?
    @State private var renameText = ""
    @State private var deleting: SumidokuCategories.Category?

    var body: some View {
        List {
            if !loaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if loadFailed && categories.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "server.rack")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Couldn't Reach Server")
                        .font(.headline)
                    Text("Check that Sumidoku is running and Tailscale is on.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    NavigationLink {
                        SumidokuCategoryDetailView(
                            sourceKey: sourceKey,
                            title: "All Library",
                            entries: entries
                        )
                    } label: {
                        categoryRow(name: "All Library", count: entries.count, icon: "books.vertical")
                    }
                    NavigationLink {
                        SumidokuCategoryDetailView(
                            sourceKey: sourceKey,
                            title: "Uncategorized",
                            entries: entries.filter { $0.categoryIds.isEmpty }
                        )
                    } label: {
                        categoryRow(
                            name: "Uncategorized",
                            count: entries.filter { $0.categoryIds.isEmpty }.count,
                            icon: "tray"
                        )
                    }
                }

                Section("Categories") {
                    if categories.isEmpty {
                        Text("No categories yet. Create one with +.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(categories) { category in
                        NavigationLink {
                            SumidokuCategoryDetailView(
                                sourceKey: sourceKey,
                                title: category.name,
                                entries: entries.filter { $0.categoryIds.contains(category.id) }
                            )
                        } label: {
                            categoryRow(
                                name: category.name,
                                count: entries.filter { $0.categoryIds.contains(category.id) }.count,
                                icon: "folder"
                            )
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) {
                                deleting = category
                            }
                            Button("Rename") {
                                renameText = category.name
                                renaming = category
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
        }
        .navigationTitle("Server Categories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newCategoryName = ""
                    showCreate = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert("New Category", isPresented: $showCreate) {
            TextField("Name", text: $newCategoryName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newCategoryName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                Task {
                    _ = try? await SumidokuCategories.create(sourceKey: sourceKey, name: name)
                    await refresh()
                }
            }
        }
        .alert(
            "Rename Category",
            isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } }
            )
        ) {
            TextField("Name", text: $renameText)
            Button("Cancel", role: .cancel) { renaming = nil }
            Button("Rename") {
                guard let category = renaming else { return }
                let name = renameText.trimmingCharacters(in: .whitespaces)
                renaming = nil
                guard !name.isEmpty else { return }
                Task {
                    try? await SumidokuCategories.rename(
                        sourceKey: sourceKey,
                        id: category.id,
                        name: name
                    )
                    await refresh()
                }
            }
        }
        .confirmationDialog(
            "Delete \"\(deleting?.name ?? "")\"?",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Category", role: .destructive) {
                guard let category = deleting else { return }
                deleting = nil
                Task {
                    try? await SumidokuCategories.delete(sourceKey: sourceKey, id: category.id)
                    await refresh()
                }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("Series stay in your library, they just leave this category.")
        }
        .refreshable {
            await refresh()
        }
        .task {
            await refresh()
        }
    }

    private func categoryRow(name: String, count: Int, icon: String) -> some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text(name)
            Spacer()
            Text("\(count)")
                .foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
        do {
            async let categoriesTask = SumidokuCategories.categories(sourceKey: sourceKey)
            async let entriesTask = SumidokuCategories.library(sourceKey: sourceKey)
            categories = try await categoriesTask
            entries = try await entriesTask
            loadFailed = false
            // keep aidoku's own library categories in step
            await SumidokuCategories.mirrorToNative(
                sourceKey: sourceKey,
                categories: categories,
                entries: entries
            )
        } catch {
            loadFailed = true
        }
        loaded = true
    }
}

private struct SumidokuCategoryDetailView: View {
    let sourceKey: String
    let title: String
    let entries: [SumidokuCategories.LibraryEntry]

    @EnvironmentObject private var path: NavigationCoordinator

    var body: some View {
        List {
            if entries.isEmpty {
                Text("Nothing here yet. Assign series from their manga page with ••• → Server Categories.")
                    .foregroundStyle(.secondary)
            }
            ForEach(entries.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) { entry in
                Button {
                    open(entry)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if let unread = entry.unreadCount, unread > 0 {
                                Text("\(unread) unread")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func open(_ entry: SumidokuCategories.LibraryEntry) {
        guard let source = SourceManager.shared.store.source(for: sourceKey) else { return }
        let manga = AidokuRunner.Manga(
            sourceKey: sourceKey,
            key: "m:\(entry.id)",
            title: entry.title
        )
        path.push(MangaViewController(source: source, manga: manga, parent: path.rootViewController))
    }
}

// assign one series to categories, from its manga page
struct SumidokuAssignCategoriesView: View {
    let sourceKey: String
    let mangaId: Int
    let mangaIdentifier: MangaIdentifier

    @Environment(\.dismiss) private var dismiss

    @State private var categories: [SumidokuCategories.Category] = []
    @State private var selected: Set<Int> = []
    @State private var loaded = false
    @State private var loadFailed = false
    @State private var newCategoryName = ""
    @State private var showCreate = false

    var body: some View {
        List {
            if !loaded {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowSeparator(.hidden)
            } else if loadFailed {
                Text("Couldn't reach the Sumidoku server. Check Tailscale is on.")
                    .foregroundStyle(.secondary)
            } else if categories.isEmpty {
                Text("No categories yet. Create one with +.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(categories) { category in
                    Button {
                        if selected.contains(category.id) {
                            selected.remove(category.id)
                        } else {
                            selected.insert(category.id)
                        }
                    } label: {
                        HStack {
                            Text(category.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected.contains(category.id) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Server Categories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newCategoryName = ""
                    showCreate = true
                } label: {
                    Image(systemName: "plus")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task { await save() }
                }
                .disabled(!loaded || loadFailed)
            }
        }
        .alert("New Category", isPresented: $showCreate) {
            TextField("Name", text: $newCategoryName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                let name = newCategoryName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                Task {
                    if let created = try? await SumidokuCategories.create(
                        sourceKey: sourceKey,
                        name: name
                    ) {
                        categories.append(created)
                        selected.insert(created.id)
                    }
                }
            }
        }
        .task {
            do {
                async let categoriesTask = SumidokuCategories.categories(sourceKey: sourceKey)
                async let selectedTask = SumidokuCategories.categoryIds(
                    sourceKey: sourceKey,
                    mangaId: mangaId
                )
                categories = try await categoriesTask
                selected = Set(try await selectedTask)
            } catch {
                loadFailed = true
            }
            loaded = true
        }
    }

    private func save() async {
        do {
            try await SumidokuCategories.setCategories(
                sourceKey: sourceKey,
                mangaId: mangaId,
                categoryIds: Array(selected)
            )
            await SumidokuCategories.mirrorAssignment(
                mangaId: mangaIdentifier,
                allServerNames: categories.map(\.name),
                selectedNames: categories.filter { selected.contains($0.id) }.map(\.name)
            )
            dismiss()
        } catch {
            loadFailed = true
        }
    }
}
