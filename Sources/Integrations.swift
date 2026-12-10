// Connecting the MCP server to AI assistants, and the Integrations pane of Settings.

import AppKit
import SwiftUI

// MARK: - MCP setup

/// Registers the bundled MCP server with an AI assistant: through its own command-line tool
/// where it has one, otherwise by adding an entry to its configuration file (backed up first).
enum MCPSetup {
    static let name = "vmat-vna"

    /// The server ships inside the app, so the path stays valid across updates.
    static var script: String {
        Bundle.main.resourceURL?.appendingPathComponent("vna_mcp.py").path ?? "vna_mcp.py"
    }

    /// Assistants started from the Dock don't get your shell's PATH, so use a full path.
    static var python: String {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "python3"
    }

    enum Target: String, CaseIterable, Identifiable {
        case claudeCode = "Claude Code"
        case codex = "Codex"
        case claudeDesktop = "Claude Desktop"
        case cursor = "Cursor"
        case vscode = "VS Code"

        var id: String { rawValue }

        /// What to paste into Terminal, or the entry to add to the configuration file.
        var manual: String {
            let py = MCPSetup.python, sc = MCPSetup.script
            switch self {
            case .claudeCode: return "claude mcp add --scope user \(MCPSetup.name) -- \(py) '\(sc)'"
            case .codex: return "codex mcp add \(MCPSetup.name) -- \(py) '\(sc)'"
            case .claudeDesktop, .cursor:
                return "\"mcpServers\": {\n  \"\(MCPSetup.name)\": { \"command\": \"\(py)\", \"args\": [\"\(sc)\"] }\n}"
            case .vscode:
                return "\"servers\": {\n  \"\(MCPSetup.name)\": { \"type\": \"stdio\", \"command\": \"\(py)\", \"args\": [\"\(sc)\"] }\n}"
            }
        }

        var manualHint: String {
            switch self {
            case .claudeCode, .codex: return "Terminal command"
            case .claudeDesktop: return "Add to ~/Library/Application Support/Claude/claude_desktop_config.json"
            case .cursor: return "Add to ~/.cursor/mcp.json"
            case .vscode: return "Add to ~/Library/Application Support/Code/User/mcp.json"
            }
        }

        var configFile: URL? {
            // VMATVNA_CONFIG_HOME: write the configuration files somewhere else (testing).
            let home = ProcessInfo.processInfo.environment["VMATVNA_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser
            switch self {
            case .claudeDesktop: return home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
            case .cursor: return home.appendingPathComponent(".cursor/mcp.json")
            case .vscode: return home.appendingPathComponent("Library/Application Support/Code/User/mcp.json")
            case .codex: return home.appendingPathComponent(".codex/config.toml")
            case .claudeCode: return nil
            }
        }

        /// Whether the assistant's configuration already has the server.
        var isAdded: Bool {
            guard let file = configFile, let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return self == .codex ? text.contains("[mcp_servers.\(MCPSetup.name)]") : text.contains("\"\(MCPSetup.name)\"")
        }
    }

    /// Adds the server; returns a message for the user. Runs off the main thread.
    static func add(_ t: Target) throws -> String {
        switch t {
        case .claudeCode:
            guard let claude = findTool("claude", extra: ["~/.local/bin/claude", "~/.claude/local/claude"]) else {
                throw VNAError.io("The claude command wasn't found. Copy the command and run it in Terminal.")
            }
            let out = try run(claude, ["mcp", "add", "--scope", "user", name, "--", python, script])
            if out.status != 0 {
                if out.text.contains("already exists") { return "Already added to Claude Code." }
                throw VNAError.io(out.text.isEmpty ? "claude exited with status \(out.status)" : out.text)
            }
            return "Added to Claude Code (user scope). Start a new Claude Code session to use it."
        case .codex:
            // ~/.codex/config.toml: append a section unless one exists.
            let file = t.configFile!
            var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if text.contains("[mcp_servers.\(name)]") { return "Already added to Codex." }
            try backup(file)
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += "\n[mcp_servers.\(name)]\ncommand = \(tomlString(python))\nargs = [\(tomlString(script))]\n"
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return "Added to \(file.path). Restart Codex to use it."
        case .claudeDesktop, .cursor, .vscode:
            let file = t.configFile!
            let key = t == .vscode ? "servers" : "mcpServers"
            var root: [String: Any] = [:]
            if let data = try? Data(contentsOf: file), !data.isEmpty {
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw VNAError.io("\(file.lastPathComponent) isn't a JSON object; add the entry by hand.")
                }
                root = obj
            }
            var servers = root[key] as? [String: Any] ?? [:]
            if servers[name] != nil { return "Already added to \(t.rawValue)." }
            var entry: [String: Any] = ["command": python, "args": [script]]
            if t == .vscode { entry["type"] = "stdio" }
            servers[name] = entry
            root[key] = servers
            try backup(file)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
            return "Added to \(file.path). Restart \(t.rawValue) to use it."
        }
    }

    private static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Keeps a copy of a configuration file before it's changed: name.json.vmat-vna-backup.
    private static func backup(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let copy = file.appendingPathExtension("vmat-vna-backup")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
    }

    private static func findTool(_ name: String, extra: [String]) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = extra.map { $0.replacingOccurrences(of: "~", with: home) } +
            ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func run(_ tool: String, _ args: [String]) throws -> (status: Int32, text: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (p.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

final class MCPSetupState: ObservableObject {
    @Published var busy: MCPSetup.Target?
    @Published var results: [MCPSetup.Target: (ok: Bool, text: String)] = [:]
    @Published var showing: MCPSetup.Target?
}

/// "AI assistants" in Settings › Integrations.
struct MCPSetupView: View {
    @StateObject private var state = MCPSetupState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption("Let an AI assistant run sweeps and read them through the MCP server included in the app. With this app open it works through the app, and you see what it does; with the app closed it talks to the analyser itself.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach(MCPSetup.Target.allCases) { t in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(t.rawValue).frame(width: 110, alignment: .leading)
                        if t.isAdded || state.results[t]?.ok == true {
                            Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                        }
                        Spacer()
                        if state.busy == t { ProgressView().controlSize(.small) }
                        Button(state.showing == t ? "Hide Setup" : "Show Setup") {
                            state.showing = state.showing == t ? nil : t
                        }
                        Button("Add") { add(t) }
                            .disabled(state.busy != nil)
                            .help("Adds the VMAT VNA server to \(t.rawValue)'s configuration")
                    }
                    if let r = state.results[t] {
                        Text(r.text).font(.caption).foregroundStyle(r.ok ? Color.secondary : Color.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if state.showing == t {
                        Caption(t.manualHint)
                        HStack(alignment: .top) {
                            Text(t.manual)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(t.manual, forType: .string)
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    }
                }
            }
        }
    }

    private func add(_ t: MCPSetup.Target) {
        state.busy = t
        DispatchQueue.global().async {
            let r: (Bool, String)
            do { r = (true, try MCPSetup.add(t)) } catch { r = (false, error.localizedDescription) }
            DispatchQueue.main.async {
                state.busy = nil
                state.results[t] = r
            }
        }
    }
}

// MARK: - Settings pane

/// Settings › Integrations: AI assistants, and the local API.
struct IntegrationsPane: View {
    @ObservedObject var m: VNAModel

    var body: some View {
        Form {
            Section {
                MCPSetupView()
            } header: {
                Text("AI assistants (MCP)")
            } footer: {
                Text("Restart the assistant after adding it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Address") {
                    Text(m.apiStatus).font(.callout.monospaced()).textSelection(.enabled)
                }
                Text(APIServer.endpoints.map { "\($0.method.padding(toLength: 4, withPad: " ", startingAt: 0)) \($0.path)" }.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            } header: {
                Text("Local API")
            } footer: {
                Text("Only reachable from this Mac. POSTs need Content-Type: application/json; browser requests are refused. The README says what each endpoint takes. The command-line tool vna.py uses this API while the app is running.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
