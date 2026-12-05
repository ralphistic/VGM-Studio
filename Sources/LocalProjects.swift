import Foundation
import SwiftUI

enum LocalProjects {
    struct Entry: Identifiable {
        let url: URL
        let updated: Date
        var id: URL { url }
        var title: String { url.deletingPathExtension().lastPathComponent }
    }

    static func root() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent("VGM Projects", isDirectory: true)
    }

    static func contains(_ url: URL) -> Bool {
        guard let root = try? root() else { return false }
        return url.pathExtension == "vgmstudio" &&
            UUID(uuidString: url.deletingLastPathComponent().lastPathComponent) != nil &&
            url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path
    }

    static func entries() throws -> [Entry] {
        let folder = try root()
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let dirs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                               options: .skipsHiddenFiles)
        return dirs.filter { UUID(uuidString: $0.lastPathComponent) != nil }.flatMap { dir -> [Entry] in
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: .skipsHiddenFiles)) ?? []
            return urls.compactMap { url in
                guard url.pathExtension == "vgmstudio",
                      let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true else { return nil }
                return Entry(url: url, updated: values.contentModificationDate ?? .distantPast)
            }
        }.sorted { $0.updated > $1.updated }
    }

    static func save(from source: URL, replacing existing: URL?) throws -> URL {
        let target: URL
        let newProject: Bool
        if let existing, contains(existing) {
            target = existing; newProject = false
        } else {
            target = try root().appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(source.lastPathComponent)
            newProject = true
        }
        let folder = target.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(contentsOf: source, options: .mappedIfSafe).write(to: target, options: .atomic)
            return target
        } catch {
            if newProject { try? FileManager.default.removeItem(at: folder) }
            throw error
        }
    }

    static func remove(_ entry: Entry) throws {
        guard contains(entry.url) else { return }
        try FileManager.default.removeItem(at: entry.url.deletingLastPathComponent())
    }
}

struct StudioProjectsView: View {
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [LocalProjects.Entry] = []
    @State private var pendingRemoval: LocalProjects.Entry?
    @State private var issue: String?
    @State private var share: StudioShare?

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty && issue == nil {
                    ContentUnavailableView("No saved projects", systemImage: "folder",
                        description: Text("Save from an arrangement to pick up where you left off."))
                } else {
                    List {
                        ForEach(entries) { entry in
                            Button {
                                open(entry.url)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title).foregroundStyle(.primary)
                                    Text(entry.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                            }.accessibilityIdentifier("projects.open")
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) { pendingRemoval = entry }
                                Button("Share") { share = StudioShare(url: entry.url) }.tint(StudioTheme.accent)
                            }
                        }
                        if let issue { Text(issue).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Projects")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $share) { StudioShareSheet(url: $0.url) }
            .confirmationDialog("Delete this saved project?", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingRemoval) { entry in
                Button("Delete project", role: .destructive) {
                    do { try LocalProjects.remove(entry); reload() }
                    catch { issue = "Couldn’t delete the project. Try again." }
                }
                Button("Cancel", role: .cancel) {}
            }
            .task { reload() }
        }.tint(StudioTheme.accent)
    }

    private func reload() {
        do { entries = try LocalProjects.entries(); issue = nil }
        catch { issue = "Couldn’t load your saved projects. Try again." }
    }
}
