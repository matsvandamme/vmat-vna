// sources: Sources/RFMath.swift Sources/Format.swift Sources/Analysis.swift Sources/Sweep.swift Sources/Calibration.swift Sources/CalibrationRun.swift Sources/Prefs.swift Sources/Simulator.swift Sources/Device.swift Sources/Serial.swift Sources/SavedSweeps.swift

import Foundation

@main enum SavedSweepTests {
    static func main() throws {
        // A folder of its own.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vmatvna-test-\(UUID().uuidString)")
        setenv("VNA_DATA_DIR", folder.path, 1)
        defer { try? FileManager.default.removeItem(at: folder) }
        equal(SweepStore.names(), [], "nothing kept yet, and no folder:")

        let freqs = [863e6, 866.5e6, 870e6]
        let two = Sweep(freqs: freqs, s11: [Complex(0.2, -0.1), Complex(0.05, 0.02), Complex(-0.15, 0.3)],
                        s21: [Complex(0.5), Complex(0.7, 0.1), Complex(0.4, -0.2)])
        var one = two
        one.hasS21 = false

        // Kept and read back: the readings survive to nine digits, and S21 only where there was one.
        try SweepStore.save(two, as: "before")
        try SweepStore.save(one, as: "after trimming 2 mm")
        equal(SweepStore.names(), ["after trimming 2 mm", "before"])
        check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sweeps/before.s2p").path), "with S21: an .s2p file")
        check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("sweeps/after trimming 2 mm.s1p").path), "without: an .s1p file")
        let back = try SweepStore.load("before")
        equal(back.freqs, freqs)
        check(back.hasS21, "S21 kept")
        for i in freqs.indices {
            check((back.s11[i] - two.s11[i]).magnitude < 1e-8 && (back.s21[i] - two.s21[i]).magnitude < 1e-8, "point \(i) reads back")
        }
        check(!(try SweepStore.load("after trimming 2 mm")).hasS21, "no S21 where there was none")

        // What the list shows of one.
        let info = SweepStore.info("before")
        equal(info?.points, 3)
        equal(info?.summary, "863 MHz – 870 MHz, 3 points")
        equal(info?.hasS21, true)
        check(abs(info?.saved.timeIntervalSinceNow ?? -100) < 60, "kept just now")

        // A name is kept once: keeping it again replaces it, whichever kind of file it was.
        try SweepStore.save(one, as: "before")
        equal(SweepStore.names(), ["after trimming 2 mm", "before"])
        check(!(try SweepStore.load("before")).hasS21, "replaced by the one without S21")
        check(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("sweeps/before.s2p").path), "the old file is gone")

        // Names sort as people count, and a dot in a name is part of the name.
        try SweepStore.save(one, as: "sweep 10")
        try SweepStore.save(one, as: "sweep 2")
        try SweepStore.save(one, as: "v1.2")
        equal(SweepStore.names(), ["after trimming 2 mm", "before", "sweep 2", "sweep 10", "v1.2"])
        equal(SweepStore.freeName(among: SweepStore.names()), "sweep 1")
        equal(SweepStore.freeName(among: ["sweep 1", "sweep 2"]), "sweep 3")

        // Deleting.
        try SweepStore.delete("sweep 10")
        check(!SweepStore.names().contains("sweep 10"), "deleted")
        do {
            try SweepStore.delete("sweep 10")
            check(false, "deleting what isn't there fails")
        } catch {}
        do {
            _ = try SweepStore.load("sweep 10")
            check(false, "a deleted sweep is gone")
        } catch {}

        // Somebody else's Touchstone file put in the folder is a kept sweep too; other files aren't.
        try "# MHz S MA R 50\n433 0.5 90\n434 0.4 80\n".write(to: folder.appendingPathComponent("sweeps/datasheet.S1P"), atomically: true, encoding: .utf8)
        try "notes".write(to: folder.appendingPathComponent("sweeps/readme.txt"), atomically: true, encoding: .utf8)
        check(SweepStore.names().contains("datasheet") && !SweepStore.names().contains("readme"), "by its extension, in either case")
        // One that isn't Touchstone inside, or has one point, or runs backwards, is refused.
        for (name, text) in [("empty", "! nothing\n"), ("single", "# HZ S RI R 50\n1000 0 0\n"), ("backwards", "# HZ S RI R 50\n2000 0 0\n1000 0 0\n")] {
            try text.write(to: folder.appendingPathComponent("sweeps/\(name).s1p"), atomically: true, encoding: .utf8)
            do {
                _ = try SweepStore.load(name)
                check(false, "\(name) isn't a sweep")
            } catch {}
            check(SweepStore.info(name) == nil, "\(name) has nothing to list")
        }

        // Names.
        equal(SweepStore.nameProblem("before"), nil)
        equal(SweepStore.nameProblem("868 MHz whip, 82 mm"), nil)
        check(SweepStore.nameProblem("") != nil && SweepStore.nameProblem("  ") != nil, "empty")
        check(SweepStore.nameProblem("../x") != nil && SweepStore.nameProblem(".hidden") != nil && SweepStore.nameProblem("a:b") != nil, "paths and dot files")
        check(SweepStore.nameProblem(String(repeating: "x", count: 61)) != nil, "too long")

        finish("SavedSweepTests")
    }
}
