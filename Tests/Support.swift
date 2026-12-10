// Shared by the standalone test programs (there is no Xcode, so no XCTest). See test.sh.

import Foundation

var failures = 0
var checks = 0

func check(_ ok: Bool, _ what: @autoclosure () -> String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !ok {
        failures += 1
        print("  FAIL \(URL(fileURLWithPath: "\(file)").lastPathComponent):\(line): \(what())")
    }
}

func equal<T: Equatable>(_ got: T, _ want: T, _ what: @autoclosure () -> String = "", file: StaticString = #file, line: UInt = #line) {
    check(got == want, "\(what()) got \(got), want \(want)", file: file, line: line)
}

func finish(_ name: String) -> Never {
    print(failures == 0 ? "ok   \(name): \(checks) checks" : "FAIL \(name): \(failures) of \(checks) checks failed")
    exit(failures == 0 ? 0 : 1)
}
