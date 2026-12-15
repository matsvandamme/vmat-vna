// A firmware for the NanoVNA-H, and the chip's DFU loader that installs it (docs/h-firmware.md,
// section 8). The H has no bootloader of its own: ST's loader in ROM (USB 0483:df11) writes the
// flash from 0x08000000, driven here through dfu-util, as `firmware/tools/h_bench.py` does it.
// The way into the loader is the firmware's, since this H's BOOT0 jumper is inside the case: so
// only an image that keeps those ways (the H's open firmware) or a whole-flash backup (the
// firmware that was on it, with its own ways) is written. Foundation only.

import Foundation

enum HFirmwareFile {
    /// The whole flash of the H's STM32F072: what a backup holds.
    static let flashSize = 131_072
    /// An image stays under this (ld/nanovna-h.ld); the top 32 KB are for calibration slots.
    static let imageMax = 98_304

    /// A whole-flash backup, put back as it is, slots and all.
    static func isBackup(_ data: [UInt8]) -> Bool { data.count == flashSize }

    /// Why this file isn't one to write to the H; nil when it is.
    static func problem(_ data: [UInt8]) -> String? {
        guard isBackup(data) || (1024..<imageMax).contains(data.count) else {
            return "\(data.count) bytes: the H’s open firmware is 1 KB to 96 KB, a whole-flash backup exactly 128 KB"
        }
        func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(data[at + $1]) << (8 * $1) } }
        let sp = word(0), pc = word(4)
        if !(0x2000_0000...0x2000_4000).contains(sp) { return "Not a firmware for the NanoVNA-H: its stack isn't in the H's 16 KB of RAM" }
        let end = isBackup(data) ? 0x0801_8000 : 0x0800_0000 + UInt32(data.count)
        if pc & 1 == 0 || pc < 0x0800_0000 || pc >= end {
            return "Not a firmware for the NanoVNA-H: its start isn't inside it"
        }
        if !isBackup(data), version(in: data) == nil {
            // hugen79's and DiSlord's releases among them: fine firmwares, but nothing here can
            // tell that one keeps a way back to DFU, and without one the H's case has to be opened.
            return "Not the H’s open firmware: the app installs only that, or a whole-flash backup, so the H can always get back to DFU without opening its case"
        }
        return nil
    }

    /// The H's open firmware's version inside the file ("open-h-0.1.0-i5"), or nil.
    static func version(in data: [UInt8]) -> String? {
        let head = Array("open-h-".utf8)
        var i = 0
        while i + head.count < data.count {
            if data[i] == head[0], Array(data[i..<(i + head.count)]) == head {
                var j = i + head.count
                while j < data.count, j - i < 24, data[j] >= 0x2D, data[j] <= 0x7A, data[j] != 0x2F { j += 1 }
                let text = String(decoding: data[i..<j], as: UTF8.self)
                if FirmwareKind(version: text).hOpenImage != nil { return text }
            }
            i += 1
        }
        return nil
    }
}

enum DFU {
    /// Where Homebrew puts dfu-util (Apple silicon, then Intel); nil when it isn't installed.
    static var tool: String? {
        ["/opt/homebrew/bin/dfu-util", "/usr/local/bin/dfu-util"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// What `dfu-util -l` says is waiting in DFU mode: nil when nothing is, the USB path of the
    /// one NanoVNA-H when exactly that is, or why nothing may be written.
    enum Found: Equatable {
        case none
        case h(path: String)
        case refused(String)
    }

    /// From `dfu-util -l`. The H's loader lists its flash as alt 0, "@Internal Flash
    /// /0x08000000/064*0002Kg" (64 pages of 2 KB: an STM32F072, not the H4's chip), and its option
    /// bytes as alt 1, which nothing here touches. Other boards in DFU mode on the same Mac (a
    /// Flipper Zero answers 0483:df11 too) mustn't be written by mistake, so it must be exactly one
    /// such device and its flash this layout.
    static func found(in listing: String) -> Found {
        struct Alt { var path: String; var alt: Int; var name: String }
        var alts: [Alt] = []
        for line in listing.split(separator: "\n") where line.hasPrefix("Found DFU: [0483:df11]") {
            func field(_ key: String) -> String? {
                guard let r = line.range(of: key + "=") else { return nil }
                var rest = line[r.upperBound...]
                if rest.hasPrefix("\"") {
                    rest = rest.dropFirst()
                    return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
                }
                return String(rest.prefix { $0 != "," })
            }
            guard let path = field("path"), let alt = field("alt").flatMap({ Int($0) }) else { continue }
            alts.append(Alt(path: path, alt: alt, name: field("name") ?? ""))
        }
        let paths = Set(alts.map(\.path))
        if paths.isEmpty { return .none }
        if paths.count > 1 {
            return .refused("\(paths.count) devices are in ST’s DFU mode: leave only the NanoVNA-H connected")
        }
        guard let flash = alts.first(where: { $0.alt == 0 }),
              flash.name.contains("/0x08000000/064*0002K") else {
            return .refused("The device in DFU mode isn’t a NanoVNA-H (its flash isn’t the H’s 128 KB in 2 KB pages)")
        }
        return .h(path: flash.path)
    }

    static func look() -> Found {
        guard let tool, let out = run(tool, ["-l"], seconds: 10) else { return .none }
        return found(in: out.text)
    }

    /// The whole flash read twice and compared, then kept in `folder`; returns the file.
    static func backup(path: String, into folder: URL, named name: String) throws -> URL {
        guard let tool else { throw VNAError.refused(missing) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("vmat-h-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var reads: [Data] = []
        for i in 1...2 {
            let file = work.appendingPathComponent("read\(i).bin")
            let out = run(tool, ["-d", "0483:df11", "-p", path, "-a", "0", "-s", "0x08000000:\(HFirmwareFile.flashSize)", "-U", file.path], seconds: 60)
            guard out?.status == 0, let data = try? Data(contentsOf: file), data.count == HFirmwareFile.flashSize else {
                throw VNAError.io("Reading the H’s flash failed: \(out?.text.lastLine ?? "dfu-util didn't finish")")
            }
            reads.append(data)
        }
        guard reads[0] == reads[1] else { throw VNAError.io("The H’s flash read differently twice: nothing was written") }
        let target = folder.appendingPathComponent(name)
        try reads[0].write(to: target, options: .withoutOverwriting)
        return target
    }

    /// Writes the file from 0x08000000 (dfu-util erases only the pages it writes), then leaves
    /// the loader for it.
    static func install(_ data: [UInt8], path: String) throws {
        guard let tool else { throw VNAError.refused(missing) }
        if let problem = HFirmwareFile.problem(data) { throw VNAError.refused(problem) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vmat-h-\(UUID().uuidString).bin")
        try Data(data).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let out = run(tool, ["-d", "0483:df11", "-p", path, "-a", "0", "-s", "0x08000000:leave", "-D", file.path], seconds: 120)
        // Some dfu-util versions report the loader leaving for the new firmware as an error.
        guard let out, out.text.contains("File downloaded successfully") || out.text.contains("Download done.") else {
            throw VNAError.io("Writing the firmware failed: \(out?.text.lastLine ?? "dfu-util didn't finish")")
        }
    }

    static let missing = "This needs dfu-util: install it with “brew install dfu-util” in Terminal"

    /// A command's exit status and its output (stdout and stderr together), or nil when it can't
    /// start or takes longer than `seconds` (it is stopped then).
    private static func run(_ tool: String, _ args: [String], seconds: Double) -> (status: Int32, text: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let finished = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in finished.signal() }
        guard (try? p.run()) != nil else { return nil }
        var data = Data()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        if finished.wait(timeout: .now() + seconds) == .timedOut {
            p.terminate()
            return nil
        }
        read.wait()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

private extension String {
    var lastLine: String {
        split(whereSeparator: { $0 == "\n" || $0 == "\r" }).last.map(String.init) ?? self
    }
}
