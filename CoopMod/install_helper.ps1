param(
    [ValidateSet("install", "uninstall")]
    [string]$Mode = "install"
)

$ErrorActionPreference = "Stop"
$gameDir = $env:COOP_GAME_DIR
if ([string]::IsNullOrWhiteSpace($gameDir)) {
    $gameDir = (Get-Location).Path
}

$exePath = Join-Path $gameDir "Game.exe"
$iniPath = Join-Path $gameDir "Game.ini"
$iniBakPath = Join-Path $gameDir "Game.ini.coop_bak"
$rgssPath = Join-Path $gameDir "Game.rgss3a"
$rgssBakPath = Join-Path $gameDir "Game.rgss3a.coop_bak"
$coopDir = Join-Path $gameDir "CoopMod"
$loaderPath = Join-Path $coopDir "Loader.rvdata2"
$targetScriptsTxt = Join-Path $coopDir "target_scripts.txt"

if (-not (Test-Path -LiteralPath $exePath) -or -not (Test-Path -LiteralPath $iniPath)) {
    Write-Host "[ERROR] Game.exe or Game.ini not found in: $gameDir" -ForegroundColor Red
    Write-Host "Extract the archive into the root folder of BLACK SOULS II (where Game.exe is located)." -ForegroundColor Yellow
    exit 1
}

if ($Mode -eq "uninstall") {
    Write-Host "=== CoopMod Uninstaller ===" -ForegroundColor Cyan
    if (Test-Path -LiteralPath $iniBakPath) {
        Copy-Item -LiteralPath $iniBakPath -Destination $iniPath -Force
        Remove-Item -LiteralPath $iniBakPath -Force
        Write-Host "[OK] Restored Game.ini from backup." -ForegroundColor Green
    } elseif (Test-Path -LiteralPath $iniPath) {
        $origScript = "Data\Scripts.rvdata2"
        if (Test-Path -LiteralPath $targetScriptsTxt) {
            $t = (Get-Content -LiteralPath $targetScriptsTxt -Raw -Encoding UTF8).Trim()
            if ($t -and ($t.ToLowerInvariant() -ne "coopmod\loader.rvdata2")) {
                $origScript = $t
            }
        }
        $iniText = [System.IO.File]::ReadAllText($iniPath)
        $iniNew = [System.Text.RegularExpressions.Regex]::Replace(
            $iniText,
            '(?im)^(\s*scripts\s*=).*$',
            ('$1' + $origScript)
        )
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($iniPath, $iniNew, $utf8NoBom)
        Write-Host "[OK] Restored Scripts=$origScript in Game.ini." -ForegroundColor Green
    }

    if ((Test-Path -LiteralPath $rgssBakPath) -and (-not (Test-Path -LiteralPath $rgssPath))) {
        Move-Item -LiteralPath $rgssBakPath -Destination $rgssPath -Force
        Write-Host "[OK] Restored Game.rgss3a from backup." -ForegroundColor Green
    }

    Write-Host "Done! CoopMod disabled cleanly. (Your saves and CoopMod/ folder were kept.)" -ForegroundColor Green
    exit 0
}

Write-Host "=== CoopMod v1.0.9 Installer ===" -ForegroundColor Cyan
if (-not (Test-Path -LiteralPath $loaderPath)) {
    Write-Host "[ERROR] Missing CoopMod\Loader.rvdata2!" -ForegroundColor Red
    exit 1
}

# Step 1: If Steam encrypted archive Game.rgss3a exists, unpack it once and back it up
if (Test-Path -LiteralPath $rgssPath) {
    Write-Host "[1/2] Found Game.rgss3a (Steam archive). Unpacking with backup..." -ForegroundColor Yellow
    $csharp = @"
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class CoopRgss3aUnpacker {
    private class Entry {
        public string Name;
        public uint Offset;
        public uint Size;
        public uint DataKey;
    }

    public static int Unpack(string archivePath, string outRoot) {
        string fullRoot = Path.GetFullPath(outRoot).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
        var entries = new List<Entry>();
        using (var fs = new FileStream(archivePath, FileMode.Open, FileAccess.Read, FileShare.Read))
        using (var br = new BinaryReader(fs)) {
            byte[] hdr = br.ReadBytes(8);
            if (hdr.Length < 8 || Encoding.ASCII.GetString(hdr, 0, 6) != "RGSSAD" || hdr[6] != 0 || hdr[7] != 3) {
                throw new InvalidDataException("Unsupported archive header (expected RGSSAD v3).");
            }
            uint rawKey = br.ReadUInt32();
            uint tableKey;
            unchecked { tableKey = rawKey * 9u + 3u; }

            while (fs.Position + 4 <= fs.Length) {
                uint offset = br.ReadUInt32() ^ tableKey;
                if (offset == 0) break;
                if (fs.Position + 12 > fs.Length) throw new EndOfStreamException("Truncated RGSS3A table.");
                uint size = br.ReadUInt32() ^ tableKey;
                uint dataKey = br.ReadUInt32() ^ tableKey;
                uint nameLen = br.ReadUInt32() ^ tableKey;
                if (nameLen == 0 || nameLen > 4096) throw new InvalidDataException("Invalid entry name length.");
                byte[] encName = br.ReadBytes((int)nameLen);
                byte[] decName = new byte[nameLen];
                for (int i = 0; i < (int)nameLen; i++) {
                    decName[i] = (byte)(encName[i] ^ (byte)((tableKey >> ((i % 4) * 8)) & 0xFF));
                }
                string rel = Encoding.UTF8.GetString(decName).Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
                entries.Add(new Entry { Name = rel, Offset = offset, Size = size, DataKey = dataKey });
            }

            byte[] buf = new byte[65536];
            foreach (var e in entries) {
                string destPath = Path.GetFullPath(Path.Combine(fullRoot, e.Name));
                if (!destPath.StartsWith(fullRoot, StringComparison.OrdinalIgnoreCase)) {
                    throw new InvalidDataException("Unsafe archive path: " + e.Name);
                }
                string dir = Path.GetDirectoryName(destPath);
                if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);

                fs.Seek((long)e.Offset, SeekOrigin.Begin);
                uint remaining = e.Size;
                uint k = e.DataKey;
                long totalPos = 0;
                using (var outFs = new FileStream(destPath, FileMode.Create, FileAccess.Write)) {
                    while (remaining > 0) {
                        int toRead = (int)Math.Min((uint)buf.Length, remaining);
                        int got = fs.Read(buf, 0, toRead);
                        if (got <= 0) break;
                        for (int j = 0; j < got; j++) {
                            if (totalPos > 0 && (totalPos % 4) == 0) {
                                unchecked { k = k * 7u + 3u; }
                            }
                            buf[j] ^= (byte)((k >> ((int)(totalPos % 4) * 8)) & 0xFF);
                            totalPos++;
                        }
                        outFs.Write(buf, 0, got);
                        remaining -= (uint)got;
                    }
                }
            }
        }
        return entries.Count;
    }
}
"@
    if (-not ([System.Management.Automation.PSTypeName]'CoopRgss3aUnpacker').Type) {
        Add-Type -TypeDefinition $csharp -Language CSharp
    }
    $count = [CoopRgss3aUnpacker]::Unpack($rgssPath, $gameDir)
    Write-Host "[OK] Unpacked $count files from Game.rgss3a." -ForegroundColor Green
    if (-not (Test-Path -LiteralPath $rgssBakPath)) {
        Move-Item -LiteralPath $rgssPath -Destination $rgssBakPath -Force
    } else {
        $ts = Get-Date -Format "yyyyMMdd_HHmmss"
        Move-Item -LiteralPath $rgssPath -Destination ($rgssPath + ".coop_bak_$ts") -Force
    }
    Write-Host "[OK] Backed up Game.rgss3a -> Game.rgss3a.coop_bak" -ForegroundColor Green
} else {
    Write-Host "[1/2] Game files already unpacked (no Game.rgss3a)." -ForegroundColor Gray
}

# Step 2: Update Game.ini safely (preserving original Scripts= target and Game.ini.coop_bak)
if (-not (Test-Path -LiteralPath $iniBakPath)) {
    Copy-Item -LiteralPath $iniPath -Destination $iniBakPath -Force
    Write-Host "[OK] Saved backup Game.ini.coop_bak" -ForegroundColor Green
}

$iniContent = [System.IO.File]::ReadAllText($iniPath)
$m = [System.Text.RegularExpressions.Regex]::Match($iniContent, '(?im)^\s*scripts\s*=\s*(.+?)\s*$')
$origTarget = "Data\Scripts.rvdata2"
if ($m.Success) {
    $found = $m.Groups[1].Value.Trim()
    if ($found -and ($found.ToLowerInvariant() -ne "coopmod\loader.rvdata2") -and ($found.ToLowerInvariant() -ne "coopmod/loader.rvdata2")) {
        $origTarget = $found
    } elseif (Test-Path -LiteralPath $targetScriptsTxt) {
        $saved = (Get-Content -LiteralPath $targetScriptsTxt -Raw -Encoding UTF8).Trim()
        if ($saved -and ($saved.ToLowerInvariant() -ne "coopmod\loader.rvdata2")) {
            $origTarget = $saved
        }
    }
}

$checkScriptPath = Join-Path $gameDir ($origTarget -replace '/', '\')
if (-not (Test-Path -LiteralPath $checkScriptPath)) {
    Write-Host "[ERROR] Expected scripts file not found: $checkScriptPath" -ForegroundColor Red
    exit 1
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($targetScriptsTxt, $origTarget, $utf8NoBom)

if ($m.Success) {
    $iniNew = [System.Text.RegularExpressions.Regex]::Replace(
        $iniContent,
        '(?im)^(\s*scripts\s*=).*$',
        '${1}CoopMod\Loader.rvdata2'
    )
} else {
    $iniNew = $iniContent.TrimEnd() + "`r`nscripts=CoopMod\Loader.rvdata2`r`n"
}
[System.IO.File]::WriteAllText($iniPath, $iniNew, $utf8NoBom)

Write-Host "[2/2] Game.ini linked to CoopMod\Loader.rvdata2 (base: $origTarget)" -ForegroundColor Green
Write-Host ""
Write-Host "Installation complete! Launch Game.exe (via Steam or directly)." -ForegroundColor Cyan
Write-Host "To uninstall later, run Uninstall_CoopMod.bat." -ForegroundColor Gray
