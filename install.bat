@echo off
setlocal
set "STOOLS_SELF=%~f0"
set "STOOLS_INSTALL_SRC=%~dp0"
set "NONINTERACTIVE=0"
echo.%* | findstr /I /C:"-NonInteractive" >nul && set "NONINTERACTIVE=1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$m='###__PS_'+'START__###'; $c=[System.IO.File]::ReadAllText($env:STOOLS_SELF,[System.Text.Encoding]::UTF8); $i=$c.IndexOf($m); if($i -lt 0){Write-Error 'Installer payload missing'; exit 1}; &([scriptblock]::Create($c.Substring($i+$m.Length))) %*"
if errorlevel 1 (
  echo.
  echo [ERROR] STools installation failed.
  if "%NONINTERACTIVE%"=="0" pause
  exit /b 1
)
echo.
if "%NONINTERACTIVE%"=="0" pause
exit /b 0
###__PS_START__###
param(
    [string]$LanRoot = "",
    [string]$ReleaseBaseUrl = "https://raw.githubusercontent.com/mndo2710/cad-gestool-release/main",
    [string]$AutoCadTargetDir = "C:\STools",
    [string]$ZwCadTargetDir = "C:\STools_ZWCAD",
    [switch]$SkipRegistry,
    [switch]$NonInteractive,
    [switch]$ForceAutoCAD,
    [switch]$ForceZWCAD,
    [switch]$ForceCloseCad
)

$ErrorActionPreference = "Stop"

try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
} catch {
}

function Get-Sha256HexFromBytes {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
        return ([System.BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-Sha256HexFromFile {
    param([string]$Path)
    $fs = [System.IO.File]::OpenRead($Path)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($fs)
        return ([System.BitConverter]::ToString($hash)).Replace("-", "").ToLowerInvariant()
    } finally {
        $sha.Dispose()
        $fs.Dispose()
    }
}

function Download-UrlBytes {
    param(
        [string]$Url,
        [int]$TimeoutMs = 15000
    )
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.Timeout = $TimeoutMs
    $req.ReadWriteTimeout = [Math]::Max($TimeoutMs * 2, 20000)
    $req.UserAgent = "SToolsInstaller/1.0"
    $req.CachePolicy = New-Object System.Net.Cache.RequestCachePolicy([System.Net.Cache.RequestCacheLevel]::NoCacheNoStore)

    $resp = $req.GetResponse()
    try {
        $stream = $resp.GetResponseStream()
        $ms = New-Object System.IO.MemoryStream
        try {
            $buf = New-Object byte[] 8192
            while (($read = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                $ms.Write($buf, 0, $read)
            }
            return $ms.ToArray()
        } finally {
            $ms.Dispose()
            $stream.Dispose()
        }
    } finally {
        $resp.Close()
    }
}

function Build-EncodedUrl {
    param(
        [string]$BaseUrl,
        [string]$RelPath
    )
    $parts = ($RelPath.Replace('\', '/').TrimStart('/')) -split '/'
    $encoded = @()
    foreach ($p in $parts) {
        $encoded += [System.Uri]::EscapeDataString($p)
    }
    return ($BaseUrl.TrimEnd('/') + "/" + ($encoded -join '/'))
}

function Test-FileLocked {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $fs.Close()
        return $false
    } catch {
        return $true
    }
}

function Test-CadFileLock {
    param(
        [string]$ProcessName,
        [string]$TargetDir,
        [string]$CadLabel,
        [switch]$AllowAutoClose,
        [switch]$Interactive
    )
    $procs = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }

    $dllNames = @("SToolsLoader.dll", "STools.dll")
    $lockedDlls = @()
    foreach ($dllName in $dllNames) {
        $targetDll = Join-Path $TargetDir $dllName
        if (Test-FileLocked -Path $targetDll) {
            $lockedDlls += $targetDll
        }
    }
    if ($lockedDlls.Count -eq 0) { return }

    $procDetails = @()
    $pidValues = @()
    foreach ($p in $procs) {
        $pidValues += $p.Id
        if ($p.MainWindowHandle -eq [IntPtr]::Zero) {
            $procDetails += "PID $($p.Id) (background/no window)"
        } else {
            $title = if ([string]::IsNullOrWhiteSpace($p.MainWindowTitle)) { "window open" } else { $p.MainWindowTitle }
            $procDetails += "PID $($p.Id) ($title)"
        }
    }
    $pidList = $pidValues -join ", "
    $lockedList = $lockedDlls -join ", "

    Write-Warning "[$CadLabel] Running process(es) [$($procDetails -join '; ')] are locking: $lockedList"

    $shouldClose = $AllowAutoClose.IsPresent
    if (-not $shouldClose -and $Interactive) {
        $ans = Read-Host "Close $CadLabel process(es) (PID: $pidList) now and continue? [Y/N]"
        $shouldClose = ($ans -match '^(?i)y(es)?$')
    }

    if ($shouldClose) {
        foreach ($p in $procs) {
            Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        }

        for ($attempt = 0; $attempt -lt 10; $attempt++) {
            $stillLocked = @($lockedDlls | Where-Object { Test-FileLocked -Path $_ })
            if ($stillLocked.Count -eq 0) {
                Write-Host "[$CadLabel OK] Closed $CadLabel and released file lock."
                return
            }
            Start-Sleep -Milliseconds 500
        }

        $stillLocked = @($lockedDlls | Where-Object { Test-FileLocked -Path $_ })
        $unmovable = @()
        $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
        foreach ($dll in $stillLocked) {
            $movedPath = "$dll.old.$stamp"
            try {
                [System.IO.File]::Move($dll, $movedPath)
            } catch {
                $unmovable += $dll
            }
        }

        if ($unmovable.Count -eq 0) {
            Write-Host "[$CadLabel OK] Moved locked file(s) aside (zombie/background $CadLabel PID: $pidList); installation will continue."
            return
        }

        throw "$CadLabel PID(s) [$pidList] could not be terminated (likely a hung process in another Windows session or elevated process) and '$($unmovable -join "', '")' could not be moved aside. End $ProcessName.exe in Task Manager (as Administrator) or reboot Windows and try again."
    }

    throw "$CadLabel is currently running (PID: $pidList) and locking '$lockedList'. Close $CadLabel completely (check Task Manager for background '$ProcessName.exe' processes or run: taskkill /F /IM $ProcessName.exe) and run install.bat again."
}

function Add-SemicolonPath {
    param(
        [string]$Existing,
        [string]$PathToAdd
    )
    $normalizedTarget = $PathToAdd.TrimEnd('\').ToLowerInvariant()
    $items = @()
    $found = $false
    if (-not [string]::IsNullOrWhiteSpace($Existing)) {
        foreach ($entry in ($Existing -split ';')) {
            $trimmed = $entry.Trim()
            if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
            $items += $trimmed
            if ($trimmed.TrimEnd('\').ToLowerInvariant() -eq $normalizedTarget) {
                $found = $true
            }
        }
    }
    if (-not $found) {
        $items += $PathToAdd
    }
    return ($items -join ';')
}

function Find-SStartupBounds {
    param([string]$Text)

    $m = [regex]::Match($Text, '(?i)\(\s*defun(?:-q)?\s+S::Startup\b')
    if (-not $m.Success) { return $null }

    $start = $m.Index
    $depth = 0
    $inString = $false
    $escaped = $false
    $inComment = $false

    for ($i = $start; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]

        if ($inComment) {
            if ($ch -eq "`n" -or $ch -eq "`r") {
                $inComment = $false
            }
            continue
        }

        if ($inString) {
            if ($escaped) {
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                $inString = $false
            }
            continue
        }

        if ($ch -eq ';') {
            $inComment = $true
            continue
        }
        if ($ch -eq '"') {
            $inString = $true
            continue
        }
        if ($ch -eq '(') {
            $depth++
        } elseif ($ch -eq ')') {
            $depth--
            if ($depth -eq 0) {
                return [PSCustomObject]@{
                    Start = $start
                    End   = $i
                }
            }
        }
    }

    return $null
}

function Update-ExistingStartupLsp {
    param(
        [string]$FilePath,
        [string]$LoaderPath,
        [string]$LegacyDllPattern,
        [string]$MarkerTag
    )

    $content = [System.IO.File]::ReadAllText($FilePath)
    $loaderRegex = [regex]::Escape($LoaderPath)
    if ($content -match "(?i)$loaderRegex") {
        return [PSCustomObject]@{
            Status     = "AlreadyConfigured"
            BackupPath = $null
        }
    }

    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupPath = "$FilePath.bak_$stamp"
    Copy-Item -Path $FilePath -Destination $backupPath -Force

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    if ($content -match $LegacyDllPattern) {
        $upgraded = [regex]::Replace($content, $LegacyDllPattern, $LoaderPath)
        [System.IO.File]::WriteAllText($FilePath, $upgraded, $utf8NoBom)
        return [PSCustomObject]@{
            Status     = "Upgraded"
            BackupPath = $backupPath
        }
    }

    $pendingPath = $LoaderPath + ".pending"
    $newline = if ($content.Contains("`r`n")) { "`r`n" } else { "`n" }
    $snippetLines = @(
        "  ;;; --- $MarkerTag ---",
        "  (vl-load-com)",
        "  (if (and (not STools_IsLoaded) (not (and vl-bb-ref (vl-bb-ref 'STools_Loaded))))",
        "    (progn",
        "      (if (findfile `"$pendingPath`") (progn (if (findfile `"$LoaderPath`") (vl-file-delete `"$LoaderPath`")) (vl-file-rename `"$pendingPath`" `"$LoaderPath`")))",
        "      (if (findfile `"$LoaderPath`")",
        "        (progn",
        "          (command `"_.NETLOAD`" `"$LoaderPath`")",
        "          (if vl-bb-set (vl-bb-set 'STools_Loaded T))",
        "        )",
        "      )",
        "    )",
        "  )",
        "  ;;; --- End $MarkerTag ---"
    )
    $snippet = $snippetLines -join $newline

    $bounds = Find-SStartupBounds -Text $content
    if ($null -ne $bounds) {
        $body = $content.Substring($bounds.Start, $bounds.End - $bounds.Start)
        $insertAt = $bounds.End
        $allAnchors = [regex]::Matches($body, '(?im)^[ \t]*\(\s*setvar\s+"(?:MODEMACRO|CMDECHO)"\s+(?:"|1\b)')
        if ($allAnchors.Count -gt 0) {
            foreach ($a in $allAnchors) {
                if ($a.Index -gt 0) {
                    $insertAt = $bounds.Start + $a.Index
                    break
                }
            }
        }

        $prefix = $content.Substring(0, $insertAt)
        $suffix = $content.Substring($insertAt)
        $sepBefore = if ($prefix.EndsWith("`n") -or $prefix.EndsWith("`r")) { "" } else { $newline }
        $sepAfter = if ($suffix.StartsWith("`n") -or $suffix.StartsWith("`r")) { "" } else { $newline }
        $updated = $prefix + $sepBefore + $snippet + $newline + $sepAfter + $suffix
    } else {
        $topLevelSnippet = @(
            "",
            ";;; --- $MarkerTag ---",
            "(vl-load-com)",
            "(if (and (not STools_IsLoaded) (not (and vl-bb-ref (vl-bb-ref 'STools_Loaded))))",
            "  (progn",
            "    (if (findfile `"$pendingPath`") (progn (if (findfile `"$LoaderPath`") (vl-file-delete `"$LoaderPath`")) (vl-file-rename `"$pendingPath`" `"$LoaderPath`")))",
            "    (if (findfile `"$LoaderPath`")",
            "      (progn",
            "        (command `"_.NETLOAD`" `"$LoaderPath`")",
            "        (if vl-bb-set (vl-bb-set 'STools_Loaded T))",
            "      )",
            "    )",
            "  )",
            ")",
            ";;; --- End $MarkerTag ---"
        ) -join $newline
        $updated = $content.TrimEnd() + $newline + $topLevelSnippet + $newline
    }

    [System.IO.File]::WriteAllText($FilePath, $updated, $utf8NoBom)

    return [PSCustomObject]@{
        Status     = "Patched"
        BackupPath = $backupPath
    }
}

function Remove-LegacyBundle {
    param([string]$BundlePath)
    if (-not (Test-Path -LiteralPath $BundlePath)) { return }
    try {
        $item = Get-Item -LiteralPath $BundlePath -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $item.Delete()
        } else {
            Remove-Item -LiteralPath $BundlePath -Recurse -Force
        }
        Write-Host "[AutoCAD] Removed legacy bundle: $BundlePath"
    } catch {
        Write-Warning "[AutoCAD] Could not remove '$BundlePath' ($($_.Exception.Message))."
    }
}

function Sync-PackageToTarget {
    param(
        [string]$CadLabel,
        [string]$SubFolder,
        [string]$TargetDir,
        [string]$AdjacentDir,
        [string]$LanRoot,
        [string]$RemoteBaseUrl
    )

    New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null

    # Clean leftover temp/pending/old locked files
    Get-ChildItem -Path $TargetDir -Recurse -Include "*.tmp","SToolsLoader.dll.pending","*.old.*" -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue

    $localCandidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($LanRoot)) {
        if ($LanRoot.TrimEnd('\') -match '(?i)\\(AutoCAD\\STools|ZWCAD\\STools_ZWCAD)$') {
            $localCandidates.Add($LanRoot.TrimEnd('\'))
        } else {
            $localCandidates.Add((Join-Path $LanRoot $SubFolder))
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($AdjacentDir)) {
        $localCandidates.Add($AdjacentDir.TrimEnd('\'))
    }

    $manifestBytes = $null
    $sourceMode = "GitHub"
    $chosenLocalDir = $null

    foreach ($cand in $localCandidates) {
        if ([string]::IsNullOrWhiteSpace($cand)) { continue }
        $mPath = Join-Path $cand "manifest.json"
        if (Test-Path -LiteralPath $mPath) {
            $manifestBytes = [System.IO.File]::ReadAllBytes($mPath)
            $chosenLocalDir = $cand
            $sourceMode = if ($cand.StartsWith("\\")) { "LAN ($cand)" } else { "Local ($cand)" }
            break
        }
    }

    if ($null -eq $manifestBytes) {
        $manifestUrl = "$($RemoteBaseUrl.TrimEnd('/'))/manifest.json"
        Write-Host "[$CadLabel] Fetching manifest from $manifestUrl ..."
        try {
            $manifestBytes = Download-UrlBytes -Url $manifestUrl -TimeoutMs 15000
            $sourceMode = "GitHub ($RemoteBaseUrl)"
        } catch {
            throw "[$CadLabel] Could not reach local/LAN source or GitHub release '$manifestUrl': $($_.Exception.Message)"
        }
    } else {
        Write-Host "[$CadLabel] Using source: $sourceMode"
    }

    $manifestJson = [System.Text.Encoding]::UTF8.GetString($manifestBytes)
    $manifest = $manifestJson | ConvertFrom-Json
    if (-not $manifest -or -not $manifest.files -or $manifest.files.Count -eq 0) {
        throw "[$CadLabel] Invalid or empty manifest.json from $sourceMode"
    }

    $fullTarget = [System.IO.Path]::GetFullPath($TargetDir).TrimEnd('\') + '\'
    $expectedPaths = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $downloaded = 0
    $skipped = 0
    $total = $manifest.files.Count

    foreach ($entry in $manifest.files) {
        $relPath = [string]$entry.path
        if ([string]::IsNullOrWhiteSpace($relPath)) { continue }
        $relWin = $relPath.Replace('/', '\').TrimStart('\')
        $destPath = [System.IO.Path]::GetFullPath((Join-Path $TargetDir $relWin))
        if (-not $destPath.StartsWith($fullTarget, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }
        [void]$expectedPaths.Add($destPath)

        if (Test-Path -LiteralPath $destPath) {
            $localHash = Get-Sha256HexFromFile -Path $destPath
            if ($localHash -eq $entry.sha256.ToLowerInvariant()) {
                $skipped++
                continue
            }
        }

        $parentDir = Split-Path $destPath -Parent
        if (-not (Test-Path -LiteralPath $parentDir)) {
            New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
        }

        $fileBytes = $null
        if ($null -ne $chosenLocalDir) {
            $srcFile = Join-Path $chosenLocalDir $relWin
            $fileBytes = [System.IO.File]::ReadAllBytes($srcFile)
        } else {
            $fileUrl = Build-EncodedUrl -BaseUrl $RemoteBaseUrl -RelPath $relPath
            $fileBytes = Download-UrlBytes -Url $fileUrl -TimeoutMs 25000
        }

        $gotHash = Get-Sha256HexFromBytes -Bytes $fileBytes
        if ($gotHash -ne $entry.sha256.ToLowerInvariant()) {
            throw "[$CadLabel] SHA-256 checksum mismatch for '$relPath' (expected $($entry.sha256), got $gotHash)."
        }

        $tmpPath = "$destPath.tmp"
        [System.IO.File]::WriteAllBytes($tmpPath, $fileBytes)
        Copy-Item -LiteralPath $tmpPath -Destination $destPath -Force
        Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        $downloaded++
    }

    $pruned = 0
    foreach ($managedSub in @("Icons", "Scripts")) {
        $managedDir = Join-Path $TargetDir $managedSub
        if (-not (Test-Path -LiteralPath $managedDir)) { continue }
        $existingFiles = Get-ChildItem -LiteralPath $managedDir -Recurse -File -ErrorAction SilentlyContinue
        foreach ($ef in $existingFiles) {
            if (-not $expectedPaths.Contains($ef.FullName)) {
                try {
                    Remove-Item -LiteralPath $ef.FullName -Force -ErrorAction Stop
                    $pruned++
                } catch {
                }
            }
        }
        $remaining = Get-ChildItem -LiteralPath $managedDir -Recurse -File -ErrorAction SilentlyContinue
        if (-not $remaining -or $remaining.Count -eq 0) {
            Remove-Item -LiteralPath $managedDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    [System.IO.File]::WriteAllBytes((Join-Path $TargetDir "manifest.json"), $manifestBytes)
    $pruneNote = if ($pruned -gt 0) { ", $pruned obsolete removed" } else { "" }
    Write-Host "[$CadLabel OK] Synced v$($manifest.version) ($downloaded updated, $skipped unchanged$pruneNote, $total total) -> $TargetDir"

    return $chosenLocalDir
}

function Write-ZeroTokenUpdateConfig {
    param(
        [string]$TargetDir,
        [string]$RawBaseUrl,
        [string]$LanRoot,
        [string]$SubFolder,
        [string]$AdjacentDir
    )

    $cfgPath = Join-Path $TargetDir "update_config.json"
    $existingDirs = @()
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $oldCfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
            if ($oldCfg -and $oldCfg.lanSourceDirs) {
                foreach ($d in $oldCfg.lanSourceDirs) {
                    if (-not [string]::IsNullOrWhiteSpace($d)) {
                        $existingDirs += $d.Trim()
                    }
                }
            }
        } catch {
        }
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($LanRoot)) {
        if ($LanRoot.TrimEnd('\') -match '(?i)\\(AutoCAD\\STools|ZWCAD\\STools_ZWCAD)$') {
            $candidates.Add($LanRoot.TrimEnd('\'))
        } else {
            $candidates.Add((Join-Path $LanRoot $SubFolder))
        }
    }
    foreach ($d in $existingDirs) {
        $candidates.Add($d)
    }
    if (-not [string]::IsNullOrWhiteSpace($AdjacentDir)) {
        $candidates.Add($AdjacentDir.TrimEnd('\'))
    }

    $lanDirs = @()
    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($c in $candidates) {
        $norm = $c.Trim().TrimEnd('\')
        if ([string]::IsNullOrWhiteSpace($norm)) { continue }
        if ($seen.Add($norm)) {
            $lanDirs += $norm
        }
    }

    $cfgObj = [PSCustomObject]@{
        lanSourceDirs       = @($lanDirs)
        lanTimeoutMs        = 1200
        rawBaseUrl          = $RawBaseUrl.TrimEnd('/')
        timeoutMs           = 2500
        token               = ""
        autoUpdateOnStartup = $true
    }

    $json = $cfgObj | ConvertTo-Json -Depth 4
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($cfgPath, $json + "`n", $utf8NoBom)
    Write-Host "[OK] Saved update_config.json (LAN -> Public GitHub, no token required)"
}

function Configure-AutoCadRegistry {
    param([string]$InstallDir)

    Remove-LegacyBundle -BundlePath "C:\ProgramData\Autodesk\ApplicationPlugins\STools.bundle"
    Remove-LegacyBundle -BundlePath (Join-Path $env:APPDATA "Autodesk\ApplicationPlugins\STools.bundle")
    Remove-LegacyBundle -BundlePath "C:\ProgramData\Autodesk\ApplicationPlugins\MyStructuralTools.bundle"

    $acadRegRoot = "HKCU:\Software\Autodesk\AutoCAD"
    if (-not (Test-Path -LiteralPath $acadRegRoot)) {
        Write-Warning "[AutoCAD] No AutoCAD user profile found in Registry yet. Open AutoCAD once or add '$InstallDir' to Support File Search Path & Trusted Locations."
        return
    }

    $generalKeys = Get-ChildItem -Path $acadRegRoot -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -eq "General" -and $_.PSParentPath -match "\\Profiles\\" }
    if (-not $generalKeys) {
        Write-Warning "[AutoCAD] No AutoCAD Profiles found under $acadRegRoot."
        return
    }

    $loaderEscaped = ($InstallDir.TrimEnd('\') + "\SToolsLoader.dll").Replace("\", "\\")
    $legacyPattern = '(?i)' + [regex]::Escape(($InstallDir.TrimEnd('\') + "\STools.dll").Replace("\", "\\"))
    $patchedFiles = @{}
    $normInstall = $InstallDir.TrimEnd('\').ToLowerInvariant()

    foreach ($key in $generalKeys) {
        $props = Get-ItemProperty -LiteralPath $key.PSPath
        $profileLabel = $key.PSParentPath -replace '^.*\\Profiles\\', ''

        $oldTrusted = [string]$props.TRUSTEDPATHS
        $newTrusted = Add-SemicolonPath -Existing $oldTrusted -PathToAdd $InstallDir
        if ($newTrusted -ne $oldTrusted) {
            Set-ItemProperty -LiteralPath $key.PSPath -Name "TRUSTEDPATHS" -Value $newTrusted
            Write-Host "  [AutoCAD TRUSTEDPATHS] Added $InstallDir to $profileLabel"
        }

        $oldAcad = [string]$props.ACAD
        $existingAcadDoc = $null
        if (-not [string]::IsNullOrWhiteSpace($oldAcad)) {
            foreach ($dir in ($oldAcad -split ';')) {
                $d = $dir.Trim()
                if ([string]::IsNullOrWhiteSpace($d) -or $d.Contains('%')) { continue }
                if ($d.TrimEnd('\').ToLowerInvariant() -eq $normInstall) { continue }
                $candidate = Join-Path $d "acaddoc.lsp"
                if (Test-Path -LiteralPath $candidate) {
                    $existingAcadDoc = $candidate
                    break
                }
            }
        }

        if ($null -ne $existingAcadDoc) {
            $normDoc = $existingAcadDoc.ToLowerInvariant()
            if (-not $patchedFiles.ContainsKey($normDoc)) {
                $res = Update-ExistingStartupLsp -FilePath $existingAcadDoc -LoaderPath $loaderEscaped -LegacyDllPattern $legacyPattern -MarkerTag "STools Auto-Load"
                $patchedFiles[$normDoc] = $res
                Write-Host "  [AutoCAD acaddoc.lsp] $($res.Status): $existingAcadDoc"
            }
        } else {
            $newAcad = Add-SemicolonPath -Existing $oldAcad -PathToAdd $InstallDir
            if ($newAcad -ne $oldAcad) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name "ACAD" -Value $newAcad
                Write-Host "  [AutoCAD ACAD] Added $InstallDir to $profileLabel"
            }
        }
    }
}

function Configure-ZwCadRegistry {
    param([string]$InstallDir)

    $zwRegRoot = "HKCU:\Software\ZWSOFT\ZWCAD"
    if (-not (Test-Path -LiteralPath $zwRegRoot)) {
        Write-Warning "[ZWCAD] No ZWCAD user profile found in Registry yet. Open ZWCAD once or add '$InstallDir' to Support File Search Path & Trusted Locations."
        return
    }

    $configKeys = Get-ChildItem -Path $zwRegRoot -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -eq "Config" -and $_.PSParentPath -match "\\Profiles\\" }
    if (-not $configKeys) {
        Write-Warning "[ZWCAD] No ZWCAD Profiles found under $zwRegRoot."
        return
    }

    $loaderEscaped = ($InstallDir.TrimEnd('\') + "\SToolsLoader.dll").Replace("\", "\\")
    $legacyPattern = '(?i)' + [regex]::Escape(($InstallDir.TrimEnd('\') + "\STools.dll").Replace("\", "\\"))
    $patchedFiles = @{}
    $normInstall = $InstallDir.TrimEnd('\').ToLowerInvariant()

    foreach ($key in $configKeys) {
        $props = Get-ItemProperty -LiteralPath $key.PSPath
        $profileLabel = $key.PSParentPath -replace '^.*\\Profiles\\', ''

        $oldTrusted = [string]$props.TRUSTEDPATHS
        $newTrusted = Add-SemicolonPath -Existing $oldTrusted -PathToAdd $InstallDir
        if ($newTrusted -ne $oldTrusted) {
            Set-ItemProperty -LiteralPath $key.PSPath -Name "TRUSTEDPATHS" -Value $newTrusted
            Write-Host "  [ZWCAD TRUSTEDPATHS] Added $InstallDir to $profileLabel"
        }

        $oldSearch = [string]$props.ZWCADSEARCHPATH
        $existingDoc = $null
        if (-not [string]::IsNullOrWhiteSpace($oldSearch)) {
            foreach ($dir in ($oldSearch -split ';')) {
                $d = $dir.Trim()
                if ([string]::IsNullOrWhiteSpace($d) -or $d.Contains('%')) { continue }
                if ($d.TrimEnd('\').ToLowerInvariant() -eq $normInstall) { continue }
                foreach ($docName in @("zwcaddoc.lsp", "acaddoc.lsp")) {
                    $candidate = Join-Path $d $docName
                    if (Test-Path -LiteralPath $candidate) {
                        $existingDoc = $candidate
                        break
                    }
                }
                if ($null -ne $existingDoc) { break }
            }
        }

        if ($null -ne $existingDoc) {
            $normDoc = $existingDoc.ToLowerInvariant()
            if (-not $patchedFiles.ContainsKey($normDoc)) {
                $res = Update-ExistingStartupLsp -FilePath $existingDoc -LoaderPath $loaderEscaped -LegacyDllPattern $legacyPattern -MarkerTag "STools_ZWCAD Auto-Load"
                $patchedFiles[$normDoc] = $res
                Write-Host "  [ZWCAD LISP] $($res.Status): $existingDoc"
            }
        } else {
            $newSearch = Add-SemicolonPath -Existing $oldSearch -PathToAdd $InstallDir
            if ($newSearch -ne $oldSearch) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name "ZWCADSEARCHPATH" -Value $newSearch
                Write-Host "  [ZWCAD SEARCHPATH] Added $InstallDir to $profileLabel"
            }
        }
    }
}

# --- Main Installer Flow ---
try {
    $srcRoot = ([string]$env:STOOLS_INSTALL_SRC).TrimEnd('\')
    $isInteractive = (-not $NonInteractive) -and [Environment]::UserInteractive

    $hasAutoCAD = $ForceAutoCAD -or (Test-Path "HKCU:\Software\Autodesk\AutoCAD") -or
        (@("2020", "2021", "2022", "2023", "2024", "2025", "2026") | Where-Object { Test-Path "C:\Program Files\Autodesk\AutoCAD $_" } | Select-Object -First 1)

    $hasZWCAD = $ForceZWCAD -or (Test-Path "HKCU:\Software\ZWSOFT\ZWCAD") -or
        (@("2024", "2025", "2026", "2027") | Where-Object { Test-Path "C:\Program Files\ZWSOFT\ZWCAD $_" } | Select-Object -First 1)

    if (-not $hasAutoCAD -and -not $hasZWCAD) {
        throw "Neither AutoCAD nor ZWCAD was detected on this machine."
    }

    if ($hasAutoCAD) { Test-CadFileLock -ProcessName "acad" -TargetDir $AutoCadTargetDir -CadLabel "AutoCAD" -AllowAutoClose:$ForceCloseCad -Interactive:$isInteractive }
    if ($hasZWCAD)   { Test-CadFileLock -ProcessName "ZWCAD" -TargetDir $ZwCadTargetDir -CadLabel "ZWCAD" -AllowAutoClose:$ForceCloseCad -Interactive:$isInteractive }

    $effectiveLan = $LanRoot.Trim()
    if ([string]::IsNullOrWhiteSpace($effectiveLan) -and -not [string]::IsNullOrWhiteSpace($env:STOOLS_LAN_DIR)) {
        $effectiveLan = $env:STOOLS_LAN_DIR.Trim()
    }

    if ($isInteractive -and [string]::IsNullOrWhiteSpace($effectiveLan)) {
        $hasExistingUnc = $false
        foreach ($cfgFile in @((Join-Path $AutoCadTargetDir "update_config.json"), (Join-Path $ZwCadTargetDir "update_config.json"))) {
            if (Test-Path -LiteralPath $cfgFile) {
                try {
                    $old = Get-Content -LiteralPath $cfgFile -Raw | ConvertFrom-Json
                    if ($old -and $old.lanSourceDirs) {
                        foreach ($d in $old.lanSourceDirs) {
                            if ($d -and $d.StartsWith("\\")) { $hasExistingUnc = $true; break }
                        }
                    }
                } catch {}
            }
        }
        if (-not $hasExistingUnc) {
            Write-Host ""
            $inputLan = Read-Host "Optional: Enter shared LAN folder (e.g. \\\\SERVER\\Share\\STools) or press Enter to install from GitHub"
            if (-not [string]::IsNullOrWhiteSpace($inputLan)) {
                $effectiveLan = $inputLan.Trim()
            }
        }
    }

    $baseRelease = $ReleaseBaseUrl.TrimEnd('/')

    if ($hasAutoCAD) {
        Write-Host ""
        Write-Host "=== Installing STools for AutoCAD -> $AutoCadTargetDir ==="
        $adjAcad = if ($srcRoot) { Join-Path $srcRoot "AutoCAD\STools" } else { "" }
        $acadRemote = "$baseRelease/AutoCAD/STools"
        $usedLocal = Sync-PackageToTarget -CadLabel "AutoCAD" -SubFolder "AutoCAD\STools" -TargetDir $AutoCadTargetDir -AdjacentDir $adjAcad -LanRoot $effectiveLan -RemoteBaseUrl $acadRemote
        $localHint = if ($usedLocal -and -not $usedLocal.StartsWith("\\")) { $usedLocal } else { "" }
        Write-ZeroTokenUpdateConfig -TargetDir $AutoCadTargetDir -RawBaseUrl $acadRemote -LanRoot $effectiveLan -SubFolder "AutoCAD\STools" -AdjacentDir $localHint
        if (-not $SkipRegistry) {
            Configure-AutoCadRegistry -InstallDir $AutoCadTargetDir
        }
    }

    if ($hasZWCAD) {
        Write-Host ""
        Write-Host "=== Installing STools for ZWCAD -> $ZwCadTargetDir ==="
        $adjZw = if ($srcRoot) { Join-Path $srcRoot "ZWCAD\STools_ZWCAD" } else { "" }
        $zwRemote = "$baseRelease/ZWCAD/STools_ZWCAD"
        $usedLocal = Sync-PackageToTarget -CadLabel "ZWCAD" -SubFolder "ZWCAD\STools_ZWCAD" -TargetDir $ZwCadTargetDir -AdjacentDir $adjZw -LanRoot $effectiveLan -RemoteBaseUrl $zwRemote
        $localHint = if ($usedLocal -and -not $usedLocal.StartsWith("\\")) { $usedLocal } else { "" }
        Write-ZeroTokenUpdateConfig -TargetDir $ZwCadTargetDir -RawBaseUrl $zwRemote -LanRoot $effectiveLan -SubFolder "ZWCAD\STools_ZWCAD" -AdjacentDir $localHint
        if (-not $SkipRegistry) {
            Configure-ZwCadRegistry -InstallDir $ZwCadTargetDir
        }
    }

    Write-Host ""
    Write-Host "[ALL] STools installation complete! Open AutoCAD / ZWCAD to use STools."
} catch {
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
