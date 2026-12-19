import Foundation
import Testing
@testable import BrahmaAppModel

/// `AppDefaultsTests`' check that runs `scripts/harness-app.sh` for real (bash, codesign, PlistBuddy: process tier).
@Suite(.scratch, .processTier) struct AppDefaultsProcessTests {
    /// The helper's copy carries a `dev.brahma.harness.<id>` identifier, is validly signed, and its cleanup removes only that
    /// domain. Run on a stand-in bundle (no app is launched, no owner defaults are read or written).
    @Test func harnessCopyHasItsOwnIdentifier() throws {
        let fm = FileManager.default
        let dir = try tempDir()
        ScratchScope.current?.allowExecutable(named: "Brahma")   // the stand-in bundle's executable (and its copy), never run
        ScratchScope.current?.allowExecutable(named: "brahma-harness-launch")   // the helper's launcher for the copy, never run
        let bundle = dir.appending(path: ".build/Brahma.app/Contents")
        try fm.createDirectory(at: bundle.appending(path: "MacOS"), withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: bundle.appending(path: "MacOS/Brahma").path)
        try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>dev.brahma.app</string><key>CFBundleExecutable</key><string>Brahma</string>
            <key>CFBundlePackageType</key><string>APPL</string></dict></plist>
            """.utf8).write(to: bundle.appending(path: "Info.plist"))
        let out = dir.appending(path: "out")
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let script = """
            set -euo pipefail
            codesign --force --sign - --identifier dev.brahma.app .build/Brahma.app >/dev/null 2>&1
            . '\(AppDefaultsTests.repo.appending(path: "scripts/harness-app.sh").path)'
            harness_app_prepare '\(out.path)'
            /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$HARNESS_BUNDLE/Contents/Info.plist"
            /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' .build/Brahma.app/Contents/Info.plist
            echo "app=$HARNESS_APP"
            harness_app_cleanup
            """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", script]
        p.currentDirectoryURL = dir
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(p, limit: TestReap.runLimit)
        #expect(p.terminationStatus == 0, "\(text)")
        let lines = text.split(separator: "\n").map(String.init)
        let copied = try #require(lines.first)
        #expect(copied.hasPrefix(AppDefaults.harnessPrefix) && copied.count > AppDefaults.harnessPrefix.count + 8, "\(text)")
        #expect(lines.dropFirst().first == AppDefaults.ownerDomain, "the owner's bundle was changed: \(text)")
        #expect(lines.contains("app=\(out.path)/Brahma.app/Contents/MacOS/Brahma"), "\(text)")
        // Under BRAHMA_HARNESS_SCRATCH_HOME=1, a launcher execs the copy with a scratch user home and no saved window state.
        let flagged = dir.appending(path: "flagged")
        try fm.createDirectory(at: flagged, withIntermediateDirectories: true)
        let q = Process()
        q.executableURL = URL(fileURLWithPath: "/bin/bash")
        q.arguments = ["-c", script.replacingOccurrences(of: out.path, with: flagged.path)]
        q.environment = ProcessInfo.processInfo.environment.merging(["BRAHMA_HARNESS_SCRATCH_HOME": "1"]) { $1 }
        q.currentDirectoryURL = dir
        let qpipe = Pipe()
        q.standardOutput = qpipe; q.standardError = qpipe
        try q.run()
        let qtext = String(decoding: qpipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        TestReap.wait(q, limit: TestReap.runLimit)
        #expect(q.terminationStatus == 0, "\(qtext)")
        #expect(qtext.contains("app=\(flagged.path)/brahma-harness-launch"), "\(qtext)")
        let launcher = try String(contentsOf: flagged.appending(path: "brahma-harness-launch"), encoding: .utf8)
        #expect(launcher.contains("export CFFIXED_USER_HOME=\"\(flagged.path)/harness-user-home\""), "\(launcher)")
        #expect(launcher.contains("exec \"\(flagged.path)/Brahma.app/Contents/MacOS/Brahma\" \"$@\" -ApplePersistenceIgnoreState YES"), "\(launcher)")
    }
}
