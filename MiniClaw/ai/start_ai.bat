@echo off
rem llama-server (GPU). ai\llama = llama.cpp zip, ai\model = gguf file (both in GitHub Release v1.0)
cd /d "%~dp0"
set MODEL=model\kanana-1.5-2.1b-instruct-2505-Q4_K_M.gguf

if not exist "llama\llama-server.exe" (
  echo ai\llama\llama-server.exe not found. Unzip the llama.cpp zip into ai\llama.
  pause
  exit /b 1
)
if not exist "%MODEL%" (
  echo %MODEL% not found. Put the gguf file into ai\model.
  pause
  exit /b 1
)

echo Starting llama-server on http://127.0.0.1:8080  (close this window to stop)
llama\llama-server.exe -m "%MODEL%" --host 127.0.0.1 --port 8080 -c 8192 -np 1 -ngl 99 --jinja
pause
