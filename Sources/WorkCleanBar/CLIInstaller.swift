import Foundation
import WorkCleanCore

/// Puts the `workclean` command bundled with the app on the PATH, as a symbolic link.
enum CLIInstaller {
    /// The command line tool shipped inside the app bundle, beside the app's executable.
    static var bundledTool: String? {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let tool = folder.appendingPathComponent("workclean").path
        return FileManager.default.isExecutableFile(atPath: tool) ? tool : nil
    }

    /// The PATH of the owner's login shell: an app started from the Finder only sees the system's.
    static func shellPath() -> [String] {
        let fallback = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let marker = "__WORKCLEAN_PATH__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '%s%s%s' \(marker) \"$PATH\" \(marker)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return fallback }
        // A shell that hangs on its start-up files must not hang the app.
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: killer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        let parts = String(decoding: data, as: UTF8.self).components(separatedBy: marker)
        guard parts.count >= 3, !parts[1].isEmpty else { return fallback }
        return parts[1].split(separator: ":").map(String.init)
    }

    /// Picks a folder that needs no administrator password, preferring one
    /// already on the PATH, and links the tool there.
    /// - Parameter directory: fixed destination (`WORKCLEAN_CLI_DIR`, used by tests).
    static func install(into directory: String? = ProcessInfo.processInfo.environment["WORKCLEAN_CLI_DIR"],
                        path: [String]? = nil) -> (title: String, text: String, ok: Bool) {
        let failed = L("Não foi possível instalar o comando", "Could not install the command")
        guard let tool = bundledTool else {
            return (failed, L("O comando workclean não está dentro deste app.", "The workclean command is not inside this app."), false)
        }
        // A link into the disk image would break as soon as the image is ejected.
        let readOnly = (try? URL(fileURLWithPath: tool).resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly
        if tool.hasPrefix("/Volumes/") || readOnly == true {
            return (failed, L("O WorkClean está rodando direto da imagem de disco. Arraste-o para a pasta "
                                + "Aplicativos, abra-o de lá e tente de novo.",
                              "WorkClean is running straight from the disk image. Drag it to the Applications "
                                + "folder, open it from there and try again."), false)
        }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let onPath = Set((path ?? shellPath()).map { ($0 as NSString).standardizingPath })
        // Folders of the owner first; the shared ones only when they can be written without sudo.
        let candidates = [home + "/.local/bin", home + "/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let target = directory.map { ($0 as NSString).expandingTildeInPath }
            ?? candidates.first { onPath.contains($0) && fm.isWritableFile(atPath: $0) }
            ?? candidates[0]

        do {
            try fm.createDirectory(atPath: target, withIntermediateDirectories: true)
        } catch {
            return (failed, L("Não deu para criar ", "Could not create ") + "\(Fmt.tilde(target)): \(error.localizedDescription)", false)
        }
        let link = target + "/workclean"
        if let existing = try? fm.attributesOfItem(atPath: link) {
            // Only ever replace a link, never somebody's file.
            guard existing[.type] as? FileAttributeType == .typeSymbolicLink else {
                return (failed, L("Já existe um arquivo em \(Fmt.tilde(link)) que não é um atalho. "
                                    + "Ele não foi alterado; remova-o ou renomeie-o e tente de novo.",
                                  "There is already a file at \(Fmt.tilde(link)) that is not a link. "
                                    + "It was left alone; remove or rename it and try again."), false)
            }
            try? fm.removeItem(atPath: link)
        }
        do {
            try fm.createSymbolicLink(atPath: link, withDestinationPath: tool)
        } catch {
            return (failed, L("Não deu para criar o atalho em ", "Could not create the link at ") + "\(Fmt.tilde(link)): \(error.localizedDescription)", false)
        }

        var text = L("Atalho criado em \(Fmt.tilde(link)), apontando para o comando dentro do app.\n\n",
                     "Link created at \(Fmt.tilde(link)), pointing to the command inside the app.\n\n")
        if onPath.contains(target) {
            text += L("Essa pasta já está no seu PATH: abra uma janela nova do Terminal e rode “workclean --help”.",
                      "That folder is already on your PATH: open a new Terminal window and run “workclean --help”.")
        } else {
            text += L("Essa pasta ainda não está no seu PATH. Acrescente esta linha ao ~/.zshrc e abra uma janela nova do Terminal:\n\n",
                      "That folder is not on your PATH yet. Add this line to ~/.zshrc and open a new Terminal window:\n\n")
                + "export PATH=\"\(target.hasPrefix(home) ? "$HOME" + target.dropFirst(home.count) : target):$PATH\""
        }
        text += L("\n\nSe você mover ou apagar o app, o atalho deixa de funcionar; instale de novo por este menu.",
                  "\n\nIf you move or delete the app, the link stops working; install it again from this menu.")
        return (L("Comando “workclean” instalado", "“workclean” command installed"), text, true)
    }
}
