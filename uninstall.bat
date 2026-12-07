@echo off
setlocal
set "STOOLS_SELF=%~f0"
set "NONINTERACTIVE=0"
echo.%* | findstr /I /C:"-NonInteractive" >nul && set "NONINTERACTIVE=1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$m='###__PS_'+'START__###'; $c=[System.IO.File]::ReadAllText($env:STOOLS_SELF,[System.Text.Encoding]::UTF8); $i=$c.IndexOf($m); if($i -lt 0){Write-Error 'Uninstaller payload missing'; exit 1}; &([scriptblock]::Create($c.Substring($i+$m.Length))) %*"
if errorlevel 1 (
  echo.
  echo [ERROR] STools uninstall failed.
  if "%NONINTERACTIVE%"=="0" pause
  exit /b 1
)
echo.
if "%NONINTERACTIVE%"=="0" pause
exit /b 0
###__PS_START__###
param(
    [string]$AutoCadTargetDir = "C:\STools",
    [string]$ZwCadTargetDir = "C:\STools_ZWCAD",
    [switch]$AutoCADOnly,
    [switch]$ZWCADOnly,
    [switch]$KeepFiles,
    [switch]$SkipRegistry,
    [switch]$NonInteractive,
    [switch]$ForceCloseCad,
    [switch]$PurgeUserData
)

$ErrorActionPreference = "Stop"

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
    if (-not (Test-Path -LiteralPath $TargetDir)) { return }

    $procs = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }

    $lockedDlls = @()
    foreach ($dllName in @("SToolsLoader.dll", "STools.dll")) {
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
        $ans = Read-Host "Close $CadLabel process(es) (PID: $pidList) now before removing files? [Y/N]"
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
        Write-Warning "[$CadLabel] Still locking '$($stillLocked -join "', '")' (PID: $pidList). Registry/LISP cleanup will proceed; locked file(s) can be deleted after closing $CadLabel or rebooting."
        return
    }

    Write-Warning "[$CadLabel] Skipping process close for PID(s) [$pidList]. Registry/LISP cleanup will proceed; locked file(s) may remain until $CadLabel is closed."
}

function Remove-SemicolonPath {
    param(
        [string]$Existing,
        [string]$PathToRemove
    )
    if ([string]::IsNullOrWhiteSpace($Existing)) { return $Existing }
    $normalizedTarget = $PathToRemove.TrimEnd('\').ToLowerInvariant()
    $kept = @()
    foreach ($entry in ($Existing -split ';')) {
        $trimmed = $entry.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        if ($trimmed.TrimEnd('\').ToLowerInvariant() -eq $normalizedTarget) { continue }
        $kept += $trimmed
    }
    return ($kept -join ';')
}

function Remove-SToolsFromStartupLsp {
    param(
        [string]$FilePath,
        [string]$MarkerTag
    )
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [PSCustomObject]@{ Status = "NotFound"; BackupPath = $null }
    }

    $content = [System.IO.File]::ReadAllText($FilePath)
    $escapedTag = [regex]::Escape($MarkerTag)
    $pattern = "(?s)[ \t]*;;; --- $escapedTag ---.*?;;; --- End $escapedTag ---\r?\n?"
    if ($content -notmatch $pattern) {
        if ($content -match '(?i)SToolsLoader\.dll|STools(?:_ZWCAD)?[\\/]STools\.dll') {
            return [PSCustomObject]@{ Status = "ManualCheck"; BackupPath = $null }
        }
        return [PSCustomObject]@{ Status = "NotPresent"; BackupPath = $null }
    }

    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $backupPath = "$FilePath.bak_uninstall_$stamp"
    Copy-Item -LiteralPath $FilePath -Destination $backupPath -Force

    $updated = [regex]::Replace($content, $pattern, "")
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($FilePath, $updated, $utf8NoBom)

    return [PSCustomObject]@{ Status = "Removed"; BackupPath = $backupPath }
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
        Write-Host "  [AutoCAD] Removed legacy bundle: $BundlePath"
    } catch {
        Write-Warning "[AutoCAD] Could not remove '$BundlePath' ($($_.Exception.Message))."
    }
}

function Clean-CadProfilesRegistry {
    param(
        [string]$CadLabel,
        [string]$RegRoot,
        [string]$LeafKeyName,
        [string]$SearchPropName,
        [string[]]$DocFileNames,
        [string]$MarkerTag,
        [string]$InstallDir
    )
    if (-not (Test-Path -LiteralPath $RegRoot)) {
        Write-Host "[$CadLabel] No Registry profile found under $RegRoot (skipping)."
        return
    }

    $profileKeys = Get-ChildItem -Path $RegRoot -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -eq $LeafKeyName -and $_.PSParentPath -match "\\Profiles\\" }
    if (-not $profileKeys) {
        Write-Host "[$CadLabel] No profiles found under $RegRoot."
        return
    }

    $normInstall = $InstallDir.TrimEnd('\').ToLowerInvariant()
    $cleanedDocs = @{}

    foreach ($key in $profileKeys) {
        $props = Get-ItemProperty -LiteralPath $key.PSPath
        $profileLabel = $key.PSParentPath -replace '^.*\\Profiles\\', ''

        if ($null -ne $props.PSObject.Properties["TRUSTEDPATHS"]) {
            $oldTrusted = [string]$props.TRUSTEDPATHS
            $newTrusted = Remove-SemicolonPath -Existing $oldTrusted -PathToRemove $InstallDir
            if ($newTrusted -ne $oldTrusted) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name "TRUSTEDPATHS" -Value $newTrusted
                Write-Host "  [$CadLabel TRUSTEDPATHS] Removed $InstallDir from $profileLabel"
            }
        }

        if ($null -ne $props.PSObject.Properties[$SearchPropName]) {
            $oldSearch = [string]$props.$SearchPropName
            if (-not [string]::IsNullOrWhiteSpace($oldSearch)) {
                foreach ($dir in ($oldSearch -split ';')) {
                    $d = $dir.Trim()
                    if ([string]::IsNullOrWhiteSpace($d) -or $d.Contains('%')) { continue }
                    if ($d.TrimEnd('\').ToLowerInvariant() -eq $normInstall) { continue }
                    foreach ($docName in $DocFileNames) {
                        $candidate = Join-Path $d $docName
                        if (Test-Path -LiteralPath $candidate) {
                            $normDoc = $candidate.ToLowerInvariant()
                            if (-not $cleanedDocs.ContainsKey($normDoc)) {
                                $res = Remove-SToolsFromStartupLsp -FilePath $candidate -MarkerTag $MarkerTag
                                $cleanedDocs[$normDoc] = $res
                                if ($res.Status -eq "Removed") {
                                    Write-Host "  [$CadLabel LISP] Removed STools block from $candidate (backup: $($res.BackupPath))"
                                } elseif ($res.Status -eq "ManualCheck") {
                                    Write-Warning "  [$CadLabel LISP] Found STools reference without marker block in '$candidate'. Inspect and remove it manually."
                                }
                            }
                        }
                    }
                }
            }

            $newSearch = Remove-SemicolonPath -Existing $oldSearch -PathToRemove $InstallDir
            if ($newSearch -ne $oldSearch) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name $SearchPropName -Value $newSearch
                Write-Host "  [$CadLabel $SearchPropName] Removed $InstallDir from $profileLabel"
            }
        }
    }
}

function Clean-AutoCadRegistry {
    param([string]$InstallDir)
    Remove-LegacyBundle -BundlePath "C:\ProgramData\Autodesk\ApplicationPlugins\STools.bundle"
    Remove-LegacyBundle -BundlePath (Join-Path $env:APPDATA "Autodesk\ApplicationPlugins\STools.bundle")
    Remove-LegacyBundle -BundlePath "C:\ProgramData\Autodesk\ApplicationPlugins\MyStructuralTools.bundle"

    Clean-CadProfilesRegistry `
        -CadLabel "AutoCAD" `
        -RegRoot "HKCU:\Software\Autodesk\AutoCAD" `
        -LeafKeyName "General" `
        -SearchPropName "ACAD" `
        -DocFileNames @("acaddoc.lsp") `
        -MarkerTag "STools Auto-Load" `
        -InstallDir $InstallDir
}

function Clean-ZwCadRegistry {
    param([string]$InstallDir)
    Clean-CadProfilesRegistry `
        -CadLabel "ZWCAD" `
        -RegRoot "HKCU:\Software\ZWSOFT\ZWCAD" `
        -LeafKeyName "Config" `
        -SearchPropName "ZWCADSEARCHPATH" `
        -DocFileNames @("zwcaddoc.lsp", "acaddoc.lsp") `
        -MarkerTag "STools_ZWCAD Auto-Load" `
        -InstallDir $InstallDir
}

function Remove-InstallDirectory {
    param(
        [string]$CadLabel,
        [string]$TargetDir
    )
    if (-not (Test-Path -LiteralPath $TargetDir)) {
        Write-Host "[$CadLabel] Directory not found (already removed): $TargetDir"
        return
    }

    try {
        Remove-Item -LiteralPath $TargetDir -Recurse -Force -ErrorAction Stop
        Write-Host "[$CadLabel OK] Removed directory: $TargetDir"
        return
    } catch {
    }

    $lockedFiles = @()
    $files = Get-ChildItem -LiteralPath $TargetDir -Recurse -File -Force -ErrorAction SilentlyContinue
    foreach ($f in $files) {
        try {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop
        } catch {
            $lockedFiles += $f.FullName
        }
    }

    $dirs = Get-ChildItem -LiteralPath $TargetDir -Recurse -Directory -Force -ErrorAction SilentlyContinue |
        Sort-Object { $_.FullName.Length } -Descending
    foreach ($d in $dirs) {
        try {
            if ((Get-ChildItem -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                Remove-Item -LiteralPath $d.FullName -Force -ErrorAction SilentlyContinue
            }
        } catch {
        }
    }

    try {
        if ((Get-ChildItem -LiteralPath $TargetDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
            Remove-Item -LiteralPath $TargetDir -Force -ErrorAction Stop
            Write-Host "[$CadLabel OK] Removed directory: $TargetDir"
            return
        }
    } catch {
    }

    if ($lockedFiles.Count -gt 0) {
        Write-Warning "[$CadLabel] Removed all unlocked files, but the following locked file(s) remain in '$TargetDir': $($lockedFiles -join ', '). Close CAD / reboot Windows and delete '$TargetDir' manually."
    } else {
        Write-Warning "[$CadLabel] Could not completely remove '$TargetDir'. Please remove any remaining items manually."
    }
}

# --- Main Uninstaller Flow ---
try {
    if ($AutoCADOnly -and $ZWCADOnly) {
        throw "Cannot specify both -AutoCADOnly and -ZWCADOnly."
    }

    $removeAutoCAD = -not $ZWCADOnly
    $removeZWCAD = -not $AutoCADOnly
    $isInteractive = (-not $NonInteractive) -and [Environment]::UserInteractive

    if ($isInteractive) {
        Write-Host "=== STools Uninstaller ==="
        if ($removeAutoCAD) { Write-Host "  - AutoCAD target : $AutoCadTargetDir" }
        if ($removeZWCAD)   { Write-Host "  - ZWCAD target   : $ZwCadTargetDir" }
        if ($SkipRegistry)  { Write-Host "  - Registry/LISP  : Skipped (-SkipRegistry)" }
        if ($KeepFiles)     { Write-Host "  - Files          : Kept (-KeepFiles)" }
        Write-Host ""
        $confirm = Read-Host "Proceed with STools uninstall? [Y/N]"
        if ($confirm -notmatch '^(?i)y(es)?$') {
            Write-Host "[CANCELLED] Uninstall aborted."
            exit 0
        }
    }

    if (-not $KeepFiles) {
        if ($removeAutoCAD) {
            Test-CadFileLock -ProcessName "acad" -TargetDir $AutoCadTargetDir -CadLabel "AutoCAD" -AllowAutoClose:$ForceCloseCad -Interactive:$isInteractive
        }
        if ($removeZWCAD) {
            Test-CadFileLock -ProcessName "ZWCAD" -TargetDir $ZwCadTargetDir -CadLabel "ZWCAD" -AllowAutoClose:$ForceCloseCad -Interactive:$isInteractive
        }
    }

    if (-not $SkipRegistry) {
        if ($removeAutoCAD) {
            Write-Host ""
            Write-Host "=== Cleaning AutoCAD Registry & Startup LISP ==="
            Clean-AutoCadRegistry -InstallDir $AutoCadTargetDir
        }
        if ($removeZWCAD) {
            Write-Host ""
            Write-Host "=== Cleaning ZWCAD Registry & Startup LISP ==="
            Clean-ZwCadRegistry -InstallDir $ZwCadTargetDir
        }
    }

    if (-not $KeepFiles) {
        if ($removeAutoCAD) {
            Write-Host ""
            Write-Host "=== Removing AutoCAD STools Files ==="
            Remove-InstallDirectory -CadLabel "AutoCAD" -TargetDir $AutoCadTargetDir
        }
        if ($removeZWCAD) {
            Write-Host ""
            Write-Host "=== Removing ZWCAD STools Files ==="
            Remove-InstallDirectory -CadLabel "ZWCAD" -TargetDir $ZwCadTargetDir
        }
    }

    if ($PurgeUserData) {
        $userDataDir = Join-Path $env:APPDATA "STools"
        if (Test-Path -LiteralPath $userDataDir) {
            Remove-InstallDirectory -CadLabel "UserData" -TargetDir $userDataDir
        }
    }

    Write-Host ""
    Write-Host "[ALL] STools uninstall complete."
} catch {
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
