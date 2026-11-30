// Réduire : compresse une image ou un PDF jusqu'à une taille cible, sans rien
// envoyer nulle part. Portage natif du prototype web « Shrinky ».
import AppKit
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

enum ShrinkError: Error, Equatable {
    case unsupported        // ni image ni PDF
    case unreadable         // fichier illisible / corrompu
    case writeFailed
    case noGain             // le minimum possible n'est pas plus léger que l'original
}

struct ShrinkResult: Equatable, Sendable {
    let source: URL
    let output: URL         // = source quand le fichier était déjà sous la cible
    let before: Int
    let after: Int
    let reached: Bool       // false : le minimum possible dépasse encore la cible
    let alreadySmall: Bool
    let keptText: Bool      // PDF réduit sans passer ses pages en images
}

// MARK: - Recherche (échelle, qualité)

enum ShrinkSearch {
    static let scales: [Double] = [1, 0.85, 0.7, 0.55, 0.42, 0.3, 0.2, 0.12]
    /// Qualité plancher pour choisir l'échelle : sous 0,5 le JPEG fait des blocs,
    /// mieux vaut une image un peu plus petite et propre.
    static let selectQuality = 0.5, minQuality = 0.3, maxQuality = 0.95, steps = 7

    /// La plus grosse sortie ≤ `target` : on descend l'échelle tant que la qualité
    /// 0,5 dépasse, puis dichotomie sur la qualité à cette échelle. Dernier recours :
    /// la plus petite échelle jusqu'à la qualité 0,3. Sans solution : la plus petite
    /// sortie obtenue, `reached == false`.
    static func fit(target: Int, encode: (_ scale: Double, _ quality: Double) throws -> Data)
        rethrows -> (data: Data, reached: Bool)
    {
        var smallest: Data?
        for scale in scales {
            let d = try encode(scale, selectQuality)
            if smallest == nil || d.count < smallest!.count { smallest = d }
            if d.count <= target {
                return (try refine(target, scale, lo: selectQuality, hi: maxQuality, best: d, encode), true)
            }
        }
        let last = scales[scales.count - 1]
        let d = try encode(last, minQuality)
        if d.count < smallest!.count { smallest = d }
        if d.count <= target {
            return (try refine(target, last, lo: minQuality, hi: selectQuality, best: d, encode), true)
        }
        return (smallest!, false)
    }

    private static func refine(_ target: Int, _ scale: Double, lo: Double, hi: Double, best: Data,
                               _ encode: (Double, Double) throws -> Data) rethrows -> Data {
        var lo = lo, hi = hi, best = best
        for _ in 0..<steps {
            let mid = (lo + hi) / 2
            let d = try encode(scale, mid)
            if d.count <= target { best = d; lo = mid } else { hi = mid }
        }
        return best
    }
}

// MARK: - Tailles affichées (décimales, comme le Finder)

enum ShrinkFormat {
    /// « 487 Ko », « 4,1 Mo » (fr) / « 487 KB », « 4.1 MB » (en).
    static func size(_ bytes: Int, fr: Bool) -> String {
        if bytes >= 1_000_000 {
            let mb = (Double(bytes) / 100_000).rounded() / 10
            let n = mb == mb.rounded() ? String(Int(mb)) : String(format: "%.1f", mb)
            return fr ? n.replacingOccurrences(of: ".", with: ",") + " Mo" : n + " MB"
        }
        let kb = max(1, Int((Double(bytes) / 1000).rounded()))
        return fr ? "\(kb) Ko" : "\(kb) KB"
    }
}

// MARK: - Moteur

enum Shrinker {
    enum Kind { case image, pdf }

    /// Formats qu'ImageIO sait décoder (exclut SVG & co, « images » mais illisibles ici).
    static let decodable: Set<String> = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

    static func kind(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image), decodable.contains(type.identifier) { return .image }
        return nil
    }

    /// Côté le plus long visé à l'échelle 1 : au-delà, aucun formulaire n'en veut
    /// et la mémoire explose (100 Mpx décodés ≈ 400 Mo par copie).
    static let maxPixels = 8000

    static func canShrink(_ url: URL) -> Bool { kind(of: url) != nil }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }

    /// `<dossier>/<nom>-compresse.<ext>`, suffixé « 2 », « 3 »… plutôt que d'écraser.
    static func outputURL(for source: URL, ext: String, in dir: URL,
                          exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let base = source.deletingPathExtension().lastPathComponent + "-compresse"
        var url = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while exists(url) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }

    /// Réduit `source` sous `target` octets et écrit le résultat dans `dir`.
    /// Bloquant : à appeler hors du fil principal.
    static func shrink(_ source: URL, target: Int, into dir: URL,
                       progress: @Sendable (Double) -> Void = { _ in }) throws -> ShrinkResult {
        guard let kind = kind(of: source) else { throw ShrinkError.unsupported }
        let before = fileSize(source)
        if before > 0, before <= target {
            return ShrinkResult(source: source, output: source, before: before, after: before,
                                reached: true, alreadySmall: true, keptText: false)
        }
        let (data, reached, keptText, ext): (Data, Bool, Bool, String)
        switch kind {
        case .image:
            let r = try shrinkImage(source, target: target, progress: progress)
            (data, reached, keptText, ext) = (r.data, r.reached, false, "jpg")
        case .pdf:
            let r = try shrinkPDF(source, target: target, progress: progress)
            (data, reached, keptText, ext) = (r.data, r.reached, r.keptText, "pdf")
        }
        // rien de mieux que l'original : on ne produit pas un fichier plus lourd
        if !reached, before > 0, data.count >= before { throw ShrinkError.noGain }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = outputURL(for: source, ext: ext, in: dir)
        do { try data.write(to: out, options: .withoutOverwriting) } catch { throw ShrinkError.writeFailed }
        progress(1)
        return ShrinkResult(source: source, output: out, before: before, after: data.count,
                            reached: reached, alreadySmall: false, keptText: keptText)
    }

    // MARK: Image → JPEG

    static func shrinkImage(_ url: URL, target: Int,
                            progress: (Double) -> Void = { _ in }) throws -> (data: Data, reached: Bool) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ShrinkError.unreadable }
        let longest = Double(min(max(w, h), maxPixels))
        var cache: (scale: Double, image: CGImage)?
        var attempts = 0
        let r = try ShrinkSearch.fit(target: target) { scale, q in
            try Task.checkCancellation()
            if cache?.scale != scale {
                cache = nil                       // une seule image décodée à la fois
                // miniature à l'échelle, orientation EXIF appliquée ; alpha aplati sur blanc
                let image: CGImage = try autoreleasepool {
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest * scale)),
                    ]
                    guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
                          let flat = flattened(thumb)
                    else { throw ShrinkError.unreadable }
                    return flat
                }
                cache = (scale, image)
            }
            attempts += 1
            progress(min(0.95, Double(attempts) / 15))
            return try autoreleasepool { try jpeg(cache!.image, quality: q) }
        }
        return r
    }

    /// Copie opaque sur fond blanc (le JPEG n'a pas d'alpha).
    static func flattened(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// JPEG sans métadonnées (GPS, appareil…) : rien n'est recopié de l'original.
    static func jpeg(_ image: CGImage, quality: Double) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ShrinkError.writeFailed }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ShrinkError.writeFailed }
        return data as Data
    }

    // MARK: PDF

    static func shrinkPDF(_ url: URL, target: Int,
                          progress: (Double) -> Void = { _ in }) throws
        -> (data: Data, reached: Bool, keptText: Bool)
    {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { throw ShrinkError.unreadable }

        // 1) filtre Quartz (celui d'Aperçu → « Réduire la taille du fichier ») réglé
        //    par la recherche : seules les images sont recompressées, le texte reste
        //    du texte. Les options d'écriture de PDFKit, elles, ne réduisent rien.
        var lightAttempts = 0
        let light = try ShrinkSearch.fit(target: target) { scale, q in
            try Task.checkCancellation()
            lightAttempts += 1
            progress(min(0.5, Double(lightAttempts) / 30))
            guard let d = doc.dataRepresentation(options: [
                PDFDocumentWriteOption(rawValue: "QuartzFilter"): reduceFilter(scale: scale, quality: q),
            ]) else { throw ShrinkError.unreadable }
            return d
        }
        if light.reached { return (light.data, true, true) }

        // 2) sinon, pages recomposées en images (le texte n'est plus sélectionnable)
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        let base = rasterBase(pages.map(displaySize))
        var budget = Double(target) * 0.97, out = Data(), reached = false
        var rasterAttempts = 0
        for _ in 0..<4 {
            var rendered: (scale: Double, images: [CGImage])?
            let r = try ShrinkSearch.fit(target: Int(budget)) { scale, q in
                try Task.checkCancellation()
                if rendered?.scale != scale {
                    rendered = nil                // libère le jeu précédent avant d'en rendre un autre
                    let images = try pages.map { p in try autoreleasepool { try render(p, scale: base * scale) } }
                    rendered = (scale, images)
                }
                rasterAttempts += 1
                progress(min(0.95, 0.5 + Double(rasterAttempts) / 60))
                // taille = somme des JPEG ; on garde les morceaux dans un seul Data
                return try packJPEGs(rendered!.images, quality: q)
            }
            out = try buildPDF(pages: pages, jpegs: unpackJPEGs(r.data))
            if out.count <= target { reached = r.reached; break }
            budget *= Double(target) / Double(out.count) * 0.97
        }
        // le minimum possible : la plus petite des deux voies (le texte en prime)
        if light.data.count <= out.count { return (light.data, false, true) }
        return (out, reached && out.count <= target, false)
    }

    /// Filtre « Réduire la taille du fichier » paramétré : à l'échelle 1, mêmes
    /// réglages que celui du système (144 dpi, 2400 px max).
    static func reduceFilter(scale: Double, quality: Double) -> QuartzFilter {
        QuartzFilter(properties: [
            "FilterType": 1, "Name": "Cubby", "Domains": ["Applications": true],
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": quality,
                "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": [
                    "ImageResolution": max(12, Int(144 * scale)),
                    "ImageScaleInterpolate": true,
                    "ImageSizeMax": max(64, Int(2400 * scale)),
                    "ImageSizeMin": 0,
                ],
            ]]],
        ])
    }

    /// Résolution de rendu à l'échelle 1 : 1,5 px/pt, abaissée pour que toutes les
    /// pages tiennent ensemble dans ~60 Mpx (≈ 240 Mo) — un PDF de 300 pages ne
    /// doit pas avaler la mémoire.
    static func rasterBase(_ sizes: [CGSize], pixelBudget: Double = 60_000_000) -> Double {
        let area = sizes.reduce(0) { $0 + Double($1.width * $1.height) }
        guard area > 0 else { return 1.5 }
        return min(1.5, (pixelBudget / area).squareRoot())
    }

    /// Taille de page affichée (rotation comprise), en points.
    static func displaySize(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    static func render(_ page: PDFPage, scale: Double) throws -> CGImage {
        let size = displaySize(page)
        let w = max(1, Int(size.width * scale)), h = max(1, Int(size.height * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ShrinkError.unreadable }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
        page.transform(ctx, for: .cropBox)
        page.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ShrinkError.unreadable }
        return img
    }

    // Plusieurs JPEG dans un seul Data (longueur sur 4 octets + octets) : la
    // recherche ne raisonne que sur une taille totale.
    static func packJPEGs(_ images: [CGImage], quality: Double) throws -> Data {
        var out = Data()
        for img in images {
            let j = try jpeg(img, quality: quality)
            var n = UInt32(j.count).bigEndian
            out.append(Data(bytes: &n, count: 4))
            out.append(j)
        }
        return out
    }

    static func unpackJPEGs(_ data: Data) -> [Data] {
        var parts: [Data] = [], i = data.startIndex
        while i + 4 <= data.endIndex {
            let n = data[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
            parts.append(Data(data[(i + 4)..<(i + 4 + n)]))
            i += 4 + n
        }
        return parts
    }

    /// Un PDF d'une image JPEG par page, à la taille de page d'origine. Quartz
    /// embarque le JPEG tel quel (DCTDecode) : aucune recompression.
    static func buildPDF(pages: [PDFPage], jpegs: [Data]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw ShrinkError.writeFailed }
        for (page, j) in zip(pages, jpegs) {
            var box = CGRect(origin: .zero, size: displaySize(page))
            guard let provider = CGDataProvider(data: j as CFData),
                  let img = CGImage(jpegDataProviderSource: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent)
            else { throw ShrinkError.writeFailed }
            ctx.beginPage(mediaBox: &box)
            ctx.draw(img, in: box)
            ctx.endPage()
        }
        ctx.closePDF()
        return data as Data
    }
}
