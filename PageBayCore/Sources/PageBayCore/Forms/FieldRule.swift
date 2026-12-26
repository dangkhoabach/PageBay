import Foundation

/// What a form does with a field by itself: work it out from others, and show
/// what is in it in a certain way. A file says both as calls of a few
/// functions every program knows. Only those are read, and nothing is run.
struct FieldRule: Codable, Equatable, Sendable {
    /// Fields are named by their `id`.
    var calculation: Calculation?
    var format: Format?

    init() {}

    enum Operation: String, Codable, Sendable { case sum = "SUM", product = "PRD", average = "AVG", least = "MIN", most = "MAX" }

    indirect enum Calculation: Codable, Equatable, Sendable {
        case number(Double)
        case field(String)
        case all(Operation, [String])
        case add(Calculation, Calculation)
        case subtract(Calculation, Calculation)
        case multiply(Calculation, Calculation)
        case divide(Calculation, Calculation)

        var fields: Set<String> {
            switch self {
            case .number: []
            case .field(let id): [id]
            case .all(_, let ids): Set(ids)
            case .add(let a, let b), .subtract(let a, let b), .multiply(let a, let b), .divide(let a, let b): a.fields.union(b.fields)
            }
        }

        /// nil when it asks to divide by nothing.
        func result(_ number: (String) -> Double) -> Double? {
            func both(_ a: Calculation, _ b: Calculation, _ work: (Double, Double) -> Double) -> Double? {
                guard let a = a.result(number), let b = b.result(number) else { return nil }
                let result = work(a, b)
                return result.isFinite ? result : nil
            }
            switch self {
            case .number(let value): return value
            case .field(let id): return number(id)
            case .all(let operation, let ids):
                let values = ids.map(number)
                switch operation {
                case .sum: return values.reduce(0, +)
                case .product: return values.reduce(1, *)
                case .average: return values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
                case .least: return values.min() ?? 0
                case .most: return values.max() ?? 0
                }
            case .add(let a, let b): return both(a, b, +)
            case .subtract(let a, let b): return both(a, b, -)
            case .multiply(let a, let b): return both(a, b, *)
            case .divide(let a, let b): return both(a, b, /)
            }
        }
    }

    enum Format: Codable, Equatable, Sendable {
        /// `style` as Acrobat counts them: 1,234.56 · 1234.56 · 1.234,56 ·
        /// 1234,56 · 1'234.56
        case number(decimals: Int, style: Int, negative: Int, currency: String, isBefore: Bool)
        case percent(decimals: Int, style: Int)
        case date(String)
        /// Post code, long post code, telephone, social security number.
        case special(Int)
    }

    // MARK: - Reading

    /// `fields` finds those with a name, or below it.
    init?(calculation: String?, format: String?, fields: @escaping (String) -> [String]) {
        if let calculation { self.calculation = Self.calculation(calculation, fields) }
        if let format { self.format = Self.format(format) }
        if self.calculation == nil, self.format == nil { return nil }
    }

    private static func calculation(_ script: String, _ fields: @escaping (String) -> [String]) -> Calculation? {
        if let call = Call(script) {
            guard call.name == "AFSimple_Calculate", call.arguments.count == 2, case .text(let name) = call.arguments[0], let operation = Operation(rawValue: name) else { return nil }
            let names: [String]
            switch call.arguments[1] {
            case .list(let list): names = list
            case .text(let list): names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            default: return nil
            }
            let found = names.map(fields)
            return names.isEmpty || found.contains(where: \.isEmpty) ? nil : .all(operation, found.flatMap { $0 })
        }
        // "/** BVCALC a * (b + 1) EVCALC **/ event.value = …", the same twice,
        // once for people; or the second part alone.
        let words: String
        if let parts = script.wholeMatch(of: /\s*\/\*+\s*BVCALC\s(.*?)\sEVCALC\s*\*+\/\s*event\.value\s*=[^;{}]*;?\s*/.dotMatchesNewlines()) { words = String(parts.1) } else {
            guard let parts = script.wholeMatch(of: /\s*event\.value\s*=([^;{}]*);?\s*/) else { return nil }
            words = String(parts.1).replacing(/AFMakeNumber\(\s*(?:this\.)?getField\("([^"\\]+)"\)\.value\s*\)/) { $0.1.reduce(into: "") { $0 += "\\\($1)" } }
        }
        var formula = Formula(signs: Array(words), fields: fields)
        return formula.whole()
    }

    private static func format(_ script: String) -> Format? {
        guard let call = Call(script) else { return nil }
        let numbers = call.arguments.map { if case .number(let value) = $0 { Int(value) } else { -1 } }
        switch call.name {
        case "AFNumber_Format":
            guard numbers.count == 6, (0...10).contains(numbers[0]), (0...4).contains(numbers[1]), (0...3).contains(numbers[2]), case .text(let currency) = call.arguments[4], case .truth(let isBefore) = call.arguments[5] else { return nil }
            return .number(decimals: numbers[0], style: numbers[1], negative: numbers[2], currency: currency, isBefore: isBefore)
        case "AFPercent_Format":
            guard numbers.count > 1, (0...10).contains(numbers[0]), (0...4).contains(numbers[1]) else { return nil }
            return .percent(decimals: numbers[0], style: numbers[1])
        case "AFDate_FormatEx":
            guard call.arguments.count == 1, case .text(let pattern) = call.arguments[0] else { return nil }
            return .date(pattern)
        case "AFDate_Format":
            let known = ["m/d", "m/d/yy", "mm/dd/yy", "mm/yy", "d-mmm", "d-mmm-yy", "dd-mmm-yy", "yy-mm-dd", "mmm-yy", "mmmm-yy", "mmm d, yyyy", "mmmm d, yyyy", "m/d/yy h:MM tt", "m/d/yy HH:MM"]
            return numbers.count == 1 && known.indices.contains(numbers[0]) ? .date(known[numbers[0]]) : nil
        case "AFSpecial_Format": return numbers.count == 1 && (0...3).contains(numbers[0]) ? .special(numbers[0]) : nil
        default: return nil
        }
    }

    // MARK: - Numbers

    /// What people type and what files hold, as a number. The point of
    /// "1.234" may part thousands: the field's own way of writing tells.
    func number(_ text: String) -> Double? {
        let style: Int? = switch format {
        case .number(_, let style, _, _, _), .percent(_, let style): style
        default: nil
        }
        let isNegative = text.contains("-") || text.contains("(")
        var plain = text.filter { $0.isASCII && $0.isNumber || ".,".contains($0) }
        if style == 2 || style == 3, plain.contains(",") || plain.wholeMatch(of: /[1-9]\d{0,2}(\.\d{3})+/) != nil {
            plain = plain.replacing(".", with: "").replacing(",", with: ".")
        } else if plain.wholeMatch(of: /[1-9]\d{0,2}(,\d{3})+(\.\d*)?/) != nil { plain = plain.replacing(",", with: "") }
        else if plain.wholeMatch(of: /[1-9]\d{0,2}(\.\d{3}){2,}(,\d*)?|[1-9]\d{0,2}(\.\d{3})+,\d*/) != nil { plain = plain.replacing(".", with: "").replacing(",", with: ".") }
        else { plain = plain.replacing(",", with: ".") }
        return Double(plain).map { isNegative ? -$0 : $0 }
    }

    /// As it goes into the file, whatever it is shown as.
    static func plain(_ number: Double) -> String {
        let whole = (number * 1e6).rounded() / 1e6
        guard whole.isFinite, abs(whole) < 1e15 else { return "" }
        if whole == whole.rounded() { return String(Int(whole)) }
        var text = String(format: "%.6f", whole)
        while text.hasSuffix("0") { text.removeLast() }
        // Three figures after the point would read as thousands.
        return text.wholeMatch(of: /.*\.\d{3}/) == nil ? text : text + "0"
    }

    private static func written(_ number: Double, decimals: Int, style: Int) -> String {
        var exact = Decimal(string: String(format: "%.10f", abs(number)), locale: Locale(identifier: "en_US_POSIX")) ?? 0, rounded = Decimal()
        NSDecimalRound(&rounded, &exact, decimals, .plain)
        let parts = NSDecimalNumber(decimal: rounded).description(withLocale: Locale(identifier: "en_US_POSIX")).split(separator: ".")
        var whole = String(parts[0])
        if let sign = [0: ",", 2: ".", 4: "'"][style] {
            var place = whole.count - 3
            while place > 0 {
                whole.insert(contentsOf: sign, at: whole.index(whole.startIndex, offsetBy: place))
                place -= 3
            }
        }
        guard decimals > 0 else { return whole }
        return whole + (style == 2 || style == 3 ? "," : ".") + (parts.count > 1 ? String(parts[1]) : "").padding(toLength: decimals, withPad: "0", startingAt: 0)
    }

    // MARK: - Showing

    /// What one reads in the field. What does not fit its kind stays as it is.
    func shown(_ text: String) -> String {
        guard let format, !text.isEmpty else { return text }
        switch format {
        case .number(let decimals, let style, let negative, let currency, let isBefore):
            guard text.contains(where: \.isNumber), !text.contains(where: \.isLetter), let number = number(text) else { return text }
            let figures = Self.written(number, decimals: decimals, style: style), whole = isBefore ? currency + figures : figures + currency
            guard number < 0, figures.contains(where: { "123456789".contains($0) }) else { return whole }
            return negative > 1 ? "(" + whole + ")" : "-" + whole
        case .percent(let decimals, let style):
            guard text.contains(where: \.isNumber), !text.contains(where: { $0.isLetter || $0 == "%" }), let number = number(text) else { return text }
            return (number < 0 ? "-" : "") + Self.written(number * 100, decimals: decimals, style: style) + "%"
        case .date(let pattern): return Self.date(text, pattern) ?? text
        case .special(let kind):
            let figures = text.filter { $0.isASCII && $0.isNumber }
            func part(_ from: Int, _ count: Int) -> String { String(figures.dropFirst(from).prefix(count)) }
            switch (kind, figures.count) {
            case (1, 9): return part(0, 5) + "-" + part(5, 4)
            case (2, 10): return "(" + part(0, 3) + ") " + part(3, 3) + "-" + part(6, 4)
            case (2, 7): return part(0, 3) + "-" + part(3, 4)
            case (3, 9): return part(0, 3) + "-" + part(3, 2) + "-" + part(5, 4)
            default: return text
            }
        }
    }

    private static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    /// A day in figures, in the order the pattern has them.
    private static func date(_ text: String, _ pattern: String) -> String? {
        let words = pattern.matches(of: /d+|m+|y+/).map { String($0.0) }, order = words.compactMap(\.first)
        // Hours are not read.
        guard !words.isEmpty, pattern.firstMatch(of: /[hHMst]/) == nil, Set(order).count == order.count else { return nil }
        var figures = text.split { !($0.isASCII && $0.isNumber) }.compactMap { Int($0) }, order2 = order
        if let month = months.firstIndex(where: { text.lowercased().contains($0.prefix(3).lowercased()) }), let place = order.firstIndex(of: "m") {
            figures.insert(month + 1, at: min(place, figures.count))
        } else if let first = figures.first, first > 31, order.first != "y" {
            // 2026-12-31, whatever the form has.
            order2 = ["y", "m", "d"].filter(order.contains)
        }
        guard figures.count == order.count else { return nil }
        var parts = Dictionary(uniqueKeysWithValues: zip(order2, figures))
        if let year = parts["y"], year < 100 { parts["y"] = year + (year < 50 ? 2000 : 1900) }
        guard (1...12).contains(parts["m"] ?? 1), (1...31).contains(parts["d"] ?? 1), (1...9999).contains(parts["y"] ?? 1) else { return nil }
        if let day = parts["d"], let month = parts["m"], let last = [2: 29, 4: 30, 6: 30, 9: 30, 11: 30][month], day > last { return nil }
        return pattern.replacing(/d+|m+|y+/) { match -> String in
            let word = match.0, value = parts[word.first!]!
            switch (word.first!, word.count) {
            case ("m", 3): return String(months[value - 1].prefix(3))
            case ("m", 4...): return months[value - 1]
            case ("y", ...2): return String(format: "%02d", value % 100)
            case (_, 2): return String(format: "%02d", value)
            default: return String(value)
            }
        }
    }

    // MARK: - Words of a script

    /// One call with plain values and nothing around it.
    private struct Call {
        enum Argument { case number(Double), text(String), truth(Bool), list([String]) }

        let name: String
        private(set) var arguments: [Argument] = []

        init?(_ script: String) {
            var signs = Array(script)[...]
            func skip() { while signs.first?.isWhitespace == true { signs.removeFirst() } }
            func take(_ sign: Character) -> Bool {
                skip()
                guard signs.first == sign else { return false }
                signs.removeFirst()
                return true
            }
            func word() -> String {
                skip()
                let word = signs.prefix { $0.isLetter || $0.isNumber || "_.-".contains($0) }
                signs.removeFirst(word.count)
                return String(word)
            }
            func string() -> String? {
                skip()
                guard let quote = signs.first, quote == "\"" || quote == "'" else { return nil }
                signs.removeFirst()
                var text = ""
                while let sign = signs.popFirst(), sign != quote {
                    guard sign == "\\" else {
                        text.append(sign)
                        continue
                    }
                    guard let next = signs.popFirst() else { return nil }
                    let length = next == "u" ? 4 : next == "x" ? 2 : 0
                    if length == 0 { text.append(next) } else {
                        guard signs.count > length, let code = UInt32(String(signs.prefix(length)), radix: 16).flatMap(Unicode.Scalar.init) else { return nil }
                        text.unicodeScalars.append(code)
                        signs.removeFirst(length)
                    }
                }
                return text
            }
            func strings(until end: Character) -> [String]? {
                var list: [String] = []
                while !take(end) {
                    guard list.isEmpty || take(","), let text = string() else { return nil }
                    list.append(text)
                }
                return list
            }
            name = word()
            guard !name.isEmpty, take("(") else { return nil }
            while !take(")") {
                guard arguments.isEmpty || take(",") else { return nil }
                if let text = string() { arguments.append(.text(text)) } else if take("[") {
                    guard let list = strings(until: "]") else { return nil }
                    arguments.append(.list(list))
                } else {
                    let word = word()
                    if word == "new" {
                        let kind = signs.prefix { $0 != "(" }
                        guard String(kind).trimmingCharacters(in: .whitespaces) == "Array" else { return nil }
                        signs.removeFirst(kind.count + 1)
                        guard let list = strings(until: ")") else { return nil }
                        arguments.append(.list(list))
                    } else if word == "true" || word == "false" { arguments.append(.truth(word == "true")) } else if let number = Double(word) { arguments.append(.number(number)) } else { return nil }
                }
            }
            _ = take(";")
            skip()
            guard signs.isEmpty else { return nil }
        }
    }

    /// "price * (count + 1)", with a stroke before signs that are part of a
    /// name.
    private struct Formula {
        let signs: [Character]
        let fields: (String) -> [String]
        private var place = 0
        private var depth = 0

        init(signs: [Character], fields: @escaping (String) -> [String]) { (self.signs, self.fields) = (signs, fields) }

        mutating func whole() -> Calculation? {
            let result = sum()
            skip()
            return place == signs.count ? result : nil
        }

        private mutating func skip() { while place < signs.count, signs[place].isWhitespace { place += 1 } }

        private mutating func take(_ choices: String) -> Character? {
            skip()
            guard place < signs.count, choices.contains(signs[place]) else { return nil }
            place += 1
            return signs[place - 1]
        }

        private mutating func sum() -> Calculation? {
            guard var left = product() else { return nil }
            while let sign = take("+-") {
                guard let right = product() else { return nil }
                left = sign == "+" ? .add(left, right) : .subtract(left, right)
            }
            return left
        }

        private mutating func product() -> Calculation? {
            guard var left = factor() else { return nil }
            while let sign = take("*/") {
                guard let right = factor() else { return nil }
                left = sign == "*" ? .multiply(left, right) : .divide(left, right)
            }
            return left
        }

        private mutating func factor() -> Calculation? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 64 else { return nil }
            if take("-") != nil { return factor().map { .subtract(.number(0), $0) } }
            if take("(") != nil {
                let inner = sum()
                return take(")") == nil ? nil : inner
            }
            var word = "", isName = false
            while place < signs.count, !signs[place].isWhitespace, !"+-*/()".contains(signs[place]) {
                if signs[place] == "\\", place + 1 < signs.count { (place, isName) = (place + 1, true) }
                word.append(signs[place])
                place += 1
            }
            if !isName, let number = Double(word) { return .number(number) }
            let found = word.isEmpty ? [] : fields(word)
            return found.count == 1 ? .field(found[0]) : nil
        }
    }
}

extension FormField {
    /// Worked out from other fields.
    public var isCalculated: Bool { rule?.calculation != nil }
}

extension Form {
    /// What the fields hold that are worked out from others, by `id`, once
    /// `values` are filled in; what `values` has for them itself does not
    /// count. Those that nothing changed for keep what the file has.
    public func worked(_ values: [String: [String]]) -> [String: [String]] {
        let known = Dictionary(fields.map { ($0.id, $0) }) { first, _ in first }
        var all = known.mapValues(\.values), touched: Set<String> = [], result: [String: [String]] = [:]
        for (id, field) in known where !field.isCalculated {
            guard let new = values[id], new != field.values else { continue }
            all[id] = new
            touched.insert(id)
        }
        func number(_ id: String) -> Double? { all[id]?.first.flatMap { (known[id]?.rule ?? FieldRule()).number($0) } }
        for id in order {
            guard let calculation = known[id]?.rule?.calculation else { continue }
            if !calculation.fields.isDisjoint(with: touched) {
                // An empty form is not full of zeros.
                let isEmpty = calculation.fields.allSatisfy { (all[$0]?.first ?? "").isEmpty }
                let new = isEmpty ? nil : calculation.result { number($0) ?? 0 }
                if new != number(id) || new == nil {
                    all[id] = new.map { [FieldRule.plain($0)] } ?? []
                    touched.insert(id)
                }
            }
            result[id] = all[id]
        }
        return result
    }
}
