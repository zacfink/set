// Set: a two-deck DJ set you play by holding a key; the trackpad then locks into controls and where each finger is
// picks the value (not where the cursor is). Every finger counts, and the keyboard works at the same time.
//   ⌥ Option + fingers   left third = Deck A fader, middle = crossfader, right third = Deck B fader
//   ⌃ Control + fingers  left half = Deck A filter, right half = Deck B filter (up thins, down muffles, middle clean)
//   ⇧ Shift + click      left half = Deck A, right half = Deck B; top = play/pause, bottom = back to the start
//   ⌘ Command + click    pads: a 4×4 keypad of macOS sounds, over the mix
//   keys                 W/S = Deck A tempo, ↑/↓ = Deck B tempo, A = sync A to B, B = sync B to A
// Drop an audio file on the left or right half of the window to load it on that deck.
// Finger positions come from MultitouchSupport, a private framework (what BetterTouchTool uses): it can break in a
// macOS update. Build: ./build.sh → ~/Applications/Set.app (plus any songs in songs/)
import AVFoundation
import Cocoa

// ---------- trackpad: every finger, 0...1 from the bottom-left ----------
struct MTPoint { var x: Float; var y: Float }
struct MTVector { var pos: MTPoint; var vel: MTPoint }
struct MTFinger {  // layout of MultitouchSupport's per-finger record (96 bytes)
    var frame: Int32; var timestamp: Double; var identifier: Int32; var state: Int32; var foo3: Int32; var foo4: Int32
    var normalized: MTVector; var size: Float; var zero1: Int32; var angle: Float; var majorAxis: Float; var minorAxis: Float
    var mm: MTVector; var zero2a: Int32; var zero2b: Int32; var unk2: Float
}
struct Touch { var x: Float; var y: Float; var size: Float }
typealias MTCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

var touches: [Touch] = []  // newest frame, read on the main thread
let onTouch: MTCallback = { _, data, n, _, _ in
    let all = (0..<Int(max(0, n))).compactMap { i -> Touch? in
        guard let f = data?.assumingMemoryBound(to: MTFinger.self)[i] else { return nil }
        return Touch(x: f.normalized.pos.x, y: f.normalized.pos.y, size: f.size)
    }
    DispatchQueue.main.async { touches = all; app.touched() }
    return 0
}

func startTrackpad() -> Bool {
    guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
          let c = dlsym(h, "MTDeviceCreateDefault"), let r = dlsym(h, "MTRegisterContactFrameCallback"), let s = dlsym(h, "MTDeviceStart")
    else { return false }
    typealias Create = @convention(c) () -> UnsafeMutableRawPointer?
    typealias Register = @convention(c) (UnsafeMutableRawPointer?, MTCallback) -> Void
    typealias Start = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    guard let dev = unsafeBitCast(c, to: Create.self)() else { return false }
    unsafeBitCast(r, to: Register.self)(dev, onTouch)
    unsafeBitCast(s, to: Start.self)(dev, 0)
    return true
}

// ---------- analysis: waveform peaks and a tempo estimate ----------
func peaks(_ b: AVAudioPCMBuffer, bin: Int) -> [Float] {
    let ch = b.floatChannelData![0], n = Int(b.frameLength)
    return stride(from: 0, to: n, by: bin).map { s in var m: Float = 0; for j in s..<min(n, s + bin) { m = max(m, abs(ch[j])) }; return m }
}

// Onset strength, then the tempo whose beat grid lines up with the most onsets (4 beats deep). Folded into 85...170.
func estimateBPM(_ b: AVAudioPCMBuffer) -> Double {
    let ch = b.floatChannelData![0], n = Int(b.frameLength), sr = b.format.sampleRate, hop = 256
    let start = min(n / 5, Int(sr * 20)), end = min(n, start + Int(sr * 40))
    guard end - start > Int(sr * 8) else { return 0 }
    var env: [Float] = []
    for s in stride(from: start, to: end - hop, by: hop) { var e: Float = 0; for j in s..<s + hop { e += ch[j] * ch[j] }; env.append(log(1 + 100 * e)) }
    let on = zip(env.dropFirst(), env).map { max(0, $0 - $1) }
    let fps = sr / Double(hop)
    func at(_ t: Double) -> Float { let i = Int(t), f = Float(t - Double(i)); return i + 1 < on.count ? on[i] * (1 - f) + on[i + 1] * f : 0 }
    var best = (bpm: 0.0, score: Float(0))
    for bpm in stride(from: 70.0, through: 180.0, by: 0.1) {
        let p = fps * 60 / bpm
        var sc: Float = 0
        for t in 0..<max(0, on.count - Int(p * 4) - 2) where on[t] > 0 { for k in 1...4 { sc += on[t] * at(Double(t) + Double(k) * p) } }
        if sc > best.score { best = (bpm, sc) }
    }
    var v = best.bpm
    while v < 85 && v > 0 { v *= 2 }
    while v > 170 { v /= 2 }
    return v
}

// ---------- the set: per deck player → tempo → filter → mixer, crossfader on top ----------
final class Deck {
    let player = AVAudioPlayerNode(), speed = AVAudioUnitVarispeed(), eq = AVAudioUnitEQ(numberOfBands: 1)
    var buffer: AVAudioPCMBuffer?
    var name = "Drop a song here", bpm = 0.0, overview: [Float] = [], detail: [Float] = []
    var playing = false, scheduled = false
    var fader: Float = 0.8, cut: Float = 0.5, level: Float = 0  // fader and filter 0...1, level from the meter tap
    static let detailBin = 512

    func attach() {
        for n in [player, speed, eq] as [AVAudioNode] { engine.attach(n) }
        eq.bands[0].bypass = true
        eq.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] b, _ in  // the level meter
            guard let ch = b.floatChannelData?[0] else { return }
            var s: Float = 0; for i in 0..<Int(b.frameLength) { s += ch[i] * ch[i] }
            let rms = sqrt(s / Float(max(1, b.frameLength)))
            DispatchQueue.main.async { self?.level = max(rms * 2.2, (self?.level ?? 0) * 0.85) }
        }
    }
    func wire(_ format: AVAudioFormat?) {
        engine.connect(player, to: speed, format: format)
        engine.connect(speed, to: eq, format: format)
        engine.connect(eq, to: mixer, format: format)
    }
    func load(_ url: URL) {
        guard let f = (try? AVAudioFile(forReading: url)) ?? converted(url).flatMap({ try? AVAudioFile(forReading: $0) }),
              let raw = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: raw)) != nil, let b = standard(raw)
        else { name = "Couldn't read \(url.lastPathComponent)"; return }
        player.stop(); scheduled = false
        if !engine.isRunning { try? engine.start() }
        buffer = b; name = url.deletingPathExtension().lastPathComponent; bpm = 0
        if !url.path.hasPrefix(Bundle.main.bundlePath), let i = decks.firstIndex(where: { $0 === self }) { UserDefaults.standard.set(url.path, forKey: "deck\(i)") }
        overview = peaks(b, bin: max(1, Int(b.frameLength) / 600)); detail = peaks(b, bin: Deck.detailBin)
        DispatchQueue.global().async { let v = estimateBPM(b); DispatchQueue.main.async { self.bpm = v } }
        if playing { begin() }
    }
    // Every song becomes 44.1 kHz stereo, so the decks never have to be rewired: that throws on 48 kHz or mono files.
    static let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    func standard(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if b.format == Deck.format { return b }
        guard b.frameLength > 0, let c = AVAudioConverter(from: b.format, to: Deck.format),
              let out = AVAudioPCMBuffer(pcmFormat: Deck.format, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * 44100 / b.format.sampleRate) + 4096) else { return nil }
        if b.format.channelCount == 1 { c.channelMap = [0, 0] }
        var given = false, err: NSError?
        c.convert(to: out, error: &err) { _, s in if given { s.pointee = .endOfStream; return nil }; given = true; s.pointee = .haveData; return b }
        return err == nil && out.frameLength > 0 ? out : nil
    }
    // Downloads are often an MP4 named .mp3, which macOS can't open: ffmpeg (Homebrew) makes a real MP3 in a temp file.
    func converted(_ url: URL) -> URL? {
        guard let ff = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile) else { return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp3")
        let p = Process(); p.executableURL = URL(fileURLWithPath: ff)
        p.arguments = ["-loglevel", "error", "-y", "-i", url.path, "-vn", "-c:a", "libmp3lame", "-q:a", "2", out.path]
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? out : nil
    }
    func begin() {
        guard let b = buffer else { return }
        if !engine.isRunning { try? engine.start() }
        player.scheduleBuffer(b, at: nil, options: .loops); player.play(); scheduled = true
    }
    func toggle() {
        guard buffer != nil else { return }
        if playing { player.pause() } else if scheduled { if !engine.isRunning { try? engine.start() }; player.play() } else { begin() }
        playing.toggle()
    }
    func restart() { player.stop(); scheduled = false; if playing { begin() } }
    func nudge(_ d: Float) { speed.rate = max(0.84, min(1.16, speed.rate + d)) }  // ±16%, like a turntable's wide range
    func sync(to o: Deck) { if bpm > 0 && o.bpm > 0 { speed.rate = max(0.5, min(2, Float(o.bpm) * o.speed.rate / Float(bpm))) } }

    var frames: Double { Double(buffer?.frameLength ?? 0) }
    var seconds: Double { frames / (buffer?.format.sampleRate ?? 44100) }
    var position: Double {  // 0...1 through the song
        guard frames > 0, let t = player.lastRenderTime, let p = player.playerTime(forNodeTime: t) else { return 0 }
        return Double(max(0, p.sampleTime) % Int64(frames)) / frames
    }
    var liveBPM: Double { bpm * Double(speed.rate) }
}

let engine = AVAudioEngine(), mixer = AVAudioMixerNode()
let decks = [Deck(), Deck()]
var fade: Float = 0.5  // crossfader 0 (all A) ... 1 (all B)

func setupAudio() {
    engine.attach(mixer)
    engine.connect(mixer, to: engine.mainMixerNode, format: nil)
    for d in decks { d.attach(); d.wire(Deck.format) }
    try? engine.start()
    // the last song on each deck, or else whatever is in the app's songs folder (last name first)
    let bundled = (Bundle.main.urls(forResourcesWithExtension: "mp3", subdirectory: "songs") ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    for (i, d) in decks.enumerated() {
        let last = UserDefaults.standard.string(forKey: "deck\(i)").map { URL(fileURLWithPath: $0) }.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil }
        if let u = last ?? (bundled.indices.contains(i) ? bundled[i] : nil) { d.load(u) }
    }
    applyMix()
}

func applyMix() {  // channel fader × equal-power crossfade (the middle isn't a dip), then each deck's filter
    decks[0].player.volume = decks[0].fader * cos(fade * .pi / 2)
    decks[1].player.volume = decks[1].fader * sin(fade * .pi / 2)
    for d in decks {
        let b = d.eq.bands[0]
        if d.cut < 0.45 { b.bypass = false; b.filterType = .lowPass; b.frequency = 150 * pow(130, d.cut / 0.45) }
        else if d.cut > 0.55 { b.bypass = false; b.filterType = .highPass; b.frequency = 20 * pow(150, (d.cut - 0.55) / 0.45) }
        else { b.bypass = true }
    }
}

// ---------- pads ----------
let PADS = ["Glass", "Ping", "Purr", "Pop", "Tink", "Funk", "Hero", "Basso", "Bottle", "Frog", "Morse", "Sosumi", "Submarine", "Blow", "say: drop", "say: set"]
let DECK_ZONES = ["Play / pause A", "Play / pause B", "Restart A", "Restart B"]
let voice = AVSpeechSynthesizer()
func play(_ i: Int) {
    let name = PADS[i]
    if name.hasPrefix("say: ") {
        let u = AVSpeechUtterance(string: String(name.dropFirst(5))); u.rate = 0.55
        voice.stopSpeaking(at: .immediate); voice.speak(u)
    } else { (NSSound(named: name)?.copy() as? NSSound)?.play() }  // a copy, so the same pad can overlap itself
}
// pad index from a finger position: row 0 is the top of the trackpad
func padAt(_ x: Float, _ y: Float) -> Int { min(3, Int(x * 4)) + 4 * min(3, Int((1 - y) * 4)) }
// ⌥: which control a finger is on, and its value
func mixZone(_ t: Touch) -> (zone: Int, value: Float) {
    let z = min(2, Int(t.x * 3)), v = z == 1 ? (t.x - 1 / 3.0) * 3 : (t.y - 0.08) / 0.84
    return (z, max(0, min(1, v)))
}

// ---------- window ----------
let ORANGE = NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1), BLUE = NSColor(srgbRed: 0.25, green: 0.7, blue: 1, alpha: 1)
let PANEL = NSColor(white: 0.1, alpha: 1), DIM = NSColor(white: 0.55, alpha: 1)
func color(_ i: Int) -> NSColor { i == 0 ? ORANGE : BLUE }
func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

final class Board: NSView {
    var mode = "", lit = "", litAt = Date.distantPast
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        let W = bounds.width, H = bounds.height, m: CGFloat = 16

        // 1. scrolling waveforms, playhead in the middle, ±4 s either side
        for (i, d) in decks.enumerated() {
            let box = NSRect(x: m, y: m + CGFloat(i) * 78, width: W - 2 * m, height: 70)
            fill(box, PANEL, 12)
            if !d.detail.isEmpty, let sr = d.buffer?.format.sampleRate {
                let perSec = sr / Double(Deck.detailBin), span = 4 * perSec, center = d.position * Double(d.detail.count)
                let cols = Int(box.width / 2)
                for c in 0..<cols {
                    let idx = Int(center - span + Double(c) / Double(cols) * 2 * span)
                    guard idx >= 0, idx < d.detail.count else { continue }
                    let h = CGFloat(d.detail[idx]) * (box.height - 10)
                    (Double(idx) < center ? color(i).withAlphaComponent(0.45) : color(i)).setFill()
                    NSRect(x: box.minX + CGFloat(c) * 2, y: box.midY - h / 2, width: 1.5, height: max(1, h)).fill()
                }
            }
            NSColor.white.setFill(); NSRect(x: box.midX - 1, y: box.minY + 4, width: 2, height: box.height - 8).fill()
            text(i == 0 ? "A" : "B", NSPoint(x: box.minX + 10, y: box.minY + 6), 13, color(i), bold: true)
        }

        // 2. decks on the sides, the mixer between them
        let top = m + 2 * 78 + 8, deckW = (W - 2 * m - 300) / 2, deckH: CGFloat = 230
        for (i, d) in decks.enumerated() {
            let box = NSRect(x: i == 0 ? m : W - m - deckW, y: top, width: deckW, height: deckH)
            fill(box, PANEL, 18)
            text("DECK \(i == 0 ? "A" : "B")  ·  \(d.playing ? "PLAYING" : "PAUSED")", NSPoint(x: box.minX + 18, y: box.minY + 16), 12, d.playing ? color(i) : DIM, bold: true)
            text(d.name, NSPoint(x: box.minX + 18, y: box.minY + 36), 22, .white, width: box.width - 36, bold: true)
            let bpm = d.bpm > 0 ? String(format: "%.1f", d.liveBPM) : "…"
            let pct = (d.speed.rate - 1) * 100
            stat("BPM", bpm, NSPoint(x: box.minX + 18, y: box.minY + 72))
            stat("TEMPO", String(format: "%+.1f%%", pct), NSPoint(x: box.minX + 128, y: box.minY + 72))
            stat("TIME", "\(clock(d.position * d.seconds)) / -\(clock(d.seconds * (1 - d.position)))", NSPoint(x: box.minX + 238, y: box.minY + 72))
            // overview waveform with the played part lit
            let ov = NSRect(x: box.minX + 18, y: box.minY + 140, width: box.width - 36, height: 54)
            for (k, p) in d.overview.enumerated() {
                let x = ov.minX + CGFloat(k) / CGFloat(d.overview.count) * ov.width, h = CGFloat(p) * ov.height
                (Double(k) / Double(d.overview.count) < d.position ? color(i) : NSColor(white: 0.35, alpha: 1)).setFill()
                NSRect(x: x, y: ov.midY - h / 2, width: max(1, ov.width / CGFloat(d.overview.count) - 0.5), height: max(1, h)).fill()
            }
            NSColor.white.setFill(); NSRect(x: ov.minX + CGFloat(d.position) * ov.width - 1, y: ov.minY - 4, width: 2, height: ov.height + 8).fill()
            let filt = d.cut < 0.45 ? "filter: muffled" : d.cut > 0.55 ? "filter: thin" : "filter: off"
            text(filt + "   ·   " + (i == 0 ? "W / S tempo · A syncs to B" : "↑ / ↓ tempo · B syncs to A"), NSPoint(x: box.minX + 18, y: box.maxY - 26), 12, DIM)
        }
        // mixer: meters and channel faders, filter knobs, crossfader
        let mx = NSRect(x: m + deckW + 12, y: top, width: W - 2 * m - 2 * deckW - 24, height: deckH)
        fill(mx, PANEL, 18)
        for (i, d) in decks.enumerated() {
            let x = i == 0 ? mx.minX + 40 : mx.maxX - 64, ft = NSRect(x: x, y: mx.minY + 40, width: 24, height: 120)
            fill(ft, NSColor(white: 0.18, alpha: 1), 6)
            fill(NSRect(x: ft.minX, y: ft.maxY - ft.height * CGFloat(min(1, d.level)), width: 8, height: ft.height * CGFloat(min(1, d.level))), color(i), 3)  // meter
            let ky = ft.maxY - ft.height * CGFloat(d.fader)
            fill(NSRect(x: ft.minX - 6, y: ky - 7, width: 36, height: 14), .white, 4)  // fader cap
            centered(i == 0 ? "A" : "B", NSRect(x: ft.minX - 10, y: mx.minY + 14, width: 44, height: 18), 13, color(i))
            knob(NSPoint(x: i == 0 ? mx.midX - 34 : mx.midX + 34, y: mx.minY + 80), d.cut, color(i))
        }
        centered("filter", NSRect(x: mx.minX, y: mx.minY + 108, width: mx.width, height: 16), 11, DIM)
        let xf = NSRect(x: mx.minX + 24, y: mx.maxY - 46, width: mx.width - 48, height: 8)
        fill(xf, NSColor(white: 0.25, alpha: 1), 4)
        fill(NSRect(x: xf.minX + CGFloat(fade) * xf.width - 10, y: xf.midY - 13, width: 20, height: 26), .white, 5)
        centered("crossfader", NSRect(x: mx.minX, y: mx.maxY - 30, width: mx.width, height: 16), 11, DIM)

        // 3. the trackpad: what it is right now, with every finger on it
        let pad = NSRect(x: m, y: top + deckH + 14, width: W - 2 * m, height: H - top - deckH - 14 - 40)
        fill(pad, NSColor(white: 0.06, alpha: 1), 22)
        switch mode {
        case "pads":
            for i in 0..<16 {
                let c = cell(pad, i % 4, i / 4, 4, 4), hot = lit == PADS[i] && Date().timeIntervalSince(litAt) < 0.25
                fill(c, hot ? .white : i % 4 == 3 ? ORANGE : NSColor(white: 0.2, alpha: 1), 12)
                centered(PADS[i], c, 14, hot ? .black : .white)
            }
        case "decks":
            for (i, n) in DECK_ZONES.enumerated() {
                let c = cell(pad, i % 2, i / 2, 2, 2), hot = lit == n && Date().timeIntervalSince(litAt) < 0.25
                fill(c, hot ? color(i % 2) : NSColor(white: 0.2, alpha: 1), 12); centered(n, c, 18, hot ? .black : .white)
            }
        case "mix":
            for (z, n) in ["Deck A fader ↕", "crossfader ↔", "Deck B fader ↕"].enumerated() {
                let c = cell(pad, z, 0, 3, 1); fill(c, NSColor(white: 0.14, alpha: 1), 12)
                centered(n, NSRect(x: c.minX, y: c.minY + 10, width: c.width, height: 20), 14, z == 1 ? .white : color(z / 2))
            }
        case "fx":
            for z in 0..<2 {
                let c = cell(pad, z, 0, 2, 1); fill(c, NSColor(white: 0.14, alpha: 1), 12)
                centered("Deck \(z == 0 ? "A" : "B") filter: up thins, down muffles", NSRect(x: c.minX, y: c.minY + 10, width: c.width, height: 20), 14, color(z))
                NSColor(white: 0.3, alpha: 1).setFill(); NSRect(x: c.minX + 20, y: c.midY, width: c.width - 40, height: 1).fill()
            }
        default:
            let lines = ["Hold a key, then use the trackpad (every finger counts):",
                         "⌥ Option: Deck A fader | crossfader | Deck B fader      ⌃ Control: Deck A filter | Deck B filter",
                         "⇧ Shift + click: play / pause (top) or restart (bottom) a deck      ⌘ Command + click: sound pads",
                         "Keys any time: W / S = Deck A tempo · ↑ / ↓ = Deck B tempo · A or B = sync that deck · drop a song on a side to load it"]
            for (i, s) in lines.enumerated() { centered(s, NSRect(x: pad.minX, y: pad.minY + 24 + CGFloat(i) * 30, width: pad.width, height: 24), i == 0 ? 17 : 13, i == 0 ? .white : NSColor(white: 0.75, alpha: 1)) }
        }
        for t in touches where !mode.isEmpty {
            NSColor.white.withAlphaComponent(0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: pad.minX + CGFloat(t.x) * pad.width - 10, y: pad.maxY - CGFloat(t.y) * pad.height - 10, width: 20, height: 20)).fill()
        }
        centered(touches.isEmpty ? "trackpad: no finger" : "\(touches.count) finger\(touches.count == 1 ? "" : "s") on the trackpad", NSRect(x: 0, y: H - 30, width: W, height: 20), 12, DIM)
    }

    func stat(_ label: String, _ value: String, _ p: NSPoint) {
        text(label, p, 11, DIM, bold: true); text(value, NSPoint(x: p.x, y: p.y + 16), 24, .white)
    }
    func knob(_ c: NSPoint, _ v: Float, _ col: NSColor) {
        NSColor(white: 0.22, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: c.x - 18, y: c.y - 18, width: 36, height: 36)).fill()
        let a = (CGFloat(v) - 0.5) * 1.5 * .pi  // -135°...135°, straight up = off
        let p = NSBezierPath(); p.move(to: c); p.line(to: NSPoint(x: c.x + 15 * sin(a), y: c.y - 15 * cos(a))); p.lineWidth = 3
        (abs(v - 0.5) < 0.05 ? NSColor.white : col).setStroke(); p.stroke()
    }
    func cell(_ r: NSRect, _ col: Int, _ row: Int, _ cols: Int, _ rows: Int) -> NSRect {
        let g: CGFloat = 8, w = (r.width - 16 - CGFloat(cols - 1) * g) / CGFloat(cols), h = (r.height - 16 - CGFloat(rows - 1) * g) / CGFloat(rows)
        return NSRect(x: r.minX + 8 + CGFloat(col) * (w + g), y: r.minY + 8 + CGFloat(row) * (h + g), width: w, height: h)
    }
    func fill(_ r: NSRect, _ c: NSColor, _ radius: CGFloat) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
    func text(_ s: String, _ p: NSPoint, _ size: CGFloat, _ c: NSColor, width: CGFloat = 2000, bold: Bool = false) {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: c])
            .draw(with: NSRect(x: p.x, y: p.y, width: width, height: size * 1.4), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    func centered(_ s: String, _ r: NSRect, _ size: CGFloat, _ c: NSColor) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: c]), z = t.size()
        t.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
    }

    // a click while ⌘ or ⇧ is held: the pressing finger (the biggest contact) picks what happens
    override func mouseDown(with e: NSEvent) {
        guard let t = touches.max(by: { $0.size < $1.size }) else { return }
        if mode == "pads" { let i = padAt(t.x, t.y); play(i); flash(PADS[i]) }
        if mode == "decks" {
            let side = t.x < 0.5 ? 0 : 1, top = t.y >= 0.5
            top ? decks[side].toggle() : decks[side].restart()
            flash(DECK_ZONES[side + (top ? 0 : 2)])
        }
    }
    func flash(_ s: String) {
        lit = s; litAt = Date(); needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { self.needsDisplay = true }
    }

    // keys work alongside the trackpad: tempo nudges and sync
    override func keyDown(with e: NSEvent) {
        switch (e.keyCode, e.charactersIgnoringModifiers?.lowercased() ?? "") {
        case (126, _): decks[1].nudge(0.005)
        case (125, _): decks[1].nudge(-0.005)
        case (_, "w"): decks[0].nudge(0.005)
        case (_, "s"): decks[0].nudge(-0.005)
        case (_, "a"): decks[0].sync(to: decks[1])
        case (_, "b"): decks[1].sync(to: decks[0])
        default: return super.keyDown(with: e)
        }
        needsDisplay = true
    }

    override func flagsChanged(with e: NSEvent) {
        let m = e.modifierFlags, was = mode
        mode = m.contains(.command) ? "pads" : m.contains(.option) ? "mix" : m.contains(.control) ? "fx" : m.contains(.shift) ? "decks" : ""
        if was.isEmpty && !mode.isEmpty, let w = window, !w.frame.contains(NSEvent.mouseLocation) {  // park the cursor on this window so clicks land here
            let c = NSPoint(x: w.frame.midX, y: w.frame.midY)
            CGWarpMouseCursorPosition(CGPoint(x: c.x, y: (NSScreen.screens.first?.frame.height ?? 0) - c.y))
        }
        CGAssociateMouseAndMouseCursorPosition(mode.isEmpty ? 1 : 0)  // freeze the cursor while a key is held
        needsDisplay = true
    }

    // drop a song: left half → Deck A, right half → Deck B
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let u = (s.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first else { return false }
        decks[convert(s.draggingLocation, from: nil).x < bounds.midX ? 0 : 1].load(u)
        applyMix(); needsDisplay = true; return true
    }
}

final class App: NSObject, NSApplicationDelegate {
    let board = Board()
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        setupAudio()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Set"; window.contentView = board; window.center(); window.makeKeyAndOrderFront(nil)
        window.minSize = NSSize(width: 1000, height: 720)
        window.makeFirstResponder(board); board.registerForDraggedTypes([.fileURL])
        let menu = NSMenu(), item = NSMenuItem(); menu.addItem(item)
        item.submenu = NSMenu(); item.submenu!.addItem(withTitle: "Quit Set", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = menu
        NSApp.activate(ignoringOtherApps: true)
        if !startTrackpad() { window.title = "Set: couldn’t read the trackpad" }
        Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { _ in self.board.needsDisplay = true }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillResignActive(_ n: Notification) { CGAssociateMouseAndMouseCursorPosition(1); board.mode = "" }  // never leave the cursor frozen

    func touched() {  // every finger sets the control it's on
        for t in touches {
            if board.mode == "mix" {
                let (z, v) = mixZone(t)
                if z == 1 { fade = v } else { decks[z / 2].fader = v }
            }
            if board.mode == "fx" { decks[t.x < 0.5 ? 0 : 1].cut = max(0, min(1, (t.y - 0.08) / 0.84)) }
        }
        if board.mode == "mix" || board.mode == "fx" { applyMix() }
    }
}

if CommandLine.arguments.contains("--test") {  // self-checks, no window
    precondition(MemoryLayout<MTFinger>.stride == 96)
    precondition(padAt(0.01, 0.99) == 0 && padAt(0.99, 0.99) == 3 && padAt(0.01, 0.01) == 12 && padAt(1, 0) == 15)
    precondition(mixZone(Touch(x: 0.1, y: 0.92, size: 1)) == (0, 1) && mixZone(Touch(x: 0.5, y: 0.5, size: 1)).zone == 1 && mixZone(Touch(x: 0.9, y: 0.08, size: 1)) == (2, 0))
    fade = 0.5; applyMix(); precondition(abs(decks[0].player.volume - decks[1].player.volume) < 0.001)  // the middle is even
    fade = 0; applyMix(); precondition(decks[1].player.volume == 0)
    decks[0].cut = 0.5; applyMix(); precondition(decks[0].eq.bands[0].bypass)  // the filter is off in the middle
    decks[0].cut = 0; applyMix(); precondition(decks[0].eq.bands[0].filterType == .lowPass)
    // mono, 48 kHz and 22 kHz songs all load as 44.1 kHz stereo, both ears, same length
    for (rate, ch) in [(48000.0, 1), (48000, 2), (22050, 1), (44100, 1)] as [(Double, AVAudioChannelCount)] {
        let q = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: ch)!, frameCapacity: AVAudioFrameCount(rate))!; q.frameLength = q.frameCapacity
        for c in 0..<Int(ch) { for i in 0..<Int(rate) { q.floatChannelData![c][i] = Float(sin(Double(i) * 440 * 2 * .pi / rate)) } }
        let o = decks[0].standard(q)!
        precondition(o.format == Deck.format && abs(Int(o.frameLength) - 44100) < 100)
        precondition((10000..<11000).allSatisfy { abs(o.floatChannelData![0][$0] - o.floatChannelData![1][$0]) < 0.01 } && (10000..<11000).contains { abs(o.floatChannelData![1][$0]) > 0.9 })
    }
    // a 120 BPM click track reads as 120
    let sr = 44100.0, f = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!, n = Int(sr * 40)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
    for i in 0..<n { b.floatChannelData![0][i] = i % Int(sr / 2) < 800 ? Float(sin(Double(i) * 0.3)) : 0 }
    let v = estimateBPM(b); precondition(abs(v - 120) < 1.5, "bpm \(v)")
    print("ok"); exit(0)
}
let app = App()
NSApplication.shared.delegate = app
NSApp.setActivationPolicy(.regular)
NSApp.run()
