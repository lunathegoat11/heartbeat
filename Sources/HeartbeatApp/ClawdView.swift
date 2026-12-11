import SwiftUI

/// Claw'd, Claude Code's little mascot, as pixel-art fan art, sitting at his computer.
/// Happy and busy when you use Claude Code, sad when you don't.
struct ClawdView: View {
    enum Mood { case happy, sad }
    var mood: Mood
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Pixel art looks right at a low frame rate, and it keeps Heartbeat light.
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: reduceMotion)) { context in
            ClawdFrame(mood: mood, time: reduceMotion ? 1.0 : context.date.timeIntervalSinceReferenceDate)
        }
        .frame(width: ClawdFrame.size.width, height: ClawdFrame.size.height)
        .accessibilityElement()
        .accessibilityLabel(mood == .happy ? "Claw'd typing happily at his computer" : "Claw'd sitting sadly at his computer")
    }
}

/// One frame of Claw'd at a given moment. Every random choice comes from the time, so frames need no state.
struct ClawdFrame: View {
    var mood: ClawdView.Mood
    var time: TimeInterval

    static let columns = 40, rows = 23, pixel: CGFloat = 4
    static let size = CGSize(width: CGFloat(columns) * pixel, height: CGFloat(rows) * pixel)

    static let orange = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let eye = Color(white: 0.08)
    static let laptop = Color(white: 0.62)
    static let laptopDark = Color(white: 0.42)
    static let screenOn = Color(red: 0.10, green: 0.11, blue: 0.14)
    static let screenOff = Color(red: 0.20, green: 0.22, blue: 0.27)

    var body: some View {
        Canvas { context, _ in
            let canvas = PixelCanvas(context: context, pixel: Self.pixel)
            switch mood {
            case .happy: drawHappy(canvas)
            case .sad: drawSad(canvas)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: Happy

    private func drawHappy(_ c: PixelCanvas) {
        let slotLength = 2.6
        let slot = Int(floor(time / slotLength))
        let phase = (time / slotLength) - Double(slot)
        let roll = random(slot, 1)
        enum Action { case typing, hop, wave, lookAtYou, stretch }
        let action: Action = switch roll {
        case ..<0.58: .typing
        case ..<0.70: .hop
        case ..<0.82: .wave
        case ..<0.92: .lookAtYou
        default: .stretch
        }

        var lift = 0
        if action == .hop {
            // Two little hops.
            let hopPhase = (phase * 2).truncatingRemainder(dividingBy: 1)
            if phase < 0.8 { lift = Int((sin(hopPhase * .pi) * 3).rounded()) }
        }

        ground(c)
        drawLaptop(c, screen: Self.screenOn) { codeLines(c) }

        // Typing: bursts of key presses at random moments.
        let keystroke = Int(floor(time * 9))
        let burst = random(Int(floor(time / 0.8)), 2) > 0.25
        let pressing = action == .typing && burst && random(keystroke, 3) > 0.4

        let lookingAtYou = action == .lookAtYou || action == .wave
        let blinking = isBlinking()
        let stretching = action == .stretch && phase > 0.15 && phase < 0.75

        drawClawd(c, dy: -lift + (stretching ? -1 : 0),
                  eyes: blinking ? .closed : (lookingAtYou ? .front : .toScreen),
                  leftArm: action == .wave ? .wave(up: Int(floor(time * 6)) % 2 == 0) : (stretching ? .up : .rest),
                  rightArm: stretching ? .up : (action == .typing || action == .hop ? .typing(pressed: pressing) : .rest),
                  legLength: stretching ? 3 : 2)

        if action == .lookAtYou {
            // A little heart floats up.
            let rise = Int(phase * 6)
            heart(c, x: 6, y: 6 - rise, color: Self.orange.opacity(1 - phase * 0.8))
        }
        if action == .typing && pressing {
            // Sparks fly off the keyboard now and then.
            if random(keystroke, 4) > 0.7 { c.fill(18 + Int(random(keystroke, 5) * 6), 16, color: .yellow.opacity(0.8)) }
        }
    }

    /// Code appears line by line on the screen, then starts over.
    private func codeLines(_ c: PixelCanvas) {
        let cycleLength = 9.0
        let cycle = Int(floor(time / cycleLength))
        let typed = Int(((time / cycleLength) - Double(cycle)) * 40)
        let colors: [Color] = [Self.orange, Color(red: 0.55, green: 0.8, blue: 0.7), Color(white: 0.85), Color(red: 0.7, green: 0.65, blue: 0.95)]
        var remaining = typed
        var cursor: (Int, Int) = (23, 10)
        for line in 0..<5 {
            let indent = line == 0 ? 0 : Int(random(cycle * 10 + line, 6) * 3)
            let length = 3 + Int(random(cycle * 10 + line, 7) * (8 - Double(indent)))
            let shown = min(length, remaining)
            let y = 10 + line * 2
            if shown > 0 {
                c.fill(23 + indent, y, width: shown, height: 1,
                       color: colors[Int(random(cycle * 10 + line, 8) * Double(colors.count))].opacity(0.9))
            }
            cursor = (23 + indent + shown, y)
            remaining -= length
            if remaining <= 0 { break }
        }
        if Int(floor(time * 2.5)) % 2 == 0 { c.fill(min(cursor.0, 32), cursor.1, color: .white.opacity(0.9)) }
    }

    // MARK: Sad

    private func drawSad(_ c: PixelCanvas) {
        ground(c)
        drawLaptop(c, screen: Self.screenOff) {
            // Nothing to do: a lonely blinking cursor.
            if Int(floor(time * 1.2)) % 2 == 0 { c.fill(23, 10, color: .white.opacity(0.5)) }
        }

        // A slow sigh every few seconds.
        let sighPhase = (time / 6).truncatingRemainder(dividingBy: 1)
        let sighing = sighPhase > 0.7 && sighPhase < 0.85
        // Every so often he pokes one key, slowly, hoping.
        let pokePhase = (time / 7.5).truncatingRemainder(dividingBy: 1)
        let poking = pokePhase > 0.4 && pokePhase < 0.55

        drawClawd(c, dy: sighing ? 1 : 0, eyes: isBlinking(slow: true) ? .closed : .sad,
                  leftArm: .droop, rightArm: poking ? .typing(pressed: pokePhase > 0.47) : .droop, legLength: sighing ? 1 : 2)

        // A tear rolls down and drips.
        let tearPhase = (time / 4.2).truncatingRemainder(dividingBy: 1)
        if tearPhase < 0.6 {
            let y = 16 + Int(tearPhase / 0.6 * 5)
            c.fill(6, y, color: Color(red: 0.45, green: 0.7, blue: 1).opacity(0.9))
        } else if tearPhase < 0.8 {
            c.fill(5, 21, width: 3, height: 1, color: Color(red: 0.45, green: 0.7, blue: 1).opacity(0.5))
        }

        // His own little rain cloud.
        let cloud = Color(white: 0.55)
        c.fill(5, 6, width: 7, height: 2, color: cloud)
        c.fill(6, 5, width: 3, height: 1, color: cloud)
        c.fill(9, 4, width: 2, height: 2, color: cloud)
        for drop in 0..<3 {
            let dropPhase = (time * 1.3 + Double(drop) * 0.37).truncatingRemainder(dividingBy: 1)
            c.fill(6 + drop * 2, 8 + Int(dropPhase * 3), color: Color(red: 0.45, green: 0.7, blue: 1).opacity(0.7 * (1 - dropPhase)))
        }
    }

    // MARK: Pieces

    enum Eyes { case toScreen, front, closed, sad }
    enum Arm: Equatable { case rest, droop, up, wave(up: Bool), typing(pressed: Bool) }

    /// Claw'd: a chunky orange body, two eyes, stubby arms and four little legs.
    private func drawClawd(_ c: PixelCanvas, dy: Int, eyes: Eyes, leftArm: Arm, rightArm: Arm, legLength: Int) {
        let o = Self.orange
        let top = 12 + dy
        // Legs reach the ground (row 20), so the body sits up when they're longer.
        let bodyTop = top - (legLength - 2)
        for x in [5, 7, 9, 11] { c.fill(x, bodyTop + 6, width: 1, height: legLength, color: o) }
        c.fill(4, bodyTop, width: 9, height: 6, color: o)

        switch eyes {
        case .toScreen:
            c.fill(7, bodyTop + 2, width: 1, height: 2, color: Self.eye)
            c.fill(11, bodyTop + 2, width: 1, height: 2, color: Self.eye)
        case .front:
            c.fill(6, bodyTop + 2, width: 1, height: 2, color: Self.eye)
            c.fill(10, bodyTop + 2, width: 1, height: 2, color: Self.eye)
        case .closed:
            c.fill(6, bodyTop + 3, width: 2, height: 1, color: Self.eye)
            c.fill(10, bodyTop + 3, width: 2, height: 1, color: Self.eye)
        case .sad:
            // Looking down, with drooping brows.
            c.fill(6, bodyTop + 3, width: 1, height: 1, color: Self.eye)
            c.fill(10, bodyTop + 3, width: 1, height: 1, color: Self.eye)
            c.fill(5, bodyTop + 1, width: 2, height: 1, color: Self.eye.opacity(0.6))
            c.fill(10, bodyTop + 1, width: 2, height: 1, color: Self.eye.opacity(0.6))
        }

        arm(c, leftArm, side: -1, bodyTop: bodyTop)
        arm(c, rightArm, side: 1, bodyTop: bodyTop)
    }

    private func arm(_ c: PixelCanvas, _ arm: Arm, side: Int, bodyTop: Int) {
        let o = Self.orange
        let x = side < 0 ? 3 : 13
        switch arm {
        case .rest: c.fill(x, bodyTop + 2, width: 1, height: 2, color: o)
        case .droop: c.fill(x, bodyTop + 4, width: 1, height: 2, color: o)
        case .up: c.fill(x, bodyTop - 2, width: 1, height: 4, color: o)
        case .wave(let up):
            c.fill(x, bodyTop - 1, width: 1, height: 3, color: o)
            c.fill(x + (up ? -1 : 0), bodyTop - 2, width: 1, height: 1, color: o)
        case .typing(let pressed):
            // Reaches over to the keyboard; a key press dips the paw by one pixel.
            c.fill(x, bodyTop + 3, width: 4, height: 1, color: o)
            c.fill(x + 4, bodyTop + (pressed ? 5 : 4), width: 2, height: 1, color: o)
        }
    }

    private func drawLaptop(_ c: PixelCanvas, screen: Color, content: () -> Void) {
        // Screen with a bezel, then the keyboard deck.
        c.fill(21, 8, width: 13, height: 11, color: Self.laptopDark)
        c.fill(22, 9, width: 11, height: 9, color: screen)
        content()
        c.fill(17, 19, width: 18, height: 1, color: Self.laptop)
        c.fill(18, 18, width: 15, height: 1, color: Self.laptop.opacity(0.75))
        // Keys.
        for key in stride(from: 19, to: 32, by: 2) { c.fill(key, 18, color: Self.laptopDark) }
    }

    private func ground(_ c: PixelCanvas) {
        c.fill(1, 20, width: 37, height: 1, color: Color.secondary.opacity(0.25))
    }

    private func heart(_ c: PixelCanvas, x: Int, y: Int, color: Color) {
        c.fill(x, y, width: 2, height: 1, color: color); c.fill(x + 3, y, width: 2, height: 1, color: color)
        c.fill(x, y + 1, width: 5, height: 1, color: color)
        c.fill(x + 1, y + 2, width: 3, height: 1, color: color)
        c.fill(x + 2, y + 3, color: color)
    }

    private func isBlinking(slow: Bool = false) -> Bool {
        let period = slow ? 5.3 : 3.7
        let slot = Int(floor(time / period))
        let at = random(slot, 9) * (period - 0.3)
        let within = time - Double(slot) * period
        return within > at && within < at + (slow ? 0.35 : 0.15)
    }

    /// A steady random number in 0..<1 for a slot and a purpose.
    private func random(_ slot: Int, _ salt: Int) -> Double {
        var x = UInt64(bitPattern: Int64(slot)) &* 0x9E3779B97F4A7C15 &+ UInt64(salt) &* 0xBF58476D1CE4E5B9
        x ^= x >> 31; x &*= 0x94D049BB133111EB; x ^= x >> 29
        return Double(x % 10_000) / 10_000
    }
}

/// Draws whole "pixels" on a grid.
struct PixelCanvas {
    var context: GraphicsContext
    var pixel: CGFloat

    func fill(_ x: Int, _ y: Int, width: Int = 1, height: Int = 1, color: Color) {
        guard width > 0, height > 0 else { return }
        context.fill(Path(CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel,
                                 width: CGFloat(width) * pixel, height: CGFloat(height) * pixel)), with: .color(color))
    }
}
