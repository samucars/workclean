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
            guard let next = rest.popFirst() else { throw UsageError(message: L("falta o valor de ", "missing value for ") + name) }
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
                        throw UsageError(message: L("tipo desconhecido em --only: \(word) (use worktrees, node_modules, caches ou stale)",
                                                               "unknown kind in --only: \(word) (use worktrees, node_modules, caches or stale)"))
                    }
                    kinds.insert(match.kind)
                }
                guard !kinds.isEmpty else { throw UsageError(message: L("--only precisa de ao menos um tipo", "--only needs at least one kind")) }
                options.only = kinds
            case "--min-size":
                let text = try value(of: name, inline: inline)
                guard let bytes = Fmt.parseBytes(text) else {
                    throw UsageError(message: L("tamanho inválido em --min-size: \(text) (exemplos: 500MB, 1.5GB)",
                                                       "invalid size in --min-size: \(text) (examples: 500MB, 1.5GB)"))
                }
                options.minBytes = bytes
            case "--older-than":
                let text = try value(of: name, inline: inline)
                guard let seconds = parseAge(text) else {
                    throw UsageError(message: L("idade inválida em --older-than: \(text) (exemplos: 30d, 2w, 6m, 1y)",
                                                       "invalid age in --older-than: \(text) (examples: 30d, 2w, 6m, 1y)"))
                }
                // No minimum age at all is the same as asking for everything.
                options.olderThan = seconds > 0 ? seconds : nil
                if seconds <= 0 { options.all = true }
            default:
                throw UsageError(message: L("opção desconhecida: ", "unknown option: ") + name)
            }
            if inline != nil, !["--only", "--min-size", "--older-than"].contains(name) {
                throw UsageError(message: L("\(name) não recebe valor", "\(name) takes no value"))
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

    static let help = L(helpPortuguese, helpEnglish)

    private static let helpPortuguese = """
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

    Idioma: segue o do sistema (português ou inglês); WORKCLEAN_LANG=pt|en força um deles.
    Configuração: ~/.config/workclean/config.json
    Códigos de saída: 0 ok · 1 erro ao limpar · 2 uso incorreto · 3 recusado ou cancelado
    """

    private static let helpEnglish = """
    workclean \(WorkClean.version) — finds and deletes the clutter that fills the disk:
    git worktrees, node_modules folders and tool caches.

    USAGE
      workclean [scan] [folders…] [options]    lists what can be deleted (changes nothing)
      workclean clean [folders…] [options]     lists, asks for confirmation and deletes

    Without folders, it uses the roots from the configuration (default: the home
    folder, ~) and includes the tool caches. With folders, only what is inside
    them is listed, and the caches are left out (unless --only caches is given).
    Inside ~, the Library, Documents, Desktop, Downloads and similar folders are
    not searched; to include them, pass the path (e.g. workclean scan ~/Documents).

    WHAT CLEAN DELETES
      By default, only what is safe and idle: items unused for at least
      `staleDays` days (14, in the configuration). A worktree used today or a
      cache in daily use is left out. In scan, what clean would delete has a *.
      -a, --all             everything that is safe, even if used recently (includes
                            caches that need a manual reinstall, such as the
                            Playwright and Puppeteer browsers)
      --older-than <age>    changes the age limit (e.g. 30d, 2w, 6m, 1y);
                            --older-than 0d is the same as --all
      --include-risky       includes risky worktrees: with changed or untracked
                            files, or with commits that are on no remote and on
                            no other branch. The age limit still applies.
                            Locked worktrees are never removed.
      Removing a worktree also deletes the files git ignores inside it
      (e.g. .env).

    FILTERS (scan and clean)
      --only <kinds>        only these kinds, separated by commas:
                            worktrees, node_modules, caches, stale
      --min-size <size>     only items that free at least this much (e.g. 500MB, 1.5GB)
      --older-than <age>    only items idle for at least this long

    CLEANING
      -y, --yes             does not ask for confirmation
      -n, --dry-run         shows what would be deleted and deletes nothing
                            Without an interactive terminal and without --yes,
                            clean refuses to run.

    OUTPUT
      --json                JSON output (with clean, needs --yes or --dry-run)
      -h, --help            this help
      -V, --version         version

    The size of each item is the space deleting it alone frees. "uses" is what
    Finder shows; the difference is shared files (clones and hard links from
    pnpm, bun, uv…), which only go away when everything using them is deleted.
    "+X shared" is what the item frees in addition when deleted together with
    the other listed items that use the same files; the totals already account
    for it. Deletion is permanent: nothing goes to the Trash.

    Language: follows the system (Portuguese or English); WORKCLEAN_LANG=pt|en overrides it.
    Configuration: ~/.config/workclean/config.json
    Exit codes: 0 ok · 1 error while cleaning · 2 incorrect usage · 3 refused or cancelled
    """
}
