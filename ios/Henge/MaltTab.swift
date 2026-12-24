import SwiftUI
import UIKit

/// The Malt tab: the coding agent, with any provider. Layout echoes Foundry's Claude tab: status card,
/// the big action, then the conversation. Settings (providers, keys, models) sit behind the gear.
struct MaltTabView: View {
    @ObservedObject private var agent = MaltAgent.shared
    @ObservedObject private var store = ProviderStore.shared
    @ObservedObject private var jit = JITCoordinator.shared
    @State private var draft = ""
    @State private var showSettings = false
    @State private var jitReady = JITBootstrap.ready
    @State private var showTerminal = false

    private var provider: StoredProvider? { store.active }
    private var ready: Bool { provider != nil && !(provider?.model.isEmpty ?? true) }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Malt").font(.system(size: 28, weight: .bold)).foregroundStyle(Desk.text)
                Text(provider.map { "\($0.name) · \($0.model.isEmpty ? "no model" : $0.model)" } ?? "No provider yet — tap the gear")
                    .font(.system(size: 14)).foregroundStyle(Desk.dim).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 18, weight: .semibold)).foregroundStyle(Desk.accentLight)
                    .frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel("Providers and settings")
        }
        .padding(.top, 8).padding(.bottom, 10)
    }

    private var statusCard: some View {
        VStack(spacing: 0) {
            statusRow("JIT", jitReady ? "On" : "Off", jitReady ? Desk.good : Desk.bad)
            Divider().padding(.leading, 34)
            statusRow("Provider", provider?.name ?? "None", provider == nil ? Desk.warn : Desk.good)
            Divider().padding(.leading, 34)
            statusRow("Model", provider?.model.isEmpty == false ? provider!.model : "—", ready ? Desk.text : Desk.warn)
            Divider().padding(.leading, 34)
            statusRow("Agent", agent.busy ? (agent.status.isEmpty ? "Working" : agent.status) : "Idle",
                      agent.busy ? Desk.accent : Desk.faint)
        }
        .deskCard(radius: 16)
        .padding(.bottom, 12)
    }

    private func statusRow(_ name: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name).font(.system(size: 15)).foregroundStyle(Desk.text)
            Spacer()
            Text(value).font(.system(size: 15)).foregroundStyle(Desk.dim).lineLimit(1)
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    private var transcript: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(agent.items) { item in
                switch item {
                case .message(let role, let text, let thinking, _):
                    MaltBubble(role: role, text: text, thinking: thinking)
                case .tool(let call, _):
                    MaltToolCard(call: call)
                }
            }
            if !agent.error.isEmpty {
                Text(agent.error).font(.system(size: 13)).foregroundStyle(Desk.bad)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Desk.bad.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if !jitReady {
                Text("JIT is off — the build tools will not run until you turn it on (Settings › JIT).")
                    .font(.system(size: 12)).foregroundStyle(Desk.warn).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask Malt to build, fix, port…", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .font(.system(size: 15))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(10)
                    .background(Desk.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(Desk.text)
                if agent.busy {
                    Button { agent.stop() } label: {
                        Image(systemName: "stop.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(Desk.bad, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }.accessibilityLabel("Stop")
                } else {
                    Button { sendDraft() } label: {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(ready ? Desk.accent : Desk.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(!ready || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                }
            }
            HStack {
                Button("New chat") { agent.reset() }.font(.system(size: 13)).foregroundStyle(Desk.dim)
                Spacer()
                Text("\(agent.items.count) item\(agent.items.count == 1 ? "" : "s")").font(.system(size: 12)).foregroundStyle(Desk.faint)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Desk.card)
        .overlay(Rectangle().fill(Desk.hairline).frame(height: 0.5), alignment: .top)
    }

    private func sendDraft() {
        let t = draft
        draft = ""
        agent.send(t)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            header
                            statusCard
                            if agent.items.isEmpty { emptyState }
                            transcript
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12).deskColumn()
                    }
                    .background(Desk.page)
                    .onChange(of: agent.items.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
                composer
            }
            .background(Desk.page)
            .navigationTitle("Malt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showSettings) { MaltSettingsView() }
        .task {
            while !Task.isCancelled { jitReady = JITBootstrap.ready; try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(provider == nil ? "Add a provider to begin" : "Talk to \(provider!.name)", systemImage: "sparkles")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.text)
            Text("Malt talks to the AI you choose (OpenAI, Claude, Gemini, DeepSeek, OpenRouter, local models…) and runs Foundry's build tools for it: build, run_command, read/write files, github_download, download.")
                .font(.system(size: 14)).foregroundStyle(Desk.dim).fixedSize(horizontal: false, vertical: true)
            Button("Open settings") { showSettings = true }
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Desk.accentLight)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).deskCard(radius: 16).padding(.bottom, 12)
    }
}

private struct MaltBubble: View {
    let role: String
    let text: String
    let thinking: String
    @State private var showThinking = false

    var body: some View {
        HStack {
            if role == "user" { Spacer(minLength: 30) }
            VStack(alignment: .leading, spacing: 6) {
                if !thinking.isEmpty {
                    Button { showThinking.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showThinking ? "chevron.down" : "chevron.right").font(.system(size: 10))
                            Text("Thinking").font(.system(size: 12, weight: .semibold))
                        }.foregroundStyle(Desk.faint)
                    }
                    if showThinking {
                        Text(thinking).font(.system(size: 12)).foregroundStyle(Desk.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if text.isEmpty {
                    Text("…").foregroundStyle(Desk.faint)
                } else {
                    Text(text).font(.system(size: 15)).foregroundStyle(role == "user" ? .white : Desk.text)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .background(role == "user" ? Desk.accent : Desk.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Desk.hairline, lineWidth: 0.5))
            if role != "user" { Spacer(minLength: 30) }
        }
    }
}

private struct MaltToolCard: View {
    let call: ToolCall
    @State private var open = false
    private var running: Bool { call.result.isEmpty && call.ok }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: running ? "hourglass" : (call.ok ? "checkmark.circle.fill" : "xmark.octagon.fill"))
                        .font(.system(size: 13)).foregroundStyle(running ? Desk.warn : (call.ok ? Desk.good : Desk.bad))
                    Text(call.name).font(.system(size: 13, weight: .semibold, design: .monospaced)).foregroundStyle(Desk.text)
                    Text(call.input.prefix(80)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Desk.faint).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 10)).foregroundStyle(Desk.dim)
                }
                .contentShape(Rectangle())
            }
            if open {
                Text(call.input).font(.system(size: 11, design: .monospaced)).foregroundStyle(Desk.dim).textSelection(.enabled)
                Rectangle().fill(Desk.hairline).frame(height: 0.5)
                ScrollView(.horizontal) {
                    Text(call.result.isEmpty ? "(running…)" : call.result)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Desk.text).textSelection(.enabled)
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Desk.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Providers, keys, models. Everything lives on the device: keys in the Keychain, the rest in a small JSON file.
struct MaltSettingsView: View {
    @ObservedObject private var store = ProviderStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: StoredProvider?
    @State private var isNew = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.providers) { p in
                        Button { editing = p; isNew = false } label: {
                            HStack(spacing: 12) {
                                Image(systemName: store.activeID == p.id ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(store.activeID == p.id ? Desk.accentLight : Desk.faint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Desk.text)
                                    Text("\(p.kind.title) · \(p.model.isEmpty ? "no model" : p.model)").font(.system(size: 12)).foregroundStyle(Desk.dim).lineLimit(1)
                                }
                                Spacer()
                                Button { store.activeID = p.id; store.save() } label: { Image(systemName: "checkmark") }
                                    .foregroundStyle(Desk.dim)
                                    .opacity(store.activeID == p.id ? 0 : 1)
                            }
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading).deskCard(radius: 14)
                        }
                        .buttonStyle(.plain)
                    }
                    Button { editing = StoredProvider(name: "", kind: .openai, baseURL: "", model: ""); isNew = true } label: {
                        Label("Add provider", systemImage: "plus").font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 50)
                    }
                    .buttonStyle(.borderedProminent).tint(Desk.accent)
                    .padding(.top, 6)
                    Text("Keys are kept in this device's Keychain; the rest in Application Support. Nothing goes to Foundry or Henge.")
                        .font(.system(size: 12)).foregroundStyle(Desk.faint).padding(.top, 8)
                }
                .padding(16).deskColumn()
            }
            .background(Desk.page)
            .navigationTitle("Malt settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(item: $editing) { p in ProviderEditor(provider: p, isNew: isNew) }
    }
}

/// One provider: name, kind, base URL, model (with a fetch list), key, extra headers.
struct ProviderEditor: View {
    @State var provider: StoredProvider
    let isNew: Bool
    @ObservedObject private var store = ProviderStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var key: String = ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var note = ""
    @State private var headersText = ""

    private var needsKey: Bool { provider.kind != .openai || !provider.baseURL.contains("127.0.0.1") }

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    TextField("Name", text: $provider.name)
                    Picker("API", selection: $provider.kind) {
                        ForEach(ProviderProtocol.allCases) { k in Text(k.title).tag(k) }
                    }
                    Text(provider.kind.note).font(.system(size: 12)).foregroundStyle(Desk.dim)
                }
                Section {
                    Menu("Presets…") {
                        ForEach(Provider.catalogue) { p in
                            Button(p.name) {
                                provider.name = p.name; provider.kind = p.kind; provider.baseURL = p.baseURL; provider.model = p.model
                            }
                        }
                    }
                }
                Section("Server") {
                    TextField("Base URL", text: $provider.baseURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("Model", text: $provider.model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Button(loading ? "Fetching…" : "Fetch models") { fetch() }.disabled(loading || provider.baseURL.isEmpty)
                        Spacer()
                        if !models.isEmpty {
                            Menu("\(models.count) models") {
                                ForEach(models, id: \.self) { m in Button(m) { provider.model = m } }
                            }
                        }
                    }
                    if !note.isEmpty { Text(note).font(.system(size: 12)).foregroundStyle(Desk.dim) }
                }
                Section("Key") {
                    SecureField("API key (stored in Keychain)", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Extra headers (name: value, one per line)") {
                    TextEditor(text: $headersText).font(.system(size: 13, design: .monospaced)).frame(minHeight: 60)
                }
                if !isNew {
                    Section {
                        Button("Delete this provider", role: .destructive) { store.remove(provider); dismiss() }
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Desk.page)
            .navigationTitle(isNew ? "New provider" : provider.name.isEmpty ? "Provider" : provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(provider.name.isEmpty || provider.baseURL.isEmpty) }
            }
            .onAppear {
                key = MaltKeychain.load(provider.keyID)
                headersText = provider.headers.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
            }
        }
        .preferredColorScheme(.dark)
    }

    private func parseHeaders() -> [String: String] {
        var out: [String: String] = [:]
        for line in headersText.split(separator: "\n") {
            guard let i = line.firstIndex(of: ":") else { continue }
            let k = line[..<i].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { out[k] = v }
        }
        return out
    }

    private func save() {
        provider.headers = parseHeaders()
        if isNew { store.add(provider); store.update(provider, key: key); store.activeID = provider.id; store.save() }
        else { store.update(provider, key: key) }
        dismiss()
    }

    private func fetch() {
        loading = true; note = ""
        let c = ModelClient(provider: provider, key: key.isEmpty ? MaltKeychain.load(provider.keyID) : key, headers: parseHeaders())
        Task {
            do {
                let list = try await c.models()
                await MainActor.run {
                    models = list
                    note = list.isEmpty ? "The server listed no models; type one." : "\(list.count) models — pick from the menu."
                    if provider.model.isEmpty, let first = list.first { provider.model = first }
                }
            } catch {
                await MainActor.run { note = "Could not list models: \(error.localizedDescription)" }
            }
            await MainActor.run { loading = false }
        }
    }
}
