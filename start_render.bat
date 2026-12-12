@echo off
chcp 65001 >nul
cd /d "%~dp0"

if not exist "render_video_3_2.ps1" (
    echo Fehler: render_video_3_2.ps1 wurde in diesem Ordner nicht gefunden!
    echo Bitte lege diese .bat-Datei in denselben Ordner wie render_video_3_2.ps1.
    echo.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Unblock-File -Path '.\render_video_3_2.ps1' -ErrorAction SilentlyContinue; & '.\render_video_3_2.ps1'"

echo.
pause