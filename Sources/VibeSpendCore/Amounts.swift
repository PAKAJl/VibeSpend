import Foundation

/// Parses user input like "1 234,50", "1234.5" or "500" into minor units.
public enum AmountParser {
    /// Returns the amount in minor units, or `nil` when the input is not a
    /// positive amount with at most two decimal places.
    public static func parseMinor(_ raw: String) -> Int? {
        let stripped = raw.filter { !$0.isWhitespace }
        guard !stripped.isEmpty else { return nil }

        let normalized = stripped.replacingOccurrences(of: ",", with: ".")
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }

        let wholePart = String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""

        guard wholePart.count <= 9,
              wholePart.allSatisfy({ $0.isASCII && $0.isNumber }),
              fracPart.count <= 2,
              fracPart.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }

        let whole = wholePart.isEmpty ? 0 : (Int(wholePart) ?? 0)
        let frac: Int
        if fracPart.isEmpty {
            frac = 0
        } else {
            let padded = fracPart.count == 1 ? fracPart + "0" : fracPart
            frac = Int(padded) ?? 0
        }

        let minor = whole * 100 + frac
        return minor > 0 ? minor : nil
    }
}

/// Formats minor units for display: `1 240 ₽`, `1 234,56 ₽`, `−1 240 ₽`, `+500 ₽`.
public enum AmountFormatter {
    /// - Parameters:
    ///   - showMinus: prefix positive values with `−` (used for spending totals).
    ///   - showPlus: prefix positive values with `+` (used for signed balances);
    ///     negative values always get `−`.
    public static func string(
        minor: Int,
        symbol: String,
        showMinus: Bool = false,
        showPlus: Bool = false
    ) -> String {
        let absolute = abs(minor)
        let whole = absolute / 100
        let frac = absolute % 100

        let digits = Array(String(whole))
        var grouped = ""
        grouped.reserveCapacity(digits.count + digits.count / 3)
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 {
                grouped.append(" ")
            }
            grouped.append(digit)
        }

        var result = grouped
        if frac != 0 {
            result += "," + (frac < 10 ? "0\(frac)" : "\(frac)")
        }
        if !symbol.isEmpty {
            result += " " + symbol
        }
        let sign: String
        if minor < 0 {
            sign = "−"
        } else if minor > 0, showPlus {
            sign = "+"
        } else if minor > 0, showMinus {
            sign = "−"
        } else {
            sign = ""
        }
        return sign + result
    }
}
