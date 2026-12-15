import Foundation
import simd

enum Tool: String, Codable, CaseIterable {
    case hand = "Hand", pick = "Pickaxe", axe = "Axe", hoe = "Hoe"
}

enum Recipe: String, CaseIterable {
    case boards = "4 planks", pick = "Pickaxe", axe = "Axe", hoe = "Hoe"
    case chest = "Chest", furnace = "Furnace", bed = "Bed"
    case bread = "Bread", metal = "Polished steel", glass = "2 glass", lamp = "Lamp", mirror = "Mirror"
    var heated: Bool { self == .bread || self == .metal || self == .glass }
    var cost: [Block:Int] {
        switch self {
        case .boards: return [.bark:1]
        case .pick: return [.planks:4]
        case .axe,.hoe: return [.planks:3]
        case .chest: return [.planks:6]
        case .furnace: return [.basalt:6]
        case .bed: return [.planks:4,.wheat:2]
        case .bread: return [.wheat:2,.planks:1]
        case .metal: return [.ironOre:1,.coalOre:1]
        case .glass: return [.sand:2,.coalOre:1]
        case .lamp: return [.glass:1,.coalOre:1,.planks:1]
        case .mirror: return [.glass:1,.polishedSteel:1]
        }
    }
    var tool: Tool? {
        switch self { case .pick: return .pick; case .axe: return .axe; case .hoe: return .hoe; default: return nil }
    }
    var result: (Block,Int)? {
        switch self {
        case .boards: return (.planks,4)
        case .chest: return (.chest,1)
        case .furnace: return (.furnace,1)
        case .bed: return (.bed,1)
        case .metal: return (.polishedSteel,1)
        case .glass: return (.glass,2)
        case .lamp: return (.lamp,1)
        case .mirror: return (.mirror,1)
        default: return nil
        }
    }
}

struct Survival: Codable {
    var health: Float = 20, hunger: Float = 20, air: Float = 12
    var bag: [Block:Int] = [.bark:3,.seedling:5]
    var bread = 2
    var tool = Tool.hand
    var durability = [Tool:Int]()
    var chests = [Cell:[Block:Int]]()
    var crops = [Cell:Float]()
    var safe: Bool { health>6 && hunger>3 && air>=11.9 }
    func valid(_ edits: [Cell:Block]) -> Bool {
        func inventory(_ counts: [Block:Int]) -> Bool {
            counts.allSatisfy { $0.key != .air && (0...99999).contains($0.value) }
        }
        return (0...20).contains(health) && (0...20).contains(hunger) && (0...12).contains(air)
            && (0...99999).contains(bread) && inventory(bag)
            && (tool == .hand || durability[tool,default:0]>0)
            && durability.values.allSatisfy { (0...120).contains($0) }
            && chests.count<=512 && chests.allSatisfy { edits[$0.key] == .chest && inventory($0.value) }
            && crops.count<=256 && crops.allSatisfy { edits[$0.key] == .seedling && (0...90).contains($0.value) }
    }
    mutating func add(_ b: Block,_ n: Int = 1) {
        guard b != .air else { return }
        bag[b] = min(99999,bag[b,default:0]+n)
    }
    mutating func use(_ b: Block) -> Bool {
        guard bag[b,default:0]>0 else { return false }
        bag[b,default:0] -= 1
        return true
    }
    func canMake(_ recipe: Recipe,at furnace: Bool) -> Bool {
        if recipe.heated && !furnace { return false }
        if let tool = recipe.tool,durability[tool,default:0]>0 { return false }
        if let output = recipe.result,bag[output.0,default:0]+output.1>99999 { return false }
        if recipe == .bread && bread>=99999 { return false }
        return recipe.cost.allSatisfy { bag[$0.key,default:0]>=$0.value }
    }
    @discardableResult mutating func make(_ recipe: Recipe,at furnace: Bool) -> Bool {
        guard canMake(recipe,at:furnace) else { return false }
        for (b,n) in recipe.cost { bag[b,default:0] -= n }
        if let new = recipe.tool { tool = new; durability[new] = 60 }
        if let output = recipe.result { add(output.0,output.1) }
        if recipe == .bread { bread += 1 }
        return true
    }
    mutating func wear() {
        guard tool != .hand else { return }
        durability[tool] = max(0,durability[tool,default:0]-1)
        if durability[tool]==0 { tool = .hand }
    }
    mutating func mine(_ b: Block,at p: Cell) -> String? {
        if b == .water || b == .air { return "Water needs an outlet" }
        if b == .chest && chests[p]?.values.contains(where:{ $0>0 })==true { return "Empty the chest before mining" }
        if [.basalt,.ironOre,.coalOre,.crystal,.furnace,.polishedSteel,.copper].contains(b) {
            guard tool == .pick else { return "Equip a pickaxe" }
            wear()
        }
        if b == .bark && tool == .axe { add(.bark); wear() }
        if b == .wheat { add(.seedling,2) }
        add(b == .grass ? .seedling : b == .tilledSoil ? .earth : b)
        chests[p] = nil; crops[p] = nil
        hunger = max(0,hunger-0.045)
        return nil
    }
    mutating func transfer(_ b: Block,at p: Cell,deposit: Bool) {
        if deposit {
            guard chests[p] != nil || chests.count<512, (chests[p]?[b] ?? 0)<99999, use(b) else { return }
            chests[p,default:[:]][b,default:0] += 1
        } else if (chests[p]?[b] ?? 0)>0 && bag[b,default:0]<99999 {
            chests[p]?[b,default:0] -= 1
            add(b)
        }
    }
    mutating func eat() {
        guard hunger<20 else { return }
        if bread>0 { bread -= 1; hunger = min(20,hunger+7) }
        else if use(.wheat) { hunger = min(20,hunger+2) }
    }
    mutating func tick(_ dt: Float,underwater: Bool,running: Bool,impact: Float) {
        hunger = max(0,hunger-dt*(running ? 0.048 : 0.012))
        air = limited(air+dt*(underwater ? -1 : 5),0,12)
        if air<=0 { health -= dt*3 }
        if hunger<=0 { health -= dt*0.3 }
        else if hunger>16 && !underwater { health += dt*0.25 }
        health = limited(health-max(0,impact-12)*0.95,0,20)
    }
}

extension World {
    var station: Cell? {
        guard let t = save.player.target(read),chunks[tile(t.hit)] != nil else { return nil }
        return t.hit
    }
    func sleep() {
        guard let p = station,read(p) == .bed,save.time>=450,save.survival != nil else { return }
        save.climate?.lunarDay += Double(900-save.time)/900
        save.time = 8
        save.survival?.health = 20
    }
    func tend(_ dt: Float) {
        guard let crops = save.survival?.crops,!crops.isEmpty else { return }
        for (p,age) in crops where chunks[tile(p)] != nil {
            let soil = p &- Cell(0,1,0)
            if read(p) != .seedling || read(soil) != .tilledSoil {
                save.survival?.crops[p] = nil
                if read(p) == .seedling { change(p,.air); save.survival?.add(.seedling) }
                continue
            }
            let wet = (save.climate?.rain ?? 0)>0.2 || [Cell(1,0,0),Cell(-1,0,0),Cell(0,0,1),Cell(0,0,-1)].contains { read(soil &+ $0) == .water }
            let next = age+dt*(wet ? 2 : 1)
            if next>=60 {
                save.survival?.crops[p] = nil
                change(p,.wheat)
            } else { save.survival?.crops[p] = next }
        }
    }
    func respawn() {
        let start = save.terrain.column(0,6).0
        var p = save.player
        p.position = V3(0.5,Float(start+1),6.5)
        while p.position.y<256 && chunks[.zero] != nil && p.blocked(p.position,1.8,read) { p.position.y += 1 }
        p.velocity = 0; p.flying = false; p.grounded = false
        save.player = p
        save.survival?.health = 20; save.survival?.hunger = 14; save.survival?.air = 12
        message = "Recovered at spawn"
    }
}
