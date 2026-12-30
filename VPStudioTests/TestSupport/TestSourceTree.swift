import Foundation

/// Where a test reads the checkout at run time.
///
/// A test that reads app source, fixtures or other repository files builds
/// the location from its own compiled `#filePath`. When the run sets
/// `VPSTUDIO_TEST_TREE_MIRROR` to an absolute directory, such as a copy of
/// the checkout on a disk the simulator can read, a compiled path under the
/// checkout root maps to the same relative path under that directory.
/// Without the variable, the compiled path is returned unchanged.
///
/// This is pure string mapping: the helper never touches the file system.
/// Write `TestSourceTree.url(#filePath)` where a test used to write
/// `URL(fileURLWithPath: #filePath)`. Keep `#filePath` alone where it only
/// reports a failure location.
enum TestSourceTree {
    static let environmentKey = "VPSTUDIO_TEST_TREE_MIRROR"

    /// The checkout root as compiled: three levels up from this file
    /// (`<root>/VPStudioTests/TestSupport/TestSourceTree.swift`).
    static let compiledRoot = root(ofHelperAt: #filePath)

    /// The URL to read for `compiledPath`, honouring the mirror when set.
    static func url(_ compiledPath: String = #filePath,
                    environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let resolved = path(compiledPath, environment: environment)
        return URL(fileURLWithPath: resolved, isDirectory: resolved.hasSuffix("/"))
    }

    /// The path to read for `compiledPath`, honouring the mirror when set.
    static func path(_ compiledPath: String = #filePath,
                     environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        mapped(compiledPath, root: compiledRoot, mirror: environment[environmentKey])
    }

    /// Maps `compiledPath` from under `root` to under `mirror`.
    ///
    /// Returns `compiledPath` unchanged when the mirror is unset, empty or
    /// relative, or when `compiledPath` is not `root` itself or inside it.
    /// A sibling that merely shares the root's spelling (`<root>-QA`) is
    /// outside. Trailing slashes on the root and the mirror are ignored; one
    /// on `compiledPath` is kept.
    static func mapped(_ compiledPath: String, root: String, mirror: String?) -> String {
        guard let mirror, mirror.hasPrefix("/") else { return compiledPath }
        let base = trimmed(root)
        let target = trimmed(mirror)
        guard base != "/" else {
            return compiledPath.hasPrefix("/") ? (target == "/" ? compiledPath : target + compiledPath) : compiledPath
        }
        guard compiledPath == base || compiledPath.hasPrefix(base + "/") else { return compiledPath }
        let remainder = compiledPath.dropFirst(base.count)
        if target == "/" { return remainder.isEmpty ? "/" : String(remainder) }
        return target + remainder
    }

    /// The directory three path components above `helperPath`.
    static func root(ofHelperAt helperPath: String) -> String {
        var components = helperPath.split(separator: "/", omittingEmptySubsequences: false)
        for _ in 0..<3 where components.count > 1 { components.removeLast() }
        let joined = components.joined(separator: "/")
        return joined.isEmpty ? "/" : joined
    }

    private static func trimmed(_ path: String) -> String {
        var value = Substring(path)
        while value.count > 1, value.hasSuffix("/") { value = value.dropLast() }
        return String(value)
    }
}
