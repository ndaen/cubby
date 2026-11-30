import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ShelfItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let size: Int           // relevée une fois à l'ajout (le bac ne fait pas de stat par rendu)

    init(url: URL) {
        self.url = url
        size = Shrinker.fileSize(url)
    }
}

@MainActor
final class FileShelf: ObservableObject {
    static let shared = FileShelf()
    init() {}
    @Published var items: [ShelfItem] = []

    func add(_ urls: [URL]) {
        for u in urls where !items.contains(where: { $0.url == u }) {
            items.append(ShelfItem(url: u))
        }
    }
    /// Ajoute `url` juste après l'élément `id` (à la fin s'il a disparu).
    func insert(_ url: URL, after id: UUID) {
        guard !items.contains(where: { $0.url == url }) else { return }
        let i = items.firstIndex { $0.id == id }.map { $0 + 1 } ?? items.endIndex
        items.insert(ShelfItem(url: url), at: i)
    }
    func remove(_ item: ShelfItem) { items.removeAll { $0.id == item.id } }
    func clear() { items.removeAll() }
}

struct BacTabView: View {
    @StateObject private var shelf = FileShelf.shared
    @ObservedObject private var shrink = ShrinkModel.shared
    @ObservedObject private var loc = Loc.shared
    // glisser en cours au-dessus de la zone
    @State private var dragging = false
    @State private var side: DropSide?
    @State private var cursor: CGPoint?
    @State private var width: CGFloat = 508
    // après un dépôt : la carte reste le temps de l'animation (avalé / lecture des URL)
    @State private var holdSide: DropSide?
    @State private var gulp = 0
    @State private var ripple: BacDropSplit.Ripple?
    @State private var previewed: ShelfItem?
    @State private var hoverTask: Task<Void, Never>?

    private static let land = Animation.spring(response: 0.42, dampingFraction: 0.6)
    private var splitShown: Bool { dragging || holdSide != nil || shrink.presented != nil }

    var body: some View {
        ZStack {
            if splitShown {
                BacDropSplit(hovered: dragging ? side : holdSide, cursor: cursor, gulp: gulp,
                             ripple: ripple, shrink: shrink)
                    .transition(.opacity)
            } else if shelf.items.isEmpty {
                emptyZone.transition(.opacity)
            } else {
                filledZone.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { width = g.size.width }
                .onChange(of: g.size.width) { _, w in width = w }
        })
        .onDrop(of: [.fileURL], delegate: BacDropDelegate(width: width, dragging: $dragging,
                                                          side: $side, cursor: $cursor,
                                                          rejects: isShelfDrag, onDrop: drop))
        .animation(.spring(response: 0.5, dampingFraction: 0.72), value: splitShown)
        .onChange(of: splitShown) { _, shown in
            // la rangée disparaît sous la souris sans « fin de survol » : pas d'aperçu orphelin
            if shown { hoverTask?.cancel(); previewed = nil }
        }
        .onChange(of: shelf.items) { _, items in
            // un fichier retiré ne doit pas laisser son aperçu derrière lui
            if let p = previewed, !items.contains(p) { hoverTask?.cancel(); previewed = nil }
        }
    }

    /// Glisser d'une puce du bac (vers une autre app) : la zone ne doit pas le
    /// prendre pour un dépôt — elle remplacerait la rangée, et la puce glissée avec.
    private func isShelfDrag() -> Bool {
        let board = NSPasteboard(name: .drag)
        let urls = board.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let known = Set(shelf.items.map { $0.url.standardizedFileURL })
        return !urls.isEmpty && urls.allSatisfy { known.contains($0.standardizedFileURL) }
    }

    private func drop(_ target: DropSide, at point: CGPoint, _ providers: [NSItemProvider]) {
        holdSide = target
        switch target {
        case .bac:
            gulp += 1
            ripple = .init(point: point)
            Task {
                let start = ContinuousClock.now
                let urls = await NSItemProvider.fileURLs(from: providers)
                try? await Task.sleep(until: start + .milliseconds(420))   // le bac avale d'abord
                withAnimation(Self.land) {
                    shelf.add(urls)
                    holdSide = nil
                }
                ripple = nil
            }
        case .shrink:
            Task {
                let urls = await NSItemProvider.fileURLs(from: providers)
                shrink.shrink(urls, origin: .drop)
                holdSide = nil
            }
        }
    }

    private var emptyZone: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
            .foregroundStyle(Color.secondary)
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down").font(.title)
                        .foregroundStyle(.secondary)
                    Text(loc.s("Drag files here", "Glissez des fichiers ici")).font(.subheadline)
                    Text(loc.s("they stay within reach — or drop them on Shrink",
                               "ils restent à portée — ou déposez-les sur Réduire")).font(.caption2).foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
            }
            .overlay(alignment: .bottomTrailing) { targetMenu.padding(6) }
    }

    // taille cible de « Réduire », mémorisée
    private var targetMenu: some View {
        Menu {
            ForEach(ShrinkModel.presets, id: \.self) { p in
                Button {
                    shrink.target = p
                } label: {
                    if p == shrink.target { Label(size(p), systemImage: "checkmark") } else { Text(size(p)) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                Text("≤ \(size(shrink.target))")
            }
            .font(.system(size: 10, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help(loc.s("Shrink target size", "Taille visée par Réduire"))
    }

    private func size(_ b: Int) -> String { ShrinkFormat.size(b, fr: loc.lang == "fr") }

    private var filledZone: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(loc.s("\(shelf.items.count) file\(shelf.items.count > 1 ? "s" : "")",
                           "\(shelf.items.count) fichier\(shelf.items.count > 1 ? "s" : "")"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                targetMenu
                Button(loc.s("Clear", "Vider")) { shelf.clear() }.controlSize(.small).glassButton()
            }
            ZStack(alignment: .topLeading) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(shelf.items) { item in
                            FileChip(item: item,
                                     canShrink: shrink.canShrink(item),
                                     job: shrink.job(for: item),
                                     onRemove: { shelf.remove(item) },
                                     onHover: { hover(item, $0) },
                                     onShrink: { shrink.shrink([item.url], origin: .shelf(item.id)) },
                                     onActionHover: { inside in if inside { hover(item, false) } })
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                }
                .opacity(previewed == nil ? 1 : 0.28)

                // L'aperçu se pose PAR-DESSUS la rangée, sans capter la souris :
                // le survol du fichier reste actif, donc rien ne clignote. Il ne
                // sort jamais de la fenêtre — une popover ferait fuir le pointeur
                // hors de l'encoche, qui se refermerait toute seule.
                if let item = previewed {
                    FilePreviewCard(item: item)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                }
            }
        }
    }

    // Survol d'un fichier : l'aperçu apparaît après un court délai, disparaît aussitôt.
    private func hover(_ item: ShelfItem, _ inside: Bool) {
        hoverTask?.cancel()
        guard inside else {
            withAnimation(.easeOut(duration: 0.12)) { previewed = nil }
            return
        }
        hoverTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) { previewed = item }
        }
    }
}

struct FileChip: View {
    let item: ShelfItem
    let canShrink: Bool
    let job: ShrinkModel.Job?
    let onRemove: () -> Void
    let onHover: (Bool) -> Void
    let onShrink: () -> Void
    let onActionHover: (Bool) -> Void

    @ObservedObject private var loc = Loc.shared
    @ObservedObject private var shrink = ShrinkModel.shared
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let job {
                    // réduction lancée depuis le bac : pressée dans son anneau, sur place
                    ShrinkRing(url: item.url, phase: job.phase, side: 30, ring: 44)
                } else {
                    ThumbnailView(url: item.url, side: 44)
                }
            }
            .frame(width: 44, height: 44)
            .overlay(alignment: .bottom) {
                if hovering, canShrink, job == nil {
                    Button(action: onShrink) {
                        Text(loc.s("Shrink", "Réduire"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 7).padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.cubby))
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .onHover(perform: onActionHover)
                    .help(loc.s("Shrink under \(size)", "Réduire sous \(size)"))
                    .offset(y: 5)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            Text(item.url.lastPathComponent)
                .font(.caption2).lineLimit(1).truncationMode(.middle)
                .frame(width: 72)
        }
        .padding(8)
        .glassBG(RoundedRectangle(cornerRadius: 10), interactive: true)
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .frame(width: 10, height: 10)
            }
            .glassButton()
            .padding(2)
        }
        .help(item.url.lastPathComponent)
        .onHover { inside in
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { hovering = inside }
            onHover(inside)
        }
        .contextMenu {
            if let job, !job.phase.finished {
                Button(loc.s("Cancel shrinking", "Annuler la réduction")) { shrink.cancel(job.id) }
            } else {
                Button(loc.s("Shrink under \(size)", "Réduire sous \(size)"), action: onShrink)
                    .disabled(!canShrink)
            }
        }
        // glisser le fichier VERS une autre app (Finder, Mail…)
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
    }

    private var size: String { ShrinkFormat.size(shrink.target, fr: loc.lang == "fr") }
}

// Carte d'aperçu affichée au survol : grande vignette, nom complet, type et poids.
struct FilePreviewCard: View {
    let item: ShelfItem

    private var subtitle: String {
        let values = try? item.url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey, .isDirectoryKey])
        let kind = values?.contentType?.localizedDescription ?? item.url.pathExtension.uppercased()
        guard values?.isDirectory != true, let size = values?.fileSize else { return kind }
        let weight = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        return kind.isEmpty ? weight : "\(kind) — \(weight)"
    }

    var body: some View {
        HStack(spacing: 10) {
            ThumbnailView(url: item.url, side: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 260, alignment: .leading)
        .glassBG(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// Vignette d'un fichier : aperçu Quick Look dès qu'il est prêt, icône système en attendant.
struct ThumbnailView: View {
    let url: URL
    let side: CGFloat

    @State private var thumb: NSImage?

    private var fallback: NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    var body: some View {
        Image(nsImage: thumb ?? fallback)
            .resizable().scaledToFit()
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            // un document clair a besoin d'un bord pour exister sur fond noir
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.white.opacity(thumb == nil ? 0 : 0.18), lineWidth: 0.5)
            }
            .task(id: url) {
                if let known = ThumbnailCache.shared.cached(for: url, side: side) {
                    thumb = known          // déjà connue : aucun clignotement
                } else {
                    thumb = await ThumbnailCache.shared.thumbnail(for: url, side: side)
                }
            }
    }
}
