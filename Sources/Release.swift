// The latest release on GitHub, as the update check reads it (UpdateCheck.swift). Foundation only.

import Foundation

/// The latest release, as GitHub describes it.
struct Release: Equatable {
    var tag: String
    var title: String
    var page: URL
    /// The app's version: the tag without its "v".
    var appVersion: String
    var firmwareVersion: String?
    var firmwareAsset: URL?
    var firmwareName: String?
    /// The NanoVNA-H's open firmware in the release ("open-h-firmware-0.1.0.bin"), from 0.4.0.
    var hFirmwareVersion: String?
    var hFirmwareAsset: URL?
    var hFirmwareName: String?
    var checksums: URL?

    static let api = URL(string: "https://api.github.com/repos/matsvandamme/vmat-vna/releases/latest")!

    init?(json: [String: Any]) {
        guard let tag = json["tag_name"] as? String, let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.tag = tag
        title = json["name"] as? String ?? tag
        self.page = page
        appVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        for asset in json["assets"] as? [[String: Any]] ?? [] {
            guard let name = asset["name"] as? String, let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)) else { continue }
            // "open-firmware-0.5.6-update.bin"
            if name.hasPrefix("open-firmware-"), name.hasSuffix("-update.bin") {
                firmwareVersion = String(name.dropFirst("open-firmware-".count).dropLast("-update.bin".count))
                firmwareAsset = url
                firmwareName = name
            }
            if name.hasPrefix("open-h-firmware-"), name.hasSuffix(".bin") {
                hFirmwareVersion = String(name.dropFirst("open-h-firmware-".count).dropLast(".bin".count))
                hFirmwareAsset = url
                hFirmwareName = name
            }
            if name == "SHA256SUMS" { checksums = url }
        }
    }

    /// a is newer than b, by their dotted numbers ("0.10.0" > "0.9.2").
    static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
