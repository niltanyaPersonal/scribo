import EventKit
import SwiftUI

/// Lee los calendarios del iPad. Uno de clase por enlace (.ics) se suscribe en iPadOS y aparece aquí como los demás.
@MainActor
final class CalendarModel: ObservableObject {
    static let shared = CalendarModel()

    struct Item: Identifiable, Equatable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        var allDay: Bool
        var place: String?
        var color: RGBA
        var important: Bool
    }
    struct Source: Identifiable { var id: String; var name: String; var color: RGBA }

    @Published private(set) var items: [Item] = []
    @Published private(set) var sources: [Source] = []
    @Published private(set) var allowed = false
    @Published private(set) var asked = false
    @Published var hidden: Set<String> { didSet { UserDefaults.standard.set(Array(hidden), forKey: "calendar.hidden"); load() } }
    private let store = EKEventStore()

    private init() {
        hidden = Set(UserDefaults.standard.stringArray(forKey: "calendar.hidden") ?? [])
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in Task { @MainActor in self?.load() } }
        refreshPermission()
    }

    private func refreshPermission() {
        let s = EKEventStore.authorizationStatus(for: .event)
        allowed = s == .fullAccess
        asked = s != .notDetermined
    }

    func connect() async {
        _ = try? await store.requestFullAccessToEvents()
        refreshPermission()
        load()
    }

    func load() {
        refreshPermission()
        guard allowed else { items = []; sources = []; return }
        let all = store.calendars(for: .event)
        sources = all.map { Source(id: $0.calendarIdentifier, name: $0.title, color: RGBA(UIColor(cgColor: $0.cgColor))) }.sorted { $0.name < $1.name }
        let shown = all.filter { !hidden.contains($0.calendarIdentifier) }
        guard !shown.isEmpty else { items = []; return }
        let c = Calendar.current, from = c.date(byAdding: .month, value: -1, to: c.startOfDay(for: Date()))!, to = c.date(byAdding: .month, value: 8, to: from)!
        items = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: shown)).map { e in
            Item(id: "\(e.calendarItemIdentifier)-\(e.startDate.timeIntervalSince1970)", title: e.title ?? "Sin título", start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                 place: e.location.flatMap { $0.isEmpty ? nil : $0 }, color: RGBA(UIColor(cgColor: e.calendar.cgColor)), important: Agenda.isImportant(e.title ?? ""))
        }.sorted { $0.start < $1.start }
    }

    /// iPadOS pide confirmación y se encarga de mantener al día la suscripción.
    static func subscription(_ text: String) -> URL? {
        guard var c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let s = c.scheme?.lowercased(), ["http", "https", "webcal"].contains(s), c.host?.isEmpty == false else { return nil }
        c.scheme = "webcal"
        return c.url
    }
}
