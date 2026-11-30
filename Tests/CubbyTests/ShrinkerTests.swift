import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Cubby

final class ShrinkerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shrink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: fixtures

    /// Image bruitée (incompressible) : un PNG de plusieurs Mo.
    private func noisyImage(width: Int = 2400, height: Int = 1600, alpha: Bool = false) -> CGImage {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            // dégradé + bruit : réaliste pour un JPEG, lourd en PNG
            let x = (i / 4) % width
            bytes[i] = UInt8(truncatingIfNeeded: x / 10 + Int(rng.next() % 60))
            bytes[i + 1] = UInt8(truncatingIfNeeded: (i / 4) / width / 7 + Int(rng.next() % 60))
            bytes[i + 2] = UInt8(rng.next() % 256)
            bytes[i + 3] = alpha ? UInt8(x % 256) : 255
        }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: info.rawValue)!
        return ctx.makeImage()!
    }

    private func writeImage(_ image: CGImage, name: String, type: UTType = .png,
                            properties: [CFString: Any] = [:]) -> URL {
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// PDF de `pages` pages A4 : une photo bruitée pleine page + une ligne de texte.
    private func writePDF(pages: Int = 2, name: String = "scan.pdf", landscape: Bool = false) -> URL {
        let url = dir.appendingPathComponent(name)
        var box = landscape ? CGRect(x: 0, y: 0, width: 842, height: 595) : CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        let img = noisyImage(width: 1600, height: 1600)
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            ctx.draw(img, in: box.insetBy(dx: 40, dy: 120))
            let text = NSAttributedString(string: "Contrat de location", attributes: [.font: NSFont.systemFont(ofSize: 24)])
            let line = CTLineCreateWithAttributedString(text)
            ctx.textPosition = CGPoint(x: 40, y: 40)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    // MARK: ShrinkSearch

    /// taille simulée : croît avec l'échelle² et la qualité
    private func fakeEncode(_ scale: Double, _ q: Double) -> Data {
        Data(count: Int(1_000_000 * scale * scale * (0.2 + q)))
    }

    func testSearchKeepsFullScaleWhenQualityAloneIsEnough() {
        let r = ShrinkSearch.fit(target: 900_000) { s, q in self.fakeEncode(s, q) }
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.data.count, 900_000)
        // à l'échelle 1, la meilleure qualité possible ≈ 0,7 → 900 000
        XCTAssertGreaterThan(r.data.count, 850_000, "doit garder la plus grosse sortie sous la cible")
    }

    func testSearchDropsScaleWhenMinimumQualityIsTooBig() {
        var scales: [Double] = []
        let r = ShrinkSearch.fit(target: 200_000) { s, q in scales.append(s); return self.fakeEncode(s, q) }
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.data.count, 200_000)
        XCTAssertLessThan(scales.last!, 1, "l'échelle a dû descendre")
    }

    func testSearchPrefersSmallerCleanImageOverBlockyFullSize() {
        // à l'échelle 1 seule la qualité 0,3 tiendrait (blocs visibles) : on préfère
        // l'échelle 0,85 en qualité ≥ 0,5
        var calls: [(Double, Double)] = []
        let r = ShrinkSearch.fit(target: 600_000) { s, q in calls.append((s, q)); return self.fakeEncode(s, q) }
        XCTAssertTrue(r.reached)
        XCTAssertFalse(calls.contains { $0.0 == 1 && $0.1 < 0.5 }, "jamais sous 0,5 à pleine échelle")
        XCTAssertEqual(calls.last?.0, 0.85)
        XCTAssertTrue(calls.filter { $0.0 == 0.85 }.allSatisfy { $0.1 >= 0.5 })
    }

    func testSearchFallsBackToLowQualityOnlyAtSmallestScale() {
        // même la plus petite échelle en 0,5 dépasse : dernier recours en 0,3
        var calls: [(Double, Double)] = []
        let target = Int(1_000_000 * 0.12 * 0.12 * 0.6)     // tient en 0,3–0,4 seulement
        let r = ShrinkSearch.fit(target: target) { s, q in calls.append((s, q)); return self.fakeEncode(s, q) }
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.data.count, target)
        XCTAssertTrue(calls.filter { $0.1 < 0.5 }.allSatisfy { $0.0 == 0.12 })
    }

    func testSearchReportsUnreachableTargetWithSmallestOutput() {
        let r = ShrinkSearch.fit(target: 10) { s, q in self.fakeEncode(s, q) }
        XCTAssertFalse(r.reached)
        XCTAssertEqual(r.data.count, Int(1_000_000 * 0.12 * 0.12 * 0.5))
    }

    func testSearchPropagatesEncoderErrors() {
        XCTAssertThrowsError(try ShrinkSearch.fit(target: 100) { _, _ in throw ShrinkError.unreadable }) {
            XCTAssertEqual($0 as? ShrinkError, .unreadable)
        }
    }

    // MARK: ShrinkFormat

    func testSizesFrenchAndEnglish() {
        XCTAssertEqual(ShrinkFormat.size(487_000, fr: true), "487 Ko")
        XCTAssertEqual(ShrinkFormat.size(487_000, fr: false), "487 KB")
        XCTAssertEqual(ShrinkFormat.size(4_100_000, fr: true), "4,1 Mo")
        XCTAssertEqual(ShrinkFormat.size(4_100_000, fr: false), "4.1 MB")
        XCTAssertEqual(ShrinkFormat.size(2_000_000, fr: true), "2 Mo")
        XCTAssertEqual(ShrinkFormat.size(999_400, fr: true), "999 Ko")
        XCTAssertEqual(ShrinkFormat.size(120, fr: true), "1 Ko")
    }

    // MARK: types et noms

    func testKinds() {
        XCTAssertEqual(Shrinker.kind(of: URL(fileURLWithPath: "/a/photo.JPG")), .image)
        XCTAssertEqual(Shrinker.kind(of: URL(fileURLWithPath: "/a/photo.heic")), .image)
        XCTAssertEqual(Shrinker.kind(of: URL(fileURLWithPath: "/a/capture.png")), .image)
        XCTAssertEqual(Shrinker.kind(of: URL(fileURLWithPath: "/a/scan.pdf")), .pdf)
        XCTAssertNil(Shrinker.kind(of: URL(fileURLWithPath: "/a/notes.txt")))
        XCTAssertNil(Shrinker.kind(of: URL(fileURLWithPath: "/a/logo.svg")), "SVG non décodable par ImageIO")
        XCTAssertEqual(Shrinker.kind(of: URL(fileURLWithPath: "/a/anim.gif")), .image)
        XCTAssertNil(Shrinker.kind(of: URL(fileURLWithPath: "/a/dossier")))
        XCTAssertFalse(Shrinker.canShrink(URL(fileURLWithPath: "/a/film.mov")))
    }

    func testOutputNameNeverOverwrites() {
        let src = URL(fileURLWithPath: "/x/scan contrat.pdf")
        let out = URL(fileURLWithPath: "/out")
        XCTAssertEqual(Shrinker.outputURL(for: src, ext: "pdf", in: out, exists: { _ in false }).lastPathComponent,
                       "scan contrat-compresse.pdf")
        var taken: Set<String> = ["scan contrat-compresse.pdf", "scan contrat-compresse 2.pdf"]
        let next = Shrinker.outputURL(for: src, ext: "pdf", in: out, exists: { taken.contains($0.lastPathComponent) })
        XCTAssertEqual(next.lastPathComponent, "scan contrat-compresse 3.pdf")
        taken.removeAll()
        XCTAssertEqual(Shrinker.outputURL(for: URL(fileURLWithPath: "/x/photo.png"), ext: "jpg", in: out,
                                          exists: { _ in false }).lastPathComponent, "photo-compresse.jpg")
    }

    // MARK: images

    func testImageShrinksUnderTargetAsJPEG() throws {
        let src = writeImage(noisyImage(), name: "photo-vacances.png")
        let before = Shrinker.fileSize(src)
        XCTAssertGreaterThan(before, 3_000_000)
        let r = try Shrinker.shrink(src, target: 400_000, into: dir)
        XCTAssertTrue(r.reached)
        XCTAssertFalse(r.alreadySmall)
        XCTAssertEqual(r.before, before)
        XCTAssertLessThanOrEqual(r.after, 400_000)
        XCTAssertEqual(Shrinker.fileSize(r.output), r.after)
        XCTAssertEqual(r.output.lastPathComponent, "photo-vacances-compresse.jpg")
        let s = CGImageSourceCreateWithURL(r.output as CFURL, nil)!
        XCTAssertEqual(CGImageSourceGetType(s) as String?, UTType.jpeg.identifier)
        // l'original n'est jamais touché
        XCTAssertEqual(Shrinker.fileSize(src), before)
    }

    func testImageUsesMostOfTheBudget() throws {
        // la plus grosse sortie sous la cible, pas une compression aveugle
        let src = writeImage(noisyImage(), name: "a.png")
        let r = try Shrinker.shrink(src, target: 800_000, into: dir)
        XCTAssertLessThanOrEqual(r.after, 800_000)
        XCTAssertGreaterThan(r.after, 560_000)
    }

    func testTransparentImageIsFlattenedOnWhite() throws {
        let src = writeImage(noisyImage(width: 1200, height: 800, alpha: true), name: "logo.png")
        let r = try Shrinker.shrink(src, target: 150_000, into: dir)
        XCTAssertLessThanOrEqual(r.after, 150_000)
        let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(r.output as CFURL, nil)!, 0, nil)!
        XCTAssertFalse([.first, .last, .premultipliedFirst, .premultipliedLast].contains(img.alphaInfo))
    }

    func testImageMetadataIsStripped() throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85,
                                                                     kCGImagePropertyGPSLongitude: 2.35]]
        let src = writeImage(noisyImage(), name: "geo.jpg", type: .jpeg,
                             properties: gps.merging([kCGImageDestinationLossyCompressionQuality: 1.0]) { a, _ in a })
        let srcProps = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(src as CFURL, nil)!, 0, nil) as! [CFString: Any]
        XCTAssertNotNil(srcProps[kCGImagePropertyGPSDictionary], "la fixture doit porter du GPS")
        let r = try Shrinker.shrink(src, target: 300_000, into: dir)
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(r.output as CFURL, nil)!, 0, nil) as! [CFString: Any]
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
    }

    func testOrientationIsApplied() throws {
        // paysage 1200×600 marqué « tourné de 90° » → la sortie doit être en portrait
        let src = writeImage(noisyImage(width: 1200, height: 600), name: "rot.jpg", type: .jpeg,
                             properties: [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1.0])
        let r = try Shrinker.shrink(src, target: 200_000, into: dir)
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(r.output as CFURL, nil)!, 0, nil) as! [CFString: Any]
        let w = props[kCGImagePropertyPixelWidth] as! Int, h = props[kCGImagePropertyPixelHeight] as! Int
        XCTAssertGreaterThan(h, w)
    }

    func testUnreachableImageTargetGivesSmallestPossible() throws {
        let src = writeImage(noisyImage(), name: "big.png")
        let r = try Shrinker.shrink(src, target: 500, into: dir)
        XCTAssertFalse(r.reached)
        XCTAssertGreaterThan(r.after, 500)
        XCTAssertLessThan(r.after, r.before)
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.output.path))
    }

    func testFileAlreadyUnderTargetIsLeftAlone() throws {
        let src = writeImage(noisyImage(width: 100, height: 100), name: "petit.png")
        let r = try Shrinker.shrink(src, target: 5_000_000, into: dir)
        XCTAssertTrue(r.alreadySmall)
        XCTAssertTrue(r.reached)
        XCTAssertEqual(r.output, src)
        let produced = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("compresse") }
        XCTAssertTrue(produced.isEmpty, "aucune copie inutile")
    }

    func testUnsupportedAndUnreadableFiles() throws {
        let txt = dir.appendingPathComponent("notes.txt")
        try Data(count: 2_000_000).write(to: txt)
        XCTAssertThrowsError(try Shrinker.shrink(txt, target: 1000, into: dir)) {
            XCTAssertEqual($0 as? ShrinkError, .unsupported)
        }
        let fake = dir.appendingPathComponent("casse.png")
        try Data(repeating: 7, count: 2_000_000).write(to: fake)
        XCTAssertThrowsError(try Shrinker.shrink(fake, target: 1000, into: dir)) {
            XCTAssertEqual($0 as? ShrinkError, .unreadable)
        }
        let badPDF = dir.appendingPathComponent("casse.pdf")
        try Data(repeating: 7, count: 2_000_000).write(to: badPDF)
        XCTAssertThrowsError(try Shrinker.shrink(badPDF, target: 1000, into: dir)) {
            XCTAssertEqual($0 as? ShrinkError, .unreadable)
        }
    }

    func testProgressIsReportedAndEndsAtOne() throws {
        let src = writeImage(noisyImage(width: 1200, height: 800), name: "p.png")
        let seen = Locked<[Double]>([])
        _ = try Shrinker.shrink(src, target: 150_000, into: dir) { p in seen.mutate { $0.append(p) } }
        let values = seen.value
        XCTAssertFalse(values.isEmpty)
        XCTAssertEqual(values.last, 1)
        XCTAssertTrue(values.allSatisfy { (0...1).contains($0) })
    }

    // MARK: PDF

    func testPDFShrinksUnderTargetKeepingPagesAndSizes() throws {
        let src = writePDF(pages: 3)
        let before = Shrinker.fileSize(src)
        let target = before / 5
        let r = try Shrinker.shrink(src, target: target, into: dir)
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.after, target)
        XCTAssertEqual(r.output.pathExtension, "pdf")
        let doc = try XCTUnwrap(PDFDocument(url: r.output))
        XCTAssertEqual(doc.pageCount, 3)
        let size = doc.page(at: 0)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 595, accuracy: 1)
        XCTAssertEqual(size.height, 842, accuracy: 1)
        if r.keptText {
            XCTAssertTrue(doc.string?.contains("Contrat") == true, "voie PDFKit : le texte doit survivre")
        }
    }

    func testPDFWithLosslessImagesKeepsSelectableText() throws {
        // image lisse stockée sans perte : PDFKit la repasse en JPEG, la cible
        // est atteinte sans recomposer les pages → texte toujours sélectionnable
        let url = dir.appendingPathComponent("brochure.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        let w = 2400, h = 2400
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let x = (i / 4) % w, y = (i / 4) / w
            bytes[i] = UInt8(x * 255 / w); bytes[i + 1] = UInt8(y * 255 / h)
            bytes[i + 2] = UInt8((x ^ y) & 0xFF); bytes[i + 3] = 255
        }
        let bctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.beginPDFPage(nil)
        ctx.draw(bctx.makeImage()!, in: box.insetBy(dx: 40, dy: 120))
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Contrat de location", attributes: [.font: NSFont.systemFont(ofSize: 24)]))
        ctx.textPosition = CGPoint(x: 40, y: 40)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        let before = Shrinker.fileSize(url)
        let r = try Shrinker.shrink(url, target: before / 2, into: dir)
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.after, before / 2)
        XCTAssertTrue(r.keptText, "la voie PDFKit aurait dû suffire (\(before) → \(r.after))")
        XCTAssertTrue(PDFDocument(url: r.output)?.string?.contains("Contrat") == true)
    }

    func testPDFRasterFallbackWhenTargetIsTight() throws {
        // poids dans le vectoriel (des dizaines de milliers de formes), pas dans les
        // images : le filtre Quartz n'y peut rien, seule la recomposition y arrive.
        // (pas un seul tracé géant de segments croisés : pathologique à rastériser)
        let url = dir.appendingPathComponent("plan.pdf")
        var box = CGRect(x: 0, y: 0, width: 842, height: 595)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2 {
            ctx.beginPDFPage(nil)
            for _ in 0..<40_000 {
                ctx.setFillColor(gray: Double(rng.next() % 100) / 100, alpha: 1)
                ctx.fill(CGRect(x: Double(rng.next() % 840), y: Double(rng.next() % 593), width: 2, height: 2))
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let before = Shrinker.fileSize(url)
        XCTAssertGreaterThan(before, 400_000)
        let r = try Shrinker.shrink(url, target: 150_000, into: dir)
        XCTAssertTrue(r.reached)
        XCTAssertLessThanOrEqual(r.after, 150_000)
        XCTAssertFalse(r.keptText)
        let doc = try XCTUnwrap(PDFDocument(url: r.output))
        XCTAssertEqual(doc.pageCount, 2)
        let size = doc.page(at: 1)!.bounds(for: .mediaBox).size
        XCTAssertEqual(size.width, 842, accuracy: 1, "orientation paysage conservée")
        XCTAssertEqual(size.height, 595, accuracy: 1)
    }

    func testRotatedPDFPageKeepsDisplayedOrientation() throws {
        let src = writePDF(pages: 1)
        let doc = PDFDocument(url: src)!
        doc.page(at: 0)!.rotation = 90
        let rotated = dir.appendingPathComponent("tourne.pdf")
        XCTAssertTrue(doc.write(to: rotated))
        let r = try Shrinker.shrink(rotated, target: 40_000, into: dir)
        let page = try XCTUnwrap(PDFDocument(url: r.output)?.page(at: 0))
        let shown = Shrinker.displaySize(page)
        XCTAssertGreaterThan(shown.width, shown.height, "la page tournée s'affiche en paysage")
    }

    func testNoGainIsAnErrorAndWritesNothing() throws {
        // PDF minuscule et vide : aucune voie ne fait plus léger que l'original
        let url = dir.appendingPathComponent("vide.pdf")
        var box = CGRect(x: 0, y: 0, width: 20, height: 20)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        XCTAssertThrowsError(try Shrinker.shrink(url, target: 50, into: dir)) {
            XCTAssertEqual($0 as? ShrinkError, .noGain)
        }
        let produced = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("compresse") }
        XCTAssertTrue(produced.isEmpty)
    }

    func testRasterBaseCapsMemoryForLongPDFs() {
        let a4 = CGSize(width: 595, height: 842)
        XCTAssertEqual(Shrinker.rasterBase([a4, a4]), 1.5, "petit PDF : pleine résolution")
        let long = Array(repeating: a4, count: 300)
        let base = Shrinker.rasterBase(long)
        XCTAssertLessThan(base, 1.5)
        let pixels = Double(300) * Double(a4.width * a4.height) * base * base
        XCTAssertLessThanOrEqual(pixels, 60_000_001)
        XCTAssertEqual(Shrinker.rasterBase([]), 1.5)
    }

    func testCancellationStopsTheWork() async throws {
        let src = writeImage(noisyImage(), name: "annule.png")
        let dir = self.dir!
        let task = Task.detached { try Shrinker.shrink(src, target: 1000, into: dir) }
        task.cancel()
        do { _ = try await task.value; XCTFail("aurait dû être annulé") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testJPEGPackingRoundTrip() throws {
        let imgs = [noisyImage(width: 40, height: 30), noisyImage(width: 20, height: 50)]
        let packed = try Shrinker.packJPEGs(imgs, quality: 0.5)
        let parts = Shrinker.unpackJPEGs(packed)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.count } + 8, packed.count)
        for (p, img) in zip(parts, imgs) {
            let decoded = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(p as CFData, nil)!, 0, nil)!
            XCTAssertEqual(decoded.width, img.width)
        }
    }
}

/// Petit conteneur thread-safe pour collecter des valeurs depuis un callback @Sendable.
final class Locked<T>: @unchecked Sendable {
    private var v: T
    private let lock = NSLock()
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}
