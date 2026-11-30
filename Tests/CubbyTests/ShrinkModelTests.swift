import AppKit
import XCTest
@testable import Cubby

@MainActor
final class ShrinkModelTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!
    private var shelf: FileShelf!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shrinkmodel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "cubby.tests.\(UUID().uuidString)")!
        shelf = FileShelf()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func makeModel() -> ShrinkModel {
        let m = ShrinkModel(shelf: shelf, defaults: defaults, outputDir: dir)
        m.hold = .zero
        m.failHold = .zero
        return m
    }

    /// PNG bruité de plusieurs Mo.
    private func bigImage(_ name: String) -> URL {
        let w = 900, h = 700        // ~2,5 Mo en PNG
        var bytes = (0..<(w * h * 4)).map { _ in UInt8.random(in: 0...255) }
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return url
    }

    private func waitUntilIdle(_ m: ShrinkModel, timeout: TimeInterval = 30) async {
        let end = Date().addingTimeInterval(timeout)
        while !m.jobs.isEmpty, Date() < end { try? await Task.sleep(for: .milliseconds(30)) }
        XCTAssertTrue(m.jobs.isEmpty, "file de travaux non vidée")
    }

    // MARK: taille cible

    func testDefaultTargetIs500KB() {
        XCTAssertEqual(makeModel().target, 500_000)
    }

    func testTargetIsRemembered() {
        makeModel().target = 2_000_000
        XCTAssertEqual(makeModel().target, 2_000_000)
    }

    func testPresetsAreSortedAndContainDefault() {
        XCTAssertEqual(ShrinkModel.presets, ShrinkModel.presets.sorted())
        XCTAssertTrue(ShrinkModel.presets.contains(500_000))
    }

    func testCanShrinkOnlyHeavyImagesAndPDFs() throws {
        let m = makeModel()
        let big = ShelfItem(url: bigImage("lourd.png"))
        XCTAssertGreaterThan(big.size, 1_000_000, "taille relevée à l'ajout")
        XCTAssertTrue(m.canShrink(big))
        m.target = 50_000_000
        XCTAssertFalse(m.canShrink(big), "déjà sous la cible : rien à réduire")
        let txt = dir.appendingPathComponent("notes.txt")
        try Data(count: 3_000_000).write(to: txt)
        m.target = 1000
        XCTAssertFalse(m.canShrink(ShelfItem(url: txt)))
        let svg = dir.appendingPathComponent("logo.svg")
        try Data(count: 3_000_000).write(to: svg)
        XCTAssertFalse(m.canShrink(ShelfItem(url: svg)), "SVG : une « image » qu'ImageIO ne décode pas")
    }

    // MARK: file de travaux

    func testDropJobLandsResultInShelf() async {
        let m = makeModel()
        let src = bigImage("photo.png")
        m.shrink([src], origin: .drop)
        XCTAssertEqual(m.presented?.source, src)
        await waitUntilIdle(m)
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent), ["photo-compresse.jpg"])
        XCTAssertLessThanOrEqual(Shrinker.fileSize(shelf.items[0].url), 500_000)
    }

    func testShelfJobInsertsResultRightAfterOriginal() async {
        let m = makeModel()
        let a = bigImage("a.png"), b = bigImage("b.png")
        shelf.add([a, b])
        let itemA = shelf.items[0]
        m.shrink([a], origin: .shelf(itemA.id))
        XCTAssertNotNil(m.job(for: itemA))
        XCTAssertNil(m.presented, "un travail du bac ne s'affiche pas sur la carte")
        await waitUntilIdle(m)
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent), ["a.png", "a-compresse.jpg", "b.png"])
        XCTAssertNil(m.job(for: itemA))
    }

    func testJobsRunOneAtATimeInOrder() async {
        let m = makeModel()
        let files = [bigImage("1.png"), bigImage("2.png"), bigImage("3.png")]
        m.shrink(files, origin: .drop)
        XCTAssertEqual(m.dropQueueCount, 3)
        XCTAssertEqual(m.jobs.filter { if case .working = $0.phase { true } else { false } }.count, 1)
        await waitUntilIdle(m, timeout: 60)
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent),
                       ["1-compresse.jpg", "2-compresse.jpg", "3-compresse.jpg"])
    }

    func testSameFileIsNotQueuedTwice() {
        let m = makeModel()
        let src = bigImage("x.png")
        m.shrink([src], origin: .drop)
        m.shrink([src], origin: .drop)
        XCTAssertEqual(m.jobs.count, 1)
    }

    func testUnsupportedFileFailsWithMessageAndAddsNothing() async throws {
        let m = makeModel()
        m.failHold = .seconds(5)          // le temps d'observer l'échec
        let txt = dir.appendingPathComponent("notes.txt")
        try Data(count: 1_000_000).write(to: txt)
        m.shrink([txt], origin: .drop)
        let end = Date().addingTimeInterval(5)
        var message: String?
        while Date() < end, message == nil {
            if case .failed(let msg) = m.jobs.first?.phase { message = msg }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(message, ShrinkModel.message(for: ShrinkError.unsupported))
        XCTAssertTrue(shelf.items.isEmpty, "un échec n'ajoute rien au bac")
    }

    func testAlreadySmallFileGoesToShelfAsIs() async {
        let m = makeModel()
        m.target = 50_000_000
        let src = bigImage("leger.png")
        m.shrink([src], origin: .drop)
        await waitUntilIdle(m)
        XCTAssertEqual(shelf.items.map(\.url), [src])
    }

    func testMixedDropShowsOneMessageAndShrinksTheRest() async throws {
        let m = makeModel()
        m.failHold = .seconds(5)
        var files: [URL] = []
        for n in ["a.txt", "b.zip", "c.txt"] {
            let u = dir.appendingPathComponent(n); try Data(count: 10).write(to: u); files.append(u)
        }
        let img = bigImage("photo.png")
        m.shrink(files + [img], origin: .drop)
        let failures = m.jobs.filter { if case .failed = $0.phase { true } else { false } }
        XCTAssertEqual(failures.count, 1, "un seul message pour les fichiers non gérés")
        if case .failed(let msg) = failures[0].phase { XCTAssertTrue(msg.contains("3")) }
        XCTAssertEqual(m.jobs.filter { $0.source == img }.count, 1)
        // l'image est réduite et rejoint le bac pendant que le message reste affiché
        let end = Date().addingTimeInterval(20)
        while shelf.items.isEmpty, Date() < end { try await Task.sleep(for: .milliseconds(30)) }
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent), ["photo-compresse.jpg"])
    }

    func testCancelRunningJobRemovesItAndAddsNothing() async throws {
        let m = makeModel()
        let src = bigImage("long.png")
        m.shrink([src], origin: .drop)
        let id = try XCTUnwrap(m.jobs.first?.id)
        m.cancel(id)
        await waitUntilIdle(m)
        XCTAssertTrue(shelf.items.isEmpty)
        let produced = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("compresse") }
        XCTAssertTrue(produced.isEmpty, "rien d'écrit après annulation")
    }

    func testCancelQueuedJobKeepsTheOthers() async throws {
        let m = makeModel()
        let a = bigImage("a.png"), b = bigImage("b.png")
        m.shrink([a, b], origin: .drop)
        let queued = try XCTUnwrap(m.jobs.first { $0.source == b })
        XCTAssertEqual(queued.phase, .queued)
        m.cancel(queued.id)
        XCTAssertNil(m.jobs.first { $0.source == b })
        await waitUntilIdle(m)
        XCTAssertEqual(shelf.items.map(\.url.lastPathComponent), ["a-compresse.jpg"])
    }

    func testErrorMessagesAreLocalized() {
        XCTAssertNotEqual(ShrinkModel.message(for: ShrinkError.noGain),
                          ShrinkModel.message(for: ShrinkError.writeFailed))
        XCTAssertFalse(ShrinkModel.message(for: ShrinkError.unsupported).isEmpty)
        XCTAssertNotEqual(ShrinkModel.message(for: ShrinkError.unsupported),
                          ShrinkModel.message(for: ShrinkError.unreadable))
    }

    // MARK: FileShelf.insert

    func testShelfInsertAfterAndFallbacks() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")
        shelf.add([a, b])
        shelf.insert(c, after: shelf.items[0].id)
        XCTAssertEqual(shelf.items.map(\.url), [a, c, b])
        shelf.insert(c, after: shelf.items[0].id)
        XCTAssertEqual(shelf.items.count, 3, "pas de doublon")
        let d = URL(fileURLWithPath: "/d")
        shelf.insert(d, after: UUID())
        XCTAssertEqual(shelf.items.last?.url, d, "élément disparu : ajout en fin")
    }
}
