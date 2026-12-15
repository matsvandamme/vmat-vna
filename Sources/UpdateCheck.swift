// Finding newer releases: the app and the open firmware are published together on GitHub. Once a
// day (when switched on) and from VMAT VNA › Check for Updates…, the latest release is read from
// GitHub's API, its app version compared with this one and its firmware with the analyser's. A newer
// app is downloaded from its page in the browser; a newer firmware (the F V2's, or the H's for an H)
// is downloaded here, checked against the release's SHA256SUMS, and handed to Update Firmware.

import AppKit
import CryptoKit
import SwiftUI

final class UpdateChecker: ObservableObject {
    @Published var showing = false
    @Published private(set) var release: Release?
    @Published private(set) var checking = false
    @Published private(set) var downloading = false
    @Published private(set) var problem: String?
    /// Once a day, at launch.
    @Published var automatic: Bool { didSet { Prefs.store.set(automatic, forKey: "checkUpdates") } }

    private let m: VNAModel

    init(_ m: VNAModel) {
        self.m = m
        automatic = Prefs.store.object(forKey: "checkUpdates") as? Bool ?? true
    }

    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// The analyser is a NanoVNA-H: the release's firmware for it is the H's.
    var forH: Bool { m.identity?.analyser == .h }

    /// The open firmware on the analyser ("0.5.6", or the H's "0.1.0"), or nil for the stock
    /// firmware (hugen79's or DiSlord's on the H) or none.
    var analyserFirmware: String? {
        guard let identity = m.identity, !m.demo else { return nil }
        if forH {
            // "open-h-0.1.0-i5"
            guard identity.kind.hOpenImage != nil, let i = identity.firmware.range(of: "-i", options: .backwards) else { return nil }
            return String(identity.firmware[identity.firmware.index(identity.firmware.startIndex, offsetBy: 7)..<i.lowerBound])
        }
        guard identity.kind.isOpen else { return nil }
        return identity.kind.openVersion.map(String.init).joined(separator: ".")
    }

    /// The release's firmware for the analyser connected (the F V2's when none is).
    var latestFirmware: String? { forH ? release?.hFirmwareVersion : release?.firmwareVersion }

    var appIsNewer: Bool { release.map { Release.newer($0.appVersion, than: appVersion) } ?? false }
    var firmwareIsNewer: Bool {
        guard let new = latestFirmware, let now = analyserFirmware else { return false }
        return Release.newer(new, than: now)
    }

    /// At launch: once a day at most, and only to say something when there is something new that
    /// wasn't already passed over.
    func checkAtLaunch() {
        guard automatic, !Prefs.testCopy else { return }
        let last = Prefs.store.double(forKey: "lastUpdateCheck")
        guard Date().timeIntervalSince1970 - last > 20 * 3600 else { return }
        // After the analyser has had time to connect, so its firmware is known.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.check(manual: false) }
    }

    func check(manual: Bool) {
        guard !checking else { return }
        checking = true
        problem = nil
        if manual { showing = true }
        var request = URLRequest(url: Release.api, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("VMAT-VNA/\(appVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let found = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.flatMap(Release.init(json:))
            DispatchQueue.main.async {
                self.checking = false
                Prefs.store.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
                guard let found else {
                    self.problem = error.map { "Couldn't reach GitHub: \($0.localizedDescription)" }
                        ?? "GitHub didn't answer with a release (status \((response as? HTTPURLResponse)?.statusCode ?? 0))."
                    return
                }
                self.release = found
                if !manual, self.appIsNewer || self.firmwareIsNewer, Prefs.store.string(forKey: "passedOverRelease") != found.tag {
                    self.showing = true
                }
            }
        }.resume()
    }

    /// Not again for this release, unless asked from the menu.
    func passOver() {
        if let tag = release?.tag { Prefs.store.set(tag, forKey: "passedOverRelease") }
        showing = false
    }

    func openReleasePage() {
        if let page = release?.page { NSWorkspace.shared.open(page) }
    }

    /// Downloads the firmware, checks it against the release's SHA256SUMS, and opens Update
    /// Firmware with it.
    func installFirmware() {
        guard let release, !downloading,
              let asset = forH ? release.hFirmwareAsset : release.firmwareAsset,
              let name = forH ? release.hFirmwareName : release.firmwareName else { return }
        downloading = true
        problem = nil
        let folder = Prefs.supportDirectory.appendingPathComponent("firmware", isDirectory: true)
        let target = folder.appendingPathComponent(name)
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: asset)
                if let sums = release.checksums {
                    let (text, _) = try await URLSession.shared.data(from: sums)
                    let line = String(decoding: text, as: UTF8.self).split(separator: "\n").first { $0.hasSuffix(name) }
                    let expected = line?.split(separator: " ").first.map(String.init)
                    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard expected == actual else { throw VNAError.io("The downloaded firmware doesn't match the release's checksum; nothing was installed") }
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: target)
                await MainActor.run {
                    self.downloading = false
                    self.showing = false
                    Shared.updater.open()
                    Shared.updater.take(target)
                }
            } catch {
                await MainActor.run {
                    self.downloading = false
                    self.problem = error.localizedDescription
                }
            }
        }
    }
}

struct UpdateView: View {
    @ObservedObject var u: UpdateChecker
    @ObservedObject var m: VNAModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Updates").font(.title2.weight(.semibold))
            if u.checking {
                HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Asking GitHub for the latest release…").font(.callout) }
            } else if let release = u.release {
                row(title: "VMAT VNA", now: u.appVersion, latest: release.appVersion, newer: u.appIsNewer) {
                    Button("Download Page") { u.openReleasePage() }
                }
                if let fw = u.latestFirmware {
                    if let now = u.analyserFirmware {
                        row(title: "Open firmware on the analyser", now: now, latest: fw, newer: u.firmwareIsNewer) {
                            Button(u.downloading ? "Downloading…" : "Download and Install…") { u.installFirmware() }
                                .disabled(u.downloading || !m.connected)
                        }
                    } else if u.forH {
                        Text("The H runs \(m.identity?.firmware ?? "its own firmware"). The H’s open firmware \(fw) is in the release; Update Firmware installs it through the H’s DFU mode, after a backup.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(m.connected
                             ? "The analyser runs the stock firmware. The open firmware \(fw) is in the release; Update Firmware installs it through the analyser's drive."
                             : "Connect the analyser to compare its firmware with the release's \(fw).")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let problem = u.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Check once a day", isOn: $u.automatic)
            Divider()
            HStack {
                if u.appIsNewer || u.firmwareIsNewer { Button("Not for This Release") { u.passOver() } }
                Spacer()
                Button("Close") { u.showing = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    private func row<B: View>(title: String, now: String, latest: String, newer: Bool, @ViewBuilder button: () -> B) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(newer ? "\(latest) is out; this is \(now)." : "\(now) is the latest.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if newer { button() } else { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        }
    }
}
