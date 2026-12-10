// Sweeps kept to compare against: Touchstone files in a folder of their own, so anything
// else that reads Touchstone can use them too. Foundation only.

import Foundation

/// What the app knows about a kept sweep without holding its readings.
struct SavedSweepInfo: Equatable, Identifiable {
    var name: String
    var start: Double
    var stop: Double
    var points: Int
    var hasS21: Bool
    var saved: Date

    var id: String { name }
    var summary: String { "\(Fmt.hz(start, maxDecimals: 3)) – \(Fmt.hz(stop, maxDecimals: 3)), \(points) points" }
}

struct SweepFileError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

enum SweepStore {
    static var directory: URL { Prefs.supportDirectory.appendingPathComponent("sweeps", isDirectory: true) }

    /// The file of a kept sweep: .s2p or .s1p, whichever is there.
    private static func url(_ name: String) -> URL? {
        ["s2p", "s1p"].map { directory.appendingPathComponent("\(name).\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let kept = files.filter { $0.lowercased().hasSuffix(".s1p") || $0.lowercased().hasSuffix(".s2p") }
        return Array(Set(kept.map { String($0.dropLast(4)) })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func load(_ name: String) throws -> Sweep {
        guard let url = url(name), let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw SweepFileError("There is no kept sweep named “\(name)”")
        }
        guard var sweep = Touchstone.read(text), sweep.count >= 2,
              zip(sweep.freqs, sweep.freqs.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw SweepFileError("“\(name)” isn't a Touchstone file this app can read")
        }
        if let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date { sweep.taken = date }
        return sweep
    }

    static func info(_ name: String) -> SavedSweepInfo? {
        guard let s = try? load(name) else { return nil }
        return SavedSweepInfo(name: name, start: s.start, stop: s.stop, points: s.count, hasS21: s.hasS21, saved: s.taken)
    }

    /// Keeps a sweep under a name, replacing one of that name.
    static func save(_ sweep: Sweep, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? delete(name)
        let ports = sweep.hasS21 ? 2 : 1
        try Touchstone.text(sweep, ports: ports)
            .write(to: directory.appendingPathComponent("\(name).s\(ports)p"), atomically: true, encoding: .utf8)
    }

    static func delete(_ name: String) throws {
        guard let found = url(name) else { throw SweepFileError("There is no kept sweep named “\(name)”") }
        try FileManager.default.removeItem(at: found)
        // A name is kept once: the other kind of file under it goes too.
        if let other = url(name) { try FileManager.default.removeItem(at: other) }
    }

    /// Why a name can't be used, or nil.
    static func nameProblem(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Give the sweep a name" }
        if n.hasPrefix(".") || n.contains("/") || n.contains(":") { return "A name can't start with a dot or contain a slash or a colon" }
        if n.count > 60 { return "That name is too long" }
        return nil
    }

    /// A name nothing is kept under yet: "sweep 1", "sweep 2", and so on.
    static func freeName(among taken: [String]) -> String {
        (1...).lazy.map { "sweep \($0)" }.first { !taken.contains($0) } ?? "sweep"
    }
}
