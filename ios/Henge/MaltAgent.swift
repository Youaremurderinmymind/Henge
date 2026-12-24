import SwiftUI
import UIKit
import Security

// Malt —— a coding agent for Foundry that talks to any AI provider (OpenAI, Anthropic, Gemini,
// OpenAI-compatible servers), not just Claude. The terminal (Claude tab) is unchanged; the Malt
// tab puts the same build tools Foundry gives Claude (ToolServer: build, run_command, read_file,
// write_file, download, ...) in the hands of whichever model you pick.
//
// Layer 1 (this file, top): providers, streaming, the agent loop, settings.
// Layer 2 (bottom): the chat screen.

// MARK: - Providers

enum ProviderProtocol: String, Codable, CaseIterable, Identifiable {
    case openai, anthropic, gemini, dashscope
    var id: String { rawValue }
    var title: String {
        switch self {
        case .openai: return "OpenAI-compatible"
        case .anthropic: return "Anthropic (Claude)"
        case .gemini: return "Google Gemini"
        case .dashscope: return "Alibaba DashScope"
        }
    }
    var note: String {
        switch self {
        case .openai: return "OpenAI, OpenRouter, Groq, DeepSeek, Ollama, LM Studio, xAI, Mistral…"
        case .anthropic: return "Messages API, with tool use"
        case .gemini: return "generateContent API, function calling"
        case .dashscope: return "Qwen and others, OpenAI-style API"
        }
    }
}

struct Provider: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var kind: ProviderProtocol
    var baseURL: String
    var model: String
    var keyID: String = ""
    var key: String = ""            // never persisted; written to the Keychain, referenced by keyID
    var headers: [String: String] = [:]   // extra headers, e.g. for a gateway
    var toolMode: String = "auto"   // auto | manual | none

    static let catalogue: [Provider] = [
        Provider(name: "OpenAI", kind: .openai, baseURL: "https://api.openai.com/v1", model: "gpt-4.1"),
        Provider(name: "Claude", kind: .anthropic, baseURL: "https://api.anthropic.com", model: "claude-sonnet-4-5"),
        Provider(name: "Gemini", kind: .gemini, baseURL: "https://generativelanguage.googleapis.com/v1beta",
                 model: "gemini-2.5-pro"),
        Provider(name: "DeepSeek", kind: .openai, baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat"),
        Provider(name: "OpenRouter", kind: .openai, baseURL: "https://openrouter.ai/api/v1",
                 model: "anthropic/claude-sonnet-4.5"),
        Provider(name: "Groq", kind: .openai, baseURL: "https://api.groq.com/openai/v1",
                 model: "llama-3.3-70b-versatile"),
        Provider(name: "xAI", kind: .openai, baseURL: "https://api.x.ai/v1", model: "grok-4"),
        Provider(name: "Mistral", kind: .openai, baseURL: "https://api.mistral.ai/v1", model: "mistral-large-latest"),
        Provider(name: "Qwen (DashScope)", kind: .dashscope,
                 baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", model: "qwen-max"),
        Provider(name: "Ollama (this phone)", kind: .openai, baseURL: "http://127.0.0.1:11434/v1", model: "qwen2.5-coder"),
        Provider(name: "LM Studio (this phone)", kind: .openai, baseURL: "http://127.0.0.1:1234/v1", model: "local-model"),
        Provider(name: "Custom", kind: .openai, baseURL: "", model: ""),
    ]
}

enum MaltKeychain {
    static func load(_ id: String) -> String {
        guard !id.isEmpty else { return "" }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "com.henge.malt",
                                kSecAttrAccount as String: id,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data, let s = String(data: d, encoding: .utf8) else { return "" }
        return s
    }
    @discardableResult static func save(_ id: String, _ key: String) -> Bool {
        guard !id.isEmpty else { return true }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "com.henge.malt",
                                   kSecAttrAccount as String: id]
        SecItemDelete(base as CFDictionary)
        guard !key.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// One stored provider, as the user edits it (the key goes to the Keychain, not to the JSON file).
struct StoredProvider: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var kind: ProviderProtocol
    var baseURL: String
    var model: String
    var keyID: String = UUID().uuidString
    var headers: [String: String] = [:]
    var toolMode: String = "auto"
}

final class ProviderStore: ObservableObject {
    static let shared = ProviderStore()
    @Published var providers: [StoredProvider] = []
    @Published var activeID: String = ""

    private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("malt-providers.json")
    }()

    private init() { load() }

    func load() {
        guard let d = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([StoredProvider].self, from: d) else { return }
        providers = list
        activeID = UserDefaults.standard.string(forKey: "malt.active") ?? list.first?.id ?? ""
    }

    func save() {
        if let d = try? JSONEncoder().encode(providers) { try? d.write(to: file, options: .atomic) }
        UserDefaults.standard.set(activeID, forKey: "malt.active")
    }

    var active: StoredProvider? { providers.first { $0.id == activeID } ?? providers.first }

    func add(_ p: StoredProvider) { providers.append(p); if activeID.isEmpty { activeID = p.id }; save() }

    func update(_ p: StoredProvider, key: String?) {
        if let i = providers.firstIndex(where: { $0.id == p.id }) { providers[i] = p }
        if let key { MaltKeychain.save(p.keyID, key) }
        save()
    }

    func remove(_ p: StoredProvider) {
        providers.removeAll { $0.id == p.id }
        MaltKeychain.save(p.keyID, "")
        if activeID == p.id { activeID = providers.first?.id ?? "" }
        save()
    }
}

// MARK: - Conversation model

struct ToolCall: Codable, Equatable {
    var id: String
    var name: String
    var input: String        // raw JSON text
    var result: String = ""  // what the tool said
    var ok: Bool = true
}

enum ChatItem: Identifiable, Equatable {
    case message(role: String, text: String, thinking: String, id: UUID = UUID())
    case tool(ToolCall, id: UUID = UUID())

    var id: UUID {
        switch self {
        case .message(_, _, _, let id): return id
        case .tool(_, let id): return id
        }
    }
    static func == (a: ChatItem, b: ChatItem) -> Bool {
        switch (a, b) {
        case (.message(let r1, let t1, let k1, let i1), .message(let r2, let t2, let k2, let i2)): return r1 == r2 && t1 == t2 && k1 == k2 && i1 == i2
        case (.tool(let c1, let i1), .tool(let c2, let i2)): return c1 == c2 && i1 == i2
        default: return false
        }
    }
}

struct ChatTurn: Codable, Equatable {
    var role: String          // user | assistant | tool
    var text: String = ""
    var toolCalls: [ToolCall] = []
    var toolCallID: String = ""
    var toolName: String = ""
}

// MARK: - Wire formats

enum MaltError: LocalizedError {
    var message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

enum SSE {
    /// Lines of `data:` from an SSE body; returns nil at [DONE].
    static func events(_ bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data:") else { continue }
                        let p = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if p == "[DONE]" { break }
                        if p.isEmpty { continue }
                        cont.yield(p)
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
    static func errorText(_ raw: String) -> String {
        if let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            if let e = o["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = o["message"] as? String { return m }
            if let e = o["error"] as? String { return e }
        }
        return String(raw.prefix(300))
    }
}

struct ModelClient {
    let provider: StoredProvider
    let key: String
    let headers: [String: String]

    var base: String {
        var s = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func models() async throws -> [String] {
        switch provider.kind {
        case .anthropic:
            return try await anthropicModels()
        case .gemini:
            return try await geminiModels()
        default:
            return try await openAIModels()
        }
    }

    // MARK: OpenAI-compatible

    private func openAIModels() async throws -> [String] {
        guard let u = URL(string: base + "/models") else { throw MaltError("The server address isn't a valid link.") }
        var r = request(u)
        r.timeoutInterval = 30
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MaltError(status(code, String(decoding: d, as: UTF8.self))) }
        let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        let list = o?["data"] as? [[String: Any]] ?? []
        return list.compactMap { $0["id"] as? String }.sorted()
    }

    private func request(_ u: URL) -> URLRequest {
        var r = URLRequest(url: u)
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    private func status(_ code: Int, _ body: String) -> String {
        switch code {
        case 401, 403: return "The server refused the key (\(code)). Check it in the provider settings."
        case 404: return "Nothing at that address (404)."
        case 429: return "Rate-limited (429). Wait and try again."
        default: return "Server error \(code): \(SSE.errorText(body))"
        }
    }

    /// One streaming round, OpenAI chat/completions shape. Yields text, thinking and finished tool calls.
    func streamOpenAI(model: String, messages: [[String: Any]], tools: [[String: Any]], thinking: Bool)
        -> AsyncThrowingStream<StreamPiece, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard let u = URL(string: base + "/chat/completions") else { throw MaltError("Bad server address.") }
                    var r = request(u)
                    r.httpMethod = "POST"
                    r.timeoutInterval = 600
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    var body: [String: Any] = ["model": model, "messages": messages, "stream": true]
                    if !tools.isEmpty { body["tools"] = tools }
                    if !thinking { body["chat_template_kwargs"] = ["enable_thinking": false] }
                    r.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code != 200 {
                        var t = ""
                        for try await line in bytes.lines { t += line; if t.count > 3000 { break } }
                        throw MaltError(status(code, t))
                    }
                    var calls: [Int: (id: String, name: String, args: String)] = [:]
                    for try await ev in SSE.events(bytes) {
                        guard let o = try? JSONSerialization.jsonObject(with: Data(ev.utf8)) as? [String: Any] else { continue }
                        if let err = o["error"] { throw MaltError(SSE.errorText(String(describing: err))) }
                        let choices = o["choices"] as? [[String: Any]] ?? []
                        guard let delta = choices.first?["delta"] as? [String: Any] else { continue }
                        if let t = delta["content"] as? String, !t.isEmpty { cont.yield(.text(t)) }
                        for k in ["reasoning_content", "reasoning"] {
                            if let t = delta[k] as? String, !t.isEmpty { cont.yield(.thinking(t)) }
                        }
                        if let tcs = delta["tool_calls"] as? [[String: Any]] {
                            for tc in tcs {
                                let idx = (tc["index"] as? Int) ?? 0
                                var c = calls[idx] ?? (id: "", name: "", args: "")
                                if let id = tc["id"] as? String, !id.isEmpty { c.id = id }
                                if let f = tc["function"] as? [String: Any] {
                                    if let n = f["name"] as? String { c.name += n }
                                    if let a = f["arguments"] as? String { c.args += a }
                                }
                                calls[idx] = c
                            }
                        }
                        if let f = choices.first?["finish_reason"] as? String, !f.isEmpty { _ = f }
                    }
                    for (i, c) in calls.sorted(by: { $0.key < $1.key }) where !c.name.isEmpty {
                        cont.yield(.tool(ToolCall(id: c.id.isEmpty ? "call_\(i)" : c.id, name: c.name, input: c.args.isEmpty ? "{}" : c.args)))
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Anthropic

    private func anthropicModels() async throws -> [String] {
        guard let u = URL(string: base + "/v1/models") else { throw MaltError("Bad server address.") }
        var r = URLRequest(url: u)
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.timeoutInterval = 30
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MaltError(status(code, String(decoding: d, as: UTF8.self))) }
        let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (o?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    func streamAnthropic(model: String, messages: [[String: Any]], system: String, tools: [[String: Any]], thinking: Bool)
        -> AsyncThrowingStream<StreamPiece, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard let u = URL(string: base + "/v1/messages") else { throw MaltError("Bad server address.") }
                    var r = URLRequest(url: u)
                    r.httpMethod = "POST"
                    r.timeoutInterval = 600
                    r.setValue(key, forHTTPHeaderField: "x-api-key")
                    r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
                    var body: [String: Any] = ["model": model, "max_tokens": 8192, "messages": messages, "stream": true]
                    if !system.isEmpty { body["system"] = system }
                    if !tools.isEmpty { body["tools"] = tools }
                    if thinking { body["thinking"] = ["type": "enabled", "budget_tokens": 2048] }
                    r.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code != 200 {
                        var t = ""
                        for try await line in bytes.lines { t += line; if t.count > 3000 { break } }
                        throw MaltError(status(code, t))
                    }
                    var calls: [Int: (id: String, name: String, args: String)] = [:]
                    for try await ev in SSE.events(bytes) {
                        guard let o = try? JSONSerialization.jsonObject(with: Data(ev.utf8)) as? [String: Any] else { continue }
                        let type = o["type"] as? String ?? ""
                        if type == "error", let e = o["error"] as? [String: Any], let m = e["message"] as? String { throw MaltError(m) }
                        if type == "content_block_start", let cb = o["content_block"] as? [String: Any],
                           (cb["type"] as? String) == "tool_use" {
                            let idx = (o["index"] as? Int) ?? 0
                            calls[idx] = (cb["id"] as? String ?? "toolu_\(idx)", cb["name"] as? String ?? "", "")
                        }
                        if type == "content_block_delta", let d = o["delta"] as? [String: Any] {
                            let idx = (o["index"] as? Int) ?? 0
                            switch d["type"] as? String {
                            case "text_delta": if let t = d["text"] as? String, !t.isEmpty { cont.yield(.text(t)) }
                            case "thinking_delta": if let t = d["thinking"] as? String, !t.isEmpty { cont.yield(.thinking(t)) }
                            case "input_json_delta": if let t = d["partial_json"] as? String, calls[idx] != nil { calls[idx]?.args += t }
                            default: break
                            }
                        }
                    }
                    for (i, c) in calls.sorted(by: { $0.key < $1.key }) where !c.name.isEmpty {
                        cont.yield(.tool(ToolCall(id: c.id, name: c.name, input: c.args.isEmpty ? "{}" : c.args)))
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Gemini

    private func geminiModels() async throws -> [String] {
        guard let u = URL(string: base + "/models?key=\(key)") else { throw MaltError("Bad server address.") }
        var r = URLRequest(url: u)
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.timeoutInterval = 30
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw MaltError(status(code, String(decoding: d, as: UTF8.self))) }
        let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (o?["models"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }.sorted()
    }

    func streamGemini(model: String, contents: [[String: Any]], system: String, tools: [[String: Any]])
        -> AsyncThrowingStream<StreamPiece, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard let u = URL(string: "\(base)/models/\(model):streamGenerateContent?alt=sse&key=\(key)") else { throw MaltError("Bad server address.") }
                    var r = URLRequest(url: u)
                    r.httpMethod = "POST"
                    r.timeoutInterval = 600
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
                    var body: [String: Any] = ["contents": contents]
                    if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": system]]] }
                    if !tools.isEmpty { body["tools"] = [["functionDeclarations": tools]] }
                    r.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, resp) = try await URLSession.shared.bytes(for: r)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if code != 200 {
                        var t = ""
                        for try await line in bytes.lines { t += line; if t.count > 3000 { break } }
                        throw MaltError(status(code, t))
                    }
                    var n = 0
                    for try await ev in SSE.events(bytes) {
                        guard let o = try? JSONSerialization.jsonObject(with: Data(ev.utf8)) as? [String: Any] else { continue }
                        guard let cand = (o["candidates"] as? [[String: Any]])?.first,
                              let parts = (cand["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { continue }
                        for p in parts {
                            if let t = p["text"] as? String, !t.isEmpty { cont.yield(.text(t)) }
                            if let fc = p["functionCall"] as? [String: Any], let name = fc["name"] as? String {
                                n += 1
                                let args = fc["args"] as? [String: Any] ?? [:]
                                let s = (try? JSONSerialization.data(withJSONObject: args)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                                cont.yield(.tool(ToolCall(id: "gemini_\(n)", name: name, input: s)))
                            }
                        }
                    }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }
}

enum StreamPiece {
    case text(String)
    case thinking(String)
    case tool(ToolCall)
}

/// Where the agent's own file tools look (set before each tool call; tools run off the main thread).
enum ProjectToolContext {
    nonisolated(unsafe) static var folder: URL?
}

// MARK: - Agent loop

@MainActor
final class MaltAgent: ObservableObject {
    static let shared = MaltAgent()
    static let maxRounds = 40

    @Published var items: [ChatItem] = []
    @Published var turns: [ChatTurn] = []
    @Published var busy = false
    @Published var status = ""
    @Published var error = ""
    @Published var streamingNextText = ""
    private var task: Task<Void, Never>?

    static let system = """
    You are Malt, a coding agent running on the user's iPhone inside Foundry (a workshop for building iPhone apps on the phone).
    You work in the projects folder shown by the tools. You can run shell commands (run_command), read/write/edit files, build the project to an unsigned IPA (build), download files and GitHub repositories, and list a project's files.
    Rules: one build job at a time; no spaces in project folder names; use GNU make by its full path when needed; keep builds on screen; a compiled program cannot start another program on the phone (use the shims in tools/foundry or run via the shell tool).
    Before starting or porting a project call project_help once. Read before you write. Make small, verifiable changes and build to check them.
    Answer in the language the user writes in. Be concise and concrete; show what you changed and what happened.
    """

    var provider: StoredProvider? { ProviderStore.shared.active }

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        error = ""
        items.append(.message(role: "user", text: trimmed, thinking: ""))
        turns.append(ChatTurn(role: "user", text: trimmed))
        run()
    }

    func stop() {
        task?.cancel()
        task = nil
        busy = false
        status = "Stopped"
    }

    func reset() {
        stop()
        items.removeAll()
        turns.removeAll()
        error = ""
        status = ""
        streamingNextText = ""
    }

    /// Inputs the agent itself adds on top of ProjectTools (which wins on a name clash).
    private static let readFileTool: ToolServer.Tool = { ToolServer.Tool(
        name: "read_file",
        about: "Read a text file (lines, with line numbers). Path is relative to the projects folder, or the folder argument picks one.",
        inputs: [("path", "string", "File, relative to the projects folder"), ("folder", "string", "Project folder, optional"),
                 ("start", "integer", "First line, optional (1-based)"), ("count", "integer", "How many lines, optional (default 400)")]) { a in
            guard let p = a["path"] as? String, let folder = ProjectToolContext.folder else { return (false, "No projects folder.") }
            var rel = p
            if let f = a["folder"] as? String, !f.isEmpty, !p.hasPrefix("/") { rel = f + "/" + p }
            guard let u = ToolServer.inside(rel, folder) else { return (false, "Path must be inside the projects folder.") }
            guard let d = try? Data(contentsOf: u) else { return (false, "Cannot read \(rel).") }
            if d.count > 2_000_000 { return (false, "\(rel) is \(d.count) bytes; too large to read whole.") }
            let text = String(decoding: d, as: UTF8.self)
            let lines = text.components(separatedBy: .newlines)
            let start = max(1, a["start"] as? Int ?? 1)
            let count = max(1, a["count"] as? Int ?? 400)
            let end = min(lines.count, start + count - 1)
            guard start <= lines.count else { return (true, "(\(lines.count) lines; nothing at line \(start))") }
            var out = (start...end).map { String(format: "%5d\t%@", $0, lines[$0 - 1]) }
            if end < lines.count { out.append("… \(lines.count - end) more lines") }
            return (true, out.joined(separator: "\n"))
        }) }()

    private static let writeFileTool: ToolServer.Tool = { ToolServer.Tool(
        name: "write_file",
        about: "Write (or make) a text file in the projects folder. Creates parent folders. Use edit_file for a small change.",
        inputs: [("path", "string", "File, relative to the projects folder"), ("content", "string", "The whole contents"),
                 ("folder", "string", "Project folder, optional")]) { a in
            guard let p = a["path"] as? String, let content = a["content"] as? String, let folder = ProjectToolContext.folder else { return (false, "path, content and a projects folder are needed.") }
            var rel = p
            if let f = a["folder"] as? String, !f.isEmpty, !p.hasPrefix("/") { rel = f + "/" + p }
            guard let u = ToolServer.inside(rel, folder) else { return (false, "Path must be inside the projects folder.") }
            do {
                try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: u, atomically: true, encoding: .utf8)
                return (true, "Wrote \(content.utf8.count) bytes to \(u.path)")
            } catch { return (false, "Could not write: \(error.localizedDescription)") }
        }) }()

    private static let editFileTool: ToolServer.Tool = { ToolServer.Tool(
        name: "edit_file",
        about: "Replace the first exact occurrence of old_text with new_text in a text file of the projects folder.",
        inputs: [("path", "string", "File, relative to the projects folder"), ("old_text", "string", "Exact text to find"),
                 ("new_text", "string", "Replacement"), ("folder", "string", "Project folder, optional")]) { a in
            guard let p = a["path"] as? String, let old = a["old_text"] as? String, let new = a["new_text"] as? String,
                  let folder = ProjectToolContext.folder else { return (false, "path, old_text, new_text and a projects folder are needed.") }
            var rel = p
            if let f = a["folder"] as? String, !f.isEmpty, !p.hasPrefix("/") { rel = f + "/" + p }
            guard let u = ToolServer.inside(rel, folder) else { return (false, "Path must be inside the projects folder.") }
            guard let d = try? Data(contentsOf: u), let text = String(data: d, encoding: .utf8) else { return (false, "Cannot read \(rel).") }
            guard let r = text.range(of: old) else { return (false, "old_text was not found in \(rel).") }
            let out = text.replacingCharacters(in: r, with: new)
            do { try out.write(to: u, atomically: true, encoding: .utf8); return (true, "Edited \(rel).") }
            catch { return (false, "Could not write \(rel): \(error.localizedDescription)") }
        }) }()

    /// The tool catalogue the model sees, as plain JSON-schema dictionaries in a stable order.
    private func toolSchemas() -> [[String: Any]] {
        var all = DevTools.tools()
        for t in [Self.readFileTool, Self.writeFileTool, Self.editFileTool] where all[t.name] == nil { all[t.name] = t }
        let order = ["project_help", "run_command", "read_file", "write_file", "edit_file", "build", "find_files", "search",
                     "github_download", "download", "shared_folder", "run_program", "program_command", "stop_program", "github_save"]
        var out: [[String: Any]] = []
        for name in order {
            guard let t = all[name] else { continue }
            var props: [String: Any] = [:]
            var required: [String] = []
            for (n, type, about) in t.inputs {
                props[n] = ["type": type, "description": about]
            }
            // Every tool here reads missing inputs defensively; nothing is strictly required.
            _ = required
            out.append(["name": t.name, "description": t.about,
                        "inputSchema": ["type": "object", "properties": props, "additionalProperties": false]])
        }
        return out
    }

    private func runTool(_ call: ToolCall) -> (String, Bool) {
        var tools = DevTools.tools()
        for t in [Self.readFileTool, Self.writeFileTool, Self.editFileTool] where tools[t.name] == nil { tools[t.name] = t }
        ProjectToolContext.folder = TerminalSession.projects
        guard let t = tools[call.name] else { return ("No tool named \(call.name).", false) }
        var args: [String: Any] = [:]
        if let d = call.input.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { args = o }
        // Project tools run on a background queue (they may build for minutes).
        let sem = DispatchSemaphore(value: 0)
        var res: (Bool, String) = (false, "")
        DispatchQueue.global(qos: .userInitiated).async {
            res = t.call(args)
            sem.signal()
        }
        sem.wait()
        return (res.1, res.0)
    }

    private func run() {
        guard let p = provider else { error = "Add a provider first (gear menu)."; return }
        busy = true
        status = "Thinking…"
        let key = MaltKeychain.load(p.keyID)
        let client = ModelClient(provider: p, key: key, headers: p.headers)
        let schemas = toolSchemas()
        task = Task { [weak self] in
            await self?.loop(client: client, provider: p, schemas: schemas)
        }
    }

    private func loop(client: ModelClient, provider p: StoredProvider, schemas: [[String: Any]]) async {
        defer { busy = false; task = nil }
        var rounds = 0
        while rounds < Self.maxRounds {
            if Task.isCancelled { return }
            rounds += 1
            // ---- Build the request ----
            var assistantText = ""
            var assistantThinking = ""
            var calls: [ToolCall] = []
            do {
                let stream: AsyncThrowingStream<StreamPiece, Error>
                switch p.kind {
                case .openai, .dashscope:
                    var msgs: [[String: Any]] = [["role": "system", "content": Self.system]]
                    for t in turns {
                        switch t.role {
                        case "user": msgs.append(["role": "user", "content": t.text])
                        case "assistant":
                            var m: [String: Any] = ["role": "assistant", "content": t.text]
                            if !t.toolCalls.isEmpty {
                                m["tool_calls"] = t.toolCalls.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.input]] }
                            }
                            if t.text.isEmpty && t.toolCalls.isEmpty { continue }
                            msgs.append(m)
                        case "tool": msgs.append(["role": "tool", "tool_call_id": t.toolCallID, "content": t.text])
                        default: break
                        }
                    }
                    let tools = schemas.map { ["type": "function", "function": ["name": $0["name"]!, "description": $0["description"]!, "parameters": $0["inputSchema"]!]] }
                    stream = client.streamOpenAI(model: p.model, messages: msgs, tools: tools, thinking: true)
                case .anthropic:
                    var msgs: [[String: Any]] = []
                    for t in turns {
                        switch t.role {
                        case "user": msgs.append(["role": "user", "content": [["type": "text", "text": t.text]]])
                        case "assistant":
                            var parts: [[String: Any]] = []
                            if !t.text.isEmpty { parts.append(["type": "text", "text": t.text]) }
                            for c in t.toolCalls {
                                let args = (try? JSONSerialization.jsonObject(with: Data(c.input.utf8))) as? [String: Any] ?? [:]
                                parts.append(["type": "tool_use", "id": c.id, "name": c.name, "input": args])
                            }
                            if parts.isEmpty { continue }
                            msgs.append(["role": "assistant", "content": parts])
                        case "tool":
                            var content: [[String: Any]] = [["type": "tool_result", "tool_use_id": t.toolCallID, "content": t.text]]
                            if let last = msgs.last, (last["role"] as? String) == "user",
                               var parts = last["content"] as? [[String: Any]] {
                                parts += content
                                msgs[msgs.count - 1] = ["role": "user", "content": parts]
                                content = []
                            }
                            if !content.isEmpty { msgs.append(["role": "user", "content": content]) }
                        default: break
                        }
                    }
                    let tools = schemas.map { ["name": $0["name"]!, "description": $0["description"]!, "input_schema": $0["inputSchema"]!] }
                    stream = client.streamAnthropic(model: p.model, messages: msgs, system: Self.system, tools: tools, thinking: false)
                case .gemini:
                    var contents: [[String: Any]] = []
                    for t in turns {
                        switch t.role {
                        case "user": contents.append(["role": "user", "parts": [["text": t.text]]])
                        case "assistant":
                            var parts: [[String: Any]] = []
                            if !t.text.isEmpty { parts.append(["text": t.text]) }
                            for c in t.toolCalls {
                                let args = (try? JSONSerialization.jsonObject(with: Data(c.input.utf8))) as? [String: Any] ?? [:]
                                parts.append(["functionCall": ["name": c.name, "args": args]])
                            }
                            if parts.isEmpty { continue }
                            contents.append(["role": "model", "parts": parts])
                        case "tool":
                            contents.append(["role": "user", "parts": [["functionResponse": ["name": t.toolName, "response": ["result": t.text]]]]])
                        default: break
                        }
                    }
                    let tools = schemas.map { ["name": $0["name"]!, "description": $0["description"]!, "parameters": $0["inputSchema"]!] }
                    stream = client.streamGemini(model: p.model, contents: contents, system: Self.system, tools: tools)
                }
                // ---- Consume the stream, showing text as it arrives ----
                let liveID = UUID()
                items.append(.message(role: "assistant", text: "", thinking: "", id: liveID))
                var live = assistantText
                var lastFlush = Date()
                for try await piece in stream {
                    try Task.checkCancellation()
                    switch piece {
                    case .text(let t):
                        assistantText += t
                        live = assistantText
                        if let i = items.firstIndex(where: { $0.id == liveID }), case .message(let r, _, let k, let id) = items[i] {
                            items[i] = .message(role: r, text: live, thinking: k, id: id)
                        }
                    case .thinking(let t):
                        assistantThinking += t
                    case .tool(let c):
                        calls.append(c)
                    }
                    _ = lastFlush; lastFlush = Date()
                }
                // Finalise the live message (keep thinking with it).
                if let i = items.firstIndex(where: { $0.id == liveID }) {
                    if assistantText.isEmpty && calls.isEmpty { items.remove(at: i) }
                    else { items[i] = .message(role: "assistant", text: assistantText, thinking: assistantThinking, id: liveID) }
                }
            } catch is CancellationError {
                status = "Stopped"
                return
            } catch {
                self.error = error.localizedDescription
                status = ""
                return
            }
            turns.append(ChatTurn(role: "assistant", text: assistantText, toolCalls: calls))
            if calls.isEmpty { status = ""; return }
            // ---- Run the tools one at a time, showing each result ----
            for c in calls {
                if Task.isCancelled { return }
                status = "Running \(c.name)…"
                let id = UUID()
                items.append(.tool(c, id: id))
                let (out, ok) = runTool(c)
                var done = c; done.result = out; done.ok = ok
                if let i = items.firstIndex(where: { $0.id == id }) { items[i] = .tool(done, id: id) }
                turns.append(ChatTurn(role: "tool", text: out, toolCallID: c.id, toolName: c.name))
            }
            status = "Thinking…"
            if calls.count > 0 && rounds == Self.maxRounds { status = "Stopped after \(Self.maxRounds) rounds" }
        }
    }
}

// MARK: - Screens (used by MaltTab.swift)
