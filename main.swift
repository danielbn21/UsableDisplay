import Cocoa
import SwiftUI
import ScreenCaptureKit
import ServiceManagement

// MARK: - Config (everything user-tunable lives here, nothing hard-coded)

struct Config: Codable, Equatable {
    var top = 16            // black border, in physical panel pixels
    var bottom = 0
    var left = 0
    var right = 0
    var lockMode = "aspect"     // what the user locks: borders | aspect | size
    var anchor = "topLeft"      // corner the screen is aligned to: topLeft | topRight | bottomLeft | bottomRight
    var aspectPreset = "panel"  // panel | 16:9 | 16:10 | 4:3 | 21:9 | custom
    var customW = 16.0
    var customH = 9.0
    var hiDPI = true        // virtual screen at 2x (UI looks like half the pixel size)
    var refresh = 60
    var displayUUID = ""    // "" = automatic (largest display)
    var enabled = true
    var panelInches = 48.0      // real diagonal of the physical panel
    var targetInches = 24.0     // screen diagonal to emulate in the "size" lock
    var startDelay = 10         // seconds to wait after wake before building the virtual screen
    var refW = 0                // panel resolution these settings were last applied at (0 = unknown)
    var refH = 0
    var loginDelay = 30         // seconds to wait when the app starts shortly after boot / login
    var autoStartOnLaunch = true
    var confineMouse = true     // keep the pointer on the virtual screen (stops it escaping onto the black border)
    var debugStage = 4          // 1...4: stop setup early to find a problem step; 4 = full
    var extraBorder = 0         // ambient border thickness in physical panel pixels, drawn around the usable screen (0 = none)
    var ambientMode = "off"     // color of that border: off (black) | fixed | average (follows the screen edges)
    var ambientR = 1.0          // fixed color (sRGB, 0...1)
    var ambientG = 1.0
    var ambientB = 1.0
    var ambientZones = 8        // average mode: color zones along the long edges
    var ambientSmooth = 0.7     // average mode: 0 = instant, towards 1 = slow, smooth changes
    var ambientBrightness = 1.0 // average mode: scales the stroke brightness
    var strokeFade = 0          // stroke: px (inside its outer edge) over which it fades into the fill
    var fillMode = "off"        // color of the area outside the stroke: off (black) | fixed | average (follows the screen edges)
    var fillR = 0.15            // fixed fill color (sRGB, 0...1)
    var fillG = 0.15
    var fillB = 0.15
    var fillBrightness = 1.0    // average mode: scales the fill brightness
    var fillFade = 0            // fill: px (outside the stroke's edge) over which the fill blends in
    var pauseWhenLocked = true  // remove the virtual screen while the lock screen is showing (it cannot be captured)
    var unlockDelay = 2         // seconds to wait after unlocking before rebuilding the virtual screen
    var fillKeepBorders = true  // keep the dead-pixel borders set on Size & Borders black (the fill stops at them)
    var allowURLCommands = false // let usabledisplay:// links (enable, disable, toggle, reapply, settings) control the app

    /// Decodes saved settings, filling keys added by newer versions with defaults and converting
    /// settings saved before the lock model existed, so an app update never wipes the user's settings.
    static func load(from data: Data) -> Config? {
        guard var saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defData = try? JSONEncoder().encode(Config()),
              var merged = (try? JSONSerialization.jsonObject(with: defData)) as? [String: Any] else { return nil }
        if saved["lockMode"] == nil {
            let keep = saved["keepAspect"] as? Bool ?? true
            let preset = saved["aspectPreset"] as? String ?? "panel"
            if (saved["sizeMode"] as? String) == "diagonal" {
                saved["lockMode"] = "size"
                if keep || preset == "free" { saved["aspectPreset"] = "panel" }
            } else if keep {
                saved["lockMode"] = "aspect"; saved["aspectPreset"] = "panel"
            } else if preset == "free" {
                saved["lockMode"] = "borders"
            } else {
                saved["lockMode"] = "aspect"
            }
        }
        if (saved["aspectPreset"] as? String) == "free" { saved["aspectPreset"] = "panel" }
        for (k, v) in saved where merged[k] != nil { merged[k] = v }
        guard let out = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(Config.self, from: out)
    }

    func ratio(panelW: Int, panelH: Int) -> Double {
        switch aspectPreset {
        case "panel":  return Double(panelW) / Double(max(panelH, 1))
        case "16:10":  return 16.0 / 10.0
        case "4:3":    return 4.0 / 3.0
        case "21:9":   return 21.0 / 9.0
        case "custom": return max(customW, 0.001) / max(customH, 0.001)
        default:       return 16.0 / 9.0
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings()
    @Published var cfg: Config { didSet { save() } }
    private let key = "config.v1"
    init() {
        if let d = UserDefaults.standard.data(forKey: key), let c = Config.load(from: d) { cfg = c }
        else { cfg = Config() }
    }
    private func save() {
        if let d = try? JSONEncoder().encode(cfg) { UserDefaults.standard.set(d, forKey: key) }
    }
}

// MARK: - Geometry

struct Geometry {
    var pw: Int, ph: Int        // panel size in pixels
    var vw: Int, vh: Int        // virtual screen size in pixels
    var x: Int, y: Int          // offset of the virtual screen from the panel's top-left
    var note: String? = nil     // a warning about the current settings, if any
    var adjustment: String? = nil   // something the app changed automatically (shown as information, not a warning)
    var band = 0                    // ambient border thickness in px
    var safeL = 0, safeT = 0, safeR = 0, safeB = 0   // the borders the user set: the ambient border never paints inside these

    // The ambient border: the virtual screen grown by `band` px, kept out of the user's own (dead pixel) borders
    var bandX0: Int { max(x - band, safeL) }
    var bandX1: Int { min(x + vw + band, pw - safeR) }
    var bandY0: Int { max(y - band, safeT) }
    var bandY1: Int { min(y + vh + band, ph - safeB) }

    // The black borders that result (what you actually get)
    var borderTop: Int { y }
    var borderLeft: Int { x }
    var borderBottom: Int { ph - y - vh }
    var borderRight: Int { pw - x - vw }
    var ratio: Double { Double(vw) / Double(max(vh, 1)) }
    // Offset of the virtual screen's center from the panel's center (+x right, +y down)
    var centerOffsetX: Int { x + vw / 2 - pw / 2 }
    var centerOffsetY: Int { y + vh / 2 - ph / 2 }
}

extension Geometry {
    /// The area the fill may cover (panel pixels, origin top left): the whole panel, or only what lies
    /// inside the borders the user set (so a dead-pixel strip stays black).
    func fillArea(keepBorders: Bool) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        guard keepBorders else { return (0, 0, pw, ph) }
        return (min(safeL, x), min(safeT, y), max(pw - safeR, x + vw), max(ph - safeB, y + vh))
    }

    /// How far the stroke's fade can reach beyond the stroke on each side: `fillFade`, limited by the fill area.
    func fadeReach(_ fillFade: Int, keepBorders: Bool) -> (l: Int, r: Int, t: Int, b: Int) {
        let f = fillArea(keepBorders: keepBorders), ff = max(fillFade, 0)
        return (min(ff, max(bandX0 - f.x0, 0)), min(ff, max(f.x1 - bandX1, 0)),
                min(ff, max(bandY0 - f.y0, 0)), min(ff, max(f.y1 - bandY1, 0)))
    }

    /// The largest fill fade that has any room to show (0 when there is no stroke).
    func maxFillFade(keepBorders: Bool) -> Int {
        guard band > 0 else { return 0 }
        let r = fadeReach(Int.max, keepBorders: keepBorders)
        return max(r.l, r.r, r.t, r.b)
    }
}

/// Works out the virtual screen from the settings.
///  - borders: the four borders define the screen; aspect ratio and size follow.
///  - aspect:  the borders define an area; the largest screen of the chosen ratio is placed in it, against the anchor corner or centered.
///  - size:    size (diagonal) and ratio are fixed; the two borders next to the anchor corner position the screen
///             (with center, the four borders define an area and the screen is centered in it).
func geometry(_ user: Config, panelW pw: Int, panelH ph: Int) -> Geometry {
    // The ambient border sits between the user's borders and the screen, so every border grows by its thickness.
    let band = min(max(user.extraBorder, 0), 1000)
    var c = user
    c.top += band; c.bottom += band; c.left += band; c.right += band
    let minSide = 64
    let isCenter = c.anchor == "center"
    let anchorLeft = isCenter || c.anchor == "topLeft" || c.anchor == "bottomLeft"   // (the Borders lock treats center as top left)
    let anchorTop = isCenter || c.anchor == "topLeft" || c.anchor == "topRight"
    var note: String?
    func even(_ v: Int) -> Int { max(v - v % 2, 2) }   // even sizes keep 2x HiDPI exact

    let aw = pw - c.left - c.right      // area the borders leave
    let ah = ph - c.top - c.bottom
    let areaW = max(aw, minSide), areaH = max(ah, minSide)

    var w: Int, h: Int, x: Int, y: Int
    switch c.lockMode {
    case "borders":
        if aw < 640 || ah < 360 { note = "The borders leave very little room for the screen." }
        w = even(min(areaW, pw)); h = even(min(areaH, ph))
        x = anchorLeft ? c.left : pw - c.right - w
        y = anchorTop ? c.top : ph - c.bottom - h
    case "aspect":
        if aw < 640 || ah < 360 { note = "The borders leave very little room for the screen." }
        let r = c.ratio(panelW: pw, panelH: ph)
        if Double(areaW) / Double(areaH) > r { h = areaH; w = Int(Double(h) * r) }
        else { w = areaW; h = Int(Double(w) / r) }
        w = even(min(max(w, minSide), pw)); h = even(min(max(h, minSide), ph))
        // aligned to the anchor corner, or centered, inside the area the borders leave
        x = isCenter ? c.left + (areaW - w) / 2 : (anchorLeft ? c.left : c.left + areaW - w)
        y = isCenter ? c.top + (areaH - h) / 2 : (anchorTop ? c.top : c.top + areaH - h)
    default:   // "size"
        let r = c.ratio(panelW: pw, panelH: ph)
        let panelDiag = (Double(pw) * Double(pw) + Double(ph) * Double(ph)).squareRoot()
        let d = panelDiag * max(c.targetInches, 1) / max(c.panelInches, 1)   // same pixel density as the panel
        w = Int(d * r / (1 + r * r).squareRoot())
        h = Int(d / (1 + r * r).squareRoot())
        if w > pw || h > ph {
            let f = min(Double(pw) / Double(max(w, 1)), Double(ph) / Double(max(h, 1)))
            w = Int(Double(w) * f); h = Int(Double(h) * f)
            note = "That screen size does not fit on the panel, so it was reduced."
        }
        w = even(max(w, minSide)); h = even(max(h, minSide))
        x = isCenter ? c.left + (areaW - w) / 2 : (anchorLeft ? c.left : pw - c.right - w)
        y = isCenter ? c.top + (areaH - h) / 2 : (anchorTop ? c.top : ph - c.bottom - h)
        if x < 0 || y < 0 || x + w > pw || y + h > ph {
            note = "The screen does not fit with those borders, so it was moved to fit."
        }
    }
    x = min(max(x, 0), max(pw - w, 0))
    y = min(max(y, 0), max(ph - h, 0))

    // macOS will not create a virtual display exactly as wide as the whole panel (found by testing: it fails
    // whenever the left and right borders are both 0), so always leave 1 px on each side.
    var adjustment: String?
    if x == 0 && x + w >= pw {
        w = even(pw - 2)
        x = (pw - w) / 2
        adjustment = "Left and right were both 0, so 1 px was added on each side (macOS will not create a virtual display as wide as the whole panel)."
    }
    var geo = Geometry(pw: pw, ph: ph, vw: w, vh: h, x: x, y: y, note: note, adjustment: adjustment)
    geo.band = band
    // In the size lock with a corner anchor only the two borders next to that corner are real inputs.
    let sizeFixed = c.lockMode == "size" && !isCenter
    geo.safeL = (sizeFixed && !anchorLeft) ? 0 : max(user.left, 0)
    geo.safeR = (sizeFixed && anchorLeft) ? 0 : max(user.right, 0)
    geo.safeT = (sizeFixed && !anchorTop) ? 0 : max(user.top, 0)
    geo.safeB = (sizeFixed && anchorTop) ? 0 : max(user.bottom, 0)
    return geo
}

func equivalentInches(_ c: Config, _ g: Geometry) -> Double {
    c.panelInches * hypot(Double(g.vw), Double(g.vh)) / max(hypot(Double(g.pw), Double(g.ph)), 1)
}

func ratioName(_ r: Double) -> String {
    let known: [(String, Double)] = [("16:9", 16.0 / 9), ("16:10", 1.6), ("4:3", 4.0 / 3), ("21:9", 21.0 / 9),
                                     ("32:9", 32.0 / 9), ("3:2", 1.5), ("5:4", 1.25), ("1:1", 1.0)]
    if let k = known.first(where: { abs($0.1 - r) / $0.1 < 0.01 }) { return k.0 }
    return String(format: "%.2f:1", r)
}

func signed(_ v: Int) -> String { String(format: "%+d", v) }

// MARK: - Display helpers

let virtualVendorTag: UInt32 = 0x4D59

func screenID(_ s: NSScreen) -> CGDirectDisplayID {
    (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}
func displayUUID(_ id: CGDirectDisplayID) -> String {
    guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "" }
    return CFUUIDCreateString(nil, u) as String
}
func physicalScreens() -> [NSScreen] {
    // Skip our own virtual display and anything without a UUID (half-connected or virtual displays from other tools)
    NSScreen.screens.filter {
        let id = screenID($0)
        return CGDisplayVendorNumber(id) != virtualVendorTag && !displayUUID(id).isEmpty
    }
}
func nativePixels(_ id: CGDirectDisplayID) -> (Int, Int) {
    if let m = CGDisplayCopyDisplayMode(id) { return (m.pixelWidth, m.pixelHeight) }
    return (CGDisplayPixelsWide(id), CGDisplayPixelsHigh(id))
}
func pickPhysical(_ c: Config) -> NSScreen? {
    let list = physicalScreens()
    if !c.displayUUID.isEmpty, let s = list.first(where: { displayUUID(screenID($0)) == c.displayUUID }) { return s }
    // Automatic: the display with the most pixels, so a stray 1080p display never wins over a 4K TV
    return list.max { a, b in
        let (aw, ah) = nativePixels(screenID(a)), (bw, bh) = nativePixels(screenID(b))
        return aw * ah < bw * bh
    }
}
func onlineDisplayIDs() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetOnlineDisplayList(0, nil, &count)
    guard count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetOnlineDisplayList(count, &ids, &count)
    return Array(ids.prefix(Int(count)))
}

func describeOnlineDisplays() -> [String] {
    onlineDisplayIDs().map { id in
        let b = CGDisplayBounds(id)
        return "id \(id) active=\(CGDisplayIsActive(id)) mirrorSet=\(CGDisplayIsInMirrorSet(id)) mirrorOf=\(CGDisplayMirrorsDisplay(id)) main=\(CGDisplayIsMain(id)) vendor=\(CGDisplayVendorNumber(id)) bounds=\(Int(b.origin.x)),\(Int(b.origin.y)) \(Int(b.width))x\(Int(b.height))"
    }
}

/// NSScreen does not list a display that is mirroring another one, so a TV that macOS put into a
/// mirror set looks "lost" to the app. Switch any mirroring off. Returns true if something changed.
@discardableResult
func breakMirrorSets() -> Bool {
    let mirrored = onlineDisplayIDs().filter { CGDisplayIsInMirrorSet($0) != 0 }
    guard !mirrored.isEmpty else { return false }
    var cref: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&cref) == .success else { return false }
    for id in mirrored { CGConfigureDisplayMirrorOfDisplay(cref, id, kCGNullDirectDisplay) }
    return CGCompleteDisplayConfiguration(cref, .forSession) == .success
}

func displayLabel(_ s: NSScreen) -> String {
    let (w, h) = nativePixels(screenID(s))
    return "\(s.localizedName)  (\(w)×\(h))"
}

// MARK: - Ambient border

/// Edge colors measured from the captured screen: one color per zone, in the direction of each edge
/// (top and bottom left to right, left and right top to bottom).
struct AmbientRing {
    var top: [SIMD3<Float>] = [], bottom: [SIMD3<Float>] = []
    var left: [SIMD3<Float>] = [], right: [SIMD3<Float>] = []
}

/// For each side: how far (in points) from the screen's edge the stroke stays fully opaque.
/// Beyond that it fades out, reaching clear at the far edge of its frame.
struct AmbientFade {
    var left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat
}

/// A frame around the screen, made of four edge strips and four corner squares between an outer and an inner
/// rectangle. The corner colors are blended from the two zones next to them, and every edge strip starts and
/// ends on its corner colors, so the pieces meet without a visible seam.
/// Main thread only. Geometry is in the overlay view's coordinates (points, origin bottom left).
final class AmbientFrame {
    let layer: CALayer
    private let edges: [CAGradientLayer]    // top, bottom, left, right
    private let corners: [CALayer]          // top left, top right, bottom left, bottom right

    private static func quiet(_ l: CALayer) {
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
                     "colors": NSNull(), "locations": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
    }

    /// Alpha ramp across a piece: opaque up to `keep` points from the screen, clear at `total` (its far edge).
    /// `side` is 0 top, 1 bottom, 2 left, 3 right (the direction away from the screen).
    private static func ramp(keep: CGFloat, total: CGFloat, side: Int, size: CGSize) -> CALayer? {
        guard total > 0.5, keep < total - 0.01 else { return nil }
        let m = CAGradientLayer()
        quiet(m)
        m.frame = CGRect(origin: .zero, size: size)
        m.colors = [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)]
        m.locations = [NSNumber(value: 0.0), NSNumber(value: Double(max(keep, 0) / total)), NSNumber(value: 1.0)]
        switch side {
        case 0:  m.startPoint = CGPoint(x: 0.5, y: 0); m.endPoint = CGPoint(x: 0.5, y: 1)
        case 1:  m.startPoint = CGPoint(x: 0.5, y: 1); m.endPoint = CGPoint(x: 0.5, y: 0)
        case 2:  m.startPoint = CGPoint(x: 1, y: 0.5); m.endPoint = CGPoint(x: 0, y: 0.5)
        default: m.startPoint = CGPoint(x: 0, y: 0.5); m.endPoint = CGPoint(x: 1, y: 0.5)
        }
        return m
    }

    init(outer: CGRect, inner: CGRect, fade: AmbientFade?) {
        let l = max(inner.minX - outer.minX, 0), r = max(outer.maxX - inner.maxX, 0)
        let b = max(inner.minY - outer.minY, 0), t = max(outer.maxY - inner.maxY, 0)
        let thick: [CGFloat] = [t, b, l, r]                                   // top, bottom, left, right
        let keeps: [CGFloat] = fade.map { [$0.top, $0.bottom, $0.left, $0.right] } ?? thick
        let edgeFrames: [CGRect] = [
            CGRect(x: inner.minX, y: inner.maxY, width: inner.width, height: t),     // top
            CGRect(x: inner.minX, y: outer.minY, width: inner.width, height: b),     // bottom
            CGRect(x: outer.minX, y: inner.minY, width: l, height: inner.height),    // left
            CGRect(x: inner.maxX, y: inner.minY, width: r, height: inner.height)     // right
        ]
        let cornerFrames: [CGRect] = [
            CGRect(x: outer.minX, y: inner.maxY, width: l, height: t),               // top left
            CGRect(x: inner.maxX, y: inner.maxY, width: r, height: t),               // top right
            CGRect(x: outer.minX, y: outer.minY, width: l, height: b),               // bottom left
            CGRect(x: inner.maxX, y: outer.minY, width: r, height: b)                // bottom right
        ]
        let container = CALayer()
        var madeEdges: [CAGradientLayer] = []
        for i in 0..<4 {
            let e = CAGradientLayer()
            AmbientFrame.quiet(e)
            e.frame = edgeFrames[i]
            e.isHidden = edgeFrames[i].width <= 0.5 || edgeFrames[i].height <= 0.5
            if i < 2 { e.startPoint = CGPoint(x: 0, y: 0.5); e.endPoint = CGPoint(x: 1, y: 0.5) }   // left to right
            else { e.startPoint = CGPoint(x: 0.5, y: 1); e.endPoint = CGPoint(x: 0.5, y: 0) }       // top to bottom
            e.mask = AmbientFrame.ramp(keep: keeps[i], total: thick[i], side: i, size: edgeFrames[i].size)
            container.addSublayer(e)
            madeEdges.append(e)
        }
        var madeCorners: [CALayer] = []
        for i in 0..<4 {
            let cf = cornerFrames[i]
            let horizontal = i % 2 == 0 ? 2 : 3      // left or right
            let vertical = i < 2 ? 0 : 1             // top or bottom
            let holder = CALayer()
            AmbientFrame.quiet(holder)
            holder.frame = cf
            holder.isHidden = cf.width <= 0.5 || cf.height <= 0.5
            let c = CALayer()
            AmbientFrame.quiet(c)
            c.frame = CGRect(origin: .zero, size: cf.size)
            // a corner fades in both directions; the two ramps multiply
            c.mask = AmbientFrame.ramp(keep: keeps[horizontal], total: thick[horizontal], side: horizontal, size: cf.size)
            holder.mask = AmbientFrame.ramp(keep: keeps[vertical], total: thick[vertical], side: vertical, size: cf.size)
            holder.addSublayer(c)
            container.addSublayer(holder)
            madeCorners.append(c)
        }
        layer = container
        edges = madeEdges
        corners = madeCorners
    }

    func setSolid(_ c: CGColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for e in edges { e.colors = [c, c]; e.locations = nil }
        for k in corners { k.backgroundColor = c }
        CATransaction.commit()
    }

    /// Colors the frame from the measured zones. `brightness` scales them.
    func setRing(_ ring: AmbientRing, brightness: Float) {
        guard !ring.top.isEmpty, !ring.bottom.isEmpty, !ring.left.isEmpty, !ring.right.isEmpty else { return }
        func cg(_ c: SIMD3<Float>) -> CGColor {
            let v = c * brightness
            return CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: 1)
        }
        // each corner is the average of the two zones that meet there
        let tl = (ring.top[0] + ring.left[0]) / 2
        let tr = (ring.top[ring.top.count - 1] + ring.right[0]) / 2
        let bl = (ring.bottom[0] + ring.left[ring.left.count - 1]) / 2
        let br = (ring.bottom[ring.bottom.count - 1] + ring.right[ring.right.count - 1]) / 2
        // corner color, then one color per zone (each at the middle of its zone), then the other corner color
        func strip(_ a: SIMD3<Float>, _ zones: [SIMD3<Float>], _ z: SIMD3<Float>) -> (colors: [CGColor], locations: [NSNumber]) {
            let n = zones.count
            var cols: [CGColor] = [cg(a)]
            var loc: [NSNumber] = [NSNumber(value: 0.0)]
            for i in 0..<n {
                cols.append(cg(zones[i]))
                loc.append(NSNumber(value: (Double(i) + 0.5) / Double(n)))
            }
            cols.append(cg(z))
            loc.append(NSNumber(value: 1.0))
            return (cols, loc)
        }
        let strips = [strip(tl, ring.top, tr), strip(bl, ring.bottom, br),
                      strip(tl, ring.left, bl), strip(tr, ring.right, br)]
        let cornerColors = [cg(tl), cg(tr), cg(bl), cg(br)]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<4 {
            edges[i].colors = strips[i].colors
            edges[i].locations = strips[i].locations
            corners[i].backgroundColor = cornerColors[i]
        }
        CATransaction.commit()
    }
}

/// The ambient light around the screen: a fill (everything outside the stroke) under a stroke (the band around
/// the screen). The stroke can fade out towards its outer edge, over the fill. Either part can be black, a fixed
/// color, or follow the colors at the screen's edges.
/// Main thread only.
final class AmbientBorder {
    let layer = CALayer()
    private var stroke: AmbientFrame?
    private var fill: AmbientFrame?
    private let strokeAverage: Bool, fillAverage: Bool
    private let strokeBrightness: Float, fillBrightness: Float

    /// True when something follows the screen, so the capture has to be sampled.
    var needsSampler: Bool { strokeAverage || fillAverage }

    private static func color(_ mode: String, _ r: Double, _ g: Double, _ b: Double) -> CGColor {
        mode == "fixed" ? CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1)
                        : CGColor(gray: 0, alpha: 1)
    }

    /// `screen` is the virtual screen. `fillOuter` is the outer edge of the fill (nil = no colored fill),
    /// `strokeOuter` the outer edge of the stroke including the reach of its fade (nil = no stroke).
    init(cfg: Config, screen: CGRect, fillOuter: CGRect?, strokeOuter: CGRect?, fade: AmbientFade?) {
        strokeAverage = strokeOuter != nil && cfg.ambientMode == "average"
        fillAverage = fillOuter != nil && cfg.fillMode == "average"
        strokeBrightness = Float(min(max(cfg.ambientBrightness, 0), 1))
        fillBrightness = Float(min(max(cfg.fillBrightness, 0), 1))
        if let o = fillOuter {
            let f = AmbientFrame(outer: o, inner: screen, fade: nil)
            f.setSolid(AmbientBorder.color(cfg.fillMode, cfg.fillR, cfg.fillG, cfg.fillB))
            layer.addSublayer(f.layer)
            fill = f
        }
        if let o = strokeOuter {
            let s = AmbientFrame(outer: o, inner: screen, fade: fade)
            s.setSolid(AmbientBorder.color(cfg.ambientMode, cfg.ambientR, cfg.ambientG, cfg.ambientB))
            layer.addSublayer(s.layer)
            stroke = s
        }
    }

    func setRing(_ ring: AmbientRing) {
        if fillAverage { fill?.setRing(ring, brightness: fillBrightness) }
        if strokeAverage { stroke?.setRing(ring, brightness: strokeBrightness) }
    }
}

/// Measures the average color along each edge of the captured screen (runs on the capture queue).
/// Looks at a thin strip along each edge, split into zones, using a sparse grid of pixels, so it stays cheap.
final class AmbientSampler {
    weak var border: AmbientBorder?
    private let zonesX: Int, zonesY: Int
    private let smooth: Float
    private var colors: [SIMD3<Float>] = []   // top zones, bottom zones, left zones, right zones (smoothed)
    private var last: CFTimeInterval = 0
    private let interval: CFTimeInterval = 1.0 / 15.0

    init(cfg: Config, screenW: Int, screenH: Int) {
        let zx = min(max(cfg.ambientZones, 1), 64)
        zonesX = zx
        zonesY = min(max(Int((Double(zx) * Double(screenH) / Double(max(screenW, 1))).rounded()), 2), 64)
        smooth = Float(min(max(cfg.ambientSmooth, 0), 0.95))
    }

    func process(_ pb: CVPixelBuffer) {
        let now = CACurrentMediaTime()
        guard now - last >= interval else { return }
        last = now
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard w > 8, h > 8 else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let px = base.assumingMemoryBound(to: UInt8.self)   // BGRA, row 0 is the top of the screen
        let depth = max(min(w, h) / 8, 8)                    // how far in from the edge to look

        func average(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) -> SIMD3<Float> {
            let sx = max((x1 - x0) / 12, 1), sy = max((y1 - y0) / 12, 1)
            var sum = SIMD3<Float>(0, 0, 0), n: Float = 0
            var y = y0
            while y < y1 {
                let row = px + y * bpr
                var x = x0
                while x < x1 {
                    let q = row + x * 4
                    sum += SIMD3<Float>(Float(q[2]), Float(q[1]), Float(q[0]))
                    n += 1
                    x += sx
                }
                y += sy
            }
            return n > 0 ? sum / (n * 255) : SIMD3<Float>(0, 0, 0)
        }

        var target: [SIMD3<Float>] = []
        for i in 0..<zonesX { target.append(average(i * w / zonesX, (i + 1) * w / zonesX, 0, depth)) }          // top
        for i in 0..<zonesX { target.append(average(i * w / zonesX, (i + 1) * w / zonesX, h - depth, h)) }      // bottom
        for i in 0..<zonesY { target.append(average(0, depth, i * h / zonesY, (i + 1) * h / zonesY)) }          // left
        for i in 0..<zonesY { target.append(average(w - depth, w, i * h / zonesY, (i + 1) * h / zonesY)) }      // right

        if colors.count != target.count { colors = target }
        else { for i in 0..<target.count { colors[i] = colors[i] * smooth + target[i] * (1 - smooth) } }

        // hand the raw (smoothed) colors over; stroke and fill each apply their own brightness
        let ring = AmbientRing(top: Array(colors[0..<zonesX]),
                               bottom: Array(colors[zonesX..<2 * zonesX]),
                               left: Array(colors[2 * zonesX..<2 * zonesX + zonesY]),
                               right: Array(colors[2 * zonesX + zonesY..<2 * zonesX + 2 * zonesY]))
        DispatchQueue.main.async { [weak self] in
            self?.border?.setRing(ring)
        }
    }
}

// MARK: - Frame sink (ScreenCaptureKit -> CALayer)

final class FrameSink: NSObject, SCStreamOutput {
    weak var layer: CALayer?
    private var held: CVPixelBuffer?   // main thread only; keeps the shown frame's buffer alive
    private let lock = NSLock()
    private var _ambient: AmbientSampler?
    var ambient: AmbientSampler? {     // set on the main thread, read on the capture queue
        get { lock.lock(); defer { lock.unlock() }; return _ambient }
        set { lock.lock(); _ambient = newValue; lock.unlock() }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid,
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let pb = CMSampleBufferGetImageBuffer(sb),
              let surf = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        ambient?.process(pb)
        DispatchQueue.main.async { [weak self] in
            guard let self, let layer = self.layer else { return }
            // Core Animation cross-fades `contents` changes by default (the "ghost").
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = surf
            CATransaction.commit()
            self.held = pb
        }
    }
}

/// Receives the "stream stopped" callback from ScreenCaptureKit. Without a delegate the app
/// never learns that macOS killed the stream, and the overlay freezes on its last frame.
final class StreamWatcher: NSObject, SCStreamDelegate {
    var onStop: ((SCStream, Error) -> Void)?
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onStop?(stream, error) }
    }
}

// MARK: - Controller

@MainActor
final class Controller {
    static let shared = Controller()
    private(set) var running = false
    private(set) var wantsAutoRestart = false   // true only after a display disconnect, never after a failure
    private(set) var status = "Stopped"
    var onStatusChange: (() -> Void)?
    /// Called when a quiet start (relaunch or URL command) could not bring the virtual screen up.
    var onNeedsAttention: (() -> Void)?
    private var quiet = false   // true for a relaunch / URL start: no dialogs, hand over to Settings on trouble
    private(set) var asleep = false
    private(set) var established = false   // true only while the virtual screen is fully up and running
    private var restartAfterWake = false
    private var restartAfterUnlock = false
    private(set) var screenLocked = false
    private var pendingAuto = false
    private var scheduledToken = 0
    private var userInitiated = true
    private let blockedKey = "autostartBlocked"   // set while a start is in progress; survives crashes / forced reboots
    var autostartBlocked: Bool { UserDefaults.standard.bool(forKey: blockedKey) }

    func setStatus(_ s: String) { status = s; onStatusChange?() }
    private func log(_ s: String) { NSLog("UsableDisplay: \(s)") }

    private func cancel(_ msg: String, gen: Int) {
        guard gen == generation else { return }
        stop()
        UserDefaults.standard.set(false, forKey: blockedKey)
        setStatus(msg)
    }

    private func debugStop(_ stage: Int, gen: Int) {
        guard gen == generation else { return }
        UserDefaults.standard.set(false, forKey: blockedKey)
        setStatus("Debug: stopped after stage \(stage). Set the stage back to Full for normal use.")
    }

    typealias Panel = (id: CGDirectDisplayID, uuid: String, w: Int, h: Int, hz: Double, edr: Double)

    private func panelNow(_ cfg: Config, uuid: String?) -> Panel? {
        let screen: NSScreen?
        if let u = uuid { screen = physicalScreens().first { displayUUID(screenID($0)) == u } }
        else { screen = pickPhysical(cfg) }
        guard let s = screen else { return nil }
        let id = screenID(s)
        let (w, h) = nativePixels(id)
        let hz = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
        return (id, displayUUID(id), w, h, hz, Double(s.maximumExtendedDynamicRangeColorComponentValue))
    }

    /// Waits until the physical display is present and reports the same non-zero resolution
    /// for 2 seconds in a row (a TV that is still re-locking its signal will not pass).
    /// Pass `uuid` to follow a specific display even if its ID changes.
    private func waitForStablePanel(_ cfg: Config, uuid: String? = nil, seconds: Int, stableSamples: Int = 4) async -> Panel? {
        var last = "", streak = 0
        for _ in 0..<(seconds * 2) {
            if let p = panelNow(cfg, uuid: uuid), p.w > 0, p.h > 0 {
                let key = "\(p.uuid):\(p.w)x\(p.h)@\(p.hz)"
                if key == last { streak += 1 } else { last = key; streak = 1 }
                if streak >= stableSamples { return p }
            } else { last = ""; streak = 0 }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return nil
    }
    private var lastAttempt = ""
    private var generation = 0
    private var vdisplay: CGVirtualDisplay?
    private var stream: SCStream?
    private let watcher = StreamWatcher()
    private struct CaptureSpec { let displayID: CGDirectDisplayID; let w: Int; let h: Int; let refresh: Int }
    private var captureSpec: CaptureSpec?
    private var streamDeaths: [Date] = []
    private var window: NSWindow?
    private let sink = FrameSink()
    private var ambientBorder: AmbientBorder?

    func start(userInitiated: Bool = true, quiet: Bool = false) {
        if userInitiated { scheduledToken += 1; pendingAuto = false }   // cancels any pending automatic start
        self.userInitiated = userInitiated
        self.quiet = quiet
        stop()
        let cfg = Settings.shared.cfg
        guard cfg.enabled else { return }
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            setStatus("Needs Screen Recording permission")
            if quiet { onNeedsAttention?() }
            else if userInitiated {
                let a = NSAlert()
                a.messageText = "Screen Recording permission needed"
                a.informativeText = "Enable UsableDisplay in System Settings > Privacy & Security > Screen & System Audio Recording, then choose 'Re-apply' from the menu bar icon."
                a.runModal()
            }
            return
        }
        UserDefaults.standard.set(true, forKey: blockedKey)   // cleared once the stream is up
        setStatus("Starting…")
        running = true
        generation += 1
        let gen = generation
        Task { await run(cfg, gen: gen) }
    }

    /// Makes sure the virtual screen is up. Used by relaunching the app and by URL commands.
    /// Does nothing if it is already running or starting. Never shows a dialog: if the screen
    /// can't be built, `onNeedsAttention` fires so the app can open Settings instead.
    func ensureRunning() {
        guard Settings.shared.cfg.enabled else { return }
        if asleep { restartAfterWake = true; return }          // rebuilt by the wake handler
        if screenLocked { restartAfterUnlock = true; return }  // rebuilt by the unlock handler
        if running { return }
        start(quiet: true)
    }

    /// Automatic start (login, wake, display reconnect): waits, checks the display is really there,
    /// and refuses to run if the previous start failed or was interrupted.
    func scheduleAutoStart(after seconds: Double) {
        scheduledToken += 1
        let token = scheduledToken
        pendingAuto = true
        setStatus("Waiting to start…")
        Task { [self] in
            try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            guard token == scheduledToken else { return }
            @MainActor func giveUp(_ why: String) { pendingAuto = false; setStatus(why) }
            let cfg = Settings.shared.cfg
            guard cfg.enabled else { return giveUp("Disabled") }
            if cfg.pauseWhenLocked && Controller.sessionIsLocked() {
                // The lock screen is showing: it can't be captured, so wait for the unlock instead.
                screenLocked = true
                restartAfterUnlock = true
                return giveUp("Waiting for you to unlock")
            }
            if autostartBlocked {
                return giveUp("Not started: the last start failed or was interrupted. Choose Re-apply to try again.")
            }
            pendingAuto = false
            start(userInitiated: false)
        }
    }

    func systemWillSleep() {
        restartAfterWake = restartAfterWake || running || wantsAutoRestart || pendingAuto
        scheduledToken += 1
        pendingAuto = false
        asleep = true
        stop()                       // tear everything down before the displays go away
        setStatus("Paused while the Mac sleeps")
    }

    /// True while the login/lock screen owns the console session (or another user is switched in).
    static func sessionIsLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (d["CGSSessionScreenIsLocked"] as? Bool) == true { return true }
        if let onConsole = d["kCGSSessionOnConsoleKey"] as? Bool, !onConsole { return true }
        return false
    }

    func screenDidLock() {
        guard Settings.shared.cfg.pauseWhenLocked, !screenLocked else { return }
        screenLocked = true
        restartAfterUnlock = restartAfterUnlock || running || wantsAutoRestart || pendingAuto
        scheduledToken += 1
        pendingAuto = false
        stop()      // lets the lock screen appear on the real panel instead of the hidden virtual screen
        if restartAfterUnlock { setStatus("Paused while the screen is locked") }
    }

    func screenDidUnlock() {
        guard screenLocked else { return }
        screenLocked = false
        guard restartAfterUnlock, !asleep else { return }
        restartAfterUnlock = false
        scheduleAutoStart(after: Double(Settings.shared.cfg.unlockDelay))
    }

    func systemDidWake(delay: Double) {
        asleep = false
        guard restartAfterWake else { return }
        restartAfterWake = false
        scheduleAutoStart(after: delay)
    }

    /// Emergency button: remove our virtual display and put macOS's saved display layout back.
    func restoreDisplays() {
        scheduledToken += 1
        pendingAuto = false
        restartAfterWake = false
        stop()
        breakMirrorSets()
        CGRestorePermanentDisplayConfiguration()
        setStatus("Stopped. Display layout restored.")
    }

    // MARK: Cursor guard
    // The real display sits diagonally off the virtual one and touches it at a corner, so a fast flick into
    // that corner can put the pointer on the black border where clicks do nothing. Warp it back.
    private var cursorTimer: Timer?

    private func startCursorGuard() {
        cursorTimer?.invalidate()
        // No pause in mouse movement after a warp (the old global function was removed from macOS)
        CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.guardCursor() }
        }
        RunLoop.main.add(t, forMode: .common)
        cursorTimer = t
    }

    private func guardCursor() {
        guard let vd = vdisplay, let loc = CGEvent(source: nil)?.location else { return }
        let b = CGDisplayBounds(vd.displayID)
        guard !b.contains(loc) else { return }
        let p = CGPoint(x: min(max(loc.x, b.minX + 1), b.maxX - 2),
                        y: min(max(loc.y, b.minY + 1), b.maxY - 2))
        _ = CGWarpMouseCursorPosition(p)
        _ = CGAssociateMouseAndMouseCursorPosition(1)
    }

    func stop(autoRestart: Bool = false) {
        cursorTimer?.invalidate()
        cursorTimer = nil
        log("stop(autoRestart: \(autoRestart))")
        established = false
        generation += 1
        running = false
        wantsAutoRestart = autoRestart
        setStatus(autoRestart ? "Waiting for the display to return…" : "Stopped")
        captureSpec = nil
        if let s = stream { stream = nil; Task { try? await s.stopCapture() } }
        stream = nil
        sink.ambient = nil
        window?.orderOut(nil)
        window = nil
        ambientBorder = nil
        vdisplay = nil   // releasing destroys the virtual display
    }

    private func fail(_ msg: String, gen: Int, soft: Bool = false) {
        log("fail: \(msg) [\(lastAttempt)] (run \(gen), current \(generation))")
        guard gen == generation else { return }   // a newer run already took over
        stop()                                    // also disables auto-restart, so no retry loop
        if soft { UserDefaults.standard.set(false, forKey: blockedKey) }   // nothing was changed, safe to try again later
        else { CGRestorePermanentDisplayConfiguration() }                  // undo any display layout change we made
        setStatus("Failed: \(msg)")
        if quiet { onNeedsAttention?(); return }  // relaunch / URL command: no dialog, open Settings instead
        guard userInitiated else { return }       // never pop up a dialog during an automatic start
        let a = NSAlert()
        a.messageText = "Couldn't set up the virtual screen"
        a.informativeText = "\(msg)\nRequested: \(lastAttempt)\n\nCheck that the display is connected and showing a picture, or try a different border size or aspect ratio in Settings, then press Apply. The app will not retry on its own."
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // MARK: Capture stream (created, and re-created if macOS stops it)

    private struct CaptureError: LocalizedError {
        let errorDescription: String?
    }

    /// Builds and starts a stream for the (already existing) virtual display.
    /// Does not touch the virtual display, the layout or the overlay.
    private func makeStream(_ spec: CaptureSpec, targetTries: Int = 20) async throws -> SCStream {
        var target: SCDisplay?
        for _ in 0..<targetTries {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            target = content.displays.first { $0.displayID == spec.displayID }
            if target != nil { break }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let d = target else { throw CaptureError(errorDescription: "capture target not found") }
        let sc = SCStreamConfiguration()
        sc.width = spec.w
        sc.height = spec.h
        sc.pixelFormat = kCVPixelFormatType_32BGRA
        sc.showsCursor = true
        sc.queueDepth = 5
        sc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(spec.refresh))
        let st = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: sc, delegate: watcher)
        try st.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "usabledisplay.capture"))
        try await st.startCapture()
        return st
    }

    /// How long the app tries to bring the picture back before it gives up and switches itself off.
    private let resumeDeadline: Double = 2.0   // seconds

    /// macOS stopped the capture stream (for example SCStreamError -3821). Only the stream is
    /// restarted: the virtual display, the display layout and the black overlay stay as they are,
    /// so the picture freezes for a moment and then carries on. If that has not worked within
    /// `resumeDeadline` seconds, the app disables itself completely so the plain HDMI output returns.
    private func streamDied(_ s: SCStream, _ error: Error) {
        guard s === stream, running, established else { return }   // ignore streams we stopped ourselves
        log("capture stream stopped by the system: \(error)")
        stream = nil
        setStatus("Capture interrupted, resuming…")
        let gen = generation
        let now = Date()
        streamDeaths = streamDeaths.filter { now.timeIntervalSince($0) < 600 } + [now]
        if streamDeaths.count > 6 {
            log("capture stopped \(streamDeaths.count) times in 10 minutes")
            return disableAfterCaptureLoss(gen: gen)
        }
        Task { await resumeCapture(gen: gen) }
        Task {   // deadline: if the stream is still missing after 2 s, switch everything off
            try? await Task.sleep(nanoseconds: UInt64(resumeDeadline * 1_000_000_000))
            guard gen == generation, running, stream == nil else { return }
            log("capture not back after \(resumeDeadline) s")
            disableAfterCaptureLoss(gen: gen)
        }
    }

    private func resumeCapture(gen: Int) async {
        guard let spec = captureSpec else { return }
        var attempt = 0
        var delayMs: UInt64 = 200
        while gen == generation, running, stream == nil {
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard gen == generation, running, stream == nil else { return }   // stopped, rebuilt or deadline hit
            attempt += 1
            do {
                let st = try await makeStream(spec, targetTries: 2)
                guard gen == generation, running, stream == nil else { try? await st.stopCapture(); return }
                stream = st
                setStatus(runNote.isEmpty ? "Running" : "Running (\(runNote))")
                log("capture resumed (attempt \(attempt))")
                return
            } catch {
                log("capture resume attempt \(attempt) failed: \(error)")
                delayMs = 300
            }
        }
    }

    /// Full shutdown: removes the overlay and the virtual display and restores the saved display
    /// layout, so the monitor shows the normal HDMI desktop again. Stays off until you choose Re-apply.
    private func disableAfterCaptureLoss(gen: Int) {
        guard gen == generation else { return }
        stop()
        CGRestorePermanentDisplayConfiguration()
        setStatus("Capture lost, app switched off. Choose Re-apply to turn it back on")
        log("disabled after capture loss")
    }

    private var runNote = ""

    private func makeVirtualDisplay(_ g: Geometry, hiDPI: Bool, maxW: Int, maxH: Int, refresh: Int) -> CGVirtualDisplay? {
        guard let desc = CGVirtualDisplayDescriptor() else { return nil }
        desc.queue = DispatchQueue.main
        desc.name = "Usable Display"
        desc.vendorID = virtualVendorTag
        desc.productID = 0x0001
        // New identity every time, so macOS cannot re-apply a saved (possibly mirrored) layout from an earlier run
        desc.serialNum = UInt32.random(in: 1...0x0FFF_FFFF)
        desc.maxPixelsWide = UInt32(maxW)
        desc.maxPixelsHigh = UInt32(maxH)
        desc.sizeInMillimeters = CGSize(width: 25.4 * Double(g.vw) / 110.0, height: 25.4 * Double(g.vh) / 110.0)
        guard let vd = CGVirtualDisplay(descriptor: desc) else { return nil }
        let div = hiDPI ? 2 : 1
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: UInt32(g.vw / div), height: UInt32(g.vh / div),
                                               refreshRate: Double(refresh))]
        guard vd.apply(settings) else { return nil }
        return vd
    }

    /// NSScreen hides a display that is mirroring another one, so also look at the online display list
    /// and switch mirroring off if the new display is hidden.
    private func waitForVirtualScreen(_ vd: CGVirtualDisplay, seconds: Int) async -> NSScreen? {
        for i in 0..<(seconds * 10) {
            if let s = NSScreen.screens.first(where: { screenID($0) == vd.displayID }) { return s }
            if i >= 5 && i % 10 == 5, onlineDisplayIDs().contains(vd.displayID), breakMirrorSets() {
                log("the virtual display was hidden in a mirror set; mirroring switched off")
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    private func run(_ cfg: Config, gen: Int) async {
        for line in describeOnlineDisplays() { log("online (start): \(line)") }
        if breakMirrorSets() {
            log("start: found a display mirror set and switched it off")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard gen == generation else { return }
        }
        // 0a. Automatic starts: wait until the desktop session is really up (Dock and Finder running)
        if !userInitiated {
            setStatus("Waiting for the desktop to finish loading…")
            for _ in 0..<120 {
                let ids = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
                if ids.contains("com.apple.dock") && ids.contains("com.apple.finder") { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard gen == generation else { return }
            }
        }
        // 0b. Wait until the physical display reports a stable resolution, refresh rate and HDR state
        //     (6 s for automatic starts, 2 s when you start it yourself)
        setStatus("Waiting for the display to be ready…")
        guard let panel = await waitForStablePanel(cfg, seconds: userInitiated ? 10 : 60,
                                                   stableSamples: userInitiated ? 4 : 12) else {
            return fail("the physical display isn't ready (no stable signal yet)", gen: gen, soft: true)
        }
        guard gen == generation else { return }
        setStatus("Starting…")
        for s in NSScreen.screens {
            let id = screenID(s), (w, h) = nativePixels(id)
            log("display \(id) [\(s.localizedName)] \(w)×\(h) uuid=\(displayUUID(id)) vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id))")
        }
        log("panel \(panel.w)×\(panel.h) @ \(Int(panel.hz)) Hz, HDR headroom \(panel.edr), userInitiated=\(userInitiated)")
        let puuid = panel.uuid
        let (pw, ph) = (panel.w, panel.h)
        // Settings were made for a particular panel resolution; don't build at a different one by surprise.
        if userInitiated, !quiet, cfg.refW > 0, (cfg.refW != pw || cfg.refH != ph) {
            let a = NSAlert()
            a.messageText = "The display resolution has changed"
            a.informativeText = "The display is now \(pw)×\(ph), but your settings were made for \(cfg.refW)×\(cfg.refH). If the screen just flickered or went green, the HDMI connection may not have recovered (try unplugging and replugging the cable). Build the virtual screen anyway?"
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Build Anyway")
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertSecondButtonReturn else {
                return cancel("Cancelled: the display resolution differs from your saved settings.", gen: gen)
            }
            guard gen == generation else { return }
        }
        if (!userInitiated || quiet), cfg.refW > 0, (cfg.refW != pw || cfg.refH != ph) {
            return fail("the display is running at \(pw)×\(ph), but your settings were made for \(cfg.refW)×\(cfg.refH). Open Settings and press Apply to confirm.", gen: gen, soft: true)
        }
        let g = geometry(cfg, panelW: pw, panelH: ph)
        lastAttempt = "\(g.vw)×\(g.vh) on a \(pw)×\(ph) panel, HiDPI \(cfg.hiDPI ? "on" : "off"), \(cfg.refresh) Hz"

        // 1+2. Create the virtual display and wait for macOS to publish it. macOS has refused some shapes
        //      (very wide ones, in our tests), so if the first try does not appear, try again with other parameters.
        runNote = ""
        var attempts: [(name: String, hiDPI: Bool, maxW: Int, maxH: Int)] = [
            ("as requested", cfg.hiDPI, g.vw, g.vh),
            ("larger maximum size", cfg.hiDPI, max(g.vw, pw), max(g.vh, ph))
        ]
        if cfg.hiDPI { attempts.append(("without HiDPI", false, max(g.vw, pw), max(g.vh, ph))) }
        var created: CGVirtualDisplay?
        var vScreen: NSScreen?
        for (n, att) in attempts.enumerated() {
            guard gen == generation else { return }
            if n > 0 {
                vdisplay = nil                                   // remove the previous attempt first
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            guard let d = makeVirtualDisplay(g, hiDPI: att.hiDPI, maxW: att.maxW, maxH: att.maxH, refresh: cfg.refresh) else {
                log("virtual display attempt '\(att.name)': macOS refused the settings")
                continue
            }
            vdisplay = d
            if let s = await waitForVirtualScreen(d, seconds: 5) {
                created = d; vScreen = s
                if att.hiDPI != cfg.hiDPI { runNote = "HiDPI is off: macOS refused the HiDPI mode for this shape" }
                log("virtual display attempt '\(att.name)' worked (\(g.vw)×\(g.vh), HiDPI \(att.hiDPI))")
                break
            }
            log("virtual display attempt '\(att.name)' did not appear")
        }
        if vScreen == nil {
            for line in describeOnlineDisplays() { log("online (virtual display missing): \(line)") }
        }
        guard gen == generation, let vd = created, let vs = vScreen else {
            return fail("virtual display never appeared (tried \(attempts.count) variants)", gen: gen)
        }
        log("stage 1 ok: virtual display present")
        for line in describeOnlineDisplays() { log("online (after virtual display): \(line)") }
        if breakMirrorSets() {
            log("stage 1: a display mirror set appeared and was switched off")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard gen == generation else { return }
        }
        if cfg.debugStage <= 1 { return debugStop(1, gen: gen) }

        // 3. Make the virtual display the main one; park the physical one at its far corner
        //    (corner contact only, so the cursor rarely wanders onto the overlay).
        guard gen == generation, let cur = await waitForStablePanel(cfg, uuid: puuid, seconds: 10) else {
            return fail("the physical display went away when the virtual screen was created", gen: gen)
        }
        log("layout: begin (panel \(cur.w)×\(cur.h) @ \(Int(cur.hz)) Hz is stable, virtual screen \(Int(vs.frame.width))×\(Int(vs.frame.height)) pt)")
        var cref: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&cref) == .success else {
            return fail("could not begin the display layout change", gen: gen)
        }
        CGConfigureDisplayOrigin(cref, vd.displayID, 0, 0)
        CGConfigureDisplayOrigin(cref, cur.id, Int32(vs.frame.width), Int32(vs.frame.height))
        let t0 = Date()
        let err = CGCompleteDisplayConfiguration(cref, .forSession)
        log("layout: transaction returned \(err.rawValue) after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        guard err == .success else {
            return fail("macOS rejected the display layout change (error \(err.rawValue))", gen: gen)
        }

        log("layout: waiting for the physical display to settle again")
        // The TV may need a few seconds to re-lock its signal. Find it again by UUID (its ID can change)
        // and make sure it is back at the same resolution before drawing on it.
        guard gen == generation, let back = await waitForStablePanel(cfg, uuid: puuid, seconds: 20),
              back.w == pw, back.h == ph,
              let screen = NSScreen.screens.first(where: { screenID($0) == back.id }) else {
            return fail("the physical display did not come back at \(pw)×\(ph) after the virtual screen was added", gen: gen)
        }
        log("stage 2 ok: layout applied, physical display is back")
        if cfg.debugStage <= 2 { return debugStop(2, gen: gen) }

        // 4. Black overlay window on the physical display, with the content layer inset
        let scale = screen.backingScaleFactor
        let win = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        win.level = .screenSaver
        win.backgroundColor = .black
        win.isOpaque = true
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        let layer = CALayer()
        layer.frame = CGRect(x: CGFloat(g.x) / scale,
                             y: CGFloat(ph - g.y - g.vh) / scale,
                             width: CGFloat(g.vw) / scale,
                             height: CGFloat(g.vh) / scale)
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        layer.contentsGravity = .resize
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest
        layer.backgroundColor = NSColor.black.cgColor
        // Ambient light, drawn under the screen content: a fill outside the stroke, and the stroke around the screen
        sink.ambient = nil
        ambientBorder = nil
        let strokeOn = g.band > 0 && g.bandX1 > g.bandX0 && g.bandY1 > g.bandY0
        let fillOn = cfg.fillMode != "off"
        if strokeOn || fillOn {
            // panel pixels (origin top left) to the overlay view's points (origin bottom left)
            func rect(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> CGRect {
                CGRect(x: CGFloat(x0) / scale, y: CGFloat(ph - y1) / scale,
                       width: CGFloat(x1 - x0) / scale, height: CGFloat(y1 - y0) / scale)
            }
            let fa = g.fillArea(keepBorders: cfg.fillKeepBorders)
            var strokeRect: CGRect? = nil
            var fade: AmbientFade? = nil
            if strokeOn {
                let sf = max(cfg.strokeFade, 0), ff = max(cfg.fillFade, 0)
                // stroke thickness on each side
                let tl = max(g.x - g.bandX0, 0), tr = max(g.bandX1 - (g.x + g.vw), 0)
                let tt = max(g.y - g.bandY0, 0), tb = max(g.bandY1 - (g.y + g.vh), 0)
                // the fade reaches into the fill, as far as the fill area allows
                let reach = g.fadeReach(ff, keepBorders: cfg.fillKeepBorders)
                strokeRect = rect(g.bandX0 - reach.l, g.bandY0 - reach.t, g.bandX1 + reach.r, g.bandY1 + reach.b)
                if sf > 0 || ff > 0 {
                    fade = AmbientFade(left: CGFloat(tl - min(sf, tl)) / scale,
                                       right: CGFloat(tr - min(sf, tr)) / scale,
                                       top: CGFloat(tt - min(sf, tt)) / scale,
                                       bottom: CGFloat(tb - min(sf, tb)) / scale)
                }
            }
            let border = AmbientBorder(cfg: cfg, screen: layer.frame,
                                       fillOuter: fillOn ? rect(fa.x0, fa.y0, fa.x1, fa.y1) : nil,
                                       strokeOuter: strokeRect, fade: fade)
            view.layer?.addSublayer(border.layer)
            ambientBorder = border          // keep it alive; the sampler only holds it weakly
            if border.needsSampler {
                let sampler = AmbientSampler(cfg: cfg, screenW: g.vw, screenH: g.vh)
                sampler.border = border
                sink.ambient = sampler          // takes effect once capture starts
            }
        }
        view.layer?.addSublayer(layer)
        win.contentView = view
        win.setFrame(screen.frame, display: true)
        win.orderFrontRegardless()
        window = win
        sink.layer = layer
        log("stage 3 ok: black overlay shown")
        if cfg.debugStage <= 3 { return debugStop(3, gen: gen) }

        // 5. Capture the virtual display
        do {
            let spec = CaptureSpec(displayID: vd.displayID, w: g.vw, h: g.vh, refresh: cfg.refresh)
            watcher.onStop = { [weak self] s, e in Task { @MainActor in self?.streamDied(s, e) } }
            let st = try await makeStream(spec)
            if gen == generation {
                stream = st
                captureSpec = spec
                established = true
                if cfg.confineMouse { startCursorGuard() }
                if (userInitiated || cfg.refW == 0) && (cfg.refW != pw || cfg.refH != ph) {
                    Settings.shared.cfg.refW = pw
                    Settings.shared.cfg.refH = ph
                }
                UserDefaults.standard.set(false, forKey: blockedKey)
                setStatus(runNote.isEmpty ? "Running" : "Running (\(runNote))")
                log("stage 4 ok: capturing")
            } else { try? await st.stopCapture() }
        } catch {
            fail("capture error: \(error)", gen: gen)
        }
    }
}

// MARK: - Settings UI

enum SettingsPage: String, CaseIterable, Identifiable {
    case display, size, ambient, virtual, startup, troubleshooting
    var id: String { rawValue }
    var title: String {
        switch self {
        case .display: return "Display"
        case .size: return "Size & Borders"
        case .ambient: return "Ambient"
        case .virtual: return "Virtual Screen"
        case .startup: return "Startup"
        case .troubleshooting: return "Troubleshooting"
        }
    }
    var symbol: String {
        switch self {
        case .display: return "display"
        case .size: return "arrow.up.left.and.arrow.down.right"
        case .ambient: return "sparkles"
        case .virtual: return "rectangle.on.rectangle"
        case .startup: return "power"
        case .troubleshooting: return "wrench.and.screwdriver"
        }
    }
    var color: Color {
        switch self {
        case .display: return .blue
        case .size: return .orange
        case .ambient: return .pink
        case .virtual: return .teal
        case .startup: return .green
        case .troubleshooting: return .gray
        }
    }
}

struct SidebarIcon: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(color))
    }
}

/// Mini picture of the panel: black = panel, blue = the virtual screen, numbers = resulting black borders.
/// With ambient light it also shows the fill (outside area), the stroke (around the screen) and the fade between them.
struct ScreenDiagram: View {
    let g: Geometry
    let lock: String
    let anchor: String
    var ambientMode = "off"
    var ambientColor = Color.white
    var fillMode = "off"
    var fillColor = Color.gray
    var keepBorders = true
    var strokeFade = 0
    var fillFade = 0

    func label(_ v: Int) -> some View {
        Text("\(v) px").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }

    /// "Match screen" is drawn as a rainbow.
    func paint(_ mode: String, _ color: Color, off: AnyShapeStyle) -> AnyShapeStyle {
        switch mode {
        case "fixed": return AnyShapeStyle(color)
        case "average": return AnyShapeStyle(LinearGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple], startPoint: .leading, endPoint: .trailing))
        default: return off
        }
    }

    var body: some View {
        GeometryReader { geo in
            let sideW: CGFloat = 64, sideH: CGFloat = 18
            let maxW = max(geo.size.width - 2 * sideW, 50)
            let maxH = max(geo.size.height - 2 * sideH, 50)
            let scale = min(maxW / CGFloat(max(g.pw, 1)), maxH / CGFloat(max(g.ph, 1)))
            let panelW = CGFloat(g.pw) * scale, panelH = CGFloat(g.ph) * scale
            let ox = (geo.size.width - panelW) / 2, oy = (geo.size.height - panelH) / 2
            let rx = ox + CGFloat(g.x) * scale, ry = oy + CGFloat(g.y) * scale
            let rw = CGFloat(g.vw) * scale, rh = CGFloat(g.vh) * scale
            let ax = anchor == "center" ? rx + rw / 2 : (anchor.hasSuffix("Left") ? rx : rx + rw)
            let ay = anchor == "center" ? ry + rh / 2 : (anchor.hasPrefix("top") ? ry : ry + rh)
            ZStack {
                Rectangle().fill(Color.black)
                    .frame(width: panelW, height: panelH)
                    .overlay(Rectangle().stroke(Color.secondary.opacity(0.7), lineWidth: 1))
                    .position(x: ox + panelW / 2, y: oy + panelH / 2)
                if fillMode != "off" {
                    let f = g.fillArea(keepBorders: keepBorders)
                    Rectangle()
                        .fill(paint(fillMode, fillColor, off: AnyShapeStyle(Color.black)))
                        .frame(width: max(CGFloat(f.x1 - f.x0) * scale, 1), height: max(CGFloat(f.y1 - f.y0) * scale, 1))
                        .position(x: ox + CGFloat(f.x0 + f.x1) * scale / 2, y: oy + CGFloat(f.y0 + f.y1) * scale / 2)
                }
                if g.band > 0 {
                    // the stroke, drawn out to where its fade ends, and softened with a blurred mask
                    let reach = g.fadeReach(fillFade, keepBorders: keepBorders)
                    let sf = CGFloat(min(max(strokeFade, 0), g.band))
                    let x0 = CGFloat(g.bandX0 - reach.l), x1 = CGFloat(g.bandX1 + reach.r)
                    let y0 = CGFloat(g.bandY0 - reach.t), y1 = CGFloat(g.bandY1 + reach.b)
                    let mx0 = CGFloat(g.bandX0) - (CGFloat(reach.l) - sf) / 2
                    let mx1 = CGFloat(g.bandX1) + (CGFloat(reach.r) - sf) / 2
                    let my0 = CGFloat(g.bandY0) - (CGFloat(reach.t) - sf) / 2
                    let my1 = CGFloat(g.bandY1) + (CGFloat(reach.b) - sf) / 2
                    let widest = CGFloat(max(reach.l, reach.r, reach.t, reach.b))
                    let soft = (sf + widest) / 4 * scale
                    Rectangle()
                        .fill(paint(ambientMode, ambientColor, off: AnyShapeStyle(Color.gray.opacity(0.45))))
                        .frame(width: max((x1 - x0) * scale, 1), height: max((y1 - y0) * scale, 1))
                        .position(x: ox + (x0 + x1) * scale / 2, y: oy + (y0 + y1) * scale / 2)
                        .mask {
                            Rectangle()
                                .frame(width: max((mx1 - mx0) * scale, 1), height: max((my1 - my0) * scale, 1))
                                .position(x: ox + (mx0 + mx1) * scale / 2, y: oy + (my0 + my1) * scale / 2)
                                .blur(radius: soft)
                        }
                }
                Rectangle().fill(Color.accentColor.opacity(0.35))
                    .frame(width: rw, height: rh)
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1.5))
                    .overlay(
                        VStack(spacing: 1) {
                            Text("\(g.vw) × \(g.vh)").font(.caption.weight(.semibold)).monospacedDigit()
                            Text(ratioName(g.ratio)).font(.caption2)
                        }
                        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5)
                    )
                    .position(x: rx + rw / 2, y: ry + rh / 2)
                if lock != "borders" {
                    Circle().fill(Color.white).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: 1.5))
                        .position(x: ax, y: ay)
                }
                label(g.borderTop).position(x: geo.size.width / 2, y: oy - 10)
                label(g.borderBottom).position(x: geo.size.width / 2, y: oy + panelH + 10)
                label(g.borderLeft).position(x: ox - sideW / 2, y: geo.size.height / 2)
                label(g.borderRight).position(x: ox + panelW + sideW / 2, y: geo.size.height / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

struct ScreenInfo {
    var name: String
    var g: Geometry
    var panelHz: Double
    var inches: Double
}

struct SettingsView: View {
    enum Edge { case top, bottom, left, right }

    @ObservedObject var s = Settings.shared
    @State private var page: SettingsPage? = .display
    @State private var uniform = 0
    @State private var applied = Settings.shared.cfg   // what the running virtual screen was last built from
    var onApply: () -> Void

    // Settings are saved as you type; they only take effect when you press Apply.
    var pending: Bool {
        var a = applied
        a.refW = s.cfg.refW; a.refH = s.cfg.refH; a.enabled = s.cfg.enabled   // changed by the app itself
        a.allowURLCommands = s.cfg.allowURLCommands                         // takes effect immediately
        return a != s.cfg
    }

    var info: ScreenInfo? {
        guard let scr = pickPhysical(s.cfg) else { return nil }
        let id = screenID(scr)
        let (pw, ph) = nativePixels(id)
        let g = geometry(s.cfg, panelW: pw, panelH: ph)
        return ScreenInfo(name: scr.localizedName, g: g,
                          panelHz: CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0,
                          inches: equivalentInches(s.cfg, g))
    }

    func refreshText(_ i: ScreenInfo) -> String {
        var t = "\(s.cfg.refresh) Hz"
        let tv = Int(i.panelHz.rounded())
        if tv > 0 && tv != s.cfg.refresh { t += " (TV runs at \(tv) Hz)" }
        return t
    }

    var oneLine: String {
        guard let i = info else { return "No physical display found" }
        let g = i.g
        let hidpi = s.cfg.hiDPI ? "HiDPI on (UI looks like \(g.vw / 2)×\(g.vh / 2))" : "HiDPI off"
        return [
            "\(g.pw)×\(g.ph) panel → \(g.vw)×\(g.vh) virtual screen",
            "≈ \(String(format: "%.1f", i.inches)) inch",
            refreshText(i),
            hidpi,
            "center offset \(signed(g.centerOffsetX)), \(signed(g.centerOffsetY)) px"
        ].joined(separator: "  ·  ")
    }

    var summary: String {
        guard let i = info else { return "No physical display found" }
        let g = i.g
        return """
        Display:          \(i.name)
        Physical panel:   \(g.pw) × \(g.ph) px
        Virtual screen:   \(g.vw) × \(g.vh) px  (\(ratioName(g.ratio)))
        Position:         \(g.x) px from left, \(g.y) px from top
        Center offset:    \(signed(g.centerOffsetX)), \(signed(g.centerOffsetY)) px  (x, y)
        Refresh rate:     \(refreshText(i))
        HiDPI:            \(s.cfg.hiDPI ? "on, UI looks like \(g.vw / 2) × \(g.vh / 2)" : "off")
        Equivalent size:  ≈ \(String(format: "%.1f", i.inches)) inch
        Ambient border:   \(ambientSummary)
        """
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                List(selection: $page) {
                    ForEach(SettingsPage.allCases) { p in
                        HStack(spacing: 8) {
                            SidebarIcon(symbol: p.symbol, color: p.color)
                            Text(p.title)
                        }
                        .padding(.vertical, 2)
                        .tag(p)
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 200)

                Divider()

                VStack(alignment: .leading, spacing: 0) {
                    Text((page ?? .display).title)
                        .font(.title2.weight(.semibold))
                        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 2)
                    ScrollView {
                        Form { pageContent(page ?? .display) }
                            .formStyle(.grouped)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            Divider()

            HStack(spacing: 12) {
                Text(oneLine)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if pending {
                    Text("Changes not applied yet").font(.caption).foregroundStyle(.orange)
                }
                Button("Apply") {
                    NSApp.keyWindow?.makeFirstResponder(nil)   // commit any text field being edited
                    DispatchQueue.main.async {
                        applied = s.cfg
                        onApply()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(minWidth: 700, minHeight: 420)
    }

    // MARK: Pages

    @ViewBuilder
    func pageContent(_ p: SettingsPage) -> some View {
        switch p {
        case .display: displayPage
        case .size: sizePage
        case .ambient: ambientPage
        case .virtual: virtualPage
        case .startup: startupPage
        case .troubleshooting: troubleshootingPage
        }
    }

    @ViewBuilder var displayPage: some View {
        Section {
            Picker("Display", selection: $s.cfg.displayUUID) {
                Text("Automatic (largest display)").tag("")
                ForEach(physicalScreens(), id: \.self) { sc in
                    Text(displayLabel(sc)).tag(displayUUID(screenID(sc)))
                }
            }
            dblRow("Real panel diagonal", $s.cfg.panelInches, unit: "inch")
        } header: { Text("Physical display") }
          footer: { Text("The real size of your TV or monitor. Only used to convert inches to pixels.") }

        Section {
            Text(summary)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
        } header: { Text("Current result") }
    }

    // MARK: Size & Borders

    var lockHelp: String {
        switch s.cfg.lockMode {
        case "borders": return "You set the four borders. The screen size and aspect ratio are calculated from them."
        case "size": return "You set the screen size and aspect ratio. Only the two borders next to the chosen corner are used, to position the screen, and the other two are calculated. With Center, all four borders mark an area and the screen is centered in it."
        default: return "You set the aspect ratio. The borders mark the area the screen may use, and the largest screen of that ratio is placed in it, against the chosen corner or centered."
        }
    }

    var bordersHeader: String {
        s.cfg.lockMode == "size" && s.cfg.anchor != "center" ? "Position (borders)" : "Black borders"
    }

    var bordersFooter: String {
        guard let g = info?.g else { return "" }
        switch s.cfg.lockMode {
        case "borders": return "Pixels on each edge of the panel that stay black."
        case "size" where s.cfg.anchor != "center":
            return "The borders next to the chosen corner position the screen. The other two (greyed) are calculated."
        default: return "These borders mark the area the screen may use. Resulting black borders: top \(g.borderTop), bottom \(g.borderBottom), left \(g.borderLeft), right \(g.borderRight) px."
        }
    }

    @ViewBuilder var sizePage: some View {
        Section {
            if let i = info {
                ScreenDiagram(g: i.g, lock: s.cfg.lockMode, anchor: s.cfg.anchor,
                              ambientMode: s.cfg.ambientMode, ambientColor: ambientColorBinding.wrappedValue,
                              fillMode: s.cfg.fillMode, fillColor: fillColorBinding.wrappedValue,
                              keepBorders: s.cfg.fillKeepBorders,
                              strokeFade: s.cfg.strokeFade, fillFade: s.cfg.fillFade)
                    .frame(height: 170)
                if let n = i.g.note {
                    Label(n, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let adj = i.g.adjustment {
                    Label(adj, systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("No physical display found").foregroundStyle(.secondary)
            }
        } header: { Text("Preview") }

        Section {
            Picker("Lock", selection: $s.cfg.lockMode) {
                Text("Borders").tag("borders")
                Text("Aspect ratio").tag("aspect")
                Text("Size").tag("size")
            }
            .pickerStyle(.segmented)
        } header: { Text("What stays fixed") }
          footer: { Text(lockHelp) }

        Section {
            if s.cfg.lockMode == "borders" {
                LabeledContent("Aspect ratio (calculated)") {
                    if let g = info?.g {
                        Text("\(ratioName(g.ratio))  (\(String(format: "%.3f", g.ratio)) : 1)").foregroundStyle(.secondary)
                    }
                }
            } else {
                Picker("Aspect ratio", selection: $s.cfg.aspectPreset) {
                    Text("Match panel").tag("panel")
                    Text("16:9").tag("16:9")
                    Text("16:10").tag("16:10")
                    Text("4:3").tag("4:3")
                    Text("21:9").tag("21:9")
                    Text("Custom").tag("custom")
                }
                if s.cfg.aspectPreset == "custom" {
                    LabeledContent("Custom ratio") {
                        HStack(spacing: 6) {
                            TextField("", value: $s.cfg.customW, format: .number)
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing).frame(width: 60)
                            Text(":")
                            TextField("", value: $s.cfg.customH, format: .number)
                                .labelsHidden().textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing).frame(width: 60)
                        }
                    }
                }
            }
            if s.cfg.lockMode == "size" {
                dblRow("Screen diagonal", $s.cfg.targetInches, unit: "inch")
            } else if let i = info {
                LabeledContent("Screen size (calculated)") {
                    Text("\(i.g.vw) × \(i.g.vh) px  ·  ≈ \(String(format: "%.1f", i.inches)) inch").foregroundStyle(.secondary)
                }
            }
            if s.cfg.lockMode != "borders" {
                Picker("Align to", selection: $s.cfg.anchor) {
                    Text("Center").tag("center")
                    Text("Top left").tag("topLeft")
                    Text("Top right").tag("topRight")
                    Text("Bottom left").tag("bottomLeft")
                    Text("Bottom right").tag("bottomRight")
                }
            }
        } header: { Text("Shape and size") }

        Section {
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow { borderCell("Top", .top); borderCell("Bottom", .bottom) }
                GridRow { borderCell("Left", .left); borderCell("Right", .right) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if s.cfg.lockMode != "size" || s.cfg.anchor == "center" {
                LabeledContent("Set all sides") {
                    HStack(spacing: 6) {
                        TextField("", value: $uniform, format: .number)
                            .labelsHidden().textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing).frame(width: 72)
                        Text("px").foregroundStyle(.secondary)
                        Button("Set") {
                            s.cfg.top = uniform; s.cfg.bottom = uniform
                            s.cfg.left = uniform; s.cfg.right = uniform
                        }
                    }
                }
            }
        } header: { Text(bordersHeader) }
          footer: { Text(bordersFooter) }
    }

    func edgeBinding(_ e: Edge) -> Binding<Int> {
        Binding(
            get: {
                switch e {
                case .top: return s.cfg.top
                case .bottom: return s.cfg.bottom
                case .left: return s.cfg.left
                case .right: return s.cfg.right
                }
            },
            set: { v in
                switch e {
                case .top: s.cfg.top = v
                case .bottom: s.cfg.bottom = v
                case .left: s.cfg.left = v
                case .right: s.cfg.right = v
                }
            })
    }

    /// In the "size" lock only the two borders next to the anchor corner are inputs; the others are calculated.
    func editable(_ e: Edge) -> Bool {
        guard s.cfg.lockMode == "size", s.cfg.anchor != "center" else { return true }
        let leftAnchor = s.cfg.anchor.hasSuffix("Left"), topAnchor = s.cfg.anchor.hasPrefix("top")
        switch e {
        case .left: return leftAnchor
        case .right: return !leftAnchor
        case .top: return topAnchor
        case .bottom: return !topAnchor
        }
    }

    func resulting(_ e: Edge) -> Int {
        guard let g = info?.g else { return 0 }
        switch e {
        case .top: return g.borderTop
        case .bottom: return g.borderBottom
        case .left: return g.borderLeft
        case .right: return g.borderRight
        }
    }

    @ViewBuilder
    func borderCell(_ title: String, _ e: Edge) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 56, alignment: .leading)
            if editable(e) {
                TextField("", value: edgeBinding(e), format: .number)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing).frame(width: 72)
            } else {
                Text("\(resulting(e))").monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .trailing)
            }
            Text("px").foregroundStyle(.secondary)
        }
    }

    // MARK: Ambient

    var ambientSummary: String {
        let c = s.cfg
        func how(_ mode: String) -> String {
            mode == "fixed" ? "fixed color" : (mode == "average" ? "follows the screen" : "black")
        }
        var stroke = "stroke off"
        if c.extraBorder > 0 {
            stroke = "stroke \(c.extraBorder) px, \(how(c.ambientMode))"
            if c.strokeFade > 0 { stroke += ", fade \(c.strokeFade) px" }
        }
        var fill = "fill black"
        if c.fillMode != "off" {
            fill = "fill \(how(c.fillMode))"
            if c.fillFade > 0 { fill += ", fade \(c.fillFade) px" }
        }
        var text = stroke + "  ·  " + fill
        let follows = (c.extraBorder > 0 && c.ambientMode == "average") || c.fillMode == "average"
        if follows { text += "  ·  \(c.ambientZones) segments" }
        return text
    }

    var ambientColorBinding: Binding<Color> {
        Binding(
            get: { Color(.sRGB, red: s.cfg.ambientR, green: s.cfg.ambientG, blue: s.cfg.ambientB, opacity: 1) },
            set: { c in
                let ns = NSColor(c).usingColorSpace(.sRGB) ?? .white
                s.cfg.ambientR = Double(ns.redComponent)
                s.cfg.ambientG = Double(ns.greenComponent)
                s.cfg.ambientB = Double(ns.blueComponent)
            })
    }

    var fillColorBinding: Binding<Color> {
        Binding(
            get: { Color(.sRGB, red: s.cfg.fillR, green: s.cfg.fillG, blue: s.cfg.fillB, opacity: 1) },
            set: { c in
                let ns = NSColor(c).usingColorSpace(.sRGB) ?? .gray
                s.cfg.fillR = Double(ns.redComponent)
                s.cfg.fillG = Double(ns.greenComponent)
                s.cfg.fillB = Double(ns.blueComponent)
            })
    }

    func clamped(_ v: Binding<Int>, _ range: ClosedRange<Int>) -> Binding<Int> {
        Binding(get: { v.wrappedValue }, set: { v.wrappedValue = min(max($0, range.lowerBound), range.upperBound) })
    }

    /// A pixel field with a slider underneath. `upper` is the largest value that has any effect.
    @ViewBuilder func fadeRow(_ title: String, _ v: Binding<Int>, upper: Int) -> some View {
        intRow(title, clamped(v, 0...1000), unit: "px")
        Slider(value: Binding(get: { Double(min(max(v.wrappedValue, 0), max(upper, 1))) },
                              set: { v.wrappedValue = Int($0.rounded()) }),
               in: 0...Double(max(upper, 1)), step: 1)
            .disabled(upper <= 0)
    }

    /// A percent field with a slider underneath (stored as 0.1 ... 1).
    @ViewBuilder func percentRow(_ title: String, _ v: Binding<Double>) -> some View {
        intRow(title, Binding(get: { Int((v.wrappedValue * 100).rounded()) },
                              set: { v.wrappedValue = Double(min(max($0, 10), 100)) / 100 }), unit: "%")
        Slider(value: v, in: 0.1...1)
    }

    var fillFadeMax: Int {
        guard let g = info?.g else { return 0 }
        return g.maxFillFade(keepBorders: s.cfg.fillKeepBorders)
    }

    @ViewBuilder var ambientPage: some View {
        Section {
            if let i = info {
                ScreenDiagram(g: i.g, lock: s.cfg.lockMode, anchor: s.cfg.anchor,
                              ambientMode: s.cfg.ambientMode, ambientColor: ambientColorBinding.wrappedValue,
                              fillMode: s.cfg.fillMode, fillColor: fillColorBinding.wrappedValue,
                              keepBorders: s.cfg.fillKeepBorders,
                              strokeFade: s.cfg.strokeFade, fillFade: s.cfg.fillFade)
                    .frame(height: 170)
            }
        } header: { Text("Preview") }
          footer: { Text("Match screen is shown as a rainbow, and fades are approximate. Press Apply to see the real result.") }

        Section {
            intRow("Thickness", clamped($s.cfg.extraBorder, 0...1000), unit: "px")
            Picker("Color", selection: $s.cfg.ambientMode) {
                Text("Black").tag("off")
                Text("Fixed color").tag("fixed")
                Text("Match screen").tag("average")
            }
            .pickerStyle(.segmented)
            if s.cfg.ambientMode == "fixed" {
                ColorPicker("Stroke color", selection: ambientColorBinding, supportsOpacity: false)
            }
            if s.cfg.ambientMode == "average" {
                percentRow("Brightness", $s.cfg.ambientBrightness)
            }
            fadeRow("Fade into fill", $s.cfg.strokeFade, upper: s.cfg.extraBorder)
        } header: { Text("Stroke") }
          footer: {
            Text("The stroke is a border of this many physical pixels around the usable screen, inside the borders you set on Size & Borders (so your dead-pixel strip always stays black). The screen gets this much smaller on every side. 0 turns the stroke off. The fade makes the outer part of the stroke blend into the fill over this many pixels (at most the thickness). 0 keeps a sharp edge.")
        }

        Section {
            Picker("Color", selection: $s.cfg.fillMode) {
                Text("Black").tag("off")
                Text("Fixed color").tag("fixed")
                Text("Match screen").tag("average")
            }
            .pickerStyle(.segmented)
            if s.cfg.fillMode == "fixed" {
                ColorPicker("Fill color", selection: fillColorBinding, supportsOpacity: false)
            }
            if s.cfg.fillMode == "average" {
                percentRow("Brightness", $s.cfg.fillBrightness)
            }
            fadeRow("Fade in from stroke", $s.cfg.fillFade, upper: fillFadeMax)
            Toggle("Keep my dead-pixel borders black", isOn: $s.cfg.fillKeepBorders)
        } header: { Text("Fill") }
          footer: {
            Text("The fill is everything outside the stroke. The fade lets the fill start this many pixels out from the stroke's edge, as far as there is room (a fade needs a stroke, and the fill's room ends at your dead-pixel borders if they are kept black). Turn the switch off to let the fill cover the borders you set on Size & Borders as well.")
        }

        if s.cfg.ambientMode == "average" || s.cfg.fillMode == "average" {
            Section {
                LabeledContent("Segments") {
                    Stepper(value: clamped($s.cfg.ambientZones, 2...24), in: 2...24) {
                        Text("\(s.cfg.ambientZones) along the top and bottom").monospacedDigit()
                    }
                }
                LabeledContent("Smoothness") {
                    Slider(value: $s.cfg.ambientSmooth, in: 0...0.95).frame(width: 180)
                }
            } header: { Text("Match screen") }
              footer: {
                Text("Like the LED strips behind some TVs: the light takes the average color of the screen next to it, segment by segment, and blends smoothly between segments and around the corners. Segments and smoothness are shared by stroke and fill. It uses the same screen capture as the app already does, so no extra permission is needed.")
            }
        }
    }

    // MARK: Other pages

    @ViewBuilder var virtualPage: some View {
        Section {
            Toggle("HiDPI (2×)", isOn: $s.cfg.hiDPI)
            Picker("Refresh rate", selection: $s.cfg.refresh) {
                Text("30 Hz").tag(30); Text("60 Hz").tag(60); Text("120 Hz").tag(120)
            }
        } footer: { Text("HiDPI makes the interface look half the pixel size (sharper, larger text).") }

        Section {
            Toggle("Keep the mouse on the virtual screen", isOn: $s.cfg.confineMouse)
        } footer: { Text("Stops the pointer wandering onto the black border, where clicks do nothing.") }
    }

    @ViewBuilder var startupPage: some View {
        Section {
            Toggle("Start automatically when the app launches", isOn: $s.cfg.autoStartOnLaunch)
            intRow("Delay after login", $s.cfg.loginDelay, unit: "sec")
            intRow("Delay after wake", $s.cfg.startDelay, unit: "sec")
            Toggle("Pause while the screen is locked", isOn: $s.cfg.pauseWhenLocked)
            intRow("Delay after unlock", $s.cfg.unlockDelay, unit: "sec")
        } footer: {
            Text("The delays give the display time to settle before the virtual screen is built. If your screen goes green at login, increase the login delay or turn off automatic start and use Re-apply from the menu.")
        }

        Section {
            Toggle("Allow URL commands", isOn: $s.cfg.allowURLCommands)
        } header: { Text("Automation") }
          footer: {
            Text("Lets Shortcuts, Raycast, Alfred and similar tools control UsableDisplay with usabledisplay://enable, disable, toggle, reapply and settings, for example `open usabledisplay://toggle`. Off by default, because any app or web page can open these links while it is on. Opening the app again from Spotlight or Finder always makes sure the virtual screen is on, whatever this setting is.")
        }
    }

    @ViewBuilder var troubleshootingPage: some View {
        Section {
            Picker("Setup stage", selection: $s.cfg.debugStage) {
                Text("Full (normal)").tag(4)
                Text("1: virtual display only").tag(1)
                Text("2: + display layout").tag(2)
                Text("3: + black overlay, no capture").tag(3)
            }
        } header: { Text("Setup") }
          footer: { Text("Stops setup early to find which step causes a problem. Leave on Full for normal use.") }

        Section {
            Button("Reset all settings to defaults", role: .destructive) { s.cfg = Config() }
        } footer: { Text("Restores every setting, including the border sizes. Press Apply afterwards to use them.") }
    }

    // MARK: Rows

    func intRow(_ title: String, _ v: Binding<Int>, unit: String = "px") -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: v, format: .number)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing).frame(width: 80)
                Text(unit).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            }
        }
    }

    func dblRow(_ title: String, _ v: Binding<Double>, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: v, format: .number)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing).frame(width: 80)
                Text(unit).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            }
        }
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var settingsWindow: NSWindow?
    var debounce: DispatchWorkItem?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let path = Bundle.main.path(forResource: "MenuIcon", ofType: "png"),
           let img = NSImage(contentsOfFile: path) {
            img.size = NSSize(width: img.size.width / 3, height: img.size.height / 3)  // PNG is @3x
            img.isTemplate = true   // adapts to light/dark menu bar
            item.button?.image = img
        } else {
            item.button?.image = NSImage(systemSymbolName: "rectangle.inset.filled", accessibilityDescription: "UsableDisplay")
        }
        Controller.shared.onStatusChange = { [weak self] in self?.buildMenu() }
        Controller.shared.onNeedsAttention = { [weak self] in Task { @MainActor in self?.openSettings() } }
        buildMenu()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Controller.shared.systemWillSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Controller.shared.systemDidWake(delay: Double(Settings.shared.cfg.startDelay)) }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Controller.shared.screenDidLock() }
        }
        dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Controller.shared.screenDidUnlock() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
        let cfg = Settings.shared.cfg
        if cfg.autoStartOnLaunch {
            // Shortly after boot (login item) use the longer delay; a manual launch later uses the short one.
            let recentBoot = ProcessInfo.processInfo.systemUptime < 600
            Controller.shared.scheduleAutoStart(after: Double(recentBoot ? cfg.loginDelay : cfg.startDelay))
        } else {
            Controller.shared.setStatus("Idle. Choose Re-apply to start.")
        }
    }

    func applicationWillTerminate(_ n: Notification) { Controller.shared.stop() }

    // MARK: Control without the menu bar icon

    /// Opening the app again (Spotlight, Finder, Launchpad, `open -a`) while it is already running
    /// lands here. It makes sure the virtual screen is enabled and up, so a hidden menu bar icon
    /// can never lock you out. If the screen can't be built, Settings opens instead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSLog("UsableDisplay: reopened, making sure the virtual screen is on")
        enableDisplay()
        return false
    }

    func enableDisplay() {
        Settings.shared.cfg.enabled = true
        buildMenu()
        Controller.shared.ensureRunning()
    }

    func disableDisplay() {
        Settings.shared.cfg.enabled = false
        buildMenu()
        Controller.shared.stop()
    }

    /// usabledisplay://enable | disable | toggle | reapply | settings
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "usabledisplay" { handleURL(url) }
    }

    func handleURL(_ url: URL) {
        guard Settings.shared.cfg.allowURLCommands else {
            NSLog("UsableDisplay: ignored \(url.absoluteString) because URL commands are turned off (Settings > Startup)")
            NSSound.beep()
            return
        }
        let command = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        NSLog("UsableDisplay: URL command '\(command)'")
        switch command {
        case "enable":   enableDisplay()
        case "disable":  disableDisplay()
        case "toggle":
            // On and up -> off. Anything else (off, failed, waiting) -> try to turn it on.
            if Settings.shared.cfg.enabled && Controller.shared.running { disableDisplay() } else { enableDisplay() }
        case "reapply":
            Controller.shared.start(quiet: true)
        case "settings": openSettings()
        default:
            NSLog("UsableDisplay: unknown URL command '\(command)'")
            NSSound.beep()
        }
    }

    func buildMenu() {
        let m = NSMenu()
        let st = NSMenuItem(title: "Status: " + String(Controller.shared.status.prefix(80)), action: nil, keyEquivalent: "")
        st.isEnabled = false
        m.addItem(st)
        m.addItem(.separator())
        let en = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        en.state = Settings.shared.cfg.enabled ? .on : .off
        m.addItem(en)
        m.addItem(NSMenuItem(title: "Re-apply", action: #selector(reapply), keyEquivalent: "r"))
        m.addItem(NSMenuItem(title: "Restore Displays (emergency)", action: #selector(restoreDisplays), keyEquivalent: ""))
        m.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for i in m.items where i.action != #selector(NSApplication.terminate(_:)) { i.target = self }
        item.menu = m
    }

    @objc func toggleEnabled() {
        Settings.shared.cfg.enabled.toggle()
        buildMenu()
        Settings.shared.cfg.enabled ? Controller.shared.start() : Controller.shared.stop()
    }
    @objc func reapply() { Controller.shared.start() }
    @objc func restoreDisplays() { Controller.shared.restoreDisplays() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("login item error: \(error)") }
        buildMenu()
    }
    @objc func openSettings() {
        if settingsWindow == nil {
            let host = NSHostingView(rootView: SettingsView(onApply: { Controller.shared.start() }))
            let vis = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(820, vis.width - 40), height: min(800, vis.height - 80)),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "UsableDisplay Settings"
            w.contentView = host
            w.contentMinSize = NSSize(width: 700, height: 420)
            w.isReleasedWhenClosed = false
            if !w.setFrameUsingName("UsableDisplaySettings2") { w.center() }
            _ = w.setFrameAutosaveName("UsableDisplaySettings2")
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // Re-run automatically when the HDMI display disconnects/reconnects (e.g. TV power cycle).
    func screensChanged() {
        debounce?.cancel()
        let w = DispatchWorkItem {
            Task { @MainActor in
                let cfg = Settings.shared.cfg
                guard cfg.enabled, !Controller.shared.asleep, !Controller.shared.screenLocked else { return }
                let present = pickPhysical(cfg) != nil
                if present && !Controller.shared.running && Controller.shared.wantsAutoRestart { Controller.shared.scheduleAutoStart(after: 3) }
                else if !present && Controller.shared.running && Controller.shared.established { Controller.shared.stop(autoRestart: true) }
            }
        }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()   // blocks for the app's lifetime, so `delegate` stays alive
}
