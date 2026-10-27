// Set: hold a key and the trackpad locks into an instrument; where your finger presses picks what plays.
//   ⌘ + click  pads: the trackpad is a 4×4 keypad of macOS sounds (top-left = Glass ... bottom-right = say)
//   ⌥ + slide  mixer: left to right picks a pad row, up and down sets its volume (no click needed)
// The cursor freezes while a key is held, so the trackpad is the instrument, not a mouse.
// Finger position comes from MultitouchSupport, a private framework (what BetterTouchTool uses): it can break in a
// macOS update. Build: ./build.sh → ~/Applications/Set.app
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

// ---------- sounds ----------
let PADS = ["Glass", "Ping", "Purr", "Pop", "Tink", "Funk", "Hero", "Basso", "Bottle", "Frog", "Morse", "Sosumi", "Submarine", "Blow", "say: drop", "say: set"]
let voice = AVSpeechSynthesizer()
var rowVolume: [Float] = [1, 1, 1, 1]

func play(_ i: Int) {
    let name = PADS[i], vol = rowVolume[i / 4]
    if name.hasPrefix("say: ") {
        let u = AVSpeechUtterance(string: String(name.dropFirst(5))); u.volume = vol; u.rate = 0.55
        voice.stopSpeaking(at: .immediate); voice.speak(u)
    } else if let s = NSSound(named: name)?.copy() as? NSSound {  // a copy, so the same pad can overlap itself
        s.volume = vol; s.play()
    }
}

// pad index from a finger position: row 0 is the top of the trackpad
func padAt(_ f: (x: Float, y: Float)) -> Int { min(3, Int(f.x * 4)) + 4 * min(3, Int((1 - f.y) * 4)) }

// ---------- window: the grid lights up where you are ----------
final class Board: NSView {
    var mode = "", lit = -1, litAt = Date.distantPast
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ r: NSRect) {
        NSColor.black.setFill(); bounds.fill()
        let area = bounds.insetBy(dx: 24, dy: 70), gap: CGFloat = 10, w = (area.width - 3 * gap) / 4, h = (area.height - 3 * gap) / 4
        let orange = NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1)
        for i in 0..<16 {
            let cell = NSRect(x: area.minX + CGFloat(i % 4) * (w + gap), y: area.minY + CGFloat(i / 4) * (h + gap), width: w, height: h)
            let hot = i == lit && Date().timeIntervalSince(litAt) < 0.25
            let over = finger.map { padAt($0) == i } ?? false
            (hot ? NSColor.white : i % 4 == 3 ? orange : i < 4 ? NSColor(white: 0.65, alpha: 1) : NSColor(white: 0.2, alpha: 1)).setFill()
            NSBezierPath(roundedRect: cell, xRadius: 18, yRadius: 18).fill()
            if mode == "mixer" {  // the row's volume as a fill from the bottom of each cell
                NSColor(white: 0, alpha: 0.45).setFill()
                NSBezierPath(rect: NSRect(x: cell.minX, y: cell.minY, width: w, height: h * CGFloat(1 - rowVolume[i / 4]))).fill()
            }
            if over && !mode.isEmpty { orange.setStroke(); let p = NSBezierPath(roundedRect: cell.insetBy(dx: 2, dy: 2), xRadius: 16, yRadius: 16); p.lineWidth = 4; p.stroke() }
            let dark = hot || (i < 4 && i % 4 != 3)
            label(PADS[i], in: cell, size: 18, color: dark ? .black : .white)
        }
        let head = mode == "pads" ? "⌘ held: click the trackpad where a pad is" : mode == "mixer" ? "⌥ held: left/right picks a row, up/down sets its volume"
            : "Hold ⌘ and click the trackpad, or hold ⌥ and slide"
        label(head, in: NSRect(x: 0, y: 18, width: bounds.width, height: 36), size: 20, color: .white)
        label(finger == nil ? "trackpad: no finger" : "trackpad finger → \(PADS[padAt(finger!)])", in: NSRect(x: 0, y: bounds.height - 52, width: bounds.width, height: 30), size: 13, color: .gray)
    }

    func label(_ s: String, in r: NSRect, size: CGFloat, color: NSColor) {
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: color]
        let t = NSAttributedString(string: s, attributes: a), sz = t.size()
        t.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
    }

    // ⌘-click anywhere in the window: the press position on the trackpad, not the cursor, picks the pad
    override func mouseDown(with e: NSEvent) {
        guard e.modifierFlags.contains(.command), let f = finger else { return }
        lit = padAt(f); litAt = Date(); play(lit); needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { self.needsDisplay = true }
    }

    override func flagsChanged(with e: NSEvent) {
        let m = e.modifierFlags
        mode = m.contains(.command) ? "pads" : m.contains(.option) ? "mixer" : ""
        CGAssociateMouseAndMouseCursorPosition(mode.isEmpty ? 1 : 0)  // freeze the cursor while a key is held
        needsDisplay = true
    }
}

final class App: NSObject, NSApplicationDelegate {
    let board = Board()
    var window: NSWindow!
    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Set"; window.contentView = board; window.center(); window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(board)
        let menu = NSMenu(), item = NSMenuItem(); menu.addItem(item)
        item.submenu = NSMenu(); item.submenu!.addItem(withTitle: "Quit Set", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = menu
        NSApp.activate(ignoringOtherApps: true)
        if !startTrackpad() { window.title = "Set: couldn’t read the trackpad" }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillResignActive(_ n: Notification) { CGAssociateMouseAndMouseCursorPosition(1); board.mode = "" }  // never leave the cursor frozen

    func touched() {
        if board.mode == "mixer", let f = finger { rowVolume[min(3, Int(f.x * 4))] = max(0, min(1, (f.y - 0.1) / 0.8)) }
        board.needsDisplay = true
    }
}

if CommandLine.arguments.contains("--test") {  // self-check of the trackpad → pad mapping, no window
    precondition(MemoryLayout<MTFinger>.stride == 96)
    precondition(padAt((0.01, 0.99)) == 0 && padAt((0.99, 0.99)) == 3 && padAt((0.01, 0.01)) == 12 && padAt((0.99, 0.01)) == 15 && padAt((1, 0)) == 15)
    print("ok"); exit(0)
}
let app = App()
NSApplication.shared.delegate = app
NSApp.setActivationPolicy(.regular)
NSApp.run()
