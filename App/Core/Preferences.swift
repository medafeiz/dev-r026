import Foundation

struct NamedLook: Codable, Identifiable {
    let id: UUID
    var name: String
    var options: Options
}

struct Looks: Codable {
    var version = 1
    private(set) var items = [NamedLook]()
    static func restore(_ data: Data?) -> Looks {
        guard let data, var library = try? JSONDecoder().decode(Looks.self,from:data),
              library.version==1, library.items.count<=64 else { return Looks() }
        var ids = Set<UUID>()
        library.items = library.items.compactMap { entry -> NamedLook? in
            var item = entry
            guard ids.insert(item.id).inserted, !item.name.isEmpty, item.name.count<=40,
                  let bytes = try? JSONEncoder().encode(item.options) else { return nil }
            item.options.migrateTransport()
            return Options.restore(bytes) == item.options ? item : nil
        }
        return library
    }
    @discardableResult mutating func save(_ title: String,_ options: Options,overwriting id: UUID? = nil) -> Bool {
        let name = String(title.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, !items.contains(where:{ $0.id != id && $0.name.lowercased()==name.lowercased() }) else { return false }
        var copy = options
        copy.preset = .custom
        if let id {
            guard let i = items.firstIndex(where:{ $0.id==id }) else { return false }
            items[i].options = copy; items[i].name = name
        } else {
            guard items.count<64 else { return false }
            items.append(NamedLook(id:UUID(),name:name,options:copy))
        }
        return true
    }
    mutating func duplicate(_ item: NamedLook) {
        for i in 1...64 {
            if save(String(item.name.prefix(30))+" copy "+String(i),item.options) { break }
        }
    }
    mutating func remove(_ id: UUID) { items.removeAll { $0.id==id } }
}

extension Options {
    func applyingGraphics(_ other: Options) -> Options {
        var new = other
        new.size = size; new.left = left; new.sound = sound
        new.fov = fov; new.debug = debug; new.sensitivity = sensitivity
        return new
    }
}

struct Placement: Codable, Equatable {
    var x: Double
    var y: Double
    var scale: Double = 1
    var alpha: Double = 1
    var visible = true
    var valid: Bool {
        (0...1).contains(x) && (0...1).contains(y) && (0.6...1.8).contains(scale) && (0.15...1).contains(alpha)
    }
}

enum Widget: String, CaseIterable, Codable {
    case pause, view, flight, sprint, inventory, held, meters, move, jump, crouch, place, mine, slots, crosshair, diagnostics
    var initial: Placement {
        switch self {
        case .pause: return Placement(x:0.035,y:0.08)
        case .view: return Placement(x:0.105,y:0.08)
        case .flight: return Placement(x:0.175,y:0.08)
        case .sprint: return Placement(x:0.245,y:0.08)
        case .inventory: return Placement(x:0.965,y:0.08)
        case .held: return Placement(x:0.82,y:0.08)
        case .meters: return Placement(x:0.50,y:0.08)
        case .move: return Placement(x:0.09,y:0.71)
        case .jump: return Placement(x:0.96,y:0.62)
        case .crouch: return Placement(x:0.96,y:0.79)
        case .place: return Placement(x:0.882,y:0.79)
        case .mine: return Placement(x:0.882,y:0.62)
        case .slots: return Placement(x:0.5,y:0.94)
        case .crosshair: return Placement(x:0.5,y:0.5,alpha:0.60)
        case .diagnostics: return Placement(x:0.27,y:0.35)
        }
    }
    var mirror: Bool { [.move,.jump,.crouch,.place,.mine].contains(self) }
}

/// HUD and interaction rays use the same unjittered, full drawable coordinates.
struct Reticle {
    let center: SIMD2<Float>
    let offset: SIMD2<Float>
    init(_ spec: Placement,width: Float,height: Float,fov: Float) {
        let w = max(1,width), h = max(1,height)
        let radius = min(6*Float(spec.scale),w/2,h/2)
        let x = limited(Float(spec.x)*w,radius,w-radius)
        let y = limited(Float(spec.y)*h,radius,h-radius)
        center = SIMD2(x,y)
        offset = SIMD2(x-w/2,h/2-y)*(2*tan(fov*Float.pi/360)/w)
    }
}

struct HUDLayout: Codable {
    private var placements = [Widget:Placement]()
    var outlineOpacity: Double?
    subscript(_ id: Widget) -> Placement {
        get { placements[id] ?? id.initial }
        set { if newValue.valid { placements[id] = newValue } }
    }
    static func restore(_ data: Data?) -> HUDLayout {
        guard let data,let layout = try? JSONDecoder().decode(HUDLayout.self,from:data),
              (0...1).contains(layout.outlineOpacity ?? 0.35),
              layout.placements.values.allSatisfy(\.valid) else { return HUDLayout() }
        return layout
    }
}
