import Foundation
import GameController
import IOKit.hid
import simd

/// The flying keys that are down.
struct Keys { var left = false, right = false, up = false, down = false, leftHand = false, rightHand = false, front = false }

/// Turns keys and sticks into what a pilot does: two hands, a leaning body and two feet on the bar.
/// A key is only on or off, so time takes the place of travel: the longer you hold it, the deeper the hand goes.
struct Hands {
    enum Style: Int { case simple, progressive, pilot }
    private var left: Float = 0, right: Float = 0, lean: Float = 0, bar: Float = 0

    private static func go(_ x: Float, _ to: Float, _ down: Float, _ up: Float) -> Float { to > x ? min(to, x + down) : max(to, x - up) }

    /// `pace` is how fast the hands move, `low` near the ground, `foot` while running or standing.
    mutating func keys(_ k: Keys, _ dt: Float, style: Style, pace: Float, low: Bool, foot: Bool) -> Input {
        let l = k.left || (style != .pilot && k.leftHand), r = k.right || (style != .pilot && k.rightHand)
        let turn: Float = (r ? 1 : 0) - (l ? 1 : 0)
        var i = Input(turn: turn, brake: k.down ? 1 : 0, bar: k.up ? 1 : 0, front: k.front)
        // Both keys at once: hands parked just short of the stall, for a deep stall. With a direction, one deep and the other a little higher: helicopter.
        if !foot, !low, k.up, k.down {
            let a: Float = turn < 0 ? 0.86 : turn > 0 ? 0.24 : 0.66, b: Float = turn > 0 ? 0.86 : turn < 0 ? 0.24 : 0.66
            left = Hands.go(left, a, 2.4 * dt, 2.4 * dt); right = Hands.go(right, b, 2.4 * dt, 2.4 * dt); lean = turn; bar = 0
            i.hands = V2(left, right); i.lean = turn * 0.5; i.bar = 0; i.brake = min(left, right)
            return i
        }
        if foot || style == .simple { left = 0; right = 0; lean = turn; bar = i.bar; return i }

        var a: Float = 0, b: Float = 0, down: Float = 0.8 * pace
        if style == .pilot {
            // Arrows lean, the other two keys are the hands
            down = (low ? 2.4 : 1.5) * pace
            a = k.leftHand || k.down ? 1 : 0; b = k.rightHand || k.down ? 1 : 0
        } else if turn != 0 {
            // Lean at once, then the inner hand comes down; with the brake key it goes all the way, the outer one stays up
            let inner: Float = k.down ? 1 : 0.62, outer: Float = k.down ? (low ? 0.72 : 0.08) : 0
            down = (k.down ? 2.6 : 0.8) * pace
            a = turn < 0 ? inner : outer; b = turn < 0 ? outer : inner
            // The first touch already counts
            if turn < 0 { left = max(left, min(0.12, a)) } else { right = max(right, min(0.12, b)) }
        } else if k.down { a = 1; b = 1; down = (low ? 2.8 : 1.7) * pace }
        left = Hands.go(left, a, down * dt, 3.4 * dt); right = Hands.go(right, b, down * dt, 3.4 * dt)
        lean = Hands.go(lean, turn, 5 * pace * dt, 5 * pace * dt)
        bar = Hands.go(bar, i.bar, 0.8 * pace * dt, 1.8 * dt)
        i.hands = V2(left, right); i.lean = lean; i.bar = bar; i.brake = min(left, right)
        return i
    }
}

/// One moment of a gamepad or joystick. Sticks -1 to 1, triggers 0 to 1.
struct Pad: Equatable {
    var x: Float = 0, y: Float = 0, lookX: Float = 0, lookY: Float = 0, left: Float = 0, right: Float = 0, front = false
    /// Buttons that mean a key: "go", "esc", "up"..., "e", "ears", "c".
    var pressed: Set<String> = []
    var busy: Bool { max(abs(x), abs(y)) > 0.02 || max(left, right) > 0.02 || front }

    enum Style: Int { case stick, triggers }
    /// No movement around the middle, fine steps next to it, all of it at the end.
    static func shape(_ v: Float, dead: Float, curve: Float) -> Float {
        let a = abs(v); if a <= dead { return 0 }
        let u = min((a - dead) / max(1 - dead, 0.01), 1)
        return (v < 0 ? -1 : 1) * pow(u, curve)
    }
    func input(style: Style, dead: Float, curve: Float, low: Bool, foot: Bool, deep mush: Bool = false) -> Input {
        let sx = Pad.shape(x, dead: dead, curve: curve), sy = Pad.shape(y, dead: max(dead, 0.12), curve: curve)
        var i = Input(turn: sx, brake: max(0, -sy), bar: max(0, sy), front: front)
        if foot { i.turn = abs(sx) > 0.3 ? (sx < 0 ? -1 : 1) : 0; i.brake = max(i.brake, max(left, right) > 0.5 ? 1 : 0); return i }
        var l = max(left, i.brake), r = max(right, i.brake)
        if style == .stick {
            // The stick leans first and then takes the inner hand along; pulled back as well, that hand goes deep and the outer one up
            let reach = max(0, abs(sx) - 0.25) / 0.75, deep = max(0, -sy)
            let inner = max(reach * lerp(0.62, 1, deep), deep), outer = deep * (1 - reach * (low ? 0.28 : mush ? 0.65 : 0.92))      // in a deep stall the outer hand stays half down, for the helicopter
            if sx < 0 { l = max(left, inner); r = max(right, outer) } else { r = max(right, inner); l = max(left, outer) }
        }
        i.hands = V2(l, r); i.lean = sx; i.brake = min(l, r)
        return i
    }
}

/// Listens to gamepads, and to flight sticks and other joysticks the system does not know as gamepads.
final class Pads {
    private var manager: IOHIDManager?, stick = Pad(), known = false
    private(set) var name: String?
    /// Told when something is plugged in or taken away.
    var changed: ((String?) -> Void)?

    func start() {
        for n in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.look() }
        }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let kinds = [kHIDUsage_GD_Joystick, kHIDUsage_GD_GamePad, kHIDUsage_GD_MultiAxisController].map { [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: $0] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(m, kinds as CFArray)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { me, _, _, d in
            if #available(macOS 11, *), GCController.supportsHIDDevice(d) { return }           // the system's own gamepad support is better
            let p = Unmanaged<Pads>.fromOpaque(me!).takeUnretainedValue()
            p.known = true; p.name = IOHIDDeviceGetProperty(d, kIOHIDProductKey as CFString) as? String ?? "Joystick"; p.changed?(p.name)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { me, _, _, _ in
            let p = Unmanaged<Pads>.fromOpaque(me!).takeUnretainedValue()
            if (IOHIDManagerCopyDevices(p.manager!) as? Set<IOHIDDevice>)?.isEmpty ?? true { p.known = false; p.stick = Pad(); p.look() }
        }, me)
        IOHIDManagerRegisterInputValueCallback(m, { me, _, _, v in Unmanaged<Pads>.fromOpaque(me!).takeUnretainedValue().moved(v) }, me)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        look()
    }
    private func look() {
        let was = name
        if let c = GCController.controllers().first(where: { $0.extendedGamepad != nil }) { name = c.vendorName ?? "Gamepad" } else if !known { name = nil }
        if name != was { changed?(name) }
    }

    private func moved(_ v: IOHIDValue) {
        let e = IOHIDValueGetElement(v), d = IOHIDElementGetDevice(e)
        if #available(macOS 11, *), GCController.supportsHIDDevice(d) { return }
        let raw = Float(IOHIDValueGetIntegerValue(v)), lo = Float(IOHIDElementGetLogicalMin(e)), hi = Float(IOHIDElementGetLogicalMax(e))
        stick.take(page: Int(IOHIDElementGetUsagePage(e)), usage: Int(IOHIDElementGetUsage(e)), raw: raw, lo: lo, hi: hi)
    }

    /// What is held right now, or nil without a controller.
    func read() -> Pad? {
        guard let g = GCController.controllers().first(where: { $0.extendedGamepad != nil })?.extendedGamepad else { return known ? stick : nil }
        return Pads.read(g)
    }
    static func read(_ g: GCExtendedGamepad) -> Pad {
        var p = Pad(x: g.leftThumbstick.xAxis.value, y: g.leftThumbstick.yAxis.value, lookX: g.rightThumbstick.xAxis.value, lookY: g.rightThumbstick.yAxis.value, left: g.leftTrigger.value, right: g.rightTrigger.value, front: g.buttonX.isPressed)
        for (b, n) in [(g.buttonA, "go"), (g.buttonB, "ears"), (g.buttonY, "c"), (g.rightShoulder, "e"), (g.leftShoulder, "b"), (g.buttonMenu, "esc"), (g.dpad.up, "up"), (g.dpad.down, "down"), (g.dpad.left, "left"), (g.dpad.right, "right")] where b.isPressed { p.pressed.insert(n) }
        return p
    }
}

extension Pad {
    /// One value of a raw joystick: X and Y fly, twist looks around, the slider is not used, buttons 1 to 6 are go, ears, front, view, boost, pause.
    mutating func take(page: Int, usage: Int, raw: Float, lo: Float, hi: Float) {
        let v = hi > lo ? clamp((raw - lo) / (hi - lo) * 2 - 1, -1, 1) : 0
        if page == kHIDPage_GenericDesktop {
            switch usage {
            case kHIDUsage_GD_X: x = v
            case kHIDUsage_GD_Y: y = -v                                 // forward is the bar, back the brakes
            case kHIDUsage_GD_Rz: lookX = v
            case kHIDUsage_GD_Hatswitch:
                pressed.subtract(["up", "down", "left", "right"])
                if raw >= lo, raw <= hi {
                    let a = Int(((raw - lo) / max(hi - lo + 1, 1) * 8).rounded())
                    if [7, 0, 1].contains(a) { pressed.insert("up") } else if [3, 4, 5].contains(a) { pressed.insert("down") } else { pressed.insert(a == 2 ? "right" : "left") }
                }
            default: break
            }
        } else if page == kHIDPage_Button {
            if usage == 3 { front = raw > 0; return }
            guard let n = [1: "go", 2: "ears", 4: "c", 5: "e", 6: "esc"][usage] else { return }
            if raw > 0 { pressed.insert(n) } else { pressed.remove(n) }
        }
    }
}
