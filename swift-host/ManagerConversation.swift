import CoreFoundation
import Foundation

/// A verified, in-memory text transcript. This is separate from ManagerSessionCache (titles only).
struct ManagerConversation: Equatable {
    struct Message: Identifiable, Equatable {
        enum Role: String { case user, assistant }
        let id: String
        let role: Role
        let text: String
    }

    enum Failure: LocalizedError, Equatable {
        case invalidID, invalidResponse, wrongConversation, unsupportedContent, capacity
        case harkHistoryUnverified

        var errorDescription: String? {
            switch self {
            case .invalidID: return "会话标识无效。"
            case .invalidResponse: return "无法核验对话正文格式，请打开网页查看。"
            case .wrongConversation: return "正文归属与所选会话不符，已停止预览。"
            case .unsupportedContent: return "此对话含尚未支持的消息结构，无法完整预览，请打开网页查看。"
            case .capacity: return "对话超出本地预览容量，请打开网页查看。"
            case .harkHistoryUnverified: return "Hark 现有接口仅核验了同步快照，完整历史契约尚未确认，暂不能预览。请关闭预览，使用会话行右侧箭头在对应账号中打开网页。"
            }
        }
    }

    enum Completeness: Equatable {
        case complete, partial, unknown

        var notice: String {
            switch self {
            case .complete: return "服务已确认本次返回全部历史。当前预览仅支持文本消息。"
            case .partial: return "历史未取全：仅显示本次返回的消息，较早内容请在网页查看。"
            case .unknown: return "历史完整性未知：服务未提供明确的结束标记，请在网页核对完整对话。"
            }
        }
    }

    let messages: [Message]
    let completeness: Completeness
    let hasOmittedContent: Bool

    static let omittedContentPlaceholder = "（此消息含图片或附件，请在网页查看）"

    // Only the repository's existing history endpoint and parameters are used. No invented cursor.
    static func museHistoryPath(_ thread: String) throws -> String {
        guard let id = UUID(uuidString: thread) else { throw Failure.invalidID }
        return "/chat/history?limit=30&transcript_mode=messages&session_id=" + id.uuidString.lowercased()
    }

    static func webURL(provider: String, thread: String, harkMain: Bool? = nil) throws -> String {
        switch provider {
        case "muse":
            guard let id = UUID(uuidString: thread) else { throw Failure.invalidID }
            return "https://muse.ai/thread/" + id.uuidString.lowercased()
        case "hark":
            guard HarkAccountReader.validID(thread), let harkMain else { throw Failure.invalidID }
            return harkMain ? "https://hark.com/chat" : "https://hark.com/project/" + thread
        default: throw Failure.invalidID
        }
    }

    static func museHistory(_ data: Data, thread: String) throws -> Self {
        guard let expected = UUID(uuidString: thread) else { throw Failure.invalidID }
        guard data.count <= 4 * 1024 * 1024 else { throw Failure.capacity }
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              raw["ok"] as? Bool != false, raw["success"] as? Bool != false,
              raw["error"] == nil || raw["error"] is NSNull,
              let body = (raw["result"] ?? raw) as? [String: Any],
              body["ok"] as? Bool != false, body["success"] as? Bool != false,
              body["error"] == nil || body["error"] is NSNull else { throw Failure.invalidResponse }
        let rootScope = try scope(raw, expected: expected)
        let bodyScope = try scope(body, expected: expected)
        // A partial page is still useful. Never infer completeness from the requested limit or row count.
        let markers = try [raw["has_more"], body["has_more"]].compactMap { value -> Bool? in
            guard let value else { return nil }
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw Failure.invalidResponse
            }
            return number.boolValue
        }
        let completeness: Completeness = markers.contains(true) ? .partial : markers.isEmpty ? .unknown : .complete
        let events = body["chat_events"] != nil
        guard !(events && body["messages"] != nil) else { throw Failure.invalidResponse }
        guard let rows = (body["chat_events"] ?? body["messages"]) as? [[String: Any]] else { throw Failure.invalidResponse }
        guard rows.count <= 2_000 else { throw Failure.capacity } // Local safety bound, not a provider page contract.
        guard !rows.isEmpty || rootScope || bodyScope else { throw Failure.wrongConversation }

        var output: [(sequence: UInt64, message: Message)] = []
        var ids = Set<String>()
        var sequences = Set<UInt64>()
        var hasOmittedContent = false
        for row in rows {
            let rowScope = try scope(row, expected: expected)
            let payloadCandidate: [String: Any]?
            let payloadScope: Bool
            if let candidate = row["payload"] as? [String: Any] {
                payloadCandidate = candidate
                payloadScope = try scope(candidate, expected: expected)
            } else {
                payloadCandidate = nil
                payloadScope = false
            }
            guard rootScope || bodyScope || rowScope || payloadScope else { throw Failure.wrongConversation }

            let payload: [String: Any]
            let role: Message.Role
            if events {
                guard let kind = row["event_name"] as? String else { throw Failure.invalidResponse }
                guard ["message.user", "message.assistant"].contains(kind) else {
                    hasOmittedContent = true
                    continue
                }
                guard let fields = payloadCandidate else { throw Failure.invalidResponse }
                payload = fields
                role = kind == "message.user" ? .user : .assistant
                if role == .assistant {
                    guard row["visibility"] as? String == "public" else { throw Failure.unsupportedContent }
                }
            } else {
                payload = row
                guard let value = row["role"] as? String, let known = Message.Role(rawValue: value) else {
                    throw Failure.unsupportedContent
                }
                role = known
                if let visibility = row["visibility"] as? String, visibility != "public" { throw Failure.unsupportedContent }
            }
            for fields in [row, payload] {
                if let visibility = fields["visibility"], visibility as? String != "public" {
                    throw Failure.unsupportedContent
                }
                if hasRichContent(fields) { hasOmittedContent = true }
            }
            let text = try messageText(payload, omitted: &hasOmittedContent)
            guard let id = (row["message_id"] ?? row["id"]) as? String, !id.isEmpty, id.utf8.count <= 256,
                  ids.insert(id).inserted else { throw Failure.invalidResponse }
            let sequence: UInt64
            if events {
                guard let number = row["seq"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let value = UInt64(number.stringValue), sequences.insert(value).inserted else {
                    throw Failure.invalidResponse
                }
                sequence = value
            } else {
                // Array order is retained for the existing `messages` response shape.
                sequence = UInt64(output.count)
            }
            output.append((sequence, Message(id: id, role: role, text: text)))
        }
        return Self(messages: output.sorted { $0.sequence < $1.sequence }.map { $0.message },
            completeness: completeness, hasOmittedContent: hasOmittedContent)
    }

    private static func scope(_ row: [String: Any], expected: UUID) throws -> Bool {
        guard let value = row["session_id"] else { return false }
        guard let text = value as? String, UUID(uuidString: text) == expected else { throw Failure.wrongConversation }
        return true
    }

    private static func hasRichContent(_ fields: [String: Any]) -> Bool {
        for key in ["artifacts", "attachments", "files", "images", "videos", "presentation"] {
            guard let value = fields[key], !(value is NSNull) else { continue }
            if let values = value as? [Any], values.isEmpty { continue }
            if let values = value as? [String: Any], values.isEmpty { continue }
            return true
        }
        return false
    }

    private static func messageText(_ fields: [String: Any], omitted: inout Bool) throws -> String {
        var messageOmitted = hasRichContent(fields)
        let text: String
        if let value = fields["content"] as? String {
            text = value
        } else if let parts = fields["content"] as? [[String: Any]], !parts.isEmpty {
            var pieces: [String] = []
            for part in parts {
                guard let type = part["type"] as? String else { throw Failure.invalidResponse }
                if type == "text" {
                    guard let value = part["text"] as? String else { throw Failure.invalidResponse }
                    pieces.append(value)
                } else {
                    messageOmitted = true
                }
            }
            text = pieces.isEmpty && messageOmitted ? omittedContentPlaceholder : pieces.joined()
        } else if let part = fields["content"] as? [String: Any] {
            guard part["type"] as? String != "text" else { throw Failure.invalidResponse }
            messageOmitted = true
            text = omittedContentPlaceholder
        } else if fields["content"] == nil || fields["content"] is NSNull {
            if let value = fields["text"] as? String {
                text = value
            } else if messageOmitted {
                text = omittedContentPlaceholder
            } else {
                throw Failure.unsupportedContent
            }
        } else {
            throw Failure.unsupportedContent
        }
        if let alternate = fields["text"], alternate as? String != text { throw Failure.unsupportedContent }
        if text.isEmpty {
            guard messageOmitted else { throw Failure.unsupportedContent }
            omitted = true
            return omittedContentPlaceholder
        }
        if messageOmitted { omitted = true }
        guard text.utf8.count <= 1024 * 1024 else { throw Failure.capacity }
        return text
    }
}

/// In-memory request ownership. A token and the complete account/conversation/route identity must match.
struct ManagerConversationPreviewState {
    struct Key: Equatable {
        let provider: String
        let account: String
        let thread: String
        let context: String
    }
    struct Request: Equatable {
        let id: UUID
        let key: Key
    }
    enum Phase: Equatable {
        case idle, loading, loaded(ManagerConversation), failed(String)
    }

    private(set) var key: Key?
    private(set) var request: Request?
    private(set) var phase: Phase = .idle

    mutating func begin(_ key: Key?) -> Request? {
        invalidate()
        guard let key else { return nil }
        let request = Request(id: UUID(), key: key)
        self.key = key
        self.request = request
        phase = .loading
        return request
    }

    @discardableResult
    mutating func finish(_ result: Result<ManagerConversation, Error>, for request: Request) -> Bool {
        guard self.request == request, key == request.key else { return false }
        self.request = nil
        switch result {
        case .success(let conversation): phase = .loaded(conversation)
        case .failure(let error):
            // Server responses, cookies, proxy errors and arbitrary error descriptions never reach the view.
            phase = .failed((error as? ManagerConversation.Failure)?.errorDescription ??
                "对话读取失败，请检查网络、登录状态或账号代理后重试。")
        }
        return true
    }

    mutating func cancel(_ request: Request) {
        guard self.request == request else { return }
        invalidate()
    }

    mutating func invalidate() {
        request = nil
        key = nil
        phase = .idle
    }
}
