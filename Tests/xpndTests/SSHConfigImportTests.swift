import Foundation
import Testing
@testable import xpnd

@Suite struct SSHConfigImportTests {
    private func connections(_ text: String) -> [Connection] { SSHConfigImport.parse(text).library.allConnections }

    @Test func parsesAHostBlockIntoOneFolder() throws {
        let result = SSHConfigImport.parse("""
        # work
        Host web

          HostName 10.0.0.5
          User deploy
          Port 2222
        """)
        #expect(result.library.folders.map(\.name) == ["SSH config"])
        let c = try #require(result.library.allConnections.first)
        #expect(c.name == "web" && c.type == .ssh && c.host == "10.0.0.5" && c.username == "deploy" && c.port == 2222)
        #expect(result.notes.isEmpty)
    }

    @Test func theAliasIsTheHostWithoutAHostName() throws {
        #expect(try #require(connections("Host db.internal\n").first).host == "db.internal")
    }

    @Test func skipsWildcardHostsWithANote() {
        let result = SSHConfigImport.parse("Host *\n  User all\nHost *.example !x\nHost a b*\n  User me\n")
        #expect(result.library.allConnections.map(\.name) == ["a"])
        #expect(result.library.allConnections.first?.username == "me")
        #expect(result.notes == ["Skipped 2 Host entries that are patterns (*, ? or !)."])
    }

    @Test func firstValueWins() {
        #expect(connections("Host a\n  User one\n  User two\n").first?.username == "one")
    }

    @Test func equalsSignsQuotesAndCase() throws {
        let c = try #require(connections("host a\n  HostName=\"10.0.0.9\"\n  USER = me\n  port=22\n").first)
        #expect(c.host == "10.0.0.9" && c.username == "me" && c.port == 22)
    }

    @Test func ignoresIncludeAndMatchWithNotes() {
        let result = SSHConfigImport.parse("Include ~/.ssh/more\nHost a\nMatch host b\n  User x\nHost c\n")
        #expect(result.library.allConnections.map(\.name) == ["a", "c"])
        #expect(result.library.allConnections.allSatisfy { $0.username == nil })
        #expect(result.notes == ["Include lines were ignored.", "Match blocks were ignored."])
    }

    @Test func identityFileBecomesAQuotedOption() throws {
        let c = try #require(connections("Host a\n  IdentityFile \"~/.ssh/my key\"\n").first)
        #expect(try ShellQuote.split(c.sshOptions) == ["-i", "~/.ssh/my key"])
    }

    /// ssh tries every IdentityFile a host lists, where other options keep the first.
    @Test func everyIdentityFileIsKept() throws {
        let c = try #require(connections("Host a\n  IdentityFile ~/.ssh/old\n  IdentityFile ~/.ssh/new\n").first)
        #expect(try ShellQuote.split(c.sshOptions) == ["-i", "~/.ssh/old", "-i", "~/.ssh/new"])
    }

    /// `ssh -i none` and `-i %d/key` warn and use the default keys instead (checked with `ssh -G`).
    @Test(arguments: ["none", "%d/.ssh/key"])
    func anIdentityFileOnlyTheConfigCanSayKeepsTheAlias(file: String) throws {
        let result = SSHConfigImport.parse("Host a\n  HostName 10.0.0.5\n  IdentityFile \(file)\n")
        let c = try #require(result.library.allConnections.first)
        #expect(c.host == "a" && c.sshOptions.isEmpty)
        #expect(result.notes == ["a connects as “a”, so ssh also reads its IdentityFile from ~/.ssh/config."])
    }

    /// `ssh 10.0.0.5` would take the bastion from `Host *`, which this host turns off for itself.
    @Test func noJumpUnderAGeneralJumpKeepsTheAlias() throws {
        let result = SSHConfigImport.parse("Host web\n  HostName 10.0.0.5\n  ProxyJump none\nHost *\n  ProxyJump bastion\n")
        #expect(try #require(result.library.allConnections.first).host == "web")
        #expect(result.notes.contains("web connects as “web”, so ssh applies the same Host entries to it as before."))
        #expect(connections("Host web\n  HostName 10.0.0.5\n  ProxyJump none\n").first?.host == "10.0.0.5")
    }

    /// `ssh web` never reads `Host 10.*`, but `ssh 10.0.0.5` would log in as root.
    @Test func aPatternThatCoversOnlyTheAddressKeepsTheAlias() throws {
        #expect(connections("Host web\n  HostName 10.0.0.5\nHost 10.*\n  User root\n").first?.host == "web")
    }

    @Test func proxyJumpBecomesATextJumpHost() {
        let list = connections("Host a\n  ProxyJump bastion\nHost b\n  ProxyJump none\n")
        #expect(list.first?.jumpHost == .text("bastion"))
        #expect(list.last?.jumpHost == nil)
    }

    @Test func aBadPortIsDroppedWithANote() {
        let result = SSHConfigImport.parse("Host a\n  Port ssh\n")
        #expect(result.library.allConnections.first?.port == nil)
        #expect(result.notes == ["Skipped Port “ssh” for a: it isn't a port number."])
    }

    @Test func controlCharactersAreDropped() {
        let result = SSHConfigImport.parse("Host a\n  User me\u{1b}[2J\n")
        #expect(result.library.allConnections.first?.username == nil)
        #expect(result.notes == ["Skipped a User for a: it has a control character."])
    }

    @Test func nothingToImport() {
        #expect(SSHConfigImport.parse("# only comments\n").library.allConnections.isEmpty)
    }

    /// Imported by address before, by alias now (another entry covers the address), or the other way round.
    @Test func hostsImportedAnEarlierWayAreSkipped() {
        let config = "Host web\n  HostName 10.0.0.5\nHost 10.*\n  User ops\nHost db\n  HostName db.example\n"
        let existing = ConnectionLibrary(folders: [ConnectionFolder(name: "prod", connections: [
            Connection(name: "web", host: "10.0.0.5"), Connection(name: "db", host: "db")])])
        let result = SSHConfigImport.parse(config, existing: existing)
        #expect(result.library.allConnections.isEmpty)
        #expect(result.notes.contains("Skipped 2 hosts already in your connections."))
    }

    @Test func hostsAlreadyThereAreSkipped() {
        let existing = ConnectionLibrary(folders: [ConnectionFolder(name: "prod", connections: [Connection(name: "web", host: "10.0.0.5")])])
        let result = SSHConfigImport.parse("Host web\n  HostName 10.0.0.5\nHost db\n", existing: existing)
        #expect(result.library.allConnections.map(\.name) == ["db"])
        #expect(result.notes == ["Skipped 1 host already in your connections."])
    }

    @Test func aHostWithOptionsXpndDoesntMapConnectsByItsAlias() throws {
        let result = SSHConfigImport.parse("""
        Host prod
          HostName 10.0.0.5
          ProxyCommand cloudflared access ssh --hostname %h
          LocalForward 8080 localhost:80
          ForwardAgent yes
          ProxyCommand second
        """)
        let c = try #require(result.library.allConnections.first)
        #expect(c.host == "prod")
        #expect(result.notes == ["prod connects as “prod”, so ssh also reads its ProxyCommand, LocalForward and ForwardAgent from ~/.ssh/config."])
    }

    /// `ssh 10.1.2.3` wouldn't match `prod-*`, so its User and ProxyJump would be lost.
    @Test func aPatternThatCoversTheAliasKeepsTheAlias() throws {
        let result = SSHConfigImport.parse("""
        Host prod-* !prod-db
          User deploy
          ProxyJump bastion
        Host *
          AddKeysToAgent yes
        Host prod-web
          HostName 10.1.2.3
        Host prod-db
          HostName 10.1.2.4
        """)
        let hosts = result.library.allConnections.map(\.host)
        #expect(hosts == ["prod-web", "10.1.2.4"]) // `Host *` covers the address too; `!prod-db` leaves it out
        #expect(result.notes.contains("prod-web connects as “prod-web”, so ssh applies the same Host entries to it as before."))
    }

    /// `ssh db.corp` logs in as admin: the pattern shares its line with a name, and still counts.
    @Test func aPatternBesideANameStillCoversOtherHosts() throws {
        let result = SSHConfigImport.parse("""
        Host bastion *.corp
          User admin
        Host db.corp
          HostName 10.0.0.9
        """)
        #expect(result.library.allConnections.map(\.host) == ["bastion", "db.corp"])
        #expect(result.library.allConnections.first?.username == "admin")
    }

    @Test func everyNameOnAHostLineIsAConnection() {
        let c = connections("Host web1 web2\n  User deploy\n")
        #expect(c.map(\.name) == ["web1", "web2"] && c.allSatisfy { $0.username == "deploy" && $0.host == $0.name })
    }

    /// ssh reads every block that names the host, so the one connection goes by its alias.
    @Test func aNameOnTwoHostLinesIsOneConnection() {
        let c = connections("Host web\n  HostName 10.0.0.1\nHost web\n  User deploy\n")
        #expect(c.map(\.name) == ["web"] && c.first?.host == "web")
    }

    @Test func trailingCommentsAreDropped() throws {
        let c = try #require(connections("Host web # prod\n  HostName 10.0.0.5 # office\n  Port 2222 # alt\n  User \"a#b\"\n").first)
        #expect(c.name == "web" && c.host == "10.0.0.5" && c.port == 2222 && c.username == "a#b")
    }

    @Test func aHostNameWithTokensKeepsTheAlias() throws {
        let result = SSHConfigImport.parse("""
        Host web
          HostName %h.example.com
        """)
        #expect(try #require(result.library.allConnections.first).host == "web")
        #expect(result.notes == ["web connects as “web”, so ssh expands the % in its HostName."])
    }
}
