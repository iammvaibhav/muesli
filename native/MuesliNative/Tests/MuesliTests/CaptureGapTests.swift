import Testing
@testable import MuesliNativeApp

@Suite("Gaps in captured audio")
struct CaptureGapTests {
    @Test("clock wobble between buffers never adds up")
    func wobble() {
        var gap = CaptureGap(), start: Int64 = 10_000
        for step in 0..<10_000 {
            #expect(gap.offset(of: start + Int64((step * 37) % 500), count: 1_365) == 0)
            start += 1_365
        }
    }

    @Test("a replacement microphone that overlaps the old one is cut to what is new")
    func overlap() {
        var gap = CaptureGap()
        #expect(gap.offset(of: 0, count: 16_000) == 0)
        #expect(gap.offset(of: 10_000, count: 4_000) == -4_000) // heard already
        #expect(gap.offset(of: 14_000, count: 4_000) == -2_000)
        #expect(gap.offset(of: 18_000, count: 4_000) == 0)
        #expect(gap.offset(of: 30_000, count: 4_000) == 8_000)
    }

    @Test("a late start counts from the other side; an early one is kept whole")
    func start() {
        var late = CaptureGap()
        late.begin(at: 5_000)
        #expect(late.offset(of: 21_000, count: 1_000) == 16_000)
        var early = CaptureGap()
        early.begin(at: 5_000)
        #expect(early.offset(of: 1_000, count: 1_000) == 0)
        #expect(early.offset(of: 2_000, count: 1_000) == 0)
    }

    @Test("a long gap is filled in blocks that add up")
    func blocks() {
        #expect(CaptureGap.silences(0) == [])
        #expect(CaptureGap.silences(7) == [7])
        #expect(CaptureGap.silences(CaptureGap.longestSilence * 2 + 5) == [CaptureGap.longestSilence, CaptureGap.longestSilence, 5])
    }
}
