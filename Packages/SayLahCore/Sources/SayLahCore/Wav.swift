import Foundation

public enum Wav {
    public static let sampleRate = 16000

    /// Wraps 16-bit little-endian mono PCM in a WAV header.
    public static func encode(pcm16: Data, sampleRate: Int = Wav.sampleRate) -> Data {
        var out = Data(capacity: 44 + pcm16.count)
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8))
        u32(UInt32(36 + pcm16.count))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1)
        u16(1)
        u32(UInt32(sampleRate))
        u32(UInt32(sampleRate * 2))
        u16(2)
        u16(16)
        out.append(contentsOf: Array("data".utf8))
        u32(UInt32(pcm16.count))
        out.append(pcm16)
        return out
    }

    public static func duration(pcm16Bytes: Int, sampleRate: Int = Wav.sampleRate) -> Double {
        Double(pcm16Bytes) / Double(sampleRate * 2)
    }

    /// Seconds of audio in a WAV produced by `encode`.
    public static func duration(wav: Data, sampleRate: Int = Wav.sampleRate) -> Double {
        duration(pcm16Bytes: max(0, wav.count - 44), sampleRate: sampleRate)
    }
}
