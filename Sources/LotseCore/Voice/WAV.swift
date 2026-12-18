import Foundation

/// RIFF/WAVE mit 16-Bit-PCM, für den Upload an einen Spracherkennungs-Endpunkt (16 kHz mono reicht Whisper).
public enum WAV {
    public static let sampleRate = 16_000
    public static let headerBytes = 44

    /// Float-Samples (−1…1, außerhalb begrenzt) als 16-Bit-PCM.
    public static func pcm16(_ samples: [Float]) -> [Int16] {
        samples.map { s in
            let v = s.isFinite ? min(max(s, -1), 1) : 0
            return Int16((v * Float(Int16.max)).rounded())
        }
    }

    public static func encode(_ samples: [Int16], sampleRate: Int = WAV.sampleRate, channels: Int = 1) -> Data {
        let dataBytes = samples.count * 2
        var d = Data(capacity: headerBytes + dataBytes)
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1) // PCM
        u16(channels); u32(sampleRate); u32(sampleRate * channels * 2); u16(channels * 2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        samples.withUnsafeBytes { d.append(contentsOf: $0) } // Apple Silicon ist little endian wie WAV
        return d
    }

    /// 16-Bit-PCM-WAV lesen (für den Prüfstand der Spracherkennung): Samples als Float (−1…1), mehrere Kanäle gemittelt.
    /// Andere Formate (Float, 24 Bit, komprimiert) und kaputte Dateien: nil.
    public static func decode(_ data: Data) -> (samples: [Float], sampleRate: Int)? {
        let b = [UInt8](data)
        func u32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
        func u16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
        guard b.count >= 12, b[0..<4].elementsEqual("RIFF".utf8), b[8..<12].elementsEqual("WAVE".utf8) else { return nil }
        var o = 12, format: (channels: Int, rate: Int, bits: Int)?
        while o + 8 <= b.count {
            let id = String(decoding: b[o..<(o + 4)], as: UTF8.self), size = u32(o + 4), body = o + 8
            guard size >= 0, body + size <= b.count || id == "data" else { return nil }
            if id == "fmt ", size >= 16 {
                guard u16(body) == 1 || u16(body) == 0xFFFE else { return nil } // PCM (auch WAVE_FORMAT_EXTENSIBLE mit PCM)
                format = (u16(body + 2), u32(body + 4), u16(body + 14))
            } else if id == "data" {
                guard let f = format, f.bits == 16, f.channels >= 1 else { return nil }
                let end = min(b.count, body + size), frames = (end - body) / (2 * f.channels)
                var out = [Float](repeating: 0, count: frames)
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<f.channels { sum += Float(Int16(bitPattern: UInt16(u16(body + (i * f.channels + c) * 2)))) }
                    out[i] = sum / Float(f.channels) / Float(Int16.max)
                }
                return (out, f.rate)
            }
            o = body + size + (size & 1)
        }
        return nil
    }

    /// Größte Aufnahme, die noch unter `maxBytes` passt, in Samples.
    public static func maxSamples(forBytes maxBytes: Int) -> Int { max(0, (maxBytes - headerBytes) / 2) }
}
