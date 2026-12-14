import Foundation
import ServiceManagement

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
            return ("Não foi possível alterar a abertura automática",
                    "O macOS recusou o pedido: \(error.localizedDescription)\n\n"
                        + "O WorkClean não é assinado por um desenvolvedor identificado, e isso às vezes impede o registro. "
                        + "Confira se o app está na pasta Aplicativos, ou adicione-o à mão em "
                        + "Ajustes do Sistema › Geral › Itens de Início.")
        }
        if service.status == .requiresApproval {
            return ("Falta autorizar nos Ajustes do Sistema",
                    "O macOS registrou o WorkClean, mas só vai abri-lo ao iniciar a sessão depois que você "
                        + "permitir em Ajustes do Sistema › Geral › Itens de Início.")
        }
        return nil
    }
}
