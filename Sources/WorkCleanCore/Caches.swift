import Foundation

/// A tool cache that can be thrown away: the tool downloads or rebuilds what
/// it needs the next time it runs.
struct CacheSpec {
    var key: String
    var title: String
    /// Locations relative to the home folder; the ones that exist are cleaned together.
    var paths: [String]
    var note: String = "baixado de novo quando preciso"
    /// Cheap to lose, so suggested once it has been idle for a while. False
    /// for caches that need a manual step to come back.
    var suggested = true
    /// Remove only files no project references (content-addressable store).
    var orphansOnly = false

    static let catalog: [CacheSpec] = [
        CacheSpec(key: "npm", title: "npm · cache de downloads", paths: [".npm/_cacache"]),
        CacheSpec(key: "npx", title: "npx · pacotes temporários", paths: [".npm/_npx"]),
        CacheSpec(key: "pnpm-store", title: "pnpm · pacotes órfãos do store",
                  paths: ["Library/pnpm/store", ".local/share/pnpm/store", ".pnpm-store"],
                  note: "arquivos que nenhum projeto usa mais", orphansOnly: true),
        CacheSpec(key: "pnpm-meta", title: "pnpm · cache de metadados", paths: ["Library/Caches/pnpm"]),
        CacheSpec(key: "bun", title: "bun · cache de instalação", paths: [".bun/install/cache"]),
        CacheSpec(key: "yarn", title: "yarn · cache", paths: ["Library/Caches/Yarn", ".yarn/berry/cache"]),
        CacheSpec(key: "uv", title: "uv · cache de pacotes Python", paths: [".cache/uv"]),
        CacheSpec(key: "pip", title: "pip · cache", paths: ["Library/Caches/pip"]),
        CacheSpec(key: "homebrew", title: "Homebrew · downloads", paths: ["Library/Caches/Homebrew"]),
        CacheSpec(key: "node-gyp", title: "node-gyp · headers do Node", paths: ["Library/Caches/node-gyp"]),
        CacheSpec(key: "typescript", title: "TypeScript · tipos automáticos", paths: ["Library/Caches/typescript"]),
        CacheSpec(key: "go-build", title: "Go · cache de build", paths: ["Library/Caches/go-build"]),
        CacheSpec(key: "cocoapods", title: "CocoaPods · cache", paths: ["Library/Caches/CocoaPods"]),
        CacheSpec(key: "gradle", title: "Gradle · cache", paths: [".gradle/caches"]),
        CacheSpec(key: "playwright", title: "Playwright · navegadores baixados", paths: ["Library/Caches/ms-playwright"],
                  note: "exige `playwright install` depois", suggested: false),
        CacheSpec(key: "puppeteer", title: "Puppeteer · navegadores baixados", paths: [".cache/puppeteer"],
                  note: "baixado de novo na próxima instalação", suggested: false),
        CacheSpec(key: "prisma", title: "Prisma · engines baixadas", paths: [".cache/prisma"], suggested: false),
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
