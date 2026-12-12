// The sweeps the analyser saved on its own drive (Menu › More › Save sweep on the open firmware
// from 0.5.3): a sheet that lists them over USB, keeps one to compare against or exports it, and
// deletes them.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class AnalyserFilesSheet: ObservableObject {
    @Published var showing = false
    @Published private(set) var files: [AnalyserFile] = []
    /// Bytes saved sweeps can still take on the analyser.
    @Published private(set) var free: Int?
    @Published private(set) var busy = false
    @Published private(set) var problem: String?
    @Published var selection: AnalyserFile.ID?
    @Published var confirmDelete = false

    private let m: VNAModel

    init(_ m: VNAModel) { self.m = m }

    var available: Bool { m.connected && !m.demo && m.identity?.kind.hasFiles == true }
    var selected: AnalyserFile? { files.first { $0.id == selection } }

    func open() {
        guard available, !showing else { return }
        files = []
        free = nil
        problem = nil
        selection = nil
        showing = true
        refresh()
    }

    func close() {
        guard !busy else { return }
        showing = false
    }

    func refresh() {
        busy = true
        m.analyserFiles { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case let .success(list):
                self.files = list.files.sorted { ($0.isSweep ? 0 : 1, $0.name) < ($1.isSweep ? 0 : 1, $1.name) }
                self.free = list.free
                self.problem = nil
                if self.selected == nil { self.selection = self.files.first(where: \.isSweep)?.id }
            case let .failure(why):
                self.problem = why.localizedDescription
            }
        }
    }

    /// The file's bytes, then what to do with them.
    private func fetch(_ file: AnalyserFile, then use: @escaping ([UInt8]) -> Void) {
        busy = true
        problem = nil
        m.fetchAnalyserFile(file) { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case let .success(bytes): use(bytes)
            case let .failure(why): self.problem = why.localizedDescription
            }
        }
    }

    /// Kept to compare against, and shown.
    func keep() {
        guard let file = selected else { return }
        fetch(file) { [weak self] bytes in
            guard let self else { return }
            let base = (file.name as NSString).deletingPathExtension.replacingOccurrences(of: "SWEEP", with: "Analyser sweep ")
            switch self.m.keepTouchstone(String(decoding: bytes, as: UTF8.self), base: base) {
            case let .success(name):
                self.m.refreshSavedSweeps()
                if self.m.references.count < VNAModel.maxReferences { self.m.showReference(name, true) }
                self.m.note("Kept “\(name)” to compare against")
            case let .failure(why):
                self.problem = "\(file.name): \(why.localizedDescription)"
            }
        }
    }

    func export() {
        guard let file = selected else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.name.lowercased()
        panel.message = "Save \(file.name) from the analyser"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fetch(file) { [weak self] bytes in
            do {
                try Data(bytes).write(to: url)
                self?.m.note("Saved \(url.lastPathComponent)")
            } catch {
                self?.problem = error.localizedDescription
            }
        }
    }

    func delete() {
        guard let file = selected else { return }
        busy = true
        problem = nil
        m.deleteAnalyserFile(file.name) { [weak self] result in
            guard let self else { return }
            self.busy = false
            if case let .failure(why) = result { self.problem = why.localizedDescription }
            self.selection = nil
            self.refresh()
        }
    }
}

struct AnalyserFilesView: View {
    @ObservedObject var s: AnalyserFilesSheet

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Files on the Analyser").font(.title2.weight(.semibold))
            Text("Sweeps the analyser saved on its own drive (on the analyser: Menu › More › Save sweep). Sweeping stops while you are here.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Table(s.files, selection: $s.selection) {
                TableColumn("Name", value: \.name)
                TableColumn("Size") { Text(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file)) }
                    .width(90)
            }
            .frame(height: 220)
            .overlay {
                if s.files.isEmpty {
                    Text(s.busy ? "Reading the analyser’s drive…" : "No files yet").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Keep to Compare") { s.keep() }
                    .disabled(s.busy || s.selected?.isSweep != true)
                Button("Export…") { s.export() }
                    .disabled(s.busy || s.selected == nil)
                Button("Delete…", role: .destructive) { s.confirmDelete = true }
                    .disabled(s.busy || s.selected == nil)
                Spacer()
                if s.busy { ProgressView().controlSize(.small) }
                if let free = s.free {
                    Text("Room for \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file)) more")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if let problem = s.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button("Refresh") { s.refresh() }.disabled(s.busy)
                Spacer()
                Button("Close") { s.close() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(s.busy)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled()
        .confirmationDialog("Delete “\(s.selected?.name ?? "")” from the analyser?", isPresented: $s.confirmDelete) {
            Button("Delete", role: .destructive) { s.delete() }
        } message: {
            Text("It is gone from the analyser’s drive. A copy kept to compare against stays on this Mac.")
        }
    }
}
