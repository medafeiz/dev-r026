import SwiftUI

struct LampPanel: View {
    let game: Game
    let world: World
    let position: Cell
    @State private var lamp: LampSettings
    init(game: Game,world: World,position: Cell) {
        self.game = game
        self.world = world
        self.position = position
        _lamp = State(initialValue:world.save.lamps?[position] ?? LampSettings(world.read(position)))
    }
    var body: some View {
        HStack(spacing:20) {
            VStack(spacing:12) {
                Image(systemName:"lightbulb.fill").font(.system(size:50))
                    .foregroundStyle(Color(red:Double(lamp.color.x),green:Double(lamp.color.y),blue:Double(lamp.color.z)))
                Text(world.read(position).name).font(.headline)
                Button("Apply & resume") {
                    world.tune(position,lamp)
                    game.saveWorld()
                    game.resume()
                }.buttonStyle(.borderedProminent)
            }
            Form {
                slider("Red",$lamp.color.x,0...1)
                slider("Green",$lamp.color.y,0...1)
                slider("Blue",$lamp.color.z,0...1)
                slider("Radiance",$lamp.power,0...32)
                if world.read(position) != .rgbLamp {
                    slider("Heading °",$lamp.yaw,-180...180)
                    slider("Elevation °",$lamp.pitch,-90...90)
                    slider("Cone °",$lamp.cone,4...150)
                    Button("Match view direction") {
                        let p = world.save.player
                        lamp.yaw = atan2(sin(p.yaw),cos(p.yaw))*180/Float.pi
                        lamp.pitch = p.pitch*180/Float.pi
                    }
                }
            }.scrollContentBackground(.hidden)
        }
    }
    func slider(_ title: String,_ value: Binding<Float>,_ range: ClosedRange<Float>) -> some View {
        HStack {
            Text(title).frame(width:105,alignment:.leading)
            Slider(value:value,in:range)
            Text(value.wrappedValue,format:.number.precision(.fractionLength(2))).monospacedDigit()
                .frame(width:70,alignment:.trailing)
        }
    }
}
