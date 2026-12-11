import DevMateCore
import SwiftUI

/// What the lightbox shows: a pull request or run already read, or the
/// address of one still to read.
public enum DevLightboxItem: Hashable, Sendable {
    case pull(DevPullRequest)
    case run(DevPipelineRun)
    case commit(DevCommit)
    case address(DevItemAddress, host: RepoProviderKind)
}

/// A state pill over the Pipelines list.
public enum DevRunFilter: String, CaseIterable, Hashable, Sendable {
    case approval = "Approval"
    case running = "Running"
    case failed = "Failed"
    case succeeded = "Succeeded"

    func includes(_ state: DevPipelineRun.State) -> Bool {
        switch self {
        case .approval: state == .needsAction
        case .running: state == .running || state == .queued
        case .failed: state == .failed
        case .succeeded: state == .succeeded
        }
    }

    var tint: Color {
        switch self {
        case .approval: .orange
        case .running: .blue
        case .failed: DiffColors.removedText
        case .succeeded: .green
        }
    }
}

/// One repository in a list's repository menu, with how many rows it has.
struct DevRepoFilterEntry: Identifiable, Hashable {
    let repo: DevRepo
    let count: Int
    var id: String { repo.id }

    /// The owner on GitHub, the project on Azure DevOps.
    var container: String {
        let parts = (repo.remote ?? "").split(separator: "/")
        return parts.count >= 2 ? String(parts[parts.count - 2]) : ""
    }

    var title: String { repo.remote.flatMap { $0.split(separator: "/").last.map(String.init) } ?? repo.name }
}

/// The host chips that lead a filter bar when the model reads more than one
/// host: each names its host and how many rows it has, and picking one shows
/// only that host's rows.
struct DevHostChips: View {
    @ObservedObject var model: DevelopmentModel
    let count: (RepoProviderKind) -> Int

    var body: some View {
        if model.hosts.count > 1 {
            ForEach(model.hosts, id: \.self) { host in
                DevFilterChip(title: host.chipTitle, count: count(host), tint: host.chipTint, host: host,
                              isOn: model.hostFilter == host) { model.toggleHost(host) }
                    .help("Only \(host.chipTitle) rows")
            }
        }
    }
}

/// Mine and Others, after the host chips in Pulls and Commits: the same two
/// chips, in the same order, with the same meaning in each list. Mine is what
/// the signed-in person made or is part of, Others is what someone else made.
/// Turning one on turns the other off, and the choice holds in both lists.
/// The counts show once a host has said who is signed in.
struct DevOwnershipChips: View {
    @ObservedObject var model: DevelopmentModel
    let mine: Int
    let others: Int
    let mineHelp: String
    let othersHelp: String

    var body: some View {
        DevFilterChip(title: "Mine", count: model.viewers.isEmpty ? nil : mine,
                      tint: .accentColor, isOn: model.pullsOnlyMine) {
            model.pullsOnlyMine.toggle()
        }
        .help(mineHelp)
        DevFilterChip(title: "Others", count: model.viewers.isEmpty ? nil : others,
                      tint: .accentColor, isOn: model.pullsOnlyOthers) {
            model.pullsOnlyOthers.toggle()
        }
        .help(othersHelp)
    }
}

/// "All repositories", or one repository, picked from the hosts and their
/// owners or projects, each with how many rows it has.
struct DevRepoFilterMenu: View {
    @Binding var selection: String?
    let entries: [DevRepoFilterEntry]
    let hosts: [RepoProviderKind]

    var body: some View {
        if entries.count > 1 || selection != nil {
            Menu {
                Button { selection = nil } label: {
                    if selection == nil { Label("All repositories", systemImage: "checkmark") } else { Text("All repositories") }
                }
                Divider()
                ForEach(hosts, id: \.self) { host in
                    let onHost = entries.filter { $0.repo.provider == host }
                    if !onHost.isEmpty {
                        Section {
                            ForEach(containers(onHost), id: \.name) { container in
                                Menu {
                                    ForEach(container.entries) { entry in
                                        Button { selection = entry.id } label: {
                                            let title = "\(entry.title)  \(entry.count)"
                                            if selection == entry.id { Label(title, systemImage: "checkmark") } else { Text(title) }
                                        }
                                    }
                                } label: {
                                    Label("\(container.name.isEmpty ? "Other" : container.name)  \(container.count)",
                                          systemImage: "folder")
                                }
                            }
                        } header: {
                            Text("\(host.chipTitle)  \(onHost.reduce(0) { $0 + $1.count })")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                    Text(selectedTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 220, alignment: .leading)
                    if let selected {
                        Text("\(selected.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .appFont(.caption, weight: .medium)
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(-1)
            .help("Show one repository or all")
            .accessibilityLabel("Repository")
            .accessibilityValue(selectedTitle)
        }
    }

    private var selected: DevRepoFilterEntry? { entries.first { $0.id == selection } }

    private var selectedTitle: String {
        guard selection != nil else { return "All repositories" }
        return selected.map { $0.container.isEmpty ? $0.title : "\($0.container)/\($0.title)" } ?? "All repositories"
    }

    private func containers(_ entries: [DevRepoFilterEntry]) -> [(name: String, count: Int, entries: [DevRepoFilterEntry])] {
        var order: [String] = []
        var groups: [String: [DevRepoFilterEntry]] = [:]
        for entry in entries {
            if groups[entry.container] == nil { order.append(entry.container) }
            groups[entry.container, default: []].append(entry)
        }
        return order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
            let rows = (groups[name] ?? []).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            return (name, rows.reduce(0) { $0 + $1.count }, rows)
        }
    }
}

/// "Checked 5 sec. ago", the time a list was last read.
struct DevCheckedLabel: View {
    let loadedAt: Date?
    let isLoading: Bool

    var body: some View {
        HStack(spacing: 4) {
            if isLoading { ProgressView().controlSize(.mini) }
            if let loadedAt {
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text("Checked \(DevWeb.relative(loadedAt))")
                }
            }
        }
        .appFont(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize()
    }
}
