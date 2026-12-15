import SwiftUI

/// Static, resolution-independent title art. No world, GPU scene or timer
/// is started to display the launcher.
struct WorldBackdrop: View {
    var body: some View {
        Canvas(opaque:true) { context, size in
            let w = size.width, h = size.height
            let step = max(2,(w/210).rounded())
            let sun = CGPoint(x:w*0.435,y:h*0.36)
            let horizon = h*0.63
            func tint(_ hex: Int) -> Color {
                Color(red:Double((hex>>16)&255)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255)
            }
            func rect(_ x: CGFloat,_ y: CGFloat,_ width: CGFloat,_ height: CGFloat,_ color: Color) {
                context.fill(Path(CGRect(x:x,y:y,width:width,height:height)),with:.color(color))
            }
            let canvas = Path(CGRect(origin:.zero,size:size))
            context.fill(canvas,with:.linearGradient(Gradient(colors:[
                tint(0x08192e),tint(0x28697b),tint(0xffb37f),tint(0x307285),tint(0x091d2b)
            ]),startPoint:.zero,endPoint:CGPoint(x:0,y:h)))
            context.fill(canvas,with:.radialGradient(Gradient(colors:[
                tint(0xfff4b7),tint(0xffb083).opacity(0.85),tint(0xff987b).opacity(0.3),.clear
            ]),center:sun,startRadius:0,endRadius:h*0.45))
            var state: UInt32 = 0x414c5048
            func noise() -> CGFloat {
                state = state &* 1664525 &+ 1013904223
                return CGFloat(state>>8)/16777216
            }
            for _ in 0..<105 {
                let y = noise()
                rect(noise()*w,y*h*0.32,1.3,1.3,.white.opacity(Double(1-y)*0.7))
            }
            let r = h*0.048
            rect(sun.x-r,sun.y-r,2*r,2*r,tint(0xfffbd5))
            for _ in 0..<22 {
                let x = noise()*w, y = (0.18+noise()*0.27)*h
                rect(x,y,step*(3+noise()*16),step*0.6,tint(0xffdfa6).opacity(0.37))
            }
            // Terraced ridgelines above the lake, fading toward the sun.
            for (layer,hex) in [0x8e7a82,0x486377,0x214558,0x103343].enumerated() {
                let k = CGFloat(layer)
                var jitter: CGFloat = 0
                for x in stride(from:CGFloat.zero,to:w,by:step) {
                    let u = x/w
                    jitter = jitter*0.83+(noise()-0.5)*step*2
                    let mountain = abs(sin(11*u+k*1.6)+0.45*cos(27*u-k*0.85))
                    let edge = min(1,abs(u-0.435)*4)
                    let y = h*(0.48+0.048*k-edge*(0.1+0.12*mountain))
                    let top = min(horizon,((y+jitter)/step).rounded()*step)
                    rect(x,top,step+0.5,horizon-top+1,tint(hex))
                }
            }
            for _ in 0..<320 {
                let v = noise(), x = noise()*w
                let warm = abs(x-sun.x)<w*(0.02+0.12*v)*noise()
                rect(x,horizon+v*h*0.37,step*(1+noise()*6),step*0.4,
                     warm ? tint(0xffdea5).opacity(0.78) : tint(0x99edeb).opacity(0.26))
            }
            for x in stride(from:CGFloat.zero,to:w,by:step*4) {
                let edge = abs(x/w-0.46)
                guard edge>0.2 else { continue }
                let base = (1.17-edge)*h
                let tree = (0.2+noise()*0.8)*h*edge
                let shade = tint(0x081c2b)
                rect(x,base,step*4+1,h,shade)
                rect(x,base-tree,step,tree+2,shade)
                for i in 1...6 {
                    let span = CGFloat(i)*tree*0.032
                    rect(x-span,base-tree+CGFloat(i)*tree*0.11,span*2+step,tree*0.13,shade)
                }
            }
            context.fill(canvas,with:.linearGradient(Gradient(colors:[
                tint(0x061420).opacity(0.9),tint(0x07182a).opacity(0.58),.clear,tint(0x061420).opacity(0.38)
            ]),startPoint:.zero,endPoint:CGPoint(x:w*0.68,y:0)))
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}
