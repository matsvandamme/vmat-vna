// Installing a firmware on the analyser: a sheet that takes an update.bin and puts it where the
// bootloader installs it from. Over USB where the firmware can (the open firmware from 0.5.1:
// `update`, then `restart`); otherwise through the analyser's drive in update mode, which the app
// finds, copies the file to, checks and ejects. Either way the bootloader installs it at the next
// start, and the app shows the firmware the analyser comes back with.
//
// The NanoVNA-H has no bootloader or drive of its own: its route goes through the chip's DFU loader
// (HFirmware.swift). The app puts the H there (`reset dfu`), or finds it there already (the H's
// menu, the jog switch held at power-on, or four failed starts), reads its whole flash back as a
// backup, and writes the file with dfu-util. From this sheet only, never from the API or MCP.

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

final class FirmwareUpdater: ObservableObject {
    enum Phase: Equatable {
        case choosing
        /// Going over USB.
        case sending
        /// Written over USB; the analyser restarts and installs it.
        case restarting
        /// Copied to the drive in update mode; installs when the analyser is switched off and on.
        case copied
        /// Back, with this firmware.
        case installed(String)
    }

    @Published var showing = false
    @Published private(set) var phase = Phase.choosing
    @Published private(set) var progress = 0.0
    @Published private(set) var file: URL?
    @Published private(set) var fileVersion: String?
    @Published private(set) var problem: String?
    /// The analyser's drive in update mode, where it is mounted; nil when there is none.
    @Published private(set) var drive: String?
    /// The firmware the analyser had when the sheet opened.
    @Published private(set) var before: String?
    /// What the drive route is doing: copying, then ejecting (which macOS can hold up a while).
    @Published private(set) var driveStep = ""
    /// For the NanoVNA-H, through its DFU loader: the H connected, or (with none connected) the
    /// analyser connected last, or as chosen in the sheet.
    @Published var forH = false {
        didSet { if forH != oldValue { recheck() } }
    }
    /// The H in DFU mode, as dfu-util lists it.
    @Published private(set) var dfu = DFU.Found.none
    /// Where the H's flash was backed up before this install.
    @Published private(set) var backup: URL?

    private var data: [UInt8] = []
    private let m: VNAModel
    private var watch: AnyCancellable?
    private var timer: Timer?
    private var lookingForDrive = false
    private var lookingForDFU = false

    init(_ m: VNAModel) { self.m = m }

    var fileOK: Bool { file != nil && problem == nil && !data.isEmpty }
    /// Whether the H can be written now: connected (it goes into DFU first) or in DFU already.
    var hReady: Bool {
        if case .h = dfu { return true }
        return m.connected && !m.demo && m.identity?.analyser == .h
    }
    /// Over USB, without the button: the analyser is connected with a firmware that can.
    var overUSB: Bool { m.connected && !m.demo && m.identity?.kind.canUpdateOverUSB == true }
    var busy: Bool { phase == .sending }

    func open() {
        guard !showing, !m.demo else { return }
        phase = .choosing
        progress = 0
        problem = nil
        before = m.identity?.firmware
        drive = nil
        dfu = .none
        backup = nil
        forH = m.connected ? m.identity?.analyser == .h : SweepPlan.analyser == .h
        recheck()
        showing = true
        // The drive (the F V2) or the DFU loader (the H) comes and goes: look for it.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.forH { self.findDFU() } else { self.findDrive() }
        }
        if forH { findDFU() } else { findDrive() }
        // The analyser coming back after the install: its firmware is the answer.
        watch = m.$identity.receive(on: DispatchQueue.main).sink { [weak self] identity in
            guard let self, let identity else { return }
            if self.phase == .restarting || self.phase == .copied { self.phase = .installed(identity.firmware) }
            if self.before == nil, self.phase == .choosing { self.before = identity.firmware }
        }
    }

    func close() {
        guard !busy else { return }
        timer?.invalidate()
        timer = nil
        watch = nil
        showing = false
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Firmware (update.bin)"
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        if let dir = UserDefaults.standard.string(forKey: "firmwareFolder") { panel.directoryURL = URL(fileURLWithPath: dir) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "firmwareFolder")
        take(url)
    }

    /// The file to install: read and checked at once.
    func take(_ url: URL) {
        file = url
        phase = .choosing
        guard let bytes = try? Data(contentsOf: url) else {
            data = []
            fileVersion = nil
            problem = "Can't read \(url.lastPathComponent)"
            return
        }
        data = [UInt8](bytes)
        recheck()
    }

    /// The file checked for the analyser it is for.
    private func recheck() {
        guard file != nil, !data.isEmpty else { return }
        if forH {
            fileVersion = HFirmwareFile.version(in: data) ?? (HFirmwareFile.isBackup(data) ? "A whole-flash backup: the firmware it holds, and its slots" : nil)
            problem = HFirmwareFile.problem(data)
        } else {
            fileVersion = FirmwareFile.version(in: data)
            problem = FirmwareFile.problem(data)
        }
    }

    // MARK: Over USB

    func sendOverUSB() {
        guard fileOK, overUSB, !busy else { return }
        phase = .sending
        progress = 0
        problem = nil
        m.updateFirmware(data, progress: { [weak self] p in self?.progress = p }) { [weak self] why in
            guard let self else { return }
            if let why {
                self.problem = why
                self.phase = .choosing
            } else {
                self.phase = .restarting
            }
        }
    }

    // MARK: The NanoVNA-H, through its DFU loader

    private func findDFU() {
        guard !lookingForDFU, !busy, DFU.tool != nil else { return }
        lookingForDFU = true
        DispatchQueue.global().async {
            let found = DFU.look()
            DispatchQueue.main.async {
                self.lookingForDFU = false
                if found != self.dfu { self.dfu = found }
            }
        }
    }

    /// Where backups of the H's flash are kept.
    static var backupFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VMAT VNA/NanoVNA-H backups", isDirectory: true)
    }

    /// Into DFU if it isn't, the whole flash backed up, then the file written.
    func installOnH() {
        guard fileOK, forH, hReady, !busy else { return }
        guard DFU.tool != nil else { problem = DFU.missing; return }
        phase = .sending
        problem = nil
        backup = nil
        let data = self.data
        let firmware = before ?? "unknown"
        let work = { (path: String) in
            DispatchQueue.main.async { self.driveStep = "Backing up the H’s whole flash (read twice and compared)…" }
            DispatchQueue.global().async {
                var why: String?
                do {
                    let format = DateFormatter()
                    format.dateFormat = "yyyy-MM-dd-HHmmss"
                    let stamp = format.string(from: Date())
                    let name = "H-\(stamp)-\(firmware.filter { $0.isLetter || $0.isNumber || "-.".contains($0) }).bin"
                    let saved = try DFU.backup(path: path, into: Self.backupFolder, named: name)
                    DispatchQueue.main.async {
                        self.backup = saved
                        self.driveStep = "Writing the firmware. Don’t switch the H off."
                    }
                    try DFU.install(data, path: path)
                } catch {
                    why = error.localizedDescription
                }
                DispatchQueue.main.async {
                    self.problem = why
                    self.phase = why == nil ? .restarting : .choosing
                }
            }
        }
        if case let .h(path) = dfu { return work(path) }
        driveStep = "Putting the H in DFU mode…"
        m.enterDFU { [weak self] why in
            guard let self else { return }
            if let why {
                self.problem = why
                self.phase = .choosing
                return
            }
            // ST's loader answers within a second or two; give it 15.
            DispatchQueue.global().async {
                var found = DFU.Found.none
                for _ in 0..<15 {
                    Thread.sleep(forTimeInterval: 1)
                    found = DFU.look()
                    if found != .none { break }
                }
                DispatchQueue.main.async {
                    self.dfu = found
                    switch found {
                    case let .h(path): work(path)
                    case let .refused(why):
                        self.problem = why
                        self.phase = .choosing
                    case .none:
                        self.problem = "The H didn’t show up in DFU mode. Choose CONFIG › DFU on its menu (or hold the jog switch in while switching it on), then Install again."
                        self.phase = .choosing
                    }
                }
            }
        }
    }

    // MARK: Through the drive

    /// The analyser's drive in update mode: a USB volume named NO NAME, FAT, of exactly 32 767
    /// blocks of 512 bytes (what its bootloader says it has). A USB stick of that name doesn't pass.
    static let driveBytes = 32_767 * 512

    private func findDrive() {
        // Not while the file is copied and the drive ejected: a `diskutil info` then holds the eject up.
        guard !lookingForDrive, !busy else { return }
        lookingForDrive = true
        DispatchQueue.global().async {
            let found = Self.analyserDrive()
            DispatchQueue.main.async {
                self.lookingForDrive = false
                if found != self.drive { self.drive = found }
            }
        }
    }

    static func analyserDrive() -> String? {
        // By what it is, not by its name: the name is in the drive's root directory, and a damaged
        // first root block (a power loss while macOS wrote to it) leaves it blank.
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        for url in volumes where url.path.hasPrefix("/Volumes/") {
            guard let info = run("/usr/sbin/diskutil", ["info", "-plist", url.path]),
                  let plist = try? PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
            else { continue }
            // "Size" is the whole drive's (16 776 704 bytes on the analyser); "TotalSize" only its
            // filesystem's (16 691 200).
            if plist["Size"] as? Int == driveBytes, plist["FilesystemType"] as? String == "msdos",
               plist["BusProtocol"] as? String == "USB", let mount = plist["MountPoint"] as? String {
                return mount
            }
        }
        return nil
    }

    /// Copies the file to the drive as update.bin, reads it back, and ejects the drive.
    func copyToDrive() {
        guard fileOK, let mount = drive, !busy else { return }
        phase = .sending
        progress = 0
        problem = nil
        driveStep = "Copying to the analyser’s drive…"
        let data = Data(self.data)
        DispatchQueue.global().async {
            var why: String?
            let target = URL(fileURLWithPath: mount).appendingPathComponent("update.bin")
            do {
                FileManager.default.createFile(atPath: target.path, contents: nil)
                let handle = try FileHandle(forWritingTo: target)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: data)
                // On the drive itself, not only in the Mac's cache or the drive's.
                _ = fcntl(handle.fileDescriptor, F_FULLFSYNC)
                try handle.close()
                guard Self.readUncached(target) == data else { throw VNAError.io("update.bin didn't read back from the drive as written") }
            } catch {
                why = error.localizedDescription
            }
            if why == nil {
                DispatchQueue.main.async {
                    self.driveStep = "Ejecting the drive. Don’t switch the analyser off yet: macOS can take a minute to finish with it."
                }
                // One eject, waited out: macOS holds it while it is still busy with the drive (indexing
                // it, most likely), and an analyser switched off meanwhile can lose its directory.
                let ejected = Self.run("/usr/sbin/diskutil", ["eject", mount], seconds: 180) != nil || !FileManager.default.fileExists(atPath: mount)
                if !ejected {
                    why = "Copied and checked, but macOS hasn’t let go of the drive. Eject it in the Finder and wait until it has gone from the sidebar; only then switch the analyser off and on."
                }
            }
            DispatchQueue.main.async {
                self.problem = why
                if why == nil {
                    self.phase = .copied
                    self.drive = nil
                } else {
                    self.phase = .choosing
                }
            }
        }
    }

    /// A file's bytes read past the Mac's cache, from the drive itself; nil when it can't be read.
    private static func readUncached(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        return try? handle.readToEnd()
    }

    /// A command's output, or nil when it fails or takes longer than `seconds` (it is stopped then).
    private static func run(_ tool: String, _ args: [String], seconds: Double = 10) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in finished.signal() }
        guard (try? p.run()) != nil else { return nil }
        var data = Data()
        let reading = DispatchQueue.global()
        let read = DispatchSemaphore(value: 0)
        reading.async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        if finished.wait(timeout: .now() + seconds) == .timedOut {
            p.terminate()
            return nil
        }
        read.wait()
        return p.terminationStatus == 0 ? data : nil
    }
}

struct FirmwareUpdateView: View {
    @ObservedObject var u: FirmwareUpdater
    @ObservedObject var m: VNAModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Update the Analyser’s Firmware").font(.title2.weight(.semibold))
            switch u.phase {
            case .choosing: choosing
            case .sending: sending
            case .restarting:
                waiting(u.forH ? "Written. The H is starting the new firmware; the app connects to it again by itself."
                        : "Written. The analyser is restarting: its bootloader installs the new firmware, then it starts again (about 10 seconds).")
            case .copied: waiting("Copied to the analyser’s drive, checked, and the drive is ejected: now it is safe. Switch the analyser off, then on again without holding a button: its bootloader installs the new firmware, then it starts.")
            case let .installed(now): installed(now)
            }
            if let problem = u.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                if u.phase == .choosing {
                    Button("Cancel") { u.close() }.keyboardShortcut(.cancelAction)
                    if u.forH {
                        Button("Back Up and Install") { u.installOnH() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!u.fileOK || !u.hReady || DFU.tool == nil)
                    } else if u.overUSB {
                        Button("Install over USB") { u.sendOverUSB() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!u.fileOK)
                    } else {
                        Button("Copy to the Drive") { u.copyToDrive() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!u.fileOK || u.drive == nil)
                    }
                } else {
                    Button(u.busy ? "Working…" : "Close") { u.close() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(u.busy)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .interactiveDismissDisabled()
    }

    private var choosing: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                if !m.connected {
                    GridRow {
                        Text("Analyser")
                        Picker("Analyser", selection: $u.forH) {
                            Text(AnalyserModel.f2.title).tag(false)
                            Text(AnalyserModel.h.title).tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                GridRow {
                    Text("Now")
                    Text(m.connected ? (m.identity?.firmware ?? "") : u.before.map { "\($0) (not connected)" } ?? "Not connected")
                        .foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Install")
                    HStack(spacing: 10) {
                        Text(u.file.map { "\($0.lastPathComponent), \($0.fileSizeText)" } ?? "No file chosen")
                            .foregroundStyle(u.file == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") { u.chooseFile() }
                    }
                }
                if u.file != nil, u.problem == nil {
                    GridRow {
                        Text("Version")
                        Text(u.fileVersion ?? (u.forH ? "No version found in it" : "Not the open firmware (no version found in it)"))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if u.forH {
                hSteps
            } else if u.overUSB {
                Text("The file goes to the analyser over USB and the analyser restarts to install it: no button to hold. Its screen shows the progress; don’t switch it off until it has started again. Sweeping stops meanwhile.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                driveSteps
            }
        }
    }

    private var driveSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(m.connected
                 ? "This firmware (\(m.identity?.firmware ?? "")) can’t take an update over USB. Install it through the analyser’s drive:"
                 : "Install it through the analyser’s drive:")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Switch the analyser off.")
                Text("2. Hold the middle button and switch it on, until it shows “Bootloader V2.0”.")
                Text("3. Its drive (“NO NAME”) appears on this Mac; then Copy to the Drive, and leave the analyser on until this says the drive is ejected.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            Label(u.drive == nil ? "Waiting for the analyser’s drive…" : "The analyser’s drive is there",
                  systemImage: u.drive == nil ? "hourglass" : "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(u.drive == nil ? Color.secondary : Color.green)
        }
    }

    private var hSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The app puts the H in DFU mode, reads its whole flash back twice and keeps it as a backup, then writes the file with dfu-util. The calibration slots stay as they are; a calibration not saved in a slot is lost. Only the H’s open firmware or a whole-flash backup is written: either keeps a way back to DFU, which on this H otherwise means opening its case.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if DFU.tool == nil {
                Label(DFU.missing, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else {
                switch u.dfu {
                case .h:
                    Label("The H is in DFU mode", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                case let .refused(why):
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                case .none:
                    if m.connected, m.identity?.analyser == .h {
                        Label("The H is connected: it goes into DFU mode when you install", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        Label("Waiting for the H: connect it, or put it in DFU mode (CONFIG › DFU on its menu, or the jog switch held in while switching it on)",
                              systemImage: "hourglass")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var sending: some View {
        VStack(alignment: .leading, spacing: 10) {
            if m.updatingFirmware, !u.forH {
                Text("Sending the firmware to the analyser. Don’t switch it off.").font(.callout)
                ProgressView(value: u.progress)
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(u.driveStep).font(.callout)
                }
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func installed(_ now: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The analyser is back with \(now)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            if let backup = u.backup {
                HStack(spacing: 10) {
                    Text("The old flash is kept in \(backup.lastPathComponent)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
            }
            if let before = u.before {
                Text(before == now ? "The same version as before (\(before)): the file was installed again." : "Before: \(before)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension URL {
    var fileSizeText: String {
        let bytes = (try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
