import Foundation
import ImageIO

struct PackError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct TileImage {
    let width: Int
    let pixels: [UInt8]
    var frames: Int { pixels.count/(width*width*4) }
    init(constant: [UInt8]) {
        width = 1
        pixels = constant
    }
    private static func validate(_ w: Int,_ h: Int) throws {
        guard w>0, h>0, min(w,h)<=256, max(w,h)<=8192,
              max(w,h)%min(w,h)==0, max(w,h)/min(w,h)<=128, w*h<=2_097_152 else {
            throw PackError("Expected a square tile up to 256 px or an aligned strip up to 128 frames and 2 megapixels.")
        }
    }
    init(_ data: Data,tga: Bool = false,dataMap: Bool = false) throws {
        if tga {
            let decoded = try Self.targa(data)
            width = decoded.0
            pixels = decoded.1
            return
        }
        guard data.starts(with:[137,80,78,71,13,10,26,10]),
              let src = CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetCount(src)==1,
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { throw PackError("Invalid PNG metadata.") }
        try Self.validate(w,h)
        guard let image = CGImageSourceCreateImageAtIndex(src,0,nil), image.width==w, image.height==h else {
            throw PackError("Invalid PNG data.")
        }
        // Numerical maps must bypass color management and premultiplication.
        // In particular an unused zero alpha must not zero the MER channels.
        if dataMap, let raw = try Self.rgbaData(data,w,h) ?? Self.dataChannels(image) {
            width = min(w,h)
            pixels = Self.stack(raw,w,h)
            return
        }
        let space = dataMap ? CGColorSpaceCreateDeviceRGB() : CGColorSpace(name:CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating:0,count:w*h*4)
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            return true
        }
        guard ok else { throw PackError("PNG decode failed.") }
        for i in stride(from:0,to:bytes.count,by:4) where bytes[i+3] > 0 && bytes[i+3] < 255 {
            for j in 0..<3 { bytes[i+j] = UInt8(clamping:Int(bytes[i+j])*255/Int(bytes[i+3])) }
        }
        width = min(w,h)
        pixels = Self.stack(bytes,w,h)
    }
    private static func dataChannels(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height, stride = image.bytesPerRow
        let order = image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        let n = image.bitsPerPixel/8
        guard image.bitsPerComponent==8, order==0 || order==CGBitmapInfo.byteOrder32Big.rawValue,
              stride>=w*n, let data = image.dataProvider?.data, CFDataGetLength(data)>=stride*h,
              let src = CFDataGetBytePtr(data) else { return nil }
        let rgb = image.colorSpace?.model == .rgb
        let gray = image.colorSpace?.model == .monochrome
        let alpha = image.alphaInfo
        guard (rgb && ((n==3 && alpha == .none) || (n==4 && (alpha == .last || alpha == .noneSkipLast)))) ||
              (gray && ((n==1 && alpha == .none) || (n==2 && alpha == .last))) else { return nil }
        var result = [UInt8](repeating:255,count:w*h*4)
        for y in 0..<h {
            for x in 0..<w {
                let i = y*stride+x*n, j = (y*w+x)*4
                result[j] = src[i]
                result[j+1] = src[gray ? i : i+1]
                result[j+2] = src[gray ? i : i+2]
                if alpha == .last { result[j+3] = src[i+n-1] }
            }
        }
        return result
    }
    private static func stack(_ rgba: [UInt8],_ w: Int,_ h: Int) -> [UInt8] {
        guard w>h else { return rgba }
        var result = [UInt8]()
        result.reserveCapacity(rgba.count)
        for frame in 0..<(w/h) {
            for row in 0..<h {
                let i = (row*w+frame*h)*4
                result.append(contentsOf:rgba[i..<i+h*4])
            }
        }
        return result
    }
    private static func targa(_ data: Data) throws -> (Int,[UInt8]) {
        let b = Array(data)
        let bad = PackError("Expected a valid raw or RLE TGA in 8-bit gray, 24-bit BGR or 32-bit BGRA.")
        guard b.count>=18, b[1]==0, b[17]&0xc0==0 else { throw bad }
        let type = b[2], size = Int(b[16])/8
        guard ([2,10].contains(type) && [24,32].contains(b[16])) ||
              ([3,11].contains(type) && b[16]==8) else { throw bad }
        let w = Int(b[12])+Int(b[13])*256, h = Int(b[14])+Int(b[15])*256
        try validate(w,h)
        var rgba = [UInt8](repeating:255,count:w*h*4)
        var cursor = 18+Int(b[0]), index = 0
        while index<w*h {
            var count = 1, repeated = false
            if type>8 {
                guard cursor<b.count else { throw bad }
                count = Int(b[cursor]&127)+1
                repeated = b[cursor]&128 != 0
                cursor += 1
            }
            let length = (repeated ? 1 : count)*size
            guard cursor+length<=b.count, index+count<=w*h else { throw bad }
            for j in 0..<count {
                let src = cursor+(repeated ? 0 : j*size)
                let x = b[17]&16==0 ? index%w : w-1-index%w
                let y = b[17]&32 != 0 ? index/w : h-1-index/w
                let dst = 4*(y*w+x)
                for c in 0...2 { rgba[dst+c] = b[src+(size==1 ? 0 : 2-c)] }
                if size==4 { rgba[dst+3] = b[src+3] }
                index += 1
            }
            cursor += length
        }
        return (min(w,h),stack(rgba,w,h))
    }
    func texel(_ x: Int,_ y: Int,_ extent: Int,frame: Int = 0) -> SIMD4<UInt8> {
        let i = ((frame%frames)*width*width+y*width/extent*width+x*width/extent)*4
        return SIMD4(pixels[i],pixels[i+1],pixels[i+2],pixels[i+3])
    }
    func at(_ x: Int,_ y: Int,_ extent: Int,frame: Int = 0) -> [UInt8] {
        let v = texel(x,y,extent,frame:frame)
        return [v.x,v.y,v.z,v.w]
    }
}

struct Pack {
    private(set) var images: [Int:TileImage] = [:]
    private(set) var layers: [String] = []
    private(set) var selected = ""
    private(set) var report = "Original 16 × 16 materials"
    struct Flipbook {
        var ticks: Int
        var order: [Int]
    }
    private(set) var flipbooks = [Int:Flipbook]()
    var extent: Int { max(16,images.values.map(\.width).max() ?? 0) }
    init() {}
    static func bytes(_ url: URL) throws -> Data {
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= PackArchive.maxArchive
        else { throw PackError("Archive exceeds 48 MiB.") }
        return try Data(contentsOf:url,options:.mappedIfSafe)
    }
    private static func uniform(_ value: Any,_ layer: Int) -> TileImage? {
        var bytes: [UInt8] = []
        if let hex = value as? String,hex.hasPrefix("#"), [7,9].contains(hex.count),
           let number = UInt32(hex.dropFirst(),radix:16) {
            for bit in stride(from:hex.count==9 ? 24 : 16,through:0,by:-8) {
                bytes.append(UInt8(truncatingIfNeeded:number>>bit))
            }
        } else if let array = value as? [NSNumber], (3...4).contains(array.count),
                  array.allSatisfy({ (0...255).contains($0.doubleValue) }) {
            bytes = array.map { UInt8($0.doubleValue.rounded()) }
        } else if layer==3,let height = value as? NSNumber,(0...255).contains(height.doubleValue) {
            bytes = [height.uint8Value,0,0]
        }
        if bytes.count==3 { bytes.append(255) }
        return bytes.count==4 ? TileImage(constant:bytes) : nil
    }
    static func reference(_ ref: String,from folder: String) throws -> String {
        let path = ref.lowercased()
        guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"), !path.contains("\0"), path.count<=512 else {
            throw PackError("Unsafe texture reference.")
        }
        var parts = path.hasPrefix("textures/") ? [String]() : folder.split(separator:"/").map(String.init)
        for part in path.split(separator:"/") {
            if part=="." { continue }
            if part==".." {
                guard parts.count>1 else { throw PackError("Texture reference escapes its resource folder.") }
                parts.removeLast()
            } else { parts.append(String(part)) }
        }
        guard parts.first=="textures",parts.count>1 else { throw PackError("Invalid texture path.") }
        return parts.joined(separator:"/")
    }
    init(data: Data,layer: String? = nil) throws {
        let archive = try PackArchive(data,layer:layer)
        layers = archive.layers
        selected = archive.selected
        var issues = Set<String>(), recognized = [String]()
        var total = 0
        let channels = ["color","metalness_emissive_roughness","normal","heightmap"]
        var mapped: [String:Any] = [:]
        if let json = try archive.read("textures/terrain_texture.json"),
           let root = try? JSONSerialization.jsonObject(with:json,options:.json5Allowed) as? [String:Any] {
            mapped = root["texture_data"] as? [String:Any] ?? [:]
        }
        var animations = [String:[String:Any]]()
        if let data = try archive.read("textures/flipbook_textures.json") {
            if let list = try? JSONSerialization.jsonObject(with:data,options:.json5Allowed) as? [[String:Any]] {
                for value in list {
                    if let key = value["atlas_tile"] as? String { animations[key.lowercased()] = value }
                }
            } else { issues.insert("Could not read flipbook metadata") }
        }
        let keys = Block.allCases.map(\.packKey)+["grass_side","log_oak_top"]
        for id in 1..<keys.count {
            let key = keys[id]
            let item = mapped[key] as? [String:Any]
            let layer = item?["textures"]
            let entry = (layer as? [Any])?.first ?? layer
            let mappedName = (entry as? String) ?? ((entry as? [String:Any])?["path"] as? String)
            var animation = animations[key]
            let animatedName = animation?["flipbook_texture"] as? String
            func stem(_ name: String) throws -> String {
                var path = try Self.reference(name,from:"textures/blocks")
                if path.hasSuffix(".png") || path.hasSuffix(".tga") { path.removeLast(4) }
                return path
            }
            var base = try stem(mappedName ?? key)
            if let animatedName {
                let path = try stem(animatedName)
                if [".png",".tga",".texture_set.json"].contains(where:{ archive.contains(path+$0) }) {
                    base = path
                } else {
                    issues.insert("Missing flipbook for "+key)
                    animation = nil
                }
            }
            let folder = base.split(separator:"/").dropLast().joined(separator:"/")
            var refs: [String:Any] = ["color":base]
            var explicit = false
            if let json = try archive.read(base+".texture_set.json") {
                guard let root = try? JSONSerialization.jsonObject(with:json,options:.json5Allowed) as? [String:Any],
                      let obj = root["minecraft:texture_set"] as? [String:Any] else {
                    issues.insert("Malformed set "+key)
                    continue
                }
                explicit = true
                for (name,value) in obj {
                    if channels.contains(name) { refs[name] = value }
                    else { issues.insert("Unsupported channel "+name) }
                }
                if obj["normal"] != nil && obj["heightmap"] != nil {
                    issues.insert("Normal and height both set for "+key)
                }
            }
            var found = false
            for (offset,channel) in channels.enumerated() {
                guard let ref = refs[channel] else { continue }
                let image: TileImage
                if let constant = Self.uniform(ref,offset) { image = constant }
                else if let name = ref as? String {
                    let resolved = try Self.reference(name,from:folder)
                    let candidates = resolved.hasSuffix(".png") || resolved.hasSuffix(".tga") ?
                        [resolved] : [resolved+".png",resolved+".tga"]
                    var decoded: TileImage?
                    for path in candidates {
                        guard let file = try archive.read(path) else { continue }
                        do { decoded = try TileImage(file,tga:path.hasSuffix(".tga"),dataMap:offset != 0) }
                        catch { issues.insert(path+" "+error.localizedDescription) }
                        if decoded != nil { break }
                    }
                    guard let decoded else {
                        if explicit { issues.insert("Missing "+key+" "+channel) }
                        continue
                    }
                    image = decoded
                } else {
                    issues.insert("Unsupported value "+key+" "+channel)
                    continue
                }
                total += image.pixels.count
                guard total<=48*1024*1024 else { throw PackError("Mapped textures exceed 48 MiB decoded. Choose a smaller pack.") }
                images[id*4+offset] = image
                found = true
            }
            if found {
                recognized.append(key)
                let n = (0..<4).compactMap { images[id*4+$0]?.frames }.max() ?? 1
                if n>1 {
                    let sequence = animation?["frames"] as? [Int]
                    let ticks = animation?["ticks_per_frame"] as? Int ?? 2
                    var order = Array(0..<n)
                    if let sequence,!sequence.isEmpty,sequence.count<=1024,sequence.allSatisfy({ (0..<n).contains($0) }) {
                        order = sequence
                    } else if animation?["frames"] != nil { issues.insert("Invalid frame order for "+key) }
                    if animation?["blend_frames"] as? Bool == true { issues.insert("Frame blending unsupported") }
                    if animation == nil { issues.insert("Unspecified strips play at 10 fps") }
                    if !(1...1200).contains(ticks) { issues.insert("Invalid frame duration for "+key) }
                    flipbooks[id] = Flipbook(ticks:limited(ticks,1,1200),order:order)
                }
            }
        }
        guard !recognized.isEmpty else { throw PackError("No supported block layers. "+issues.sorted().prefix(3).joined(separator:" · ")) }
        report = "\(recognized.count) materials · \(images.count) layers · \(archive.fileCount-archive.used) unused files. Scripts ignored.\n"
            + recognized.joined(separator:", ")
        if !issues.isEmpty { report += "\n"+issues.sorted().prefix(10).joined(separator:" · ") }
        let count = AtlasPlan(self).frames.count
        guard count*3<=2048, count*extent*extent*16<=96*1024*1024 else {
            throw PackError("Mapped frames exceed the 96 MiB atlas or layer limit. Select a smaller resolution or subpack.")
        }
    }
}

struct AtlasPlan {
    struct Frame {
        let id: Int
        let block: Block
        let frame: Int
    }
    private(set) var frames = [Frame]()
    private var faces = [(first: Int,book: Pack.Flipbook?)]()
    private(set) var animated = false
    init(_ pack: Pack) {
        let count = Block.allCases.count
        var ranges: [(Int,Pack.Flipbook?)] = []
        for id in 0..<(count+2) {
            let b = id==count ? Block.turf : id==count+1 ? Block.bark : Block(rawValue:UInt8(id))!
            let n = (0..<4).compactMap { pack.images[id*4+$0]?.frames }.max() ?? 1
            animated = animated || n>1
            ranges.append((frames.count,pack.flipbooks[id]))
            for frame in 0..<n { frames.append(Frame(id:id,block:b,frame:frame)) }
        }
        for b in Block.allCases {
            for face in 0..<6 {
                var slot = Int(b.rawValue)
                if b == .turf {
                    if face==3 { slot = Int(Block.earth.rawValue) }
                    else if face != 2 && pack.images[count*4] != nil { slot = count }
                }
                if b == .bark && (face==2 || face==3) && pack.images[(count+1)*4] != nil { slot = count+1 }
                faces.append(ranges[slot])
            }
        }
    }
    func slices(_ tick: Int) -> [UInt32] {
        faces.map { first,book in
            guard let book else { return UInt32(first*3) }
            return UInt32((first+book.order[(tick/book.ticks)%book.order.count])*3)
        }
    }
}
