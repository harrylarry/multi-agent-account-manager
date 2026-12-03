import Foundation

struct HarkSSEFrames {
    enum LimitExceeded: Error { case frame }

    let limit: Int
    private var line = Data()
    private var frame = Data()
    private var receivedData = false
    private var firstLine = true
    private var previousCR = false

    init(limit: Int = 1_048_576) {
        self.limit = limit
    }

    var hasUndispatchedData: Bool {
        if receivedData { return true }
        let lastLine = firstLine && line.starts(with: [0xef, 0xbb, 0xbf]) ? line.dropFirst(3) : line[...]
        return lastLine.prefix { $0 != 58 }.elementsEqual("data".utf8)
    }

    mutating func consume(_ byte: UInt8) throws -> Data? {
        defer { previousCR = byte == 13 }
        if byte == 10, previousCR { return nil }
        guard byte == 10 || byte == 13 else {
            guard line.count < limit else { throw LimitExceeded.frame }
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if firstLine {
            firstLine = false
            if line.starts(with: [0xef, 0xbb, 0xbf]) { line.removeFirst(3) }
        }
        if line.isEmpty {
            guard receivedData else { return nil }
            defer {
                frame.removeAll(keepingCapacity: true)
                receivedData = false
            }
            return frame
        }
        let field = line.prefix { $0 != 58 }
        guard field.elementsEqual("data".utf8) else { return nil }
        var value = line.dropFirst(min(field.count + 1, line.count))
        if value.first == 32 { value = value.dropFirst() }
        guard frame.count + value.count + (receivedData ? 1 : 0) <= limit else { throw LimitExceeded.frame }
        if receivedData { frame.append(10) }
        frame.append(contentsOf: value)
        receivedData = true
        return nil
    }
}

enum HarkRecoveryRead {
    static func needsRecovery(after streamEnd: String) -> Bool {
        streamEnd == "network_interruption" || streamEnd == "incomplete_frame"
    }

    static func reconnect(pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(750)) },
                          interrupted: () async -> Void, stream: () async -> String) async -> String {
        let first = await stream()
        guard needsRecovery(after: first), !Task.isCancelled else { return first }
        await interrupted()
        do {
            try await pause()
            try Task.checkCancellation()
        } catch { return first }
        return await stream()
    }

    static func isTransient(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .timedOut].contains(code)
    }

    static func poll<T>(pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(750)) },
                        operation: () async throws -> T) async throws -> T {
        try await pause()
        try Task.checkCancellation()
        do { return try await operation() }
        catch where isTransient(error) {
            try await pause()
            try Task.checkCancellation()
            return try await operation()
        }
    }
}

struct HarkReplyTracker {
    struct Artifact: Codable {
        let name: String
        let mediaType: String?
    }

    struct Card: Codable {
        let title: String
        let body: String
    }

    struct Reply: Codable, Identifiable {
        let id: String
        var text = ""
        var card: Card?
        var completed = false
        var updatedByPoll = false
        var artifacts: [Artifact] = []
    }

    private enum State { case observed, running, completed, failed }

    let conversation: String
    let requiresScopedCompletion: Bool
    var collectsReplies = true
    private(set) var rejectedFrame = false
    private(set) var sawSnapshot = false
    private(set) var sawMessageSnapshot = false
    private(set) var completed: [String] = []
    private var states: [String: State] = [:]
    private var scopedReplyIDs: Set<String> = []
    private var order: [String] = []
    private var storage: [String: Reply] = [:]

    init(conversation: String, requiresScopedCompletion: Bool = false) {
        self.conversation = conversation
        self.requiresScopedCompletion = requiresScopedCompletion
    }

    var replies: [Reply] { Array(order.reversed().prefix(20).compactMap { storage[$0] }) }
    var terminalCompletions: Set<String> { Set(states.compactMap { $0.value == .completed ? $0.key : nil }) }
    func sawOwnedReply(_ id: String) -> Bool { scopedReplyIDs.contains(id) && !rejectedFrame }
    func completedText(_ id: String) -> String? {
        guard !rejectedFrame, let reply = storage[id], reply.completed, !reply.text.isEmpty else { return nil }
        return reply.text
    }

    func taskActivity(partial: Bool) -> String? {
        let known = states.values.filter { $0 != .observed }
        guard !rejectedFrame, !known.isEmpty else { return nil }
        if known.contains(.running) { return "working" }
        return partial ? nil : "idle"
    }

    var artifactNames: [String] {
        var seen = Set<String>()
        return Array(order.reversed().flatMap { storage[$0]?.artifacts.map(\.name) ?? [] }
            .filter { seen.insert($0).inserted }.prefix(100))
    }

    mutating func apply(_ raw: Data, polling: Bool) {
        guard let frame = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              belongs(frame, contents: frame["data"] as? [String: Any]) else {
            rejectedFrame = true
            return
        }
        switch frame["type"] as? String {
        case "snapshot":
            guard let data = frame["data"] as? [String: Any] else { rejectedFrame = true; return }
            let scoped = hasScope(frame) || hasScope(data)
            let baseline = !sawSnapshot
            sawSnapshot = true
            if let rows = data["messages"] as? [String: [String: Any]] {
                sawMessageSnapshot = true
                for id in rows.keys.sorted() { observe(id, fields: rows[id] ?? [:], patch: false, polling: polling, baseline: baseline, scoped: scoped) }
            } else if let rows = (data["messages"] ?? data["items"]) as? [[String: Any]] {
                sawMessageSnapshot = true
                for row in rows {
                    if let id = row["id"] as? String ?? row["messageId"] as? String {
                        observe(id, fields: row, patch: false, polling: polling, baseline: baseline, scoped: scoped)
                    }
                }
            }
        case "patches":
            guard let rows = frame["data"] as? [[String: Any]] else { rejectedFrame = true; return }
            for patch in rows {
                guard belongs(patch) else { rejectedFrame = true; return }
                let scoped = hasScope(frame) || hasScope(patch)
                guard let id = patch["id"] as? String ?? patch["messageId"] as? String else { continue }
                switch patch["op"] as? String {
                case "entry_add", "message_add":
                    if (patch["entry"] as? String ?? "message") == "message" {
                        observe(id, fields: patch["value"] as? [String: Any] ?? [:], patch: false, polling: polling, scoped: scoped)
                    }
                case "message_update":
                    observe(id, fields: patch["fields"] as? [String: Any] ?? [:], patch: true, polling: polling, scoped: scoped)
                case "entry_remove", "message_remove", "message_delete":
                    states[id] = nil
                    scopedReplyIDs.remove(id)
                    storage[id] = nil
                    order.removeAll { $0 == id }
                    completed.removeAll { $0 == id }
                default: break
                }
            }
        default: break
        }
    }

    private func belongs(_ fields: [String: Any], contents: [String: Any]? = nil) -> Bool {
        ["conversationId", "conversation_id"].allSatisfy { key in
            [fields[key], contents?[key]].compactMap { $0 }.allSatisfy { ($0 as? String) == conversation }
        }
    }

    private func hasScope(_ fields: [String: Any]) -> Bool {
        fields["conversationId"] as? String == conversation || fields["conversation_id"] as? String == conversation
    }

    private mutating func observe(_ id: String, fields: [String: Any], patch: Bool, polling: Bool, baseline: Bool = false,
                                  scoped: Bool) {
        guard belongs(fields) else {
            if requiresScopedCompletion { rejectedFrame = true }
            return
        }
        if requiresScopedCompletion, [fields["id"], fields["messageId"]].compactMap({ $0 })
            .contains(where: { ($0 as? String) != id }) {
            rejectedFrame = true
            return
        }
        let author = fields["role"] as? String ?? fields["author"] as? String
        guard !id.isEmpty, id.utf8.count <= 256,
              author.map({ ["assistant", "bot", "hark"].contains($0) }) ?? (patch && states[id] != nil) else { return }
        let state: State?
        switch fields["jobStatus"] as? String {
        case "completed", "complete", "done", "finished", "succeeded": state = .completed
        case "failed", "error", "cancelled", "canceled", "interrupted": state = .failed
        case "running", "pending", "queued", "active", "starting": state = .running
        default: state = fields["isStreaming"] as? Bool == true ? .running : nil
        }
        if requiresScopedCompletion, state == .completed, fields["isStreaming"] as? Bool == true {
            rejectedFrame = true
            return
        }
        let previous = states[id] ?? .observed
        if requiresScopedCompletion,
           (previous == .completed && state == .failed) || (previous == .failed && state == .completed) {
            rejectedFrame = true
            return
        }
        let next = previous == .completed || previous == .failed ? previous : state ?? previous
        states[id] = next
        if requiresScopedCompletion && (scoped || hasScope(fields)) { scopedReplyIDs.insert(id) }
        if !baseline, previous != .completed, next == .completed { completed.append(id) }
        guard collectsReplies else { return }
        let rawText = Self.firstText(fields, keys: ["content", "text", "message"])
        if requiresScopedCompletion {
            guard scoped || hasScope(fields), state == .completed, next == .completed,
                  let rawText, rawText.unicodeScalars.count <= 24_000 else { return }
            if let previous = storage[id], previous.completed, previous.text != rawText {
                rejectedFrame = true
                return
            }
        }
        let text = rawText.map { Self.cap($0, at: 24_000) }
        let card = Self.card(fields["presentation"] as? [String: Any] ?? [:])
        let artifacts = Self.artifacts(fields)
        guard text != nil || card != nil || !artifacts.isEmpty || storage[id] != nil else { return }
        if storage[id] == nil {
            if order.count >= 64 { storage[order.removeFirst()] = nil }
            order.append(id)
        }
        var reply = storage[id] ?? Reply(id: id)
        let completed = state != nil && next == .completed
        var changed = completed && !reply.completed
        reply.completed = completed || reply.completed
        if let text, text != reply.text, !polling || !reply.text.hasPrefix(text) {
            reply.text = text
            changed = true
        }
        if let card, reply.card.map({ old in
            (!polling || !old.body.hasPrefix(card.body)) && (old.body != card.body || old.title != card.title)
        }) ?? true {
            reply.card = card
            changed = true
        }
        for artifact in artifacts where reply.artifacts.count < 32 && !reply.artifacts.contains(where: { $0.name == artifact.name }) {
            reply.artifacts.append(artifact)
            changed = true
        }
        reply.updatedByPoll = reply.updatedByPoll || (polling && changed)
        storage[id] = reply
    }

    private static func artifacts(_ fields: [String: Any]) -> [Artifact] {
        var output: [Artifact] = []
        for key in ["artifacts", "attachments", "files", "images", "videos"] {
            for item in fields[key] as? [Any] ?? [] {
                let row = item as? [String: Any] ?? [:]
                guard let source = firstText(row, keys: ["name", "filename", "path", "filePath"]) ?? (item as? String) else { continue }
                let path = source.split(maxSplits: 1, omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }.first ?? ""
                let base = path.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? ""
                let scalars = base.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars
                    .filter { $0.properties.generalCategory != .control }
                let name = String(String.UnicodeScalarView(scalars.prefix(160)))
                guard !name.isEmpty, !output.contains(where: { $0.name == name }) else { continue }
                let media = firstText(row, keys: ["mimeType", "mediaType", "contentType"]).flatMap { value in
                    value.utf8.count <= 60 && value.contains("/") && value.utf8.allSatisfy {
                        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [47, 43, 46, 45].contains($0)
                    } ? value : nil
                }
                output.append(.init(name: name, mediaType: media))
                if output.count == 32 { return output }
            }
        }
        return output
    }

    private static func card(_ fields: [String: Any]) -> Card? {
        guard let kind = fields["kind"] as? String else { return nil }
        let section: [String: Any]
        switch kind {
        case "summary", "code", "text_template", "table": section = fields[kind] as? [String: Any] ?? [:]
        case "document", "markdown", "article", "report":
            section = fields[kind] as? [String: Any] ?? fields["document"] as? [String: Any] ?? fields
        default: return nil
        }
        let body: String
        if kind == "table" {
            guard let columns = section["columns"] as? [Any], let rows = section["rows"] as? [Any] else { return nil }
            body = ([columns] + rows.prefix(40).compactMap { $0 as? [Any] }).map { row in
                row.prefix(12).map { cell in
                    if let text = cell as? String { return cap(text, at: 300) }
                    if let number = cell as? NSNumber { return number.description }
                    return ""
                }.joined(separator: " │ ")
            }.joined(separator: "\n")
        } else {
            guard let value = firstText(section, keys: ["markdown", "content", "body", "source"]) else { return nil }
            body = cap(value, at: 24_000)
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Card(title: cap(firstText(section, keys: ["title"]) ?? "回复卡片", at: 160), body: body)
    }

    private static func firstText(_ values: [String: Any], keys: [String]) -> String? {
        keys.lazy.compactMap { values[$0] as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func cap(_ value: String, at count: Int) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.prefix(count)))
    }
}
