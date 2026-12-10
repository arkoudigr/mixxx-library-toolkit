#!/usr/bin/env python3
"""
mixxx_core.py - shared advanced helpers for the Mixxx Library Toolkit.

Design goals:
  * safe by default: read-only unless --apply is given
  * Unicode-safe matching (NFC/NFD, case, punctuation)
  * portable: works on macOS, Linux and Windows with Python 3.9+
  * no third-party dependencies (sqlite3, csv, json, argparse only)

Commands:
  health            Library health report (read-only)
  restore-missing   Restore fs_deleted=1 tracks whose files exist
  sync-playlists    Import playlists from another Mixxx DB
  migrate           Rewrite paths in a DB using one or more root mappings
  duplicates        Report duplicate track entries
  export-package    Export playlists to a portable JSON package
  import-package    Import a portable JSON package into a DB
"""

from __future__ import annotations

import argparse
import csv
import datetime as _dt
import json
import os
import sqlite3
import sys
import unicodedata
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional

APP_NAME = "mixxx_core"
SCHEMA_PACKAGE = 1


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------

def now_stamp() -> str:
    return _dt.datetime.now().strftime("%Y%m%d_%H%M%S")


def desktop_or_home() -> Path:
    home = Path.home()
    desktop = home / "Desktop"
    return desktop if desktop.is_dir() else home


def norm_text(value: str | None) -> str:
    """Normalize text for safe comparison (not for writing)."""
    if not value:
        return ""
    # Unicode compose/decompose differences (macOS vs Linux)
    s = unicodedata.normalize("NFC", value)
    s = unicodedata.normalize("NFD", s)
    s = unicodedata.normalize("NFC", s)
    # common punctuation differences
    trans = {
        "\u2018": "'", "\u2019": "'", "\u201a": "'", "\u201b": "'",
        "\u201c": '"', "\u201d": '"', "\u201e": '"', "\u201f": '"',
        "\u2010": "-", "\u2011": "-", "\u2012": "-", "\u2013": "-",
        "\u2014": "-", "\u2015": "-", "\u2212": "-",
        "\u00a0": " ", "\u2007": " ", "\u202f": " ",
    }
    s = "".join(trans.get(ch, ch) for ch in s)
    s = " ".join(s.split())
    return s.casefold()


def norm_path(path: str | None) -> str:
    if not path:
        return ""
    p = path.replace("\\", "/")
    p = unicodedata.normalize("NFC", p)
    p = unicodedata.normalize("NFD", p)
    return unicodedata.normalize("NFC", p).casefold()


def basename(path: str | None) -> str:
    if not path:
        return ""
    return os.path.basename(path.replace("\\", "/"))


def path_suffix_score(a: str, b: str) -> int:
    """How many trailing path components match (case-sensitive-ish)."""
    sa = [x for x in norm_path(a).split("/") if x]
    sb = [x for x in norm_path(b).split("/") if x]
    score = 0
    i, j = len(sa) - 1, len(sb) - 1
    while i >= 0 and j >= 0 and sa[i] == sb[j]:
        score += 1
        i -= 1
        j -= 1
    return score


def apply_root_maps(path: str, maps: list[tuple[str, str]]) -> str:
    """Apply the first matching old->new root mapping."""
    if not path:
        return path
    p = path.replace("\\", "/")
    for old, new in maps:
        old_n = old.rstrip("/")
        new_n = new.rstrip("/")
        if p == old_n:
            return new_n
        if p.startswith(old_n + "/"):
            return new_n + p[len(old_n):]
    return p


def table_columns(conn: sqlite3.Connection, table: str) -> set[str]:
    try:
        return {row[1] for row in conn.execute(f"PRAGMA table_info({table})")}
    except sqlite3.DatabaseError:
        return set()


def require_table(conn: sqlite3.Connection, table: str) -> None:
    row = conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (table,)
    ).fetchone()
    if not row:
        raise SystemExit(f"ERROR: table '{table}' not found - is this a Mixxx database?")


def connect_db(path: str, readonly: bool = True) -> sqlite3.Connection:
    p = Path(path).expanduser()
    if not p.is_file():
        raise SystemExit(f"ERROR: database not found: {p}")
    if readonly:
        uri = f"file:{p}?mode=ro"
        conn = sqlite3.connect(uri, uri=True)
    else:
        conn = sqlite3.connect(str(p))
    conn.row_factory = sqlite3.Row
    return conn


def backup_db(path: str, purpose: str) -> Path:
    """Use sqlite's backup API so WAL state is handled safely."""
    src = Path(path).expanduser()
    dest = desktop_or_home() / f"mixxxdb_backup_{purpose}_{now_stamp()}.sqlite"
    src_conn = sqlite3.connect(str(src))
    dst_conn = sqlite3.connect(str(dest))
    try:
        src_conn.backup(dst_conn)
    finally:
        dst_conn.close()
        src_conn.close()
    return dest


def write_csv(path: Path, header: list[str], rows: Iterable[Iterable[object]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8-sig") as fh:
        writer = csv.writer(fh)
        writer.writerow(header)
        for row in rows:
            writer.writerow(["" if v is None else v for v in row])


# ---------------------------------------------------------------------------
# track model
# ---------------------------------------------------------------------------

@dataclass
class Track:
    id: int
    location: str
    filename: str
    filesize: Optional[int]
    artist: str = ""
    title: str = ""
    album: str = ""
    duration: Optional[float] = None
    fs_deleted: int = 0
    needs_verification: int = 0

    @property
    def base(self) -> str:
        return basename(self.location) or self.filename

    @property
    def norm_base(self) -> str:
        return norm_text(self.base)

    @property
    def norm_location(self) -> str:
        return norm_path(self.location)

    def exists(self) -> bool:
        return bool(self.location) and os.path.isfile(self.location)


def load_tracks(conn: sqlite3.Connection) -> list[Track]:
    lib_cols = table_columns(conn, "library")
    tl_cols = table_columns(conn, "track_locations")
    select = [
        "tl.id", "tl.location", "tl.filename", "tl.filesize",
        "tl.fs_deleted", "tl.needs_verification",
    ]
    for col in ("artist", "title", "album", "duration"):
        select.append(f"l.{col}" if col in lib_cols else f"NULL AS {col}")
    sql = (
        "SELECT " + ", ".join(select) +
        " FROM track_locations tl LEFT JOIN library l ON l.id = tl.id"
    )
    tracks: list[Track] = []
    for row in conn.execute(sql):
        tracks.append(Track(
            id=row["id"],
            location=row["location"] or "",
            filename=row["filename"] or "",
            filesize=row["filesize"],
            artist=row["artist"] or "",
            title=row["title"] or "",
            album=row["album"] or "",
            duration=row["duration"],
            fs_deleted=row["fs_deleted"] or 0,
            needs_verification=row["needs_verification"] or 0,
        ))
    return tracks


def playlist_rows(conn: sqlite3.Connection, playlist_id: int) -> list[sqlite3.Row]:
    q = """
        SELECT pt.position, tl.id AS track_id, tl.location, tl.filename,
               tl.filesize, tl.fs_deleted, l.artist, l.title, l.album, l.duration
        FROM PlaylistTracks pt
        JOIN track_locations tl ON tl.id = pt.track_id
        LEFT JOIN library l ON l.id = pt.track_id
        WHERE pt.playlist_id = ?
        ORDER BY pt.position
    """
    return list(conn.execute(q, (playlist_id,)))


def list_playlists(conn: sqlite3.Connection) -> list[sqlite3.Row]:
    cols = table_columns(conn, "Playlists")
    hidden = "hidden" if "hidden" in cols else "0 AS hidden"
    date_created = "date_created" if "date_created" in cols else "NULL AS date_created"
    q = f"SELECT id, name, {hidden}, {date_created} FROM Playlists ORDER BY id"
    return list(conn.execute(q))


# ---------------------------------------------------------------------------
# matching engine
# ---------------------------------------------------------------------------

@dataclass
class MatchResult:
    track: Optional[Track]
    kind: str
    candidates: list[Track] = field(default_factory=list)


class TargetIndex:
    def __init__(self, tracks: list[Track]):
        self.tracks = tracks
        self.by_location: dict[str, list[Track]] = defaultdict(list)
        self.by_norm_location: dict[str, list[Track]] = defaultdict(list)
        self.by_name: dict[str, list[Track]] = defaultdict(list)
        self.by_name_size: dict[tuple[str, Optional[int]], list[Track]] = defaultdict(list)
        self.by_meta: dict[tuple[str, str], list[Track]] = defaultdict(list)
        for t in tracks:
            self.by_location[t.location].append(t)
            self.by_norm_location[t.norm_location].append(t)
            self.by_name[t.norm_base].append(t)
            self.by_name_size[(t.norm_base, t.filesize)].append(t)
            self.by_meta[(norm_text(t.artist), norm_text(t.title))].append(t)

    def match(self, source: Track, maps: list[tuple[str, str]]) -> MatchResult:
        mapped = apply_root_maps(source.location, maps)

        exact = self.by_location.get(mapped) or self.by_location.get(source.location)
        if exact:
            return MatchResult(_prefer_alive(exact), "exact-path")

        normed = self.by_norm_location.get(norm_path(mapped))
        if normed:
            return MatchResult(_prefer_alive(normed), "normalized-path")

        name = source.norm_base
        by_name = self.by_name.get(name, [])
        if by_name:
            same_size = [t for t in by_name if t.filesize == source.filesize]
            pool = same_size or by_name
            if len(pool) == 1:
                return MatchResult(pool[0], "basename" if not same_size else "basename+size")
            ranked = sorted(pool, key=lambda t: path_suffix_score(source.location, t.location), reverse=True)
            if len(ranked) == 1 or path_suffix_score(source.location, ranked[0].location) > path_suffix_score(source.location, ranked[1].location):
                return MatchResult(ranked[0], "basename+path")
            return MatchResult(None, "ambiguous", pool)

        meta = self.by_meta.get((norm_text(source.artist), norm_text(source.title)))
        if meta:
            pool = meta
            if source.filesize:
                same_size = [t for t in pool if t.filesize == source.filesize]
                if same_size:
                    pool = same_size
            if len(pool) == 1:
                return MatchResult(pool[0], "metadata")
            return MatchResult(None, "ambiguous", pool)

        return MatchResult(None, "missing")


def _prefer_alive(tracks: list[Track]) -> Track:
    alive = [t for t in tracks if not t.fs_deleted]
    return (alive or tracks)[0]


# ---------------------------------------------------------------------------
# command: health
# ---------------------------------------------------------------------------

def cmd_health(args: argparse.Namespace) -> int:
    conn = connect_db(args.db, readonly=True)
    require_table(conn, "track_locations")
    require_table(conn, "library")
    tracks = load_tracks(conn)

    total = len(tracks)
    flagged = [t for t in tracks if t.fs_deleted]
    false_missing = [t for t in flagged if t.exists()]
    truly_missing = [t for t in flagged if not t.exists()]
    needs_ver = [t for t in tracks if t.needs_verification]

    playlists = list_playlists(conn) if table_columns(conn, "Playlists") else []
    missing_by_playlist: list[tuple[int, str, int, int]] = []
    tracks_in_playlists: set[int] = set()
    if table_columns(conn, "PlaylistTracks"):
        for pl in playlists:
            rows = list(conn.execute(
                "SELECT COUNT(*) AS n, SUM(CASE WHEN tl.fs_deleted=1 THEN 1 ELSE 0 END) AS miss "
                "FROM PlaylistTracks pt JOIN track_locations tl ON tl.id=pt.track_id "
                "WHERE pt.playlist_id=?", (pl["id"],)
            ))
            n, miss = rows[0]["n"], rows[0]["miss"] or 0
            if miss:
                missing_by_playlist.append((pl["id"], pl["name"], n, miss))
        tracks_in_playlists = {
            r[0] for r in conn.execute("SELECT DISTINCT track_id FROM PlaylistTracks")
        }

    # duplicate groups by normalized basename + size
    groups: dict[tuple[str, Optional[int]], list[Track]] = defaultdict(list)
    for t in tracks:
        if t.filesize:
            groups[(t.norm_base, t.filesize)].append(t)
    dup_groups = {k: v for k, v in groups.items() if len(v) > 1}
    dup_extra = sum(len(v) - 1 for v in dup_groups.values())

    print(f"Database: {Path(args.db).expanduser()}")
    print(f"Tracks: {total}")
    print(f"  marked missing (fs_deleted=1): {len(flagged)}")
    print(f"    false missing (file exists): {len(false_missing)}")
    print(f"    truly missing (file absent): {len(truly_missing)}")
    print(f"  needs_verification: {len(needs_ver)}")
    print(f"Playlists: {len(playlists)}")
    print(f"  playlists with missing tracks: {len(missing_by_playlist)}")
    print(f"  tracks in at least one playlist: {len(tracks_in_playlists)}")
    print(f"Duplicate groups (basename+size): {len(dup_groups)} (extra copies: {dup_extra})")

    out_dir = Path(args.out_dir).expanduser() if args.out_dir else desktop_or_home()
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = now_stamp()
    write_csv(out_dir / f"mixxx_health_false_missing_{stamp}.csv",
              ["id", "location", "filename", "filesize"],
              ((t.id, t.location, t.base, t.filesize) for t in false_missing))
    write_csv(out_dir / f"mixxx_health_truly_missing_{stamp}.csv",
              ["id", "location", "filename", "filesize"],
              ((t.id, t.location, t.base, t.filesize) for t in truly_missing))
    write_csv(out_dir / f"mixxx_health_playlists_missing_{stamp}.csv",
              ["playlist_id", "playlist", "tracks", "missing"],
              missing_by_playlist)
    write_csv(out_dir / f"mixxx_health_duplicates_{stamp}.csv",
              ["group", "id", "location", "filename", "filesize", "fs_deleted", "in_playlist"],
              ((i, t.id, t.location, t.base, t.filesize, t.fs_deleted,
                1 if t.id in tracks_in_playlists else 0)
               for i, (_, items) in enumerate(dup_groups.items(), 1) for t in items))
    print(f"Reports written to: {out_dir}")
    conn.close()
    return 0


# ---------------------------------------------------------------------------
# command: restore-missing
# ---------------------------------------------------------------------------

def cmd_restore_missing(args: argparse.Namespace) -> int:
    conn = connect_db(args.db, readonly=not args.apply)
    require_table(conn, "track_locations")
    rows = list(conn.execute(
        "SELECT id, location FROM track_locations WHERE fs_deleted=1 ORDER BY id"
    ))
    restore: list[int] = []
    absent: list[sqlite3.Row] = []
    for row in rows:
        (restore if os.path.isfile(row["location"] or "") else absent).append(
            row["id"] if os.path.isfile(row["location"] or "") else row
        )

    print(f"Marked missing: {len(rows)}")
    print(f"  files exist -> restore: {len(restore)}")
    print(f"  files absent -> leave: {len(absent)}")
    for row in absent:
        print(f"  still absent: {row['id']} {row['location']}")

    if not args.apply:
        print("DRY-RUN: no changes made. Re-run with --apply to restore.")
        conn.close()
        return 0

    if not restore:
        print("Nothing to restore.")
        conn.close()
        return 0

    backup = backup_db(args.db, "before_restore_missing")
    print(f"Backup: {backup}")
    conn.execute("PRAGMA foreign_keys = OFF")
    conn.executemany(
        "UPDATE track_locations SET fs_deleted=0, needs_verification=0 WHERE id=?",
        [(i,) for i in restore],
    )
    conn.commit()
    remaining = conn.execute(
        "SELECT COUNT(*) FROM track_locations WHERE fs_deleted=1"
    ).fetchone()[0]
    print(f"Restored {len(restore)} track(s). Remaining fs_deleted: {remaining}")
    conn.close()
    return 0


# ---------------------------------------------------------------------------
# command: sync-playlists
# ---------------------------------------------------------------------------

def cmd_sync_playlists(args: argparse.Namespace) -> int:
    src = connect_db(args.source, readonly=True)
    dst = connect_db(args.target, readonly=not args.apply)
    for conn, name in ((src, "source"), (dst, "target")):
        require_table(conn, "track_locations")
        require_table(conn, "Playlists")
        require_table(conn, "PlaylistTracks")

    maps = parse_maps(args.map)
    target_tracks = load_tracks(dst)
    index = TargetIndex(target_tracks)

    playlists = list_playlists(src)
    selected = select_playlists(playlists, args.playlists, args.all)
    if not selected:
        raise SystemExit("No playlists selected. Use --playlists NAME[,NAME...] or --all.")

    stamp = now_stamp()
    report_path = Path(args.report).expanduser() if args.report else (
        desktop_or_home() / f"mixxx_sync_playlists_{stamp}.csv"
    )
    report_rows: list[list[object]] = []
    plan: list[tuple[sqlite3.Row, list[tuple[int, int, str]], list[MatchResult]]] = []

    print(f"Source: {args.source}")
    print(f"Target: {args.target}")
    print(f"Playlists selected: {len(selected)}")
    total_matched = total_amb = total_missing = 0

    for pl in selected:
        rows = playlist_rows(src, pl["id"])
        mapped: list[tuple[int, int, str]] = []
        results: list[MatchResult] = []
        for row in rows:
            src_track = Track(
                id=row["track_id"], location=row["location"] or "",
                filename=row["filename"] or "", filesize=row["filesize"],
                artist=row["artist"] or "", title=row["title"] or "",
                album=row["album"] or "", duration=row["duration"],
                fs_deleted=row["fs_deleted"] or 0,
            )
            res = index.match(src_track, maps)
            results.append(res)
            if res.track:
                mapped.append((row["position"], res.track.id, res.kind))
                total_matched += 1
            elif res.kind == "ambiguous":
                total_amb += 1
            else:
                total_missing += 1
            report_rows.append([
                pl["name"], row["position"], src_track.id, src_track.location,
                res.kind, res.track.id if res.track else "",
                res.track.location if res.track else "",
                " | ".join(c.location for c in res.candidates[:5]),
            ])
        plan.append((pl, mapped, results))
        print(f"  {pl['name']}: {len(rows)} tracks, {len(mapped)} matched, "
              f"{sum(1 for r in results if r.kind == 'ambiguous')} ambiguous, "
              f"{sum(1 for r in results if not r.track and r.kind != 'ambiguous')} missing")

    write_csv(report_path,
              ["playlist", "position", "source_track_id", "source_location",
               "match_kind", "target_track_id", "target_location", "candidates"],
              report_rows)
    print(f"Report: {report_path}")
    print(f"Total: matched={total_matched}, ambiguous={total_amb}, missing={total_missing}")

    if not args.apply:
        print("DRY-RUN: no playlist created. Re-run with --apply to import.")
        src.close(); dst.close()
        return 0

    if total_matched == 0:
        print("Nothing matched; not creating playlists.")
        src.close(); dst.close()
        return 0

    backup = backup_db(args.target, "before_playlist_sync")
    print(f"Backup: {backup}")
    dst.execute("PRAGMA foreign_keys = OFF")
    pl_cols = table_columns(dst, "Playlists")
    pt_cols = table_columns(dst, "PlaylistTracks")
    pos = dst.execute("SELECT COALESCE(MAX(position),0) FROM Playlists").fetchone()[0]
    ts = _dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    created = 0
    for pl, mapped, _ in plan:
        if not mapped:
            continue
        new_name = ensure_unique_playlist_name(dst, f"{args.prefix}{pl['name']}")
        pos += 1
        cols = ["name"]
        vals: list[object] = [new_name]
        if "position" in pl_cols: cols.append("position"); vals.append(pos)
        if "hidden" in pl_cols: cols.append("hidden"); vals.append(0)
        if "date_created" in pl_cols: cols.append("date_created"); vals.append(ts)
        if "date_modified" in pl_cols: cols.append("date_modified"); vals.append(ts)
        if "locked" in pl_cols: cols.append("locked"); vals.append(0)
        cur = dst.execute(
            f"INSERT INTO Playlists ({','.join(cols)}) VALUES ({','.join('?' * len(vals))})",
            vals,
        )
        pid = cur.lastrowid
        for order, (src_pos, track_id, _kind) in enumerate(mapped, 1):
            tcols = ["playlist_id", "track_id", "position"]
            tvals: list[object] = [pid, track_id, order]
            if "pl_datetime_added" in pt_cols:
                tcols.append("pl_datetime_added"); tvals.append(ts)
            dst.execute(
                f"INSERT INTO PlaylistTracks ({','.join(tcols)}) "
                f"VALUES ({','.join('?' * len(tvals))})",
                tvals,
            )
        created += 1
        print(f"Created playlist '{new_name}' with {len(mapped)} tracks (id={pid})")
    dst.commit()
    print(f"Done. Created {created} playlist(s).")
    src.close(); dst.close()
    return 0


def parse_maps(values: list[str] | None) -> list[tuple[str, str]]:
    maps: list[tuple[str, str]] = []
    for item in values or []:
        if "=" not in item:
            raise SystemExit(f"ERROR: invalid --map '{item}', expected OLD=NEW")
        old, new = item.split("=", 1)
        maps.append((old, new))
    return maps


def select_playlists(playlists: list[sqlite3.Row], names: str | None, all_: bool) -> list[sqlite3.Row]:
    if all_:
        return playlists
    if not names:
        return []
    wanted = {norm_text(n) for n in names.split(",") if n.strip()}
    return [p for p in playlists if norm_text(p["name"]) in wanted]


def ensure_unique_playlist_name(conn: sqlite3.Connection, name: str) -> str:
    existing = {r[0] for r in conn.execute("SELECT name FROM Playlists")}
    if name not in existing:
        return name
    i = 2
    while f"{name} ({i})" in existing:
        i += 1
    return f"{name} ({i})"


# ---------------------------------------------------------------------------
# command: migrate
# ---------------------------------------------------------------------------

def cmd_migrate(args: argparse.Namespace) -> int:
    maps = parse_maps(args.map)
    if not maps:
        raise SystemExit("ERROR: at least one --map OLD=NEW is required.")
    conn = connect_db(args.db, readonly=not args.apply)
    require_table(conn, "track_locations")
    tl_cols = table_columns(conn, "track_locations")

    updates: list[tuple[int, str, str, str]] = []
    unresolved: list[sqlite3.Row] = []
    for row in conn.execute("SELECT id, location, filename, directory FROM track_locations"):
        old = row["location"] or ""
        new = apply_root_maps(old, maps)
        if new == old:
            continue
        if not os.path.isfile(new):
            unresolved.append(row)
            continue
        updates.append((row["id"], new, os.path.basename(new), os.path.dirname(new)))

    print(f"Track path updates possible: {len(updates)}")
    print(f"Unresolved (translated file not found): {len(unresolved)}")
    for row in unresolved[:20]:
        print(f"  unresolved: {row['location']}")

    dir_updates: list[tuple[str, str]] = []
    hash_updates: list[tuple[str, str]] = []
    if table_columns(conn, "directories"):
        for row in conn.execute("SELECT directory FROM directories"):
            old = row["directory"] or ""
            new = apply_root_maps(old, maps)
            if new != old and os.path.isdir(new):
                dir_updates.append((old, new))
    if table_columns(conn, "LibraryHashes"):
        for row in conn.execute("SELECT directory_path FROM LibraryHashes"):
            old = row["directory_path"] or ""
            new = apply_root_maps(old, maps)
            if new != old:
                hash_updates.append((old, new))

    if not args.apply:
        print(f"Directory updates possible: {len(dir_updates)}")
        print(f"LibraryHashes updates possible: {len(hash_updates)}")
        print("DRY-RUN: no changes made. Re-run with --apply to migrate.")
        conn.close()
        return 0

    backup = backup_db(args.db, "before_migrate")
    print(f"Backup: {backup}")
    conn.execute("PRAGMA foreign_keys = OFF")
    conn.executemany(
        "UPDATE track_locations SET location=?, filename=?, directory=? WHERE id=?",
        [(new, fn, d, tid) for tid, new, fn, d in updates],
    )
    if dir_updates:
        for old, new in dir_updates:
            exists = conn.execute("SELECT 1 FROM directories WHERE directory=?", (new,)).fetchone()
            if exists:
                conn.execute("DELETE FROM directories WHERE directory=?", (old,))
            else:
                conn.execute("UPDATE directories SET directory=? WHERE directory=?", (new, old))
    if hash_updates:
        for old, new in hash_updates:
            exists = conn.execute("SELECT 1 FROM LibraryHashes WHERE directory_path=?", (new,)).fetchone()
            if exists:
                conn.execute("DELETE FROM LibraryHashes WHERE directory_path=?", (old,))
            else:
                conn.execute("UPDATE LibraryHashes SET directory_path=? WHERE directory_path=?", (new, old))
    if args.clear_hashes:
        conn.execute("DELETE FROM LibraryHashes")
    conn.commit()
    print(f"Updated {len(updates)} track location(s), {len(dir_updates)} directorie(s), "
          f"{len(hash_updates)} hash row(s).")
    conn.close()
    return 0


# ---------------------------------------------------------------------------
# command: duplicates
# ---------------------------------------------------------------------------

def cmd_duplicates(args: argparse.Namespace) -> int:
    conn = connect_db(args.db, readonly=True)
    require_table(conn, "track_locations")
    tracks = load_tracks(conn)
    in_playlists = {r[0] for r in conn.execute("SELECT DISTINCT track_id FROM PlaylistTracks")}
    groups: dict[tuple[str, Optional[int]], list[Track]] = defaultdict(list)
    for t in tracks:
        if t.filesize:
            groups[(t.norm_base, t.filesize)].append(t)
    dup = {k: v for k, v in groups.items() if len(v) > 1}
    print(f"Duplicate groups: {len(dup)}")
    print(f"Extra copies: {sum(len(v) - 1 for v in dup.values())}")
    out = Path(args.report).expanduser() if args.report else (
        desktop_or_home() / f"mixxx_duplicates_{now_stamp()}.csv"
    )
    rows = []
    for i, (_, items) in enumerate(dup.items(), 1):
        for t in items:
            rows.append([
                i, t.id, t.location, t.base, t.filesize,
                "yes" if t.exists() else "no",
                t.fs_deleted, "yes" if t.id in in_playlists else "no",
            ])
    write_csv(out, ["group", "id", "location", "filename", "filesize",
                    "file_exists", "fs_deleted", "in_playlist"], rows)
    print(f"Report: {out}")
    conn.close()
    return 0


# ---------------------------------------------------------------------------
# command: export-package / import-package
# ---------------------------------------------------------------------------

def cmd_export_package(args: argparse.Namespace) -> int:
    src = connect_db(args.source, readonly=True)
    playlists = list_playlists(src)
    selected = select_playlists(playlists, args.playlists, args.all)
    package = {
        "app": APP_NAME,
        "schema": SCHEMA_PACKAGE,
        "created": _dt.datetime.now().isoformat(timespec="seconds"),
        "source": os.path.abspath(os.path.expanduser(args.source)),
        "roots": [list(m) for m in parse_maps(args.map)],
        "playlists": [],
    }
    for pl in selected:
        rows = playlist_rows(src, pl["id"])
        tracks = []
        for row in rows:
            tracks.append({
                "position": row["position"],
                "filename": basename(row["location"]) or row["filename"],
                "location": row["location"],
                "filesize": row["filesize"],
                "artist": row["artist"],
                "title": row["title"],
                "album": row["album"],
                "duration": row["duration"],
            })
        package["playlists"].append({
            "name": pl["name"],
            "hidden": pl["hidden"],
            "date_created": pl["date_created"],
            "tracks": tracks,
        })
    out = Path(args.output).expanduser()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(package, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Exported {len(package['playlists'])} playlist(s) to {out}")
    src.close()
    return 0


def cmd_import_package(args: argparse.Namespace) -> int:
    package = json.loads(Path(args.package).expanduser().read_text(encoding="utf-8"))
    if package.get("app") != APP_NAME:
        raise SystemExit("ERROR: not a mixxx_core package")
    if package.get("schema") != SCHEMA_PACKAGE:
        raise SystemExit(f"ERROR: unsupported package schema {package.get('schema')}")
    maps = parse_maps(args.map)
    # package roots are applied first (old->new), then CLI maps
    for old, new in package.get("roots", []):
        maps.append((old, new))

    dst = connect_db(args.target, readonly=not args.apply)
    require_table(dst, "track_locations")
    index = TargetIndex(load_tracks(dst))
    report = []
    plan = []
    for pl in package["playlists"]:
        mapped = []
        for tr in pl["tracks"]:
            src_track = Track(
                id=0, location=tr.get("location") or "",
                filename=tr.get("filename") or "", filesize=tr.get("filesize"),
                artist=tr.get("artist") or "", title=tr.get("title") or "",
                album=tr.get("album") or "", duration=tr.get("duration"),
            )
            res = index.match(src_track, maps)
            if res.track:
                mapped.append((tr["position"], res.track.id))
            report.append([pl["name"], tr["position"], src_track.location,
                           res.kind, res.track.id if res.track else "",
                           res.track.location if res.track else "",
                           " | ".join(c.location for c in res.candidates[:5])])
        plan.append((pl, mapped))
        print(f"  {pl['name']}: {len(mapped)}/{len(pl['tracks'])} matched")

    out = Path(args.report).expanduser() if args.report else (
        desktop_or_home() / f"mixxx_import_package_{now_stamp()}.csv"
    )
    write_csv(out, ["playlist", "position", "source_location", "match_kind",
                    "target_track_id", "target_location", "candidates"], report)
    print(f"Report: {out}")

    if not args.apply:
        print("DRY-RUN: no playlists created. Re-run with --apply to import.")
        dst.close()
        return 0

    backup = backup_db(args.target, "before_import_package")
    print(f"Backup: {backup}")
    dst.execute("PRAGMA foreign_keys = OFF")
    pl_cols = table_columns(dst, "Playlists")
    pt_cols = table_columns(dst, "PlaylistTracks")
    pos = dst.execute("SELECT COALESCE(MAX(position),0) FROM Playlists").fetchone()[0]
    ts = _dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    for pl, mapped in plan:
        if not mapped:
            continue
        name = ensure_unique_playlist_name(dst, f"{args.prefix}{pl['name']}")
        pos += 1
        cols = ["name"]; vals: list[object] = [name]
        if "position" in pl_cols: cols.append("position"); vals.append(pos)
        if "hidden" in pl_cols: cols.append("hidden"); vals.append(0)
        if "date_created" in pl_cols: cols.append("date_created"); vals.append(ts)
        if "date_modified" in pl_cols: cols.append("date_modified"); vals.append(ts)
        if "locked" in pl_cols: cols.append("locked"); vals.append(0)
        cur = dst.execute(
            f"INSERT INTO Playlists ({','.join(cols)}) VALUES ({','.join('?' * len(vals))})",
            vals,
        )
        pid = cur.lastrowid
        for order, (_src_pos, tid) in enumerate(mapped, 1):
            tcols = ["playlist_id", "track_id", "position"]
            tvals: list[object] = [pid, tid, order]
            if "pl_datetime_added" in pt_cols:
                tcols.append("pl_datetime_added"); tvals.append(ts)
            dst.execute(
                f"INSERT INTO PlaylistTracks ({','.join(tcols)}) "
                f"VALUES ({','.join('?' * len(tvals))})",
                tvals,
            )
        print(f"Created playlist '{name}' with {len(mapped)} tracks")
    dst.commit()
    dst.close()
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="mixxx_core.py",
        description="Advanced helpers for the Mixxx Library Toolkit. "
                    "All write commands are dry-run unless --apply is given.",
    )
    sub = p.add_subparsers(dest="command", required=True)

    h = sub.add_parser("health", help="Library health report (read-only)")
    h.add_argument("--db", required=True)
    h.add_argument("--out-dir", default=None)
    h.set_defaults(func=cmd_health)

    r = sub.add_parser("restore-missing", help="Restore fs_deleted tracks whose files exist")
    r.add_argument("--db", required=True)
    r.add_argument("--apply", action="store_true")
    r.set_defaults(func=cmd_restore_missing)

    s = sub.add_parser("sync-playlists", help="Import playlists from another Mixxx DB")
    s.add_argument("--source", required=True)
    s.add_argument("--target", required=True)
    s.add_argument("--playlists", default=None, help="Comma-separated playlist names")
    s.add_argument("--all", action="store_true")
    s.add_argument("--map", action="append", default=[], metavar="OLD=NEW")
    s.add_argument("--prefix", default="")
    s.add_argument("--report", default=None)
    s.add_argument("--apply", action="store_true")
    s.set_defaults(func=cmd_sync_playlists)

    m = sub.add_parser("migrate", help="Rewrite paths using root mappings")
    m.add_argument("--db", required=True)
    m.add_argument("--map", action="append", required=True, metavar="OLD=NEW")
    m.add_argument("--clear-hashes", action="store_true")
    m.add_argument("--apply", action="store_true")
    m.set_defaults(func=cmd_migrate)

    d = sub.add_parser("duplicates", help="Report duplicate track entries")
    d.add_argument("--db", required=True)
    d.add_argument("--report", default=None)
    d.set_defaults(func=cmd_duplicates)

    e = sub.add_parser("export-package", help="Export playlists to a portable JSON package")
    e.add_argument("--source", required=True)
    e.add_argument("--output", required=True)
    e.add_argument("--playlists", default=None)
    e.add_argument("--all", action="store_true")
    e.add_argument("--map", action="append", default=[], metavar="OLD=NEW")
    e.set_defaults(func=cmd_export_package)

    i = sub.add_parser("import-package", help="Import a portable JSON package")
    i.add_argument("--package", required=True)
    i.add_argument("--target", required=True)
    i.add_argument("--map", action="append", default=[], metavar="OLD=NEW")
    i.add_argument("--prefix", default="")
    i.add_argument("--report", default=None)
    i.add_argument("--apply", action="store_true")
    i.set_defaults(func=cmd_import_package)

    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except BrokenPipeError:
        return 0
    except sqlite3.Error as exc:
        print(f"SQLite error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
