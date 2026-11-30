import SwiftUI

// File de réductions, une à la fois, hors du fil principal. Le résultat
// atterrit dans le bac : prêt à être reglissé dans un mail ou un formulaire.
@MainActor
final class ShrinkModel: ObservableObject {
    static let shared = ShrinkModel()

    enum Origin: Equatable {
        case drop               // déposé sur la carte « Réduire »
        case shelf(UUID)        // bouton « Réduire » d'un fichier déjà dans le bac
    }

    enum Phase: Equatable {
        case queued
        case working(Double)
        case done(ShrinkResult)
        case failed(String)

        var finished: Bool {
            switch self { case .done, .failed: true; default: false }
        }
    }

    struct Job: Identifiable, Equatable {
        let id = UUID()
        let source: URL
        let origin: Origin
        var phase: Phase = .queued
    }

    // décimal, comme le Finder : « 500 Ko » = 500 000 octets — donc aussi sous
    // une limite de formulaire exprimée en Kio
    static let presets = [200_000, 500_000, 1_000_000, 2_000_000, 5_000_000]
    static let targetKey = "cubby.shrink.target"

    @Published var target: Int {
        didSet { defaults.set(target, forKey: Self.targetKey) }
    }
    @Published private(set) var jobs: [Job] = []

    let shelf: FileShelf
    private let defaults: UserDefaults
    var outputDir: URL
    /// Temps pendant lequel un résultat reste affiché avant de rejoindre le bac.
    var hold: Duration = .milliseconds(1300)
    var failHold: Duration = .milliseconds(2600)
    private var running = false
    private var current: (id: UUID, task: Task<Result<ShrinkResult, Error>, Never>)?

    init(shelf: FileShelf = .shared, defaults: UserDefaults = .standard,
         outputDir: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) {
        self.shelf = shelf
        self.defaults = defaults
        self.outputDir = outputDir
        let saved = defaults.integer(forKey: Self.targetKey)
        target = saved > 0 ? saved : 500_000
    }

    /// Fichier du bac réductible : image ou PDF lisible, plus lourd que la cible
    /// (taille relevée une fois à l'ajout, pas à chaque rendu).
    func canShrink(_ item: ShelfItem) -> Bool {
        Shrinker.canShrink(item.url) && item.size > target
    }

    /// Réduction en cours (ou à peine finie) pour ce fichier du bac.
    func job(for item: ShelfItem) -> Job? { jobs.first { $0.origin == .shelf(item.id) } }

    /// Réduction déposée sur la carte, à présenter : la première pas encore retirée.
    var presented: Job? { jobs.first { $0.origin == .drop } }
    var dropQueueCount: Int { jobs.filter { $0.origin == .drop }.count }

    func shrink(_ urls: [URL], origin: Origin) {
        let fresh = urls.filter { u in !jobs.contains { $0.source == u && !$0.phase.finished } }
        let supported = fresh.filter(Shrinker.canShrink)
        let ignored = fresh.count - supported.count
        for url in supported { jobs.append(Job(source: url, origin: origin)) }
        // fichiers non gérés : un seul message, pas un par fichier
        if ignored > 0, let first = fresh.first(where: { !Shrinker.canShrink($0) }) {
            let msg = Self.message(for: ShrinkError.unsupported)
            let job = Job(source: first, origin: origin,
                          phase: .failed(ignored > 1 ? Loc.shared.s("\(msg) (\(ignored) skipped)",
                                                                    "\(msg) (\(ignored) ignorés)") : msg))
            jobs.append(job)
            Task { await settle(job.id) }
        }
        runNext()
    }

    /// Annule une réduction : en attente, elle disparaît ; en cours, elle s'arrête.
    func cancel(_ id: UUID) {
        if current?.id == id { current?.task.cancel(); return }
        jobs.removeAll { $0.id == id && !$0.phase.finished }
    }

    private func runNext() {
        guard !running, let i = jobs.firstIndex(where: { $0.phase == .queued }) else { return }
        running = true
        let job = jobs[i]
        update(job.id) { $0.phase = .working(0) }
        let target = target, dir = outputDir
        let task = Task.detached(priority: .userInitiated) { () -> Result<ShrinkResult, Error> in
            Result {
                try Shrinker.shrink(job.source, target: target, into: dir) { p in
                    Task { @MainActor [weak self] in
                        self?.update(job.id) { if case .working = $0.phase { $0.phase = .working(p) } }
                    }
                }
            }
        }
        current = (job.id, task)
        Task {
            let outcome = await task.value
            current = nil
            running = false
            switch outcome {
            case .success(let r):
                update(job.id) { $0.phase = .done(r) }
            case .failure(let e) where e is CancellationError:
                withAnimation(.easeOut(duration: 0.2)) { jobs.removeAll { $0.id == job.id } }
                runNext()
                return
            case .failure(let e):
                update(job.id) { $0.phase = .failed(Self.message(for: e)) }
            }
            runNext()
            await settle(job.id)
        }
    }

    /// Après la tenue d'affichage : le résultat rejoint le bac, le travail disparaît.
    private func settle(_ id: UUID) async {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if case .done(let r) = job.phase, case .shelf(let after) = job.origin {
            // bouton du bac : le résultat se pose tout de suite à côté de l'original
            withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) {
                shelf.insert(r.output, after: after)
            }
        }
        let wait = if case .failed = job.phase { failHold } else { hold }
        try? await Task.sleep(for: wait)
        withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) {
            if case .done(let r) = job.phase, job.origin == .drop { shelf.add([r.output]) }
            jobs.removeAll { $0.id == id }
        }
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    static func message(for error: Error) -> String {
        let l = Loc.shared
        switch error as? ShrinkError {
        case .unsupported: return l.s("Images and PDFs only", "Images et PDF seulement")
        case .unreadable: return l.s("Can't read this file", "Fichier illisible")
        case .noGain: return l.s("Can't make it any smaller", "Impossible de réduire davantage")
        default: return l.s("Couldn't save the file", "Enregistrement impossible")
        }
    }
}
