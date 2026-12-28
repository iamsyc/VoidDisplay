import VoidDisplayFoundation
import Foundation
package nonisolated struct ObservabilitySectionSanitizer: Sendable {
    private let sanitizer: ObservabilitySanitizer
    private typealias Field = (name: String, redactValue: Bool)

    package init(sanitizer: ObservabilitySanitizer) {
        self.sanitizer = sanitizer
    }

    package func sanitize(_ sections: [String: JSONValue]) -> [String: JSONValue] {
        var fields: [Data: Field] = [:]
        return sections.mapValues { sanitize($0, fields: &fields) }
    }

    package func sanitize(_ value: JSONValue) -> JSONValue {
        var fields: [Data: Field] = [:]
        return sanitize(value, fields: &fields)
    }

    private func sanitize(_ value: JSONValue, fields: inout [Data: Field]) -> JSONValue {
        switch value {
        case .object(let object):
            var result = [String: JSONValue](minimumCapacity: object.count)
            for (key, value) in object {
                let field = field(for: key, fields: &fields)
                result[field.name] = field.redactValue ? .string("<redacted>") : sanitize(value, fields: &fields)
            }
            return .object(result)
        case .array(let array):
            return .array(array.map { sanitize($0, fields: &fields) })
        case .string(let string):
            return .string(sanitizer.sanitize(text: string) ?? string)
        case .number, .bool, .null:
            return value
        }
    }

    // Transaction arrays repeat a small schema. Only reuse field decisions during
    // this traversal. Byte keys preserve canonically equivalent Unicode spellings.
    private func field(for key: String, fields: inout [Data: Field]) -> Field {
        let bytes = key.utf8.count <= 128 ? Data(key.utf8) : nil
        if let bytes, let field = fields[bytes] { return field }
        let field: Field = (sanitizer.sanitize(text: key) ?? key, sanitizer.shouldRedactValue(forKey: key))
        if let bytes, fields.count < 256 { fields[bytes] = field }
        return field
    }
}
