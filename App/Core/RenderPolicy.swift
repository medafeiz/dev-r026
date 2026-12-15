import Foundation

enum Heat: Int { case nominal, fair, serious, critical }

/// Reuse only modest scratch allocations. Large one-off builds must not
/// permanently reserve working set needed for display and interpolation.
struct BuildScratch {
    static let cacheLimit = 4*1024*1024
    let additional: Int
    let retain: Bool
    init(required: Int,resident: Int,trim: Bool) {
        let length = max(256,required)
        retain = !trim && length<=Self.cacheLimit
        additional = retain && resident>=length ? 0 : length
    }
}

/// All scene geometry is already in world space. Every top-level instance
/// uses the same identity transform and its own consecutive array index.
struct InstanceTable {
    let entriesToAllocate: Int
    let retain: Bool
    init(count: Int,capacity: Int,trim: Bool) {
        retain = !trim && count<=1024
        entriesToAllocate = retain ? (count<=capacity ? 0 : ((count+63)/64)*64) : count
    }
}

struct RenderPlan {
    let options: Options
    let cap: Int
    let trim: Bool
    let pause: Bool
    let limitedByHeat: Bool
    let limitedByDisplay: Bool
    var presentationRate: Int { cap * (options.interpolate ? 2 : 1) }
}

/// Keeps the user's requested configuration separate from temporary limits.
struct RenderPolicy {
    private var hotUntil = -Double.infinity
    private var criticalUntil = -Double.infinity
    mutating func plan(_ requested: Options, hardware: Bool, interpolation: Bool,
                       display: Int, heat: Heat, pressure: Bool, now: Double) -> RenderPlan {
        if heat == .serious || heat == .critical { hotUntil = now+12 }
        if heat == .critical { criticalUntil = now+5 }
        let hot = now < hotUntil, unsafe = now < criticalUntil
        var o = requested
        o.constrain(hardware:hardware)
        o.interpolate = o.interpolate && interpolation && display >= 2
        let ceiling = max(1,display/(o.interpolate ? 2 : 1))
        let desired = o.fps == 0 ? display : o.fps
        let proactive = heat == .fair && requested.automatic
        let cap = min(desired,ceiling,hot ? 20 : proactive ? 30 : Int.max)
        let trim = pressure || unsafe
        if trim {
            o.distance = min(o.distance,2)
            o.horizonChunks = o.distance; o.rayChunks = o.distance
        }
        return RenderPlan(options:o,cap:cap,trim:trim,pause:unsafe,limitedByHeat:hot || proactive,
                          limitedByDisplay:desired > ceiling && ceiling == cap)
    }
}

/// A display tick, generated presentation or acceleration-only submission
/// never advances the previous real-frame timestamp.
struct RenderClock {
    private var previous: Double?
    func interval(_ now: Double,reset: Bool) -> Double {
        guard let previous,!reset else { return 0 }
        return max(0,now-previous)
    }
    mutating func submitted(_ now: Double) { previous = now }
}

/// Nil drawables can be transient. Allow a short gap before invoking
/// transaction rollback or the bounded renderer recovery path.
struct DrawableWait {
    private var start: Double?
    private var count = 0
    mutating func missed(_ now: Double) -> Bool {
        let first = start ?? now
        start = first
        count += 1
        return count >= 3 && now-first >= 0.5
    }
}

/// Bounded retries after an allocation or API error, independent of GPU timing.
struct RetryWindow {
    private(set) var failures = 0
    private(set) var next = 0.0
    mutating func failed(_ now: Double) {
        failures += 1
        next = now + (failures == 1 ? 1 : failures == 2 ? 4 : 15)
    }
    var exhausted: Bool { failures >= 3 }
}
