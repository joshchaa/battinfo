import Cocoa
import IOKit

// A single read of AppleSmartBattery. Everything here comes from one
// IORegistry snapshot -- no subprocesses, so a 5s poll costs nothing.
struct Reading {
    var adapterWatts: Int?    // negotiated PD contract, not the marketing name
    var adapterName: String?  // self-reported by the adapter over USB-PD
    var intakeWatts: Double?  // volts * amps actually entering the cells
    var wallWatts: Double?    // total being pulled from the adapter
    var volts: Double?
    var amps: Double?
    var percent: Int?
    var charging = false
    var connected = false
    var full = false

    var minsToFull: Int?
    var minsToEmpty: Int?
    var cycles: Int?
    var healthPct: Int?
    var tempC: Double?
    var pdVolts: Double?
    var pdAmps: Double?
    var pdBestWatts: Int?     // best profile the adapter advertises
    var serial: String?

    // Plugged in, not full, but not charging: macOS is holding the charge.
    var held: Bool { connected && !charging && !full }
    // Negotiated less than the adapter can offer: usually a cable or port limit.
    var throttled: Bool {
        guard let w = adapterWatts, let best = pdBestWatts else { return false }
        return best > w + 1
    }
}

func readBattery() -> Reading {
    var r = Reading()
    let svc = IOServiceGetMatchingService(kIOMainPortDefault,
                                          IOServiceMatching("AppleSmartBattery"))
    guard svc != 0 else { return r }
    defer { IOObjectRelease(svc) }

    var raw: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(svc, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS,
          let p = raw?.takeRetainedValue() as? [String: Any] else { return r }

    r.charging  = p["IsCharging"] as? Bool ?? false
    r.connected = p["ExternalConnected"] as? Bool ?? false
    r.full      = p["FullyCharged"] as? Bool ?? false
    r.percent   = p["CurrentCapacity"] as? Int
    r.cycles    = p["CycleCount"] as? Int
    r.serial    = p["Serial"] as? String

    if let mv = p["Voltage"] as? Int { r.volts = Double(mv) / 1000 }
    // Amperage is signed: negative while discharging. Guard against the
    // unsigned-wrapped garbage the registry occasionally hands back.
    if let ma = p["Amperage"] as? Int, abs(ma) < 100_000 { r.amps = Double(ma) / 1000 }
    if let v = r.volts, let a = r.amps { r.intakeWatts = v * a }

    // 65535 is the sentinel for "not yet estimated".
    if let t = p["AvgTimeToFull"] as? Int, t > 0, t < 65535 { r.minsToFull = t }

    // Runtime left at the draw happening right now, rather than the smoothed
    // average macOS shows. Falls back to Apple's figure when the draw is too
    // small to divide by.
    if !r.connected {
        if let cap = p["AppleRawCurrentCapacity"] as? Int, let a = r.amps, a < -0.01 {
            r.minsToEmpty = Int((Double(cap) / (abs(a) * 1000) * 60).rounded())
        } else if let t = p["AvgTimeToEmpty"] as? Int, t > 0, t < 65535 {
            r.minsToEmpty = t
        }
    }
    if let t = p["Temperature"] as? Int, t > 0 { r.tempC = Double(t) / 100 }

    // Apple computes Maximum Capacity the same way. It can exceed 100% on a
    // new pack, which reads as a bug, so clamp it.
    if let nom = p["NominalChargeCapacity"] as? Int,
       let des = p["DesignCapacity"] as? Int, des > 0 {
        r.healthPct = min(100, Int((Double(nom) / Double(des) * 100).rounded()))
    }

    if let d = p["AdapterDetails"] as? [String: Any] {
        r.adapterWatts = d["Watts"] as? Int
        r.adapterName  = d["Name"] as? String
        if let mv = d["AdapterVoltage"] as? Int { r.pdVolts = Double(mv) / 1000 }
        if let ma = d["Current"] as? Int { r.pdAmps = Double(ma) / 1000 }
        if let menu = d["UsbHvcMenu"] as? [[String: Any]] {
            r.pdBestWatts = menu.compactMap {
                guard let v = $0["MaxVoltage"] as? Int, let a = $0["MaxCurrent"] as? Int
                else { return nil }
                return v * a / 1_000_000
            }.max()
        }
    }
    if let t = p["PowerTelemetryData"] as? [String: Any],
       let mw = t["SystemPowerIn"] as? Int, mw > 0 {
        r.wallWatts = Double(mw) / 1000
    }
    return r
}

// Menu bar text size and item height. Both are safe to tweak; the layout
// below is derived from font metrics, so the stack stays centered.
let barFontSize: CGFloat = 8
let barHeight: CGFloat = 20

// Renders "top over bottom" as a stacked fraction, the way \frac does.
// Passing nil for bottom draws a single centered number with no rule.
func fractionImage(_ top: String, over bottom: String?) -> NSImage {
    let font = NSFont.monospacedDigitSystemFont(ofSize: barFontSize, weight: .semibold)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
    let t = NSAttributedString(string: top, attributes: attrs)
    let b = bottom.map { NSAttributedString(string: $0, attributes: attrs) }

    let tw = ceil(t.size().width)
    let bw = b.map { ceil($0.size().width) } ?? 0
    let w = max(tw, bw) + 2
    let mid = (barHeight / 2).rounded()
    let desc = -font.descender, cap = font.capHeight
    let gap: CGFloat = 2   // ink-to-rule clearance, above and below

    let img = NSImage(size: NSSize(width: w, height: barHeight), flipped: false) { _ in
        guard let b else {
            // Single number, vertically centered on its cap height.
            t.draw(at: NSPoint(x: (w - tw) / 2, y: mid - cap / 2 - desc))
            return true
        }
        t.draw(at: NSPoint(x: (w - tw) / 2, y: mid + gap - desc))
        b.draw(at: NSPoint(x: (w - bw) / 2, y: mid - gap - cap - desc))
        NSColor.black.setFill()
        NSRect(x: 0.5, y: mid, width: w - 1, height: 1).fill()
        return true
    }
    img.isTemplate = true   // macOS tints it for light/dark menu bars
    return img
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var timer: Timer?
    var shown = ""   // avoids redrawing the image when nothing changed

    func applicationDidFinishLaunching(_ note: Notification) {
        item.button?.imagePosition = .imageOnly
        menu.delegate = self
        item.menu = menu
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    // One 251us registry read. At this interval it is ~50us of CPU per second.
    func tick() {
        let r = readBattery()
        let top: String, bottom: String?

        if r.connected {
            top = r.intakeWatts.map { String(format: "%.0f", max(0, $0)) } ?? "0"
            bottom = r.adapterWatts.map(String.init) ?? "?"
        } else {
            top = r.intakeWatts.map { String(format: "%.0f", abs($0)) } ?? "--"
            bottom = nil
        }

        let key = "\(top)/\(bottom ?? "")"
        guard key != shown else { return }
        shown = key
        item.button?.image = fractionImage(top, over: bottom)
    }

    // The menu is only built at the moment it is opened.
    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        build(menu, readBattery())
    }

    // Column x-offsets: value1, label2, value2. Tweak if labels ever collide.
    private static let tabs: [CGFloat] = [54, 118, 172]

    // One menu line carrying two label/value pairs, so a readout costs half
    // a row instead of a whole one.
    private func pair(_ m: NSMenu, _ l1: String, _ v1: String,
                      _ l2: String = "", _ v2: String = "") {
        let ps = NSMutableParagraphStyle()
        ps.tabStops = App.tabs.map { NSTextTab(textAlignment: .left, location: $0) }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let s = NSMutableAttributedString(
            string: "\(l1)\t\(v1)\t\(l2)\t\(v2)",
            attributes: [.font: font, .paragraphStyle: ps,
                         .foregroundColor: NSColor.labelColor])
        // Dim both labels so the numbers carry the line.
        for label in [l1, l2] where !label.isEmpty {
            let r = (s.string as NSString).range(of: label)
            if r.location != NSNotFound {
                s.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
            }
        }
        let i = NSMenuItem()
        i.attributedTitle = s
        m.addItem(i)
    }

    private func note(_ m: NSMenu, _ text: String, warn: Bool = false) {
        let i = NSMenuItem()
        i.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.menuFont(ofSize: 11),
                         .foregroundColor: warn ? NSColor.systemOrange
                                                : NSColor.secondaryLabelColor])
        m.addItem(i)
    }

    private func build(_ m: NSMenu, _ r: Reading) {
        m.autoenablesItems = false   // keep our own label/value colors

        note(m, r.adapterName ?? (r.connected ? "Adapter connected" : "On battery"))
        m.addItem(.separator())

        if let w = r.intakeWatts {
            pair(m, r.connected ? "In" : "Out", String(format: "%.1f W", abs(w)),
                 "From", r.wallWatts.map { String(format: "%.1f W", $0) } ?? "--")
        }
        if let v = r.volts, let a = r.amps {
            pair(m, "V", String(format: "%.2f V", v), "A", String(format: "%.2f A", abs(a)))
        }

        let chg = r.percent.map { "\($0) %" } ?? "--"
        if r.full {
            pair(m, "Chg", chg, "", "charged")
        } else if let t = r.minsToFull, r.connected {
            pair(m, "Chg", chg, "Full in", "\(t) min")
        } else if r.held {
            pair(m, "Chg", chg, "", "held")
        } else if let t = r.minsToEmpty {
            pair(m, "Chg", chg, "Empty in", "\(t) min")
        } else {
            pair(m, "Chg", chg)
        }

        pair(m, "Temp", r.tempC.map { String(format: "%.1f C", $0) } ?? "--",
             "Health", r.healthPct.map { "\($0) %" } ?? "--")

        let pd = (r.pdVolts != nil && r.pdAmps != nil)
            ? String(format: "%.0fV %.1fA", r.pdVolts!, r.pdAmps!) : "--"
        pair(m, "PD", pd, "Cyc", r.cycles.map(String.init) ?? "--")

        if r.throttled, let best = r.pdBestWatts, let w = r.adapterWatts {
            note(m, "Limited to \(w) W of \(best) W: check cable or port", warn: true)
        }

        m.addItem(.separator())
        // No Quit item: the LaunchAgent sets KeepAlive, so quitting would only
        // relaunch. Stop it with `brew services stop battinfo`.
        let copy = NSMenuItem(title: "Copy diagnostics",
                              action: #selector(copyDiagnostics), keyEquivalent: "c")
        copy.target = self
        m.addItem(copy)
    }

    @objc private func copyDiagnostics() {
        let r = readBattery()
        func f(_ d: Double?, _ u: String, _ p: Int = 1) -> String {
            d.map { String(format: "%.\(p)f %@", $0, u) } ?? "n/a"
        }
        let text = """
        adapter    \(r.adapterName ?? "none") (\(r.adapterWatts.map { "\($0) W" } ?? "n/a") negotiated)
        pd         \(f(r.pdVolts, "V", 0)) @ \(f(r.pdAmps, "A", 1)), best offered \(r.pdBestWatts.map { "\($0) W" } ?? "n/a")
        intake     \(f(r.intakeWatts, "W"))
        from wall  \(f(r.wallWatts, "W"))
        voltage    \(f(r.volts, "V", 2))
        current    \(f(r.amps, "A", 2))
        charge     \(r.percent.map { "\($0) %" } ?? "n/a")\(r.held ? " (held)" : "")
        to full    \(r.minsToFull.map { "\($0) min" } ?? "n/a")
        to empty   \(r.minsToEmpty.map { "\($0) min" } ?? "n/a")
        temp       \(f(r.tempC, "C"))
        health     \(r.healthPct.map { "\($0) %" } ?? "n/a")
        cycles     \(r.cycles.map(String.init) ?? "n/a")
        serial     \(r.serial ?? "n/a")
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
