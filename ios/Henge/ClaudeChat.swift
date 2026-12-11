import SwiftUI
import Security

/// The user's Anthropic API key, kept in the Keychain on this device only.
enum ClaudeKey {
    private static let service = "com.henge.claude"
    private static let account = "anthropic-api-key"

    static var value: String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func save(_ key: String) {
        remove()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account,
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                   kSecValueData as String: Data(trimmed.utf8)]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func remove() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

/// One conversation with Claude through the Messages API. It lives as long as the Mac session.
@MainActor
final class ClaudeChat: ObservableObject {
    struct Line: Identifiable {
        enum Role { case user, claude, notice }
        let id = UUID()
        let role: Role
        let text: String
        var withScreen = false
    }

    static let model = "claude-opus-5-5"
    private static let system = """
    You are Claude, built into Henge, an iOS app that runs macOS in an emulator on an iPhone or iPad. \
    The user is using a virtual Mac and may attach a screenshot of its screen. Help with whatever they ask, \
    including using macOS and the apps on it. Keep answers short enough to read on a phone, and answer in \
    the language the user writes in.
    """

    @Published private(set) var lines: [Line] = []
    @Published private(set) var busy = false

    /// What is sent to the API: every turn as it was, the assistant's content returned unchanged.
    private var history: [[String: Any]] = []

    func clear() {
        lines = []
        history = []
    }

    /// Sends what the user typed, with a picture of the Mac's screen when asked.
    func send(_ text: String, screen: Data?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        guard let key = ClaudeKey.value else {
            lines.append(Line(role: .notice, text: "Add your Anthropic API key in Settings › Claude first."))
            return
        }
        var content: [[String: Any]] = []
        if let screen {
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg", "data": screen.base64EncodedString()]])
        }
        content.append(["type": "text", "text": text])
        history.append(["role": "user", "content": content])
        lines.append(Line(role: .user, text: text, withScreen: screen != nil))
        busy = true
        let body: [String: Any] = ["model": Self.model,
                                   "max_tokens": 16000,
                                   "system": Self.system,
                                   "fallbacks": "default",
                                   "messages": history]
        Task {
            defer { busy = false }
            do {
                let (reply, assistant) = try await Self.request(body: body, key: key)
                history.append(["role": "assistant", "content": assistant])
                lines.append(Line(role: .claude, text: reply))
            } catch {
                // Take the unanswered turn back out so the next one starts cleanly.
                if history.last?["role"] as? String == "user" { history.removeLast() }
                lines.append(Line(role: .notice, text: error.localizedDescription))
            }
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func request(body: [String: Any], key: String) async throws -> (String, [Any]) {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            switch status {
            case 401: throw Failure("The API key was refused. Check it in Settings › Claude.")
            case 429: throw Failure("Too many requests right now. Wait a moment and try again.")
            case 529: throw Failure("Claude is busy right now. Try again shortly.")
            default: throw Failure("Claude couldn't answer: \(message)")
            }
        }
        let content = json["content"] as? [Any] ?? []
        if json["stop_reason"] as? String == "refusal" {
            throw Failure("Claude declined to answer this one.")
        }
        let text = content.compactMap { block -> String? in
            guard let block = block as? [String: Any], block["type"] as? String == "text" else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n\n")
        var reply = text.isEmpty ? "(no answer)" : text
        if json["stop_reason"] as? String == "max_tokens" { reply += "\n\n(The answer was cut off.)" }
        return (reply, content)
    }
}

/// The panel opened from a running Mac's controls. The Mac keeps running behind it.
struct ClaudeChatView: View {
    @ObservedObject var chat: ClaudeChat
    /// A JPEG of the Mac's screen as it is now, or nil when there is none to read.
    let captureScreen: () async -> Data?
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @AppStorage("henge.claude.attachScreen") private var attachScreen = true
    @State private var hasKey = ClaudeKey.value != nil
    @State private var keyDraft = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if hasKey { conversation } else { keyForm }
            }
            .background(Desk.page)
            .navigationTitle("Claude")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if hasKey && !chat.lines.isEmpty {
                        Button("New Chat") { chat.clear() }.disabled(chat.busy)
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if chat.lines.isEmpty {
                            Text("Ask Claude anything. With “Include screen” on, Claude also sees what's on the Mac right now.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.top, 8)
                        }
                        ForEach(chat.lines) { line in bubble(line).id(line.id) }
                        if chat.busy {
                            ProgressView().padding(.vertical, 6).id("busy")
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .onChange(of: chat.lines.count) { _ in
                    withAnimation { proxy.scrollTo(chat.lines.last?.id, anchor: .bottom) }
                }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                Toggle(isOn: $attachScreen) { Image(systemName: "macwindow") }
                    .toggleStyle(.button)
                    .accessibilityLabel("Include screen")
                TextField("Message Claude", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .disabled(chat.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
            }
            .padding(10)
        }
    }

    private var keyForm: some View {
        Form {
            Section {
                SecureField("sk-ant-…", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save Key") {
                    ClaudeKey.save(keyDraft)
                    keyDraft = ""
                    hasKey = ClaudeKey.value != nil
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                Text("Anthropic API key")
            } footer: {
                Text("Create a key at console.anthropic.com › API Keys. It is kept in this device's Keychain and sent only to api.anthropic.com. Usage is billed to your Anthropic account.")
            }
            .listRowBackground(Desk.card)
        }
        .scrollContentBackground(.hidden)
    }

    private func bubble(_ line: ClaudeChat.Line) -> some View {
        HStack {
            if line.role == .user { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                if line.withScreen {
                    Label("Screen included", systemImage: "macwindow").font(.caption2).foregroundStyle(.secondary)
                }
                Text(line.role == .claude ? (try? AttributedString(markdown: line.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line.text)
                                          : AttributedString(line.text))
                    .textSelection(.enabled)
                    .foregroundStyle(line.role == .notice ? Desk.bad : Desk.text)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(line.role == .user ? Desk.raised : Desk.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if line.role != .user { Spacer(minLength: 40) }
        }
    }

    private func send() {
        let text = draft
        guard !chat.busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        Task {
            let screen = attachScreen ? await captureScreen() : nil
            chat.send(text, screen: screen)
        }
    }
}

/// Settings › Claude: the API key.
struct ClaudeSettingsSection: View {
    @State private var hasKey = ClaudeKey.value != nil
    @State private var keyDraft = ""

    var body: some View {
        Section {
            if hasKey {
                LabeledContent("API key", value: "Saved")
                Button("Remove Key", role: .destructive) {
                    ClaudeKey.remove()
                    hasKey = false
                }
            } else {
                SecureField("Anthropic API key (sk-ant-…)", text: $keyDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save Key") {
                    ClaudeKey.save(keyDraft)
                    keyDraft = ""
                    hasKey = ClaudeKey.value != nil
                }
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("The ✦ button on a running Mac's controls opens a chat with Claude (\(ClaudeChat.model)). Create a key at console.anthropic.com › API Keys. It stays in this device's Keychain and is sent only to api.anthropic.com.")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("Claude")
        }
    }
}
