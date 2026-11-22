@echo off
setlocal enabledelayedexpansion

cd /d "%~dp0"

where python >nul 2>&1
if errorlevel 1 (
    echo [Error] Python 3.10+ not found in PATH. Please install Python 3.10+ first.
    pause
    exit /b 1
)

if not exist ".venv\Scripts\python.exe" (
    echo [SpeakToText] Creating virtual environment...
    python -m venv .venv
    if errorlevel 1 exit /b 1
    echo [SpeakToText] Installing dependencies...
    ".venv\Scripts\python.exe" -m pip install --upgrade pip
    ".venv\Scripts\python.exe" -m pip install -r requirements.txt
    if errorlevel 1 exit /b 1
)

echo [SpeakToText] Starting SpeakToText Desktop...
".venv\Scripts\python.exe" -m speak_to_text %*
