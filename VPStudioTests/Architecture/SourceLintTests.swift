import Foundation
import Testing

/// SOURCE LINT, not a behavioural test.
///
/// Runs the rules in `tools/lint/source_lints.json` (the same file
/// `tools/lint/source_lints.py` reads in CI and release.sh) against the app's
/// source, so a local test run fails on a violation too. The visionOS test
/// host can't spawn `python3` (no `Process`), but it can read the checkout, so
/// the three rule kinds are interpreted here with the script's semantics:
/// `forbid`, `require` and `forbidInLogLines`. Don't add rules here; add them
/// to the JSON.
@Suite("Source lints (tools/lint/source_lints.json)")
struct SourceLintTests {
    struct Spec: Decodable {
        let logCall: String
        let rules: [Rule]
    }

    struct Rule: Decodable {
        let kind: String
        let reason: String
        var tokens: [String]?
        var token: String?
        var unless: String?
        var file: String?
        var files: [String]?
        var directories: [String]?
    }

    static let root = TestSourceTree.url(#filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func loadSpec() throws -> Spec {
        let data = try Data(contentsOf: root.appendingPathComponent("tools/lint/source_lints.json"))
        return try JSONDecoder().decode(Spec.self, from: data)
    }

    /// Every Swift file under VPStudio/, sorted like the script's rglob.
    static func productionFiles() -> [URL] {
        let base = root.appendingPathComponent("VPStudio")
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
    }

    static func relative(_ url: URL, to root: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
    }

    static func scopedFiles(_ rule: Rule, root: URL) -> (files: [URL], missing: [String]) {
        var files: [URL] = [], missing: [String] = []
        var isDirectory: ObjCBool = false
        for name in rule.files ?? [] {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                files.append(url)
            } else {
                missing.append("\(name): file listed in a lint rule no longer exists")
            }
        }
        for name in rule.directories ?? [] {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                files += entries.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
            } else {
                missing.append("\(name): directory listed in a lint rule no longer exists")
            }
        }
        if rule.files == nil && rule.directories == nil { files = productionFiles() }
        return (files, missing)
    }

    static func violations(of rule: Rule, logCall: NSRegularExpression, root: URL = root) throws -> [String] {
        if rule.kind == "require" {
            let name = try #require(rule.file), token = try #require(rule.token)
            let url = root.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                return ["\(name): file listed in a lint rule no longer exists"]
            }
            return text.contains(token) ? [] : ["\(name): missing `\(token)`"]
        }
        var (files, hits) = scopedFiles(rule, root: root)
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
                let line = String(line)
                let matched: Bool
                switch rule.kind {
                case "forbid":
                    matched = (rule.tokens ?? []).contains { line.contains($0) }
                case "forbidInLogLines":
                    let token = try #require(rule.token)
                    let range = NSRange(line.startIndex..., in: line)
                    matched = line.contains(token) && logCall.firstMatch(in: line, range: range) != nil
                        && !(rule.unless.map { line.contains($0) } ?? false)
                default:
                    Issue.record("unknown lint rule kind \(rule.kind)")
                    return []
                }
                if matched {
                    hits.append("\(relative(url, to: root)):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }
        return hits
    }

    @Test func productionSourcePassesEverySourceLint() throws {
        let spec = try Self.loadSpec()
        let logCall = try NSRegularExpression(pattern: spec.logCall)
        #expect(!spec.rules.isEmpty)
        #expect(Self.productionFiles().count > 100, "the app source wasn't found at \(Self.root.path)")
        var report: [String] = []
        for rule in spec.rules {
            let hits = try Self.violations(of: rule, logCall: logCall)
            if !hits.isEmpty { report.append("✘ \(rule.reason)\n    " + hits.joined(separator: "\n    ")) }
        }
        #expect(report.isEmpty, "source lints failed (run python3 tools/lint/source_lints.py):\n\(report.joined(separator: "\n"))")
    }

    /// The runner itself must catch each kind; otherwise an empty report proves nothing.
    @Test func eachRuleKindCatchesAViolation() throws {
        let logCall = try NSRegularExpression(pattern: Self.loadSpec().logCall)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-lint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Sample.swift")
        try """
        let pattern = try! NSRegularExpression(pattern: "x")
        logger.error("failed: \\(error.localizedDescription, privacy: .public)")
        logger.debug("kept: \\(error.localizedDescription, privacy: .private)")
        """.write(to: file, atomically: true, encoding: .utf8)
        func rule(_ kind: String, _ extra: [String: Any]) throws -> Rule {
            var object: [String: Any] = ["kind": kind, "reason": "check"]
            object.merge(extra) { $1 }
            return try JSONDecoder().decode(Rule.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let forbid = try rule("forbid", ["tokens": ["try! NSRegularExpression"], "files": ["Sample.swift"]])
        #expect(try Self.violations(of: forbid, logCall: logCall, root: directory) == [
            "Sample.swift:1: let pattern = try! NSRegularExpression(pattern: \"x\")"])
        // Only the public log line counts; the private one is allowed.
        let logs = try rule("forbidInLogLines", ["token": "localizedDescription", "unless": "privacy: .private",
                                                 "directories": ["."]])
        #expect(try Self.violations(of: logs, logCall: logCall, root: directory).count == 1)
        let present = try rule("require", ["token": "privacy: .private", "file": "Sample.swift"])
        #expect(try Self.violations(of: present, logCall: logCall, root: directory).isEmpty)
        let missingFile = try rule("forbid", ["tokens": ["x"], "files": ["VPStudio/NoSuchFile.swift"]])
        #expect(try Self.violations(of: missingFile, logCall: logCall) == ["VPStudio/NoSuchFile.swift: file listed in a lint rule no longer exists"])
        let require = try rule("require", ["token": "token that is never written anywhere 7c1f", "file": "VPStudio/App/AppState.swift"])
        #expect(try Self.violations(of: require, logCall: logCall).count == 1)
    }
}
