import SwiftUI

struct PipelineJob: Decodable, Identifiable {
    let id: Int
    let name: String
    let stage: String
    let status: String
    let downstreamPipeline: PipelineRun?
    let webUrl: URL?

    var action: JobAction? {
        switch status {
        case "manual": return .play
        case "failed", "canceled", "success": return .retry
        default: return nil
        }
    }
}

enum JobAction: String {
    case play, retry
    var title: String { self == .play ? "Run job" : "Retry job" }
}

extension GitLabAPI {
    func startPipeline(host: URL, project: String, mrIID: Int?, ref: String) async throws -> PipelineRun {
        if let mrIID {
            return try await request(PipelineRun.self, host: host, path: "projects/\(project)/merge_requests/\(mrIID)/pipelines", method: "POST")
        }
        let ref = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ref.isEmpty else { throw AppError.message("Enter a branch or tag.") }
        return try await request(PipelineRun.self, host: host, path: "projects/\(project)/pipeline", method: "POST", body: ["ref": ref])
    }

    func perform(_ action: JobAction, host: URL, project: String, job: PipelineJob) async throws -> PipelineJob {
        guard job.action == action else { throw AppError.message("Refresh this job to see its available actions.") }
        return try await request(PipelineJob.self, host: host, path: "projects/\(project)/jobs/\(job.id)/\(action.rawValue)", method: "POST")
    }

    func pipelineJobs(host: URL, path: String) async throws -> [PipelineJob] {
        var jobs: [PipelineJob] = []
        var page = 1
        while true {
            try Task.checkCancellation()
            let batch = try await request([PipelineJob].self, host: host, path: path, query: ["page": String(page), "per_page": "100"])
            jobs += batch
            if batch.count < 100 { return jobs }
            page += 1
        }
    }
}

struct PipelineDetail: View {
    @EnvironmentObject var model: AppModel
    let host: URL
    let project: String
    let initial: PipelineRun
    @State private var latest: PipelineRun?
    @State private var jobs: [PipelineJob] = []
    @State private var bridges: [PipelineJob] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var bridgeError: String?
    @State private var confirming = false
    @State private var retrying = false
    @State private var generation = UUID()

    private var run: PipelineRun { latest ?? initial }
    private var path: String { "projects/\(project)/pipelines/\(initial.id)" }

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: run.status.capitalized)
                if let url = run.webUrl, url.scheme == "https" { Link("Open in GitLab", destination: url) }
                if let ref = run.ref { LabeledContent("Ref", value: ref) }
                if model.account?.host == host && ["failed", "canceled"].contains(run.status) {
                    Button("Retry pipeline") { confirming = true }.disabled(retrying)
                }
            }
            if let error { Text(error); Button("Refresh pipeline") { Task { await load() } } }
            if let bridgeError { Text("Downstream jobs: \(bridgeError)") }
            if !loaded && error == nil { ProgressView("Loading jobs…") }
            if loaded && jobs.isEmpty && bridges.isEmpty && bridgeError == nil { Text("No jobs in this pipeline.") }
            let steps = (jobs + bridges).sorted { $0.id < $1.id }
            let byStage = Dictionary(grouping: steps, by: \.stage)
            ForEach(byStage.keys.sorted { (byStage[$0]?.first?.id ?? 0) < (byStage[$1]?.first?.id ?? 0) }, id: \.self) { stage in
                Section(stage) {
                    ForEach(byStage[stage] ?? []) { job in
                        NavigationLink {
                            if let downstream = job.downstreamPipeline {
                                PipelineDetail(host: host, project: downstream.projectId.map(String.init) ?? project, initial: downstream)
                            } else {
                                PipelineJobDetail(host: host, project: project, initial: job,
                                                  bridge: bridges.contains { $0.id == job.id })
                            }
                        } label: { LabeledContent(job.name, value: job.status.capitalized) }
                    }
                }
            }
        }
        .navigationTitle("Pipeline #\(initial.id)")
        .task {
            repeat {
                await load()
                guard !Task.isCancelled, error == nil,
                      ["pending", "running", "preparing", "created", "waiting_for_resource"].contains(run.status) else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            } while !Task.isCancelled
        }
        .refreshable { await load() }
        .confirmationDialog("Retry failed or canceled jobs in pipeline #\(initial.id)?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Retry pipeline") { Task { await retry() } }
        }
    }

    @MainActor private func load() async {
        let token = UUID()
        generation = token
        do {
            async let summary = model.api.request(PipelineRun.self, host: host, path: path)
            async let tasks = model.api.pipelineJobs(host: host, path: path + "/jobs")
            async let triggers = model.api.pipelineJobs(host: host, path: path + "/bridges")
            let (pipeline, items) = try await (summary, tasks)
            guard token == generation, !Task.isCancelled else { return }
            latest = pipeline
            jobs = items
            loaded = true
            error = nil
            do {
                let result = try await triggers
                guard token == generation, !Task.isCancelled else { return }
                bridges = result
                bridgeError = nil
            } catch {
                if token == generation && !Task.isCancelled { bridgeError = error.localizedDescription }
            }
        } catch {
            if token == generation && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @MainActor private func retry() async {
        guard !retrying, model.account?.host == host else { return }
        retrying = true
        defer { retrying = false }
        do {
            latest = try await model.api.request(PipelineRun.self, host: host, path: path + "/retry", method: "POST")
            await load()
        } catch { self.error = error.localizedDescription }
    }
}

private struct PipelineJobDetail: View {
    @EnvironmentObject var model: AppModel
    let host: URL
    let project: String
    let initial: PipelineJob
    let bridge: Bool
    @State private var latest: PipelineJob?
    @State private var trace: String?
    @State private var error: String?
    @State private var pending: JobAction?
    @State private var working = false
    @State private var revision = UUID()
    @State private var generation = UUID()
    private var job: PipelineJob { latest ?? initial }

    var body: some View {
        List {
            LabeledContent(job.stage, value: job.status.capitalized)
            if let url = job.webUrl, url.scheme == "https" { Link("Open job in GitLab", destination: url) }
            if let action = job.action, model.account?.host == host {
                Button(action.title) { pending = action }.disabled(working)
            }
            if let error { Text(error).foregroundStyle(PajamasTheme.danger) }
            Section("Job log") {
                if bridge {
                    Text("Trigger jobs run a downstream pipeline and have no runner log.")
                } else if let trace {
                    if trace.isEmpty { Text("No log output yet.") }
                    else { Text(verbatim: trace).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                } else if error == nil { ProgressView() }
            }
        }
        .navigationTitle(job.name)
        .toolbar { Button("Refresh") { Task { await load() } }.disabled(working) }
        .refreshable { await load() }
        .task(id: revision) {
            await load()
            while !bridge && ["pending", "running", "preparing", "created", "waiting_for_resource"].contains(job.status) {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                if !working { await load() }
                if error != nil { return }
            }
        }
        .confirmationDialog("\(pending?.title ?? "Run job") · \(job.name)?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { action in
            Button(action.title) { Task { await submit(action) } }
        }
    }

    @MainActor private func load() async {
        guard !bridge else { return }
        let token = UUID()
        generation = token
        let id = job.id
        do {
            let result = try await model.api.request(PipelineJob.self, host: host, path: "projects/\(project)/jobs/\(id)")
            guard generation == token, !Task.isCancelled else { return }
            latest = result
            let output = try await model.api.jobTrace(host: host, project: project, jobID: id)
            guard generation == token, !Task.isCancelled else { return }
            trace = output
            error = nil
        } catch {
            if generation == token && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @MainActor private func submit(_ action: JobAction) async {
        guard !working, model.account?.host == host else { return }
        working = true
        generation = UUID()
        defer { working = false }
        do {
            let result = try await model.api.perform(action, host: host, project: project, job: job)
            latest = result
            trace = nil
            error = nil
            revision = UUID()
        } catch { self.error = error.localizedDescription }
    }
}
