@echo off
rem Start the AI server, wait a few seconds, then start MiniClaw
cd /d "%~dp0"
start "MiniClaw AI server (llama.cpp)" cmd /k ai\start_ai.bat
echo Waiting for the AI server to load the model...
timeout /t 8 /nobreak > nul
start "MiniClaw" /D "%~dp0bin" "%~dp0bin\MiniClaw.exe"
