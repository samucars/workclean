# WorkClean

Finds and deletes the development clutter that keeps filling up your Mac's disk:
forgotten git worktrees, `node_modules` folders and tool caches.
It shows how much each thing really frees and only deletes what you tell it to.

It comes in two forms, which share the same core and the same safety rules:

- **WorkClean.app** — lives in the menu bar, scans the disk from time to time
  and shows how much can be freed.
- **`workclean`** — the same from the Terminal.

Requires macOS 13 or later (Apple Silicon).

The app's interface is in Portuguese; the labels below are quoted as they
appear on screen, with a translation in parentheses.

## Install

1. Open `WorkClean-<version>.dmg` and drag **WorkClean** to **Applications**.
2. Open WorkClean from the Applications folder. It has no Dock icon: it shows
   up in the menu bar.
3. To also get the Terminal command, click the icon, then **…** ›
   **Instalar o comando “workclean” no Terminal…** (Install the “workclean”
   command in Terminal…). The app creates a shortcut (symbolic link) in a
   folder that doesn't require a password — preferably one already on your
   `PATH`, otherwise `~/.local/bin` — and tells you where it went and what to
   do if the folder isn't on your `PATH`.
4. Optional: **…** › **Abrir ao iniciar a sessão** (Open at login).

### Gatekeeper warning

The app is only signed locally (ad hoc), with no Developer ID and no
notarization. On the Mac it was built on, it opens normally. On another Mac,
macOS will say that **WorkClean can't be opened because Apple cannot check it
for malicious software**. To open it anyway: try to open it once, go to
**System Settings › Privacy & Security**, scroll to the notice about
WorkClean and click **Open Anyway**. Or, from the Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/WorkClean.app
```

## The menu bar app

- Next to the icon you see **everything that can be freed without risk**
  (for example “42 GB”). Below 1 GB only the icon is shown. During a scan
  the icon turns into two arrows in a circle.
- A click opens the list, grouped by repository, “Projetos sem git” (projects
  without git) and “Caches de ferramentas” (tool caches), largest first, with
  size and age. Right-clicking (or the **…** button) opens the menu: scan now,
  open at login, install the command, open the configuration, quit.
- Only the **suggested** items come pre-checked: risk-free items that have been
  idle for `staleDays` days (14 by default). That's why “Selecionado”
  (Selected) is usually smaller than the menu bar number. The **Sugeridos**
  (Suggested), **Tudo sem risco** (All risk-free) and **Nada** (None) buttons
  change the selection at once; each group has its own checkbox.
- **Risky** worktrees (orange triangle, with the reason written out) are never
  pre-checked; checking one asks for a separate confirmation. **Locked**
  worktrees (padlock) cannot be checked.
- **Limpar…** (Clean…) always asks first, saying how many items, how much
  space, that the deletion is permanent and — if there are worktrees — that
  files ignored by git inside them go away too. At the end it shows what was
  freed, the free space measured before and after, and what couldn't be
  deleted and why.
- Magnifier or double-click on a row: reveals the folder in Finder (right-click
  also offers copying the path).
  Esc closes the prompt or the window, ⌘W closes the window, ⌘R scans, ⌘Q quits.
- The scan repeats by itself every `scanIntervalHours` hours (6 by default;
  0 turns it off). On launch, the app immediately shows the last saved scan,
  with its age.

### Why it's lightweight

The app is pure AppKit, with no dependencies. Scanning (which reads millions of
files across the whole home folder and peaks at about 45 MB of memory) and
cleaning run in a helper process that exits when done; the app itself sits
around 13 MB when idle and doesn't keep the list in memory while the window is
closed. There is no timer other than the one that schedules the next scan.

Before deleting, the helper **scans the chosen items again**: anything that
changed since the scan shown (a worktree that gained changes, a folder that
disappeared) is left out and shows up in the result.

## The `workclean` command

```
workclean [scan] [folders…] [options]     list what can be deleted (changes nothing)
workclean clean [folders…] [options]      list, ask for confirmation and delete
```

Without folders, it uses the roots from the configuration (default: the home
folder, `~`) and includes caches. With folders, only what's inside them is
listed, and caches are left out (unless `--only caches` is given).

What `clean` deletes by default: only what is safe and has been idle for
`staleDays` days. In `scan`, those items are marked with a `*`.

| Option | Effect |
| --- | --- |
| `-a`, `--all` | everything safe, even if recently used |
| `--older-than <age>` | changes the age threshold (`30d`, `2w`, `6m`, `1y`) |
| `--include-risky` | includes risky worktrees (never locked ones) |
| `--only <kinds>` | only these kinds: `worktrees`, `node_modules`, `caches`, `stale` |
| `--min-size <size>` | only items that free at least this much (`500MB`, `1.5GB`) |
| `-n`, `--dry-run` | shows what would be deleted and deletes nothing |
| `-y`, `--yes` | doesn't ask for confirmation |
| `--json` | JSON output (with `clean`, requires `--yes` or `--dry-run`) |

Examples:

```sh
workclean                          # what there is to clean
workclean clean --dry-run          # what clean would delete
workclean clean                    # deletes the suggested items, after asking
workclean clean --all --only node_modules,caches
workclean scan ~/projects --min-size 500MB
```

`workclean --help` has the full text. Exit codes: 0 ok · 1 error while
cleaning · 2 incorrect usage · 3 refused or cancelled.

## What counts as clutter

| Kind | What it is | What cleaning does |
| --- | --- | --- |
| Worktree | linked git worktree (`git worktree add`) | `git worktree remove`: the folder goes away, the branch stays |
| `node_modules` | dependencies of a checkout, a worktree or a non-git project that has a `package.json` | deletes the folders; `npm install` brings them back |
| Deleted worktree record | the folder is already gone, but git still lists it | only cleans up git's list |
| Cache | npm, npx, pnpm (only orphaned packages in the store), bun, yarn, uv, pip, Homebrew, node-gyp, TypeScript, Go, CocoaPods, Gradle, Playwright, Puppeteer, Prisma | deletes it; the tool downloads again when needed |

What is **not** touched: a repository's main checkout (only its
`node_modules`), the code of any project, branches, and anything outside the
scanned folders. Inside `~`, the `Library`, `Documents`, `Desktop`,
`Downloads`, `Movies`, `Music`, `Pictures`, `Public` and `Applications`
folders and hidden folders are not scanned, unless they are among the
configuration roots (worktrees kept in hidden folders are found through the
repository they belong to).

The size shown is what deleting that item **actually** frees. Package managers
like pnpm, bun and uv don't copy packages: they clone or hard-link them, so
twenty worktrees may each “take up” 1 GB in Finder and free almost nothing one
at a time. The totals take this into account.

## Safety rules

- Nothing is deleted without an explicit request; deletion is **permanent**
  (it doesn't go to the Trash).
- Only what came from a scan is deleted, and each item is checked again right
  before being deleted.
- A worktree with modified or untracked files, with commits that aren't on any
  remote or other branch, with submodules or in an unknown state is **risky**:
  it is never suggested and is only removed by explicit choice
  (`--include-risky` in the command; check and confirm in the app).
- A **locked** worktree (`git worktree lock`) is never removed.
- Removing a worktree also deletes the files git ignores inside it
  (`.env`, builds). The app warns about this in the confirmation.
- `node_modules` is only deleted if there is a `package.json` next to it;
  caches, only those in the catalog above; no path reached through a symbolic
  link.

## Configuration

`~/.config/workclean/config.json` (all keys are optional):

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

## Building

You only need Apple's Command Line Tools (`xcode-select --install`); Xcode is
not used.

```sh
./scripts/build-app.sh    # build/WorkClean.app (with the workclean command inside)
./scripts/make-dmg.sh     # build/WorkClean-<version>.dmg
./scripts/test.sh         # core and command tests
swift build -c release --product workclean   # just the command
```

### Testing the app safely

`scripts/make-fixture.sh` creates, in the temporary folder, a fake repository
with clean, dirty, unpushed-commit and locked worktrees, `node_modules` and a
non-git project, and prints the path of a configuration file. The
`WORKCLEAN_CONFIG` variable makes the app use that file (and save the scan
next to it) instead of the real configuration:

```sh
cfg=$(./scripts/make-fixture.sh)
WORKCLEAN_CONFIG="$cfg" build/WorkClean.app/Contents/MacOS/WorkCleanBar
```

`WORKCLEAN_SELFTEST` and `WORKCLEAN_SELFTEST_STEPS` (see
`Sources/WorkCleanBar/SelfTest.swift`) drive the window with no one clicking
and save images and the state as JSON; confirming a cleanup in this mode is
only accepted against such a configuration, in the temporary folder and
without caches.
# workcleaner
