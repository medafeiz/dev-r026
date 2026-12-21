import Foundation

/// Each stream retains its own rolling window of 300 intervals.
private struct Intervals {
    private var samples = [Double]()
    private var cursor = 0
    mutating func append(_ ms: Double) {
        guard ms.isFinite && ms > 0 else { return }
        if samples.count < 300 { samples.append(ms) }
        else { samples[cursor] = ms }
        cursor = (cursor+1)%300
    }
    var summary: String {
        let sorted = samples.sorted()
        let n = sorted.count
        guard n > 0 else { return "Waiting for frame times" }
        func p(_ percent: Int) -> Double { sorted[(n*percent+99)/100-1] }
        let tail = sorted.suffix((n+99)/100)
        let low = 1000*Double(tail.count)/tail.reduce(0,+)
        return String(format:"n=%d p50/95/99 %.1f/%.1f/%.1f ms · 1%% low %.1f fps",n,p(50),p(95),p(99),low)
    }
    var meanAndP95: SIMD2<Double>? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        return SIMD2(samples.reduce(0,+)/Double(samples.count),sorted[(samples.count*95+99)/100-1])
    }
}

struct FrameMetrics {
    private var submitted = Intervals(), displayed = Intervals()
    private var lastPresentation: Double?
    private var dropped = 0, droppedGenerated = 0, late = 0, missing = 0
    private(set) var metalPeak = 0
    private(set) var uploads = 0
    private(set) var stalls = 0
    private(set) var heatSeconds = 0.0
    private static let stages = ["scene","scale","FG","present","AS only","draw wall","thread CPU",
                                 "drawable wall","simulation wall","stream wall","geometry wall","AS encode wall",
                                 "scene queue latency","GPU gap incl zeros","off CPU"]
    private var elapsed = [Double](repeating:0,count:FrameMetrics.stages.count)
    private var events = [Int](repeating:0,count:FrameMetrics.stages.count)
    private var lastEnd: Double?
    mutating func gpuWindow(start: Double,end: Double) {
        guard start > 0, end >= start, end.isFinite else { return }
        if let lastEnd {
            elapsed[13] += max(0,start-lastEnd)*1000
            events[13] += 1
        }
        lastEnd = max(lastEnd ?? 0,end)
    }
    mutating func timing(_ stage: Int,_ ms: Double) {
        guard elapsed.indices.contains(stage),ms.isFinite,ms>0 else { return }
        elapsed[stage] += ms
        events[stage] += 1
    }
    mutating func heat(_ ms: Double,_ serious: Bool) {
        if serious && ms.isFinite && ms>0 { heatSeconds += ms/1000 }
    }
    var timings: String {
        let stages = Self.stages
        var result = [String]()
        for i in stages.indices {
            let measurement = events[i]>0 ? String(format:"%.2f",elapsed[i]/Double(events[i])) : "n/a"
            result.append(stages[i]+" "+measurement)
        }
        return "Mean ms · "+result.joined(separator:" · ")+String(format:" · serious %.2fs",heatSeconds)
    }
    mutating func record(_ ms: Double, bytes: Int, uploaded: Bool) {
        metalPeak = max(metalPeak,bytes)
        if uploaded { uploads += 1 }
        submitted.append(ms)
    }
    mutating func unavailable() { missing += 1 }
    mutating func presented(_ seconds: Double,generated: Bool) {
        guard seconds.isFinite,seconds>0 else {
            dropped += 1
            if generated { droppedGenerated += 1 }
            return
        }
        if let lastPresentation {
            guard seconds>lastPresentation else { late += 1; return }
            displayed.append((seconds-lastPresentation)*1000)
        }
        lastPresentation = seconds
    }
    var displaySummary: String {
        "Display "+displayed.summary+" · dropped \(dropped) incl. \(droppedGenerated) FG · late callbacks \(late) · unavailable \(missing)"
    }
    mutating func backPressure() { stalls += 1 }
    var summary: String {
        "Real submission "+submitted.summary
            + " · Metal peak \(metalPeak>>20) MiB · uploads \(uploads) · busy skips \(stalls)"
    }
    var realFrameTimes: SIMD2<Double>? { submitted.meanAndP95 }
}
