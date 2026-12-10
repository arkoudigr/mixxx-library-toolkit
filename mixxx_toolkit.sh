#!/bin/bash

# Global database localization (Normal & Sandbox)
PATH_NORMAL="$HOME/Library/Application Support/Mixxx/mixxxdb.sqlite"
PATH_SANDBOX="$HOME/Library/Containers/org.mixxx.mixxx/Data/Library/Application Support/Mixxx/mixxxdb.sqlite"

if [ -f "$PATH_SANDBOX" ]; then
    DB_PATH="$PATH_SANDBOX"
    DB_LABEL="Sandboxed"
elif [ -f "$PATH_NORMAL" ]; then
    DB_PATH="$PATH_NORMAL"
    DB_LABEL="Normal"
else
    DB_PATH=""
    DB_LABEL=""
fi

sql_escape() {
    printf "%s" "${1//\'/\'\'}"
}

make_backup() {
    if [ ! -f "$DB_PATH" ]; then
        echo "❌ Database not found."
        return 1
    fi
    CURRENT_DATE=$(date +"%Y%m%d_%H%M%S")
    BACKUP_FULL_PATH="$HOME/Desktop/mixxxdb_backup_${CURRENT_DATE}.sqlite"
    cp "$DB_PATH" "$BACKUP_FULL_PATH"
    echo "🔒 Automatic backup created on Desktop: mixxxdb_backup_${CURRENT_DATE}.sqlite"
    return 0
}

# ---------------------------------------------------------------------
# SHARED HELPERS (Python core + safety checks)
# ---------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
CORE="$SCRIPT_DIR/mixxx_core.py"

find_python() {
    if command -v python3 >/dev/null 2>&1; then
        PYTHON="python3"; return 0
    fi
    if command -v python >/dev/null 2>&1 && python -c 'import sys; sys.exit(0 if sys.version_info[0]==3 else 1)' >/dev/null 2>&1; then
        PYTHON="python"; return 0
    fi
    return 1
}

install_python() {
    echo "⚠️  Python 3 is required for the advanced features and was not found."
    echo "   You can install it automatically or manually."
    if command -v brew >/dev/null 2>&1; then
        read -p "👉 Install Python 3 now with Homebrew? [y/N]: " ans
        if [[ "$ans" =~ ^[Yy]$ ]]; then
            brew install python && return 0
        fi
        echo "   Manual: brew install python"
    elif command -v apt >/dev/null 2>&1; then
        read -p "👉 Install Python 3 now with apt? [y/N]: " ans
        if [[ "$ans" =~ ^[Yy]$ ]]; then
            sudo apt update && sudo apt install -y python3 && return 0
        fi
        echo "   Manual: sudo apt install python3"
    elif command -v dnf >/dev/null 2>&1; then
        read -p "👉 Install Python 3 now with dnf? [y/N]: " ans
        if [[ "$ans" =~ ^[Yy]$ ]]; then
            sudo dnf install -y python3 && return 0
        fi
        echo "   Manual: sudo dnf install python3"
    elif command -v pacman >/dev/null 2>&1; then
        read -p "👉 Install Python 3 now with pacman? [y/N]: " ans
        if [[ "$ans" =~ ^[Yy]$ ]]; then
            sudo pacman -S --noconfirm python && return 0
        fi
        echo "   Manual: sudo pacman -S python"
    else
        echo "   Please install Python 3 from https://www.python.org/downloads/"
    fi
    return 1
}

ensure_python() {
    if find_python; then
        return 0
    fi
    install_python || {
        echo "❌ Advanced features need Python 3. Returning to menu."
        return 1
    }
    find_python || { echo "❌ Python still not found."; return 1; }
    return 0
}

ensure_core() {
    if [ ! -f "$CORE" ]; then
        echo "❌ Advanced helper not found: $CORE"
        echo "   Make sure mixxx_core.py sits next to this toolkit script."
        return 1
    fi
    ensure_python || return 1
    return 0
}

require_mixxx_closed() {
    if pgrep -x Mixxx >/dev/null 2>&1 || pgrep -f "org.mixxx.Mixxx" >/dev/null 2>&1; then
        echo "⚠️  Mixxx appears to be running. Close Mixxx before applying changes."
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------
# TOOL 1: FAST RELINK PLAYLISTS
# ---------------------------------------------------------------------
relink_only_playlists() {
    echo ""
    echo "--- ⚡ Tool: Quick Relink ONLY for Playlists ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    echo "👉 Drag and drop the NEW FOLDER containing your music files:"
    read -r NEW_DIR
    NEW_DIR="${NEW_DIR%\"}"; NEW_DIR="${NEW_DIR#\"}"

    if [ ! -d "$NEW_DIR" ]; then
        echo "❌ The folder does not exist. Canceling."
        return
    fi

    make_backup
    echo "🔄 Quick scan ONLY of tracks that belong to playlists..."

    sqlite3 "$DB_PATH" "SELECT DISTINCT tl.id, tl.location FROM track_locations tl JOIN PlaylistTracks pt ON tl.id = pt.track_id;" | while read -r line; do
        if [ -n "$line" ]; then
            track_id=$(echo "$line" | cut -d'|' -f1)
            track_path=$(echo "$line" | cut -d'|' -f2)
            filename=$(basename "$track_path")

            if [ ! -f "$track_path" ]; then
                found_path=$(find "$NEW_DIR" -type f -name "$filename" -print -quit)
                if [ -n "$found_path" ]; then
                    echo "🔗 Link to playlist track: $filename"
                    sqlite3 "$DB_PATH" "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$found_path' WHERE id = $track_id;"
                fi
            fi
        fi
    done
    echo "✅ Quick Relink of Playlists completed!"
}

# ---------------------------------------------------------------------
# TOOL 2: UNIVERSAL RELINK LIBRARY
# ---------------------------------------------------------------------
relink_all_library() {
    echo ""
    echo "--- 📁 Tool: Global Relink of the entire Library ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    echo "👉 Drag and drop the NEW FOLDER containing your music files:"
    read -r NEW_DIR
    NEW_DIR="${NEW_DIR%\"}"; NEW_DIR="${NEW_DIR#\"}"

    if [ ! -d "$NEW_DIR" ]; then
        echo "❌ The folder does not exist. Canceling."
        return
    fi

    make_backup
    echo "🔄 Scanning the entire database (this will take longer)..."

    sqlite3 "$DB_PATH" "SELECT id, location FROM track_locations;" | while read -r line; do
        if [ -n "$line" ]; then
            track_id=$(echo "$line" | cut -d'|' -f1)
            track_path=$(echo "$line" | cut -d'|' -f2)
            filename=$(basename "$track_path")

            if [ ! -f "$track_path" ]; then
                found_path=$(find "$NEW_DIR" -type f -name "$filename" -print -quit)
                if [ -n "$found_path" ]; then
                    echo "🔗 Fixed: $filename"
                    sqlite3 "$DB_PATH" "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$found_path' WHERE id = $track_id;"
                fi
            fi
        fi
    done
    echo "✅ Library Relink was successfully completed!"
}

# ---------------------------------------------------------------------
# TOOL 3: REAL MISSING TRACKS CLEANING (SCAN & DELETE)
# ---------------------------------------------------------------------
clean_library() {
    echo ""
    echo "--- 🧹 Tool: Cleaning Missing Tracks & VACUUM ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    make_backup
    echo "⚡ Starting actual file check on disk..."
    ids_to_delete=()

    # We check if the path that the database says actually exists on your hard drive.
    while read -r line; do
        if [ -n "$line" ]; then
            track_id=$(echo "$line" | cut -d'|' -f1)
            track_path=$(echo "$line" | cut -d'|' -f2)
            
            if [ ! -f "$track_path" ]; then
                echo "❌ Missing from the hard disk: $track_path"
                ids_to_delete+=("$track_id")
            fi
        fi
    done < <(sqlite3 "$DB_PATH" "SELECT id, location FROM track_locations;")

    if [ ${#ids_to_delete[@]} -gt 0 ]; then
        echo "--------------------------------------------------"
        echo "🔎 Found ${#ids_to_delete[@]} dead records (that don't exist anywhere)."
        read -p "⚠️  Do you want me to proceed with deleting them from the database?[y/N]: " confirm
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            comma_separated_ids=$(IFS=,; echo "${ids_to_delete[*]}")
            
            sqlite3 "$DB_PATH" <<EOF
PRAGMA foreign_keys = OFF;
DELETE FROM track_locations WHERE id IN ($comma_separated_ids);
DELETE FROM library WHERE id NOT IN (SELECT id FROM track_locations);
DELETE FROM PlaylistTracks WHERE track_id NOT IN (SELECT id FROM track_locations);
DELETE FROM crate_tracks WHERE track_id NOT IN (SELECT id FROM track_locations) AND EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name='crate_tracks');
PRAGMA foreign_keys = ON;
VACUUM;
EOF
            echo "🎉 The library was cleaned and the base was compressed with VACUUM!"
        else
            echo "❌ The deletion was canceled."
        fi
    else
        echo "✨ All files are normally present on the disk!"
    fi
}

# ---------------------------------------------------------------------
# TOOL 4: EXPORT PLAYLISTS TO M3U8
# ---------------------------------------------------------------------
export_playlists_m3u8() {
    echo ""
    echo "--- 🎶 Tool: Export Playlists to M3U8 ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    mkdir -p ~/Desktop/mixxx_playlists
    playlists=$(sqlite3 "$DB_PATH" "SELECT name FROM Playlists;")

    echo "$playlists" | while read -r playlist; do
        if [ -n "$playlist" ]; then
            safe_playlist=${playlist//\"/\"\"}
            echo "#EXTM3U" > "$HOME/Desktop/mixxx_playlists/${playlist}.m3u8"
            paths=$(sqlite3 "$DB_PATH" "SELECT track_locations.location FROM Playlists JOIN PlaylistTracks ON Playlists.id = PlaylistTracks.playlist_id JOIN track_locations ON PlaylistTracks.track_id = track_locations.id WHERE Playlists.name=\"${safe_playlist}\" ORDER BY PlaylistTracks.position;")
            echo "$paths" | while read -r track_path; do
                if [ -n "$track_path" ]; then
                    echo "$track_path" >> "$HOME/Desktop/mixxx_playlists/${playlist}.m3u8"
                fi
            done
            echo "📤 The list was extracted: ${playlist}.m3u8"
        fi
    done
    echo "✅ The lists were saved in the 'mixxx_playlists' folder on the Desktop!"
}

# ---------------------------------------------------------------------
# TOOL 5: RESTORE / PURGE MISSING TRACKS
# ---------------------------------------------------------------------
fix_missing_tracks() {
    echo ""
    echo "--- 🩹 Tool: Restore valid / purge invalid Missing Tracks ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    if [ ! -f "$DB_PATH" ]; then
        echo "❌ Database not found."
        return
    fi

    make_backup || return

    echo "🔎 Checking tracks marked as missing (fs_deleted=1)..."
    restored_ids=()
    purge_ids=()

    while IFS= read -r line; do
        if [ -n "$line" ]; then
            track_id=${line%%|*}
            track_path=${line#*|}
            if [ -f "$track_path" ]; then
                echo "✅ Restorable (file exists): $track_path"
                restored_ids+=("$track_id")
            else
                echo "❌ Still missing from disk: $track_path"
                purge_ids+=("$track_id")
            fi
        fi
    done < <(sqlite3 "$DB_PATH" "SELECT id, location FROM track_locations WHERE fs_deleted = 1;")

    restored_count=${#restored_ids[@]}
    purge_count=${#purge_ids[@]}

    if [ "$restored_count" -eq 0 ] && [ "$purge_count" -eq 0 ]; then
        echo "✨ No tracks are currently marked as missing."
        return
    fi

    if [ "$restored_count" -gt 0 ]; then
        comma_restored=$(IFS=,; echo "${restored_ids[*]}")
        sqlite3 "$DB_PATH" "UPDATE track_locations SET fs_deleted = 0, needs_verification = 0 WHERE id IN ($comma_restored);"
        echo "🎉 Restored $restored_count track(s) to the normal library."
    else
        echo "ℹ️ No missing-marked tracks had a valid file on disk."
    fi

    if [ "$purge_count" -gt 0 ]; then
        echo "--------------------------------------------------"
        echo "🔎 Found $purge_count missing-marked track(s) whose files do not exist on disk."
        read -p "⚠️  Do you want to purge these dead records from the database? [y/N]: " confirm
        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            comma_purge=$(IFS=,; echo "${purge_ids[*]}")
            sqlite3 "$DB_PATH" <<EOF
PRAGMA foreign_keys = OFF;
DELETE FROM track_locations WHERE id IN ($comma_purge);
DELETE FROM library WHERE id NOT IN (SELECT id FROM track_locations);
DELETE FROM PlaylistTracks WHERE track_id NOT IN (SELECT id FROM track_locations);
DELETE FROM crate_tracks WHERE track_id NOT IN (SELECT id FROM track_locations) AND EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name='crate_tracks');
PRAGMA foreign_keys = ON;
VACUUM;
EOF
            echo "🗑️ Purged $purge_count dead missing-track record(s) and compacted the database."
        else
            echo "❌ Purge canceled. Restored tracks (if any) were kept."
        fi
    fi
}

# ---------------------------------------------------------------------
# TOOL 6: SMART RELINK (BROKEN PATHS, SIZE-BASED PROPOSALS)
# ---------------------------------------------------------------------
smart_relink() {
    echo ""
    echo "--- 🧠 Tool: Smart Relink broken paths (size-based proposals) ---"
    if [ -z "$DB_PATH" ]; then
        echo "👉 Drag and drop the mixxxdb.sqlite file here and press Enter:"
        read -r DB_PATH
        DB_PATH="${DB_PATH%\"}"; DB_PATH="${DB_PATH#\"}"
        DB_LABEL="Custom"
    fi

    if [ ! -f "$DB_PATH" ]; then
        echo "❌ Database not found."
        return
    fi

    echo "👉 Drag and drop the FOLDER to scan for matching music files:"
    read -r NEW_DIR
    NEW_DIR="${NEW_DIR%\"}"; NEW_DIR="${NEW_DIR#\"}"

    if [ ! -d "$NEW_DIR" ]; then
        echo "❌ The folder does not exist. Canceling."
        return
    fi

    make_backup || return

    echo "🔎 Scanning for broken paths and proposing matches by file size..."
    match_ids=()
    match_paths=()
    match_oldpaths=()
    ambiguous_count=0
    nomatch_count=0
    broken_count=0
    skipped_nosize=0

    while IFS= read -r line; do
        [ -z "$line" ] && continue
        track_id=${line%%|*}
        rest=${line#*|}
        track_path=${rest%%|*}
        filesize=${rest#*|}

        if [ -f "$track_path" ]; then
            continue
        fi
        broken_count=$((broken_count + 1))

        if [ -z "$filesize" ] || [ "$filesize" = "0" ] || ! [[ "$filesize" =~ ^[0-9]+$ ]]; then
            echo "⚠️  No usable file size in DB, skipping: $track_path"
            skipped_nosize=$((skipped_nosize + 1))
            continue
        fi

        candidates=()
        while IFS= read -r cand; do
            [ -n "$cand" ] && candidates+=("$cand")
        done < <(find "$NEW_DIR" -type f -size "${filesize}c" 2>/dev/null)

        cand_count=${#candidates[@]}
        if [ "$cand_count" -eq 1 ]; then
            echo "✅ Proposal: $track_path"
            echo "      -> ${candidates[0]}"
            match_ids+=("$track_id")
            match_paths+=("${candidates[0]}")
            match_oldpaths+=("$track_path")
        elif [ "$cand_count" -gt 1 ]; then
            echo "❓ Ambiguous ($cand_count matches, same size ${filesize} bytes): $track_path"
            for c in "${candidates[@]}"; do
                echo "      - $c"
            done
            ambiguous_count=$((ambiguous_count + 1))
        else
            echo "❌ No size match found: $track_path"
            nomatch_count=$((nomatch_count + 1))
        fi
    done < <(sqlite3 "$DB_PATH" "SELECT id, location, filesize FROM track_locations;")

    unique_count=${#match_ids[@]}
    echo "--------------------------------------------------"
    echo "Summary: broken=$broken_count, unique proposals=$unique_count, ambiguous=$ambiguous_count, no match=$nomatch_count, skipped(no size)=$skipped_nosize"

    if [ "$unique_count" -eq 0 ]; then
        echo "ℹ️ No unique proposals to apply."
        return
    fi

    read -p "⚠️  Apply $unique_count unique relink proposal(s)? [y/N]: " confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        applied=0
        i=0
        while [ $i -lt $unique_count ]; do
            tid=${match_ids[$i]}
            newp=${match_paths[$i]}
            safe_path=$(sql_escape "$newp")
            sqlite3 "$DB_PATH" "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$safe_path', fs_deleted = 0, needs_verification = 0 WHERE id = $tid;"
            applied=$((applied + 1))
            i=$((i + 1))
        done
        echo "🎉 Applied $applied relink(s). (Entries keep their IDs/playlists/cues/metadata.)"
    else
        echo "❌ No changes applied."
    fi
}

# ---------------------------------------------------------------------
# ADVANCED TOOL A: LIBRARY HEALTH REPORT (read-only)
# ---------------------------------------------------------------------
advanced_health() {
    echo ""
    echo "--- 🩺 Advanced: Library Health Report (read-only) ---"
    ensure_core || return
    echo "👉 Database to analyze (Enter = current: $DB_PATH):"
    read -r db
    db="${db%\"}"; db="${db#\"}"
    [ -z "$db" ] && db="$DB_PATH"
    if [ ! -f "$db" ]; then
        echo "❌ Database not found: $db"
        return
    fi
    "$PYTHON" "$CORE" health --db "$db"
}

# ---------------------------------------------------------------------
# ADVANCED TOOL B: CROSS-DB PLAYLIST SYNC
# ---------------------------------------------------------------------
advanced_sync() {
    echo ""
    echo "--- 🔄 Advanced: Sync playlists from another Mixxx DB ---"
    ensure_core || return
    echo "SOURCE = the other machine's mixxxdb.sqlite (read-only)."
    echo "👉 Path to SOURCE mixxxdb.sqlite (or drag & drop):"
    read -r src
    src="${src%\"}"; src="${src#\"}"
    if [ ! -f "$src" ]; then
        echo "❌ Source database not found."
        return
    fi
    echo "👉 Path to TARGET mixxxdb.sqlite (Enter = current: $DB_PATH):"
    read -r tgt
    tgt="${tgt%\"}"; tgt="${tgt#\"}"
    [ -z "$tgt" ] && tgt="$DB_PATH"
    if [ ! -f "$tgt" ]; then
        echo "❌ Target database not found."
        return
    fi
    echo "👉 Optional path root mapping OLD=NEW (e.g. /home/john/Music=/Users/john/Music)."
    echo "   Leave blank if not needed:"
    read -r map
    echo "👉 Playlist name(s) to sync, comma-separated (blank = ALL playlists):"
    read -r pls
    echo "👉 Prefix for imported playlist names (e.g. 'John '). Blank = none:"
    read -r prefix

    args=(sync-playlists --source "$src" --target "$tgt")
    [ -n "$map" ] && args+=(--map "$map")
    if [ -n "$pls" ]; then
        args+=(--playlists "$pls")
    else
        args+=(--all)
    fi
    [ -n "$prefix" ] && args+=(--prefix "$prefix")

    echo ""
    echo "🔎 DRY-RUN (nothing will be written yet)..."
    "$PYTHON" "$CORE" "${args[@]}" || return
    echo ""
    read -p "⚠️  Apply these playlist imports now? [y/N]: " apply
    if [[ "$apply" =~ ^[Yy]$ ]]; then
        require_mixxx_closed || return
        "$PYTHON" "$CORE" "${args[@]}" --apply
    else
        echo "❌ No changes applied (dry-run only)."
    fi
}

# ---------------------------------------------------------------------
# ADVANCED TOOL C: LIBRARY PATH MIGRATION
# ---------------------------------------------------------------------
advanced_migrate() {
    echo ""
    echo "--- 🧭 Advanced: Migrate library paths (root translation) ---"
    ensure_core || return
    echo "👉 Database to migrate (Enter = current: $DB_PATH):"
    read -r db
    db="${db%\"}"; db="${db#\"}"
    [ -z "$db" ] && db="$DB_PATH"
    if [ ! -f "$db" ]; then
        echo "❌ Database not found: $db"
        return
    fi
    echo "Enter one or more root mappings as OLD=NEW."
    echo "Example: /home/john=/Users/john"
    echo "Example: /Volumes/Macintosh HD/Users/john=/Users/john"
    echo "Type a blank line when done."
    maps=()
    while true; do
        read -r m
        [ -z "$m" ] && break
        maps+=(--map "$m")
    done
    if [ ${#maps[@]} -eq 0 ]; then
        echo "❌ No mappings given. Canceling."
        return
    fi
    echo ""
    echo "🔎 DRY-RUN (nothing will be written yet)..."
    "$PYTHON" "$CORE" migrate --db "$db" "${maps[@]}" || return
    echo ""
    read -p "⚠️  Apply these path migrations now? [y/N]: " apply
    if [[ "$apply" =~ ^[Yy]$ ]]; then
        require_mixxx_closed || return
        "$PYTHON" "$CORE" migrate --db "$db" "${maps[@]}" --apply
    else
        echo "❌ No changes applied (dry-run only)."
    fi
}

# ---------------------------------------------------------------------
# ADVANCED TOOL D: DUPLICATE TRACK REPORT (read-only)
# ---------------------------------------------------------------------
advanced_duplicates() {
    echo ""
    echo "--- 👯 Advanced: Duplicate track report (read-only) ---"
    ensure_core || return
    echo "👉 Database to analyze (Enter = current: $DB_PATH):"
    read -r db
    db="${db%\"}"; db="${db#\"}"
    [ -z "$db" ] && db="$DB_PATH"
    if [ ! -f "$db" ]; then
        echo "❌ Database not found: $db"
        return
    fi
    "$PYTHON" "$CORE" duplicates --db "$db"
}

# ---------------------------------------------------------------------
# ADVANCED TOOL E: PORTABLE PLAYLIST PACKAGE (export / import)
# ---------------------------------------------------------------------
advanced_package() {
    echo ""
    echo "--- 📦 Advanced: Portable playlist package ---"
    ensure_core || return
    echo "1) Export playlists to a package (JSON)"
    echo "2) Import a package into this library"
    read -p "Choose [1-2]: " mode
    case "$mode" in
        1)
            echo "👉 Source database (Enter = current: $DB_PATH):"
            read -r src
            src="${src%\"}"; src="${src#\"}"
            [ -z "$src" ] && src="$DB_PATH"
            [ -f "$src" ] || { echo "❌ Database not found."; return; }
            read -p "Output package path (Enter = Desktop/mixxx_playlists.json): " out
            out="${out%\"}"; out="${out#\"}"
            [ -z "$out" ] && out="$HOME/Desktop/mixxx_playlists.json"
            echo "👉 Playlist name(s) comma-separated (blank = ALL):"
            read -r pls
            args=(export-package --source "$src" --output "$out")
            if [ -n "$pls" ]; then args+=(--playlists "$pls"); else args+=(--all); fi
            "$PYTHON" "$CORE" "${args[@]}"
            ;;
        2)
            read -p "👉 Package path (or drag & drop): " pkg
            pkg="${pkg%\"}"; pkg="${pkg#\"}"
            [ -f "$pkg" ] || { echo "❌ Package not found."; return; }
            echo "👉 Target database (Enter = current: $DB_PATH):"
            read -r tgt
            tgt="${tgt%\"}"; tgt="${tgt#\"}"
            [ -z "$tgt" ] && tgt="$DB_PATH"
            [ -f "$tgt" ] || { echo "❌ Database not found."; return; }
            read -p "Prefix for imported playlist names (blank = none): " prefix
            args=(import-package --package "$pkg" --target "$tgt")
            [ -n "$prefix" ] && args+=(--prefix "$prefix")
            echo ""
            echo "🔎 DRY-RUN (nothing will be written yet)..."
            "$PYTHON" "$CORE" "${args[@]}" || return
            echo ""
            read -p "⚠️  Apply this import now? [y/N]: " apply
            if [[ "$apply" =~ ^[Yy]$ ]]; then
                require_mixxx_closed || return
                "$PYTHON" "$CORE" "${args[@]}" --apply
            else
                echo "❌ No changes applied (dry-run only)."
            fi
            ;;
        *) echo "❌ Invalid choice." ;;
    esac
}

# ---------------------------------------------------------------------
# ADVANCED TOOL F: RSYNC MUSIC FOLDER SYNC
# ---------------------------------------------------------------------
advanced_rsync() {
    echo ""
    echo "--- 🚚 Advanced: rsync music folder sync ---"
    if ! command -v rsync >/dev/null 2>&1; then
        echo "❌ rsync was not found on this system."
        echo "   macOS: install with 'brew install rsync' (or use the built-in one)."
        return
    fi
    echo "Source and destination can be local paths or user@host:/path."
    read -p "👉 SOURCE (e.g. /Users/john/Music/): " src
    src="${src%\"}"; src="${src#\"}"
    [ -z "$src" ] && { echo "❌ Source is required."; return; }
    read -p "👉 DESTINATION (e.g. john@office-pc:/home/john/Music/): " dst
    dst="${dst%\"}"; dst="${dst#\"}"
    [ -z "$dst" ] && { echo "❌ Destination is required."; return; }
    echo "ℹ️  A trailing slash on SOURCE means 'copy contents', not the folder itself."
    read -p "🔄 Delete extra files at the destination (--delete)? [y/N]: " del
    flags=(-av --progress)
    [[ "$del" =~ ^[Yy]$ ]] && flags+=(--delete)
    echo ""
    echo "🔎 DRY-RUN (--dry-run, nothing will be transferred)..."
    rsync "${flags[@]}" --dry-run "$src" "$dst" || return
    echo ""
    read -p "⚠️  Run the real transfer now? [y/N]: " go
    if [[ "$go" =~ ^[Yy]$ ]]; then
        rsync "${flags[@]}" "$src" "$dst"
        echo "🎉 rsync transfer finished."
    else
        echo "❌ No files transferred (dry-run only)."
    fi
}

# ---------------------------------------------------------------------
# MAIN APPLICATION MENU
# ---------------------------------------------------------------------
while true; do
    echo "▗▖  ▗▖▗▄▄▄▖▗▖  ▗▖▗▖  ▗▖▗▖  ▗▖    ▗▖   ▗▄▄▄▖▗▄▄▖ ▗▄▄▖  ▗▄▖ ▗▄▄▖▗▖  ▗▖    ";
    echo "▐▛▚▞▜▌  █   ▝▚▞▘  ▝▚▞▘  ▝▚▞▘     ▐▌     █  ▐▌ ▐▌▐▌ ▐▌▐▌ ▐▌▐▌ ▐▌▝▚▞▘     ";
    echo "▐▌  ▐▌  █    ▐▌    ▐▌    ▐▌      ▐▌     █  ▐▛▀▚▖▐▛▀▚▖▐▛▀▜▌▐▛▀▚▖ ▐▌      ";
    echo "▐▌  ▐▌▗▄█▄▖▗▞▘▝▚▖▗▞▘▝▚▖▗▞▘▝▚▖    ▐▙▄▄▖▗▄█▄▖▐▙▄▞▘▐▌ ▐▌▐▌ ▐▌▐▌ ▐▌ ▐▌      ";
    echo "                                                                        ";
    echo "                                                                        ";
    echo "                                                                        ";
    echo "                ▗▄▄▄▖▗▄▖  ▗▄▖ ▗▖   ▗▖ ▗▖▗▄▄▄▖▗▄▄▄▖                      ";
    echo "                  █ ▐▌ ▐▌▐▌ ▐▌▐▌   ▐▌▗▞▘  █    █                        ";
    echo "                  █ ▐▌ ▐▌▐▌ ▐▌▐▌   ▐▛▚▖   █    █                        ";
    echo "                  █ ▝▚▄▞▘▝▚▄▞▘▐▙▄▄▖▐▌ ▐▌▗▄█▄▖  █                        ";
    echo "                                                                        ";
    echo "                                                                        ";
    echo "                                                                        ";
    echo "========================================================================"
    echo "                       MIXXX LIBRARY TOOLKIT                            "
    echo "========================================================================"
    if [ -n "$DB_PATH" ]; then
        if [ -n "$DB_LABEL" ]; then
            echo " 🎯 Found dbase: $DB_LABEL ($DB_PATH)"
        else
            echo " 🎯 Found dbase: $DB_PATH"
        fi
    else
        echo " ⚠️  No dbase was automatically detected."
    fi
    echo "========================================================================"
    echo "1) ⚡ Fast Relink PLAYLISTS (Correction of playlists ONLY)"
    echo "2) 📁 Universal Relink LIBRARY (Fix the entire library)"
    echo "3) 🧹 Clean Missing Tracks (Real Cleaning & VACUUM)"
    echo "4) 🎶 Export Playlists (Export all lists to M3U8)"
    echo "5) 🩹 Restore/Purge Missing Tracks (Unmark valid, purge dead)"
    echo "6) 🧠 Smart Relink (Scan broken paths, size-based proposals)"
    echo "-----------------------------------------------------------------------"
    echo "7) 🩺 Library Health Report (read-only)"
    echo "8) 🔄 Sync Playlists from another Mixxx DB (dry-run first)"
    echo "9) 🧭 Migrate Library Paths (root translation, dry-run first)"
    echo "10) 👯 Find Duplicate Tracks (read-only report)"
    echo "11) 📦 Export/Import Playlist Package (portable JSON)"
    echo "12) 🚚 rsync Music Folder Sync (dry-run first)"
    echo "-----------------------------------------------------------------------"
    echo "13) 💾 Quick Backup"
    echo "14) ❌ Exit"
    echo "========================================================================="
    read -p "Please select an action [1-14]: " menu_choice

    case $menu_choice in
        1) relink_only_playlists ;;
        2) relink_all_library ;;
        3) clean_library ;;
        4) export_playlists_m3u8 ;;
        5) fix_missing_tracks ;;
        6) smart_relink ;;
        7) advanced_health ;;
        8) advanced_sync ;;
        9) advanced_migrate ;;
        10) advanced_duplicates ;;
        11) advanced_package ;;
        12) advanced_rsync ;;
        13) make_backup ;;
        14) echo "Good luck with your mixes! Goodbye."; exit 0 ;;
        *) echo "❌ Invalid selection. Please try again." ;;
    esac
    echo ""
done