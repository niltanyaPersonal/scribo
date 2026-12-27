import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var prefs: PreferencesStore
    @ObservedObject private var sync = SyncService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var share: URL?
    @State private var picking = false
    @State private var pick = Pick.backup
    @State private var pending: URL?
    private enum Pick { case backup, folder }

    var body: some View {
        NavigationStack {
            Form {
                Section("Escritura") {
                    Toggle("Dibujar también con el dedo", isOn: $prefs.value.fingerDraws)
                    Toggle("Soy zurdo/a", isOn: $prefs.value.leftHanded)
                    Toggle("Reconocer formas al mantener el lápiz", isOn: $prefs.value.holdForShape)
                    Toggle("Deshacer con toque de dos dedos, rehacer con tres", isOn: $prefs.value.tapToUndo)
                }
                Section {
                    Picker("Doble toque", selection: $prefs.value.doubleTap) { ForEach(PencilAction.allCases) { Text($0.name).tag($0) } }
                    Picker("Apretar", selection: $prefs.value.squeeze) { ForEach(PencilAction.allCases) { Text($0.name).tag($0) } }
                } header: { Text("Apple Pencil") } footer: { Text("Doble toque: Pencil de 2.ª generación y Pro. Apretar: solo Pencil Pro.") }
                Section("Barra de herramientas") {
                    Picker("Posición", selection: $prefs.value.toolbar) { ForEach(ToolbarEdge.allCases) { Text($0.name).tag($0) } }
                    DisclosureGroup("Herramientas visibles") {
                        ForEach(EditorTool.all, id: \.self) { t in
                            Toggle(isOn: Binding(get: { !prefs.value.hiddenTools.contains(t.id) },
                                                 set: { if $0 { prefs.value.hiddenTools.remove(t.id) } else { prefs.value.hiddenTools.insert(t.id) } })) {
                                Label(t.name, systemImage: t.symbol)
                            }
                        }
                    }
                }
                Section("Aspecto") {
                    Picker("Tema", selection: $prefs.value.appearance) {
                        Text("Automático").tag(Appearance.system)
                        Text("Claro").tag(Appearance.light)
                        Text("Oscuro").tag(Appearance.dark)
                    }
                    .pickerStyle(.segmented)
                }
                recognition
                AssistantSettings()
                PCBackupSettings { pending = $0 }
                backup
                ReminderSettings()
                cloud
            }
            .navigationTitle("Ajustes").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } } }
            .sheet(item: $share) { ShareSheet(items: [$0]) }
            .fileImporter(isPresented: $picking, allowedContentTypes: pick == .folder ? [.folder] : [.zip]) { r in
                guard case .success(let url) = r else { return }
                if pick == .folder { sync.choose(url) } else { pending = url }
            }
            .confirmationDialog("¿Restaurar esta copia?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { url in
                Button("Sustituir la biblioteca actual", role: .destructive) {
                    Task { await library.restoreBackup(url) }
                    dismiss()
                }
            } message: { _ in Text("La copia se comprueba antes de aplicarla. Tu biblioteca actual queda apartada en el iPad hasta la próxima restauración.") }
        }
    }

    private var recognition: some View {
        let s = RecognitionService.support
        return Section {
            Toggle("Reconocer escritura para poder buscarla", isOn: $prefs.value.recognize)
            ForEach([("es", "Español"), ("ca", "Catalán"), ("en", "Inglés")], id: \.0) { code, name in
                Toggle(isOn: Binding(get: { prefs.value.languages.contains(code) }, set: { on in
                    if on { if !prefs.value.languages.contains(code) { prefs.value.languages.append(code) } } else { prefs.value.languages.removeAll { $0 == code } }
                })) {
                    VStack(alignment: .leading) {
                        Text(name)
                        Text(s.ink.contains(code) ? "Disponible en este iPad" : "Sin modelo propio en este iPad: se lee con los demás idiomas y sin autocorrección")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("Reconocimiento") } footer: {
            Text("Todo se procesa en el iPad. " + (s.usesStrokes ? "Motor: reconocimiento de trazos de iPadOS." : "Motor: Vision. Con iPadOS 27 o posterior se usa el reconocimiento de trazos, más preciso."))
        }
    }

    private var backup: some View {
        Section {
            Button("Crear copia de seguridad", systemImage: "externaldrive.badge.plus") {
                library.flushAll()
                let store = library.store
                let name = "Scribo \(Date().formatted(.iso8601.year().month().day())).zip"
                Task {
                    if let u = await library.perform("Creando copia…", { () throws -> URL in
                        let u = try URL.temporary(named: name)
                        try Backup(store: store).exportLibrary(to: u)
                        return u
                    }) { share = u }
                }
            }
            Button("Restaurar una copia", systemImage: "arrow.counterclockwise") { pick = .backup; picking = true }
        } header: { Text("Copias de seguridad") } footer: { Text("Un ZIP con todos los cuadernos, sus originales y la papelera. Guárdalo fuera del iPad: si borras la app, sus datos se borran con ella.") }
    }

    private var cloud: some View {
        Section {
            if sync.enabled {
                LabeledContent("Carpeta", value: sync.folderName ?? "No disponible")
                if let s = sync.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                Button("Sincronizar ahora") { Task { await sync.sync() } }.disabled(sync.running)
                Button("Desactivar", role: .destructive) { sync.disable() }
            } else {
                Button("Elegir carpeta de iCloud Drive", systemImage: "icloud") { pick = .folder; picking = true }
            }
        } header: { Text("Sincronización (opcional)") } footer: {
            Text("Guarda cada cuaderno en la carpeta que elijas al abrir y cerrar la app. Si dos dispositivos cambian el mismo cuaderno, se conservan ambas versiones.")
        }
    }
}

private struct ReminderSettings: View {
    @ObservedObject private var reminders = Reminders.shared

    var body: some View {
        Section {
            Toggle("Avisarme", isOn: Binding(get: { reminders.enabled }, set: { on in Task { await reminders.setEnabled(on) } }))
            if reminders.enabled { Picker("Hora", selection: $reminders.hour) { ForEach(7..<24, id: \.self) { Text("\($0):00").tag($0) } } }
            if reminders.denied { Text("Activa las notificaciones en Ajustes del iPad → Notificaciones → Scribo.").font(.footnote).foregroundStyle(.secondary) }
            if let e = Reminders.expiration { LabeledContent("Scribo caduca", value: e.formatted(date: .abbreviated, time: .shortened)) }
        } header: { Text("Avisos") } footer: {
            Text("Repasos pendientes, exámenes y la caducidad de la app. Con una cuenta de Apple gratuita hay que reinstalar Scribo desde el PC cada 7 días; tus cuadernos se conservan si no la borras.")
        }
    }
}

private struct AssistantSettings: View {
    @ObservedObject private var ai = Assistant.shared
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        Section {
            TextField("Dirección del PC", text: $ai.address).plainTyping()
            TextField("Código", text: $ai.code).plainTyping()
            Button(checking ? "Comprobando…" : "Comprobar conexión") {
                checking = true
                Task {
                    do { status = "Conectado. Modelo: " + (try await ai.check()) } catch { status = error.localizedDescription }
                    checking = false
                }
            }
            .disabled(checking || !ai.isConfigured)
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("IA en tu PC (opcional)") } footer: {
            Text("Lo que envíes al asistente va solo a tu ordenador por Tailscale; no pasa por ningún servicio de IA de internet. La dirección y el código aparecen en el PC al abrir la IA de Scribo.")
        }
    }
}
