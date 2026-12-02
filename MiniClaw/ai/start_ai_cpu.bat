@echo off
rem Same as start_ai.bat but CPU only (slower)
cd /d "%~dp0"
set MODEL=model\kanana-1.5-2.1b-instruct-2505-Q4_K_M.gguf
if not exist "llama\llama-server.exe" ( echo ai\llama\llama-server.exe not found. & pause & exit /b 1 )
if not exist "%MODEL%" ( echo %MODEL% not found. & pause & exit /b 1 )
echo Starting llama-server (CPU only) on http://127.0.0.1:8080
llama\llama-server.exe -m "%MODEL%" --host 127.0.0.1 --port 8080 -c 8192 -np 1 -ngl 0 --jinja
pause
