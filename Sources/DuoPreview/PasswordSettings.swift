import AppKit
import Observation
import SwiftUI

/// What the Passwords page of Settings is doing.
@MainActor
@Observable
final class PasswordEditor {
    let passwords: Passwords
    var search = ""
    var shown: Set<String> = []
    /// The sign-in being written, and the one it replaces.
    var draft: Login?
    var original: Login?
    var problem: String?

    init(_ passwords: Passwords) { self.passwords = passwords }

    var found: [Login] {
        search.isEmpty ? passwords.logins : passwords.logins.filter { $0.site.localizedStandardContains(search) || $0.username.localizedStandardContains(search) }
    }

    func add() { (draft, original, problem) = (Login(site: "", username: "", password: ""), nil, nil) }
    func edit(_ login: Login) { (draft, original, problem) = (login, login, nil) }

    func save() {
        guard let draft else { return }
        attempt {
            let saved = Login(site: Passwords.site(draft.site), username: draft.username.trimmingCharacters(in: .whitespaces), password: "")
            if saved.id != original?.id, passwords.logins.contains(where: { $0.id == saved.id }) { throw PreviewError("There already is one for \(saved.username) on \(saved.site).") }
            try passwords.save(draft, replacing: original)
            self.draft = nil
        }
    }

    func attempt(_ work: () throws -> Void) {
        problem = nil
        do { try work() } catch { problem = error.localizedDescription }
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct PasswordSettings: View {
    let editor: PasswordEditor

    var body: some View {
        let passwords = editor.passwords
        Form {
            Section {
                Toggle(isOn: Binding(get: { passwords.autofill }, set: { on in editor.attempt { try passwords.setAutofill(on) } })) {
                    Text("AutoFill")
                    Text("Offer saved and strong passwords above the keyboard, and to save new ones.")
                }
            }
            Section {
                if editor.found.isEmpty {
                    Text(editor.search.isEmpty ? "No saved passwords yet." : "Nothing matches “\(editor.search)”.").foregroundStyle(.secondary)
                }
                ForEach(editor.found) { row($0) }
            } header: {
                HStack {
                    Text("Test passwords")
                    Spacer()
                    TextField("Search", text: Binding(get: { editor.search }, set: { editor.search = $0 }), prompt: Text("Search"))
                        .textFieldStyle(.roundedBorder).labelsHidden().frame(width: 150)
                    Button("Add", systemImage: "plus") { editor.add() }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if editor.draft == nil, let problem = editor.problem ?? passwords.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    HStack {
                        Text("Stored as plain text, and agents can read them. Use test accounts only.").foregroundStyle(.secondary)
                        Spacer()
                        if let file = passwords.file, FileManager.default.fileExists(atPath: file.path) {
                            Button("Show File") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 460)
        .sheet(isPresented: Binding(get: { editor.draft != nil }, set: { if !$0 { editor.draft = nil } })) { form }
        .onAppear { passwords.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in passwords.refresh() }
    }

    private func row(_ login: Login) -> some View {
        let open = editor.shown.contains(login.id), name = login.username.isEmpty ? "No user name" : login.username
        return LabeledContent {
            HStack(spacing: 8) {
                Text(open ? login.password : "••••••••").font(.system(size: 12, design: .monospaced)).lineLimit(1).textSelection(.enabled)
                Button(open ? "Hide" : "Show", systemImage: open ? "eye.slash" : "eye") {
                    if open { editor.shown.remove(login.id) } else { editor.shown.insert(login.id) }
                }
                .accessibilityLabel("\(open ? "Hide" : "Show") the password for \(name)")
                Menu {
                    Button("Copy Password") { PasswordEditor.copy(login.password) }
                    Button("Copy User Name") { PasswordEditor.copy(login.username) }
                    Divider()
                    Button("Edit…") { editor.edit(login) }
                    Button("Delete", role: .destructive) { editor.attempt { try editor.passwords.remove([login]) } }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More for \(name)")
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
        } label: {
            Text(name).lineLimit(1)
            Text(login.site).lineLimit(1)
        }
    }

    private var form: some View {
        func field(_ key: WritableKeyPath<Login, String>) -> Binding<String> {
            Binding(get: { editor.draft?[keyPath: key] ?? "" }, set: { editor.draft?[keyPath: key] = $0 })
        }
        return VStack(spacing: 0) {
            Form {
                TextField("Website", text: field(\.site), prompt: Text("localhost:3000"))
                TextField("User name", text: field(\.username), prompt: Text("test@example.com"))
                HStack {
                    TextField("Password", text: field(\.password), prompt: Text("Required")).fontDesign(.monospaced)
                    Button("Generate") { editor.draft?.password = Passwords.strong() }
                }
                if let problem = editor.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { (editor.draft, editor.problem) = (nil, nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { editor.save() }.keyboardShortcut(.defaultAction)
                    .disabled(editor.draft?.site.isEmpty != false || editor.draft?.password.isEmpty != false)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
    }
}
