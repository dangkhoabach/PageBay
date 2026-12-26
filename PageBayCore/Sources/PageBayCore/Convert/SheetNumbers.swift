import Foundation

/// Tells what is a number among the words of tables. "1.234" is one thousand
/// in some documents and a little more than one in others, so all of them are
/// looked at first.
struct SheetNumbers {
    struct Number: Equatable {
        var value: Double
        /// As a spreadsheet writes it, looking like the page. nil for a plain
        /// one.
        var format: String?
    }

    private enum DateOrder { case day, month }

    /// A comma before the decimals, points between thousands.
    let hasComma: Bool
    private let dates: DateOrder?

    init(_ words: [String], isVietnamese: Bool) {
        var comma = 0, point = 0, day = 0, month = 0
        for word in words {
            let word = word.trimmingCharacters(in: CharacterSet(charactersIn: " ()-−+%"))
            if word.contains(/^\d{1,3}(\.\d{3}){2,}(,\d+)?$|^\d{1,3}(\.\d{3})+,\d+$|^\d+,(\d{1,2}|\d{4,})$/) { comma += 1 }
            if word.contains(/^\d{1,3}(,\d{3}){2,}(\.\d+)?$|^\d{1,3}(,\d{3})+\.\d+$|^\d+\.(\d{1,2}|\d{4,})$/) { point += 1 }
            if let date = word.wholeMatch(of: /(\d{1,2})[\/.-](\d{1,2})[\/.-]\d{4}/) {
                if Int(date.1)! > 12 { day += 1 }
                if Int(date.2)! > 12 { month += 1 }
            }
        }
        hasComma = comma == point ? isVietnamese : comma > point
        dates = day > 0 && month > 0 ? nil : day > 0 || isVietnamese && month == 0 ? .day : month > 0 ? .month : nil
    }

    /// nil where it is only words: also for a number whose noughts in front
    /// or whose length say that nobody counts with it.
    func read(_ text: String, takesBrackets: Bool = false) -> Number? {
        var text = text.trimmingCharacters(in: .whitespaces)
        guard text.count < 40, text.contains(where: \.isNumber) else { return nil }
        if let date = date(text) { return date }
        // "(1)" is more often the name of a column than a debt.
        let isBracketed = text.first == "(" && text.last == ")"
        if isBracketed { text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        var isNegative = isBracketed, isShare = false, before = "", after = ""
        if let sign = text.first, "-−+".contains(sign), !isBracketed {
            isNegative = sign != "+"
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let sign = text.first, "$€£¥₫".contains(sign) {
            before = String(sign)
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if text.last == "%" {
            isShare = true
            text = String(text.dropLast()).trimmingCharacters(in: .whitespaces)
        } else if let unit = text.firstMatch(of: /\s*(đồng|đ|₫|VNĐ|VND|USD|EUR|\$|€)$/) {
            after = String(unit.0)
            text = String(text[..<unit.range.lowerBound])
        }
        let thousands: Character = hasComma ? "." : ",", mark: Character = hasComma ? "," : "."
        let parts = text.split(separator: mark, omittingEmptySubsequences: false), whole = parts[0]
        guard parts.count <= 2, let first = whole.first, first.isASCII, parts.count == 1 || !parts[1].isEmpty && parts[1].allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let groups = whole.split(separator: thousands, omittingEmptySubsequences: false), isGrouped = groups.count > 1
        guard groups.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }), !groups[0].isEmpty, !isGrouped || groups[0].count < 4 && groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return nil }
        let digits = groups.joined(), decimals = parts.count == 2 ? parts[1].count : 0
        guard digits == "0" || digits.first != "0", digits.count + decimals < 16, isGrouped || decimals > 0 || digits.count < 12 else { return nil }
        guard !isBracketed || takesBrackets || isGrouped || decimals > 0, let value = Double(digits + (decimals > 0 ? "." + parts[1] : "")) else { return nil }
        var format = (isGrouped ? "#,##0" : "0") + (decimals > 0 ? "." + String(repeating: "0", count: decimals) : "") + (isShare ? "%" : "")
        if !before.isEmpty { format = "\"\(before)\"" + format }
        if !after.isEmpty { format += "\"\(after)\"" }
        if isBracketed { format = "\(format)_);(\(format))" }
        return Number(value: (isNegative ? -value : value) / (isShare ? 100 : 1), format: format == "0" ? nil : format)
    }

    private func date(_ text: String) -> Number? {
        var day = 0, month = 0, year = 0, format = ""
        if let found = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/) {
            (year, month, day, format) = (Int(found.1)!, Int(found.2)!, Int(found.3)!, "yyyy\\-mm\\-dd")
        } else if let dates, let found = text.wholeMatch(of: /(\d{1,2})([\/.-])(\d{1,2})([\/.-])(\d{4})/), found.2 == found.4 {
            let one = Int(found.1)!, two = Int(found.3)!, isLong = found.1.count == 2 && found.3.count == 2
            (day, month, year) = dates == .day ? (one, two, Int(found.5)!) : (two, one, Int(found.5)!)
            let days = isLong ? "dd" : "d", months = isLong ? "mm" : "m"
            format = (dates == .day ? [days, months, "yyyy"] : [months, days, "yyyy"]).joined(separator: found.2 == "/" ? "/" : "\\\(found.2)")
        } else { return nil }
        // Spreadsheets count days, and not well before March 1900.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = DateComponents(year: year, month: month, day: day), start = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30))!
        guard (1901..<9999).contains(year), parts.isValidDate(in: calendar), let date = calendar.date(from: parts) else { return nil }
        return Number(value: (date.timeIntervalSince(start) / 86_400).rounded(), format: format)
    }
}
