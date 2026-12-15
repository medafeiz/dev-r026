import Foundation

/// Bounded per-session samples. Input is the interval between real frames in ms.
struct FrameMetrics {
    private var samples = [Double]()
    private var cursor = 0
    private(set) var metalPeak = 0
    private(set) var uploads = 0
    private(set) var stalls = 0
    mutating func record(_ ms: Double, bytes: Int, uploaded: Bool) {
        metalPeak = max(metalPeak,bytes)
        if uploaded { uploads += 1 }
        guard ms.isFinite && ms > 0 else { return }
        if samples.count < 300 { samples.append(ms) }
        else { samples[cursor] = ms }
        cursor = (cursor+1)%300
    }
    mutating func backPressure() { stalls += 1 }
    var summary: String {
        let sorted = samples.sorted()
        let n = sorted.count
        guard n > 0 else { return "Waiting for frame times" }
        func p(_ percent: Int) -> Double { sorted[(n*percent+99)/100-1] }
        let tail = sorted.suffix((n+99)/100)
        let low = 1000*Double(tail.count)/tail.reduce(0,+)
        return String(format:"n=%d p50/95/99 %.1f/%.1f/%.1f ms · 1%% low %.1f fps",n,p(50),p(95),p(99),low)
            + " · Metal peak \(metalPeak>>20) MiB · uploads \(uploads) · busy skips \(stalls)"
    }
}
