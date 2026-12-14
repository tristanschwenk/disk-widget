import Testing
@testable import DiskWidgetCore

let GB: Int64 = 1_000_000_000

@Test func formatsGigabytes() {
    let text = formatBytes(1_500_000_000)
    #expect(text.contains("1.5") || text.contains("1,5"))
    #expect(text.contains("GB") || text.contains("Go"))
}
@Test func formatsZeroAsNonEmpty() { #expect(!formatBytes(0).isEmpty) }
@Test func levelNormal() { #expect(spaceLevel(free: 11 * GB, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .normal) }
@Test func levelWarningAtTen() { #expect(spaceLevel(free: 10 * GB - 1, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .warning) }
@Test func levelCritical() { #expect(spaceLevel(free: 4 * GB, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .critical) }
@Test func readsRootVolume() throws {
    let s = try readDiskSpace()
    #expect(s.total > 0 && s.free > 0 && s.free <= s.total)
}
@Test func alertFiresOnceUntilRecovered() {
    var a = LowSpaceAlert()
    #expect(a.shouldNotify(free: 4 * GB, criticalBelow: 5 * GB) == true)
    #expect(a.shouldNotify(free: 3 * GB, criticalBelow: 5 * GB) == false)
    #expect(a.shouldNotify(free: 6 * GB, criticalBelow: 5 * GB) == false)
    #expect(a.shouldNotify(free: 4 * GB, criticalBelow: 5 * GB) == true)
}
