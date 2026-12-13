import SwiftUI

// Illustrated hardware objects: cassette, one-piece handset, VU meter.

/// Compact cassette (`CassetteBody` artwork) with a printed label and reel
/// hubs (`CassetteHub`) that turn while audio plays. Without a `width` it
/// fills the width it is offered. `isInserted` hides the lower edge in a deck
/// slot, leaving the label and reels.
struct CassetteView: View {
    let isPlaying: Bool
    var label = "Jaha"
    var width: CGFloat?
    var isInserted = false

    // Geometry of the artwork, in source pixels (675 x 415).
    static func aspectRatio(isInserted: Bool) -> CGFloat {
        source.width / (isInserted ? insertedHeight : source.height)
    }

    private static let source = CGSize(width: 675, height: 415)
    private static let insertedHeight: CGFloat = 292
    private static let labelRect = CGRect(x: 51, y: 47, width: 569, height: 82)
    private static let hubCentres = [CGPoint(x: 198.5, y: 203.5), CGPoint(x: 477, y: 204)]
    private static let hubDiameter: CGFloat = 100

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / Self.source.width
            ZStack(alignment: .topLeading) {
                Image("CassetteBody")
                    .resizable()
                    .frame(width: Self.source.width * scale, height: Self.source.height * scale)

                Text(label.uppercased())
                    .font(RetroFont.digits(Self.labelRect.height * scale * 0.34))
                    .tracking(1)
                    .foregroundStyle(Retro.ink.opacity(0.85))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: Self.labelRect.width * scale, height: Self.labelRect.height * scale)
                    .offset(x: Self.labelRect.minX * scale, y: Self.labelRect.minY * scale)

                ForEach(Self.hubCentres.indices, id: \.self) { index in
                    let centre = Self.hubCentres[index]
                    CassetteHub(isTurning: isPlaying, diameter: Self.hubDiameter * scale)
                        .offset(
                            x: (centre.x - Self.hubDiameter / 2) * scale,
                            y: (centre.y - Self.hubDiameter / 2) * scale
                        )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .clipped()
            .overlay(alignment: .bottom) {
                if isInserted {
                    // Lip of the deck slot the cassette slides into.
                    LinearGradient(colors: [Color.black.opacity(0.9), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 8)
                        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }
                        .shadow(color: .black.opacity(0.6), radius: 3, y: -2)
                }
            }
        }
        .aspectRatio(Self.aspectRatio(isInserted: isInserted), contentMode: .fit)
        .frame(width: width)
        .shadow(color: .black.opacity(0.45), radius: 3, y: 2)
        .accessibilityHidden(true)
    }
}

/// Narrow window onto the cassette's reels, as seen through the smoked lid
/// of a tape deck. Crops the `CassetteBody` artwork to the reel band.
struct CassetteReelWindow: View {
    let isPlaying: Bool
    var width: CGFloat = 112

    // Visible band of the 675 x 415 artwork, in source pixels.
    private static let band = CGRect(x: 118, y: 142, width: 440, height: 124)
    private static let source = CGSize(width: 675, height: 415)
    private static let hubCentres = [CGPoint(x: 198.5, y: 203.5), CGPoint(x: 477, y: 204)]
    private static let hubDiameter: CGFloat = 100

    var body: some View {
        let scale = width / Self.band.width
        ZStack(alignment: .topLeading) {
            Image("CassetteBody")
                .resizable()
                .frame(width: Self.source.width * scale, height: Self.source.height * scale)
            ForEach(Self.hubCentres.indices, id: \.self) { index in
                let centre = Self.hubCentres[index]
                CassetteHub(isTurning: isPlaying, diameter: Self.hubDiameter * scale)
                    .offset(
                        x: (centre.x - Self.hubDiameter / 2) * scale,
                        y: (centre.y - Self.hubDiameter / 2) * scale
                    )
            }
        }
        .offset(x: -Self.band.minX * scale, y: -Self.band.minY * scale)
        .frame(width: width, height: Self.band.height * scale, alignment: .topLeading)
        .clipped()
        // Smoked lid with a glint across the top.
        .overlay(
            LinearGradient(colors: [Color.white.opacity(0.1), Color.black.opacity(0.15), Color.black.opacity(0.3)], startPoint: .top, endPoint: .bottom)
        )
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.black.opacity(0.8), lineWidth: 1.5))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1).padding(1.5))
        .accessibilityHidden(true)
    }
}

/// Inserted cassette on the left and a key on the right at the cassette's
/// full height, sharing the row with no dead space.
struct CassetteDeckLayout: Layout {
    /// Key width as a fraction of the cassette width.
    var keyRatio: CGFloat = 0.42
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        return CGSize(width: width, height: cassetteWidth(in: width) / CassetteView.aspectRatio(isInserted: true))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let cassette = cassetteWidth(in: bounds.width)
        let key = bounds.width - cassette - spacing
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: cassette, height: bounds.height))
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - key, y: bounds.minY),
            proposal: ProposedViewSize(width: key, height: bounds.height)
        )
    }

    private func cassetteWidth(in width: CGFloat) -> CGFloat {
        (width - spacing) / (1 + keyRatio)
    }
}

/// Reel hub, drawn rather than a bitmap: the old `CassetteHub` image had its
/// lighting and an off-centre rim baked in, so turning it wobbled and the
/// shading went round with it. Here only the flat ring and its six teeth turn;
/// the light and shadow stay put, so the hub reads as a true circle.
private struct CassetteHub: View {
    let isTurning: Bool
    let diameter: CGFloat

    private static let bone = Color(red: 0.90, green: 0.88, blue: 0.82)

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !isTurning)) { context in
                let angle = isTurning ? context.date.timeIntervalSinceReferenceDate * 140 : 0
                ZStack {
                    CassetteHubRing().fill(Self.bone, style: FillStyle(eoFill: true))
                    CassetteHubShape().fill(Self.bone)
                }
                    .rotationEffect(.degrees(angle.truncatingRemainder(dividingBy: 360)))
            }
            // Fixed lighting over the ring: lit from the top left.
            CassetteHubRing()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.35), Color.clear, Color.black.opacity(0.28)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    style: FillStyle(eoFill: true)
                )
            Circle()
                .strokeBorder(Color.black.opacity(0.35), lineWidth: max(diameter * 0.025, 0.5))
            Circle()
                .strokeBorder(Color.black.opacity(0.25), lineWidth: max(diameter * 0.02, 0.5))
                .padding(diameter * (0.5 - CassetteHubShape.innerRadiusRatio))
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.45), radius: diameter * 0.03, y: diameter * 0.02)
    }
}

/// The six inward teeth of the hub (the ring itself is `CassetteHubRing`).
struct CassetteHubShape: Shape {
    static let innerRadiusRatio: CGFloat = 0.33
    static let toothLengthRatio: CGFloat = 0.065
    static let toothWidthRatio: CGFloat = 0.085

    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 2 * Self.innerRadiusRatio
        var path = Path()
        let length = outer * 2 * Self.toothLengthRatio
        let half = outer * Self.toothWidthRatio
        let rootX: CGFloat = inner + outer * 0.02
        let tipX: CGFloat = inner - length
        let local: [CGPoint] = [
            CGPoint(x: rootX, y: -half),
            CGPoint(x: rootX, y: half),
            CGPoint(x: tipX, y: half),
            CGPoint(x: tipX, y: -half),
        ]
        for index in 0..<6 {
            let angle = CGFloat(index) * .pi / 3
            let c: CGFloat = cos(angle)
            let s: CGFloat = sin(angle)
            // Tooth from just inside the ring to `length` towards the centre.
            var corners: [CGPoint] = []
            for point in local {
                let x: CGFloat = centre.x + point.x * c - point.y * s
                let y: CGFloat = centre.y + point.x * s + point.y * c
                corners.append(CGPoint(x: x, y: y))
            }
            path.addLines(corners)
            path.closeSubpath()
        }
        return path
    }
}

/// The ring alone (for the fixed lighting), even-odd filled.
struct CassetteHubRing: Shape {
    func path(in rect: CGRect) -> Path {
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * 2 * CassetteHubShape.innerRadiusRatio
        var path = Path()
        path.addEllipse(in: CGRect(x: rect.midX - outer, y: rect.midY - outer, width: outer * 2, height: outer * 2))
        path.addEllipse(in: CGRect(x: rect.midX - inner, y: rect.midY - inner, width: inner * 2, height: inner * 2))
        return path
    }
}

/// 1950s switchboard operator at her language machine. She works the board
/// while the tutor thinks (`OperatorWork` / `OperatorWork2`), and turns round
/// to the learner (`OperatorTalk`) to listen and to speak, flapping the
/// `OperatorMouth` patch while the tutor's voice plays.
struct OperatorSceneView: View {
    enum Pose: Equatable {
        case resting
        case working
        case listening
        case talking
    }

    let pose: Pose

    // Geometry of the artwork, in source pixels.
    static let source = CGSize(width: 932, height: 1456)
    /// Where the machine's coiled cord leaves the bottom of the artwork.
    static let cordExit = CGPoint(x: 415, y: 1456)
    private static let mouth = CGRect(x: 647, y: 197, width: 196, height: 154)

    private var isTurned: Bool {
        pose == .listening || pose == .talking
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / Self.source.width
            ZStack(alignment: .topLeading) {
                // Contact shadows traced from the artwork's own feet, so the
                // cabinet, shoes and stool stand on the faceplate.
                Image("OperatorShadow").resizable()
                // Only the cross-fade is animated: an animation over the whole
                // scene would also slide its size when the screen relayouts,
                // pulling the artwork's cord away from the drawn one.
                //
                // Both poses hold the whole machine, so two half-faded layers
                // would let the backdrop flash through it mid-turn. Underneath
                // lies the working picture wherever all three poses are solid;
                // with the working pose below the talking one, that makes the
                // turn an exact dissolve that never thins the machine.
                Image("OperatorBase").resizable()
                workingFrame
                    .animation(.easeInOut(duration: 0.22)) { $0.opacity(isTurned ? 0 : 1) }
                talkingFrame(scale: scale)
                    .animation(.easeInOut(duration: 0.22)) { $0.opacity(isTurned ? 1 : 0) }
                // The talking frame sits two pixels higher on the machine.
                OscilloscopeGlass()
                    .frame(width: Self.scopeGlass.width * scale, height: Self.scopeGlass.height * scale)
                    .offset(x: Self.scopeGlass.minX * scale, y: (Self.scopeGlass.minY - (isTurned ? 2 : 0)) * scale)
            }
        }
        .aspectRatio(Self.source, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// The oscilloscope's glass inside its bezel, painted over by
    /// `OscilloscopeGlass`.
    private static let scopeGlass = CGRect(x: 152, y: 189, width: 116, height: 136)

    /// Two moments at the board, swapped in an uneven rhythm so the
    /// hands look busy rather than mechanical.
    private var workingFrame: some View {
        TimelineView(.animation(minimumInterval: 0.2, paused: pose != .working)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.2)
            let pattern = [false, false, true, true, true, false, true, false, false, true, true]
            let second = pose == .working && pattern[tick % pattern.count]
            // A clean swap: the second frame is transparent where her first
            // pose reached, so the two cannot be layered.
            Image(second ? "OperatorWork2" : "OperatorWork").resizable()
        }
    }

    private func talkingFrame(scale: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 0.09, paused: pose != .talking)) { context in
            let open = pose == .talking && Self.isMouthOpen(at: context.date)
            Image("OperatorTalk").resizable()
                .overlay(alignment: .topLeading) {
                    Image("OperatorMouth").resizable()
                        .frame(width: Self.mouth.width * scale, height: Self.mouth.height * scale)
                        .offset(x: Self.mouth.minX * scale, y: Self.mouth.minY * scale)
                        .opacity(open ? 1 : 0)
                }
        }
    }

    /// Syllable-like flapping: mostly open, with short closes and a breath
    /// every couple of seconds.
    private static func isMouthOpen(at date: Date) -> Bool {
        let tick = Int(date.timeIntervalSinceReferenceDate / 0.11)
        if tick % 23 < 3 { return false }
        let hash = (UInt64(truncatingIfNeeded: tick) &* 2_654_435_761) >> 13
        return hash % 8 < 5
    }
}

/// Amber oscilloscope face with a trace that never stops wandering: the
/// machine is always on, whatever the lesson is doing.
struct OscilloscopeGlass: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let glass = Path(ellipseIn: CGRect(origin: .zero, size: size))
                canvas.clip(to: glass)
                canvas.fill(glass, with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.42, green: 0.25, blue: 0.07),
                        Color(red: 0.22, green: 0.12, blue: 0.03),
                        Color(red: 0.06, green: 0.04, blue: 0.02),
                    ]),
                    center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                    startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.62
                ))

                // Graticule.
                let grid = Color(red: 1, green: 0.62, blue: 0.2).opacity(0.28)
                for column in 1..<6 {
                    let x = size.width * CGFloat(column) / 6
                    canvas.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(grid), lineWidth: 0.5)
                }
                for row in 1..<7 {
                    let y = size.height * CGFloat(row) / 7
                    canvas.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(grid), lineWidth: 0.5)
                }

                // Trace: a few drifting sines under a slowly breathing
                // envelope.
                let mid = size.height * 0.48
                let envelope = 0.75 + 0.25 * sin(t * 0.7)
                var trace = Path()
                let steps = 80
                for step in 0...steps {
                    let u = Double(step) / Double(steps)
                    let wave = 0.55 * sin(u * 15 - t * 4.1)
                        + 0.3 * sin(u * 31 - t * 6.7 + 1.3)
                        + 0.15 * sin(u * 57 + t * 2.9)
                    let point = CGPoint(x: size.width * u, y: mid - size.height * 0.2 * envelope * wave)
                    if step == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                }
                let amber = Color(red: 1, green: 0.66, blue: 0.24)
                canvas.drawLayer { glow in
                    glow.addFilter(.blur(radius: size.width * 0.04))
                    glow.stroke(trace, with: .color(amber.opacity(0.9)), lineWidth: size.width * 0.05)
                }
                canvas.stroke(trace, with: .color(Color(red: 1, green: 0.88, blue: 0.62)), lineWidth: max(0.8, size.width * 0.014))

                // Curved glass: dark rim and a soft sheen at the top left.
                canvas.fill(glass, with: .radialGradient(
                    Gradient(colors: [.clear, .clear, .black.opacity(0.55)]),
                    center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                    startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.52
                ))
                canvas.fill(
                    Path(ellipseIn: CGRect(x: size.width * 0.16, y: size.height * 0.08, width: size.width * 0.4, height: size.height * 0.2)),
                    with: .color(.white.opacity(0.07))
                )
            }
        }
        .allowsHitTesting(false)
    }
}

/// The operator scene with the learner's talk key in the foreground, wired
/// into her machine by a coiled cord.
struct OperatorStage<Key: View>: View {
    let pose: OperatorSceneView.Pose
    @ViewBuilder let key: Key

    var body: some View {
        VStack(spacing: 0) {
            OperatorSceneView(pose: pose)
                .overlay {
                    GeometryReader { proxy in
                        let scale = proxy.size.width / OperatorSceneView.source.width
                        Color.clear
                            .frame(width: 1, height: 1)
                            .anchorPreference(key: CordEndsKey.self, value: .center) { ["scene": $0] }
                            .position(
                                x: OperatorSceneView.cordExit.x * scale,
                                y: OperatorSceneView.cordExit.y * scale - 2
                            )
                    }
                }
                .frame(maxHeight: .infinity)
                .padding(.bottom, 30)

            key
                .anchorPreference(key: CordEndsKey.self, value: .center) { ["key": $0] }
        }
        .backgroundPreferenceValue(CordEndsKey.self) { ends in
            GeometryReader { proxy in
                if let scene = ends["scene"], let key = ends["key"] {
                    CoiledCord(from: proxy[key], to: proxy[scene])
                }
            }
        }
    }
}

/// Ends of the talk-key cord: the key's centre and the cord's exit from the
/// operator artwork.
private struct CordEndsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGPoint>] = [:]

    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Coiled telephone cord running from the foreground up into the scene,
/// thinning with distance.
struct CoiledCord: View {
    let from: CGPoint
    let to: CGPoint
    var nearWidth: CGFloat = 12
    var farWidth: CGFloat = 6

    var body: some View {
        Canvas { context, _ in
            // Rises from behind the key and carries on along the line of
            // the cord drawn in the artwork.
            let c1 = CGPoint(x: from.x - 70, y: from.y - 30)
            let c2 = CGPoint(x: to.x + 32, y: to.y + 130)
            let samples = 90
            var points: [CGPoint] = []
            for index in 0...samples {
                let t = CGFloat(index) / CGFloat(samples)
                points.append(CGPoint(
                    x: Self.bezier(t, from.x, c1.x, c2.x, to.x),
                    y: Self.bezier(t, from.y, c1.y, c2.y, to.y)
                ))
            }
            func width(at index: Int) -> CGFloat {
                nearWidth + (farWidth - nearWidth) * CGFloat(index) / CGFloat(samples)
            }
            // Soft shadow on the faceplate, then the rubber body.
            for index in 1..<points.count {
                var segment = Path()
                segment.move(to: points[index - 1])
                segment.addLine(to: points[index])
                let shadow = segment.applying(CGAffineTransform(translationX: 2, y: 4))
                context.stroke(shadow, with: .color(.black.opacity(0.28)), style: StrokeStyle(lineWidth: width(at: index) + 2, lineCap: .round))
            }
            for index in 1..<points.count {
                var segment = Path()
                segment.move(to: points[index - 1])
                segment.addLine(to: points[index])
                context.stroke(segment, with: .color(Color(white: 0.04)), style: StrokeStyle(lineWidth: width(at: index) * 0.7, lineCap: .round))
            }
            // Coil turns: overlapping glossy rubber loops, lit from the upper
            // left like the cord in the artwork, packed tighter as the cord
            // recedes.
            var travelled: CGFloat = 0
            var nextTurn: CGFloat = 0
            for index in 1..<points.count {
                let a = points[index - 1]
                let b = points[index]
                let length = hypot(b.x - a.x, b.y - a.y)
                travelled += length
                guard travelled >= nextTurn, length > 0 else { continue }
                let w = width(at: index)
                let angle = atan2(b.y - a.y, b.x - a.x)
                let loop = CGRect(x: -w * 0.32, y: -w / 2, width: w * 0.64, height: w)
                var turn = context
                turn.translateBy(x: b.x, y: b.y)
                turn.rotate(by: .radians(Double(angle)))
                turn.fill(Path(ellipseIn: loop), with: .color(Color(red: 0.07, green: 0.05, blue: 0.05)))
                turn.stroke(Path(ellipseIn: loop), with: .color(.black.opacity(0.7)), lineWidth: 0.6)
                // Highlight sits toward the upper left whatever the cord's
                // direction.
                turn.rotate(by: .radians(-Double(angle)))
                let glint = CGRect(x: -w * 0.24, y: -w * 0.34, width: w * 0.26, height: w * 0.3)
                turn.fill(Path(ellipseIn: glint), with: .color(Color(red: 0.75, green: 0.6, blue: 0.55).opacity(0.38)))
                nextTurn = travelled + w * 0.4
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func bezier(_ t: CGFloat, _ p0: CGFloat, _ p1: CGFloat, _ p2: CGFloat, _ p3: CGFloat) -> CGFloat {
        let u = 1 - t
        let start = u * u * u * p0
        let middle = 3 * u * t * (u * p1 + t * p2)
        return start + middle + t * t * t * p3
    }
}

/// 1980s Swedish classroom computer (`SchoolComputer` artwork) with an amber
/// greeting and blinking cursor drawn on its CRT, resting on a contact shadow.
struct SchoolComputerView: View {
    var width: CGFloat = 300
    /// Pages of terminal lines typed out on the screen one after another, then
    /// looped. nil shows the static "HEJ! / VÄLKOMMEN" greeting.
    var pages: [[String]]? = nil

    // Geometry of the artwork, in source pixels (1351 x 934).
    private static let source = CGSize(width: 1351, height: 934)
    private static let glass = CGRect(x: 280, y: 140, width: 580, height: 330)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    var body: some View {
        let scale = width / Self.source.width
        Image("SchoolComputer")
            .resizable()
            .frame(width: width, height: Self.source.height * scale)
            .overlay(alignment: .topLeading) {
                TimelineView(.periodic(from: .now, by: pages == nil ? 0.6 : 0.04)) { context in
                    let cursorOn = Int(context.date.timeIntervalSinceReferenceDate / 0.5) % 2 == 0
                    screen(at: context.date, cursorOn: cursorOn, scale: scale)
                        .foregroundStyle(Retro.amber)
                        .shadow(color: Retro.amber.opacity(0.75), radius: 4)
                        .frame(width: Self.glass.width * scale, height: Self.glass.height * scale, alignment: .leading)
                        .offset(x: Self.glass.minX * scale, y: Self.glass.minY * scale)
                }
            }
            .background(alignment: .bottom) {
                Ellipse()
                    .fill(Color.black.opacity(0.6))
                    .frame(width: width * 0.96, height: 26)
                    .blur(radius: 10)
                    .offset(y: 8)
            }
            .onAppear { startedAt = Date() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pages.map { $0.joined().map { line in line.replacingOccurrences(of: "> ", with: "") }.joined(separator: " ") } ?? "")
            .accessibilityHidden(pages == nil)
    }

    @ViewBuilder
    private func screen(at date: Date, cursorOn: Bool, scale: CGFloat) -> some View {
        if let pages, !pages.isEmpty {
            let lines = TerminalTyping.visibleLines(
                pages: pages,
                elapsed: date.timeIntervalSince(startedAt),
                animated: !reduceMotion
            )
            VStack(alignment: .leading, spacing: 4 * scale) {
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Text(line + (index == lines.count - 1 && cursorOn ? "█" : " "))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .font(RetroFont.digits(40 * scale))
            .padding(.leading, 26 * scale)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 30 * scale)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("> HEJ!")
                Text("> VÄLKOMMEN" + (cursorOn ? "█" : " "))
            }
            .font(RetroFont.digits(54 * scale))
        }
    }
}

/// Typewriter timing for `SchoolComputerView`'s pages: a pure function of
/// elapsed time, so the screen needs no timers or state of its own.
enum TerminalTyping {
    static let secondsPerCharacter = 0.05
    static let pauseAfterLine = 0.3
    static let holdPage = 3.5
    static let blankBetweenPages = 0.4

    static func visibleLines(pages: [[String]], elapsed: TimeInterval, animated: Bool) -> [String] {
        let durations = pages.map(pageDuration)
        let cycle = durations.reduce(0, +)
        guard animated else {
            // Reduce Motion: whole pages, switched without typing.
            let page = Int(max(elapsed, 0) / 6) % pages.count
            return pages[page]
        }
        var t = max(elapsed, 0).truncatingRemainder(dividingBy: max(cycle, 0.1))
        for (page, duration) in zip(pages, durations) {
            if t >= duration {
                t -= duration
                continue
            }
            var lines: [String] = []
            for line in page {
                let typing = Double(line.count) * secondsPerCharacter
                if t >= typing + pauseAfterLine {
                    lines.append(line)
                    t -= typing + pauseAfterLine
                } else {
                    lines.append(String(line.prefix(max(0, Int(t / secondsPerCharacter)))))
                    return lines
                }
            }
            // The page is typed: hold it, then a blank screen before the next one.
            return t < holdPage ? lines : [""]
        }
        return [""]
    }

    private static func pageDuration(_ page: [String]) -> TimeInterval {
        page.reduce(0) { $0 + Double($1.count) * secondsPerCharacter + pauseAfterLine } + holdPage + blankBetweenPages
    }
}

/// Row of amber LED segments used as an audio progress strip.
/// An LED strip that fills over an expected wait (from recently recorded
/// waits), then creeps towards full instead of stalling.
struct EstimatedLoadStrip: View {
    let startedAt: Date
    let expected: TimeInterval
    var segments = 20
    var height: CGFloat = 8
    /// The caption for the whole seconds left, or for nil once past the estimate.
    var caption: ((Int?) -> String)?

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 0.5)) { context in
            let elapsed = max(context.date.timeIntervalSince(startedAt), 0)
            VStack(spacing: 8) {
                SegmentProgressBar(
                    progress: Self.progress(elapsed: elapsed, expected: expected),
                    segments: segments,
                    height: height
                )
                if let caption {
                    Text(caption(Self.remainingSeconds(elapsed: elapsed, expected: expected)))
                        .font(RetroFont.label(11, weight: .medium))
                        .foregroundStyle(Retro.labelOnDarkSoft)
                        .monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func progress(elapsed: TimeInterval, expected: TimeInterval) -> Double {
        let expected = max(expected, 1)
        if elapsed <= expected {
            return 0.9 * elapsed / expected
        }
        return 0.9 + 0.08 * (1 - exp(-(elapsed - expected) / 15))
    }

    static func remainingSeconds(elapsed: TimeInterval, expected: TimeInterval) -> Int? {
        let remaining = Int((expected - elapsed).rounded(.up))
        return remaining > 0 ? remaining : nil
    }
}

struct SegmentProgressBar: View {
    let progress: Double
    var segments = 24
    var height: CGFloat = 12

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { index in
                let lit = Double(index) < progress * Double(segments)
                RoundedRectangle(cornerRadius: 1)
                    .fill(lit ? Retro.amber : Retro.amber.opacity(0.14))
                    .shadow(color: lit ? Retro.amber.opacity(0.6) : .clear, radius: 2)
            }
        }
        .frame(height: height)
    }
}
