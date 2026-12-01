import simd

/// Positions of the 88 keys in "keyboard space":
/// origin = top-centre of the A0 key, +x toward C8, +y up, +z toward the player (front edge of the keys).
struct KeyboardGeometry: Equatable {
    static let lowestNote: UInt8 = 21    // A0
    static let highestNote: UInt8 = 108  // C8
    static let noteRange = lowestNote...highestNote
    /// White-key spacing between the A0 and C8 centres (52 white keys -> 51 gaps).
    static let whiteKeySpan: Float = 51
    /// Standard acoustic/digital piano white key pitch (FP-30X is ~23.5 mm).
    static let standardWhiteKeyWidth: Float = 0.0235

    var whiteKeyWidth: Float = standardWhiteKeyWidth

    var whiteKeyDepth: Float { whiteKeyWidth * 6.3 }       // ~148 mm
    var blackKeyDepth: Float { whiteKeyWidth * 4.0 }       // ~95 mm
    var blackKeyHeight: Float { 0.012 }
    var length: Float { (Self.whiteKeySpan + 1) * whiteKeyWidth }
    /// Keyboard-space x of the middle of the whole keyboard.
    var centerX: Float { Self.whiteKeySpan * whiteKeyWidth / 2 }

    static func isBlack(_ note: UInt8) -> Bool {
        [1, 3, 6, 8, 10].contains(Int(note) % 12)
    }

    /// Key centre measured in white-key widths from the A0 centre. Black keys sit between
    /// their neighbours with the slight off-centre offsets real keyboards use.
    static func unitX(_ note: UInt8) -> Float { unitTable[Int(note)] }

    func x(_ note: UInt8) -> Float { Self.unitX(note) * whiteKeyWidth }

    func keyWidth(_ note: UInt8) -> Float {
        Self.isBlack(note) ? whiteKeyWidth * 0.55 : whiteKeyWidth * 0.92
    }

    /// Top surface of the key (black keys stand proud of the white ones).
    func surfaceY(_ note: UInt8) -> Float { Self.isBlack(note) ? blackKeyHeight : 0 }

    /// Middle of the key's playable area along z.
    func centerZ(_ note: UInt8) -> Float {
        Self.isBlack(note) ? -whiteKeyDepth + blackKeyDepth / 2 : -whiteKeyDepth / 2
    }

    /// Position on top of the key in keyboard space.
    func keyTop(_ note: UInt8, z: Float? = nil) -> SIMD3<Float> {
        [x(note), surfaceY(note), z ?? centerZ(note)]
    }

    private static let unitTable: [Float] = {
        var table = [Float](repeating: 0, count: 128)
        var whiteIndex: Float = -1
        // Black key offsets from the gap between neighbouring white keys, by pitch class.
        let blackOffset: [Int: Float] = [1: -0.08, 3: 0.08, 6: -0.1, 8: 0, 10: 0.1]
        for note in 0..<128 {
            let pitchClass = note % 12
            if note < Int(lowestNote) { continue }
            if let offset = blackOffset[pitchClass] {
                table[note] = whiteIndex + 0.5 + offset
            } else {
                whiteIndex += 1
                table[note] = whiteIndex
            }
        }
        return table
    }()
}
