import SwiftUI
import CoreImage

// Shared by Crate for Mac and Crate for iPhone (ios/ references this folder).

// "Record shop at night" × "DJ console" — same tokens as web/src/index.css (converted from oklch).
extension Color {
    static let bg = Color(red: 0.073, green: 0.051, blue: 0.037)
    static let bg2 = Color(red: 0.097, green: 0.071, blue: 0.054)
    static let bg3 = Color(red: 0.142, green: 0.111, blue: 0.090)
    static let bg4 = Color(red: 0.189, green: 0.152, blue: 0.127)
    static let line = Color(red: 0.192, green: 0.163, blue: 0.144)
    static let text1 = Color(red: 0.939, green: 0.906, blue: 0.837)
    static let text2 = Color(red: 0.732, green: 0.687, blue: 0.627)
    static let text3 = Color(red: 0.534, green: 0.496, blue: 0.453)
    static let amber = Color(red: 0.968, green: 0.654, blue: 0.304)
    static let amberInk = Color(red: 0.147, green: 0.076, blue: 0.017)
    static let star = Color(red: 0.960, green: 0.760, blue: 0.371)

    /// Camelot wheel position -> hue, so harmonically close keys look close. A (minor) sits darker.
    static func key(_ k: String) -> Color {
        let n = Double(Int(k.dropLast()) ?? 1)
        return Color(hue: ((n - 1) * 30 + 15).truncatingRemainder(dividingBy: 360) / 360,
                     saturation: k.hasSuffix("A") ? 0.5 : 0.38, brightness: k.hasSuffix("A") ? 0.82 : 0.92)
    }
}
extension Font {
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .serif) }
}

/// The vinyl mark. 33⅓ rpm when spinning.
struct Record: View {
    var size: CGFloat
    var spinning = false
    var body: some View {
        TimelineView(.animation(paused: !spinning)) { t in
            Canvas { ctx, sz in
                let r = sz.width / 2, c = CGPoint(x: r, y: r)
                ctx.fill(Path(ellipseIn: CGRect(origin: .zero, size: sz)), with: .color(Color(red: 0.05, green: 0.035, blue: 0.025)))
                var g = r * 0.97
                while g > r * 0.34 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - g, y: c.y - g, width: g * 2, height: g * 2)), with: .color(.white.opacity(0.035)), lineWidth: 0.6)
                    g -= max(1.6, r * 0.018)
                }
                let l = r * 0.3
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - l, y: c.y - l, width: l * 2, height: l * 2)), with: .color(.amber))
                // a printed mark on the label so the spin is visible
                ctx.fill(Path(CGRect(x: c.x - l * 0.08, y: c.y - l * 0.85, width: l * 0.16, height: l * 0.35)), with: .color(.amberInk.opacity(0.5)))
                let h = r * 0.03
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - h, y: c.y - h, width: h * 2, height: h * 2)), with: .color(.bg))
            }
            .rotationEffect(.degrees(spinning ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 360 : 0))
        }
        .frame(width: size, height: size)
    }
}

/// Roon-style signal path under the title: file › what happened › where it came out. Gold = bit-perfect.
struct Chain: View {
    let q: Quality
    var body: some View {
        let color: Color = switch q.grade {
        case .pure: .amber
        case .lossless: Color(red: 0.55, green: 0.82, blue: 0.62)
        case .lossy: .text3
        case .degraded: Color(red: 0.93, green: 0.55, blue: 0.42)
        }
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).shadow(color: q.grade == .pure ? .amber : .clear, radius: 4)
            Text([q.source, q.untouched ? "original" : q.stream, q.output ?? ""].filter { !$0.isEmpty }.joined(separator: "  ›  "))
        }
        .font(.system(size: 10.5)).foregroundStyle(q.grade == .pure ? Color.amber : Color.text3).lineLimit(1)
        .help(q.why)
    }
}

// ---- artwork + its colour -----------------------------------------------------------------------
struct Artwork: View {
    var id: String?
    var url: URL? = nil   // a ready-made image URL (Spotify) instead of a library cover id
    var size = 300
    var corner: CGFloat = 4
    var body: some View {
        AsyncImage(url: url ?? API.cover(id, size: size), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { ZStack { Color.bg3; Circle().fill(Color.bg4).frame(width: 18) } }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(.white.opacity(0.06)))
    }
}

/// Average colour of a cover (saturation-weighted via CIAreaAverage on a boosted copy), for header glows.
@MainActor @Observable final class Tint {
    static let shared = Tint()
    var colors: [String: Color] = [:]
    static func color(_ id: String?) -> Color? { id.flatMap { shared.colors[$0] } }
    static func load(_ id: String?) async {
        guard let id, shared.colors[id] == nil, let url = API.cover(id, size: 64),
              let (data, _) = try? await URLSession.shared.data(from: url), let ci = CIImage(data: data) else { return }
        let boosted = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
        guard let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: boosted, kCIInputExtentKey: CIVector(cgRect: ci.extent)])?.outputImage else { return }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        shared.colors[id] = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
    }
}

// ---- shared bits --------------------------------------------------------------------------------
struct Stars: View {
    let song: Song
    var size: CGFloat = 10
    @State private var hover = 0
    var body: some View {
        let value = song.userRating ?? 0
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: "star.fill").font(.system(size: size))
                    .foregroundStyle(n <= (hover > 0 ? hover : value) ? Color.star : Color.text3.opacity(0.3))
                    .onHover { hover = $0 ? n : 0 }
                    .onTapGesture { Library.shared.rate(song, n) }
            }
        }
        .accessibilityElement().accessibilityLabel("Rating").accessibilityValue("\(value) of 5")
        .accessibilityAdjustableAction { d in Library.shared.rate(song, max(1, min(5, value + (d == .increment ? 1 : -1)))) }
    }
}

struct KeyChip: View {
    let key: String?
    var body: some View {
        if let k = key {
            Text(k).font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.key(k)).padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.key(k).opacity(0.17)))
        }
    }
}
