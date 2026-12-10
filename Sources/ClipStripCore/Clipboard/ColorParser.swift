import Foundation

public struct ParsedColor: Equatable, Sendable {
    public let canonicalHex: String
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double
}

public enum ColorParser {
    /// Recognizes #RGB, #RRGGBB, #RRGGBBAA, rgb(...), rgba(...) strings.
    public static func parse(_ raw: String) -> ParsedColor? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 48 else { return nil }

        if s.hasPrefix("#") {
            return parseHex(String(s.dropFirst()))
        }

        let lower = s.lowercased()
        if lower.hasPrefix("rgb(") || lower.hasPrefix("rgba(") {
            return parseRGBFunction(lower)
        }
        return nil
    }

    private static func parseHex(_ hex: String) -> ParsedColor? {
        let chars = Array(hex)
        guard chars.allSatisfy({ $0.isHexDigit }) else { return nil }

        let expanded: String
        switch chars.count {
        case 3:
            expanded = chars.map { "\($0)\($0)" }.joined() + "FF"
        case 6:
            expanded = hex + "FF"
        case 8:
            expanded = hex
        default:
            return nil
        }

        guard let val = UInt32(expanded, radix: 16) else { return nil }
        let r = Double((val >> 24) & 0xFF) / 255.0
        let g = Double((val >> 16) & 0xFF) / 255.0
        let b = Double((val >> 8) & 0xFF) / 255.0
        let a = Double(val & 0xFF) / 255.0

        let canonical = chars.count == 8
            ? "#" + expanded.uppercased()
            : "#" + String(expanded.prefix(6)).uppercased()
        return ParsedColor(canonicalHex: canonical, red: r, green: g, blue: b, alpha: a)
    }

    private static func parseRGBFunction(_ lower: String) -> ParsedColor? {
        guard let open = lower.firstIndex(of: "("),
              let close = lower.lastIndex(of: ")"),
              open < close else {
            return nil
        }
        let inner = lower[lower.index(after: open)..<close]
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard let r = Double(parts[0]), let g = Double(parts[1]), let b = Double(parts[2]),
              (0...255).contains(r), (0...255).contains(g), (0...255).contains(b) else {
            return nil
        }
        var a = 1.0
        if parts.count == 4 {
            guard let parsedA = Double(parts[3]), (0...1).contains(parsedA) else { return nil }
            a = parsedA
        }
        let ri = Int(r.rounded()), gi = Int(g.rounded()), bi = Int(b.rounded())
        let hex = String(format: "#%02X%02X%02X", ri, gi, bi)
        return ParsedColor(canonicalHex: hex, red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
    }
}
