import SwiftUI

/// The opening screen: the app's own picture drawn line by line, its name and its version. It lies over the app
/// while the app gets ready underneath, takes about two seconds, and a touch sends it away sooner.
struct SplashScreen: View {
    /// Called when it has finished (or was touched): the caller takes it away.
    var done: () -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @State private var house = 0.0          // how much of the outline is drawn
    @State private var panels = 0.0         // 0...3: how many panels are lit
    @State private var arc = 0.0            // how far the sun has come along its path
    @State private var lamp = 0.0           // the camera and the ground it watches
    @State private var words = 0.0
    @State private var leaving = false
    /// After the first time the picture is drawn twice as fast: it has been seen, and the cameras are what is wanted.
    @AppStorage("openedBefore") private var seen = false

    static let night = Color(red: 0.035, green: 0.065, blue: 0.16)
    private static let line = Color(red: 0.36, green: 0.75, blue: 1.0)
    private static let wall = Color(red: 0.09, green: 0.18, blue: 0.38)
    private static let amber = Color(red: 0.96, green: 0.65, blue: 0.14)
    private static let sun = Color(red: 1.0, green: 0.93, blue: 0.72)
    private static let ember = Color(red: 1.0, green: 0.52, blue: 0.16)

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? ""
        let b = info?["CFBundleVersion"] as? String ?? ""
        return b.isEmpty ? "Version \(v)" : "Version \(v) (\(b))"
    }

    var body: some View {
        ZStack {
            Self.night.ignoresSafeArea()
            VStack(spacing: 28) {
                picture
                    .frame(maxWidth: 300, maxHeight: 300)
                    .aspectRatio(1, contentMode: .fit)
                VStack(spacing: 6) {
                    Text("Camdwell")
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(Self.version)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                .opacity(words)
                .offset(y: (1 - words) * 10)
            }
            .padding(40)
        }
        .opacity(leaving ? 0 : 1)
        .scaleEffect(leaving ? 1.06 : 1)
        .contentShape(Rectangle())
        .onTapGesture { leave() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Camdwell, \(Self.version)")
        .onAppear(perform: play)
    }

    private var picture: some View {
        ZStack {
            Ground().stroke(Self.line.opacity(0.16), lineWidth: 1)
                .mask(RadialGradient(colors: [.white, .clear], center: UnitPoint(x: 0.5, y: 0.7), startRadius: 30, endRadius: 170))
                .opacity(house)
            // the ground the camera watches
            Plan(points: [(515, 878), (935, 866), (720, 1024), (575, 1024)])
                .fill(LinearGradient(colors: [Self.ember.opacity(0.42), Self.ember.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                .opacity(lamp)
            // the sun's path, and the sun on it
            SunPath(upTo: arc).stroke(Self.amber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .shadow(color: Self.amber.opacity(0.8), radius: 6)
            // the walls and the roof, filled once the lines are there
            House(part: .faces).fill(Self.wall.opacity(0.75)).opacity(max(0, house * 2 - 1))
            House(part: .lines).trim(from: 0, to: house)
                .stroke(Self.line, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .shadow(color: Self.line.opacity(0.9), radius: 7)
            ForEach(0..<3, id: \.self) { i in
                let lit = min(1, max(0, panels - Double(i)))
                RoofPanel(index: i).fill(Self.amber)
                    .overlay(RoofPanel(index: i).stroke(Self.sun.opacity(0.8), lineWidth: 1.5))
                    .shadow(color: Self.amber.opacity(0.7), radius: 8)
                    .opacity(lit)
                    .scaleEffect(0.86 + 0.14 * lit)
            }
            Trail(upTo: arc).fill(Self.sun.opacity(0.55))
            Sun(at: arc).fill(Self.sun).shadow(color: Self.sun, radius: 12).opacity(arc > 0.02 ? 1 : 0)
            // the camera on the corner of the house
            Spot(x: 510, y: 730, r: 20 + 6 * lamp).fill(Self.ember)
                .shadow(color: Self.ember, radius: 10 * lamp)
                .opacity(lamp)
        }
        .drawingGroup()
    }

    private func play() {
        if still {
            // no movement asked for: the finished picture, shown for a moment
            house = 1; panels = 3; arc = 1; lamp = 1; words = 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { leave() }
            return
        }
        let k = seen ? 0.5 : 1.0
        withAnimation(.easeInOut(duration: 0.75 * k)) { house = 1 }
        withAnimation(.easeOut(duration: 1.1 * k).delay(0.25 * k)) { arc = 1 }
        withAnimation(.easeOut(duration: 0.6 * k).delay(0.6 * k)) { panels = 3 }
        withAnimation(.spring(response: 0.45 * k, dampingFraction: 0.55).delay(1.0 * k)) { lamp = 1 }
        withAnimation(.easeOut(duration: 0.45 * k).delay(1.05 * k)) { words = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2 * k) { leave(); seen = true }
    }

    private func leave() {
        guard !leaving else { return }
        withAnimation(.easeIn(duration: 0.3)) { leaving = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { done() }
    }
}

// MARK: the picture's parts

// Everything is laid out on the app icon's own 1024 x 1024 square and scaled to whatever room there is.

private func place(_ x: Double, _ y: Double, in r: CGRect) -> CGPoint {
    CGPoint(x: r.minX + r.width * x / 1024, y: r.minY + r.height * y / 1024)
}

/// A filled outline through the given corners.
private struct Plan: Shape {
    let points: [(Double, Double)]
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (i, q) in points.enumerated() { i == 0 ? p.move(to: place(q.0, q.1, in: r)) : p.addLine(to: place(q.0, q.1, in: r)) }
        p.closeSubpath()
        return p
    }
}

private struct House: Shape {
    enum Part { case lines, faces }
    let part: Part
    // corners: the roof's four, the far wall's two, and the three on the ground
    private static let eaveL = (145.0, 455.0), ridgeL = (330.0, 200.0), ridgeR = (700.0, 410.0), eaveF = (510.0, 665.0)
    private static let eaveR = (880.0, 455.0), baseR = (880.0, 665.0), baseF = (510.0, 875.0), baseL = (145.0, 660.0)

    func path(in r: CGRect) -> Path {
        func at(_ q: (Double, Double)) -> CGPoint { place(q.0, q.1, in: r) }
        var p = Path()
        switch part {
        case .faces:
            p.addLines([at(Self.eaveL), at(Self.eaveF), at(Self.baseF), at(Self.baseL)]); p.closeSubpath()
            p.addLines([at(Self.eaveF), at(Self.ridgeR), at(Self.eaveR), at(Self.baseR), at(Self.baseF)]); p.closeSubpath()
        case .lines:
            // drawn in the order a pen would take: up the corner, round the roof, then the walls
            p.move(to: at(Self.baseF)); p.addLine(to: at(Self.eaveF))
            p.addLine(to: at(Self.eaveL)); p.addLine(to: at(Self.ridgeL)); p.addLine(to: at(Self.ridgeR)); p.addLine(to: at(Self.eaveF))
            p.move(to: at(Self.ridgeR)); p.addLine(to: at(Self.eaveR)); p.addLine(to: at(Self.baseR)); p.addLine(to: at(Self.baseF))
            p.addLine(to: at(Self.baseL)); p.addLine(to: at(Self.eaveL))
        }
        return p
    }
}

/// One of the three panels on the roof, laid along the roof's own slope.
private struct RoofPanel: Shape {
    let index: Int
    func path(in r: CGRect) -> Path {
        // the roof as a slanted sheet: from its lower left corner, `u` runs up the slope and `v` along the eave
        let o = (145.0, 455.0), u = (185.0, -255.0), v = (365.0, 210.0)
        let v0 = 0.13 + 0.28 * Double(index), v1 = v0 + 0.21
        func at(_ a: Double, _ b: Double) -> CGPoint { place(o.0 + u.0 * a + v.0 * b, o.1 + u.1 * a + v.1 * b, in: r) }
        var p = Path()
        p.addLines([at(0.22, v0), at(0.84, v0), at(0.84, v1), at(0.22, v1)])
        p.closeSubpath()
        return p
    }
}

/// Where the sun is after a share `t` of its way: it rises on the left and stops high on the right.
private func sunPlace(_ t: Double, in r: CGRect) -> CGPoint {
    let a = (180 + 127 * min(1, max(0, t))) * Double.pi / 180
    return place(512 + 443 * cos(a), 500 + 345 * sin(a), in: r)
}

/// The whole arc over the house, drawn as far as the sun has pulled it and a little ahead.
private struct SunPath: Shape {
    var upTo: Double
    var animatableData: Double { get { upTo } set { upTo = newValue } }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let end = min(1, upTo * 1.45)                       // the line runs on past the sun to the far side
        guard end > 0 else { return p }
        let steps = 60
        for i in 0...steps {
            let t = end * Double(i) / Double(steps)
            let a = (180 + 180 * t) * Double.pi / 180
            let q = place(512 + 443 * cos(a), 500 + 345 * sin(a), in: r)
            i == 0 ? p.move(to: q) : p.addLine(to: q)
        }
        return p
    }
}

private struct Sun: Shape {
    var at: Double
    var animatableData: Double { get { at } set { at = newValue } }
    func path(in r: CGRect) -> Path {
        let c = sunPlace(at, in: r), d = r.width * 42 / 1024
        return Path(ellipseIn: CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2))
    }
}

/// The dots of light from the sun down to the panels, appearing as the sun nears its place.
private struct Trail: Shape {
    var upTo: Double
    var animatableData: Double { get { upTo } set { upTo = newValue } }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let from = (730.0, 262.0), to = (478.0, 347.0)
        let shown = Int((max(0, upTo - 0.7) / 0.3 * 6).rounded(.down))
        for i in 0..<min(6, shown) {
            let f = Double(i) / 5
            let c = place(from.0 + (to.0 - from.0) * f, from.1 + (to.1 - from.1) * f, in: r), d = r.width * 9 / 1024
            p.addEllipse(in: CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2))
        }
        return p
    }
}

private struct Spot: Shape {
    let x: Double, y: Double
    var r: Double
    var animatableData: Double { get { r } set { r = newValue } }
    func path(in rect: CGRect) -> Path {
        let c = place(x, y, in: rect), d = rect.width * r / 1024
        return Path(ellipseIn: CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2))
    }
}

/// The faint floor the house stands on.
private struct Ground: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for i in -4...10 {
            let k = Double(i) * 105
            p.move(to: place(-100 + k, 1024, in: r)); p.addLine(to: place(790 + k, 512, in: r))
            p.move(to: place(1124 - k, 1024, in: r)); p.addLine(to: place(234 - k, 512, in: r))
        }
        return p
    }
}
