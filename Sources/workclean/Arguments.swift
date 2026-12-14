import Foundation
import WorkCleanCore

enum Command {
    case scan
    case clean
}

struct Options {
    var command = Command.scan
    var paths: [String] = []
    /// Kinds to keep; nil keeps them all.
    var only: Set<ItemKind>?
    var minBytes: Int64?
    /// Minimum time since the last activity, in seconds.
    var olderThan: TimeInterval?
    /// Take every safe item, not only the ones left idle for a while.
    var all = false
    var includeRisky = false
    var yes = false
    var dryRun = false
    var json = false
    var showHelp = false
    var showVersion = false
}

/// A mistake in the command line; the message is shown to the user.
struct UsageError: Error {
    var message: String
}

enum Arguments {
    /// Names accepted by `--only`, and the name each kind is printed with.
    static let kindNames: [(names: [String], kind: ItemKind)] = [
        (["worktrees", "worktree", "wt"], .worktree),
        (["node_modules", "node-modules", "deps", "dependencies"], .dependencies),
        (["caches", "cache"], .cache),
        (["stale", "registros"], .staleRecords),
    ]

    static func name(of kind: ItemKind) -> String {
        switch kind {
        case .worktree: return "worktree"
        case .dependencies: return "node_modules"
        case .cache: return "cache"
        case .staleRecords: return "stale"
        }
    }

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var rest = arguments[...]
        var commandSeen = false
        var onlyOptions = true

        /// The value of an option given as `--name value` or `--name=value`.
        func value(of name: String, inline: String?) throws -> String {
            if let inline { return inline }
            guard let next = rest.popFirst() else { throw UsageError(message: "falta o valor de \(name)") }
            return next
        }

        while let argument = rest.popFirst() {
            guard onlyOptions, argument.hasPrefix("-"), argument != "-" else {
                if !commandSeen, options.paths.isEmpty, argument == "scan" || argument == "clean" {
                    options.command = argument == "clean" ? .clean : .scan
                    commandSeen = true
                } else {
                    options.paths.append(argument)
                }
                continue
            }
            var name = argument
            var inline: String?
            if argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
                name = String(argument[..<equals])
                inline = String(argument[argument.index(after: equals)...])
            }
            switch name {
            case "--":
                onlyOptions = false
            case "-h", "--help":
                options.showHelp = true
            case "-V", "--version":
                options.showVersion = true
            case "-y", "--yes":
                options.yes = true
            case "-n", "--dry-run":
                options.dryRun = true
            case "--json":
                options.json = true
            case "--include-risky":
                options.includeRisky = true
            case "-a", "--all":
                options.all = true
            case "--only":
                var kinds = options.only ?? []
                for token in try value(of: name, inline: inline).split(separator: ",") {
                    let word = token.trimmingCharacters(in: .whitespaces).lowercased()
                    guard let match = kindNames.first(where: { $0.names.contains(word) }) else {
                        throw UsageError(message: "tipo desconhecido em --only: \(word) (use worktrees, node_modules, caches ou stale)")
                    }
                    kinds.insert(match.kind)
                }
                guard !kinds.isEmpty else { throw UsageError(message: "--only precisa de ao menos um tipo") }
                options.only = kinds
            case "--min-size":
                let text = try value(of: name, inline: inline)
                guard let bytes = Fmt.parseBytes(text) else {
                    throw UsageError(message: "tamanho inválido em --min-size: \(text) (exemplos: 500MB, 1.5GB)")
                }
                options.minBytes = bytes
            case "--older-than":
                let text = try value(of: name, inline: inline)
                guard let seconds = parseAge(text) else {
                    throw UsageError(message: "idade inválida em --older-than: \(text) (exemplos: 30d, 2w, 6m, 1y)")
                }
                // No minimum age at all is the same as asking for everything.
                options.olderThan = seconds > 0 ? seconds : nil
                if seconds <= 0 { options.all = true }
            default:
                throw UsageError(message: "opção desconhecida: \(name)")
            }
            if inline != nil, !["--only", "--min-size", "--older-than"].contains(name) {
                throw UsageError(message: "\(name) não recebe valor")
            }
        }
        return options
    }

    /// Parses "30d", "2w", "6m", "1y", "12h" (a bare number means days) into seconds.
    static func parseAge(_ text: String) -> TimeInterval? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        let units: [(Character, Double)] = [("h", 3_600), ("d", 86_400), ("w", 604_800), ("m", 2_592_000), ("y", 31_536_000)]
        var digits = Substring(lower)
        var factor = 86_400.0
        if let last = lower.last, let unit = units.first(where: { $0.0 == last }) {
            digits = lower.dropLast()
            factor = unit.1
        }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let number = Double(digits) else { return nil }
        return number * factor
    }

    static let help = """
    workclean \(WorkClean.version) — encontra e apaga a sujeira que ocupa o disco:
    worktrees do git, pastas node_modules e caches de ferramentas.

    USO
      workclean [scan] [pastas…] [opções]     lista o que pode ser apagado (não altera nada)
      workclean clean [pastas…] [opções]      lista, pede confirmação e apaga

    Sem pastas, usa as raízes da configuração (padrão: a pasta pessoal, ~) e
    inclui os caches de ferramentas. Com pastas, só o que está dentro delas é
    listado, e os caches ficam de fora (a não ser com --only caches).
    Dentro de ~, as pastas Library, Documents, Desktop, Downloads e similares
    não são varridas; para incluí-las, passe o caminho (ex.: workclean scan ~/Documents).

    O QUE O CLEAN APAGA
      Por padrão, só o que é seguro e está parado: itens sem uso há pelo menos
      `staleDays` dias (14, na configuração). Uma worktree usada hoje ou um
      cache em uso diário ficam de fora. No scan, o que o clean apagaria leva um *.
      -a, --all             tudo o que é seguro, mesmo usado há pouco (inclui caches
                            que exigem reinstalação manual, como os navegadores do
                            Playwright e do Puppeteer)
      --older-than <idade>  troca o limite de idade (ex.: 30d, 2w, 6m, 1y);
                            --older-than 0d equivale a --all
      --include-risky       inclui worktrees arriscadas: com arquivos alterados ou
                            não rastreados, ou com commits que não estão em nenhum
                            remoto nem em outra branch. O limite de idade continua
                            valendo. Worktrees trancadas nunca são removidas.
      Remover uma worktree apaga também os arquivos que o git ignora dentro
      dela (ex.: .env).

    FILTROS (scan e clean)
      --only <tipos>        só estes tipos, separados por vírgula:
                            worktrees, node_modules, caches, stale
      --min-size <tam>      só itens que liberam pelo menos isto (ex.: 500MB, 1.5GB)
      --older-than <idade>  só itens parados há pelo menos isto

    LIMPEZA
      -y, --yes             não pede confirmação
      -n, --dry-run         mostra o que seria apagado e não apaga nada
                            Sem terminal interativo e sem --yes, o clean se recusa.

    SAÍDA
      --json                saída em JSON (no clean, exige --yes ou --dry-run)
      -h, --help            esta ajuda
      -V, --version         versão

    O tamanho de cada item é o espaço que apagar só ele libera. "ocupa" é o
    que o Finder mostra; a diferença são arquivos compartilhados (clones e
    hard links de pnpm, bun, uv…), que só somem quando todos os que os usam
    são apagados. "+X compart." é o que o item libera a mais se for apagado
    junto com os outros itens listados que usam os mesmos arquivos; os totais
    já levam isso em conta. A exclusão é permanente: nada vai para a Lixeira.

    Configuração: ~/.config/workclean/config.json
    Códigos de saída: 0 ok · 1 erro ao limpar · 2 uso incorreto · 3 recusado ou cancelado
    """
}
