import Foundation
import ServiceManagement
import WorkCleanCore

/// "Open at login" through `SMAppService`, which needs the app to run from a bundle.
enum LoginItem {
    static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    static var isEnabled: Bool {
        guard isAvailable else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    /// Switches it on or off. Returns what to tell the owner when it did not work.
    static func toggle() -> (title: String, text: String)? {
        guard isAvailable else { return nil }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                return nil
            }
            try service.register()
        } catch {
            return (L("Não foi possível alterar a abertura automática", "Could not change opening at login"),
                    L("O macOS recusou o pedido: \(error.localizedDescription)\n\n"
                        + "O WorkClean não é assinado por um desenvolvedor identificado, e isso às vezes impede o registro. "
                        + "Confira se o app está na pasta Aplicativos, ou adicione-o à mão em "
                        + "Ajustes do Sistema › Geral › Itens de Início.",
                      "macOS refused the request: \(error.localizedDescription)\n\n"
                        + "WorkClean is not signed by an identified developer, and that sometimes prevents registering it. "
                        + "Check that the app is in the Applications folder, or add it by hand in "
                        + "System Settings › General › Login Items."))
        }
        if service.status == .requiresApproval {
            return (L("Falta autorizar nos Ajustes do Sistema", "Needs your approval in System Settings"),
                    L("O macOS registrou o WorkClean, mas só vai abri-lo ao iniciar a sessão depois que você "
                        + "permitir em Ajustes do Sistema › Geral › Itens de Início.",
                      "macOS registered WorkClean, but will only open it at login after you "
                        + "allow it in System Settings › General › Login Items."))
        }
        return nil
    }
}
