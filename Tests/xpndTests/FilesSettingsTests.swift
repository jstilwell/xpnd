import Foundation
import Testing
@testable import xpnd

struct FilesSettingsTests {
    @Test func ruleKeys() {
        #expect(FilesSettings.ruleKey(for: "nginx.conf") == "conf")
        #expect(FilesSettings.ruleKey(for: "README.MD") == "md")
        #expect(FilesSettings.ruleKey(for: "Dockerfile") == "")
        #expect(FilesSettings.ruleKey(for: ".bashrc") == "")
        #expect(FilesSettings.ruleKey(for: "a.tar.gz") == "gz")
    }

    @Test func editorPrefersRule() {
        let settings = FilesSettings(defaultEditor: "com.microsoft.VSCode", rules: ["conf": "com.barebones.bbedit"])
        #expect(settings.editor(for: "x.conf") == "com.barebones.bbedit")
        #expect(settings.editor(for: "x.yml") == "com.microsoft.VSCode")
        #expect(FilesSettings().editor(for: "x.yml") == nil)
    }

    @Test func decodesOldDefaults() throws {
        let settings = try JSONDecoder().decode(FilesSettings.self, from: Data("{}".utf8))
        #expect(settings.enabled)
        #expect(settings.rules.isEmpty)
        #expect(settings.defaultEditor == nil)
    }
}
