// ChaCha20 (RFC 8439) - die iOS-Haelfte von src/base/UWebCrypto.pas und
// web/js/krypto.js. Alle drei muessen Byte fuer Byte dasselbe rechnen;
// geprueft wird das hier gegen Werte, die web/js/krypto.js ausgerechnet hat
// (Tests/USDXKernTests).
//
// Ein Stromverfahren: Das Byte an Stelle N haengt nur von N ab. Deshalb
// laesst sich jedes Stueck einer Range-Antwort fuer sich entschluesseln.

/// Reihenfolge wie TWebFileKind in UWebBridge.pas. Die Zahl geht in den
/// Einmalwert ein, sie ist Teil des Formats - nicht umsortieren.
public enum Dateiart: UInt8 {
    case txt = 0
    case audio = 1
    case video = 2
    case background = 3
    case cover = 4
    case preview = 5
    case karaoke = 6

    /// Der Weg unter /api/song/N/.
    public var weg: String {
        switch self {
        case .txt: return "txt"
        case .audio: return "audio"
        case .video: return "video"
        case .background: return "background"
        case .cover: return "cover"
        case .preview: return "preview"
        case .karaoke: return "karaoke"
        }
    }
}

public enum ChaCha20 {

    /// Ein Block Schluesselstrom (64 Byte) zur Blocknummer counter.
    public static func block(key: [UInt8], nonce: [UInt8], counter: UInt32) -> [UInt8] {
        precondition(key.count == 32 && nonce.count == 12)
        var anfang = [UInt32](repeating: 0, count: 16)
        // "expand 32-byte k"
        anfang[0] = 0x6170_7865; anfang[1] = 0x3320_646e
        anfang[2] = 0x7962_2d32; anfang[3] = 0x6b20_6574
        for i in 0..<8 { anfang[4 + i] = wort(key, i * 4) }
        anfang[12] = counter
        for i in 0..<3 { anfang[13 + i] = wort(nonce, i * 4) }

        var s = anfang
        @inline(__always) func vr(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
            s[a] = s[a] &+ s[b]; s[d] = rotL(s[d] ^ s[a], 16)
            s[c] = s[c] &+ s[d]; s[b] = rotL(s[b] ^ s[c], 12)
            s[a] = s[a] &+ s[b]; s[d] = rotL(s[d] ^ s[a], 8)
            s[c] = s[c] &+ s[d]; s[b] = rotL(s[b] ^ s[c], 7)
        }
        // 20 Runden = zehnmal Spalten- und Diagonalrunde.
        for _ in 0..<10 {
            vr(0, 4, 8, 12); vr(1, 5, 9, 13); vr(2, 6, 10, 14); vr(3, 7, 11, 15)
            vr(0, 5, 10, 15); vr(1, 6, 11, 12); vr(2, 7, 8, 13); vr(3, 4, 9, 14)
        }

        var block = [UInt8](repeating: 0, count: 64)
        for i in 0..<16 {
            let w = s[i] &+ anfang[i]
            block[i * 4] = UInt8(w & 0xff)
            block[i * 4 + 1] = UInt8((w >> 8) & 0xff)
            block[i * 4 + 2] = UInt8((w >> 16) & 0xff)
            block[i * 4 + 3] = UInt8((w >> 24) & 0xff)
        }
        return block
    }

    /// Ver- und entschluesselt daten an Ort und Stelle. offset ist die Stelle
    /// des ERSTEN Bytes in der vollstaendigen Datei, nicht im Stueck.
    public static func xor(key: [UInt8], nonce: [UInt8], offset: Int, daten: inout [UInt8]) {
        precondition(offset >= 0, "ChaCha20: negative Stelle")
        var zaehler = UInt32(truncatingIfNeeded: offset / 64)
        var im = offset % 64
        var getan = 0
        daten.withUnsafeMutableBufferPointer { puffer in
            while getan < puffer.count {
                let strom = block(key: key, nonce: nonce, counter: zaehler)
                let nimm = min(64 - im, puffer.count - getan)
                for i in 0..<nimm { puffer[getan + i] ^= strom[im + i] }
                getan += nimm
                zaehler &+= 1
                im = 0
            }
        }
    }

    /// Muss mit NonceForFile in UWebCrypto.pas uebereinstimmen: Byte 0 die
    /// Dateiart, Bytes 4-11 die Liednummer, kleinstwertiges Byte zuerst.
    public static func nonce(liedIndex: Int, art: Dateiart) -> [UInt8] {
        var n = [UInt8](repeating: 0, count: 12)
        n[0] = art.rawValue
        let wert = UInt64(liedIndex)
        for i in 0..<8 { n[4 + i] = UInt8((wert >> (UInt64(i) * 8)) & 0xff) }
        return n
    }

    public static func hexZuBytes(_ hex: String) -> [UInt8]? {
        let zeichen = Array(hex.utf8)
        guard zeichen.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(zeichen.count / 2)
        var i = 0
        while i < zeichen.count {
            guard let hoch = halbbyte(zeichen[i]), let tief = halbbyte(zeichen[i + 1]) else { return nil }
            bytes.append(hoch << 4 | tief)
            i += 2
        }
        return bytes
    }

    private static func halbbyte(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }

    @inline(__always) private static func rotL(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    @inline(__always) private static func wort(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
}
