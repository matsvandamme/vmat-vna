// Where settings are kept. Foundation only.

import Foundation

enum Prefs {
    private static let env = ProcessInfo.processInfo.environment
    private static let demoSetting = env["VMATVNA_DEMO"]

    /// VMATVNA_DEMO makes the app a test copy: its own settings and calibration folder, and it
    /// never looks at the serial ports. So it can run beside the installed app without touching
    /// that app's settings or the real analyser.
    /// VMATVNA_DEMO=1 starts in demo mode; any other value starts with no analyser found.
    static let testCopy = demoSetting != nil
    static let startInDemo = demoSetting == "1"
    /// VMATVNA_PORT=/dev/cu.usbmodem4001: the one real port a test copy may open (and the only
    /// one it looks at), if it is an analyser's. For trying a build on one analyser while
    /// another is busy.
    static let testPort = testCopy ? env["VMATVNA_PORT"] : nil
    /// VMATVNA_DEMO_DUT=filter (or antenna, dualband, cable, load, open): what the simulated
    /// analyser starts connected to.
    static let startDUT = env["VMATVNA_DEMO_DUT"].flatMap(DemoDUT.init(rawValue:)) ?? .antenna

    static let store: UserDefaults = testCopy ? (UserDefaults(suiteName: "be.vmat.vna.demo") ?? .standard) : .standard

    /// VMATVNA_SNAPSHOT=/path/file.png: a few seconds after launch the main window is written
    /// there as a picture (screenshots, checking the layout without a screen recording permission).
    static let snapshotPath = env["VMATVNA_SNAPSHOT"]

    /// VMATVNA_MARKERS=868M,900M: markers placed once the first sweep is in (screenshots).
    static let startMarkers = (env["VMATVNA_MARKERS"] ?? "").split(separator: ",").compactMap { Fmt.parseHz(String($0)) }

    /// The folder under Application Support for calibration sets. The command-line tool
    /// (vna.py) keeps its sets in the same place, so either can use the other's.
    static let supportFolder = testCopy ? "VMAT VNA-Demo" : "VMAT VNA"

    static var supportDirectory: URL {
        if let custom = env["VNA_DATA_DIR"] { return URL(fileURLWithPath: custom, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(supportFolder, isDirectory: true)
    }
}
