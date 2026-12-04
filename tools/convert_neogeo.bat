<# :
@echo off
chcp 65001 >nul
setlocal
set "GB_SELF=%~f0"
set "GB_ARG1=%~1"
set "GB_DIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-Expression ([System.IO.File]::ReadAllText($env:GB_SELF, [System.Text.Encoding]::UTF8))"
echo.
pause
exit /b
#>

$ErrorActionPreference = "Stop"
$MAX_SDRAM_PAYLOAD = 62 * 1024 * 1024

function Parse-IntAuto([string]$val, [int64]$defaultVal = 0) {
    if ([string]::IsNullOrWhiteSpace($val)) { return $defaultVal }
    $s = $val.Trim()
    if ($s.StartsWith("0x", [System.StringComparison]::OrdinalIgnoreCase)) {
        return [Convert]::ToInt64($s.Substring(2), 16)
    }
    return [int64]$s
}

function Load-XmlCfg([string]$xmlPath) {
    $map = @{}
    if (-not $xmlPath -or -not (Test-Path -LiteralPath $xmlPath -PathType Leaf)) {
        return $map
    }
    try {
        [xml]$doc = Get-Content -LiteralPath $xmlPath -Raw -Encoding UTF8
        foreach ($rs in $doc.SelectNodes("//romset")) {
            $nameAttr = $rs.GetAttribute("name")
            if ([string]::IsNullOrWhiteSpace($nameAttr)) { continue }
            $names = $nameAttr.Split(",") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -ne "" }

            $pcm      = [uint32](Parse-IntAuto $rs.GetAttribute("pcm") 1)
            $ct0      = [uint32](Parse-IntAuto $rs.GetAttribute("ct0") 0)
            $link     = [uint32](Parse-IntAuto $rs.GetAttribute("link") 0)
            $sma      = [uint32](Parse-IntAuto $rs.GetAttribute("sma") 0)
            $pvc      = [uint32](Parse-IntAuto $rs.GetAttribute("pvc") 0)
            $cmc      = [uint32](Parse-IntAuto $rs.GetAttribute("cmc") 0)
            $rom_wait = [uint32](Parse-IntAuto $rs.GetAttribute("rom_wait") 0)
            $p_wait   = [uint32](Parse-IntAuto $rs.GetAttribute("p_wait") 0)

            $cart_chip  = if ($ct0 -ne 0) { [uint32]1 } elseif ($link -ne 0) { [uint32]2 } else { [uint32]0 }
            $cart_pchip = if ($pvc -ne 0) { [uint32]2 } else { [uint32]($sma -band 7) }

            [uint32]$cfg = (
                (($p_wait -band 3) -shl 29) -bor
                (($rom_wait -band 1) -shl 28) -bor
                (($cmc -band 3) -shl 26) -bor
                (($cart_chip -band 3) -shl 24) -bor
                (($pcm -band 1) -shl 23) -bor
                (($cart_pchip -band 7) -shl 20)
            )

            $altname = $rs.GetAttribute("altname")
            $vromb_off = Parse-IntAuto $rs.GetAttribute("vromb_offset") 0

            foreach ($n in $names) {
                $map[$n] = @{
                    cfg          = $cfg
                    altname      = if ([string]::IsNullOrWhiteSpace($altname)) { $n } else { $altname }
                    vromb_offset = $vromb_off
                }
            }
        }
    } catch {
        Write-Host "[WARN] Failed to parse $xmlPath : $_" -ForegroundColor Yellow
    }
    return $map
}

function Find-FileCI([string]$folder, [string]$target) {
    $p = Join-Path $folder $target
    if (Test-Path -LiteralPath $p -PathType Leaf) { return (Get-Item -LiteralPath $p) }
    return $null
}

function Write-UInt32LE([byte[]]$buf, [int]$offset, [uint32]$val) {
    $b = [BitConverter]::GetBytes($val)
    [Array]::Copy($b, 0, $buf, $offset, 4)
}

function Copy-FileSlice([System.IO.FileStream]$outFs, [string]$inPath, [int64]$offset, [int64]$length) {
    if ($length -le 0) { return }
    $inFs = [System.IO.File]::OpenRead($inPath)
    try {
        if ($offset -gt 0) { $inFs.Seek($offset, [System.IO.SeekOrigin]::Begin) | Out-Null }
        $buf = New-Object byte[] (1024 * 1024)
        $rem = $length
        while ($rem -gt 0) {
            $toRead = [int][Math]::Min($buf.Length, $rem)
            $read = $inFs.Read($buf, 0, $toRead)
            if ($read -le 0) { break }
            $outFs.Write($buf, 0, $read)
            $rem -= $read
        }
    } finally {
        $inFs.Dispose()
    }
}

function Pack-One([System.IO.DirectoryInfo]$folder, [string]$outDir, [hashtable]$xmlMap) {
    $pFile = Find-FileCI $folder.FullName "prom"
    $cFile = Find-FileCI $folder.FullName "crom0"
    if (-not $pFile -or -not $cFile) { return $false }

    $sFile  = Find-FileCI $folder.FullName "srom"
    $mFile  = Find-FileCI $folder.FullName "m1rom"
    $v1File = Find-FileCI $folder.FullName "vroma0"
    $v2File = Find-FileCI $folder.FullName "vromb0"

    [int64]$pLen  = $pFile.Length
    [int64]$sLen  = if ($sFile)  { $sFile.Length }  else { 0 }
    [int64]$mLen  = if ($mFile)  { $mFile.Length }  else { 0 }
    [int64]$v1Len = if ($v1File) { $v1File.Length } else { 0 }
    [int64]$v2Len = if ($v2File) { $v2File.Length } else { 0 }
    [int64]$cLen  = $cFile.Length

    $v2FromV1 = $false
    [int64]$v2Offset = 0

    $key = $folder.Name.ToLowerInvariant()
    $meta = $xmlMap[$key]
    if ($meta -and $meta.vromb_offset -gt 0 -and $v2Len -eq 0 -and $v1Len -gt $meta.vromb_offset) {
        $v2FromV1 = $true
        $v2Offset = $meta.vromb_offset
        $v2Len = $v1Len - $v2Offset
        $v1Len = $v2Offset
    }

    $sdramUsed = [Math]::Max($pLen, [int64]0x100000) + $cLen + $v1Len + $v2Len
    $status = if ($sdramUsed -le $MAX_SDRAM_PAYLOAD) { "OK" } else { "OVER_64MB" }

    $header = New-Object byte[] 0x1000
    $header[0] = 0x4E; $header[1] = 0x45; $header[2] = 0x4F; $header[3] = 0x01  # "NEO\x01"
    Write-UInt32LE $header 4  ([uint32]$pLen)
    Write-UInt32LE $header 8  ([uint32]$sLen)
    Write-UInt32LE $header 12 ([uint32]$mLen)
    Write-UInt32LE $header 16 ([uint32]$v1Len)
    Write-UInt32LE $header 20 ([uint32]$v2Len)
    Write-UInt32LE $header 24 ([uint32]$cLen)

    $rawTitle = if ($meta) { $meta.altname } else { $folder.Name }
    $asciiTitle = [regex]::Replace($rawTitle, "[^\x00-\x7F]", "")
    $titleBytes = [System.Text.Encoding]::ASCII.GetBytes($asciiTitle)
    $tLen = [Math]::Min($titleBytes.Length, 32)
    [Array]::Copy($titleBytes, 0, $header, 0x2C, $tLen)

    if ($meta) {
        $header[0x7C] = 0x4D; $header[0x7D] = 0x56; $header[0x7E] = 0x53; $header[0x7F] = 0x43  # "MVSC"
        Write-UInt32LE $header 0x80 $meta.cfg
    }

    if (-not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }
    $outPath = Join-Path $outDir ($folder.Name + ".neo")
    $outFs = [System.IO.File]::Create($outPath)
    try {
        $outFs.Write($header, 0, $header.Length)
        Copy-FileSlice $outFs $pFile.FullName 0 $pLen
        if ($sFile)  { Copy-FileSlice $outFs $sFile.FullName  0 $sLen }
        if ($mFile)  { Copy-FileSlice $outFs $mFile.FullName  0 $mLen }
        if ($v1File) { Copy-FileSlice $outFs $v1File.FullName 0 $v1Len }
        if ($v2FromV1) {
            Copy-FileSlice $outFs $v1File.FullName $v2Offset $v2Len
        } elseif ($v2File) {
            Copy-FileSlice $outFs $v2File.FullName 0 $v2Len
        }
        Copy-FileSlice $outFs $cFile.FullName 0 $cLen
    } finally {
        $outFs.Dispose()
    }

    $totalMb = (0x1000 + $pLen + $sLen + $mLen + $v1Len + $v2Len + $cLen) / (1024.0 * 1024.0)
    $line = "[{0,-9}] {1,-20} | Total {2,5:F2} MB (P={3}K S={4}K M1={5}K V1={6}K V2={7}K C={8}K)" -f `
        $status, ($folder.Name + ".neo"), $totalMb, `
        ([int]($pLen/1024)), ([int]($sLen/1024)), ([int]($mLen/1024)), `
        ([int]($v1Len/1024)), ([int]($v2Len/1024)), ([int]($cLen/1024))
    Write-Host $line
    return $true
}

$scriptDir = $env:GB_DIR.TrimEnd('\')
$src = if ([string]::IsNullOrWhiteSpace($env:GB_ARG1)) { $scriptDir } else { $env:GB_ARG1.TrimEnd('\') }
$outDir = Join-Path $src "neo_out"

Write-Host "========================================================"
Write-Host " Game Bub Neo Geo ROM Converter (Standalone, No Python)"
Write-Host "========================================================"
Write-Host "Input : $src"
Write-Host "Output: $outDir"
Write-Host ""

$xmlPath = Join-Path $src "romsets.xml"
if (-not (Test-Path -LiteralPath $xmlPath -PathType Leaf)) {
    $xmlPath = Join-Path $scriptDir "romsets.xml"
}
$xmlMap = Load-XmlCfg $xmlPath

$srcDir = Get-Item -LiteralPath $src
if (Find-FileCI $src "prom") {
    Pack-One $srcDir $outDir $xmlMap | Out-Null
} else {
    $count = 0
    foreach ($child in (Get-ChildItem -LiteralPath $src -Directory | Sort-Object Name)) {
        if (Pack-One $child $outDir $xmlMap) { $count++ }
    }
    Write-Host ""
    Write-Host "Done: converted $count game(s) into $outDir"
}
