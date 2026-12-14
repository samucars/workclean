import Foundation

/// What to measure under one root directory.
struct TreeSpec {
    var root: String
    /// Segment for files outside dependency folders; -1 leaves them out.
    var restSegment: Int32
    /// Segment for the dependency folders found; -1 disables the search.
    var depsSegment: Int32
    /// Count only files nothing else references (package store clean up).
    var orphansOnly = false
}

struct TreeResult {
    /// `node_modules` folders found, outermost only.
    var depsDirs: [String] = []
    /// Newest modification time outside dependency folders (Unix seconds).
    var lastModified = 0
    var files = 0
}

/// Measures many trees at once with a pool of threads sharing one stack of
/// directories, so a single huge tree is spread over every thread too.
/// Symbolic links are sized as the links they are and never followed.
final class TreeWalker {
    private enum Mode: UInt8 {
        /// Outside dependency folders, looking for them.
        case search
        /// Inside a dependency folder: everything is sized as dependencies.
        case deps
        /// Sized with the rest of the tree but never searched: the
        /// `node_modules` found below belong to something installed there.
        case opaque
    }

    private enum Job {
        case walk(tree: Int, path: String, mode: Mode)
        case task(() -> Void)
    }

    /// Folders holding installed software. A `node_modules` inside one is
    /// part of that software, not the dependencies of a project.
    private static let opaqueSuffixes = [".app", ".framework", ".bundle", ".plugin", ".xcframework"]
    private static let opaqueNames: Set<String> = ["site-packages"]

    private let specs: [TreeSpec]
    /// Directories that belong to another tree and must not be entered.
    private let excluded: Set<String>
    private let accountant: Accountant
    private let isCancelled: () -> Bool
    /// Called on a worker thread when the tree at that index is fully measured.
    private let treeDone: (Int) -> Void

    private let condition = NSCondition()
    private var stack: [Job] = []
    private var active = 0
    private var pending: [Int]
    private var results: [TreeResult]

    init(specs: [TreeSpec], excluded: Set<String>, accountant: Accountant,
         isCancelled: @escaping () -> Bool = { false }, treeDone: @escaping (Int) -> Void = { _ in }) {
        self.specs = specs
        self.excluded = excluded
        self.accountant = accountant
        self.isCancelled = isCancelled
        self.treeDone = treeDone
        pending = Array(repeating: 1, count: specs.count)
        results = Array(repeating: TreeResult(), count: specs.count)
    }

    /// Measures every tree and runs `tasks` on the same threads. Blocks until all is done.
    func run(threads: Int, tasks: [() -> Void] = []) -> [TreeResult] {
        stack = tasks.map(Job.task)
        // Reversed so the first tree is the first one taken off the stack.
        for index in specs.indices.reversed() {
            stack.append(.walk(tree: index, path: specs[index].root, mode: .search))
        }
        guard !stack.isEmpty else { return results }
        DispatchQueue.concurrentPerform(iterations: max(1, threads)) { _ in work() }
        return results
    }

    private func work() {
        let reader = BulkDirReader()
        var samples: [SharedSample] = []
        var children: [Job] = []
        var partial = TreeResult()

        condition.lock()
        while true {
            while stack.isEmpty, active > 0 { condition.wait() }
            guard let job = stack.popLast() else { break }
            active += 1
            condition.unlock()

            var finished = -1
            switch job {
            case .task(let body):
                if !isCancelled() { body() }
                condition.lock()
            case .walk(let tree, let path, let mode):
                children.removeAll(keepingCapacity: true)
                partial = TreeResult()
                if !isCancelled() {
                    visit(path, tree: tree, mode: mode, reader: reader, samples: &samples,
                          children: &children, result: &partial)
                }
                if samples.count >= 4096 {
                    accountant.add(samples)
                    samples.removeAll(keepingCapacity: true)
                }
                condition.lock()
                results[tree].files += partial.files
                results[tree].lastModified = max(results[tree].lastModified, partial.lastModified)
                results[tree].depsDirs += partial.depsDirs
                stack.append(contentsOf: children)
                pending[tree] += children.count - 1
                if pending[tree] == 0 { finished = tree }
            }
            active -= 1
            if finished >= 0 {
                condition.unlock()
                // Samples of this tree may still sit in other threads; they
                // are all flushed before `run` returns.
                treeDone(finished)
                condition.lock()
            }
            condition.broadcast()
        }
        condition.broadcast()
        condition.unlock()
        accountant.add(samples)
    }

    /// Reads one directory: sizes its files and lists the directories to visit next.
    private func visit(_ path: String, tree: Int, mode: Mode, reader: BulkDirReader,
                       samples: inout [SharedSample], children: inout [Job], result: inout TreeResult) {
        let spec = specs[tree]
        let segment = mode == .deps ? spec.depsSegment : spec.restSegment
        let holdsStoreContent = spec.orphansOnly && StoreLayout.holdsContent(path, store: spec.root)
        var subdirs: [String] = []
        var hasPackageJSON = false
        var apparent: Int64 = 0
        var exclusive: Int64 = 0
        var newest = 0
        var files = 0

        reader.read(path) { entry in
            // Git's own folder changes on every fetch and clean up, with nobody
            // working in the checkout; what was done there is read from its log.
            if mode != .deps, entry.modified > newest, strcmp(entry.name, ".git") != 0 { newest = entry.modified }
            if entry.isDirectory {
                subdirs.append(String(cString: entry.name))
                return
            }
            files += 1
            if mode == .search, !hasPackageJSON, strcmp(entry.name, "package.json") == 0 {
                hasPackageJSON = true
            }
            guard segment >= 0 else { return }
            let cloned = entry.cloneRefs > 1 && entry.cloneID != 0
            if spec.orphansOnly {
                // Only package contents are ever removed from a store, and only
                // once nothing uses them. Files still shared with a project are
                // recorded without a size of their own: they are freed when the
                // store is cleaned together with every project using them.
                guard holdsStoreContent, !StoreLayout.isIndex(entry) else { return }
                if entry.linkCount == 1, !cloned, entry.cloneRefs != 1 { return }
                if StoreLayout.isOrphan(entry) { apparent += entry.allocated }
            } else {
                apparent += entry.allocated
            }
            if entry.linkCount > 1 {
                // Hard-linked and cloned at once: the data survives until every
                // link and every clone is gone, which cannot be followed
                // cheaply, so it counts for nobody.
                if !cloned {
                    samples.append(SharedSample(key: entry.fileID, refs: entry.linkCount, segment: segment,
                                                bytes: entry.allocated, hardLink: true))
                }
            } else if cloned {
                samples.append(SharedSample(key: entry.cloneID, refs: entry.cloneRefs, segment: segment,
                                            bytes: entry.allocated, hardLink: false))
            } else {
                exclusive += entry.allocated
            }
        }
        result.files = files
        result.lastModified = newest
        if segment >= 0, apparent > 0 {
            accountant.add(segment: segment, apparent: apparent, exclusive: exclusive)
        }

        for name in subdirs {
            let child = path + "/" + name
            if mode == .deps {
                children.append(.walk(tree: tree, path: child, mode: .deps))
                continue
            }
            // A main checkout is only searched for dependency folders, and
            // there are none inside its repository data.
            if name == ".git", spec.restSegment < 0 { continue }
            if excluded.contains(child) { continue }

            var next = mode
            if mode == .search {
                if name == "node_modules" {
                    // Without a package.json beside it nothing says how to
                    // install it again, so it is not offered for cleaning.
                    next = hasPackageJSON && spec.depsSegment >= 0 ? .deps : .opaque
                } else if Self.opaqueNames.contains(name) || Self.opaqueSuffixes.contains(where: name.hasSuffix) {
                    next = .opaque
                }
            }
            if next == .deps { result.depsDirs.append(child) }
            // Nothing to size and nothing to look for in there.
            if next == .opaque, spec.restSegment < 0 { continue }
            children.append(.walk(tree: tree, path: child, mode: next))
        }
    }
}

/// Layout of a content-addressable package store (pnpm): package files live
/// under `files/`, next to index files describing each package.
enum StoreLayout {
    /// Whether `directory` is where the store keeps package contents.
    static func holdsContent(_ directory: String, store: String) -> Bool {
        directory.dropFirst(store.count).split(separator: "/").contains("files")
    }

    /// A content file is an orphan when nothing else on the volume shares
    /// its data: no project was installed from it by clone or link. When the
    /// volume cannot tell (no clone count), nothing is an orphan.
    static func isOrphan(_ entry: BulkEntry) -> Bool {
        !entry.isDirectory && entry.linkCount == 1 && entry.cloneRefs == 1 && !isIndex(entry)
    }

    /// Index files describe a package; they are never shared and never removed.
    static func isIndex(_ entry: BulkEntry) -> Bool {
        let suffix = "-index.json"
        let length = strlen(entry.name)
        return length >= suffix.utf8.count && strcmp(entry.name + (length - suffix.utf8.count), suffix) == 0
    }
}
