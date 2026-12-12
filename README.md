# 4K High-Quality Video Render-Skript (`render_video_3_2.ps1`)

Dieses PowerShell-Skript automatisiert die Erstellung von hochauflösenden **4K-UHD-Videos (3840×2160, 60 fps, 10-Bit HEVC)** aus einem Ordner voller Bilder, Videoclips und einer Audiospur. Es ist speziell darauf optimiert, auf Plattformen wie YouTube die bestmögliche Bild- und Tonqualität (VP9/AV1-Codec-Erzwingung, -14 LUFS Loudness) zu erzielen.

---

## 📋 Inhaltsverzeichnis

1. [Systemvoraussetzungen](#systemvoraussetzungen)
2. [Ordnerstruktur & Verwendung](#ordnerstruktur--verwendung)
3. [Konfigurationsparameter](#konfigurationsparameter)
4. [Detaillierte Funktionsbeschreibung](#detaillierte-funktionsbeschreibung)
   - [1. Medien- & Audioerkennung](#1-medien---audioerkennung)
   - [2. Dynamische Zeitberechnung](#2-dynamische-zeitberechnung)
   - [3. Bildbearbeitung & Ken-Burns-Effekt](#3-bildbearbeitung--ken-burns-effekt)
   - [4. Videoclip-Normalisierung](#4-videoclip-normalisierung)
   - [5. Übergänge & Bildoptimierung (Post-Processing)](#5-übergänge--bildoptimierung-post-processing)
   - [6. Audio-Mastering](#6-audio-mastering)
   - [7. Filtergraph-Auslagerung & Encoding](#7-filtergraph-auslagerung--encoding)
   - [8. Live-Fortschrittsanzeige](#8-live-fortschrittsanzeige)

---

## ⚙️ Systemvoraussetzungen

* **Betriebssystem:** Windows 10 / 11 mit PowerShell 5.1 oder PowerShell 7+
* **FFmpeg & FFprobe:** Eine aktuelle Installation von FFmpeg (empfohlen ab Version 8.0 / 9.0, inklusive `libx265`), die im Windows-`PATH` hinterlegt ist.

---

## 📁 Ordnerstruktur & Verwendung

Lege alle benötigten Dateien gemeinsam mit dem Skript (und optional der `start_render.bat`) in einen Projektordner. **Der Name des Ordners wird automatisch als Dateiname für das fertige `.mp4`-Video verwendet.**

### Unterstützte Dateiformate
* **Bilder:** `.jpg`, `.jpeg`, `.png`
* **Videos:** `.mp4`, `.mov` (werden ohne eigene Tonspur übernommen)
* **Audio:** `.mp3` (es wird automatisch die erste gefundene MP3-Datei im Ordner verwendet)

### Starten des Rendervorgangs
* **Per Doppelklick:** Starte die beigefügte `start_render.bat` (umgeht automatisch Windows-Sicherheitswarnungen und Execution-Policies).
* **Über PowerShell:**
  ```powershell
  Unblock-File -Path ".\render_video_3_2.ps1"
  Set-ExecutionPolicy Bypass -Scope Process -Force
  .\render_video_3_2.ps1
  ```

---

## 🛠️ Konfigurationsparameter

Am Anfang des Skripts lassen sich alle zentralen Werte anpassen:

| Variable | Standardwert | Beschreibung |
| :--- | :--- | :--- |
| `$Width` / `$Height` | `3840` / `2160` | Zielauflösung in 4K UHD. Erzwingt auf YouTube den hochwertigen VP9- bzw. AV1-Codec. |
| `$SuperWidth` | `5760` (`$Width * 1.5`) | Zwischenauflösung für das Supersampling vor dem Zoom (verhindert Mikroruckeln). |
| `$Fps` | `60` | Bildwiederholrate des fertigen Videos für flüssige Kamerafahrten und Blenden. |
| `$FadeLen` | `1` | Dauer der weichen Überblendung (`xfade`) zwischen zwei Medien in Sekunden. |
| `$ZoomAmount` | `0.07` | Konstanter Gesamt-Zoom (7 %) pro Bild – unabhängig von der Anzeigedauer. |
| `$AudioFadeIn` | `0.3` | Dauer des Audio-Einblendens am Videoanfang in Sekunden. |
| `$AudioFadeOut` | `1.5` | Dauer des Audio-Ausblendens am Videoende in Sekunden. |
| `$Crf` | `20` | Qualitätsfaktor für `libx265` (niedriger = höhere Qualität; `20` entspricht ca. x264 CRF 17–18). |
| `$Preset` | `"medium"` | Kompressionsgeschwindigkeit der CPU (`slow` = etwas kleiner/schärfer, `fast` = schneller). |

---

## 🔍 Detaillierte Funktionsbeschreibung

### 1. Medien- & Audioerkennung
* **Audio-Suche:** Das Skript sucht im aktuellen Verzeichnis nach der ersten `.mp3`-Datei. Falls keine vorhanden ist, wird ein reines Video ohne Tonspur gerendert.
* **Natürliche Sortierung:** Über einen regulären Ausdruck (`[regex]::Replace`) werden Zahlen in Dateinamen intern auf 10 Stellen mit Nullen aufgefüllt. Dadurch wird `bild2.png` korrekt **vor** `bild10.png` einsortiert.

### 2. Dynamische Zeitberechnung
* Mithilfe von `ffprobe` ermittelt das Skript die exakte Länge der Audiodatei sowie die Dauer aller vorhandenen Videoclips.
* Die verbleibende Zeit (inklusive der Überlappungszeiten durch die `$FadeLen`-Blenden) wird **gleichmäßig auf alle vorhandenen Bilder aufgeteilt**.
* *Plausibilitätsprüfung:* Sind die Videoclips zusammen länger als die Audiospur oder existieren Bilder ohne Audiodatei, bricht das Skript mit einer klaren Fehlermeldung ab.

### 3. Bildbearbeitung & Ken-Burns-Effekt
Jedes Bild durchläuft eine mehrstufige Filterkette für maximale Schärfe und Bewegung:
1. **16:9-Normierung (`scale` + `pad`):** Bilder mit abweichendem Seitenverhältnis werden per `Lanczos`-Algorithmus eingepasst und mit schwarzen Balken auf 16:9 ergänzt, um Verzerrungen zu verhindern.
2. **Supersampling (`5760px`):** Vor der Kamerafahrt wird das Bild auf 150 % der 4K-Breite hochskaliert. Dadurch kann `zoompan` Subpixel-Bewegungen ohne Zittern oder Treppcheneffekte berechnen.
3. **4-fach wechselnder Ken-Burns-Effekt (`zoompan`):** Um Monotonie zu vermeiden, wechseln sich vier Bewegungsmuster zyklisch ab – jeweils exakt abgestimmt auf die individuelle Frame-Anzahl (`$frames`) des Bildes:
   * **Muster 1:** Sanftes Reinzoomen zur Bildmitte (`1.0` $\rightarrow$ `1.07`).
   * **Muster 2:** Sanftes Rauszoomen aus der Bildmitte (`1.07` $\rightarrow$ `1.0`).
   * **Muster 3:** Leichter Schwenk von links nach rechts kombiniert mit sanftem Zoom.
   * **Muster 4:** Leichter Schwenk von rechts nach links kombiniert mit sanftem Zoom.

### 4. Videoclip-Normalisierung
* Vorhandene `.mp4`- und `.mov`-Dateien werden stummgeschaltet (`-an`), ihr Zeitstempel wird zurückgesetzt (`setpts=PTS-STARTPTS`), und sie werden per `Lanczos`-Skalierung sowie Bildraten-Anpassung (`fps=60`) nahtlos an das 4K-Format der Bilder angeglichen.

### 5. Übergänge & Bildoptimierung (Post-Processing)
* **10-Bit-Pipeline:** Alle Einzelclips werden noch vor den Übergängen in das 10-Bit-Farbformat `yuv420p10le` konvertiert.
* **Weiche Blenden (`xfade`):** Alle Medien werden mit weichen Crossfades (`transition=fade`) verbunden.
* **Artefakt-Schutz & Look:**
  * `deband`: Glättet feine Farbverläufe und verhindert Stufenbildung (Color Banding).
  * `noise=alls=3:allf=t+u`: Fügt ein kaum sichtbares, zeitlich variierendes Film-Grain hinzu. Dies verhindert, dass Video-Codecs dunkle Flächen zu matschigen Blöcken komprimieren.
  * `vignette=PI/5`: Erzeugt eine dezente Abdunklung zum Bildrand hin und lenkt den Fokus auf die Bildmitte.

### 6. Audio-Mastering
* **YouTube-Loudness (`loudnorm`):** Normalisiert die Sprach- oder Musikspur nach EBU R128 auf **-14 LUFS** (True Peak `-1.5 dBTP`, Loudness Range `11 LU`), was exakt dem Zielwert von YouTube entspricht.
* **Resampling & Fades:** Nach dem Resampling auf `48 kHz` werden ein weiches Einblenden am Anfang (`afade=t=in`) und ein Ausblenden am Ende (`afade=t=out`) angewendet. Die Ausgabe erfolgt als `320 kbit/s` AAC-Stream.

### 7. Filtergraph-Auslagerung & Encoding
* **Umgehung des Windows-CLI-Limits:** Bei Projekten mit sehr vielen Bildern würde die FFmpeg-Kommandozeile das Windows-Limit von 32.767 Zeichen sprengen. Das Skript schreibt den gesamten Filtergraph in eine temporäre UTF-8-Datei (ohne BOM) und übergibt sie je nach FFmpeg-Version per `-/filter_complex` (FFmpeg 8/9+) oder `-filter_complex_script` (ältere Versionen). Nach dem Rendern wird die temporäre Datei automatisch gelöscht.
* **HEVC / H.265 Encoding (`libx265`):** Rendert im `Main10`-Profil mit dem Apple-/Browser-kompatiblen Tag `hvc1`, expliziten HD-Farbraum-Metadaten (`bt709`) und `+faststart` (verschiebt Metadaten an den Dateianfang für sofortiges Streaming).

### 8. Live-Fortschrittsanzeige
* Über `-progress pipe:1` liest PowerShell die Statusdaten von FFmpeg in Echtzeit aus.
* **Fortschrittsbalken & Fenstertitel:** Zeigt den aktuellen Prozentwert, die bereits gerenderte Videolänge im Vergleich zur Gesamtlänge, die aktuelle Render-Geschwindigkeit (`fps` und `speed`) sowie die dynamisch berechnete Restzeit (`ETA`) an.
