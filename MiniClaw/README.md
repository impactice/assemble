# MiniClaw

x86 어셈블리(MASM)로 만든 콘솔 AI 비서입니다. 어셈블리 프로그래밍 기말 프로젝트로 만들었습니다.

간단한 명령(스킬)은 프로그램이 직접 처리하고, 그 밖의 말은 같은 컴퓨터에서 돌아가는 로컬 AI(llama.cpp)에게 보냅니다.
AI가 답 끝에 `[[time]]` 같은 태그를 붙이면 MiniClaw가 그 스킬을 실행합니다.
Irvine32 없이 Windows API를 직접 호출했고, 인터넷 연결은 필요 없습니다.

## 스킬

- `help` : 스킬 목록
- `time` : 현재 날짜와 시각
- `calc 식` : 계산 (예: `calc (12+3)*4`)
- `memo 내용` : memory.md에 메모 저장 (`memo`만 치면 저장된 메모 보기)
- `open 프로그램` : notepad, calc, mspaint, explorer 실행 (메모장, 계산기처럼 한글로 써도 됨)
- `sys` : CPU, 메모리 정보
- `exit` : 종료

AI는 `exit`를 실행할 수 없고, `open`은 위 네 프로그램만 실행합니다.

## 실행 방법

1. Releases(v1.0)에서 두 파일을 받습니다.
   - `llama-b12774-bin-win-vulkan-x64.zip` : 압축을 풀어 `ai\llama` 폴더에 넣기 (`ai\llama\llama-server.exe`가 되게)
   - `kanana-1.5-2.1b-instruct-2505-Q4_K_M.gguf` : `ai\model` 폴더에 넣기
2. `ai\start_ai.bat` 실행 (AI 서버, 이 창을 닫으면 꺼집니다)
3. `bin\MiniClaw.exe` 실행

`run_demo.bat`을 실행하면 2, 3번을 한 번에 합니다.
그래픽카드가 없으면 `ai\start_ai_cpu.bat`을 쓰면 됩니다. (조금 느림)
AI 서버를 켜지 않고 실행하면 스킬만 쓸 수 있습니다.
처음 실행할 때는 첫 답이 10~20초 정도 걸릴 수 있습니다.

## 빌드

x86 Native Tools Command Prompt for VS에서 `build.bat`을 실행하면 `bin\MiniClaw.exe`가 만들어집니다.

직접 할 때:
```
ml /c /coff src\MiniClaw.asm
link /SUBSYSTEM:CONSOLE MiniClaw.obj kernel32.lib shell32.lib ws2_32.lib
```

Visual Studio 프로젝트로 빌드할 때는 빌드 사용자 지정에서 masm을 체크하고, 플랫폼은 x86, 링커 하위 시스템은 콘솔로 설정합니다.
LNK2026(SAFESEH) 오류가 나면 링커 > 고급 > "이미지에 안전한 예외 처리기 포함"을 아니요로 바꾸면 됩니다.

## 폴더

- `src/MiniClaw.asm` : 소스 코드
- `bin/MiniClaw.exe` : 실행 파일
- `ai/` : AI 서버 실행 파일 (llama.cpp와 모델은 Releases에서 받기)
- `build.bat` : 빌드
- `run_demo.bat` : AI 서버와 MiniClaw 같이 실행
- `docs/` : 발표 자료 (MiniClaw 발표, 깃허브 발표 PPT)

## 사용한 것

- [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT License)
- [Kanana 1.5 2.1B Instruct](https://huggingface.co/kakaocorp/kanana-1.5-2.1b-instruct-2505), Kakao (Apache License 2.0)
  - GGUF 파일은 DevQuasar/kakaocorp.kanana-1.5-2.1b-instruct-2505-GGUF 의 Q4_K_M을 사용했습니다.
