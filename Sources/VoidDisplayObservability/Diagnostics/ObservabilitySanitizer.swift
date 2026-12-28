import Darwin
import Foundation
import VoidDisplayFoundation

package nonisolated struct ObservabilitySanitizer: Sendable {
    private let homePath: String

    // Each snapshot walks every field of every transaction. Compile each fixed pattern once.
    private static let ipv4Pattern = try? NSRegularExpression(pattern: #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#)
    private static let localURLPattern = try? NSRegularExpression(pattern: #"(https?://)(?:\d{1,3}\.){3}\d{1,3}(:\d+)?"#)
    private static let ipv6CandidatePattern = try? NSRegularExpression(pattern: #"(?i)(?<![0-9a-f:])\[?[0-9a-f]*:[0-9a-f:]*\]?(?![0-9a-f:])"#)
    private static let accessTokenPattern = try? NSRegularExpression(pattern: #"(?i)\b[0-9a-f]{64}\b"#)
    private static let bearerTokenPattern = try? NSRegularExpression(pattern: #"(?i)\b(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}"#)
    private static let namedSecretPrefixPattern = try? NSRegularExpression(pattern: #"(?i)(["']?)\b(token|secret|password|capability)\1(\s*[:=]\s*)"#)
    private static let authorizationHeaderPattern = try? NSRegularExpression(pattern: #"(?i)\b(Authorization\s*:\s*)(?:Basic|Bearer)\s+[A-Za-z0-9._~+/=-]{4,}"#)
    private static let cookieHeaderPattern = try? NSRegularExpression(pattern: #"(?i)\b((?:Set-)?Cookie\s*:\s*)[^\r\n]+"#)

    package init(homePath: String = NSHomeDirectory()) {
        self.homePath = homePath
    }

    package func sanitize(path: String) -> String {
        guard !path.isEmpty else { return path }
        var sanitized = path
        if !homePath.isEmpty {
            if sanitized == homePath {
                sanitized = "~"
            } else if sanitized.hasPrefix(homePath + "/") {
                sanitized = "~" + String(sanitized.dropFirst(homePath.count))
            }
        }
        return redactSensitiveText(in: sanitized)
    }

    package func sanitize(fileURL: URL) -> String {
        sanitize(path: fileURL.path)
    }

    package func sanitize(text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        var sanitized = text
        if !homePath.isEmpty {
            sanitized = sanitized.replacingOccurrences(of: homePath + "/", with: "~/")
            if sanitized == homePath {
                sanitized = "~"
            }
        }
        return redactSensitiveText(in: sanitized)
    }

    package func sanitize(metadata: [String: String]) -> [String: String] {
        metadata.reduce(into: [String: String]()) { partialResult, entry in
            partialResult[entry.key] = sanitize(value: entry.value, forKey: entry.key)
        }
    }

    package func sanitize(value: String, forKey key: String) -> String {
        guard shouldRedactValue(forKey: key) == false else { return "<redacted>" }
        return sanitize(text: value) ?? value
    }

    private static let sensitiveFragments = [
        "accesstoken",
        "authorization",
        "capability",
        "controltoken",
        "cookie",
        "desktopcontent",
        "displayname",
        "password",
        "secret",
        "shareid",
        "shareurl",
        "usertext",
        "viewerid",
        "windowtitle"
    ]

    package func shouldRedactValue(forKey key: String) -> Bool {
        let normalizedKey = key.lowercased().filter(\.isLetter)
        return Self.sensitiveFragments.contains { normalizedKey.contains($0) }
    }

    private func redactSensitiveText(in value: String) -> String {
        // Snapshot fields are mostly short identifiers. Other than a 64-digit
        // hex token, every pattern needs punctuation or whitespace.
        if value.utf8.count < 64, value.utf8.allSatisfy({ byte in
            switch byte {
            case 48...57, 65...90, 97...122: true
            default: false
            }
        }) {
            return value
        }
        var redacted = redactLocalURLs(in: value)
        redacted = redactLocalIPs(in: redacted)
        redacted = redactIPv6Addresses(in: redacted)
        redacted = replacingMatches(
            in: redacted,
            pattern: Self.accessTokenPattern,
            template: "<redacted-token>"
        )
        redacted = replacingMatches(
            in: redacted,
            pattern: Self.bearerTokenPattern,
            template: "$1<redacted-token>"
        )
        redacted = redactNamedSecrets(in: redacted)
        redacted = replacingMatches(
            in: redacted,
            pattern: Self.authorizationHeaderPattern,
            template: "$1<redacted-token>"
        )
        redacted = replacingMatches(
            in: redacted,
            pattern: Self.cookieHeaderPattern,
            template: "$1<redacted-token>"
        )
        return truncated(redacted)
    }

    private func truncated(_ value: String) -> String {
        guard value.count > Self.maximumSanitizedTextCharacterCount else { return value }
        let prefixLength = Self.maximumSanitizedTextCharacterCount - Self.truncationMarker.count
        return String(value.prefix(prefixLength)) + Self.truncationMarker
    }

    private func redactLocalIPs(in value: String) -> String {
        replacingMatches(in: value, pattern: Self.ipv4Pattern, template: "<redacted-ip>")
    }

    private func redactLocalURLs(in value: String) -> String {
        replacingMatches(
            in: value,
            pattern: Self.localURLPattern,
            template: "$1<redacted-ip>$2"
        )
    }

    private func redactIPv6Addresses(in value: String) -> String {
        guard let regex = Self.ipv6CandidatePattern else {
            return value
        }
        let mutableValue = NSMutableString(string: value)
        let fullRange = NSRange(location: 0, length: mutableValue.length)
        for match in regex.matches(in: value, range: fullRange).reversed() {
            let candidate = mutableValue.substring(with: match.range)
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            var address = in6_addr()
            guard inet_pton(AF_INET6, candidate, &address) == 1 else { continue }
            mutableValue.replaceCharacters(in: match.range, with: "<redacted-ip>")
        }
        return mutableValue as String
    }

    private func replacingMatches(
        in value: String,
        pattern: NSRegularExpression?,
        template: String
    ) -> String {
        guard let regex = pattern else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, range: range, withTemplate: template)
    }

    private func redactNamedSecrets(in value: String) -> String {
        guard let regex = Self.namedSecretPrefixPattern else { return value }
        // Match and scan in UTF-16 so combining marks cannot hide ASCII delimiters.
        let source = value as NSString
        let fullRange = NSRange(location: 0, length: source.length)
        var ranges: [NSRange] = []
        var previousEnd = 0
        for match in regex.matches(in: value, range: fullRange) {
            guard match.range.location >= previousEnd else { continue }
            let start = NSMaxRange(match.range)
            guard start < source.length else { continue }
            let isJSON = match.range(at: 1).length > 0 && source.substring(with: match.range(at: 3)).contains(":")
            let firstCharacter = Unicode.Scalar(source.character(at: start))
            let isJSONString = isJSON && (firstCharacter == "\"" || firstCharacter == "'")
            var end = start
            var quote: Unicode.Scalar?
            var nestingDepth = 0
            while end < source.length {
                let next = end + 1
                guard let character = Unicode.Scalar(source.character(at: end)) else { end = next; continue }
                if character == "\\", next < source.length {
                    end = next + 1
                    continue
                }
                if let currentQuote = quote {
                    if character == currentQuote {
                        quote = nil
                        if isJSONString { end = next; break }
                    }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if isJSON && (character == "{" || character == "[") {
                    nestingDepth += 1
                } else if isJSON && (character == "}" || character == "]") {
                    guard nestingDepth > 0 else { break }
                    nestingDepth -= 1
                    if nestingDepth == 0 { end = next; break }
                } else if nestingDepth == 0 && (character.properties.isWhitespace || character == "&" || character == "," || character == ";") {
                    break
                }
                end = next
            }
            let range = NSRange(location: start, length: end - start)
            ranges.append(range)
            previousEnd = NSMaxRange(range)
        }
        let result = NSMutableString(string: value)
        for range in ranges.reversed() {
            result.replaceCharacters(in: range, with: "\"<redacted-token>\"")
        }
        return result as String
    }

    private static let maximumSanitizedTextCharacterCount = 16_384
    private static let truncationMarker = "…<truncated>"
}
