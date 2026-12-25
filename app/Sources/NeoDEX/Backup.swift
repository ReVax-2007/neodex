// A copy of your settings in one file, encrypted with a passphrase: the .toml files in
// ~/.config/neodex and what the app remembers (theme, pinned folders, saved commands, SSH
// hosts typed). Not the workspaces or anything in the Keychain.
//
// The file: a header line, a 16-byte salt, then AES-256-GCM (nonce, data, tag) over a
// property list. The key is PBKDF2-SHA256 of the passphrase; header and salt are
// authenticated with the data.

import AppKit
import CommonCrypto
import CryptoKit

enum Backup {
    static let fileExtension = "neodex-backup"
    private static let header = Data("neoDEX settings 1\n".utf8)
    private static let saltSize = 16
    static let folder = URL(fileURLWithPath: NSHomeDirectory() + "/.config/neodex", isDirectory: true)
    private static let keys = ["theme", "terminalOnly", "places", "savedCommands", "sshRecent", "procSort", "filesShowHidden", "filesView"]

    struct Contents {
        var files: [String: Data] = [:]
        var settings: [String: Any] = [:]
    }

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    /// A settings file's plain name: a backup only ever writes these, in that folder.
    private static func isSettingsFile(_ n: String) -> Bool { n.hasSuffix(".toml") && !n.hasPrefix(".") && !n.contains("/") }

    static func collect(from folder: URL = folder, _ defaults: UserDefaults = .standard) throws -> Contents {
        var c = Contents()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for n in names where isSettingsFile(n) { c.files[n] = try Data(contentsOf: folder.appendingPathComponent(n)) }
        for k in keys { if let v = defaults.object(forKey: k) { c.settings[k] = v } }
        return c
    }

    static func seal(_ c: Contents, passphrase: String) throws -> Data {
        let plain = try PropertyListSerialization.data(fromPropertyList: ["files": c.files, "settings": c.settings], format: .binary, options: 0)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(plain, using: key(passphrase, salt), authenticating: header + salt)
        return header + salt + box.combined!
    }

    static func open(_ data: Data, passphrase: String) throws -> Contents {
        guard data.starts(with: header), data.count > header.count + saltSize else { throw Problem("This isn't a neoDEX settings backup.") }
        let rest = Data(data.dropFirst(header.count)), salt = Data(rest.prefix(saltSize))
        guard let box = try? AES.GCM.SealedBox(combined: Data(rest.dropFirst(saltSize))),
              let plain = try? AES.GCM.open(box, using: key(passphrase, salt), authenticating: header + salt)
        else { throw Problem("Wrong passphrase, or the file is damaged.") }
        guard let d = try PropertyListSerialization.propertyList(from: plain, format: nil) as? [String: Any],
              let files = d["files"] as? [String: Data], let settings = d["settings"] as? [String: Any]
        else { throw Problem("The backup doesn't hold any settings.") }
        return Contents(files: files.filter { isSettingsFile($0.key) }, settings: settings.filter { keys.contains($0.key) })
    }

    /// Put the settings back. A file here that differs is kept beside the new one, as
    /// NAME.before-restore (then -2, -3…); settings the backup doesn't have stay as they are.
    static func restore(_ c: Contents, to folder: URL = folder, _ defaults: UserDefaults = .standard) throws {
        let fm = FileManager.default
        if !c.files.isEmpty { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, data) in c.files {
            // Through a link (settings kept in a dotfiles folder), not over it.
            let to = folder.appendingPathComponent(name).resolvingSymlinksInPath()
            if fm.fileExists(atPath: to.path) {
                let old = try Data(contentsOf: to) // unreadable: stop, rather than replace it with no copy
                if old == data { continue }
                var kept = folder.appendingPathComponent(name + ".before-restore"), n = 2
                while fm.fileExists(atPath: kept.path) {
                    kept = folder.appendingPathComponent(name + ".before-restore-\(n)")
                    n += 1
                }
                try old.write(to: kept, options: .withoutOverwriting)
            }
            try data.write(to: to, options: .atomic)
        }
        for (k, v) in c.settings { defaults.set(v, forKey: k) }
    }

    private static func key(_ passphrase: String, _ salt: Data) throws -> SymmetricKey {
        // The same letters can be typed as different bytes (é as one character or two).
        let pass = Array(passphrase.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: 32)
        let r = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pass, pass.count, [UInt8](salt), salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &out, out.count)
        guard r == kCCSuccess else { throw Problem("Couldn't make a key from that passphrase.") }
        return SymmetricKey(data: out)
    }
}

@MainActor
enum BackupDialogs {
    static func save() {
        guard let pass = passphrase("Back up your settings", "Choose a passphrase of at least 8 characters. The backup can't be opened without it, and there's no way to recover it.", new: true) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "neoDEX settings \(Date().formatted(.iso8601.year().month().day())).\(Backup.fileExtension)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Backup.seal(Backup.collect(), passphrase: pass)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { Dialogs.tell("Couldn't back up your settings", error.localizedDescription) }
    }

    /// True once the settings are in place: the app has to reopen to use them.
    static func restore() -> Bool {
        let panel = NSOpenPanel()
        panel.message = "Choose a neoDEX settings backup"
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            let data = try Data(contentsOf: url)
            var again = ""
            while true {
                guard let pass = passphrase("Restore \(url.lastPathComponent)", again + "Enter the passphrase it was saved with.", new: false) else { return false }
                do {
                    let c = try Backup.open(data, passphrase: pass)
                    let a = NSAlert()
                    a.messageText = "Replace your settings with this backup's?"
                    a.informativeText = "Theme, pinned folders, saved commands and recent SSH hosts"
                        + (c.files.isEmpty ? "" : ", and \(c.files.keys.sorted().joined(separator: ", ")) (yours are kept as .before-restore files)")
                        + ". neoDEX then reopens; your shells keep running."
                    a.addButton(withTitle: "Restore")
                    a.addButton(withTitle: "Cancel")
                    guard a.runModal() == .alertFirstButtonReturn else { return false }
                    try Backup.restore(c)
                    return true
                } catch let e as Backup.Problem { again = e.localizedDescription + " " }
            }
        } catch {
            Dialogs.tell("Couldn't restore your settings", error.localizedDescription)
            return false
        }
    }

    private static func passphrase(_ title: String, _ info: String, new: Bool) -> String? {
        var problem = ""
        while true {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = problem + info
            a.addButton(withTitle: "Continue")
            a.addButton(withTitle: "Cancel")
            let fields = (new ? ["Passphrase", "Again"] : ["Passphrase"]).map { label in
                let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
                f.placeholderString = label
                f.setAccessibilityLabel(label)
                f.widthAnchor.constraint(equalToConstant: 300).isActive = true
                return f
            }
            let stack = NSStackView(views: fields)
            stack.orientation = .vertical
            stack.frame.size = stack.fittingSize
            a.accessoryView = stack
            a.window.initialFirstResponder = fields[0]
            guard a.runModal() == .alertFirstButtonReturn else { return nil }
            let p = fields[0].stringValue
            if new, p.count < 8 { problem = "That's shorter than 8 characters. "; continue }
            if new, p != fields[1].stringValue { problem = "The two didn't match. "; continue }
            if p.isEmpty { continue }
            return p
        }
    }
}
