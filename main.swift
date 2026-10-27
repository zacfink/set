// Set: a two-deck mixer you play by holding a key; the trackpad then locks into a control and where your finger is
// picks the value (not where the cursor is). The cursor freezes while a key is held.
//   ⌥ + slide   crossfader: left = Deck A, right = Deck B
//   ⌃ + slide   filter: left muffles (low-pass), middle is clean, right thins (high-pass)
//   ⇧ + click   left half = Deck A, right half = Deck B; top = play/pause, bottom = back to the start
//   ⌘ + click   pads: the trackpad is a 4×4 keypad of macOS sounds, over the mix
// Drop an audio file on the left or right half of the window to load it on that deck.
// Finger position comes from MultitouchSupport, a private framework (what BetterTouchTool uses): it can break in a
// macOS update. Build: ./build.sh → ~/Applications/Set.app (with the two songs in songs/)
import AVFoundation
import Cocoa

// ---------- trackpad: absolute finger position, 0...1 from the bottom-left ----------
struct MTPoint { var x: Float; var y: Float }
struct MTVector { var pos: MTPoint; var vel: MTPoint }
struct MTFinger {  // layout of MultitouchSupport's per-finger record (96 bytes)
    var frame: Int32; var timestamp: Double; var identifier: Int32; var state: Int32; var foo3: Int32; var foo4: Int32
    var normalized: MTVector; var size: Float; var zero1: Int32; var angle: Float; var majorAxis: Float; var minorAxis: Float
    var mm: MTVector; var zero2a: Int32; var zero2b: Int32; var unk2: Float
}
typealias MTCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

var finger: (x: Float, y: Float)? = nil  // newest touch, read on the main thread
let onTouch: MTCallback = { _, data, n, _, _ in
    let f = n > 0 ? data?.assumingMemoryBound(to: MTFinger.self).pointee.normalized.pos : nil
    DispatchQueue.main.async { finger = f.map { ($0.x, $0.y) }; app.touched() }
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

// ---------- the mix: two looping decks → crossfader volumes → one filter → speakers ----------
final class Deck {
    let player = AVAudioPlayerNode()
    var buffer: AVAudioPCMBuffer?
    var name = "Drop a song here"
    var playing = false, scheduled = false

    func load(_ url: URL, to mixer: AVAudioMixerNode) {
        guard let f = (try? AVAudioFile(forReading: url)) ?? converted(url).flatMap({ try? AVAudioFile(forReading: $0) }),
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil
        else { name = "Couldn't read \(url.lastPathComponent)"; return }
        player.stop(); scheduled = false
        engine.disconnectNodeOutput(player)
        engine.connect(player, to: mixer, format: b.format)
        buffer = b; name = url.deletingPathExtension().lastPathComponent
        if playing { begin() }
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
    func begin() { if let b = buffer { player.scheduleBuffer(b, at: nil, options: .loops); player.play(); scheduled = true } }
    func toggle() {
        guard buffer != nil else { return }
        if playing { player.pause() } else if scheduled { player.play() } else { begin() }
        playing.toggle()
    }
    func restart() { player.stop(); scheduled = false; if playing { begin() } }
    var progress: Double {  // 0...1 through the song
        guard let b = buffer, b.frameLength > 0, let t = player.lastRenderTime, let p = player.playerTime(forNodeTime: t) else { return 0 }
        return Double(max(0, p.sampleTime) % Int64(b.frameLength)) / Double(b.frameLength)
    }
}

let engine = AVAudioEngine(), filter = AVAudioUnitEQ(numberOfBands: 1), mixer = AVAudioMixerNode()
let decks = [Deck(), Deck()]
var fade: Float = 0.5, cut: Float = 0.5  // crossfader and filter, 0...1

func setupAudio() {
    engine.attach(mixer); engine.attach(filter)
    for d in decks { engine.attach(d.player); engine.connect(d.player, to: mixer, format: nil) }
    engine.connect(mixer, to: filter, format: nil)
    engine.connect(filter, to: engine.mainMixerNode, format: nil)
    try? engine.start()
    for (d, name) in zip(decks, ["Space Cadet", "After Party"]) {
        if let u = Bundle.main.url(forResource: name, withExtension: "mp3", subdirectory: "songs") { d.load(u, to: mixer) }
    }
    applyMix()
}

func applyMix() {  // equal-power crossfade, so the middle isn't a dip
    decks[0].player.volume = cos(fade * .pi / 2)
    decks[1].player.volume = sin(fade * .pi / 2)
    let b = filter.bands[0]
    if cut < 0.45 { b.bypass = false; b.filterType = .lowPass; b.frequency = 150 * pow(130, cut / 0.45) }
    else if cut > 0.55 { b.bypass = false; b.filterType = .highPass; b.frequency = 20 * pow(150, (cut - 0.55) / 0.45) }
    else { b.bypass = true }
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
func padAt(_ f: (x: Float, y: Float)) -> Int { min(3, Int(f.x * 4)) + 4 * min(3, Int((1 - f.y) * 4)) }

// ---------- window ----------
let ORANGE = NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1)
final class Board: NSView {
    var mode = "", lit = "", litAt = Date.distantPast
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        let W = bounds.width, deckH: CGFloat = 120
        for (i, d) in decks.enumerated() {  // the two decks, side by side
            let box = NSRect(x: 20 + CGFloat(i) * (W - 20) / 2, y: 20, width: (W - 60) / 2, height: deckH)
            fill(box, NSColor(white: 0.11, alpha: 1), 18)
            let vol = i == 0 ? cos(fade * .pi / 2) : sin(fade * .pi / 2)
            text("DECK \(i == 0 ? "A" : "B") · \(d.playing ? "playing" : "paused")", NSPoint(x: box.minX + 16, y: box.minY + 14), 12, d.playing ? ORANGE : .gray)
            text(d.name, NSPoint(x: box.minX + 16, y: box.minY + 34), 20, .white, width: box.width - 32)
            let bar = NSRect(x: box.minX + 16, y: box.minY + 76, width: box.width - 32, height: 8)
            fill(bar, NSColor(white: 0.25, alpha: 1), 4)
            fill(NSRect(x: bar.minX, y: bar.minY, width: max(8, bar.width * CGFloat(d.progress)), height: 8), ORANGE, 4)
            text("volume \(Int(vol * 100))%", NSPoint(x: box.minX + 16, y: box.minY + 94), 12, .gray)
        }
        // the trackpad: what it is right now, with your finger on it
        let pad = NSRect(x: 20, y: deckH + 40, width: W - 40, height: bounds.height - deckH - 100)
        fill(pad, NSColor(white: 0.07, alpha: 1), 26)
        switch mode {
        case "pads":
            for i in 0..<16 {
                let c = cell(pad, i % 4, i / 4, 4, 4), hot = lit == PADS[i] && Date().timeIntervalSince(litAt) < 0.25
                fill(c, hot ? .white : i % 4 == 3 ? ORANGE : NSColor(white: 0.22, alpha: 1), 16)
                centered(PADS[i], c, 17, hot ? .black : .white)
            }
        case "decks":
            for (i, n) in DECK_ZONES.enumerated() {
                let c = cell(pad, i % 2, i / 2, 2, 2), hot = lit == n && Date().timeIntervalSince(litAt) < 0.25
                fill(c, hot ? ORANGE : NSColor(white: 0.22, alpha: 1), 16); centered(n, c, 20, hot ? .black : .white)
            }
        case "fade", "filter":
            let v = CGFloat(mode == "fade" ? fade : cut), track = NSRect(x: pad.minX + 40, y: pad.midY - 3, width: pad.width - 80, height: 6)
            fill(track, NSColor(white: 0.3, alpha: 1), 3)
            ORANGE.setFill(); NSBezierPath(ovalIn: NSRect(x: track.minX + v * track.width - 28, y: pad.midY - 28, width: 56, height: 56)).fill()
            let (l, m, rt) = mode == "fade" ? ("A", "crossfader", "B") : ("muffled", cut > 0.45 && cut < 0.55 ? "filter off" : "filter", "thin")
            centered(l, NSRect(x: track.minX - 20, y: pad.midY + 40, width: 40, height: 24), 15, .gray)
            centered(m, NSRect(x: pad.minX, y: pad.midY + 40, width: pad.width, height: 24), 15, .white)
            centered(rt, NSRect(x: track.maxX - 40, y: pad.midY + 40, width: 80, height: 24), 15, .gray)
        default:
            centered("Hold a key, then use the trackpad:", NSRect(x: pad.minX, y: pad.minY + 30, width: pad.width, height: 30), 20, .white)
            for (i, s) in ["⌥ Option + slide: crossfade A ↔ B", "⌃ Control + slide: filter (left muffles, right thins)", "⇧ Shift + click: play / pause / restart a deck", "⌘ Command + click: sound pads over the mix"].enumerated() {
                centered(s, NSRect(x: pad.minX, y: pad.minY + 90 + CGFloat(i) * 40, width: pad.width, height: 30), 17, NSColor(white: 0.75, alpha: 1))
            }
            centered("Drop a song on the left or right half to load it on that deck", NSRect(x: pad.minX, y: pad.maxY - 50, width: pad.width, height: 24), 13, .gray)
        }
        if let f = finger, !mode.isEmpty {  // where your finger is, mapped onto the drawing
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: pad.minX + CGFloat(f.x) * pad.width - 9, y: pad.maxY - CGFloat(f.y) * pad.height - 9, width: 18, height: 18)).fill()
        }
        centered(finger == nil ? "trackpad: no finger" : "finger on the trackpad", NSRect(x: 0, y: bounds.height - 44, width: W, height: 24), 12, .gray)
    }

    func cell(_ r: NSRect, _ col: Int, _ row: Int, _ cols: Int, _ rows: Int) -> NSRect {
        let g: CGFloat = 10, w = (r.width - 20 - CGFloat(cols - 1) * g) / CGFloat(cols), h = (r.height - 20 - CGFloat(rows - 1) * g) / CGFloat(rows)
        return NSRect(x: r.minX + 10 + CGFloat(col) * (w + g), y: r.minY + 10 + CGFloat(row) * (h + g), width: w, height: h)
    }
    func fill(_ r: NSRect, _ c: NSColor, _ radius: CGFloat) { c.setFill(); NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() }
    func text(_ s: String, _ p: NSPoint, _ size: CGFloat, _ c: NSColor, width: CGFloat = 2000) {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: c])
            .draw(with: NSRect(x: p.x, y: p.y, width: width, height: size * 1.4), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    func centered(_ s: String, _ r: NSRect, _ size: CGFloat, _ c: NSColor) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: c]), z = t.size()
        t.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
    }

    // a click while ⌘ or ⇧ is held: the press position on the trackpad picks what happens
    override func mouseDown(with e: NSEvent) {
        guard let f = finger else { return }
        if mode == "pads" { let i = padAt(f); play(i); flash(PADS[i]) }
        if mode == "decks" {
            let side = f.x < 0.5 ? 0 : 1, top = f.y >= 0.5
            top ? decks[side].toggle() : decks[side].restart()
            flash(DECK_ZONES[side + (top ? 0 : 2)])
        }
    }
    func flash(_ s: String) {
        lit = s; litAt = Date(); needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { self.needsDisplay = true }
    }

    override func flagsChanged(with e: NSEvent) {
        let m = e.modifierFlags, was = mode
        mode = m.contains(.command) ? "pads" : m.contains(.option) ? "fade" : m.contains(.control) ? "filter" : m.contains(.shift) ? "decks" : ""
        if was.isEmpty && !mode.isEmpty, let w = window {  // park the cursor on this window so clicks land here, then freeze it
            let c = w.convertPoint(toScreen: NSPoint(x: w.frame.width / 2, y: w.frame.height / 2))
            CGWarpMouseCursorPosition(CGPoint(x: c.x, y: (NSScreen.screens.first?.frame.height ?? 0) - c.y))
        }
        CGAssociateMouseAndMouseCursorPosition(mode.isEmpty ? 1 : 0)
        needsDisplay = true
    }

    // drop a song: left half → Deck A, right half → Deck B
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let u = (s.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first else { return false }
        decks[convert(s.draggingLocation, from: nil).x < bounds.midX ? 0 : 1].load(u, to: mixer)
        applyMix(); needsDisplay = true; return true
    }
}

final class App: NSObject, NSApplicationDelegate {
    let board = Board()
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        setupAudio()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Set"; window.contentView = board; window.center(); window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(board); board.registerForDraggedTypes([.fileURL])
        let menu = NSMenu(), item = NSMenuItem(); menu.addItem(item)
        item.submenu = NSMenu(); item.submenu!.addItem(withTitle: "Quit Set", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = menu
        NSApp.activate(ignoringOtherApps: true)
        if !startTrackpad() { window.title = "Set: couldn’t read the trackpad" }
        Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { _ in if decks.contains(where: { $0.playing }) { self.board.needsDisplay = true } }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillResignActive(_ n: Notification) { CGAssociateMouseAndMouseCursorPosition(1); board.mode = "" }  // never leave the cursor frozen

    func touched() {
        if let f = finger {
            if board.mode == "fade" { fade = max(0, min(1, (f.x - 0.05) / 0.9)); applyMix() }
            if board.mode == "filter" { cut = max(0, min(1, (f.x - 0.05) / 0.9)); applyMix() }
        }
        board.needsDisplay = true
    }
}

if CommandLine.arguments.contains("--test") {  // self-checks, no window
    precondition(MemoryLayout<MTFinger>.stride == 96)
    precondition(padAt((0.01, 0.99)) == 0 && padAt((0.99, 0.99)) == 3 && padAt((0.01, 0.01)) == 12 && padAt((0.99, 0.01)) == 15 && padAt((1, 0)) == 15)
    fade = 0.5; applyMix(); precondition(abs(decks[0].player.volume - decks[1].player.volume) < 0.001)  // the middle is even
    fade = 0; applyMix(); precondition(decks[0].player.volume == 1 && decks[1].player.volume == 0)
    cut = 0.5; applyMix(); precondition(filter.bands[0].bypass)  // the filter is off in the middle
    cut = 0; applyMix(); precondition(filter.bands[0].filterType == .lowPass && filter.bands[0].frequency < 200)
    print("ok"); exit(0)
}
let app = App()
NSApplication.shared.delegate = app
NSApp.setActivationPolicy(.regular)
NSApp.run()
