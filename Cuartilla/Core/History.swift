import Foundation

/// Deshacer/rehacer por instantáneas. `PKDrawing` y los elementos son tipos por valor con
/// copia diferida, así que guardar el antes y el después de cada acción es barato.
struct History<State: Equatable> {
    struct Entry { var page: UUID; var before: State; var after: State }

    private(set) var undoStack: [Entry] = []
    private(set) var redoStack: [Entry] = []
    var limit = 200

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(page: UUID, before: State, after: State) {
        undoStack.append(Entry(page: page, before: before, after: after))
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    mutating func undo() -> (page: UUID, state: State)? {
        guard let e = undoStack.popLast() else { return nil }
        redoStack.append(e)
        return (e.page, e.before)
    }

    mutating func redo() -> (page: UUID, state: State)? {
        guard let e = redoStack.popLast() else { return nil }
        undoStack.append(e)
        return (e.page, e.after)
    }

    /// Al eliminar una página, sus entradas dejan de tener sentido.
    mutating func forget(page: UUID) {
        undoStack.removeAll { $0.page == page }
        redoStack.removeAll { $0.page == page }
    }
}
