import SwiftUI

struct SurvivalPanel: View {
    @ObservedObject var game: Game
    let world: World
    @State private var tab = 0
    private var life: Survival { world.save.survival ?? Survival() }
    private var station: Block { world.station.map(world.read) ?? .air }
    private func update(_ action: (inout Survival)->Void) {
        guard var state = world.save.survival else { return }
        action(&state)
        world.save.survival = state
        game.objectWillChange.send()
    }
    var body: some View {
        VStack {
            HStack {
                Picker("Kit",selection:$tab) {
                    Text("Items").tag(0)
                    Text("Craft").tag(1)
                    Text("Furnace").tag(2)
                    Text("Storage").tag(3)
                }.pickerStyle(.segmented)
                Text("Food \(Int(ceil(life.hunger)))/20").font(.caption)
                Button("Eat · \(life.bread) bread") { update { $0.eat() } }
                    .disabled(life.hunger>=20 || (life.bread==0 && life.bag[.wheat,default:0]==0))
            }
            ScrollView {
                switch tab {
                case 0: items
                case 1,2: recipes
                default: storage
                }
            }
        }
    }
    private var items: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                ForEach(Tool.allCases,id:\.self) { tool in
                    if tool == .hand || life.durability[tool,default:0]>0 {
                        Button {
                            update { $0.tool = tool }
                        } label: {
                            Text(tool.rawValue+(tool == .hand ? "" : " · \(life.durability[tool,default:0])"))
                        }.tint(tool==life.tool ? .yellow : .mint)
                    }
                }
                if station == .bed {
                    Button("Sleep until dawn") { world.sleep(); game.resume() }.disabled(world.save.time<450)
                }
            }
            if let herd = world.save.fauna, let pair = herd.pair(near:world.save.player.position) {
                Button("Breed \(herd.animals[pair.0].kind.rawValue) pair · 2 wheat") {
                    var group = herd
                    update { state in
                        if group.breed(near:world.save.player.position,life:&state) {
                            world.save.fauna = group
                        }
                    }
                }.disabled(life.bag[.wheat,default:0]<2)
            }
            Text("Select a block for slot \(world.save.player.slot+1). Use the hoe on grass or soil, then plant seedlings. Water nearby speeds growth. Aim at a bed at night to sleep.")
                .font(.footnote).foregroundStyle(.secondary)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:112))]) {
                ForEach(Block.allCases,id:\.self) { b in
                    if life.bag[b,default:0]>0 {
                        Button {
                            let slot = world.save.player.slot
                            world.save.player.slots[slot] = b
                            game.resume()
                        } label: {
                            VStack {
                                Image(systemName:"cube.fill").foregroundStyle(b.tint)
                                Text("\(b.name) × \(life.bag[b,default:0])").font(.caption)
                            }.frame(maxWidth:.infinity,minHeight:44)
                        }.disabled(b == .wheat)
                    }
                }
            }
        }
    }
    private var recipes: some View {
        VStack(alignment:.leading,spacing:6) {
            if tab==2 && station != .furnace {
                Text("Place a furnace, aim at it and reopen your inventory to cook or smelt.").font(.callout)
            }
            ForEach(Recipe.allCases.filter { $0.heated == (tab==2) },id:\.self) { recipe in
                HStack {
                    Text(recipe.rawValue).frame(width:140,alignment:.leading)
                    Text(recipe.cost.keys.sorted { $0.rawValue<$1.rawValue }.map {
                        "\($0.name) \(life.bag[$0,default:0])/\(recipe.cost[$0,default:0])"
                    }.joined(separator:" · ")).font(.caption)
                    Spacer()
                    Button(recipe.heated ? "Heat" : "Make") {
                        let hot = station == .furnace
                        update { _ = $0.make(recipe,at:hot) }
                    }.disabled(!life.canMake(recipe,at:station == .furnace))
                }
            }
        }
    }
    @ViewBuilder private var storage: some View {
        if let p = world.station,station == .chest {
            ForEach(Block.allCases,id:\.self) { b in
                let stored = life.chests[p]?[b] ?? 0
                let count = life.bag[b,default:0]
                if count>0 || stored>0 {
                    HStack {
                        Text(b.name); Spacer()
                        Button("Store · \(count) held") { update { $0.transfer(b,at:p,deposit:true) } }.disabled(count==0)
                        Button("Take · \(stored) stored") { update { $0.transfer(b,at:p,deposit:false) } }.disabled(stored==0)
                    }
                }
            }
        } else { Text("Aim at a chest and reopen your inventory to move items.") }
    }
}
