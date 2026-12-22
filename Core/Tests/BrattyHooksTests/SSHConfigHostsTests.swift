import Foundation
import Testing
import BrattyPrivateFile

@Suite struct SSHConfigHostsTests {
    private func home(_ files: [String: String]) throws -> URL {
        let home = TestTemp.dir("sshconfig")
        for (path, text) in files {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return home
    }

    @Test func namesOnlyWithoutPatternsOrDuplicates() throws {
        let h = try home([".ssh/config": """
        # Host commented
        Host web db *.corp ?x !bad   # trailing words
          HostName secret.example
        host=eq
        HOST "quoted" web
        Match host other
          User nobody
        Host -oProxyCommand=x
        """])
        #expect(SSHConfigHosts.hosts(home: h) == ["web", "db", "eq", "quoted"])
    }

    @Test func followsIncludesByGlobAndTildeAndSurvivesCycles() throws {
        let h = try home([
            ".ssh/config": "Include conf.d/*.conf ~/extra\nInclude missing\nHost last\n",
            ".ssh/conf.d/a.conf": "Host a\nInclude config\n",
            ".ssh/conf.d/b.conf": "Host b\nInclude conf.d/b.conf\n",
            "extra": "Host extra\n",
        ])
        #expect(SSHConfigHosts.hosts(home: h) == ["a", "b", "extra", "last"])
    }

    @Test func includeDepthIsCapped() throws {
        let h = try home([".ssh/config": "Host h0\nInclude one\n", ".ssh/one": "Host h1\nInclude two\n", ".ssh/two": "Host h2\n"])
        #expect(SSHConfigHosts.hosts(home: h, maxDepth: 1) == ["h0", "h1"])
    }

    @Test func noConfigNoHosts() throws {
        #expect(SSHConfigHosts.hosts(home: try home([:])) == [])
    }

    @Test(arguments: ["", "-oProxyCommand=x", "-V", "a\nb", "a\u{1b}b", "a\u{202e}b"])
    func rejects(_ host: String) {
        #expect(!SSHConfigHosts.isValidHost(host))
    }

    @Test(arguments: ["web", "user@host.example", "10.0.0.1", "it's"])
    func accepts(_ host: String) {
        #expect(SSHConfigHosts.isValidHost(host))
    }
}
