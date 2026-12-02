import SwiftUI
import UIKit

struct MentionTarget: Identifiable, Decodable {
    let id: Int
    let name: String
    let username: String?
    let fullPath: String?
    let bot: Bool?
    let userType: String?
    var handle: String { username ?? fullPath ?? "" }
    var key: String { "\(username == nil ? "group" : "user"):\(id)" }
    var kind: String {
        if username == nil { return "Group" }
        if userType == "service_account" { return "Service account" }
        return bot == true ? "Bot / service account" : "Account"
    }
    static func matching(_ targets: [MentionTarget], query: String) -> [MentionTarget] {
        var unique: [String: MentionTarget] = [:]
        for target in targets where !target.handle.isEmpty {
            // Preserve bot metadata when an identity appears in multiple scoped sources.
            if unique[target.key] == nil || target.bot != nil || target.userType != nil { unique[target.key] = target }
        }
        return unique.values.filter {
            query.isEmpty || $0.handle.localizedCaseInsensitiveContains(query) || $0.name.localizedCaseInsensitiveContains(query)
        }.sorted { $0.handle.localizedStandardCompare($1.handle) == .orderedAscending }
    }

}

struct MentionSearchContext: Hashable {
    let location: MRLocation?
    let token: MentionToken?
}

struct MentionToken: Hashable {
    let range: NSRange
    let query: String
    static func at(_ text: String, selection: NSRange) -> MentionToken? {
        let ns = text as NSString
        guard selection.length == 0, selection.location <= ns.length else { return nil }
        let prefix = ns.substring(to: selection.location)
        guard let match = prefix.range(of: #"(?:^|[\s(\[{])@([A-Za-z0-9_./-]*)$"#, options: .regularExpression),
              let at = prefix[match].lastIndex(of: "@") else { return nil }
        let start = NSRange(prefix.startIndex..<at, in: prefix).length
        return MentionToken(range: NSRange(location: start, length: selection.location - start), query: String(prefix[prefix.index(after: at)...]))
    }
}

private func capture<T>(_ operation: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await operation()) } catch { return .failure(error) }
}

private struct MentionMRIdentities: Decodable {
    let author: MentionTarget?
    let assignees: [MentionTarget]?
    let reviewers: [MentionTarget]?
}

extension GitLabAPI {
    func mentionTargets(location: MRLocation, query: String) async throws -> [MentionTarget] {
        let project = "projects/\(Self.encodedProject(location.project))"
        // Include direct and inherited project members, including non-human accounts.
        async let users = capture {
            try await self.paginated(MentionTarget.self, host: location.host,
                                     path: "\(project)/members/all", query: ["query": query])
        }
        async let groups = capture {
            try await self.paginated(MentionTarget.self, host: location.host,
                                     path: "\(project)/groups", query: ["with_shared": "true"])
        }
        async let participants = capture {
            try await self.paginated(MentionTarget.self, host: location.host,
                                     path: "\(Self.path(location))/participants")
        }
        async let identities = capture {
            let mr = try await self.request(MentionMRIdentities.self, host: location.host,
                                            path: Self.path(location))
            return [mr.author].compactMap { $0 } + (mr.assignees ?? []) + (mr.reviewers ?? [])
        }
        let results = await [users, groups, participants, identities]
        var targets: [MentionTarget] = []
        var succeeded = false
        for result in results {
            if case .success(let values) = result { targets += values; succeeded = true }
        }
        if !succeeded, case .failure(let error) = results[0] { throw error }
        return MentionTarget.matching(targets, query: query)
    }
}

// UITextView preserves the insertion point when completing a mention in the middle of a draft.
struct MentionTextEditor: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    var label: String
    var onFocusChanged: (Bool) -> Void = { _ in }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .clear
        view.accessibilityLabel = label
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text; view.selectedRange = selection }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: MentionTextEditor
        init(_ parent: MentionTextEditor) { self.parent = parent }
        func textViewDidBeginEditing(_ view: UITextView) { parent.onFocusChanged(true) }
        func textViewDidEndEditing(_ view: UITextView) { parent.onFocusChanged(false) }
        func textViewDidChange(_ view: UITextView) { parent.text = view.text; parent.selection = view.selectedRange }
        func textViewDidChangeSelection(_ view: UITextView) { parent.selection = view.selectedRange }
    }
}
