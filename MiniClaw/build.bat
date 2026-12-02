@echo off
rem Build MiniClaw (run in the x86 Native Tools Command Prompt)
cd /d "%~dp0"
if not exist build mkdir build
if not exist bin mkdir bin
ml /nologo /c /coff /safeseh /Fo build\MiniClaw.obj src\MiniClaw.asm
if errorlevel 1 goto :fail
link /nologo /SUBSYSTEM:CONSOLE /OUT:bin\MiniClaw.exe build\MiniClaw.obj kernel32.lib shell32.lib ws2_32.lib
if errorlevel 1 goto :fail
echo Build OK: bin\MiniClaw.exe
goto :eof
:fail
echo Build failed. Use the x86 Native Tools Command Prompt.
exit /b 1
