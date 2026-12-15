import Foundation
import Compression

extension TileImage {
    /// Preserve independent channels in 8-bit RGBA data maps even when
    /// ImageIO exposes a premultiplied provider. Color images still use sRGB.
    /// ImageIO metadata and TileImage's dimension limits are checked first.
    static func rgbaData(_ data: Data,_ width: Int,_ height: Int) throws -> [UInt8]? {
        let input = Array(data)
        guard input.count>=33,input[24]==8,input[25]==6,input[28]==0 else { return nil }
        let bad = PackError("Invalid RGBA material map. Check the PNG data and checksum.")
        func big(_ b: [UInt8],_ i: Int) -> Int {
            (Int(b[i])<<24) | (Int(b[i+1])<<16) | (Int(b[i+2])<<8) | Int(b[i+3])
        }
        guard width>0,height>0,width<=8192,height<=8192,width*height<=2_097_152,
              big(input,16)==width,big(input,20)==height else { throw bad }
        var stream = [UInt8](), pos = 33
        while pos+12<=input.count {
            let length = big(input,pos), type = big(input,pos+4)
            guard length<=input.count-pos-12 else { throw bad }
            if type==0x49454e44 { break } // IEND
            if type==0x49444154 { stream.append(contentsOf:input[pos+8..<pos+8+length]) }
            pos += length+12
        }
        // Compression expects raw DEFLATE, without the zlib header and Adler-32.
        guard stream.count>=8,stream[0]&15==8,stream[0]>>4<=7,stream[1]&32==0,
              (Int(stream[0])*256+Int(stream[1]))%31==0 else { throw bad }
        let row = 1+width*4, size = height*row
        var scan = [UInt8](repeating:0,count:size+1)
        let decoded = stream.withUnsafeBufferPointer { bytes in
            compression_decode_buffer(&scan,size+1,bytes.baseAddress!.advanced(by:2),bytes.count-6,nil,COMPRESSION_ZLIB)
        }
        guard decoded==size else { throw bad }
        var a = 1, b = 0
        for v in scan.prefix(size) {
            a = (a+Int(v))%65521
            b = (b+a)%65521
        }
        guard (b<<16)+a==big(stream,stream.count-4) else { throw bad }
        var rgba = [UInt8](repeating:0,count:width*height*4)
        for y in 0..<height {
            let filter = scan[y*row]
            guard filter<=4 else { throw bad }
            for x in 0..<(width*4) {
                let p = y*width*4+x
                let left = x>=4 ? Int(rgba[p-4]) : 0
                let up = y>0 ? Int(rgba[p-width*4]) : 0
                let predictor: Int
                switch filter {
                case 0: predictor = 0
                case 1: predictor = left
                case 2: predictor = up
                case 3: predictor = (left+up)/2
                default:
                    let corner = x>=4 && y>0 ? Int(rgba[p-width*4-4]) : 0
                    let dl = abs(up-corner), du = abs(left-corner), dc = abs(left+up-2*corner)
                    predictor = dl<=du && dl<=dc ? left : du<=dc ? up : corner
                }
                rgba[p] = scan[y*row+x+1] &+ UInt8(predictor)
            }
        }
        return rgba
    }
}
