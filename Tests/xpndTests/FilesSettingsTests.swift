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

    /// What Settings → Files' Add Rule accepts: one extension, with or without its dot, in any case.
    @Test func typedRuleKeys() {
        #expect(FilesSettings.ruleKey(typed: "conf") == "conf")
        #expect(FilesSettings.ruleKey(typed: " .YML ") == "yml")
        #expect(FilesSettings.ruleKey(typed: "") == nil)
        #expect(FilesSettings.ruleKey(typed: ".") == nil)
        #expect(FilesSettings.ruleKey(typed: "tar.gz") == nil) // only "gz" would ever match
        #expect(FilesSettings.ruleKey(typed: "a/b") == nil)
        #expect(FilesSettings.ruleKey(typed: "a b") == nil)
    }

    @Test func editorPrefersRule() {
        let settings = FilesSettings(defaultEditor: "com.microsoft.VSCode", rules: ["conf": "com.barebones.bbedit"])
        #expect(settings.editor(for: "x.conf") == "com.barebones.bbedit")
        #expect(settings.editor(for: "x.yml") == "com.microsoft.VSCode")
        #expect(FilesSettings().editor(for: "x.yml") == nil)
    }

    /// Never the file type's own default app: for a `.command` that is Terminal, which would run it.
    @Test func openingAppFallsBackToPlainTextNeverTheTypesDefault() {
        let textEdit = URL(filePath: "/System/Applications/TextEdit.app")
        let bbedit = URL(filePath: "/Applications/BBEdit.app")
        let installed = ["com.barebones.bbedit": bbedit]
        let plain = FilesSettings()
        #expect(plain.openingApp(chosen: plain.editor(for: "x.command"), installed: { installed[$0] }, plainText: textEdit) == textEdit)
        // A rule whose app is gone falls back to the default editor, then to plain text.
        let ruled = FilesSettings(defaultEditor: "com.barebones.bbedit", rules: ["command": "gone.app"])
        #expect(ruled.openingApp(chosen: ruled.editor(for: "x.command"), installed: { installed[$0] }, plainText: textEdit) == bbedit)
        let gone = FilesSettings(defaultEditor: "gone.too", rules: ["command": "gone.app"])
        #expect(gone.openingApp(chosen: gone.editor(for: "x.command"), installed: { installed[$0] }, plainText: textEdit) == textEdit)
        #expect(plain.openingApp(chosen: nil, installed: { installed[$0] }, plainText: nil) == nil)
    }

    @Test func decodesOldDefaults() throws {
        let settings = try JSONDecoder().decode(FilesSettings.self, from: Data("{}".utf8))
        #expect(settings.enabled)
        #expect(settings.openOnConnect)
        #expect(settings.rules.isEmpty)
        #expect(settings.defaultEditor == nil)
    }
}
