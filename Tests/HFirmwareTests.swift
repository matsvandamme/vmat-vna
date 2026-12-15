// sources: Sources/Release.swift Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift Sources/HFirmware.swift

import Foundation

@main
struct HFirmwareTests {
    /// An image as the H's open firmware is laid out: stack top in its 16 KB of RAM, reset vector
    /// inside the image, its version somewhere in it.
    static func image(size: Int = 84_296, sp: UInt32 = 0x2000_3F00, pc: UInt32 = 0x0800_10C1, version: String? = "open-h-0.1.0-i5") -> [UInt8] {
        var data = [UInt8](repeating: 0xFF, count: size)
        for (i, word) in [sp, pc].enumerated() {
            for b in 0..<4 { data[i * 4 + b] = UInt8(truncatingIfNeeded: word >> (8 * b)) }
        }
        if let version { data.replaceSubrange(4000..<(4000 + version.utf8.count), with: Array(version.utf8)) }
        return data
    }

    static func main() {
        // The H's open firmware.
        equal(HFirmwareFile.problem(image()), nil, "the open firmware")
        equal(HFirmwareFile.version(in: image()), "open-h-0.1.0-i5")
        check(!HFirmwareFile.isBackup(image()), "an image isn't a backup")
        // The F V2's: its version says so, and its start is above the F V2's bootloader.
        check(HFirmwareFile.problem(image(pc: 0x0801_0101, version: "open-0.5.11-i5")) != nil, "the F V2's open firmware")
        equal(HFirmwareFile.version(in: image(version: "open-0.5.11-i5")), nil, "the F V2's version isn't the H's")
        check(HFirmwareFile.problem(image(version: nil))?.contains("Not the H’s open firmware") == true, "a firmware with no version (hugen79's, DiSlord's)")
        check(HFirmwareFile.problem(image(sp: 0x2000_8000))?.contains("stack") == true, "a stack past 16 KB")
        check(HFirmwareFile.problem(image(pc: 0x0800_10C0))?.contains("start") == true, "an even reset vector")
        check(HFirmwareFile.problem(image(pc: 0x0802_0001))?.contains("start") == true, "a start past the image")
        check(HFirmwareFile.problem(image(size: 512, version: nil)) != nil, "too small")
        check(HFirmwareFile.problem(image(size: 98_304)) != nil, "into the slots' 32 KB")

        // A whole-flash backup: 128 KB, whatever firmware it holds (DiSlord's has no open-h- in it).
        let backup = image(size: 131_072, version: nil)
        check(HFirmwareFile.isBackup(backup), "128 KB is a backup")
        equal(HFirmwareFile.problem(backup), nil, "a backup")
        check(HFirmwareFile.problem(image(size: 131_072, pc: 0x0801_9001, version: nil)) != nil, "a backup starting in the slots")

        // dfu-util -l, as it listed the H on the bench (2026-12-13).
        let h = """
        dfu-util 0.11

        Found DFU: [0483:df11] ver=2200, devnum=101, cfg=1, intf=0, path="16-3.4.4.4", alt=1, name="@Option Bytes  /0x1FFFF800/01*016 e", serial="FFFFFFFEFFFF"
        Found DFU: [0483:df11] ver=2200, devnum=101, cfg=1, intf=0, path="16-3.4.4.4", alt=0, name="@Internal Flash  /0x08000000/064*0002Kg", serial="FFFFFFFEFFFF"
        """
        equal(DFU.found(in: h), .h(path: "16-3.4.4.4"))
        equal(DFU.found(in: "dfu-util 0.11\n"), .none, "nothing in DFU")
        // A Flipper Zero's STM32WB in DFU answers 0483:df11 too: 1 MB in 4 KB pages.
        let flipper = """
        Found DFU: [0483:df11] ver=0200, devnum=7, cfg=1, intf=0, path="1-1", alt=0, name="@Internal Flash  /0x08000000/256*04Kg", serial="2079..."
        """
        if case .refused = DFU.found(in: flipper) {} else { check(false, "another board in DFU is refused") }
        let two = h + "\n" + h.replacingOccurrences(of: "16-3.4.4.4", with: "1-2")
        if case let .refused(why) = DFU.found(in: two) { check(why.contains("2 devices"), why) } else { check(false, "two in DFU are refused") }
        // Its option bytes alone (alt 0 missing): not written.
        if case .refused = DFU.found(in: h.split(separator: "\n").filter { !$0.contains("alt=0") }.joined(separator: "\n")) {} else {
            check(false, "no flash listed is refused")
        }

        // The release's H firmware is found beside the F V2's.
        let json: [String: Any] = [
            "tag_name": "v0.4.0", "html_url": "https://github.com/matsvandamme/vmat-vna/releases/tag/v0.4.0",
            "assets": [
                ["name": "open-firmware-0.5.11-update.bin", "browser_download_url": "https://example.invalid/a"],
                ["name": "open-h-firmware-0.1.0.bin", "browser_download_url": "https://example.invalid/b"],
                ["name": "SHA256SUMS", "browser_download_url": "https://example.invalid/c"],
            ],
        ]
        let release = Release(json: json)
        equal(release?.firmwareVersion, "0.5.11")
        equal(release?.hFirmwareVersion, "0.1.0")
        equal(release?.hFirmwareName, "open-h-firmware-0.1.0.bin")

        finish("HFirmwareTests")
    }
}
