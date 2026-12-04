import SwiftUI

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var settings = false
    private var showingMR: Binding<Bool> {
        Binding(get: { model.location != nil }, set: { presented in
            if !presented && model.location != nil { model.closeMergeRequest() }
        })
    }
    private var accountButton: some View {
        Button { settings = true } label: { Image(systemName: "person.crop.circle").foregroundStyle(PajamasTheme.accent) }
            .accessibilityLabel("Account settings")
    }
    var body: some View {
        NavigationStack {
            HomeView()
                .navigationTitle("Mergefox")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(PajamasTheme.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.pull").foregroundStyle(PajamasTheme.orange)
                            Text("Mergefox").font(.headline).foregroundStyle(PajamasTheme.text)
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { accountButton }
                }
                .navigationDestination(isPresented: showingMR) {
                    MRView()
                        .navigationTitle("Merge request")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbarBackground(PajamasTheme.canvas, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { accountButton } }
                }
        }
        .sheet(isPresented: $settings) { AccountView() }
        .sheet(isPresented: $model.showSignIn) { AccountView() }
        .alert("Mergefox", isPresented: Binding(get: { model.error != nil && !model.errorInSheet }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
        .task { await model.loadHome() }
    }
}
struct HomeView: View {
    @EnvironmentObject var model: AppModel
    @State private var filtering = false
    @State private var openedPage = 1
    private var openedPageCount: Int { max(1, (model.recentURLs.count + 4) / 5) }
    private var visibleMerged: [MergeRequest] { HomePagination.items(model.recentlyMerged, page: model.mergedPage) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let user = model.user {
                    HStack(spacing: 10) { Avatar(person: user); Text("@\(user.username)").font(.subheadline).foregroundStyle(PajamasTheme.secondary); Spacer(); Text("GitLab").font(.caption).foregroundStyle(PajamasTheme.secondary) }
                } else {
                    Text("Code review, in your pocket.").font(.title3.bold())
                }
                if model.account == nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Your GitLab, wherever you are.").font(.headline)
                        Text("Sign in to review private MRs, reply to discussions, and approve changes.").foregroundStyle(PajamasTheme.secondary)
                        Button("Sign in to GitLab") { model.showSignIn = true }.buttonStyle(PajamasPrimaryButtonStyle())
                        Button("Explore the demo") { model.loadDemo() }.buttonStyle(PajamasDefaultButtonStyle())
                    }.card()
                } else {
                    ReleaseDashboardView()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("My merge requests", systemImage: "arrow.triangle.pull").font(.headline).foregroundStyle(PajamasTheme.text)
                            Spacer()
                            Button { filtering = true } label: {
                                Label(model.inboxFilters.activeCount(tab: model.inboxFilter) == 0 ? "Filters" : "Filters (\(model.inboxFilters.activeCount(tab: model.inboxFilter)))", systemImage: "line.3.horizontal.decrease")
                                    .font(.caption.weight(.semibold))
                            }.buttonStyle(PajamasDefaultButtonStyle())
                        }
                        PajamasTabs(selection: $model.inboxFilter, options: [("To review", "reviews"), ("Created by me", "authored")])
                            .onChange(of: model.inboxFilter) { _, _ in Task { await model.loadInbox() } }
                        if model.loadingInbox { ProgressView("Loading merge requests…").padding() }
                        else if model.inbox.isEmpty { Text(model.inboxFilters.status == "opened" && model.inboxFilters.activeCount(tab: model.inboxFilter) == 0 ? "Nothing waiting here." : "No merge requests match these filters.").foregroundStyle(PajamasTheme.secondary).padding(.vertical, 12) }
                        ForEach(model.inbox) { mr in
                            Button { Task { await model.open(mr.webUrl) } } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "arrow.triangle.pull").foregroundStyle(PajamasTheme.success).padding(.top, 3)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text((try? MRLocation.parse(mr.webUrl).project) ?? "GitLab").font(.caption).foregroundStyle(PajamasTheme.secondary)
                                        Text(mr.title).font(.subheadline.weight(.semibold)).foregroundStyle(PajamasTheme.text)
                                        Text("!\(mr.iid) opened by @\(mr.author.username)").font(.caption).foregroundStyle(PajamasTheme.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                            }
                            Divider()
                        }
                        if model.inboxPage > 1 || model.inboxHasNext {
                            HomePageControls(section: "My merge requests", page: model.inboxPage, hasNext: model.inboxHasNext, loading: model.loadingInbox) { page in
                                Task { await model.loadInbox(page: page) }
                            }
                        }
                    }.card()
                }
                if !model.recentURLs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("RECENTLY OPENED").font(.caption.weight(.semibold)).foregroundStyle(PajamasTheme.secondary)
                        ForEach(HomePagination.items(model.recentURLs, page: min(openedPage, openedPageCount)), id: \.self) { url in
                            Button { Task { await model.open(url) } } label: { Label(url.replacingOccurrences(of: "https://", with: ""), systemImage: "clock").font(.subheadline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                        if openedPageCount > 1 {
                            HomePageControls(section: "Recently opened", page: min(openedPage, openedPageCount), hasNext: openedPage < openedPageCount, loading: false) { openedPage = $0 }
                        }
                    }.card()
                }
                if model.account != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("RECENTLY MERGED").font(.caption.weight(.semibold)).foregroundStyle(PajamasTheme.secondary)
                        Text("Merge requests you created or were asked to review.").font(.caption).foregroundStyle(PajamasTheme.secondary)
                        if model.loadingMerged && model.recentlyMerged.isEmpty {
                            ProgressView("Loading merged requests…").padding(.vertical, 8)
                        } else if let error = model.mergedError {
                            Text(error).font(.subheadline).foregroundStyle(PajamasTheme.secondary)
                            Button("Retry") { Task { await model.loadRecentlyMerged() } }.buttonStyle(PajamasDefaultButtonStyle())
                        } else if model.recentlyMerged.isEmpty {
                            Text("No merged requests yet.").font(.subheadline).foregroundStyle(PajamasTheme.secondary)
                        }
                        ForEach(visibleMerged) { mr in
                            Button { Task { await model.open(mr.webUrl) } } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "arrow.triangle.merge").foregroundStyle(PajamasTheme.accent).padding(.top, 3)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text((try? MRLocation.parse(mr.webUrl).project) ?? "GitLab").font(.caption).foregroundStyle(PajamasTheme.secondary)
                                        Text(mr.title).font(.subheadline.weight(.semibold)).foregroundStyle(PajamasTheme.text)
                                        Text("!\(mr.iid) · @\(mr.author.username)\(mergedDate(mr.mergedAt))").font(.caption).foregroundStyle(PajamasTheme.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(PajamasTheme.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                            }.buttonStyle(.plain)
                            if mr.id != visibleMerged.last?.id { Divider() }
                        }
                        if model.mergedPage > 1 || HomePagination.hasNext(count: model.recentlyMerged.count, page: model.mergedPage) {
                            HomePageControls(section: "Recently merged", page: model.mergedPage, hasNext: HomePagination.hasNext(count: model.recentlyMerged.count, page: model.mergedPage), loading: model.loadingMerged) { page in
                                Task { await model.loadRecentlyMerged(page: page, reset: false) }
                            }
                        }
                    }.card()
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Open a merge request").font(.headline)
                    HStack {
                        PasteButton(payloadType: String.self) { values in if let first = values.first { model.openText = first } }.labelStyle(.titleAndIcon)
                        Spacer()
                    }
                    TextField("Paste a GitLab MR URL", text: $model.openText).keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().padding(12).background(PajamasTheme.inset, in: RoundedRectangle(cornerRadius: 12)).accessibilityIdentifier("mrURL")
                    Button { Task { await model.open(model.openText) } } label: { Label("Open merge request", systemImage: "arrow.up.right").frame(maxWidth: .infinity) }.buttonStyle(PajamasPrimaryButtonStyle()).disabled(model.openText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.loading)
                }.card()
            }.padding()
        }.background(PajamasTheme.canvas)
            .refreshable { openedPage = 1; await model.loadHome() }
            .onChange(of: model.recentURLs) { _, _ in openedPage = 1 }
            .sheet(isPresented: $filtering) { InboxFiltersView(filters: model.inboxFilters).environmentObject(model) }
    }
    private func mergedDate(_ value: String?) -> String {
        guard let value else { return "" }
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "" }
        return " · Merged \(date.formatted(.relative(presentation: .numeric)))"
    }
}
