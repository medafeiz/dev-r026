import SwiftUI

struct LookLibrary: View {
    @ObservedObject var game: Game
    @State private var name = ""
    @State private var rename: UUID?
    @State private var replace: NamedLook?
    @State private var remove: NamedLook?
    @State private var problem = ""
    var body: some View {
        DisclosureGroup("My graphics presets") {
            HStack {
                TextField("Preset name",text:$name)
                Button(rename == nil ? "Save new" : "Rename") {
                    let options = game.looks.items.first(where:{ $0.id == rename })?.options ?? game.options
                    if game.looks.save(name,options,overwriting:rename) {
                        name = ""; rename = nil; problem = ""
                    } else { problem = "Choose a unique name. Maximum 64 presets." }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                if rename != nil { Button("Cancel") { rename = nil; name = "" } }
            }.buttonStyle(.bordered)
            if !problem.isEmpty { Text(problem).foregroundStyle(.yellow) }
            ForEach(game.looks.items) { item in
                HStack {
                    Button(item.name) { game.options = game.options.applyingGraphics(item.options) }
                    Spacer()
                    Text("\(item.options.output)p · \(item.options.quality.rawValue)").font(.caption)
                    Menu {
                        Button("Load") { game.options = game.options.applyingGraphics(item.options) }
                        Button("Rename") { rename = item.id; name = item.name }
                        Button("Duplicate") { game.looks.duplicate(item) }.disabled(game.looks.items.count>=64)
                        Button("Overwrite",role:.destructive) { replace = item }
                        Button("Delete",role:.destructive) { remove = item }
                    } label: { Image(systemName:"ellipsis.circle").frame(width:44,height:44) }
                }.buttonStyle(.borderless)
            }
        }
        .confirmationDialog("Overwrite preset?",isPresented:Binding(get:{ replace != nil },set:{ if !$0 { replace = nil } }),presenting:replace) { item in
            Button("Overwrite "+item.name,role:.destructive) {
                game.looks.save(item.name,game.options,overwriting:item.id)
            }
        }
        .confirmationDialog("Delete preset?",isPresented:Binding(get:{ remove != nil },set:{ if !$0 { remove = nil } }),presenting:remove) { item in
            Button("Delete "+item.name,role:.destructive) {
                game.looks.remove(item.id)
                if rename == item.id { rename = nil; name = "" }
            }
        }
    }
}

struct HUDSettings: View {
    @ObservedObject var game: Game
    @State private var widget = Widget.move
    var body: some View {
        DisclosureGroup("HUD layout") {
            Picker("Control",selection:$widget) {
                ForEach(Widget.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            Toggle("Visible",isOn:$game.hud[widget].visible)
            if !game.hud[.pause].visible { Text("Double-tap the look area to pause.").font(.caption) }
            setting("Horizontal",$game.hud[widget].x,0...1)
            setting("Vertical",$game.hud[widget].y,0...1)
            setting("Size",$game.hud[widget].scale,0.6...1.8)
            setting("Opacity",$game.hud[widget].alpha,0.15...1)
            setting("Block edge",Binding(get:{game.hud.outlineOpacity ?? 0.35},
                set:{game.hud.outlineOpacity = $0}),0...1)
            HStack {
                Button("Reset control") { game.hud[widget] = widget.initial }
                Button("Reset layout") { game.hud = HUDLayout() }
            }.buttonStyle(.bordered)
        }
    }
    private func setting(_ title: String,_ value: Binding<Double>,_ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width:100,alignment:.leading)
            Slider(value:value,in:range)
            Text(value.wrappedValue,format:.percent.precision(.fractionLength(0))).frame(width:56)
        }
    }
}
