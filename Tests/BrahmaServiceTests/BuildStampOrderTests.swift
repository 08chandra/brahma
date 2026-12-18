import Testing
import BrahmaEngineClient

/// Review B4: only an older engine is asked to restart on the app's build, so two builds must order: by version, then by
/// the build number `make-app.sh` stamps (`<commit count>.<describe>`); what cannot be told is nil, never a guess.
@Suite(.scratch) struct BuildStampOrderTests {
    static func stamp(_ version: String, _ build: String) -> BuildStamp { BuildStamp(version: version, build: build) }

    @Test func ordersByVersionThenBuildNumber() {
        let old = Self.stamp("0.2.0", "4500.5409333f"), new = Self.stamp("0.2.0", "4512.72dae706-dirty")
        #expect(old.order(against: new) == .orderedAscending)
        #expect(old.isOlder(than: new) && new.isNewer(than: old))
        #expect(!new.isOlder(than: old))
        // The version decides before the number.
        #expect(Self.stamp("0.10.0", "1.a").isNewer(than: Self.stamp("0.9.9", "9999.b")))
        #expect(Self.stamp("0.2", "1.a").order(against: Self.stamp("0.2.0", "1.a")) == .orderedSame)
        #expect(Self.stamp("1.0.0-beta", "7.a").isOlder(than: Self.stamp("1.0.1", "3.b")))
        #expect(old.order(against: old) == .orderedSame)
    }

    @Test func unknownOrderIsNil() {
        let stamped = Self.stamp("0.2.0", "4500.5409333f")
        #expect(Self.stamp("0.2.0", BuildStamp.devBuild).order(against: stamped) == nil, "dev against stamped")
        #expect(Self.stamp("0.2.0", "5409333f").order(against: stamped) == nil, "an older stamp has no number")
        #expect(Self.stamp("0.2.0", "4500.aaaa").order(against: stamped) == nil, "the same number, another describe")
        #expect(Self.stamp("x.y", "1.a").order(against: Self.stamp("0.2.0", "2.b")) == nil)
        #expect(Self.stamp("0.2.0", BuildStamp.devBuild).order(against: Self.stamp("0.3.0", BuildStamp.devBuild)) == .orderedSame,
                "two dev builds never mismatch")
        #expect(Self.stamp("0.2.0", ".abc").number == nil)
    }
}
