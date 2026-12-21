import Foundation

// Swift Testing and XCTest can produce different siblings of the requested file.
struct Result: Codable {
    let id: String
    var status: String
}

final class Cases: NSObject, XMLParserDelegate {
    var results: [Result] = []
    var current: Result?
    var remaining: Int?

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch element {
        case "testsuite":
            guard remaining == nil, let count = Int(attributes["tests"] ?? ""), count >= 0 else {
                parser.abortParsing()
                return
            }
            remaining = count + (Int(attributes["skipped"] ?? "") ?? 0)
        case "testcase":
            guard current == nil, let suite = attributes["classname"], !suite.isEmpty,
                  let method = attributes["name"], !method.isEmpty else {
                parser.abortParsing()
                return
            }
            current = Result(id: "\(suite)/\(method)", status: "passed")
        case "error", "failure":
            guard current != nil else { parser.abortParsing(); return }
            current?.status = "failed"
        case "skipped":
            if current?.status == "passed" { current?.status = "skipped" }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if element == "testsuite" {
            guard remaining == 0 else { parser.abortParsing(); return }
            remaining = nil
        }
        if element == "testcase", let current {
            remaining = remaining.map { $0 - 1 }
            results.append(current)
            self.current = nil
        }
    }
}

let cases = Cases()
do {
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    for file in files where file.pathExtension == "xml" {
        let data = try Data(contentsOf: file)
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = cases
        guard parser.parse(), parser.parserError == nil, cases.current == nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    guard !cases.results.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    FileHandle.standardOutput.write(try JSONEncoder().encode(cases.results))
} catch {
    FileHandle.standardError.write(Data("Missing or invalid xUnit output: \(error)\n".utf8))
    exit(1)
}
