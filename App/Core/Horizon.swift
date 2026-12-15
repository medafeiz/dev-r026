import Foundation
import simd

struct DetailRanges: Equatable {
    let simulation, full, ray, horizon: Int
    init(_ o: Options) {
        full = limited(o.distance,2,16)
        simulation = limited(o.simulationChunks ?? 3,1,full)
        ray = limited(o.rayChunks ?? full+3,full,20)
        horizon = limited(o.horizonChunks ?? max(14,full+8),ray,26)
    }
}

struct HorizonRequest: Equatable {
    let center: Tile
    let detail: DetailRanges
    let epoch: Int
    let detailed: Set<Tile>
    // Stay in a finer band for an extra tile when moving away from it.
    func spacing(_ key: Tile,previous: Int?) -> Int? {
        guard !detailed.contains(key) else { return nil }
        let d = key &- center
        if abs(d.x)>detail.horizon || abs(d.y)>detail.horizon { return nil }
        let r2 = Int(d.x*d.x+d.y*d.y)
        if r2>detail.horizon*detail.horizon { return nil }
        let fine = detail.full+1+(previous==2 ? 1 : 0)
        if r2<=fine*fine { return 2 }
        let mid = detail.ray+1+((previous ?? 8)<=4 ? 1 : 0)
        return r2<=mid*mid ? 4 : 8
    }
}

struct HorizonMesh {
    var traced = [V4]()
    var distant = [V4]()
    var tiles = 0
    var bytes: Int { (traced.count+distant.count)*MemoryLayout<V4>.stride }
}

/// Confined to one serial worker per scene. No full chunks, physics or save
/// authority are allocated for horizon tiles.
final class HorizonCache {
    private struct Patch {
        let spacing: Int
        let edits: [Cell:Block]
        let vertices: [V4]
    }
    private var patches = [Tile:Patch]()
    func build(_ request: HorizonRequest,terrain: Terrain,edits: [Tile:[Cell:Block]]) -> HorizonMesh {
        let radius = Int32(request.detail.horizon)
        var mesh = HorizonMesh()
        var kept = [Tile:Patch]()
        for z in -radius...radius {
            for x in -radius...radius {
                let key = request.center &+ Tile(x,z)
                let old = patches[key]
                guard let step = request.spacing(key,previous:old?.spacing) else { continue }
                let changed = edits[key] ?? [:]
                let patch: Patch
                if let old, old.spacing==step,old.edits==changed { patch = old }
                else {
                    patch = Patch(spacing:step,edits:changed,
                        vertices:Self.surface(key,terrain:terrain,spacing:step,edits:changed))
                }
                kept[key] = patch
                mesh.tiles += 1
                if Int(x*x+z*z)<=request.detail.ray*request.detail.ray {
                    mesh.traced.append(contentsOf:patch.vertices)
                } else {
                    mesh.distant.append(contentsOf:patch.vertices)
                }
            }
        }
        patches = kept
        return mesh
    }

    // Block terraces keep axis normals and the same world-space UV convention.
    // Perimeter skirts close the discontinuities between unequal sample pitches.
    static func surface(_ key: Tile,terrain: Terrain,spacing: Int,edits: [Cell:Block]) -> [V4] {
        let pitch = terrain.kind != .islands && edits.isEmpty ? 16 : spacing
        let width = 16/pitch
        let origin = Tile(key.x*16,key.y*16)
        var cells = [(Int,Block)]()
        for z in 0..<width {
            for x in 0..<width {
                let px = origin.x+Int32(x*pitch+pitch/2)
                let pz = origin.y+Int32(z*pitch+pitch/2)
                let (h,b,_) = terrain.column(px,pz)
                var top = terrain.kind == .islands ? max(h,terrain.sea) : h
                var block: Block = top==h ? b : .water
                while top>0, let edit = edits[Cell(px,Int32(top),pz)], edit == .air {
                    top -= 1; block = top>h ? .water : .earth
                }
                if let edit = edits[Cell(px,Int32(top),pz)], edit != .air { block = edit }
                cells.append((top+1,block))
            }
        }
        // Retain isolated structures above the coarse surface. Small details,
        // plants and optical devices remain exclusive to full meshes.
        for (p,b) in edits where b != .air && !b.plant && !b.shaped && tile(p)==key {
            let i = Int(p.x-origin.x)/pitch + Int(p.z-origin.y)/pitch*width
            let y = Int(p.y)+1
            if y>cells[i].0 || (y==cells[i].0 && b.rawValue>cells[i].1.rawValue) { cells[i] = (y,b) }
        }
        var data = [V4]()
        func quad(_ a: V3,_ du: V3,_ dv: V3,_ face: Int,_ b: Block) {
            let code = Float((1<<22)+Int(b.rawValue)*8+face)
            let q = V4(a,code), r = V4(a+du,code), s = V4(a+du+dv,code), t = V4(a+dv,code)
            data.append(contentsOf:[q,r,s,q,s,t])
        }
        let dx = V3(Float(pitch),0,0), dz = V3(0,0,Float(pitch))
        for z in 0..<width {
            for x in 0..<width {
                let (h,b) = cells[x+z*width]
                let p = V3(Float(origin.x)+Float(x*pitch),Float(h),Float(origin.y)+Float(z*pitch))
                quad(p,dx,dz,2,b)
                if terrain.kind != .islands && edits.isEmpty { continue }
                for side in 0..<4 {
                    let ax = x+(side==0 ? 1 : side==1 ? -1 : 0)
                    let az = z+(side==2 ? 1 : side==3 ? -1 : 0)
                    let perimeter = ax<0 || az<0 || ax>=width || az>=width
                    let below = perimeter ? 0 : cells[ax+az*width].0
                    guard below<h else { continue }
                    let start = side==0 ? p+dx : side==2 ? p+dz : p
                    let wall: Block = b == .water ? .basalt : b
                    quad(start,side<2 ? dz : dx,V3(0,Float(below-h),0),side<2 ? side : side+2,wall)
                }
                if b == .water {
                    quad(p-V3(0,4,0),dx,dz,2,.sand)
                }
            }
        }
        return data
    }
}
