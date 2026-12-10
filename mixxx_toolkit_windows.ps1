[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$DB_PATH = "$env:USERPROFILE\AppData\Local\Mixxx\mixxxdb.sqlite"
$DESKTOP = "$env:USERPROFILE\Desktop"

$fso = New-Object -ComObject Scripting.FileSystemObject

function Make-Backup {
    if (-not $fso.FileExists($DB_PATH)) {
        Write-Host "❌ Database not found: $DB_PATH" -ForegroundColor Red
        return $false
    }
    $date = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupPath = "$DESKTOP\mixxxdb_backup_$date.sqlite"
    Copy-Item -LiteralPath $DB_PATH -Destination $backupPath -Force
    Write-Host "🔒 Backup created on Desktop!" -ForegroundColor Green
    return $true
}

function Relink-Playlists {
    Write-Host "--- ⚡ Fast Relink PLAYLISTS (Windows) ---"
    $newDir = (Read-Host "👉 Drag and drop or enter the NEW FOLDER containing your playlist tracks").Trim('"')
    if (-not ($fso.FolderExists($newDir))) { Write-Host "❌ Folder does not exist." -ForegroundColor Red; return }
    Make-Backup
    
    $querySelect = "SELECT DISTINCT tl.id, tl.location FROM track_locations tl JOIN PlaylistTracks pt ON tl.id = pt.track_id;"
    $tracks = sqlite3 $DB_PATH $querySelect
    
    foreach ($track in $tracks) {
        if ($track -match "(.+)\|(.+)") {
            $id = $Matches[1]; $path = $Matches[2]
            $filename = Split-Path $path -Leaf
            $winPath = $path.Replace("/", "\")
            if (-not ($fso.FileExists($winPath))) {
                $found = Get-ChildItem -Path $newDir -Filter $filename -Recurse -File | Select-Object -First 1
                if ($found) {
                    $newPath = $found.FullName.Replace("\", "/")
                    $queryUpdate = "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$newPath' WHERE id = $id;"
                    sqlite3 $DB_PATH $queryUpdate
                }
            }
        }
    }
    Write-Host "✅ Fast Playlist Relink completed successfully!" -ForegroundColor Green
}

function Relink-Library {
    Write-Host "--- 📁 Universal Relink Entire Library (Windows) ---"
    $newDir = (Read-Host "👉 Drag and drop or enter the NEW FOLDER containing all your music").Trim('"')
    if (-not ($fso.FolderExists($newDir))) { Write-Host "❌ Folder does not exist." -ForegroundColor Red; return }
    Make-Backup
    
    $querySelect = "SELECT id, location FROM track_locations;"
    $tracks = sqlite3 $DB_PATH $querySelect
    
    foreach ($track in $tracks) {
        if ($track -match "(.+)\|(.+)") {
            $id = $Matches[1]; $path = $Matches[2]
            $filename = Split-Path $path -Leaf
            $winPath = $path.Replace("/", "\")
            if (-not ($fso.FileExists($winPath))) {
                $found = Get-ChildItem -Path $newDir -Filter $filename -Recurse -File | Select-Object -First 1
                if ($found) {
                    $newPath = $found.FullName.Replace("\", "/")
                    $queryUpdate = "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$newPath' WHERE id = $id;"
                    sqlite3 $DB_PATH $queryUpdate
                }
            }
        }
    }
    Write-Host "✅ Universal Library Relink completed successfully!" -ForegroundColor Green
}

function Clean-Library {
    Write-Host "--- 🧹 Clean Missing Tracks & VACUUM (Windows) ---"
    Make-Backup
    
    $querySelect = "SELECT id, location FROM track_locations;"
    $tracks = sqlite3 $DB_PATH $querySelect
    $toDelete = @()
    
    foreach ($track in $tracks) {
        if ($track -match "(.+)\|(.+)") {
            $id = $Matches[1]; $path = $Matches[2]
            $winPath = $path.Replace("/", "\")
            
            if (-not ($fso.FileExists($winPath))) { 
                $filename = Split-Path $winPath -Leaf
                $parentDir = Split-Path $winPath -Parent
                
                # ΕΛΕΓΧΟΣ: Περιέχει το όνομα χαρακτήρες εκτός ASCII (τόνους, ñ, ελληνικά, κλπ.);
                # Το [^\x00-\x7F] πιάνει τα πάντα εκτός από απλά αγγλικά γράμματα/νούμερα
                $hasSpecialChars = $filename -match "[^\x00-\x7F]"
                
                if ($hasSpecialChars -and ($fso.FolderExists($parentDir))) {
                    # Παίρνουμε τους πρώτους 4 χαρακτήρες (π.χ. "09.Ο") για να κάνουμε match στον φάκελο
                    $prefix = if ($filename.Length -gt 4) { $filename.Substring(0, 4) } else { $filename }
                    $fileExistsUnderAlternativeName = $false
                    
                    $files = Get-ChildItem -LiteralPath $parentDir -File
                    foreach ($f in $files) {
                        # Αν στον φάκελο υπάρχει αρχείο με το ίδιο track number/ξεκίνημα, το θεωρούμε False Positive
                        if ($f.Name.StartsWith($prefix)) {
                            $fileExistsUnderAlternativeName = $true
                            break
                        }
                    }
                    
                    if ($fileExistsUnderAlternativeName) {
                        Write-Host "✨ Safe Match (Unicode/Tone issue bypassed): $filename" -ForegroundColor Cyan
                        continue # Το σώζουμε, δεν πάει για διαγραφή!
                    }
                }
                
                Write-Host "❌ Missing from disk: $winPath" -ForegroundColor Red
                $toDelete += $id 
            }
        }
    }
    if ($toDelete.Count -gt 0) {
        Write-Host "--------------------------------------------------"
        $confirm = Read-Host "⚠️  Delete $($toDelete.Count) ghost records from database? [y/N]"
        if ($confirm -eq 'y' -or $confirm -eq 'Y') {
            $ids = $toDelete -join ","
            $queryClean = "PRAGMA foreign_keys = OFF; DELETE FROM track_locations WHERE id IN ($ids); DELETE FROM library WHERE id NOT IN (SELECT id FROM track_locations); DELETE FROM PlaylistTracks WHERE track_id NOT IN (SELECT id FROM track_locations); PRAGMA foreign_keys = ON; REINDEX; VACUUM;"
            sqlite3 $DB_PATH $queryClean
            Write-Host "🎉 Database cleaned, reindexed and compressed successfully!" -ForegroundColor Green
        }
    } else {
        Write-Host "✨ Library is clean! No missing files found." -ForegroundColor Green
    }
}

function Export-Playlists {
    Write-Host "--- 🎶 Export Playlists to M3U8 (Hybrid Fix) ---"
    $outDir = "$DESKTOP\mixxx_playlists_windows"
    
    if (-not ($fso.FolderExists($outDir))) {
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    }
    
    # 1. Παίρνουμε τα ονόματα των playlists σε καθαρό string array
    $playlists = sqlite3 $DB_PATH "SELECT name FROM Playlists;"
    $utf8NoBOM = New-Object System.Text.UTF8Encoding($false)
    
    foreach ($playlist in $playlists) {
        if ($playlist) {
            $safePlaylistName = $playlist -replace '[\\/:*?"<>|]', '_'
            $outFile = "$outDir\$safePlaylistName.m3u8"
            
            # Προετοιμασία της λίστας εγγραφής
            $m3uLines = [System.Collections.Generic.List[string]]::new()
            $m3uLines.Add("#EXTM3U")
            
            # 2. Τρέχουμε το query περνώντας τις ρυθμίσεις της SQLite απευθείας με -cmd (Χωρίς αρχεία!)
            $query = "SELECT tl.location FROM Playlists p JOIN PlaylistTracks pt ON p.id = pt.playlist_id JOIN track_locations tl ON pt.track_id = tl.id WHERE p.name='$playlist' ORDER BY pt.position;"
            $rawPaths = sqlite3 -cmd ".headers off" -cmd ".mode list" $DB_PATH $query
            
            foreach ($path in $rawPaths) {
                if ($path) {
                    # Μετατροπή slashes σε Windows style (\)
                    $winPath = $path.Replace("/", "\")
                    
                    # Εξαναγκασμός σε Normalization Form C για να ενωθεί ο "σπασμένος" τόνος (NFD -> NFC)
                    # Αυτό θα μετατρέψει το "i" + "╠ü" στο κανονικό "í" που καταλαβαίνει το Notepad!
                    $normalizedPath = $winPath.Normalize([System.Text.NormalizationForm]::FormC)
                    
                    # Επιπλέον ασφάλεια: Αν για οποιοδήποτε λόγο η κονσόλα κράτησε τα ωμά raw bytes του Mojibake
                    $cleanPath = $normalizedPath `
                        -replace "i╠ü", "í" `
                        -replace "o╠ü", "ó" `
                        -replace "a╠ü", "á" `
                        -replace "e╠ü", "é" `
                        -replace "u╠ü", "ú" `
                        -replace "n╠â", "ñ" `
                        -replace "I╠ü", "Í" `
                        -replace "A╠ü", "Á"

                    $m3uLines.Add($cleanPath)
                }
            }
            
            # 3. Γράφουμε το αρχείο σε 100% καθαρό UTF-8 ΧΩΡΙΣ BOM
            [System.IO.File]::WriteAllLines($outFile, $m3uLines, $utf8NoBOM)
            Write-Host "📤 Exported: $safePlaylistName.m3u8 (Clean UTF-8)" -ForegroundColor Cyan
        }
    }
    Write-Host "`n✅ All playlists exported flawlessly to 'mixxx_playlists_windows' on your Desktop!" -ForegroundColor Green
}

function Sql-Escape([string]$s) {
    if ($null -eq $s) { return "" }
    return $s.Replace("'", "''")
}

function Ensure-DbPath {
    if (-not $script:DB_PATH -or -not (Test-Path $script:DB_PATH)) {
        $inputPath = Read-Host "👉 Drag and drop the mixxxdb.sqlite file here and press Enter"
        $script:DB_PATH = $inputPath.Trim().Trim('"')
        $script:DB_LABEL = "Custom"
    }
    if (-not (Test-Path $script:DB_PATH)) {
        Write-Host "❌ Database not found: $script:DB_PATH" -ForegroundColor Red
        return $false
    }
    return $true
}

function Fix-MissingTracks {
    Write-Host ""
    Write-Host "--- 🩹 Tool: Restore valid / purge invalid Missing Tracks (Windows) ---"
    if (-not (Ensure-DbPath)) { return }
    if (-not (Make-Backup)) { return }

    Write-Host "🔎 Checking tracks marked as missing (fs_deleted=1)..."
    $restoredIds = @()
    $purgeIds = @()
    $tracks = sqlite3 $script:DB_PATH "SELECT id, location FROM track_locations WHERE fs_deleted = 1;"
    foreach ($track in $tracks) {
        if (-not $track) { continue }
        $parts = $track -split '\|', 2
        if ($parts.Count -lt 2) { continue }
        $id = $parts[0]
        $path = $parts[1]
        if (Test-Path -LiteralPath $path) {
            Write-Host "✅ Restorable (file exists): $path" -ForegroundColor Green
            $restoredIds += $id
        } else {
            Write-Host "❌ Still missing from disk: $path" -ForegroundColor Red
            $purgeIds += $id
        }
    }

    if ($restoredIds.Count -eq 0 -and $purgeIds.Count -eq 0) {
        Write-Host "✨ No tracks are currently marked as missing." -ForegroundColor Green
        return
    }

    if ($restoredIds.Count -gt 0) {
        $ids = $restoredIds -join ","
        sqlite3 $script:DB_PATH "UPDATE track_locations SET fs_deleted = 0, needs_verification = 0 WHERE id IN ($ids);"
        Write-Host "🎉 Restored $($restoredIds.Count) track(s) to the normal library." -ForegroundColor Green
    } else {
        Write-Host "ℹ️ No missing-marked tracks had a valid file on disk."
    }

    if ($purgeIds.Count -gt 0) {
        Write-Host "--------------------------------------------------"
        Write-Host "🔎 Found $($purgeIds.Count) missing-marked track(s) whose files do not exist on disk."
        $confirm = Read-Host "⚠️  Do you want to purge these dead records from the database? [y/N]"
        if ($confirm -eq 'y' -or $confirm -eq 'Y') {
            $ids = $purgeIds -join ","
            $sql = @"
PRAGMA foreign_keys = OFF;
DELETE FROM track_locations WHERE id IN ($ids);
DELETE FROM library WHERE id NOT IN (SELECT id FROM track_locations);
DELETE FROM PlaylistTracks WHERE track_id NOT IN (SELECT id FROM track_locations);
DELETE FROM crate_tracks WHERE track_id NOT IN (SELECT id FROM track_locations) AND EXISTS (SELECT 1 FROM sqlite_master WHERE type='table' AND name='crate_tracks');
PRAGMA foreign_keys = ON;
VACUUM;
"@
            sqlite3 $script:DB_PATH $sql
            Write-Host "🗑️ Purged $($purgeIds.Count) dead missing-track record(s) and compacted the database." -ForegroundColor Green
        } else {
            Write-Host "❌ Purge canceled. Restored tracks (if any) were kept."
        }
    }
}

function Smart-Relink {
    Write-Host ""
    Write-Host "--- 🧠 Tool: Smart Relink broken paths (size-based proposals, Windows) ---"
    if (-not (Ensure-DbPath)) { return }
    $newDir = (Read-Host "👉 Drag and drop or enter the FOLDER to scan for matching music files").Trim().Trim('"')
    if (-not (Test-Path $newDir)) { Write-Host "❌ The folder does not exist. Canceling." -ForegroundColor Red; return }
    if (-not (Make-Backup)) { return }

    Write-Host "🔎 Scanning for broken paths and proposing matches by file size..."
    $proposals = @()
    $ambiguousCount = 0
    $noMatchCount = 0
    $brokenCount = 0
    $skippedNoSize = 0

    $tracks = sqlite3 $script:DB_PATH "SELECT id, location, filesize FROM track_locations;"
    foreach ($track in $tracks) {
        if (-not $track) { continue }
        $parts = $track -split '\|', 3
        if ($parts.Count -lt 2) { continue }
        $id = $parts[0]
        $path = $parts[1]
        $filesize = if ($parts.Count -ge 3) { $parts[2] } else { "" }
        if (Test-Path -LiteralPath $path) { continue }
        $brokenCount++

        $sizeNum = 0L
        if (-not [long]::TryParse($filesize, [ref]$sizeNum) -or $sizeNum -le 0) {
            Write-Host "⚠️  No usable file size in DB, skipping: $path" -ForegroundColor Yellow
            $skippedNoSize++
            continue
        }

        $candidates = @(Get-ChildItem -Path $newDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq $sizeNum })
        if ($candidates.Count -eq 1) {
            $newPath = $candidates[0].FullName.Replace('\', '/')
            Write-Host "✅ Proposal: $path" -ForegroundColor Green
            Write-Host "      -> $newPath"
            $proposals += [PSCustomObject]@{ Id = $id; NewPath = $newPath }
        } elseif ($candidates.Count -gt 1) {
            Write-Host "❓ Ambiguous ($($candidates.Count) matches, same size $sizeNum bytes): $path" -ForegroundColor Yellow
            foreach ($c in $candidates) { Write-Host "      - $($c.FullName)" }
            $ambiguousCount++
        } else {
            Write-Host "❌ No size match found: $path" -ForegroundColor Red
            $noMatchCount++
        }
    }

    Write-Host "--------------------------------------------------"
    Write-Host "Summary: broken=$brokenCount, unique proposals=$($proposals.Count), ambiguous=$ambiguousCount, no match=$noMatchCount, skipped(no size)=$skippedNoSize"

    if ($proposals.Count -eq 0) {
        Write-Host "ℹ️ No unique proposals to apply."
        return
    }

    $confirm = Read-Host "⚠️  Apply $($proposals.Count) unique relink proposal(s)? [y/N]"
    if ($confirm -eq 'y' -or $confirm -eq 'Y') {
        foreach ($p in $proposals) {
            $safePath = Sql-Escape $p.NewPath
            sqlite3 $script:DB_PATH "PRAGMA foreign_keys = OFF; UPDATE OR IGNORE track_locations SET location = '$safePath', fs_deleted = 0, needs_verification = 0 WHERE id = $($p.Id);"
        }
        Write-Host "🎉 Applied $($proposals.Count) relink(s). (Entries keep their IDs/playlists/cues/metadata.)" -ForegroundColor Green
    } else {
        Write-Host "❌ No changes applied."
    }
}

# ---------------------------------------------------------------------
# SHARED HELPERS (Python core + safety checks)
# ---------------------------------------------------------------------
$script:CORE = Join-Path $PSScriptRoot "mixxx_core.py"
$script:PYEXE = $null
$script:PYARGS = @()

function Ensure-Python {
    if ($script:PYEXE) { return $true }
    $test = 'import sys; sys.exit(0 if sys.version_info[0]==3 else 1)'
    $cands = @(
        @{ Cmd = 'python'; Pre = @() },
        @{ Cmd = 'py';     Pre = @('-3') },
        @{ Cmd = 'python3';Pre = @() }
    )
    foreach ($c in $cands) {
        try {
            $null = & $c.Cmd @($c.Pre) '-c' $test 2>$null
            if ($LASTEXITCODE -eq 0) {
                $script:PYEXE = $c.Cmd
                $script:PYARGS = $c.Pre
                return $true
            }
        } catch { }
    }
    Write-Host "⚠️  Python 3 is required for the advanced features and was not found." -ForegroundColor Yellow
    $ans = Read-Host "👉 Install Python 3 now with winget? [y/N]"
    if ($ans -match '^[Yy]$') {
        try {
            winget install --id Python.Python.3.12 -e --accept-source-agreements --accept-package-agreements
        } catch {
            Write-Host "   winget install did not succeed." -ForegroundColor Red
        }
        Write-Host "   If Python was just installed, close and reopen this window, then try again."
        Write-Host "   Manual download: https://www.python.org/downloads/windows/"
    } else {
        Write-Host "   Manual download: https://www.python.org/downloads/windows/"
    }
    return $false
}

function Ensure-Core {
    if (-not (Test-Path $script:CORE)) {
        Write-Host "❌ Advanced helper not found: $script:CORE" -ForegroundColor Red
        Write-Host "   Make sure mixxx_core.py sits next to this toolkit script."
        return $false
    }
    return (Ensure-Python)
}

function Invoke-Core {
    param([string[]]$CoreArgs)
    & $script:PYEXE @script:PYARGS $script:CORE @CoreArgs
}

function Test-MixxxClosed {
    $p = Get-Process -Name "Mixxx" -ErrorAction SilentlyContinue
    if ($p) {
        Write-Host "⚠️  Mixxx appears to be running. Close Mixxx before applying changes." -ForegroundColor Yellow
        return $false
    }
    return $true
}

# ---------------------------------------------------------------------
# ADVANCED TOOL A: LIBRARY HEALTH REPORT (read-only)
# ---------------------------------------------------------------------
function Advanced-Health {
    Write-Host ""
    Write-Host "--- 🩺 Advanced: Library Health Report (read-only) ---"
    if (-not (Ensure-Core)) { return }
    $db = (Read-Host "Database to analyze (Enter = current: $script:DB_PATH)").Trim().Trim('"')
    if (-not $db) { $db = $script:DB_PATH }
    if (-not (Test-Path $db)) { Write-Host "❌ Database not found: $db" -ForegroundColor Red; return }
    Invoke-Core @('health', '--db', $db)
}

# ---------------------------------------------------------------------
# ADVANCED TOOL B: CROSS-DB PLAYLIST SYNC
# ---------------------------------------------------------------------
function Advanced-Sync {
    Write-Host ""
    Write-Host "--- 🔄 Advanced: Sync playlists from another Mixxx DB ---"
    if (-not (Ensure-Core)) { return }
    $src = (Read-Host "Path to SOURCE mixxxdb.sqlite (read-only)").Trim().Trim('"')
    if (-not (Test-Path $src)) { Write-Host "❌ Source database not found." -ForegroundColor Red; return }
    $tgt = (Read-Host "Path to TARGET mixxxdb.sqlite (Enter = current: $script:DB_PATH)").Trim().Trim('"')
    if (-not $tgt) { $tgt = $script:DB_PATH }
    if (-not (Test-Path $tgt)) { Write-Host "❌ Target database not found." -ForegroundColor Red; return }
    $map    = (Read-Host "Optional root mapping OLD=NEW (e.g. /home/john/Music=/Users/john/Music), blank = none").Trim()
    $pls    = (Read-Host "Playlist name(s), comma-separated (blank = ALL)").Trim()
    $prefix = (Read-Host "Prefix for imported playlist names (e.g. 'John '), blank = none").Trim()

    $coreArgs = @('sync-playlists', '--source', $src, '--target', $tgt)
    if ($map)    { $coreArgs += @('--map', $map) }
    if ($pls)    { $coreArgs += @('--playlists', $pls) } else { $coreArgs += '--all' }
    if ($prefix) { $coreArgs += @('--prefix', $prefix) }

    Write-Host ""
    Write-Host "🔎 DRY-RUN (nothing will be written yet)..." -ForegroundColor Cyan
    Invoke-Core $coreArgs
    Write-Host ""
    $apply = Read-Host "⚠️  Apply these playlist imports now? [y/N]"
    if ($apply -match '^[Yy]$') {
        if (-not (Test-MixxxClosed)) { return }
        Invoke-Core ($coreArgs + '--apply')
    } else {
        Write-Host "❌ No changes applied (dry-run only)."
    }
}

# ---------------------------------------------------------------------
# ADVANCED TOOL C: LIBRARY PATH MIGRATION
# ---------------------------------------------------------------------
function Advanced-Migrate {
    Write-Host ""
    Write-Host "--- 🧭 Advanced: Migrate library paths (root translation) ---"
    if (-not (Ensure-Core)) { return }
    $db = (Read-Host "Database to migrate (Enter = current: $script:DB_PATH)").Trim().Trim('"')
    if (-not $db) { $db = $script:DB_PATH }
    if (-not (Test-Path $db)) { Write-Host "❌ Database not found: $db" -ForegroundColor Red; return }
    Write-Host "Enter root mappings as OLD=NEW. Example: C:\Users\john=C:\Music"
    Write-Host "Type a blank line when done."
    $coreArgs = @('migrate', '--db', $db)
    while ($true) {
        $m = (Read-Host "OLD=NEW").Trim()
        if (-not $m) { break }
        $coreArgs += @('--map', $m)
    }
    if ($coreArgs.Count -le 3) { Write-Host "❌ No mappings given. Canceling." -ForegroundColor Red; return }
    Write-Host ""
    Write-Host "🔎 DRY-RUN (nothing will be written yet)..." -ForegroundColor Cyan
    Invoke-Core $coreArgs
    Write-Host ""
    $apply = Read-Host "⚠️  Apply these path migrations now? [y/N]"
    if ($apply -match '^[Yy]$') {
        if (-not (Test-MixxxClosed)) { return }
        Invoke-Core ($coreArgs + '--apply')
    } else {
        Write-Host "❌ No changes applied (dry-run only)."
    }
}

# ---------------------------------------------------------------------
# ADVANCED TOOL D: DUPLICATE TRACK REPORT (read-only)
# ---------------------------------------------------------------------
function Advanced-Duplicates {
    Write-Host ""
    Write-Host "--- 👯 Advanced: Duplicate track report (read-only) ---"
    if (-not (Ensure-Core)) { return }
    $db = (Read-Host "Database to analyze (Enter = current: $script:DB_PATH)").Trim().Trim('"')
    if (-not $db) { $db = $script:DB_PATH }
    if (-not (Test-Path $db)) { Write-Host "❌ Database not found: $db" -ForegroundColor Red; return }
    Invoke-Core @('duplicates', '--db', $db)
}

# ---------------------------------------------------------------------
# ADVANCED TOOL E: PORTABLE PLAYLIST PACKAGE (export / import)
# ---------------------------------------------------------------------
function Advanced-Package {
    Write-Host ""
    Write-Host "--- 📦 Advanced: Portable playlist package ---"
    if (-not (Ensure-Core)) { return }
    Write-Host "1) Export playlists to a package (JSON)"
    Write-Host "2) Import a package into this library"
    $mode = Read-Host "Choose [1-2]"
    if ($mode -eq "1") {
        $src = (Read-Host "Source database (Enter = current: $script:DB_PATH)").Trim().Trim('"')
        if (-not $src) { $src = $script:DB_PATH }
        if (-not (Test-Path $src)) { Write-Host "❌ Database not found." -ForegroundColor Red; return }
        $out = (Read-Host "Output package path (Enter = Desktop\mixxx_playlists.json)").Trim().Trim('"')
        if (-not $out) { $out = Join-Path $DESKTOP "mixxx_playlists.json" }
        $pls = (Read-Host "Playlist name(s), comma-separated (blank = ALL)").Trim()
        $coreArgs = @('export-package', '--source', $src, '--output', $out)
        if ($pls) { $coreArgs += @('--playlists', $pls) } else { $coreArgs += '--all' }
        Invoke-Core $coreArgs
    } elseif ($mode -eq "2") {
        $pkg = (Read-Host "Package path").Trim().Trim('"')
        if (-not (Test-Path $pkg)) { Write-Host "❌ Package not found." -ForegroundColor Red; return }
        $tgt = (Read-Host "Target database (Enter = current: $script:DB_PATH)").Trim().Trim('"')
        if (-not $tgt) { $tgt = $script:DB_PATH }
        if (-not (Test-Path $tgt)) { Write-Host "❌ Database not found." -ForegroundColor Red; return }
        $prefix = (Read-Host "Prefix for imported playlist names, blank = none").Trim()
        $coreArgs = @('import-package', '--package', $pkg, '--target', $tgt)
        if ($prefix) { $coreArgs += @('--prefix', $prefix) }
        Write-Host ""
        Write-Host "🔎 DRY-RUN (nothing will be written yet)..." -ForegroundColor Cyan
        Invoke-Core $coreArgs
        Write-Host ""
        $apply = Read-Host "⚠️  Apply this import now? [y/N]"
        if ($apply -match '^[Yy]$') {
            if (-not (Test-MixxxClosed)) { return }
            Invoke-Core ($coreArgs + '--apply')
        } else {
            Write-Host "❌ No changes applied (dry-run only)."
        }
    } else {
        Write-Host "❌ Invalid choice." -ForegroundColor Red
    }
}

# ---------------------------------------------------------------------
# ADVANCED TOOL F: RSYNC MUSIC FOLDER SYNC
# ---------------------------------------------------------------------
function Advanced-Rsync {
    Write-Host ""
    Write-Host "--- 🚚 Advanced: rsync music folder sync ---"
    if (-not (Get-Command rsync -ErrorAction SilentlyContinue)) {
        Write-Host "❌ rsync was not found on this system." -ForegroundColor Red
        Write-Host "   On Windows, rsync is usually available via WSL or Git Bash."
        Write-Host "   Example (in WSL): rsync -av --dry-run /mnt/c/Music/ user@host:/home/user/Music/"
        return
    }
    $src = (Read-Host "SOURCE path").Trim().Trim('"')
    if (-not $src) { Write-Host "❌ Source is required." -ForegroundColor Red; return }
    $dst = (Read-Host "DESTINATION path").Trim().Trim('"')
    if (-not $dst) { Write-Host "❌ Destination is required." -ForegroundColor Red; return }
    $del = Read-Host "Delete extra files at destination (--delete)? [y/N]"
    $flags = @('-av', '--progress')
    if ($del -match '^[Yy]$') { $flags += '--delete' }
    Write-Host ""
    Write-Host "🔎 DRY-RUN (nothing will be transferred)..." -ForegroundColor Cyan
    & rsync @flags '--dry-run' $src $dst
    Write-Host ""
    $go = Read-Host "⚠️  Run the real transfer now? [y/N]"
    if ($go -match '^[Yy]$') {
        & rsync @flags $src $dst
        Write-Host "🎉 rsync transfer finished." -ForegroundColor Green
    } else {
        Write-Host "❌ No files transferred (dry-run only)."
    }
}

while ($true) {
    Write-Host "`n==========================================================" -ForegroundColor Yellow
    Write-Host "            MIXXX LIBRARY TOOLKIT    (WINDOWS)            " -ForegroundColor Yellow
    Write-Host "==========================================================" -ForegroundColor Yellow
    if ($DB_PATH) { Write-Host " 🎯 Database: $DB_PATH" }
    Write-Host "1) ⚡ Fast Relink PLAYLISTS"
    Write-Host "2) 📁 Universal Relink LIBRARY"
    Write-Host "3) 🧹 Clean Missing Tracks & VACUUM"
    Write-Host "4) 🎶 Export Playlists to M3U8"
    Write-Host "5) 🩹 Restore/Purge Missing Tracks (Unmark valid, purge dead)"
    Write-Host "6) 🧠 Smart Relink (Scan broken paths, size-based proposals)"
    Write-Host "-----------------------------------------------------------------------"
    Write-Host "7) 🩺 Library Health Report (read-only)"
    Write-Host "8) 🔄 Sync Playlists from another Mixxx DB (dry-run first)"
    Write-Host "9) 🧭 Migrate Library Paths (root translation, dry-run first)"
    Write-Host "10) 👯 Find Duplicate Tracks (read-only report)"
    Write-Host "11) 📦 Export/Import Playlist Package (portable JSON)"
    Write-Host "12) 🚚 rsync Music Folder Sync (dry-run first)"
    Write-Host "-----------------------------------------------------------------------"
    Write-Host "13) 💾 Quick Backup"
    Write-Host "14) ❌ Exit"
    Write-Host "=========================================================================" -ForegroundColor Yellow
    $choice = Read-Host "Please select an action [1-14]"
    switch ($choice) {
        "1" { Relink-Playlists }
        "2" { Relink-Library }
        "3" { Clean-Library }
        "4" { Export-Playlists }
        "5" { Fix-MissingTracks }
        "6" { Smart-Relink }
        "7" { Advanced-Health }
        "8" { Advanced-Sync }
        "9" { Advanced-Migrate }
        "10" { Advanced-Duplicates }
        "11" { Advanced-Package }
        "12" { Advanced-Rsync }
        "13" { Make-Backup }
        "14" { Write-Host "Goodbye!"; exit }
        default { Write-Host "❌ Invalid option. Please try again." -ForegroundColor Red }
    }
}
