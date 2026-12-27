import Foundation

// MARK: - Tablas de datos

/// Columnas separadas por tabulador, punto y coma o barra. La primera fila da nombre y unidad: «Tiempo (s)».
struct TableContent: Codable, Equatable {
    var title = ""
    var text = ""
    var plot = true
    var fit = true
    var color = RGBA(hex: 0x1F4FA8)

    var rows: [[String]] {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let sep: Character = lines.contains { $0.contains("\t") } ? "\t" : lines.contains { $0.contains(";") } ? ";" : "|"
        let cells = lines.map { l -> [String] in
            var c = l.split(separator: sep, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if sep == "|" { if c.first == "" { c.removeFirst() }; if c.last == "" { c.removeLast() } }
            return c
        }.filter { r in !r.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } } || r.isEmpty }
        let n = min(8, cells.map(\.count).max() ?? 0)
        return cells.prefix(60).map { r in (0..<n).map { $0 < r.count ? r[$0] : "" } }
    }

    static func number(_ s: String) -> Double? {
        var t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "−", with: "-")
        if t.contains(",") { t = t.contains(".") ? t.replacingOccurrences(of: ".", with: "") : t; t = t.replacingOccurrences(of: ",", with: ".") }
        return Double(t).flatMap { $0.isFinite ? $0 : nil }
    }

    struct Series: Equatable { var name: String; var points: [CGPoint] }
    /// La primera columna es el eje horizontal; cada una de las demás, una serie.
    var series: [Series] {
        let r = rows
        guard r.count > 1, r[0].count > 1 else { return [] }
        return (1..<r[0].count).compactMap { c in
            let p = r.dropFirst().compactMap { row -> CGPoint? in
                guard let x = Self.number(row[0]), let y = Self.number(row[c]) else { return nil }
                return CGPoint(x: x, y: y)
            }
            return p.count > 1 ? Series(name: r[0][c], points: p) : nil
        }
    }

    struct Line: Equatable { var slope: Double; var intercept: Double; var r2: Double }
    /// Recta por mínimos cuadrados. `nil` si no está definida.
    static func regression(_ p: [CGPoint]) -> Line? {
        guard p.count > 1 else { return nil }
        let n = Double(p.count), mx = p.reduce(0) { $0 + Double($1.x) } / n, my = p.reduce(0) { $0 + Double($1.y) } / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for q in p { let dx = Double(q.x) - mx, dy = Double(q.y) - my; sxx += dx * dx; sxy += dx * dy; syy += dy * dy }
        guard sxx > 0 else { return nil }
        let a = sxy / sxx
        return Line(slope: a, intercept: my - a * mx, r2: syy > 0 ? sxy * sxy / (sxx * syy) : 1)
    }

    /// «Distancia (m)» → «m».
    static func unit(_ header: String) -> String? {
        guard let a = header.lastIndex(of: "("), let b = header.lastIndex(of: ")"), a < b else { return nil }
        let u = header[header.index(after: a)..<b].trimmingCharacters(in: .whitespaces)
        return u.isEmpty ? nil : u
    }
}

// MARK: - Unidades

struct UnitKind: Identifiable {
    struct Unit: Hashable { var symbol: String; var factor: Double; var offset = 0.0 }
    var name: String
    var units: [Unit]
    var id: String { name }

    /// valor SI = valor · factor + desplazamiento
    static func convert(_ v: Double, _ a: Unit, _ b: Unit) -> Double { (v * a.factor + a.offset - b.offset) / b.factor }

    private static func make(_ name: String, _ u: [(String, Double)]) -> UnitKind { UnitKind(name: name, units: u.map { Unit(symbol: $0.0, factor: $0.1) }) }
    static let all: [UnitKind] = [
        make("Longitud", [("m", 1), ("km", 1e3), ("cm", 1e-2), ("mm", 1e-3), ("µm", 1e-6), ("nm", 1e-9), ("Å", 1e-10), ("in", 0.0254), ("ft", 0.3048), ("mi", 1609.344), ("año luz", 9.4607304725808e15)]),
        make("Masa", [("kg", 1), ("g", 1e-3), ("mg", 1e-6), ("t", 1e3), ("lb", 0.45359237), ("oz", 0.028349523125), ("u", 1.66053906892e-27)]),
        make("Tiempo", [("s", 1), ("ms", 1e-3), ("µs", 1e-6), ("min", 60), ("h", 3600), ("día", 86400), ("año", 31_557_600)]),
        UnitKind(name: "Temperatura", units: [Unit(symbol: "°C", factor: 1, offset: 273.15), Unit(symbol: "K", factor: 1), Unit(symbol: "°F", factor: 5.0 / 9, offset: 459.67 * 5 / 9)]),
        make("Superficie", [("m²", 1), ("cm²", 1e-4), ("mm²", 1e-6), ("km²", 1e6), ("ha", 1e4)]),
        make("Volumen", [("m³", 1), ("L", 1e-3), ("mL", 1e-6), ("cm³", 1e-6)]),
        make("Velocidad", [("m/s", 1), ("km/h", 1 / 3.6), ("mi/h", 0.44704), ("nudo", 1852.0 / 3600)]),
        make("Fuerza", [("N", 1), ("kN", 1e3), ("dyn", 1e-5), ("kgf", 9.80665)]),
        make("Presión", [("Pa", 1), ("kPa", 1e3), ("bar", 1e5), ("atm", 101325), ("mmHg", 133.322387415), ("psi", 6894.757293168)]),
        make("Energía", [("J", 1), ("kJ", 1e3), ("cal", 4.184), ("kcal", 4184), ("kWh", 3.6e6), ("eV", 1.602176634e-19)]),
        make("Potencia", [("W", 1), ("kW", 1e3), ("MW", 1e6), ("CV", 735.49875)]),
        make("Ángulo", [("rad", 1), ("°", Double.pi / 180), ("vuelta", 2 * Double.pi)]),
        make("Datos", [("B", 1), ("bit", 0.125), ("kB", 1e3), ("MB", 1e6), ("GB", 1e9), ("KiB", 1024), ("MiB", 1_048_576), ("GiB", 1_073_741_824)]),
    ]
}

// MARK: - Química

struct Element: Identifiable, Equatable {
    var number: Int
    var symbol: String
    var name: String
    /// Peso atómico; en los elementos sin isótopos estables, número másico del más estable.
    var mass: Double
    var stable: Bool
    var row: Int
    var column: Int
    var id: Int { number }

    static let all: [Element] = {
        let data = """
        H Hidrógeno 1.008;He Helio 4.0026;Li Litio 6.94;Be Berilio 9.0122;B Boro 10.81;C Carbono 12.011;N Nitrógeno 14.007;O Oxígeno 15.999;F Flúor 18.998;Ne Neón 20.180;\
        Na Sodio 22.990;Mg Magnesio 24.305;Al Aluminio 26.982;Si Silicio 28.085;P Fósforo 30.974;S Azufre 32.06;Cl Cloro 35.45;Ar Argón 39.95;K Potasio 39.098;Ca Calcio 40.078;\
        Sc Escandio 44.956;Ti Titanio 47.867;V Vanadio 50.942;Cr Cromo 51.996;Mn Manganeso 54.938;Fe Hierro 55.845;Co Cobalto 58.933;Ni Níquel 58.693;Cu Cobre 63.546;Zn Zinc 65.38;\
        Ga Galio 69.723;Ge Germanio 72.630;As Arsénico 74.922;Se Selenio 78.971;Br Bromo 79.904;Kr Kriptón 83.798;Rb Rubidio 85.468;Sr Estroncio 87.62;Y Itrio 88.906;Zr Circonio 91.224;\
        Nb Niobio 92.906;Mo Molibdeno 95.95;Tc Tecnecio *97;Ru Rutenio 101.07;Rh Rodio 102.91;Pd Paladio 106.42;Ag Plata 107.87;Cd Cadmio 112.41;In Indio 114.82;Sn Estaño 118.71;\
        Sb Antimonio 121.76;Te Telurio 127.60;I Yodo 126.90;Xe Xenón 131.29;Cs Cesio 132.91;Ba Bario 137.33;La Lantano 138.91;Ce Cerio 140.12;Pr Praseodimio 140.91;Nd Neodimio 144.24;\
        Pm Prometio *145;Sm Samario 150.36;Eu Europio 151.96;Gd Gadolinio 157.25;Tb Terbio 158.93;Dy Disprosio 162.50;Ho Holmio 164.93;Er Erbio 167.26;Tm Tulio 168.93;Yb Iterbio 173.05;\
        Lu Lutecio 174.97;Hf Hafnio 178.49;Ta Tántalo 180.95;W Wolframio 183.84;Re Renio 186.21;Os Osmio 190.23;Ir Iridio 192.22;Pt Platino 195.08;Au Oro 196.97;Hg Mercurio 200.59;\
        Tl Talio 204.38;Pb Plomo 207.2;Bi Bismuto 208.98;Po Polonio *209;At Astato *210;Rn Radón *222;Fr Francio *223;Ra Radio *226;Ac Actinio *227;Th Torio 232.04;\
        Pa Protactinio 231.04;U Uranio 238.03;Np Neptunio *237;Pu Plutonio *244;Am Americio *243;Cm Curio *247;Bk Berkelio *247;Cf Californio *251;Es Einstenio *252;Fm Fermio *257;\
        Md Mendelevio *258;No Nobelio *259;Lr Lawrencio *262;Rf Rutherfordio *267;Db Dubnio *268;Sg Seaborgio *269;Bh Bohrio *270;Hs Hasio *269;Mt Meitnerio *278;Ds Darmstatio *281;\
        Rg Roentgenio *282;Cn Copernicio *285;Nh Nihonio *286;Fl Flerovio *289;Mc Moscovio *290;Lv Livermorio *293;Ts Teneso *294;Og Oganesón *294
        """
        return data.split(separator: ";").enumerated().map { i, s in
            let p = s.split(separator: " "), n = i + 1, m = p[2]
            let (r, c) = position(n)
            return Element(number: n, symbol: String(p[0]), name: String(p[1]), mass: Double(m.drop { $0 == "*" }) ?? 0, stable: !m.hasPrefix("*"), row: r, column: c)
        }
    }()

    /// Fila y columna en la tabla larga; lantánidos y actínidos van en las filas 9 y 10.
    private static func position(_ n: Int) -> (Int, Int) {
        switch n {
        case 1: return (1, 1)
        case 2: return (1, 18)
        case 3...4: return (2, n - 2)
        case 5...10: return (2, n + 8)
        case 11...12: return (3, n - 10)
        case 13...18: return (3, n)
        case 19...36: return (4, n - 18)
        case 37...54: return (5, n - 36)
        case 55...56: return (6, n - 54)
        case 57...71: return (9, n - 54)
        case 72...86: return (6, n - 68)
        case 87...88: return (7, n - 86)
        case 89...103: return (10, n - 86)
        default: return (7, n - 100)
        }
    }

    enum Family: String { case alkali = "Alcalino", alkaline = "Alcalinotérreo", transition = "Metal de transición", post = "Otros metales", metalloid = "Metaloide", nonmetal = "No metal", halogen = "Halógeno", noble = "Gas noble", lanthanide = "Lantánido", actinide = "Actínido" }
    var family: Family {
        switch number {
        case 1, 6, 7, 8, 15, 16, 34: return .nonmetal
        case 57...71: return .lanthanide
        case 89...103: return .actinide
        case 5, 14, 32, 33, 51, 52: return .metalloid
        case 9, 17, 35, 53, 85, 117: return .halogen
        default:
            switch column {
            case 1: return .alkali
            case 2: return .alkaline
            case 18: return .noble
            case 3...12: return .transition
            default: return .post
            }
        }
    }

    // MARK: Masa molar

    /// «Ca(OH)2», «CuSO4·5H2O». `nil` si la fórmula no se entiende.
    static func molarMass(_ formula: String) -> Double? {
        let subs: [Character: Character] = ["₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9", "[": "(", "]": ")"]
        let table = Dictionary(uniqueKeysWithValues: all.map { ($0.symbol, $0.mass) })
        let text = formula.filter { !$0.isWhitespace }.map { subs[$0] ?? $0 }
        guard !text.isEmpty, text.count < 200 else { return nil }
        var total = 0.0
        for part in text.split(whereSeparator: { "·.*•".contains($0) }, omittingEmpty: false) {
            var c = Array(part), k = 1.0
            let lead = c.prefix { $0.isASCII && $0.isNumber }
            if !lead.isEmpty { k = Double(String(lead)) ?? 0; c.removeFirst(lead.count) }
            guard !c.isEmpty, k > 0 else { return nil }
            var stack = [0.0], i = 0
            func count() -> Double? {
                var d = ""
                while i < c.count, c[i].isASCII, c[i].isNumber { d.append(c[i]); i += 1 }
                return d.isEmpty ? 1 : Double(d).flatMap { $0 > 0 ? $0 : nil }
            }
            while i < c.count {
                if c[i] == "(" { stack.append(0); i += 1 } else if c[i] == ")" {
                    i += 1
                    guard stack.count > 1, let n = count() else { return nil }
                    let v = stack.removeLast()
                    guard v > 0 else { return nil }
                    stack[stack.count - 1] += v * n
                } else {
                    guard c[i].isASCII, c[i].isUppercase else { return nil }
                    var s = String(c[i])
                    i += 1
                    if i < c.count, c[i].isASCII, c[i].isLowercase { s.append(c[i]); i += 1 }
                    guard let m = table[s], let n = count() else { return nil }
                    stack[stack.count - 1] += m * n
                }
            }
            guard stack.count == 1 else { return nil }
            total += stack[0] * k
        }
        return total
    }
}

private extension Array where Element == Character {
    func split(whereSeparator f: (Character) -> Bool, omittingEmpty: Bool) -> [ArraySlice<Character>] { split(maxSplits: .max, omittingEmptySubsequences: omittingEmpty, whereSeparator: f) }
}
