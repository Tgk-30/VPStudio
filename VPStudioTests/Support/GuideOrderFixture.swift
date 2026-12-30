import Foundation

/// A deliberately reversed release timeline with a fixed publisher route.
/// Same wire shape and file names as the optional full capture directory.
struct GuideOrderFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let directory = self.directory
        func write(_ name: String, _ json: String) throws {
            try Data(json.utf8).write(to: directory.appendingPathComponent(name + ".json"))
        }
        try write("providers-spec", """
            {"franchises":[{"id":"marvel","name":"Marvel","orders":[
              {"id":"release","name":"Release"},{"id":"chronological","name":"Chronological"}]}]}
            """)
        try write("title", """
            {"id":"marvels-agent-carter-2015","title":"Agent Carter","tmdbId":61550,"tmdbType":"tv",
             "kind":"series","franchises":[{"id":"marvel"}]}
            """)
        for release in [false, true] {
            let agent = #""titleId":"marvels-agent-carter-2015","season":1,"title":"Agent Carter","kind":"series""#
            let finale = #""titleId":"finale","title":"Finale","kind":"movie""#
            try write(release ? "marvel-release" : "marvel", """
                {"id":"marvel","continuities":[],"order":{"id":"\(release ? "release" : "chronological")","items":[
                  {"position":1,\(release ? finale : agent)},{"position":2,\(release ? agent : finale)}]},
                 "routes":[{"id":"agent","name":"Agent","kind":"character",
                 "titleIds":["marvels-agent-carter-2015#1","finale"]}]}
                """)
        }
    }

    func close() { try? FileManager.default.removeItem(at: directory) }
}
