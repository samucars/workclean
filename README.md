<p align="center">
  <img src="assets/AppIcon-1024.png" alt="WorkClean icon" width="128" height="128">
</p>

# WorkClean

WorkClean finds and deletes the development clutter that fills up a Mac's
disk: forgotten git worktrees, `node_modules` folders and package manager
caches. It shows how much space each item really frees and deletes only what
you choose.

There are two ways to use it. Both share the same core and the same safety
rules:

- **WorkClean.app**: a menu bar app. It scans the disk from time to time and
  shows how much can be freed.
- **`workclean`**: the same tool as a Terminal command.

WorkClean is written in Swift and uses AppKit only, with no third-party
dependencies. It needs macOS 13 or later on Apple Silicon.

The app and the command speak English or Portuguese: Portuguese when the
system's preferred language is Portuguese, English otherwise. Below, labels
are quoted in English, with the Portuguese label in parentheses.

## Contents

- [Install](#install)
- [The menu bar app](#the-menu-bar-app)
- [The `workclean` command](#the-workclean-command)
- [What counts as clutter](#what-counts-as-clutter)
- [Safety rules](#safety-rules)
- [Configuration](#configuration)
- [Environment variables](#environment-variables)
- [Building from source](#building-from-source)
- [Contributing](#contributing)

## Install

### From a release

Download `WorkClean-<version>.dmg` from the
[latest release](https://github.com/samucars/workclean/releases/latest).
Each release also has a `.sha256` file; to check the download:
`shasum -a 256 -c WorkClean-<version>.dmg.sha256`.

1. Open `WorkClean-<version>.dmg` and drag **WorkClean** to **Applications**.
2. Open WorkClean from the Applications folder. It has no Dock icon; it
   appears in the menu bar.
3. To get the Terminal command too, click the icon, then **…** ›
   **Install the “workclean” command in Terminal…** (Instalar o comando
   “workclean” no Terminal…). The app puts a symbolic link in a folder that needs
   no password: one already on your `PATH` if there is one, otherwise
   `~/.local/bin`. It tells you where the link went, and what to do if that
   folder isn't on your `PATH`.
4. Optional: **…** › **Open at login** (Abrir ao iniciar a sessão).

### Gatekeeper warning

Release builds are signed ad hoc: there is no Developer ID and no
notarization yet. The first time you open the app on a Mac other than the
one that built it, macOS says that **WorkClean can't be opened because Apple
cannot check it for malicious software**. To open it anyway, try to open it
once, then go to **System Settings › Privacy & Security**, scroll to the
notice about WorkClean and click **Open Anyway**. Or, in the Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/WorkClean.app
```

### From source

See [Building from source](#building-from-source).

## The menu bar app

- The number next to the icon is **everything that can be freed without
  risk** (for example “42 GB”). Below 1 GB, only the icon shows. While a
  scan runs, the icon turns into two arrows in a circle.
- A click opens the window. At the top, a bar shows the disk: purple for what
  can be freed without risk, grey for the rest of the used space, light for
  free space.
- The list below is grouped by repository, then “Projects without git”
  (Projetos sem git) and “Tool caches” (Caches de ferramentas). Items are sorted
  largest first and show their size and age. Right-clicking the menu bar
  icon, or the **…** button, opens the menu: scan now, open at login, install the command, open
  the configuration file, quit.
- Only **suggested** items start checked: risk-free items that have been idle
  for `staleDays` days (14 by default). That is why the selected total at the
  bottom is usually smaller than the number in the menu bar. The **Suggested**
  (Sugeridos), **All safe** (Tudo sem risco) and **None** (Nada) buttons
  change the whole selection at once. Each group also has its own checkbox.
- **Risky** worktrees show an orange triangle and say why they are risky.
  They never start checked, and checking one asks for confirmation first.
  **Locked** worktrees show a padlock and can't be checked.
- **Clean…** (Limpar…) always asks before deleting. It says how many items
  will go, how much space they free, and that the deletion is permanent. If
  worktrees are included, it also warns that files git ignores inside them
  (`.env`, builds) go too. Afterwards it shows what was freed, the free space
  before and after, and anything that couldn't be deleted, with the reason.
- Click the magnifier on a row, or double-click the row, to show the folder in
  Finder. Right-click a row to copy its path.
- Keyboard: Esc closes a prompt or the window, ⌘W closes the window, ⌘R
  scans, ⌘Q quits.
- The scan repeats on its own every `scanIntervalHours` hours (6 by default;
  0 turns it off). At launch, the app shows the last saved scan right away,
  with its age.
- The window follows the system's light or dark appearance, and has its own
  colours for **Increase Contrast** (System Settings › Accessibility ›
  Display).

### How it stays light

WorkClean is meant to sit in the menu bar all day without being noticed:

- Scanning and cleaning run in a helper process that exits when it's done.
  Scanning reads millions of files, and that memory goes away with the
  helper.
- The window and its list exist only while the window is open. Nothing about
  them stays in memory after it closes.
- The only timer is the one that schedules the next scan.
- The interface is drawn with AppKit and Core Graphics directly. The logo and
  menu bar icon are drawn from code, so the app ships no image files apart
  from its icon.

Before deleting anything, the helper **scans the chosen items again**.
Anything that changed since the scan you saw is left out and reported in the
result, such as a worktree that gained changes or a folder that disappeared.

## The `workclean` command

```
workclean [scan] [folders…] [options]     list what can be deleted (changes nothing)
workclean clean [folders…] [options]      list, ask for confirmation and delete
```

With no folders, the command scans the roots from the configuration (by
default your home folder, `~`) and includes caches. With folders, it lists
only what is inside them and leaves caches out, unless you pass
`--only caches`.

By default, `clean` deletes only items that are safe and have been idle for
`staleDays` days. `scan` marks those items with a `*`.

| Option | Effect |
| --- | --- |
| `-a`, `--all` | everything safe, even if used recently |
| `--older-than <age>` | changes the age threshold (`30d`, `2w`, `6m`, `1y`) |
| `--include-risky` | includes risky worktrees (never locked ones) |
| `--only <kinds>` | only these kinds: `worktrees`, `node_modules`, `caches`, `stale` |
| `--min-size <size>` | only items that free at least this much (`500MB`, `1.5GB`) |
| `-n`, `--dry-run` | shows what would be deleted, deletes nothing |
| `-y`, `--yes` | doesn't ask for confirmation |
| `--json` | JSON output (with `clean`, needs `--yes` or `--dry-run`) |

Examples:

```sh
workclean                          # what there is to clean
workclean clean --dry-run          # what clean would delete
workclean clean                    # deletes the suggested items, after asking
workclean clean --all --only node_modules,caches
workclean scan ~/projects --min-size 500MB
```

`workclean --help` has the full text. Exit codes: 0 ok, 1 error while
cleaning, 2 incorrect usage, 3 refused or cancelled.

## What counts as clutter

| Kind | What it is | What cleaning does |
| --- | --- | --- |
| Worktree | a linked git worktree (`git worktree add`) | `git worktree remove`: the folder goes, the branch stays |
| `node_modules` | dependencies of a checkout, a worktree, or a non-git project with a `package.json` | deletes the folder; `npm install` brings it back |
| Deleted worktree record | git still lists a worktree whose folder is gone | cleans up git's list only |
| Cache | npm, npx, pnpm (only orphaned packages in the store), bun, yarn, uv, pip, Homebrew, node-gyp, TypeScript, Go, CocoaPods, Gradle, Playwright, Puppeteer, Prisma | deletes it; the tool downloads again when needed |

What WorkClean **never touches**: a repository's main checkout (only its
`node_modules`), project code, branches, and anything outside the scanned
folders. Inside `~`, it skips `Library`, `Documents`, `Desktop`, `Downloads`,
`Movies`, `Music`, `Pictures`, `Public`, `Applications` and hidden folders,
unless one of them is a configured root. Worktrees kept in hidden folders are
still found through the repository they belong to.

Sizes are what deleting an item **actually** frees. Package managers such as
pnpm, bun and uv don't copy packages: they clone or hard-link them. Twenty
worktrees may each “take up” 1 GB in Finder and free almost nothing one at a
time. WorkClean's totals account for this.

## Safety rules

- Nothing is deleted unless you ask. Deletion is **permanent**: nothing goes
  to the Trash.
- Only items from a scan can be deleted, and each one is checked again right
  before it is deleted.
- A worktree is **risky** if it has modified or untracked files, commits
  that aren't on any remote or other branch, submodules, or a state git
  can't report. Risky worktrees are never suggested. They are removed only
  when you ask explicitly: `--include-risky` in the command, or check and
  confirm in the app.
- A **locked** worktree (`git worktree lock`) is never removed.
- Removing a worktree also deletes the files git ignores inside it (`.env`,
  builds). The app warns about this before deleting.
- A `node_modules` folder is deleted only if there is a `package.json` next to
  it. Only caches in the list above are deleted. No path reached through a
  symbolic link is deleted.

## Configuration

`~/.config/workclean/config.json` (every key is optional):

```json
{
  "roots": ["~"],
  "exclude": [],
  "maxDepth": 6,
  "staleDays": 14,
  "caches": true,
  "minBytes": 5000000,
  "scanIntervalHours": 6
}
```

The app saves the last scan to
`~/Library/Application Support/WorkClean/last-scan.json`.

## Environment variables

None of these are needed for normal use.

| Variable | Read by | What it does |
| --- | --- | --- |
| `WORKCLEAN_CONFIG` | app | Path to a configuration file to use instead of `~/.config/workclean/config.json`. The app also saves its last scan next to that file. Useful for testing against a fixture. |
| `WORKCLEAN_SELFTEST` | app | Output folder for an automated run of the app. When set, the app performs the steps in `WORKCLEAN_SELFTEST_STEPS` and saves screenshots, memory readings and the window's state as JSON there. |
| `WORKCLEAN_SELFTEST_STEPS` | app | The steps for that run, separated by `;`, for example `scan;wait;open;shot:list;quit`. All steps are listed at the top of `Sources/WorkCleanBar/SelfTest.swift`. |
| `WORKCLEAN_LANG` | app and command | `pt` or `en`: the language to use instead of the system's. The tests set it to get predictable output. |
| `WORKCLEAN_CLI_DIR` | app | Folder where “install the command” puts the `workclean` link, instead of choosing one. Used by tests. |
| `CA_ACCEL_BACKING` | macOS (Core Animation) | Set to `0` by the app itself; you don't need to set it. See below. |

### `CA_ACCEL_BACKING`

The app sets `CA_ACCEL_BACKING=0` in `Sources/WorkCleanBar/main.swift`,
before AppKit starts. This makes Core Animation draw the window's contents on
the CPU instead of the GPU.

Without it, the first large redraw of the window (for example, opening a
confirmation screen) makes Core Animation create a Metal context. That costs
tens of megabytes for about a second, and part of it stays allocated after
the window closes. A window this size draws well within a frame on the CPU,
so it gains nothing from the GPU.

Things to know:

- **Apple does not document this variable.** A future macOS could ignore it.
  If that happens, nothing breaks: the app just uses more memory for a moment
  while those screens draw.
- The app sets it only if it isn't set already, so a value given at launch
  takes precedence. That lets you compare both ways of drawing.
- It applies only to the app's own process. It doesn't change anything else
  on the system, and the `workclean` command doesn't use it.

## Building from source

You only need Apple's Command Line Tools (`xcode-select --install`). Xcode
isn't required.

```sh
git clone https://github.com/samucars/workclean.git
cd workclean
./scripts/build-app.sh    # build/WorkClean.app, with the workclean command inside
./scripts/make-dmg.sh     # build/WorkClean-<version>.dmg
./scripts/test.sh         # core and command tests
swift build -c release --product workclean   # the command only
```

The app icon is generated from `assets/AppIcon-1024.png` by
`scripts/make-icon.swift` during `build-app.sh`.

### Project layout

| Path | What's there |
| --- | --- |
| `Sources/WorkCleanCore` | scanning, size accounting, git handling and cleaning, shared by the app and the command |
| `Sources/workclean` | the Terminal command |
| `Sources/WorkCleanBar` | the menu bar app: window, list, colours (`Theme.swift`), logo (`BrandMark.swift`), helper process and self-test |
| `Tests/WorkCleanCoreTests` | tests for the core and the command, with fixtures |
| `scripts` | build, packaging, icon and fixture scripts |
| `assets` | the source image for the app icon and the GitHub social preview |

### Testing the app safely

`scripts/make-fixture.sh` creates a fake repository in the temporary folder.
It has clean, dirty, unpushed and locked worktrees, `node_modules` folders and
a non-git project. The script prints the path of a configuration file that
points at it. Run the app with that file to try everything without touching
your real data:

```sh
cfg=$(./scripts/make-fixture.sh)
WORKCLEAN_CONFIG="$cfg" build/WorkClean.app/Contents/MacOS/WorkCleanBar
```

To drive the window without clicking, add `WORKCLEAN_SELFTEST` and
`WORKCLEAN_SELFTEST_STEPS` (see [Environment variables](#environment-variables)).
In that mode, the app refuses to confirm a cleanup unless the configuration
points only at the temporary folder and has caches turned off, so a test can
never delete real data.

## Contributing

Bug reports, ideas and pull requests are welcome.

- **Reporting a bug:** open an issue with your macOS version, what you
  expected and what happened. For a wrong size or a missed or unexpected
  item, the output of `workclean scan --json` for that folder helps a lot.
  Check it for private paths before you post it.
- **Before a pull request:** run `./scripts/test.sh` and make sure
  `./scripts/build-app.sh` succeeds. For changes to the window, try them
  against the fixture above in light mode, dark mode and with Increase
  Contrast.
- **Safety first:** any change to what can be deleted needs a test in
  `Tests/WorkCleanCoreTests` that shows both the case that is deleted and the
  case that is kept.
- **Keep it light:** WorkClean has no third-party dependencies and the app
  uses AppKit only. Please keep it that way. If a change adds anything that
  lives while the window is closed, explain why in the pull request.
- **Interface text** comes in Portuguese and English and uses sentence case.
  Write every new text in both, side by side, with `L("português", "English")`
  (`Sources/WorkCleanCore/Localization.swift`). Keep labels short and say
  plainly what will happen.

Every pull request runs the tests and builds the app on GitHub Actions, and
merges by itself once they pass (auto-merge). Give it a title such as
`feat: …` or `fix: …`: see [Releasing](#releasing).
Dependabot keeps the workflow actions up to date.

### Releasing

Releases are automatic. Changes reach `main` through pull requests that are
squash-merged, so each PR title becomes one commit on `main`, and that title
decides the release:

| PR title | Release |
| --- | --- |
| `feat: …` | minor: 0.2.0 → 0.3.0 |
| `fix: …`, `perf: …` | patch: 0.2.0 → 0.2.1 |
| `feat!: …`, or a `BREAKING CHANGE:` line in the body | major: 0.2.0 → 1.0.0 |
| `docs:`, `ci:`, `build:`, `chore:`, `refactor:`, `test:`, `style:` | none |

A scope is fine (`fix(bar): …`). The [PR title check](.github/workflows/pr-title.yml)
refuses any other shape.

On every push to `main`, the [release workflow](.github/workflows/release.yml)
runs [`scripts/next-version.sh`](scripts/next-version.sh). If there is
something to release, it runs the tests, builds the DMG with that version,
and publishes the tag `vX.Y.Z` and the GitHub release, with the checksum and
generated release notes. The tag is the source of truth for the version:
`Format.swift` says `0.0.0-dev` in the repository, and the workflow writes
the real number there only in the copy it builds. To see what the next
release would be, run `scripts/next-version.sh`.
