// Adapté de NotchDrop (github.com/Lakr233/NotchDrop, licence MIT).
import AppKit
import Combine

final class EventMonitor {
    private var globalMonitor: AnyObject?
    private var localMonitor: AnyObject?
    private let mask: NSEvent.EventTypeMask
    private let handler: (NSEvent?) -> Void

    init(mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent?) -> Void) {
        self.mask = mask
        self.handler = handler
    }

    deinit { stop() }

    func start() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) as AnyObject?
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handler(event)
            return event
        } as AnyObject?
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
    }
}

// Flux d'événements globaux partagés (souris).
@MainActor
final class EventMonitors {
    static let shared = EventMonitors()

    private var mouseMoveEvent: EventMonitor!
    private var mouseDownEvent: EventMonitor!
    private var mouseDragEvent: EventMonitor!
    private var dragChangeCount = NSPasteboard(name: .drag).changeCount

    let mouseLocation = CurrentValueSubject<NSPoint, Never>(.zero)
    let mouseDown = PassthroughSubject<Void, Never>()
    let mouseDraggingFile = PassthroughSubject<Void, Never>()

    private init() {
        mouseMoveEvent = EventMonitor(mask: .mouseMoved) { [weak self] _ in
            self?.mouseLocation.send(NSEvent.mouseLocation)
        }
        mouseMoveEvent.start()

        mouseDownEvent = EventMonitor(mask: .leftMouseDown) { [weak self] _ in
            self?.dragChangeCount = NSPasteboard(name: .drag).changeCount
            self?.mouseDown.send()
        }
        mouseDownEvent.start()

        // un glisser n'est un glisser de fichier que si une session de drag a
        // rempli le presse-papiers de drag depuis le clic — sinon c'est une
        // fenêtre déplacée, une sélection de texte…
        mouseDragEvent = EventMonitor(mask: .leftMouseDragged) { [weak self] _ in
            guard let self else { return }
            let board = NSPasteboard(name: .drag)
            guard Self.isFileDrag(changeCount: board.changeCount, atMouseDown: dragChangeCount,
                                  types: board.types) else { return }
            mouseDraggingFile.send()
        }
        mouseDragEvent.start()
    }

    /// Vrai glisser de fichier : une session de drag a réécrit le presse-papiers
    /// de drag depuis le clic, et il porte au moins une URL de fichier.
    nonisolated static func isFileDrag(changeCount: Int, atMouseDown: Int,
                                       types: [NSPasteboard.PasteboardType]?) -> Bool {
        changeCount != atMouseDown && types?.contains(.fileURL) == true
    }
}
