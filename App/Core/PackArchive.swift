import Foundation
import Compression

/// Index the ZIP central directory once. Only referenced assets are inflated,
/// and no archive-controlled path is written to the filesystem.
final class PackArchive {
    private struct Entry {
        let start, packed, size, method, crc: Int
    }
    private let bytes: [UInt8]
    private var entries: [String:Entry] = [:]
    private var cache: [String:Data] = [:]
    private var decodedBytes = 0
    private(set) var layers: [String] = []
    private(set) var selected = ""
    private(set) var fileCount = 0
    private var root = ""
    var used: Int { cache.count }
    static let maxArchive = 48*1024*1024

    init(_ data: Data,layer: String?) throws {
        guard data.count>=22, data.count<=Self.maxArchive else {
            throw PackError("Expected a ZIP between 22 bytes and 48 MiB.")
        }
        let b = Array(data)
        bytes = b
        func u16(_ p: Int) -> Int { Int(b[p]) | (Int(b[p+1])<<8) }
        func u32(_ p: Int) -> Int { u16(p) | (u16(p+2)<<16) }
        let last = b.count-22
        guard let end = stride(from:last,through:max(0,last-65535),by:-1).first(where:{
            u32($0)==0x06054b50 && $0+22+u16($0+20)==b.count && u32($0+16)+u32($0+12)==$0
        }) else { throw PackError("Cannot locate the ZIP central directory. Check for a truncated download or ZIP64 archive.") }
        let count = u16(end+10), boundary = u32(end+16)
        guard u32(end+4)==0, u16(end+8)==count, count<65535 else {
            throw PackError("Multi-disk and ZIP64 packs are unsupported.")
        }
        var cursor = boundary
        var total = 0
        var roots = Set<String>(), seen = Set<String>()
        var ranges: [(Int,Int)] = []
        for index in 0..<count {
            guard cursor+46<=end, u32(cursor)==0x02014b50 else { throw PackError("Invalid directory entry \(index).") }
            let flags = u16(cursor+8), method = u16(cursor+10)
            let n = u16(cursor+28), pos = u32(cursor+42)
            let size = u32(cursor+24), packed = u32(cursor+20), crc = u32(cursor+16)
            let next = cursor+46+n+u16(cursor+30)+u16(cursor+32)
            guard next<=end, (1...512).contains(n), pos+30+n<=boundary,
                  let raw = String(bytes:b[cursor+46..<cursor+46+n],encoding:.utf8) else {
                throw PackError("Invalid name or local offset at ZIP entry \(index).")
            }
            let path = raw.precomposedStringWithCanonicalMapping.lowercased()
            let parts = path.split(separator:"/",omittingEmptySubsequences:false)
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"),
                  !path.contains("//"), !path.unicodeScalars.contains(where:{ $0.value<32 }),
                  !parts.contains(".."), !parts.contains("."), (u16(cursor+40)&0xf000) != 0xa000,
                  seen.insert(path).inserted else { throw PackError("Unsafe, linked or duplicate ZIP entry \(index).") }
            guard u16(cursor+34)==0, (flags & 0x2041)==0, [0,8].contains(method) else {
                throw PackError("Encrypted, multi-disk or unsupported compression at entry \(index). Use stored or Deflate.")
            }
            guard u32(pos)==0x04034b50, u16(pos+6)==flags, u16(pos+8)==method, u16(pos+26)==n,
                  b[cursor+46..<cursor+46+n].elementsEqual(b[pos+30..<pos+30+n]),
                  (flags & 8) != 0 || (u32(pos+14)==crc && u32(pos+18)==packed && u32(pos+22)==size) else {
                throw PackError("Local and central ZIP metadata disagree at entry \(index).")
            }
            let start = pos+30+n+u16(pos+28)
            total += size
            guard start+packed<=boundary, total<=256*1024*1024, size<=32*1024*1024,
                  size<=max(262144,packed*512), method != 0 || packed==size else {
                throw PackError("ZIP entry \(index) exceeds size, offset or expansion limits.")
            }
            ranges.append((pos,start+packed))
            cursor = next
            if path.hasSuffix("/") || path.hasPrefix("__macosx/") { continue }
            fileCount += 1
            if let range = path.range(of:"textures/blocks/"),
               range.lowerBound == path.startIndex || path[path.index(before:range.lowerBound)] == "/" {
                let prefix = String(path[..<range.lowerBound])
                let components = prefix.split(separator:"/")
                if let sub = components.firstIndex(of:"subpacks") {
                    let parent = components.prefix(sub).joined(separator:"/")
                    roots.insert(parent.isEmpty ? "" : parent+"/")
                } else { roots.insert(prefix) }
            }
            if path.hasSuffix(".png") || path.hasSuffix(".tga") || path.hasSuffix(".json") {
                entries[path] = Entry(start:start,packed:packed,size:size,method:method,crc:crc)
            }
        }
        guard cursor==end else { throw PackError("ZIP directory length mismatch.") }
        var lastEnd = 0
        for (lo,hi) in ranges.sorted(by:{ $0.0<$1.0 }) {
            guard lo>=lastEnd else { throw PackError("Overlapping ZIP entries.") }
            lastEnd = hi
        }
        guard let chosen = roots.sorted(by:{ a,b in a.count == b.count ? a < b : a.count < b.count }).first else {
            throw PackError("Missing textures/blocks folder.")
        }
        root = chosen
        let base = root+"subpacks/"
        var names = Set<String>()
        for path in entries.keys where path.hasPrefix(base) {
            let suffix = path.dropFirst(base.count).split(separator:"/")
            if suffix.count>=3 && suffix[1]=="textures" { names.insert(String(suffix[0])) }
        }
        layers = names.sorted()
        if let layer, !layer.isEmpty {
            guard names.contains(layer.lowercased()) else { throw PackError("Selected subpack no longer exists.") }
            selected = layer.lowercased()
        } else {
            selected = layers.first(where:{ $0.contains("normal") }) ?? layers.first ?? ""
        }
    }

    func contains(_ relative: String) -> Bool {
        entries[root+relative] != nil || (!selected.isEmpty && entries[root+"subpacks/"+selected+"/"+relative] != nil)
    }

    func read(_ relative: String) throws -> Data? {
        let overlay = root+"subpacks/"+selected+"/"+relative
        let path = !selected.isEmpty && entries[overlay] != nil ? overlay : root+relative
        guard let e = entries[path] else { return nil }
        if let decoded = cache[path] { return decoded }
        let limit = path.hasSuffix(".json") ? 2*1024*1024 : 8*1024*1024
        guard e.size>0, e.size<=limit, e.packed>0, decodedBytes+e.size<=48*1024*1024 else {
            throw PackError("Selected asset exceeds the decoding budget: "+relative)
        }
        var output: [UInt8]
        if e.method==0 {
            output = Array(bytes[e.start..<e.start+e.size])
        } else {
            output = [UInt8](repeating:0,count:e.size+1)
            let n = bytes.withUnsafeBufferPointer { ptr in
                compression_decode_buffer(&output,e.size+1,ptr.baseAddress!.advanced(by:e.start),e.packed,nil,COMPRESSION_ZLIB)
            }
            guard n==e.size else { throw PackError("Deflate size mismatch for "+relative) }
            output.removeLast()
        }
        var crc = UInt32.max
        for v in output { crc = (crc>>8) ^ Self.crcTable[Int((crc ^ UInt32(v))&255)] }
        guard Int(~crc)==e.crc else { throw PackError("CRC mismatch for "+relative) }
        let data = Data(output)
        decodedBytes += data.count
        cache[path] = data
        return data
    }

    private static let crcTable: [UInt32] = (0..<256).map { value in
        var x = UInt32(value)
        for _ in 0..<8 { x = (x>>1) ^ (x&1==1 ? 0xedb88320 : 0) }
        return x
    }
}
