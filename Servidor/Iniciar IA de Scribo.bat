@echo off
chcp 65001 >nul
title IA de Scribo
cd /d "%~dp0"
set PYTHONIOENCODING=utf-8
if not exist ".venv\Scripts\python.exe" (
  echo Preparando la IA por primera vez...
  py -3 -m venv .venv || goto error
  .venv\Scripts\python -m pip install -q --only-binary=:all: -r requirements.txt || goto error
)
curl -s -m 3 http://127.0.0.1:11434/api/version >nul 2>&1 || start "" "%LOCALAPPDATA%\Programs\Ollama\ollama app.exe"
.venv\Scripts\python scribo_ia.py
:error
echo.
echo La IA de Scribo se ha detenido.
pause
