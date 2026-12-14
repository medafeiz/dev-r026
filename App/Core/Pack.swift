import Foundation
import ImageIO
import Compression

struct PackError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct TileImage {
    let width: Int
    let pixels: [UInt8]
    init(_ data: Data) throws {
        guard data.starts(with:[137,80,78,71,13,10,26,10]),
              let src = CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetCount(src) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w == h, (1...256).contains(w),
              let image = CGImageSourceCreateImageAtIndex(src,0,nil), image.width == w, image.height == w
        else { throw PackError("Expected a square PNG up to 256 pixels.") }
        width = w
        var bytes = [UInt8](repeating:0,count:w*w*4)
        let ok = bytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data:ptr.baseAddress,width:w,height:w,bitsPerComponent:8,bytesPerRow:w*4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:w))
            return true
        }
        guard ok else { throw PackError("Image decode failed.") }
        for i in stride(from:0,to:bytes.count,by:4) where bytes[i+3] > 0 && bytes[i+3] < 255 {
            for j in 0..<3 { bytes[i+j] = UInt8(clamping:Int(bytes[i+j])*255/Int(bytes[i+3])) }
        }
        pixels = bytes
    }
    func at(_ x: Int,_ y: Int,_ extent: Int) -> [UInt8] {
        let i = (y*width/extent*width+x*width/extent)*4
        return Array(pixels[i..<(i+4)])
    }
}

// In-memory ZIP subset. Never extract archive-controlled paths to the filesystem.
struct Pack {
    private(set) var images: [Int:TileImage] = [:]
    private(set) var report = "Original 16 × 16 materials"
    var extent: Int { max(16,images.values.map(\.width).max() ?? 0) }
    init() {}
    static func bytes(_ url: URL) throws -> Data {
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 24*1024*1024
        else { throw PackError("Archive exceeds 24 MiB.") }
        return try Data(contentsOf:url,options:.mappedIfSafe)
    }
    init(data: Data) throws {
        let files = try Self.unpack(data)
        var loaded = 0
        for b in Block.allCases where b != .air {
            let key = b.packKey, k = Int(b.rawValue)*4
            var refs = ["color":key]
            if let json = files[key+".texture_set.json"] {
                guard json.count <= 65536,
                      let root = try JSONSerialization.jsonObject(with:json) as? [String:Any],
                      let obj = root["minecraft:texture_set"] as? [String:Any]
                else { throw PackError("Malformed texture set for "+key) }
                for (name,v) in obj {
                    guard ["color","normal","heightmap","metalness_emissive_roughness"].contains(name),
                          let ref = v as? String, !ref.contains("/"), !ref.contains(".."), !ref.contains("\\") else {
                        throw PackError("Unsupported layer or nonlocal reference in "+key)
                    }
                    refs[name] = ref.lowercased()
                }
            }
            for (offset,layer) in ["color","metalness_emissive_roughness","normal","heightmap"].enumerated() {
                guard let ref = refs[layer] else { continue }
                if let png = files[ref+".png"] { images[k+offset] = try TileImage(png); loaded += 1 }
                else if files[key+".texture_set.json"] != nil { throw PackError("Missing PNG for "+ref) }
            }
        }
        guard loaded > 0 else { throw PackError("No supported block PNGs in textures/blocks.") }
        report = "\(loaded) layers loaded. Only mapped block PNGs and texture sets are used. Other files, entities, animation and scripts are ignored."
    }
    static func unpack(_ data: Data) throws -> [String:Data] {
        let bad = PackError("Invalid or unsupported ZIP. Use a single, unencrypted, stored or Deflate archive.")
        guard data.count >= 22 && data.count <= 24*1024*1024 else { throw bad }
        let bytes = Array(data)
        func word(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i+1])<<8) }
        func long(_ i: Int) -> Int { word(i) | (word(i+2)<<16) }
        let end = bytes.count-22
        guard long(end)==0x06054b50, long(end+4)==0, word(end+20)==0, word(end+8)==word(end+10),
              word(end+10)<=4096, long(end+16)+long(end+12)==end else { throw bad }
        let boundary = long(end+16)
        var cursor = boundary, total = 0
        var used = Set<String>(), files: [String:Data] = [:]
        for _ in 0..<word(end+10) {
            guard cursor+46<=end, long(cursor)==0x02014b50, word(cursor+8)&1==0 else { throw bad }
            let method = word(cursor+10), size = long(cursor+24), packed = long(cursor+20)
            let n = word(cursor+28), pos = long(cursor+42), crc = long(cursor+16)
            total += size
            guard [0,8].contains(method), n>0, n<=512, cursor+46+n<=end, pos+30+n<=boundary,
                  size<=2*1024*1024, total<=40*1024*1024, size<=max(65536,packed*150),
                  long(pos)==0x04034b50, word(pos+8)==method, word(pos+6)&1==0, word(pos+26)==n,
                  bytes[(cursor+46)..<(cursor+46+n)].elementsEqual(bytes[(pos+30)..<(pos+30+n)]),
                  let raw = String(bytes:bytes[(pos+30)..<(pos+30+n)],encoding:.utf8) else { throw bad }
            let path = raw.lowercased()
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
                  !path.contains(".."), !path.contains("\0"), used.insert(path).inserted else { throw bad }
            let start = pos+30+n+word(pos+28)
            guard start+packed<=boundary else { throw bad }
            cursor += 46+n+word(cursor+30)+word(cursor+32)
            let parts = path.split(separator:"/")
            guard parts.count>=3, parts[parts.count-3]=="textures", parts[parts.count-2]=="blocks",
                  let last = parts.last, last.hasSuffix(".png") || last.hasSuffix(".texture_set.json") else { continue }
            guard size>0, packed>0, files[String(last)]==nil else { throw bad }
            var output = [UInt8](repeating:0,count:size+1)
            if method==0 {
                guard size==packed else { throw bad }
                output = Array(bytes[start..<(start+size)])
            } else {
                let decoded = bytes.withUnsafeBufferPointer { ptr in
                    compression_decode_buffer(&output,size+1,ptr.baseAddress!.advanced(by:start),packed,nil,COMPRESSION_ZLIB)
                }
                guard decoded==size else { throw bad }
                output.removeLast()
            }
            var check = UInt32.max
            for v in output {
                check ^= UInt32(v)
                for _ in 0..<8 { check = (check>>1) ^ (check&1==1 ? 0xedb88320 : 0) }
            }
            guard Int(~check)==crc else { throw bad }
            files[String(last)] = Data(output)
        }
        guard cursor==end else { throw bad }
        return files
    }
}
