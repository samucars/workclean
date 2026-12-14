import Foundation

/// A tool cache that can be thrown away: the tool downloads or rebuilds what
/// it needs the next time it runs.
struct CacheSpec {
    var key: String
    var title: String
    /// Locations relative to the home folder; the ones that exist are cleaned together.
    var paths: [String]
    var note: String = L("baixado de novo quando preciso", "downloaded again when needed")
    /// Cheap to lose, so suggested once it has been idle for a while. False
    /// for caches that need a manual step to come back.
    var suggested = true
    /// Remove only files no project references (content-addressable store).
    var orphansOnly = false

    static let catalog: [CacheSpec] = [
        CacheSpec(key: "npm", title: L("npm · cache de downloads", "npm · download cache"), paths: [".npm/_cacache"]),
        CacheSpec(key: "npx", title: L("npx · pacotes temporários", "npx · temporary packages"), paths: [".npm/_npx"]),
        CacheSpec(key: "pnpm-store", title: L("pnpm · pacotes órfãos do store", "pnpm · orphaned store packages"),
                  paths: ["Library/pnpm/store", ".local/share/pnpm/store", ".pnpm-store"],
                  note: L("arquivos que nenhum projeto usa mais", "files no project uses any more"), orphansOnly: true),
        CacheSpec(key: "pnpm-meta", title: L("pnpm · cache de metadados", "pnpm · metadata cache"), paths: ["Library/Caches/pnpm"]),
        CacheSpec(key: "bun", title: L("bun · cache de instalação", "bun · install cache"), paths: [".bun/install/cache"]),
        CacheSpec(key: "yarn", title: "yarn · cache", paths: ["Library/Caches/Yarn", ".yarn/berry/cache"]),
        CacheSpec(key: "uv", title: L("uv · cache de pacotes Python", "uv · Python package cache"), paths: [".cache/uv"]),
        CacheSpec(key: "pip", title: "pip · cache", paths: ["Library/Caches/pip"]),
        CacheSpec(key: "homebrew", title: "Homebrew · downloads", paths: ["Library/Caches/Homebrew"]),
        CacheSpec(key: "node-gyp", title: L("node-gyp · headers do Node", "node-gyp · Node headers"), paths: ["Library/Caches/node-gyp"]),
        CacheSpec(key: "typescript", title: L("TypeScript · tipos automáticos", "TypeScript · automatic types"), paths: ["Library/Caches/typescript"]),
        CacheSpec(key: "go-build", title: L("Go · cache de build", "Go · build cache"), paths: ["Library/Caches/go-build"]),
        CacheSpec(key: "cocoapods", title: "CocoaPods · cache", paths: ["Library/Caches/CocoaPods"]),
        CacheSpec(key: "gradle", title: "Gradle · cache", paths: [".gradle/caches"]),
        CacheSpec(key: "playwright", title: L("Playwright · navegadores baixados", "Playwright · downloaded browsers"), paths: ["Library/Caches/ms-playwright"],
                  note: L("exige `playwright install` depois", "needs `playwright install` afterwards"), suggested: false),
        CacheSpec(key: "puppeteer", title: L("Puppeteer · navegadores baixados", "Puppeteer · downloaded browsers"), paths: [".cache/puppeteer"],
                  note: L("baixado de novo na próxima instalação", "downloaded again on the next install"), suggested: false),
        CacheSpec(key: "prisma", title: L("Prisma · engines baixadas", "Prisma · downloaded engines"), paths: [".cache/prisma"], suggested: false),
    ]

    /// Folders of this cache that exist on this machine. A location reached
    /// through a symbolic link is left alone: it may point anywhere.
    func existingPaths(home: String) -> [String] {
        let base = Paths.canonical(home)
        return paths.map { base + "/" + $0 }.filter { Paths.isDirectory($0) && Paths.canonical($0) == $0 }
    }

    static func named(_ key: String) -> CacheSpec? {
        catalog.first { $0.key == key }
    }
}
