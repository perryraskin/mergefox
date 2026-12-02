import SwiftUI

private struct PipelineNamespace: Decodable, Identifiable {
    let id: Int
    let pathWithNamespace: String?
    let fullPath: String?
    var name: String { pathWithNamespace ?? fullPath ?? "#\(id)" }
}

struct PipelineRun: Decodable, Identifiable, Hashable {
    let id: Int
    let projectId: Int?
    let status: String
    let ref: String?
    let sha: String?
    let webUrl: URL?
}

struct PipelineBrowser: View {
    let host: URL
    @State private var groups = false
    @State private var search = ""

    var body: some View {
        VStack {
            Picker("Browse pipelines by", selection: $groups) {
                Text("Repositories").tag(false)
                Text("Organizations").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal)
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let filters = query.isEmpty && !groups ? ["membership": "true"] : query.isEmpty ? [:] : ["search": query]
            PipelinePage(host: host, path: groups ? "groups" : "projects", query: filters,
                         section: groups ? "Groups" : "Repositories") { (item: PipelineNamespace) in
                NavigationLink {
                    if groups {
                        PipelinePage(host: host, path: "groups/\(item.id)/projects",
                                     query: ["include_subgroups": "true", "with_shared": "false"],
                                     section: "Repositories") { (project: PipelineNamespace) in
                            GroupProjectRuns(host: host, project: project)
                        }.navigationTitle(item.name)
                    } else {
                        PipelineHistory(host: host, project: String(item.id), title: item.name)
                    }
                } label: {
                    Label(item.name, systemImage: groups ? "person.3" : "folder")
                }
            }.id([String(groups), query])
        }
        .searchable(text: $search, prompt: groups ? "Search GitLab groups" : "Search repositories")
        .navigationTitle("Pipelines")
    }
}

private struct GroupProjectRuns: View {
    @EnvironmentObject var model: AppModel
    let host: URL
    let project: PipelineNamespace
    @State private var runs: [PipelineRun]?
    @State private var error: String?
    private var path: String { "projects/\(project.id)/pipelines" }

    var body: some View {
        Section {
            NavigationLink {
                PipelineHistory(host: host, project: String(project.id), title: project.name)
            } label: {
                Text(project.name).font(.headline)
            }
            if let error {
                Text(error).font(.caption)
            } else if let runs {
                if runs.isEmpty { Text("No pipelines").foregroundStyle(.secondary) }
                ForEach(runs) { run in PipelineRunRow(host: host, project: String(project.id), run: run) }
            } else {
                ProgressView()
            }
        }
        .task(id: project.id) {
            do {
                let result = try await model.api.request([PipelineRun].self, host: host, path: path, query: ["per_page": "3"])
                try Task.checkCancellation()
                runs = result
                error = nil
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct PipelineHistory: View {
    let host: URL
    let project: String
    var mrIID: Int?
    let title: String
    @EnvironmentObject var model: AppModel
    @State private var showingRun = false
    @State private var ref = ""
    @State private var starting = false
    @State private var error: String?
    @State private var refresh = UUID()
    @State private var created: PipelineRun?

    var body: some View {
        let path = "projects/\(project)" + (mrIID.map { "/merge_requests/\($0)" } ?? "") + "/pipelines"
        PipelinePage(host: host, path: path, section: "Pipelines") { (run: PipelineRun) in
            PipelineRunRow(host: host, project: project, run: run)
        }.id(refresh)
        .navigationTitle(title)
        .toolbar {
            if model.account?.host == host {
                Button("Run pipeline") { showingRun = true }.disabled(starting)
            }
        }
        .alert("Run pipeline", isPresented: $showingRun) {
            if mrIID == nil {
                TextField("Branch or tag", text: $ref).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Button("Cancel", role: .cancel) {}
            Button("Run") { Task { await start() } }
                .disabled(mrIID == nil && ref.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: { Text(mrIID == nil ? "Enter the branch or tag to run in \(title)." : "Start a new pipeline for this merge request?") }
        .alert("Pipeline could not start", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .navigationDestination(item: $created) { run in
            PipelineDetail(host: host, project: run.projectId.map(String.init) ?? project, initial: run)
        }
    }

    @MainActor private func start() async {
        guard !starting, model.account?.host == host else { return }
        starting = true
        defer { starting = false }
        do {
            created = try await model.api.startPipeline(host: host, project: project, mrIID: mrIID, ref: ref)
            refresh = UUID()
        } catch { self.error = error.localizedDescription }
    }
}

private struct PipelineRunRow: View {
    let host: URL
    let project: String
    let run: PipelineRun
    var body: some View {
        let details = VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("#\(String(run.id))").font(.subheadline.bold())
                Text(run.status.replacingOccurrences(of: "_", with: " ").capitalized)
                    .font(.subheadline).foregroundStyle(run.status == "failed" ? PajamasTheme.danger : run.status == "success" ? PajamasTheme.success : PajamasTheme.secondary)
            }
            Text([run.ref, run.sha.map { String($0.prefix(8)) }].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(PajamasTheme.secondary)
        }
        NavigationLink {
            PipelineDetail(host: host, project: run.projectId.map(String.init) ?? project, initial: run)
        } label: { details }

    }
}

private struct PipelinePage<Item: Decodable & Identifiable, Row: View>: View {
    @EnvironmentObject var model: AppModel
    let host: URL
    let path: String
    var query: [String: String] = [:]
    let section: String
    @ViewBuilder let row: (Item) -> Row
    @State private var page = 1
    @State private var items: [Item] = []
    @State private var hasNext = false
    @State private var loading = true
    @State private var error: String?
    @State private var generation = UUID()

    var body: some View {
        List {
            if loading { ProgressView() }
            else if let error {
                Text(error)
                Button("Retry") { Task { await load() } }
            } else if items.isEmpty {
                Text("No \(section.lowercased()) found.").foregroundStyle(.secondary)
            } else {
                ForEach(items, content: row)
            }
            if page > 1 || hasNext {
                HomePageControls(section: section, page: page, hasNext: hasNext, loading: loading) { page = $0 }
            }
        }
        .scrollContentBackground(.hidden)
        .background(PajamasTheme.canvas)
        .task(id: page) { await load() }
        .refreshable { await load() }
    }

    @MainActor private func load() async {
        let request = UUID()
        generation = request
        loading = true
        error = nil
        defer { if request == generation { loading = false } }
        do {
            let result = try await model.api.page(Item.self, host: host, path: path, query: query, page: page)
            try Task.checkCancellation()
            guard request == generation else { return }
            items = result.items
            hasNext = result.hasNext
        } catch {
            if request == generation && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
