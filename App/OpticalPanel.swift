import SwiftUI

struct OpticalPanel: View {
    let game: Game
    let world: World
    let position: Cell
    @State private var angle: Float
    @State private var report = OpticalBench.Report()
    @State private var zoom = false
    init(game: Game,world: World,position: Cell) {
        self.game = game; self.world = world; self.position = position
        _angle = State(initialValue:world.save.angles?[position] ?? 0)
    }
    var body: some View {
        let block = world.read(position)
        let selected = report.samples.filter { $0.sensor == position || $0.surfaces.contains(position) }
        HStack(spacing:16) {
            VStack(alignment:.leading) {
                HStack {
                    Text("Optical paths · top view").font(.headline)
                    Spacer()
                    Button(zoom ? "Wide" : "Detail") { zoom.toggle() }
                }
                diagram(selected).frame(minHeight:136)
                Text("\(selected.count) RGB rays · \(selected.reduce(0) { $0+$1.internalReflections }) internal reflections")
                    .font(.footnote.monospacedDigit())
            }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text(block.name).font(.title2.bold())
                    if block == .sensor {
                        let power = report.reading(position)
                        Text("Relative linear power")
                        ForEach(0..<3,id:\.self) { i in
                            HStack {
                                Circle().fill([Color.red,.green,.blue][i]).frame(width:10)
                                Text(power[i],format:.number.precision(.fractionLength(3))).monospacedDigit()
                            }
                        }
                    } else {
                        Text("Rotation \(Int(angle))°")
                        Slider(value:$angle,in:-180...180,step:1,onEditingChanged:{ editing in
                            if !editing { update() }
                        })
                        Button("Apply & resume") {
                            world.rotate(position,angle)
                            game.saveWorld(); game.resume()
                        }.buttonStyle(.borderedProminent)
                    }
                    Text("Five paths per beam or spot, each traced in red, green and blue. The inspector follows up to 12 nearby sources for 32 blocks and 16 interfaces.")
                        .font(.caption).foregroundStyle(.secondary)
                    if selected.isEmpty { Text("No sampled light hits this instrument.").font(.caption) }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxWidth:276)
        }.onAppear { update() }
    }
    func update() { report = world.inspectOptics(at:position,angle:angle) }
    func diagram(_ samples: [OpticalBench.PathSample]) -> some View {
        Canvas { context,size in
            let s = min(size.width,size.height)/(zoom ? 1.7 : 8)
            let c = CGPoint(x:size.width/2,y:size.height/2)
            func project(_ p: V3) -> CGPoint {
                CGPoint(x:c.x+CGFloat(p.x-Float(position.x)-0.5)*s,
                        y:c.y+CGFloat(p.z-Float(position.z)-0.5)*s)
            }
            let box = CGRect(x:c.x-s/2,y:c.y-s/2,width:s,height:s)
            context.stroke(Path(box),with:.color(.white.opacity(0.3)))
            if world.read(position).shaped {
                let shape = OpticalShape(world.read(position),at:position,degrees:angle)
                var surfaces = Path()
                for f in shape.facets {
                    surfaces.move(to:project(f.a))
                    surfaces.addLine(to:project(f.b)); surfaces.addLine(to:project(f.c))
                    surfaces.closeSubpath()
                }
                context.stroke(surfaces,with:.color(.white.opacity(0.28)),lineWidth:0.6)
            }
            context.blendMode = .plusLighter
            for sample in samples where sample.power>0 {
                var path = Path()
                path.addLines(sample.points.map(project))
                let tint = [Color.red,.green,.blue][sample.channel]
                context.stroke(path,with:.color(tint.opacity(0.77)),lineWidth:1.4)
            }
        }.background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:14)).clipped()
    }
}
