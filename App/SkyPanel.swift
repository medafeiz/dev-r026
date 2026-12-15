import SwiftUI

struct SkyPanel: View {
    let game: Game
    let world: World
    @State private var time: Float
    @State private var sky: Climate
    init(game: Game,world: World) {
        self.game = game
        self.world = world
        _time = State(initialValue:world.save.time)
        _sky = State(initialValue:world.save.climate ?? Climate())
    }
    var body: some View {
        Form {
            Section("Day and night") {
                Toggle("Freeze celestial time",isOn:$sky.frozen)
                HStack {
                    Button("Sunrise") { time = 0 }
                    Button("Noon") { time = 225 }
                    Button("Sunset") { time = 450 }
                    Button("Midnight") { time = 675 }
                }.buttonStyle(.bordered)
                Text("Solar angle  \(time*0.4,specifier:"%.1f")°")
                Slider(value:$time,in:0...900)
                Text("Apparent solar diameter  \(sky.visibleDiameter,specifier:"%.2f")°")
                Slider(value:$sky.visibleDiameter,in:0.53...4)
                Text("Lunar cycle  \(sky.phase*100,specifier:"%.0f")%")
                Slider(value:$sky.phase,in:0...0.999)
                HStack {
                    Button("Solar eclipse") { time = 225; sky.lunarDay = 0 }
                    Button("Lunar eclipse") { time = 675; sky.lunarDay = 12 }
                }.buttonStyle(.bordered)
            }
            Section("Weather") {
                Toggle("Automatic weather cycle",isOn:$sky.automatic)
                Picker("Conditions",selection:$sky.weather) {
                    ForEach(Weather.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Local rain intensity",isOn:$sky.local)
                Text("Fog density")
                Slider(value:$sky.fog,in:0...1)
            }
        }.scrollContentBackground(.hidden).buttonStyle(.automatic)
        Button("Apply & resume") {
            world.save.time = time
            world.save.climate = sky
            game.saveWorld()
            game.resume()
        }.buttonStyle(.borderedProminent)
    }
}
