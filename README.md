# Mixxx Library Toolkit

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Linux%20%7C%20Windows-blue)](#)
[![Python 3.7+](https://img.shields.io/badge/python-3.7%2B-blue)](mixxx_core.py)

> ## ⚠️ NOTICE!!!
> Even though the tools create a backup of `mixxxdb.sqlite`, **always make your own backup before
> using any tool** (there is a "Quick Backup" option just for this). The bundled backups do not
> cover every edge case out there. Please back up first. 🙂

A powerful, menu-driven command-line utility designed to maintain, repair, and optimize your
[Mixxx](https://mixxx.org/) DJ software database (`mixxxdb.sqlite`). Whether you moved your music
library to a new folder, switched operating systems, or ended up with thousands of duplicate
"missing" tracks after a bad rescan, this toolkit helps you recover your library and playlists in
seconds.

The toolkit ships as three platform launchers plus one shared Python engine:

| File | Platform |
|------|----------|
| `mixxx_toolkit.sh` | macOS |
| `mixxx_toolkit_linux.sh` | Linux (XDG, legacy, Snap, Flatpak) |
| `mixxx_toolkit_windows.ps1` | Windows (PowerShell) |
| `mixxx_core.py` | Shared advanced engine (all platforms) |

> **Golden rule:** every action that writes to the database is a **dry-run first**, shows a preview,
> and only applies after you confirm. Destructive operations take a safe SQLite backup
> (backup API, WAL included) before writing.

---

## 🛠️ Requirements

- **Basic tools (menu 1–6, 13):** only `sqlite3`.
  - *macOS / Linux:* usually pre-installed.
  - *Windows:* install the SQLite CLI (`sqlite3.exe`) and make sure it is on your `PATH`.
- **Advanced tools (menu 7–12):** **Python 3.7+** and the `mixxx_core.py` file next to the launcher.
  No third-party Python packages are needed.

If Python 3 is missing, the launchers detect it and offer a one-question install:

- macOS → Homebrew (`brew install python`)
- Linux → `apt` / `dnf` / `pacman` / `zypper`
- Windows → `winget install Python.Python.3.12`

If automatic install is not possible, the manual download link is printed.

---

## 💻 How to use

The scripts auto-detect the Mixxx database on each platform:

- **macOS:** `~/Library/Containers/org.mixxx.mixxx/.../Mixxx/mixxxdb.sqlite` (sandboxed) or
  `~/Library/Application Support/Mixxx/mixxxdb.sqlite` (normal).
- **Linux:** XDG, legacy `~/.mixxx`, Snap, or Flatpak
  (`~/.var/app/org.mixxx.Mixxx/.mixxx/mixxxdb.sqlite`). Set `MIXXX_DB=/path/to/mixxxdb.sqlite` or pass
  the path as the first argument to override, and you can pick when several are found.
- **Windows:** `%LOCALAPPDATA%\Mixxx\mixxxdb.sqlite`.

Run the launcher and pick a menu number:

```bash
# macOS / Linux
chmod +x mixxx_toolkit.sh mixxx_toolkit_linux.sh
./mixxx_toolkit.sh          # macOS
./mixxx_toolkit_linux.sh    # Linux
```

```powershell
# Windows
Set-ExecutionPolicy RemoteSigned -Scope Process   # if needed
.\mixxx_toolkit_windows.ps1
```

If no database is found, the tool asks you to drag-and-drop the `mixxxdb.sqlite` file.

> **Close Mixxx before applying writes.** Mixxx keeps its own in-memory state, and writing while it
> is open can be overwritten. The advanced write steps check for a running Mixxx and abort if found.

---

## 🚀 Features & menu reference

```
1)  ⚡ Fast Relink PLAYLISTS         Fix paths only for tracks that are in playlists
2)  📁 Universal Relink LIBRARY      Fix broken paths for the whole library
3)  🧹 Clean Missing Tracks          Delete records whose files truly don't exist + VACUUM
4)  🎶 Export Playlists              Export all playlists to M3U8 on the Desktop
5)  🩹 Restore/Purge Missing         Unmark valid tracks, purge dead ones
6)  🧠 Smart Relink                  Find broken paths and propose matches by exact file size
---  advanced (Python) ---
7)  🩺 Library Health Report         Read-only overview + CSV reports
8)  🔄 Sync Playlists from another DB Import playlists using local track IDs
9)  🧭 Migrate Library Paths         Rewrite stored roots (e.g. /home/john → /Users/john)
10) 👯 Find Duplicate Tracks         Read-only duplicate report (CSV)
11) 📦 Export/Import Playlist Package Portable JSON for offline/machine-to-machine moves
12) 🚚 rsync Music Folder Sync        Local or user@host: transfers, dry-run first
---  utilities ---
13) 💾 Quick Backup                  Copy the DB to the Desktop
14) ❌ Exit
```

> The Linux and Windows launchers add a **7) 🔎 Find Moved/Renamed Tracks** basic option, so their
> numbering shifts by one (advanced tools become 8–13, utilities 14–15).

### 1️⃣ Fast Relink PLAYLISTS
Scans **only** the tracks that belong to your existing Mixxx playlists and matches them against a new
directory. If you moved your music to a new folder/drive and your playlists appear empty or red, this
quickly relinks them without scanning your entire multi-gigabyte library.

### 2️⃣ Universal Relink LIBRARY
Deep scan of every track registered in your library: searches the new music directory by filename and
updates the database paths. Perfect for migrating an entire collection to a new drive, folder layout,
or computer while preserving BPM, Key, Hotcues, Cues, and play counts.

### 3️⃣ Clean Missing Tracks & VACUUM
Cross-references the database with the actual disk, identifies "ghost" tracks (files that no longer
exist at the stored path), removes them in bulk (bypassing restrictive foreign-key locks), and runs a
`VACUUM`. Shrinks bloated databases (e.g. 175 MB → 55 MB), speeds up search, and clears duplicate
entries. **This is destructive** — back up first.

### 4️⃣ Export Playlists to M3U8
Mass-exports all playlists into standard `.m3u8` files on the Desktop. Good for backups or importing
into other players (VLC, other DJ software). Windows fixes forward/backward slashes automatically.

### 5️⃣ Restore / Purge Missing
For entries flagged `fs_deleted = 1`, restores the ones whose file actually exists and optionally
purges the rest. Fixes the common "false missing" problem after moving files.

### 6️⃣ Smart Relink
For a broken path, searches a chosen folder for files with the **same exact byte size** and proposes
unique matches; ambiguous ones are only listed.

### 7️⃣ Library Health Report (read-only)
Prints total tracks, missing (`fs_deleted=1`) split into *false missing* (file exists) vs *truly
missing*, `needs_verification`, playlist count, playlists containing missing tracks, and duplicate
groups (basename + size). Writes four CSVs to the Desktop/Home folder:

```
mixxx_health_false_missing_<stamp>.csv
mixxx_health_truly_missing_<stamp>.csv
mixxx_health_playlists_missing_<stamp>.csv
mixxx_health_duplicates_<stamp>.csv
```

### 8️⃣ Cross-DB playlist sync
Imports playlists from **another machine's** `mixxxdb.sqlite` into this library.

- The source is opened **read-only**.
- Each source track is matched to a **local** track, and the local track ID is written into the new
  playlist. Source paths/IDs are never copied.
- Track order is preserved.
- A name prefix (e.g. `John `) is recommended so imported playlists are easy to spot.
- A CSV report lists `match_kind` per track: `exact-path`, `normalized-path`, `basename`,
  `basename+size`, `basename+path`, `metadata`, `ambiguous`, `missing`.

**Layered, Unicode-safe matching** (handles macOS NFC vs Linux NFD, curly quotes, en/em dashes,
non-breaking spaces, case differences):

1. Exact path (after optional `OLD=NEW` root translation)
2. Unicode-normalized path
3. Normalized basename
4. Normalized basename + exact file size
5. Basename + path-suffix similarity (for moved folders)
6. Artist + title (+ size when needed)

Anything still ambiguous is reported and **never auto-applied**.

Typical macOS ↔ Linux example (`/home/john/Music` on office-pc ↔ `/Users/john/Music` on the Mac):

```text
Source DB:  snapshot of office-pc's mixxxdb.sqlite
Target DB:  this Mac's mixxxdb.sqlite
Root map:   /home/john/Music=/Users/john/Music
Playlists:  2026-12-05 #2,A las 5 Selecction
Prefix:     John 
```

### 9️⃣ Library path migration (in-place)
Rewrites stored paths in a DB using one or more `OLD=NEW` root mappings. A translated path is only
updated when the target file **actually exists**; the rest are reported as unresolved. It also
updates `directories` (and `LibraryHashes` when present) and optionally clears scanner hashes.

- **In-place migration** (this option): the DB stays where it is and its paths are corrected — best
  when you moved a library and want the existing DB to keep working.
- **Portable package** (option 11): export playlists + track fingerprints as JSON, move the file,
  import elsewhere. Best when the other machine isn't reachable or you only need the changes.

Examples:

```text
/home/john=/Users/john
/Volumes/Macintosh HD/Users/john=/Users/john
```

### 🔟 Duplicate report (read-only)
Groups tracks by normalized basename + file size and writes a CSV with columns: group, id, location,
filename, filesize, file_exists, fs_deleted, in_playlist. **Report only** — the toolkit does not
delete duplicates automatically (that could break playlists/cues).

### 1️⃣1️⃣ Portable playlist package
- **Export:** writes a UTF-8 JSON package with playlist names, order, and per-track fingerprints
  (filename, path, size, artist, title, album, duration). Optionally records root mappings.
- **Import:** matches the package against the local library using the same layered matcher and
  creates new playlists from local track IDs. Dry-run first, CSV report, then confirm.

### 1️⃣2️⃣ rsync folder sync
Synchronize music folders locally or over SSH.

- Accepts local paths or `user@host:/path`.
- Always runs `rsync ... --dry-run` first and shows the plan.
- `--delete` is **off by default** and must be explicitly enabled.
- A trailing slash on the source means "copy contents", matching rsync semantics.
- On Windows, rsync is usually available via WSL or Git Bash; the tool explains if it's missing.

Example:

```text
SOURCE:      /Users/john/Music/
DESTINATION: john@office-pc:/home/john/Music/
Delete extra files? n
```

---

## 🐍 `mixxx_core.py` command reference

The advanced engine can also be used directly (all write commands are dry-run without `--apply`):

```bash
python3 mixxx_core.py health          --db <db> [--out-dir DIR]
python3 mixxx_core.py restore-missing --db <db> [--apply]
python3 mixxx_core.py duplicates      --db <db> [--report FILE]
python3 mixxx_core.py sync-playlists  --source <db> --target <db> \
        [--playlists "Name1,Name2" | --all] [--map OLD=NEW ...] \
        [--prefix "John "] [--report FILE] [--apply]
python3 mixxx_core.py migrate         --db <db> --map OLD=NEW [--map OLD=NEW ...] \
        [--clear-hashes] [--apply]
python3 mixxx_core.py export-package  --source <db> --output FILE \
        [--playlists "Name1,Name2" | --all] [--map OLD=NEW ...]
python3 mixxx_core.py import-package  --package FILE --target <db> \
        [--map OLD=NEW ...] [--prefix "John "] [--report FILE] [--apply]
```

`--map` can be repeated. `OLD=NEW` matching respects path boundaries (it won't rewrite
`/home/johnish` when mapping `/home/john`).

---

## 🛡️ Safety model

- **Dry-run by default** for every write command; `--apply` is required to write.
- **Backup first:** applying creates `mixxxdb_backup_<purpose>_<timestamp>.sqlite` on the
  Desktop (or home) using SQLite's backup API.
- **Mixxx must be closed** before applying (checked by menu options 8, 9 and 11-import).
- **Playlists store local track IDs, not paths.** Sync/migration never import foreign IDs or
  foreign absolute paths into a playlist; they resolve to existing rows in the target DB.
- **No silent guesses.** Ambiguous matches are reported in CSV and skipped.
- `PRAGMA foreign_keys = OFF` is used only around the specific writes, then restored.

---

## 📁 Repository layout

```
mixxx_toolkit.sh            macOS launcher (basic + advanced menu)
mixxx_toolkit_linux.sh      Linux launcher
mixxx_toolkit_windows.ps1   Windows launcher
mixxx_core.py               shared advanced engine
```

---

## 📝 Notes & gotchas

- **False "Missing" tracks** are common after moving files: Mixxx can leave `fs_deleted = 1` even
  though the file exists. Option 5 (or `restore-missing`) fixes this in bulk.
- **IDs differ between machines** even when the libraries were copied from one another. Never assume
  a source track ID is valid in the target DB — always resolve by matching (that's what option 8 does).
- **Duplicate copies** (e.g. an old `/Volumes/Macintosh HD/...` entry and a current `/Users/...`
  entry) are reported by option 10; merging is intentionally manual to protect playlists/cues.
- **VACUUM** shrinks the DB after deletions; SQLite doesn't return freed space automatically.

---

## 📄 License

Released under the [MIT License](LICENSE) — free to use, modify, and share.

Copyright (c) 2026 arkoudigr.

---

## 🤝 Contributing
Feel free to fork this repository, open issues, or submit pull requests with improvements, bug fixes,
or new features!

Developed with passion for DJs who want to keep their libraries lightweight and bulletproof.
