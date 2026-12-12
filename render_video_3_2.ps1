# ==========================================
# Konfiguration (CPU High-Quality Edition)
# ==========================================
$FolderName = (Get-Item .).Name
$Out = "$FolderName.mp4"
$Width = 3840          # 4K UHD (erzwingt VP9/AV1 auf YouTube)
$Height = 2160
$SuperWidth = [int]($Width * 1.5) # 5760px Supersampling (exakt 16:9, spart ~45 % CPU-Zeit vs. 8000px)
$Fps = 60
$FadeLen = 1
$ZoomAmount = 0.07     # Konstanter Gesamt-Zoom (7 %) pro Bild unabhängig von der Anzeigedauer
$AudioFadeIn = 0.3
$AudioFadeOut = 1.5
$Crf = 20              # HEVC CRF 20 entspricht visuell x264 CRF 17-18 bei deutlich kleinerer Datei
$Preset = "medium"     # Optimaler Kompromiss aus Schärfe und CPU-Renderzeit für 4K 10-Bit HEVC

$Inv = [System.Globalization.CultureInfo]::InvariantCulture

# ==========================================
# Vorbereitung & Berechnungen
# ==========================================

# 1. Audio finden
$AudioFile = Get-ChildItem -File -Filter "*.mp3" | Select-Object -First 1
$Audio = $null
if ($AudioFile) {
    $Audio = $AudioFile.Name
    Write-Host "Verwende Audiodatei: $Audio" -ForegroundColor Cyan
} else {
    Write-Host "Keine .mp3 gefunden. Audio wird ignoriert." -ForegroundColor Yellow
}

# 2. Medien finden & natürlich sortieren (bild2 vor bild10)
$MediaFiles = Get-ChildItem -File |
    Where-Object { $_.Extension -match "\.(jpg|jpeg|png|mp4|mov)$" } |
    Sort-Object { [regex]::Replace($_.Name, '\d+', { $args[0].Value.PadLeft(10, '0') }) }

$MediaCount = $MediaFiles.Count
if ($MediaCount -eq 0) { Write-Host "Fehler: Keine Medien (Bilder/Videos) gefunden." -ForegroundColor Red; exit 1 }

# 3. Audiolänge ermitteln (falls vorhanden)
$TotalDur = 0
if ($Audio) {
    $TotalDurStr = & ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Audio
    $TotalDur = [double]::Parse($TotalDurStr, $Inv)
}

# 4. Medien analysieren (Videolängen messen)
$MediaList = @()
$TotalVideoDur = 0
$ImgCount = 0

foreach ($file in $MediaFiles) {
    $ext = $file.Extension.ToLower()
    if ($ext -match "\.(jpg|jpeg|png)$") {
        $MediaList += [PSCustomObject]@{ Type = 'Image'; Name = $file.Name; Duration = 0 }
        $ImgCount++
    } else {
        $durStr = & ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $file.FullName
        $dur = [double]::Parse($durStr, $Inv)
        $MediaList += [PSCustomObject]@{ Type = 'Video'; Name = $file.Name; Duration = $dur }
        $TotalVideoDur += $dur
    }
}

Write-Host "Verwende $ImgCount Bilder und $($MediaCount - $ImgCount) Videos (natürlich sortiert)." -ForegroundColor Cyan

# 5. Dynamische Anzeigedauer der Bilder berechnen
if ($ImgCount -gt 0) {
    if (-not $Audio) {
        Write-Host "Fehler: Du hast Bilder, aber keine Audiodatei. Bilder brauchen eine Audio-Länge als Referenz." -ForegroundColor Red; exit 1
    }

    $ImgDur = ($TotalDur + ($MediaCount - 1) * $FadeLen - $TotalVideoDur) / $ImgCount

    if ($ImgDur -le $FadeLen) {
        Write-Host "Fehler: Deine Videos sind insgesamt zu lang für die Audiospur! Die Bilder hätten keinen Platz mehr." -ForegroundColor Red; exit 1
    }

    $ImgDurStr = $ImgDur.ToString("F3", $Inv)
    Write-Host "Dynamische Bild-Dauer: $($ImgDurStr)s" -ForegroundColor Yellow

    foreach ($item in $MediaList) {
        if ($item.Type -eq 'Image') { $item.Duration = $ImgDur }
    }
} else {
    Write-Host "Nur Videos gefunden. Audiospur wird (falls vorhanden) nach Ablauf der Videos abgeschnitten." -ForegroundColor Yellow
}

# Ziel-Gesamtdauer für Fortschrittsanzeige ermitteln
$TargetDur = $TotalDur
if ($ImgCount -eq 0) {
    $TotalVideoTimeline = [math]::Max(0.1, $TotalVideoDur - ($MediaCount - 1) * $FadeLen)
    if ($Audio) {
        $TargetDur = [math]::Min($TotalDur, $TotalVideoTimeline)
    } else {
        $TargetDur = $TotalVideoTimeline
    }
}
if ($TargetDur -le 0) { $TargetDur = 1 }
$TotTimeFormatted = [TimeSpan]::FromSeconds($TargetDur).ToString("hh\:mm\:ss")

# ==========================================
# FFmpeg Kommando und Filtergraph aufbauen
# ==========================================
$ArgsList = @("-y", "-loglevel", "warning", "-nostats", "-progress", "pipe:1")
$FilterParts = New-Object System.Collections.Generic.List[string]

# Inputs laden
foreach ($item in $MediaList) {
    $durStr = $item.Duration.ToString("F3", $Inv)
    if ($item.Type -eq 'Image') {
        $ArgsList += "-loop", "1", "-t", $durStr, "-i", $item.Name
    } else {
        $ArgsList += "-an", "-i", $item.Name
    }
}

# Audio laden (falls vorhanden)
if ($Audio) {
    $ArgsList += "-i", $Audio
}

# Einzel-Clips aufbereiten (bereits in 10-Bit yuv420p10le für verlustfreie xfade-Blenden)
$ZoomAmtStr = $ZoomAmount.ToString("0.###", $Inv)
$ZoomMaxStr = (1.0 + $ZoomAmount).ToString("0.###", $Inv)
$ImgIdx = 0

for ($i = 0; $i -lt $MediaCount; $i++) {
    $item = $MediaList[$i]

    if ($item.Type -eq 'Image') {
        $frames = [math]::Max(1, [math]::Floor($item.Duration * $Fps + 0.5))

        switch ($ImgIdx % 4) {
            0 {
                # 1. Sanftes Reinzoomen (zentriert)
                $zExpr = "1.0+${ZoomAmtStr}*(on/$frames)"
                $xExpr = "iw/2-(iw/zoom/2)"
                $yExpr = "ih/2-(ih/zoom/2)"
            }
            1 {
                # 2. Sanftes Rauszoomen (zentriert)
                $zExpr = "${ZoomMaxStr}-${ZoomAmtStr}*(on/$frames)"
                $xExpr = "iw/2-(iw/zoom/2)"
                $yExpr = "ih/2-(ih/zoom/2)"
            }
            2 {
                # 3. Leichter Schwenk Links -> Rechts + sanfter Zoom
                $zExpr = "1.03+0.05*(on/$frames)"
                $xExpr = "(iw-iw/zoom)*(0.35+0.30*(on/$frames))"
                $yExpr = "ih/2-(ih/zoom/2)"
            }
            3 {
                # 4. Leichter Schwenk Rechts -> Links + sanfter Zoom
                $zExpr = "1.03+0.05*(on/$frames)"
                $xExpr = "(iw-iw/zoom)*(0.65-0.30*(on/$frames))"
                $yExpr = "ih/2-(ih/zoom/2)"
            }
        }
        $ImgIdx++

        $FilterParts.Add("[$($i):v]scale=${Width}:${Height}:force_original_aspect_ratio=decrease:flags=lanczos,pad=${Width}:${Height}:(ow-iw)/2:(oh-ih)/2,scale=${SuperWidth}:-1:flags=lanczos,zoompan=z='$zExpr':x='$xExpr':y='$yExpr':d=$($frames):s=${Width}x${Height}:fps=$($Fps),setsar=1,format=yuv420p10le[s$($i)]")
    } else {
        # Video mit PTS-Reset, Lanczos-Schärfe und 10-Bit auf 4K & 60fps bringen
        $FilterParts.Add("[$($i):v]setpts=PTS-STARTPTS,scale=${Width}:${Height}:force_original_aspect_ratio=decrease:flags=lanczos,pad=${Width}:${Height}:(ow-iw)/2:(oh-ih)/2,fps=$($Fps),setsar=1,format=yuv420p10le[s$($i)]")
    }
}

# Überblendungen verketten + Deband, subtiles Film-Grain & Vignette
if ($MediaCount -gt 1) {
    $LastNode = "s0"
    $CurrentOffset = 0
    for ($i = 1; $i -lt $MediaCount; $i++) {
        $prevItem = $MediaList[$i - 1]

        $CurrentOffset = $CurrentOffset + $prevItem.Duration - $FadeLen
        $OffsetStr = $CurrentOffset.ToString("F3", $Inv)
        $NextNode = "v$($i)"

        $FilterParts.Add("[$LastNode][s$($i)]xfade=transition=fade:duration=${FadeLen}:offset=${OffsetStr}[$NextNode]")
        $LastNode = $NextNode
    }
    $FilterParts.Add("[${LastNode}]deband=1thr=0.02:2thr=0.02:3thr=0.02:blur=1,noise=alls=3:allf=t+u,vignette=PI/5,format=yuv420p10le[vout]")
} else {
    $FilterParts.Add("[s0]deband=1thr=0.02:2thr=0.02:3thr=0.02:blur=1,noise=alls=3:allf=t+u,vignette=PI/5,format=yuv420p10le[vout]")
}

# Audio-Handling (YouTube Loudness -14 LUFS -> 48 kHz Resample -> Fade-In & Fade-Out)
if ($Audio) {
    $EffectiveDur = $TotalDur
    if ($ImgCount -eq 0) {
        $TotalVideoTimeline = [math]::Max(0, $TotalVideoDur - ($MediaCount - 1) * $FadeLen)
        $EffectiveDur = [math]::Min($TotalDur, $TotalVideoTimeline)
    }

    $FadeInStr = $AudioFadeIn.ToString("F3", $Inv)
    $FadeOutDur = [math]::Min($AudioFadeOut, $EffectiveDur / 2)
    $FadeOutStart = [math]::Max(0, $EffectiveDur - $FadeOutDur)
    $FadeOutStartStr = $FadeOutStart.ToString("F3", $Inv)
    $FadeOutDurStr = $FadeOutDur.ToString("F3", $Inv)

    $AudioFilter = "[$($MediaCount):a]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=48000,afade=t=in:st=0:d=${FadeInStr}"
    if ($FadeOutDur -gt 0.01) {
        $AudioFilter += ",afade=t=out:st=${FadeOutStartStr}:d=${FadeOutDurStr}"
    }
    $AudioFilter += "[aout]"
    $FilterParts.Add($AudioFilter)
}

# Filtergraph in temporäre Datei (UTF-8 ohne BOM) auslagern
# FFmpeg 8/9+ nutzt "-/filter_complex" statt des entfernten "-filter_complex_script"
$FilterFlag = "-/filter_complex"
$VersionLine = (& ffmpeg -version | Select-Object -First 1)
if ($VersionLine -match 'ffmpeg version (\d+)\.') {
    if ([int]$Matches[1] -lt 8) {
        $FilterFlag = "-filter_complex_script"
    }
}

$FilterComplex = $FilterParts -join ";`n"
$FilterScriptPath = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "ffmpeg_filter_$([guid]::NewGuid().ToString('N')).txt")
[System.IO.File]::WriteAllText($FilterScriptPath, $FilterComplex, [System.Text.UTF8Encoding]::new($false))

$ArgsList += $FilterFlag, $FilterScriptPath, "-map", "[vout]"
if ($Audio) {
    $ArgsList += "-map", "[aout]"
}

# Rendern (4K 60fps, 10-Bit HEVC Main10, BT.709 HD-Farbraum, 320k Audio)
$ArgsList += "-c:v", "libx265", "-preset", $Preset, "-crf", "$Crf", "-profile:v", "main10", "-tag:v", "hvc1", `
             "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", `
             "-x265-params", "colorprim=bt709:transfer=bt709:colormatrix=bt709", "-pix_fmt", "yuv420p10le", `
             "-c:a", "aac", "-b:a", "320k", "-movflags", "+faststart", "-shortest", $Out

# ==========================================
# Rendering mit Live-Fortschrittsbalken
# ==========================================
$Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
$CurrentSec = 0.0
$CurrentFps = "0"
$CurrentSpeed = "0x"
$OrigTitle = ""
try { $OrigTitle = $Host.UI.RawUI.WindowTitle } catch {}

try {
    Write-Host "Starte 4K CPU-Rendering (3840x2160, 60 fps, 10-Bit HEVC, CRF $Crf)..." -ForegroundColor Green

    & ffmpeg @ArgsList | ForEach-Object {
        if ($_ -match '^([^=]+)=(.*)$') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim()

            switch ($key) {
                'out_time_us' {
                    if ($val -match '^\d+$') {
                        $CurrentSec = [double]$val / 1000000.0
                    }
                }
                'fps' {
                    $CurrentFps = $val
                }
                'speed' {
                    $CurrentSpeed = $val
                }
                'progress' {
                    $Pct = [math]::Min(100, [math]::Max(0, [math]::Round(($CurrentSec / $TargetDur) * 100, 1)))
                    $CurTimeFormatted = [TimeSpan]::FromSeconds([math]::Min($CurrentSec, $TargetDur)).ToString("hh\:mm\:ss")

                    $EtaStr = "berechne..."
                    $ElapsedSec = $Stopwatch.Elapsed.TotalSeconds
                    if ($CurrentSec -gt 0.5 -and $ElapsedSec -gt 1.0) {
                        $RemainingSec = ($TargetDur - $CurrentSec) * ($ElapsedSec / $CurrentSec)
                        $EtaStr = [TimeSpan]::FromSeconds([math]::Max(0, $RemainingSec)).ToString("hh\:mm\:ss")
                    }

                    $StatusText = "$Pct % | $CurTimeFormatted / $TotTimeFormatted | Tempo: $CurrentSpeed ($CurrentFps fps) | Restzeit: $EtaStr"
                    Write-Progress -Activity "4K Rendering: $Out" -Status $StatusText -PercentComplete ([int]$Pct)
                    try { $Host.UI.RawUI.WindowTitle = "[$Pct%] $Out - Restzeit: $EtaStr" } catch {}
                }
            }
        }
    }

    Write-Progress -Activity "4K Rendering: $Out" -Completed
    try { $Host.UI.RawUI.WindowTitle = $OrigTitle } catch {}

    if ($LASTEXITCODE -ne 0) {
        Write-Host "Fehler beim Rendering (FFmpeg Exit-Code: $LASTEXITCODE)." -ForegroundColor Red
        exit $LASTEXITCODE
    }
    $TotalRenderTime = $Stopwatch.Elapsed.ToString("hh\:mm\:ss")
    Write-Host "Fertig! Das Video wurde als $Out gespeichert (Renderzeit: $TotalRenderTime)." -ForegroundColor Green
} finally {
    Write-Progress -Activity "4K Rendering: $Out" -Completed
    try { $Host.UI.RawUI.WindowTitle = $OrigTitle } catch {}
    if (Test-Path $FilterScriptPath) {
        Remove-Item $FilterScriptPath -Force
    }
}
