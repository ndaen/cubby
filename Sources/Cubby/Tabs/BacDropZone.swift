// Zone de dépôt scindée de l'onglet Fichiers : Bac (garder) / Réduire (compresser).
// Animations calquées sur la maquette validée (brag-output-2026-11-30-174930).
import AppKit
import SwiftUI

enum DropSide: Equatable { case bac, shrink }

// MARK: - Logique pure (testée)

enum DropSplit {
    static let gap: CGFloat = 8
    static let hoveredShare: CGFloat = 0.6

    /// Largeur de la carte Bac : moitié au repos, ~60/40 vers la carte survolée.
    static func leftWidth(total: CGFloat, hovered: DropSide?) -> CGFloat {
        let usable = max(0, total - gap)
        switch hovered {
        case nil: return usable / 2
        case .bac: return usable * hoveredShare
        case .shrink: return usable * (1 - hoveredShare)
        }
    }

    /// Carte visée. Le séparateur suit la carte survolée (plus large), d'où une
    /// hystérésis naturelle : pas de bascule nerveuse au milieu.
    static func side(x: CGFloat, total: CGFloat, current: DropSide?) -> DropSide {
        x < leftWidth(total: total, hovered: current) + gap / 2 ? .bac : .shrink
    }
}

enum Magnet {
    static func smooth(_ x: CGFloat) -> CGFloat { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }

    /// L'icône se penche et glisse légèrement vers le curseur (`d` = curseur − icône).
    static func lean(_ d: CGSize) -> (offset: CGSize, degrees: Double) {
        let tx = min(max(d.width * 0.035, -4), 4)
        let ty = min(max(d.height * 0.03, -1), 2.5)
        let rot = min(max(d.width * 0.06, -8), 8)
        return (CGSize(width: tx, height: ty), rot)
    }

    /// Le point de chute est attiré vers le curseur, d'autant plus qu'il est proche
    /// (petit « snap » sous 70 pt). Renvoie le décalage et l'échelle du point de chute.
    static func pull(slot: CGPoint, cursor: CGPoint) -> (offset: CGSize, scale: CGFloat) {
        let dx = cursor.x - slot.x, dy = cursor.y - slot.y
        let near = smooth(1 - hypot(dx, dy) / 70)
        let k = 0.2 + 0.42 * near
        var off = CGSize(width: dx * k, height: dy * k)
        let len = hypot(off.width, off.height), cap: CGFloat = 18
        if len > cap { off = CGSize(width: off.width / len * cap, height: off.height / len * cap) }
        return (off, 1 + 0.12 * near)
    }
}

// MARK: - Bordure en pointillés qui converge vers le curseur

/// Contour d'un rectangle arrondi en deux moitiés partant du point opposé au
/// curseur et finissant au point le plus proche : un pointillé qui avance le
/// long du tracé « coule » vers le curseur des deux côtés.
struct ConvergingBorder: Shape {
    var focus: CGPoint
    var radius: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 0.75
        let r = rect.insetBy(dx: inset, dy: inset)
        let rad = min(radius - inset, r.width / 2, r.height / 2)
        let e1 = r.width - 2 * rad, e2 = r.height - 2 * rad, arc = CGFloat.pi * rad / 2
        let total = 2 * e1 + 2 * e2 + 4 * arc
        guard total > 0 else { return Path() }

        func point(_ s0: CGFloat) -> CGPoint {
            var s = s0.truncatingRemainder(dividingBy: total); if s < 0 { s += total }
            let (x0, y0) = (r.minX, r.minY)
            if s < e1 { return CGPoint(x: x0 + rad + s, y: y0) }; s -= e1
            if s < arc { let a = -CGFloat.pi / 2 + s / rad; return CGPoint(x: r.maxX - rad + rad * cos(a), y: y0 + rad + rad * sin(a)) }; s -= arc
            if s < e2 { return CGPoint(x: r.maxX, y: y0 + rad + s) }; s -= e2
            if s < arc { let a = s / rad; return CGPoint(x: r.maxX - rad + rad * cos(a), y: r.maxY - rad + rad * sin(a)) }; s -= arc
            if s < e1 { return CGPoint(x: r.maxX - rad - s, y: r.maxY) }; s -= e1
            if s < arc { let a = CGFloat.pi / 2 + s / rad; return CGPoint(x: x0 + rad + rad * cos(a), y: r.maxY - rad + rad * sin(a)) }; s -= arc
            if s < e2 { return CGPoint(x: x0, y: r.maxY - rad - s) }; s -= e2
            let a = CGFloat.pi + s / rad
            return CGPoint(x: x0 + rad + rad * cos(a), y: y0 + rad + rad * sin(a))
        }

        // point du contour le plus proche du curseur (échantillonné tous les 2 pt)
        var best: CGFloat = 0, bestD = CGFloat.infinity
        var s: CGFloat = 0
        while s < total {
            let p = point(s), d = (p.x - focus.x) * (p.x - focus.x) + (p.y - focus.y) * (p.y - focus.y)
            if d < bestD { bestD = d; best = s }
            s += 2
        }
        let start = best + total / 2, half = total / 2, n = max(2, Int(half / 2))
        var path = Path()
        for dir in [1.0, -1.0] as [CGFloat] {
            path.move(to: point(start))
            for i in 1...n { path.addLine(to: point(start + dir * half * CGFloat(i) / CGFloat(n))) }
        }
        return path
    }
}

// MARK: - Une carte (Bac ou Réduire)

struct DropCard<Content: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let hovered: Bool
    let dimmed: Bool
    let cursor: CGPoint?          // position du curseur dans la carte
    var gulp: Int = 0             // incrémenté à chaque dépôt : l'icône plonge et rebondit
    var showsHeader: Bool = true
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static var height: CGFloat { 119 }

    var body: some View {
        GeometryReader { g in
            let size = g.size
            let focus = cursor ?? CGPoint(x: size.width / 2, y: size.height - 24)
            ZStack(alignment: .top) {
                // fond : noir au repos, miel sombre quand la carte attire le fichier
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(hovered ? Color(red: 0.114, green: 0.082, blue: 0.035).opacity(0.95)
                                  : Color.white.opacity(0.02))

                // halo miel qui suit le curseur
                if let c = cursor, hovered {
                    Circle()
                        .fill(RadialGradient(colors: [.cubby.opacity(0.30), .cubby.opacity(0.10), .cubby.opacity(0)],
                                             center: .center, startRadius: 0, endRadius: 85))
                        .frame(width: 170, height: 170)
                        .position(c)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

                // contour : pointillés gris au repos, miel convergents au survol
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                    .foregroundStyle(Color.secondary)
                    .opacity(hovered ? 0 : 1)
                TimelineView(.animation(paused: !hovered || reduceMotion)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    ConvergingBorder(focus: focus)
                        .stroke(Color.cubby, style: StrokeStyle(
                            lineWidth: 1.5, dash: [6],
                            dashPhase: reduceMotion ? 0 : -CGFloat((t * 15).truncatingRemainder(dividingBy: 12))))
                }
                .opacity(hovered ? 1 : 0)

                if showsHeader {
                    header(size: size)
                        .transition(.opacity)
                }
                content()
                    .frame(width: size.width, height: size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(height: Self.height)
        .opacity(dimmed ? 0.6 : 1)
    }

    // icône + titre + sous-titre en haut ; point de chute en bas, attiré par le curseur
    private func header(size: CGSize) -> some View {
        let iconCenter = CGPoint(x: size.width / 2, y: 27)
        let lean = (hovered && !reduceMotion && cursor != nil)
            ? Magnet.lean(CGSize(width: cursor!.x - iconCenter.x, height: cursor!.y - iconCenter.y))
            : (CGSize.zero, 0)
        let slot = CGPoint(x: size.width / 2, y: size.height - 21)
        let pull = (hovered && !reduceMotion && cursor != nil)
            ? Magnet.pull(slot: slot, cursor: cursor!) : (CGSize.zero, 1)
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 26, height: 24)
                    .foregroundStyle(hovered ? Color.cubby : Color.secondary)
                    .keyframeAnimator(initialValue: Gulp(), trigger: gulp) { v, g in
                        v.scaleEffect(g.scale).offset(y: g.y)
                    } keyframes: { _ in
                        KeyframeTrack(\.y) {
                            SpringKeyframe(5, duration: 0.12, spring: .snappy)
                            SpringKeyframe(-2, duration: 0.18, spring: .bouncy)
                            SpringKeyframe(0, duration: 0.3, spring: .smooth)
                        }
                        KeyframeTrack(\.scale) {
                            SpringKeyframe(0.8, duration: 0.12, spring: .snappy)
                            SpringKeyframe(1.12, duration: 0.18, spring: .bouncy)
                            SpringKeyframe(1, duration: 0.3, spring: .smooth)
                        }
                    }
                    .scaleEffect(hovered ? 1.1 : 1)
                    .rotationEffect(.degrees(lean.1))
                    .offset(lean.0)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hovered ? Color.cubby : Color.primary)
                    .padding(.top, 6)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .lineLimit(1)
            .padding(.top, 15)

            // point de chute : un emplacement de fichier qui vient au-devant du curseur
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.cubby.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.cubby.opacity(0.08)))
                .frame(width: 26, height: 26)
                .scaleEffect(pull.1)
                // vers le haut, à peine : il ne doit jamais couvrir le sous-titre
                .position(x: slot.x + pull.0.width, y: slot.y + max(pull.0.height, -3))
                .opacity(hovered ? 1 : 0)
        }
    }

    struct Gulp { var y: CGFloat = 0; var scale: CGFloat = 1 }
}

// MARK: - Réduction en cours / terminée, dans la carte Réduire

struct ShrinkProgressView: View {
    let job: ShrinkModel.Job
    let queue: Int
    var onCancel: (() -> Void)?
    @ObservedObject private var loc = Loc.shared

    var body: some View {
        VStack(spacing: 8) {
            ShrinkRing(url: job.source, phase: job.phase, side: 34, ring: 52)
            ShrinkPill(phase: job.phase, onCancel: onCancel)
        }
        .padding(.top, 4)
        .overlay(alignment: .topTrailing) {
            if queue > 1 {
                Text("+\(queue - 1)")
                    .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .offset(x: 46, y: 0)
            }
        }
    }
}

/// Vignette pressée (2 pulsations) dans un anneau de progression miel, puis coche.
struct ShrinkRing: View {
    let url: URL
    let phase: ShrinkModel.Phase
    let side: CGFloat
    let ring: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var progress: Double {
        switch phase {
        case .queued: 0
        case .working(let p): p
        case .done, .failed: 1
        }
    }
    private var working: Bool { if case .working = phase { true } else { phase == .queued } }

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.12), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(failed ? Color.orange : Color.cubby, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: progress)
            ThumbnailView(url: url, side: side)
                .keyframeAnimator(initialValue: Squash(), repeating: working && !reduceMotion) { v, s in
                    v.scaleEffect(x: s.x, y: s.y)
                } keyframes: { _ in
                    KeyframeTrack(\.x) {
                        SpringKeyframe(1.14, duration: 0.14, spring: .snappy)
                        SpringKeyframe(0.96, duration: 0.16, spring: .bouncy)
                        SpringKeyframe(1.14, duration: 0.14, spring: .snappy)
                        SpringKeyframe(1, duration: 0.3, spring: .bouncy)
                        LinearKeyframe(1, duration: 0.5)
                    }
                    KeyframeTrack(\.y) {
                        SpringKeyframe(0.84, duration: 0.14, spring: .snappy)
                        SpringKeyframe(1.04, duration: 0.16, spring: .bouncy)
                        SpringKeyframe(0.84, duration: 0.14, spring: .snappy)
                        SpringKeyframe(1, duration: 0.3, spring: .bouncy)
                        LinearKeyframe(1, duration: 0.5)
                    }
                }
        }
        .frame(width: ring, height: ring)
        .overlay(alignment: .topTrailing) {
            if let badge {
                Image(systemName: badge.0)
                    .font(.system(size: ring * 0.3, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, badge.1)
                    .background(Circle().fill(.black).padding(-1.5))
                    .offset(x: ring * 0.06, y: -ring * 0.04)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.42, dampingFraction: 0.6), value: badge?.0)
    }

    private var failed: Bool { if case .failed = phase { true } else { false } }
    private var badge: (String, Color)? {
        switch phase {
        case .done(let r): return ("checkmark.circle.fill", r.reached ? .cubby : .orange)
        case .failed: return ("exclamationmark.circle.fill", .orange)
        default: return nil
        }
    }

    struct Squash { var x: CGFloat = 1; var y: CGFloat = 1 }
}

/// « 4,1 Mo → 487 Ko », « Déjà sous 500 Ko », message d'erreur…
struct ShrinkPill: View {
    let phase: ShrinkModel.Phase
    var onCancel: (() -> Void)?
    @ObservedObject private var loc = Loc.shared
    @ObservedObject private var shrink = ShrinkModel.shared

    var body: some View {
        Group {
            switch phase {
            case .queued, .working:
                HStack(spacing: 6) {
                    Text(loc.s("Shrinking…", "Réduction…")).foregroundStyle(.secondary)
                    if let onCancel {
                        Button(action: onCancel) {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(loc.s("Cancel", "Annuler"))
                    }
                }
                .padding(.vertical, 3)
            case .done(let r) where r.alreadySmall:
                pill(Text(loc.s("Already under \(size(shrink.target))", "Déjà sous \(size(shrink.target))")), tint: .cubby)
            case .done(let r):
                VStack(spacing: 3) {
                    pill(Text("\(size(r.before)) ").foregroundStyle(.secondary)
                         + Text(Image(systemName: "arrow.right")).foregroundStyle(r.reached ? Color.cubby : .orange)
                         + Text(" \(size(r.after))").fontWeight(.semibold),
                         tint: r.reached ? .cubby : .orange)
                        .help(r.reached ? "" : loc.s("Smallest possible size — target not reached",
                                                     "Taille minimale possible — cible non atteinte"))
                    // PDF recomposé en images : le dire, le texte n'est plus sélectionnable
                    if r.output.pathExtension.lowercased() == "pdf", !r.keptText {
                        Text(loc.s("Text turned into images", "Texte converti en image"))
                            .font(.system(size: 9)).foregroundStyle(.tertiary)
                    }
                }
            case .failed(let msg):
                pill(Text(msg), tint: .orange)
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private func size(_ b: Int) -> String { ShrinkFormat.size(b, fr: loc.lang == "fr") }

    private func pill(_ text: Text, tint: Color) -> some View {
        text
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
            .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 1))
    }
}

// MARK: - Les deux cartes côte à côte

struct BacDropSplit: View {
    let hovered: DropSide?
    let cursor: CGPoint?
    let gulp: Int
    let ripple: Ripple?
    @ObservedObject var shrink: ShrinkModel
    @ObservedObject private var loc = Loc.shared

    struct Ripple: Equatable { let id = UUID(); let point: CGPoint }

    var body: some View {
        GeometryReader { g in
            let leftW = DropSplit.leftWidth(total: g.size.width, hovered: hovered)
            let rightX = leftW + DropSplit.gap
            let presented = shrink.presented
            ZStack(alignment: .topLeading) {
                HStack(spacing: DropSplit.gap) {
                    DropCard(icon: "tray.and.arrow.down", title: "Bac",
                             subtitle: loc.s("Keep within reach", "Garder à portée"),
                             hovered: hovered == .bac, dimmed: hovered == .shrink,
                             cursor: hovered == .bac ? cursor : nil, gulp: gulp) { EmptyView() }
                        .frame(width: leftW)
                    DropCard(icon: "arrow.down.right.and.arrow.up.left",
                             title: loc.s("Shrink", "Réduire"),
                             subtitle: "\(ShrinkFormat.size(shrink.target, fr: loc.lang == "fr")) max",
                             hovered: hovered == .shrink, dimmed: hovered == .bac,
                             cursor: hovered == .shrink ? cursor.map { CGPoint(x: $0.x - rightX, y: $0.y) } : nil,
                             showsHeader: presented == nil || hovered == .shrink) {
                        if let job = presented, hovered != .shrink {
                            ShrinkProgressView(job: job, queue: shrink.dropQueueCount,
                                               onCancel: { shrink.cancel(job.id) })
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                }
                if let ripple { RippleView(point: ripple.point).id(ripple.id) }
            }
        }
        .frame(height: 119)
    }
}

/// Onde miel qui part du point de dépôt.
struct RippleView: View {
    let point: CGPoint
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [.cubby.opacity(0), .cubby.opacity(0.45), .cubby.opacity(0)],
                                 center: .center, startRadius: 66, endRadius: 120))
            .frame(width: 240, height: 240)
            .scaleEffect(grown ? 1 : 0.15)
            .opacity(grown || reduceMotion ? 0 : 1)
            .position(point)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeOut(duration: 0.6)) { grown = true } }
    }
}

// MARK: - Glisser-déposer

struct BacDropDelegate: DropDelegate {
    let width: CGFloat
    @Binding var dragging: Bool
    @Binding var side: DropSide?
    @Binding var cursor: CGPoint?
    let rejects: () -> Bool            // glisser qu'on ignore (puce du bac qui sort)
    let onDrop: (DropSide, CGPoint, [NSItemProvider]) -> Void

    static let magnet = Animation.spring(response: 0.45, dampingFraction: 0.62)

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) && !rejects() }

    func dropEntered(info: DropInfo) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) { dragging = true }
        update(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) {
            dragging = false; side = nil; cursor = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let s = side ?? DropSplit.side(x: info.location.x, total: width, current: nil)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        // la session est finie : on ne compte pas sur un dropExited après le dépôt
        // (la carte reste affichée via holdSide le temps de l'animation)
        dragging = false; side = nil; cursor = nil
        onDrop(s, info.location, info.itemProviders(for: [.fileURL]))
        return true
    }

    private func update(_ info: DropInfo) {
        let s = DropSplit.side(x: info.location.x, total: width, current: side)
        if s != side {
            // un cran sur le trackpad à chaque bascule, pas en continu
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            withAnimation(Self.magnet) { side = s }
        }
        withAnimation(.interactiveSpring(response: 0.22, dampingFraction: 0.86)) { cursor = info.location }
    }
}

extension NSItemProvider {
    /// URLs de fichiers portées par une liste de fournisseurs, dans l'ordre.
    @MainActor
    static func fileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            let url: URL? = await withCheckedContinuation { c in
                _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u?.standardizedFileURL) }
            }
            if let url { urls.append(url) }
        }
        return urls
    }
}
