// Serial transport and the analysers' text shell (the NanoVNA-F V2's and the NanoVNA-H's).
//
// The same protocol as vna.py (see docs/device-protocol.md): commands end with a carriage
// return, the shell echoes the command, replies, then prints "ch> ".

import Foundation
import IOKit
import IOKit.serial

enum VNAError: LocalizedError {
    case open(String, Int32)
    case io(String)
    case timeout(String)
    case wrongModel(String)
    case refused(String)
    /// The command was stopped part-way, as asked.
    case stopped

    var errorDescription: String? {
        switch self {
        case let .open(path, err):
            let hint = err == EBUSY ? " (in use by another program)" : ""
            return "Can't open \(path): \(String(cString: strerror(err)))\(hint)"
        case let .io(msg): return msg
        case let .timeout(cmd): return "No reply to \(cmd)"
        case let .wrongModel(model): return "Not a NanoVNA-F V2 or NanoVNA-H (it says \"\(model)\")"
        case let .refused(msg): return msg
        case .stopped: return "Stopped"
        }
    }
}

final class SerialPort {
    private static let TIOCEXCL: UInt = 0x2000_740D

    private let fd: Int32

    init(path: String) throws {
        fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        if fd < 0 { throw VNAError.open(path, errno) }
        // Exclusive access: a second opener (CLI, MCP server) gets EBUSY instead of garbling the wire.
        _ = ioctl(fd, SerialPort.TIOCEXCL)
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B115200))  // ignored by the USB serial device; set anyway
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        if tcsetattr(fd, TCSANOW, &t) != 0 {
            let err = errno
            close(fd)
            throw VNAError.open(path, err)
        }
    }

    deinit { close(fd) }

    /// Waits up to `timeout` seconds for input; throws if the device went away.
    private func readable(_ timeout: Double) throws -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&p, 1, Int32(max(0, timeout) * 1000))
        if r < 0 { if errno == EINTR { return false }; throw VNAError.io("poll failed (\(errno))") }
        if p.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { throw VNAError.io("Analyser disconnected") }
        return r > 0
    }

    private func readChunk() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 65536)
        let n = Darwin.read(fd, &buf, buf.count)
        if n < 0 { if errno == EAGAIN { return [] }; throw VNAError.io("read failed (\(errno))") }
        if n == 0 { throw VNAError.io("Analyser disconnected") }
        return Array(buf[0..<n])
    }

    func write(_ s: String) throws {
        try write(bytes: Array(s.utf8))
    }

    func write(bytes: [UInt8]) throws {
        var done = 0
        while done < bytes.count {
            let n = bytes[done...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EAGAIN { usleep(1000); continue }
                throw VNAError.io("write failed (\(errno))")
            }
            done += n
        }
    }

    /// Whatever has arrived within `timeout` seconds: one read's worth, or nothing.
    func readSome(timeout: Double) throws -> [UInt8] {
        guard try readable(timeout) else { return [] }
        return try readChunk()
    }

    /// Reads until the input ends with `suffix`, or until `count` bytes have arrived when that
    /// is given (a screenshot's pixels can contain the bytes of the prompt). nil on a timeout.
    func read(until suffix: [UInt8], count: Int? = nil, timeout: Double) throws -> [UInt8]? {
        var out: [UInt8] = []
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let count { if out.count >= count { return out } } else if out.suffix(suffix.count).elementsEqual(suffix) { return out }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, try readable(remaining) else { return nil }
            out += try readChunk()
        }
    }
}

/// The analyser's command shell: one command in, its reply lines out. The real one is a serial
/// port; the tests put a stand-in behind it.
protocol Shell: AnyObject {
    func command(_ cmd: String, timeout: Double) throws -> [String]
    /// A command that answers with `count` bytes that aren't text (a screenshot's pixels).
    func bytes(_ cmd: String, count: Int, timeout: Double) throws -> [UInt8]
    /// Asks the command in progress to stop, from any thread: a Ctrl-C. Only the open firmware
    /// listens for it during a scan; at the prompt it is ignored.
    func interrupt()

    /// For a command that goes back and forth (the open firmware's `update`): text or bytes
    /// written as they are, the next reply line without its line end, and everything up to the
    /// prompt, thrown away.
    func send(_ bytes: [UInt8]) throws
    func line(timeout: Double) throws -> String
    func skipToPrompt(timeout: Double) throws
}

extension Shell {
    func interrupt() {}
    func send(_ bytes: [UInt8]) throws { throw VNAError.refused("This connection can't send bytes") }
    func line(timeout: Double) throws -> String { throw VNAError.refused("This connection can't read lines") }
    func skipToPrompt(timeout: Double) throws {}
}

final class SerialShell: Shell {
    private static let prompt = Array("ch> ".utf8)
    private let port: SerialPort

    init(path: String) throws {
        port = try SerialPort(path: path)
        // A fresh prompt, whatever was typed before.
        try port.write("\r")
        _ = try port.read(until: Self.prompt, timeout: 1)
    }

    func command(_ cmd: String, timeout: Double) throws -> [String] {
        try port.write(cmd + "\r")
        guard let reply = try port.read(until: Self.prompt, timeout: timeout) else { throw VNAError.timeout(cmd) }
        let text = String(decoding: reply.dropLast(Self.prompt.count), as: UTF8.self).replacingOccurrences(of: "\r", with: "")
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.trimmingCharacters(in: .whitespaces) == cmd { lines.removeFirst() }
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func interrupt() { try? port.write("\u{3}") }

    /// What `line` read past the line it returned.
    private var pending: [UInt8] = []

    func send(_ bytes: [UInt8]) throws { try port.write(bytes: bytes) }

    func line(timeout: Double) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let lf = pending.firstIndex(of: 0x0A) {
                let text = String(decoding: pending[..<lf], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                pending.removeSubrange(...lf)
                return text
            }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw VNAError.timeout("a reply line") }
            pending += try port.readSome(timeout: remaining)
        }
    }

    func skipToPrompt(timeout: Double) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !pending.suffix(Self.prompt.count).elementsEqual(Self.prompt) {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { pending = []; throw VNAError.timeout("the prompt") }
            pending += try port.readSome(timeout: remaining)
        }
        pending = []
    }

    func bytes(_ cmd: String, count: Int, timeout: Double) throws -> [UInt8] {
        try port.write(cmd + "\r")
        // The echoed command and its line end, the bytes, then the prompt. Read by length: the
        // bytes can contain the prompt's own.
        let echo = cmd.utf8.count + 2
        guard let reply = try port.read(until: Self.prompt, count: echo + count + Self.prompt.count, timeout: timeout) else {
            // What did arrive is out of step now: a fresh prompt before the next command.
            try? port.write("\r")
            _ = try? port.read(until: Self.prompt, timeout: 1)
            throw VNAError.timeout(cmd)
        }
        return Array(reply[echo..<(echo + count)])
    }
}

// MARK: - Finding the analyser

struct USBDevice: Equatable {
    var name: String
    var vendor: String?
    var vendorID: Int?
    var productID: Int?

    /// Both analysers use ST's generic virtual COM port IDs, which many other boards share, so
    /// the names have to match too: the F V2 says SYSJOINT, the H (hugen79's firmware) ChibiOS's
    /// own "ChibiOS/RT Virtual COM Port", and later firmwares for it "NanoVNA". The analyser's
    /// `info` confirms which before anything else is sent.
    var analyserModel: AnalyserModel? {
        guard vendorID == 0x0483, productID == 0x5740 else { return nil }
        if vendor == "SYSJOINT" { return .f2 }
        if name.contains("ChibiOS/RT Virtual COM Port") || name.localizedCaseInsensitiveContains("NanoVNA") { return .h }
        return nil
    }

    var isNanoVNAF2: Bool { analyserModel == .f2 }
}

/// Looks up the USB device behind a serial port; nil if it isn't found.
func usbDevice(_ path: String) -> USBDevice? {
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iter) == KERN_SUCCESS
    else { return nil }
    defer { IOObjectRelease(iter) }
    while case let service = IOIteratorNext(iter), service != 0 {
        defer { IOObjectRelease(service) }
        let callout = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        guard callout == path else { continue }
        // Climb to the USB device itself and read everything there: a device without a vendor
        // name mustn't pick up its hub's.
        var entry = service
        IOObjectRetain(entry)
        while entry != 0 {
            if let product = property(entry, "USB Product Name") {
                let vendor = property(entry, "USB Vendor Name")
                let ids = (number(entry, "idVendor"), number(entry, "idProduct"))
                IOObjectRelease(entry)
                return USBDevice(name: [vendor, product].compactMap { $0 }.joined(separator: " "), vendor: vendor,
                                 vendorID: ids.0, productID: ids.1)
            }
            var up: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &up)
            IOObjectRelease(entry)
            entry = kr == KERN_SUCCESS ? up : 0
        }
        return nil
    }
    return nil
}

private func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
}

private func property(_ entry: io_registry_entry_t, _ key: String) -> String? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
}
