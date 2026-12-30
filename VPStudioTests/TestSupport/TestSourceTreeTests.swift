import Foundation
import Testing

/// The checkout-mirror mapping is pure string work: none of these tests read
/// a file, so they run the same whether or not the checkout is readable.
@Suite struct TestSourceTreeTests {
    private let root = "/Volumes/Example/Developer/VPStudio"
    private let file = "/Volumes/Example/Developer/VPStudio/VPStudioTests/Player/PlayerDockFaceTests.swift"

    @Test func withoutTheVariableEveryPathIsReturnedUnchanged() {
        #expect(TestSourceTree.mapped(file, root: root, mirror: nil) == file)
        #expect(TestSourceTree.path(file, environment: [:]) == file)
        let other = ["PATH": "/usr/bin", "VPSTUDIO_TEST_TREE_MIRRORED": "/private/tmp/copy"]
        #expect(TestSourceTree.path(file, environment: other) == file)
        // Same URL as the form it replaces: a file URL for the compiled path.
        let url = TestSourceTree.url(file, environment: [:])
        #expect(url == URL(fileURLWithPath: file, isDirectory: false))
        #expect(url.path == file && !url.hasDirectoryPath)
        #expect(url.deletingLastPathComponent().deletingLastPathComponent().path == root + "/VPStudioTests")
    }

    @Test func anEmptyOrRelativeMirrorIsIgnored() {
        #expect(TestSourceTree.mapped(file, root: root, mirror: "") == file)
        #expect(TestSourceTree.mapped(file, root: root, mirror: "tmp/copy") == file)
        #expect(TestSourceTree.mapped(file, root: root, mirror: "./copy") == file)
    }

    @Test func withTheVariableAPathUnderTheRootMovesUnderTheMirror() {
        let mirror = "/private/tmp/lead/tree"
        let expected = "/private/tmp/lead/tree/VPStudioTests/Player/PlayerDockFaceTests.swift"
        #expect(TestSourceTree.mapped(file, root: root, mirror: mirror) == expected)
        #expect(TestSourceTree.mapped(root, root: root, mirror: mirror) == mirror)
        // url(_:environment:) maps against the root this target was compiled from.
        let compiledFile = TestSourceTree.compiledRoot + "/VPStudioTests/Player/PlayerDockFaceTests.swift"
        let env = [TestSourceTree.environmentKey: mirror]
        let url = TestSourceTree.url(compiledFile, environment: env)
        #expect(url.path == expected && !url.hasDirectoryPath)
        // Callers keep walking up exactly as before, now inside the copy.
        let checkoutRoot = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(checkoutRoot.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift").path
            == mirror + "/VPStudio/Views/Windows/Player/PlayerView.swift")
    }

    @Test func aPathOutsideTheRootIsUnchanged() {
        let mirror = "/private/tmp/lead/tree"
        for outside in ["/Volumes/Example/Developer/VPStudio-QA-Artifacts/review/out.png",
                        "/Volumes/Example/Developer/VPStudioOld/VPStudioTests/A.swift",
                        "/Volumes/Example/Developer", "/private/tmp/other.swift", "relative/VPStudio/A.swift", ""] {
            #expect(TestSourceTree.mapped(outside, root: root, mirror: mirror) == outside, "\(outside)")
        }
    }

    @Test func trailingSlashesOnTheRootAndMirrorAreIgnoredAndOnThePathKept() {
        let expected = "/private/tmp/tree/VPStudioTests/Player/PlayerDockFaceTests.swift"
        for (r, m) in [(root, "/private/tmp/tree"), (root + "/", "/private/tmp/tree/"), (root + "//", "/private/tmp/tree///")] {
            #expect(TestSourceTree.mapped(file, root: r, mirror: m) == expected, "\(r) \(m)")
        }
        #expect(TestSourceTree.mapped(root + "/", root: root, mirror: "/private/tmp/tree/") == "/private/tmp/tree/")
        #expect(TestSourceTree.mapped(root + "/VPStudio/", root: root, mirror: "/private/tmp/tree") == "/private/tmp/tree/VPStudio/")
        let directory = TestSourceTree.url(TestSourceTree.compiledRoot + "/VPStudio/",
                                           environment: [TestSourceTree.environmentKey: "/private/tmp/tree"])
        #expect(directory.hasDirectoryPath && directory.path == "/private/tmp/tree/VPStudio")
    }

    @Test func aMirrorAtTheFileSystemRootKeepsTheRelativePath() {
        #expect(TestSourceTree.mapped(file, root: root, mirror: "/") == "/VPStudioTests/Player/PlayerDockFaceTests.swift")
        #expect(TestSourceTree.mapped(root, root: root, mirror: "/") == "/")
    }

    @Test func theRootIsThreeLevelsAboveTheHelper() {
        #expect(TestSourceTree.root(ofHelperAt: root + "/VPStudioTests/TestSupport/TestSourceTree.swift") == root)
        #expect(TestSourceTree.root(ofHelperAt: "/a/b/c") == "/")
        // The compiled root is the checkout this file was built from.
        let compiled = TestSourceTree.compiledRoot
        #expect(TestSourceTree.mapped(#filePath, root: compiled, mirror: "/m").hasPrefix("/m/VPStudioTests/"))
    }
}
