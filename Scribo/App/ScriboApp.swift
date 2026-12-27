import SwiftUI

@main
struct ScriboApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var library = LibraryModel.shared
    @StateObject private var prefs = PreferencesStore.shared

    var body: some Scene {
        WindowGroup(id: "library") {
            RootView()
                .environmentObject(library)
                .environmentObject(prefs)
                .preferredColorScheme(prefs.colorScheme)
                .task { await IndexService.shared.resume(library) }
                .task {
                    // Mientras se usa la app se reintenta la copia del día: el PC puede encenderse más tarde.
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 20_000_000_000)
                        if UIApplication.shared.applicationState == .active { await PCBackup.shared.runIfDue() }
                        try? await Task.sleep(nanoseconds: 600_000_000_000)
                    }
                }
        }
        .onChange(of: phase) { _, new in
            switch new {
            case .active:
                StudyModel.shared.resumeExams()
                Task { await SyncService.shared.sync(); await PCBackup.shared.runIfDue(); await Reminders.shared.refresh() }
            case .inactive, .background: Lifecycle.save()
            @unknown default: break
            }
        }

        // Cada ventana de esta escena muestra un cuaderno: dos a la vez en Split View o Stage Manager.
        WindowGroup(id: "document", for: UUID.self) { $id in
            NavigationStack {
                if let id { EditorLoader(id: id, close: nil) } else { Text("Cuaderno no disponible") }
            }
            .modifier(LibraryFeedback())
            .environmentObject(library)
            .environmentObject(prefs)
            .preferredColorScheme(prefs.colorScheme)
        }
    }
}

@MainActor
enum Lifecycle {
    /// Al salir de la app se guarda antes de que iOS pueda suspenderla.
    static func save() {
        let app = UIApplication.shared
        var token = UIBackgroundTaskIdentifier.invalid
        token = app.beginBackgroundTask {
            app.endBackgroundTask(token)
            token = .invalid
        }
        LibraryModel.shared.flushAll()
        Task {
            await Reminders.shared.refresh()
            if app.applicationState == .background { await SyncService.shared.sync() }
            if token != .invalid { app.endBackgroundTask(token); token = .invalid }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var library: LibraryModel
    @State private var current: UUID?

    var body: some View {
        Group {
            if let current {
                NavigationStack { EditorLoader(id: current) { self.current = nil } }.id(current)
            } else {
                LibraryView { current = $0 }
            }
        }
        .onOpenURL { url in Task { await library.handleIncoming(url) } }
        .onChange(of: library.openRequest) { _, id in
            guard let id else { return }
            library.openRequest = nil
            current = id
        }
        .modifier(LibraryFeedback())
    }
}

/// Avisos y progreso de la biblioteca, en cualquier ventana.
struct LibraryFeedback: ViewModifier {
    @EnvironmentObject private var library: LibraryModel

    func body(content: Content) -> some View {
        content
        .alert("Scribo", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("Entendido", role: .cancel) {}
        } message: { Text(library.message ?? "") }
        .overlay {
            if let busy = library.busy {
                ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }
}
