import Foundation
import simd

enum Weather: String, CaseIterable, Codable {
    case clear = "Clear", cloudy = "Cloudy", rain = "Rain", storm = "Thunderstorm"
}

struct Climate: Codable {
    var frozen = false
    var elapsed: Double = 0
    var lunarDay: Double = 3.3
    var weather = Weather.clear
    var automatic = true
    var local = true
    var wetness: Float = 0
    var coverage: Float = 0.3
    var rain: Float = 0
    var fog: Float = 0
    var visibleDiameter: Float = 2.6
    var valid: Bool {
        (0...1e9).contains(elapsed) && (0...1e9).contains(lunarDay) &&
        [wetness,coverage,rain,fog].allSatisfy { (0...1).contains($0) } && (0.53...4).contains(visibleDiameter)
    }
    var phase: Double {
        get { lunarDay.truncatingRemainder(dividingBy:8)/8 }
        set { lunarDay = floor(lunarDay/8)*8+newValue*8 }
    }
    mutating func tick(_ dt: Float,terrain: Terrain,at position: V3) {
        let prior = Int(elapsed/120)
        elapsed += Double(dt)
        if !frozen { lunarDay += Double(dt)/900 }
        let interval = Int(elapsed/120)
        if automatic && prior != interval {
            switch terrain.hash(Int32(interval),0,72)%12 {
            case 0: weather = .storm
            case 1...3: weather = .rain
            case 4...6: weather = .cloudy
            default: weather = .clear
            }
        }
        let x = Int32(position.x)+Int32(elapsed.truncatingRemainder(dividingBy:65536)*1.6)
        let strength = local ? limited(terrain.noise(x,Int32(position.z),120,91)*1.8-0.16,0.12,1) : 1
        let storm = weather == .storm
        let goal: Float = weather == .clear ? 0.27 : weather == .cloudy ? 0.63 : storm ? 0.97 : 0.81
        let rainTarget: Float = storm ? strength : weather == .rain ? strength*0.7 : 0
        rain += (rainTarget-rain)*min(1,dt*0.6)
        coverage += (goal-coverage)*min(1,dt*0.22)
        wetness = limited(wetness+dt*(rain*0.17-(1-rain)*0.012),0,1)
    }
    var flash: Float {
        guard weather == .storm else { return 0 }
        let t = Float(elapsed.truncatingRemainder(dividingBy:17))
        return rain*max(0,1-abs(t-3)*6,0.65-abs(t-3.32)*8)
    }
}

/// Tilted sky orbit keeps a stable light basis even at local noon.
/// The moon orbits in eight game days, with separate nodal precession.
struct Celestial {
    let solar, moon, key: V3
    let day, illuminated, sunlight, moonlight, radiance, solarCover, lunarCover: Float
    init(_ time: Float,_ climate: Climate) {
        let angle = time*(2*Float.pi/900)
        let inclination: Float = 0.31
        let up = V3(0,cos(inclination),sin(inclination))
        let pole = V3(0,-sin(inclination),cos(inclination))
        func orbit(_ a: Float) -> V3 { V3(cos(a),0,0)+up*sin(a) }
        let s = orbit(angle)
        let phase = Float(climate.phase)*2*Float.pi
        let offset = Float(sin(climate.lunarDay*Double.pi/12))*0.085
        let m = simd_normalize(orbit(angle-phase)+pole*offset)
        solar = s; moon = m
        day = limited((s.y+0.12)*5,0,1)
        illuminated = limited((1-simd_dot(m,s))*0.5,0,1)
        let radius = climate.visibleDiameter*Float.pi/360
        func overlap(_ distance: Float,_ r: Float) -> Float {
            let x = limited(distance/(2*r),0,1)
            return 2*(acos(x)-x*sqrt(1-x*x))/Float.pi
        }
        solarCover = overlap(simd_length(s-m),radius)
        lunarCover = overlap(simd_length(s+m),radius*1.5)
        sunlight = 5.6*limited(s.y*9,0,1)*(1-solarCover)
        moonlight = 0.012*limited(m.y*8,0,1)*illuminated*(1-0.93*lunarCover)
        key = sunlight >= moonlight ? s : m
        radiance = max(sunlight,moonlight)
    }
}
