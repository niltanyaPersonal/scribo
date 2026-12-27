import Foundation
import UserNotifications

/// Avisos locales: caducidad de la firma, tarjetas pendientes y exámenes. Nada sale del iPad.
@MainActor
final class Reminders: ObservableObject {
    static let shared = Reminders()
    @Published var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "avisos") } }
    @Published var hour: Int { didSet { UserDefaults.standard.set(hour, forKey: "avisos.hora"); Task { await refresh() } } }
    @Published private(set) var denied = false

    private init() {
        enabled = UserDefaults.standard.bool(forKey: "avisos")
        hour = UserDefaults.standard.object(forKey: "avisos.hora") as? Int ?? 18
    }

    /// Fecha en la que iPadOS dejará de abrir la app. `nil` en el simulador o si no lleva perfil.
    static let expiration: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(expiration(in:))

    /// El perfil es un sobre firmado con un plist en claro dentro.
    nonisolated static func expiration(in profile: Data) -> Date? {
        guard let a = profile.range(of: Data("<?xml".utf8)), let b = profile.range(of: Data("</plist>".utf8), in: a.lowerBound..<profile.endIndex) else { return nil }
        let plist = try? PropertyListSerialization.propertyList(from: profile.subdata(in: a.lowerBound..<b.upperBound), format: nil) as? [String: Any]
        return plist?["ExpirationDate"] as? Date
    }

    func setEnabled(_ on: Bool) async {
        if on {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            denied = !ok
            enabled = ok
        } else { enabled = false }
        await refresh()
    }

    struct Notice: Equatable { var id: String; var title: String; var body: String; var date: Date }

    /// Qué avisar y cuándo. Solo devuelve fechas futuras.
    nonisolated static func plan(expiration: Date?, dues: [Date], exams: [(title: String, date: Date)], hour: Int, now: Date = Date(), calendar: Calendar = .current) -> [Notice] {
        func at(_ day: Date) -> Date? { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) }
        var out: [Notice] = []
        if let e = expiration {
            for (id, days, text) in [("firma-2", 2, "Dentro de 2 días Scribo dejará de abrirse. Conecta el iPad al PC y reinstálala con Sideloadly, sin borrarla."),
                                     ("firma-1", 1, "Mañana Scribo dejará de abrirse. Reinstálala hoy con Sideloadly, sin borrarla: tus cuadernos se conservan.")] {
                if let day = calendar.date(byAdding: .day, value: -days, to: e), let d = at(day), d < e { out.append(Notice(id: id, title: "Renueva Scribo", body: text, date: d)) }
            }
        }
        for i in 0..<7 {
            guard let day = calendar.date(byAdding: .day, value: i, to: now), let d = at(day), d > now else { continue }
            let n = dues.filter { $0 <= d }.count
            if n > 0 { out.append(Notice(id: "repaso-\(i)", title: "Hora de repasar", body: n == 1 ? "Tienes 1 tarjeta pendiente." : "Tienes \(n) tarjetas pendientes.", date: d)) }
        }
        for (i, x) in exams.enumerated() {
            for days in [7, 1] {
                if let day = calendar.date(byAdding: .day, value: -days, to: x.date), let d = at(day) {
                    out.append(Notice(id: "examen-\(i)-\(days)", title: x.title, body: days == 1 ? "El examen es mañana." : "Queda una semana para el examen.", date: d))
                }
            }
        }
        return Array(out.filter { $0.date > now }.sorted { $0.date < $1.date }.prefix(50))
    }

    /// Se rehace entero: así nunca quedan avisos de tarjetas ya repasadas ni de una firma antigua.
    func refresh() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        guard enabled else { return }
        let study = StudyModel.shared
        let notices = Self.plan(expiration: Self.expiration, dues: study.liveCards.map(\.due), exams: study.data.exams.compactMap { e in e.date.map { (e.title, $0) } }, hour: hour)
        for n in notices {
            let c = UNMutableNotificationContent()
            c.title = n.title
            c.body = n.body
            c.sound = .default
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: n.date)
            try? await center.add(UNNotificationRequest(identifier: n.id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
    }
}
