import simd

/// The first cache covers the controlled room and immediate exterior.
enum RadianceGrid {
    static let origin = Cell(-10, 31, -11)
    static let size = Cell(21, 11, 23)
    static let slots = Int(size.x * size.y * size.z) * 6
    static let samplesPerFace = 4
    static let sampleStride = 48
    static let tiersMiB = [256, 512, 1024, 1536, 2048, 3072, 4096]
    static let rates = [0, 1, 2, 5, 10, 15, 30]
    static let tiles = [Tile(-1,-1), Tile(-1,0), Tile(0,-1), Tile(0,0)]
    static let auditMinimumSweeps = 2
    static func auditConverged(valid: Int, slots: Int, sweeps: Int) -> Bool {
        slots > 0 && sweeps >= auditMinimumSweeps && valid * 4 >= slots * 3
    }

    static func index(_ receiver: Cell, _ face: Int) -> Int? {
        let p = receiver &- origin
        guard (0..<6).contains(face), p.x >= 0, p.x < size.x, p.y >= 0, p.y < size.y,
              p.z >= 0, p.z < size.z else { return nil }
        return Int((p.z * size.y + p.y) * size.x + p.x) * 6 + face
    }

    static func direction(_ face: Int) -> Cell {
        var axis = Cell.zero
        axis[face / 2] = face.isMultiple(of: 2) ? 1 : -1
        return axis
    }

    static func updateBudget(rate: Int, pressure: Int) -> (hz: Int, paths: Int) {
        let load = limited(pressure, 0, 3)
        let target = rates.contains(rate) && rate != 0 ? rate : 15
        let ceiling = [30, 10, 5, 2][load]
        return (min(target, ceiling), [192, 128, 64, 32][load])
    }

    static func affected(_ region: V4, transportReach: Float) -> Bool {
        guard region.w > 0 else { return false }
        let center = V3(region.x, region.y, region.z)
        let near = simd_clamp(center, V3(origin), V3(origin &+ size))
        let reach = region.w + transportReach
        return simd_length_squared(center - near) <= reach * reach
    }

    static func allocationLimit(tier: Int, available: Int, reserve: Int,
                                metal: Int, workingSet: UInt64) -> Int {
        guard available >= reserve + (96 << 20) else { return 0 }
        let cap = (tiersMiB.contains(tier) ? tier : 512) << 20
        let metalAllowance = workingSet == 0 ? Int.max : max(0, Int(clamping: workingSet) - metal - reserve)
        return min(cap, min(available - reserve, metalAllowance))
    }
}
