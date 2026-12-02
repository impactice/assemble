; MiniClaw.asm
; x86 MASM 기말 프로젝트 - 로컬 AI(llama-server)와 연결되는 콘솔 비서
; 스킬: help, time, calc, memo, open, sys, exit

.686                            ; cpuid 명령어를 쓰려면 586 이상이 필요
.model flat, stdcall            ; 32비트 평면 메모리, Win32 표준 호출 규약
option casemap:none             ; 이름의 대소문자 구분 (Win32 API 이름 때문)

includelib kernel32.lib         ; 콘솔, 파일, 시간, 메모리 API
includelib shell32.lib          ; ShellExecuteA (프로그램 실행)
includelib ws2_32.lib           ; 윈속 (TCP 소켓 통신)

; 상수
STD_INPUT_HANDLE      = -10
STD_OUTPUT_HANDLE     = -11
CP_UTF8               = 65001        ; UTF-8 코드 페이지 번호
GENERIC_READ          = 80000000h
GENERIC_WRITE         = 40000000h
FILE_SHARE_READ       = 1
OPEN_EXISTING         = 3
OPEN_ALWAYS           = 4
FILE_ATTRIBUTE_NORMAL = 80h
FILE_END              = 2
INVALID_HANDLE        = -1
AF_INET               = 2            ; IPv4
SOCK_STREAM           = 1            ; TCP
IPPROTO_TCP           = 6
SOL_SOCKET            = 0FFFFh
SO_RCVTIMEO           = 1006h        ; 받기 대기 시간 옵션
SW_SHOWNORMAL         = 1

AI_PORT               = 8080         ; llama-server 기본 포트
AI_TIMEOUT_MS         = 60000        ; 답을 최대 60초까지 기다림

; 글자색
CLR_NORMAL            = 07h          ; 회색
CLR_BRIGHT            = 0Fh          ; 흰색   (AI 답)
CLR_TITLE             = 0Bh          ; 하늘색 (로고)
CLR_PROMPT            = 0Eh          ; 노란색 (you>)
CLR_AI                = 0Ah          ; 연두색 (claw>)
CLR_TOOL              = 0Dh          ; 분홍색 (스킬 실행)
CLR_ERROR             = 0Ch          ; 빨간색
CLR_DIM               = 08h          ; 어두운 회색

; 버퍼 크기
INPUT_MAX             = 400          ; 한 줄 입력 최대 글자 수 (UTF-16)
INBUF_SIZE            = 1600         ; UTF-8로 바꾼 입력 (한글 1글자 = 3바이트)
WBUF_CHARS            = 4096         ; 화면 출력용 UTF-16 버퍼 (글자 수)
CMD_MAX               = 15           ; 명령어 이름 최대 길이
REQ_SIZE              = 16384        ; HTTP 요청 본문(JSON) 버퍼
REQ_LIMIT             = REQ_SIZE - 512
RECV_SIZE             = 4096
HDR_MAX               = 2048
LINE_MAX              = 8192
OUT_MAX               = 4096
TOOL_MAX              = 512          ; 도구 태그 최대 길이 (한글 약 170자)
ERR_MAX               = 512
MEM_MAX               = 4096         ; memory.md 최대 읽기 크기

; 받기 상태 번호
CS_SIZE               = 0            ; chunked: 조각 크기(16진수) 읽는 중
CS_EXT                = 1            ;          크기 뒤 확장 정보 건너뛰는 중
CS_DATA               = 2            ;          조각 데이터 읽는 중
CS_DATA_END           = 3            ;          데이터 뒤 \r\n 건너뛰는 중
CS_DONE               = 4            ;          마지막 조각(크기 0)을 받음
TS_TEXT               = 0            ; 도구 태그: 일반 글자
TS_OPEN1              = 1            ;            '[' 하나를 봄
TS_TAG                = 2            ;            [[ ... 태그 안
TS_CLOSE1             = 3            ;            태그 안에서 ']' 하나를 봄

; 구조체
SYSTEMTIME STRUCT                    ; GetLocalTime 결과 (16바이트)
  wYear         WORD ?
  wMonth        WORD ?
  wDayOfWeek    WORD ?               ; 0 = 일요일 ~ 6 = 토요일
  wDay          WORD ?
  wHour         WORD ?
  wMinute       WORD ?
  wSecond       WORD ?
  wMilliseconds WORD ?
SYSTEMTIME ENDS

MEMORYSTATUSEX STRUCT                ; GlobalMemoryStatusEx 결과 (64바이트)
  dwLength         DWORD ?
  dwMemoryLoad     DWORD ?           ; 메모리 사용률 (%)
  ullTotalPhys     QWORD ?           ; 전체 메모리 (바이트, 64비트 값)
  ullAvailPhys     QWORD ?
  ullTotalPageFile QWORD ?
  ullAvailPageFile QWORD ?
  ullTotalVirtual  QWORD ?
  ullAvailVirtual  QWORD ?
  ullAvailExtVirtual QWORD ?
MEMORYSTATUSEX ENDS

SYSTEM_INFO STRUCT                   ; GetSystemInfo 결과 (36바이트)
  wProcessorArchitecture WORD ?
  wReserved              WORD ?
  dwPageSize             DWORD ?
  lpMinAppAddress        DWORD ?
  lpMaxAppAddress        DWORD ?
  dwActiveProcessorMask  DWORD ?
  dwNumberOfProcessors   DWORD ?     ; 논리 프로세서 수
  dwProcessorType        DWORD ?
  dwAllocationGranularity DWORD ?
  wProcessorLevel        WORD ?
  wProcessorRevision     WORD ?
SYSTEM_INFO ENDS

SOCKADDR_IN STRUCT                   ; 소켓 주소 (16바이트)
  sin_family WORD ?                  ; AF_INET
  sin_port   WORD ?                  ; 포트 번호 (빅 엔디언!)
  sin_addr   DWORD ?                 ; IP 주소 (네트워크 바이트 순서)
  sin_zero   BYTE 8 DUP(?)
SOCKADDR_IN ENDS

SKILL STRUCT                         ; 스킬 표의 한 칸 (16바이트)
  pName      DWORD ?                 ; 명령어 이름 (문자열 주소)
  pFunc      DWORD ?                 ; 실행할 프로시저 주소
  pDesc      DWORD ?                 ; 도움말 설명 (문자열 주소)
  aiAllowed  DWORD ?                 ; 1 = AI가 실행해도 됨, 0 = 사람만
SKILL ENDS

APPENTRY STRUCT                      ; 실행 허용 프로그램 표의 한 칸 (8바이트)
  pName      DWORD ?                 ; 부르는 이름
  pExe       DWORD ?                 ; 실제 실행 파일
APPENTRY ENDS

; Win32 API
ExitProcess             PROTO :DWORD
GetStdHandle            PROTO :DWORD
WriteConsoleW           PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
ReadConsoleW            PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
SetConsoleTextAttribute PROTO :DWORD, :DWORD
SetConsoleTitleA        PROTO :DWORD
MultiByteToWideChar     PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
WideCharToMultiByte     PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
GetLocalTime            PROTO :DWORD
GetTickCount            PROTO
CreateFileA             PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
ReadFile                PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
WriteFile               PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
SetFilePointer          PROTO :DWORD, :DWORD, :DWORD, :DWORD
CloseHandle             PROTO :DWORD
GlobalMemoryStatusEx    PROTO :DWORD
GetSystemInfo           PROTO :DWORD
ShellExecuteA           PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
WSAStartup              PROTO :DWORD, :DWORD
WSACleanup              PROTO
socket                  PROTO :DWORD, :DWORD, :DWORD
connect                 PROTO :DWORD, :DWORD, :DWORD
send                    PROTO :DWORD, :DWORD, :DWORD, :DWORD
recv                    PROTO :DWORD, :DWORD, :DWORD, :DWORD
setsockopt              PROTO :DWORD, :DWORD, :DWORD, :DWORD, :DWORD
closesocket             PROTO :DWORD

; 스킬 프로시저 (스킬 표에서 주소를 써야 해서 미리 선언)
Skill_Help PROTO
Skill_Time PROTO
Skill_Calc PROTO
Skill_Memo PROTO
Skill_Open PROTO
Skill_Sys  PROTO
Skill_Exit PROTO

; 데이터
.data
szTitle     BYTE "MiniClaw - x86 Assembly AI Agent",0
szLogo      BYTE 13,10
            BYTE "  __  __ _       _  ____ _",13,10
            BYTE " |  \/  (_)_ __ (_)/ ___| | __ ___      __",13,10
            BYTE " | |\/| | | '_ \| | |   | |/ _` \ \ /\ / /",13,10
            BYTE " | |  | | | | | | | |___| | (_| |\ V  V /",13,10
            BYTE " |_|  |_|_|_| |_|_|\____|_|\__,_| \_/\_/",13,10,0
szSub       BYTE 13,10,"  어셈블리로 만든 초경량 AI 비서  |  x86 MASM + 로컬 LLM",13,10,13,10,0
szChecking  BYTE "  AI 서버 확인 중...",0
szAiOn      BYTE "  AI 서버 : 연결됨 (127.0.0.1:8080) - 자유롭게 말을 걸어 보세요",13,10,0
szAiOff     BYTE "  AI 서버 : 꺼짐 - 지금은 스킬만 쓸 수 있어요 (ai\start_ai.bat 실행 후 사용)",13,10,0
szHint      BYTE "  help = 할 수 있는 일 보기,  exit = 끝내기",13,10,13,10,0
szPrompt    BYTE "you> ",0
szClaw      BYTE "claw> ",0
szThinking  BYTE "claw> 생각 중...",0
szEraseLine BYTE 13,"                                        ",13,0
szPad       BYTE "      ",0
szCRLF      BYTE 13,10,0
szSpace     BYTE " ",0
szDot       BYTE ".",0
szColon     BYTE ":",0
szZero      BYTE "0",0
szMinus     BYTE "-",0
szBye       BYTE "다음에 또 만나요!",13,10,0
szNoPerm    BYTE "claw> 그 스킬은 AI가 실행할 수 없어요. (권한 없음)",13,10,0

; help
szHelpHead  BYTE "할 수 있는 일 (스킬)",13,10,0
szHelpTail  BYTE "      그 밖의 말은 로컬 AI에게 물어봐요. 예) 메모장 좀 켜 줘 / 지금 몇 시야?",13,10,0

; 스킬 이름, 설명
sHelp       BYTE "help",0
sTime       BYTE "time",0
sCalc       BYTE "calc",0
sMemo       BYTE "memo",0
sOpen       BYTE "open",0
sSys        BYTE "sys",0
sExit       BYTE "exit",0
dHelp       BYTE "스킬 목록 보기",0
dTime       BYTE "지금 날짜와 시각",0
dCalc       BYTE "계산기          예) calc (12+3)*4",0
dMemo       BYTE "기억하기/보기   예) memo 내 생일은 3월 5일",0
dOpen       BYTE "프로그램 실행   예) open notepad",0
dSys        BYTE "내 PC 정보 (CPU, 메모리)",0
dExit       BYTE "끝내기",0

; 스킬 표 (이름, 프로시저, 설명, AI 허용)
skillTable  SKILL <OFFSET sHelp, OFFSET Skill_Help, OFFSET dHelp, 1>
            SKILL <OFFSET sTime, OFFSET Skill_Time, OFFSET dTime, 1>
            SKILL <OFFSET sCalc, OFFSET Skill_Calc, OFFSET dCalc, 1>
            SKILL <OFFSET sMemo, OFFSET Skill_Memo, OFFSET dMemo, 1>
            SKILL <OFFSET sOpen, OFFSET Skill_Open, OFFSET dOpen, 1>
            SKILL <OFFSET sSys,  OFFSET Skill_Sys,  OFFSET dSys,  1>
            SKILL <OFFSET sExit, OFFSET Skill_Exit, OFFSET dExit, 0>
SKILL_COUNT = ($ - skillTable) / SIZEOF SKILL

; open으로 실행할 수 있는 프로그램
aNotepad    BYTE "notepad",0
aCalc       BYTE "calc",0
aPaint      BYTE "mspaint",0
aExplorer   BYTE "explorer",0
aNotepadK   BYTE "메모장",0
aCalcK      BYTE "계산기",0
aPaintK     BYTE "그림판",0
aExplorerK  BYTE "탐색기",0
eNotepad    BYTE "notepad.exe",0
eCalc       BYTE "calc.exe",0
ePaint      BYTE "mspaint.exe",0
eExplorer   BYTE "explorer.exe",0
appTable    APPENTRY <OFFSET aNotepad,   OFFSET eNotepad>
            APPENTRY <OFFSET aCalc,      OFFSET eCalc>
            APPENTRY <OFFSET aPaint,     OFFSET ePaint>
            APPENTRY <OFFSET aExplorer,  OFFSET eExplorer>
            APPENTRY <OFFSET aNotepadK,  OFFSET eNotepad>
            APPENTRY <OFFSET aCalcK,     OFFSET eCalc>
            APPENTRY <OFFSET aPaintK,    OFFSET ePaint>
            APPENTRY <OFFSET aExplorerK, OFFSET eExplorer>
APP_COUNT = ($ - appTable) / SIZEOF APPENTRY
szShellOpen BYTE "open",0
szOpenOk    BYTE "실행했어요: ",0
szOpenDeny  BYTE "보안을 위해 허용된 프로그램만 열 수 있어요: notepad, calc, mspaint, explorer",13,10,0
szOpenFail  BYTE "실행하지 못했어요.",13,10,0
szOpenUsage BYTE "무엇을 열까요? 예) open notepad",13,10,0

; time
szNow       BYTE "지금은 ",0
szYear      BYTE "년 ",0
szMonth     BYTE "월 ",0
szDayOpen   BYTE "일 (",0
szDayClose  BYTE ") ",0
szTimeEnd   BYTE " 이에요.",13,10,0
wdSun       BYTE "일",0
wdMon       BYTE "월",0
wdTue       BYTE "화",0
wdWed       BYTE "수",0
wdThu       BYTE "목",0
wdFri       BYTE "금",0
wdSat       BYTE "토",0
dayTable    DWORD OFFSET wdSun, OFFSET wdMon, OFFSET wdTue, OFFSET wdWed
            DWORD OFFSET wdThu, OFFSET wdFri, OFFSET wdSat

; calc
szCalcEq    BYTE " = ",0
szCalcUsage BYTE "계산할 식을 적어 주세요. 예) calc (12+3)*4",13,10,0
szCalcErr   BYTE "식을 이해하지 못했어요. 숫자와 + - * / % ( ) 만 쓸 수 있어요.",13,10,0
szDivZero   BYTE "0으로 나눌 수 없어요.",13,10,0
szOverflow  BYTE "숫자가 너무 커요. (32비트 정수 범위를 넘음)",13,10,0

; memo
szMemFile    BYTE "memory.md",0
szMemoBullet BYTE "- ",0
szMemoSaved  BYTE "기억했어요: ",0
szMemoHead   BYTE "기억하고 있는 것 (memory.md)",13,10,0
szMemoEmpty  BYTE "아직 기억하는 게 없어요. 예) memo 내 생일은 3월 5일",13,10,0
szMemoFail   BYTE "memory.md 파일을 열지 못했어요.",13,10,0

; sys
szCpu       BYTE "CPU    : ",0
szCores     BYTE "코어   : 논리 프로세서 ",0
szCoresUnit BYTE "개",13,10,0
szRam       BYTE "메모리 : ",0
szGbUse     BYTE " GB (사용 중 ",0
szPctEnd    BYTE "%)",13,10,0

; AI
szAiDown    BYTE "claw> AI 서버가 꺼져 있어요. ai\start_ai.bat 을 먼저 실행해 주세요.",13,10
            BYTE "      (스킬은 그대로 쓸 수 있어요. help 를 입력해 보세요)",13,10,0
szAiHttpErr BYTE "claw> AI 서버 오류: HTTP ",0
szAiLoading BYTE "      모델을 불러오는 중이에요. 잠시 후 다시 물어봐 주세요.",13,10,0
szAiNoResp  BYTE "claw> AI 서버가 답을 보내지 않았어요. (시간 초과 또는 연결 끊김)",13,10,0
szAiEmpty   BYTE "claw> (AI가 빈 답을 보냈어요)",13,10,0
szToolOnly  BYTE "스킬을 실행할게요.",0
szToolRun   BYTE "      [스킬 실행] ",0
szToolUnknown BYTE "      AI가 없는 스킬을 요청했어요. (help 참고)",13,10,0
szStat1     BYTE "  (",0
szStat2     BYTE "초, ",0
szStat3     BYTE "토큰)",0
szNoMemory  BYTE "(없음)",0

; AI 요청 JSON 조각
jsonHead    BYTE '{"messages":[{"role":"system","content":"',0
; 시스템 프롬프트 (줄바꿈은 \n)
sysPrompt   BYTE "너는 MiniClaw(미니클로)야. 사용자의 Windows PC 안에서 돌아가는, x86 어셈블리어로 만든 작은 AI 비서야.\n"
            BYTE "규칙:\n"
            BYTE "1. 항상 한국어 존댓말로 1~2문장만 짧게 답해.\n"
            BYTE "2. 아래 일이 필요하면 답의 끝에 도구 태그를 딱 하나 붙여. 형식은 [[명령]] 이야.\n"
            BYTE "- 현재 시각이나 날짜: [[time]]\n"
            BYTE "- 계산: [[calc 식]] (식에는 숫자와 + - * / % ( ) 만 사용)\n"
            BYTE "- 프로그램 실행: [[open notepad]] (notepad, calc, mspaint, explorer 중 하나)\n"
            BYTE "- 기억하기: [[memo 기억할 내용]]\n"
            BYTE "- 컴퓨터 사양: [[sys]]\n"
            BYTE "3. 도구가 필요 없으면 태그 없이 대답만 해. 모르는 것은 모른다고 해.\n"
            BYTE "\n예시)\n"
            BYTE "사용자: 지금 몇 시야?\nMiniClaw: 시계를 확인할게요. [[time]]\n"
            BYTE "사용자: 메모장 좀 열어 줘\nMiniClaw: 메모장을 열게요. [[open notepad]]\n"
            BYTE "사용자: 128 곱하기 46은?\nMiniClaw: 계산해 볼게요. [[calc 128*46]]\n"
            BYTE "사용자: 내 생일은 3월 5일이야. 기억해 줘\nMiniClaw: 기억해 둘게요. [[memo 사용자의 생일은 3월 5일]]\n"
            BYTE "사용자: 안녕?\nMiniClaw: 안녕하세요! 무엇을 도와드릴까요?\n"
            BYTE "\n사용자에 대해 기억하고 있는 내용(memory.md):\n",0
jsonMid     BYTE '"},{"role":"user","content":"',0
jsonTail    BYTE '"}],"stream":true,"max_tokens":300,"temperature":0.3,"stop":["<|eot_id|>"]}',0 ; stop: 대화 끝 표시가 글자로 찍히지 않게

; HTTP 헤더
httpHead    BYTE "POST /v1/chat/completions HTTP/1.1",13,10
            BYTE "Host: 127.0.0.1:8080",13,10
            BYTE "Content-Type: application/json",13,10
            BYTE "Connection: close",13,10
            BYTE "Content-Length: ",0
httpEnd     BYTE 13,10,13,10,0

; 응답에서 찾을 문자열
patData     BYTE "data:",0
patContent  BYTE '"content":',0
patChunked  BYTE "chunked",0
hexDigits   BYTE "0123456789abcdef"

; 변수, 버퍼
.data?
hOut         DWORD ?             ; 화면 출력 핸들
hIn          DWORD ?             ; 키보드 입력 핸들
charsRead    DWORD ?
charsWritten DWORD ?
bytesIO      DWORD ?
quitFlag     DWORD ?             ; 1이면 프로그램 종료
eofFlag      DWORD ?             ; 입력이 끝남
fromAI       DWORD ?             ; 1이면 AI가 요청한 스킬 실행
argPtr       DWORD ?             ; 명령어 뒤 인자 문자열 주소
questionPtr  DWORD ?             ; AI에게 보낼 질문 주소
calcEsp      DWORD ?             ; 계산 오류 시 되돌아갈 스택 위치
calcErr      DWORD ?             ; 1 = 문법, 2 = 0으로 나눔, 3 = 넘침
exprStart    DWORD ?
hSock        DWORD ?             ; AI 서버와 연결된 소켓
timeoutMs    DWORD ?
bodyLen      DWORD ?
startTick    DWORD ?             ; 질문 보낸 시각 (ms)
httpState    DWORD ?             ; 0 = 헤더 받는 중, 1 = 본문 받는 중
httpStatus   DWORD ?             ; HTTP 상태 코드 (200 = 정상)
hdrLen       DWORD ?
last4        DWORD ?             ; 마지막으로 받은 4바이트 (헤더 끝 찾기용)
chunked      DWORD ?             ; 1이면 chunked 전송
chunkState   DWORD ?
chunkSize    DWORD ?
lineLen      DWORD ?
outLen       DWORD ?
toolState    DWORD ?
toolLen      DWORD ?
toolReady    DWORD ?             ; 1이면 실행할 도구 태그가 있음
tokenCount   DWORD ?
firstOut     DWORD ?             ; 1이면 답을 이미 출력하기 시작함
errLen       DWORD ?

sysTime      SYSTEMTIME <>
memStat      MEMORYSTATUSEX <>
sysInfo      SYSTEM_INFO <>
sockAddr     SOCKADDR_IN <>
wsaData      BYTE 400 DUP(?)     ; WSADATA (윈속 정보)

inBufW       WORD INPUT_MAX+2 DUP(?)     ; 입력 (UTF-16)
inBuf        BYTE INBUF_SIZE DUP(?)      ; 입력 (UTF-8)
wBuf         WORD WBUF_CHARS DUP(?)      ; 출력 변환용 (UTF-16)
cmdWord      BYTE CMD_MAX+1 DUP(?)
appWord      BYTE 32 DUP(?)
numBuf       BYTE 12 DUP(?)
cpuBrand     BYTE 64 DUP(?)
memBuf       BYTE MEM_MAX DUP(?)
memLine      BYTE INBUF_SIZE+16 DUP(?)
reqHead      BYTE 512 DUP(?)
reqBody      BYTE REQ_SIZE DUP(?)
recvBuf      BYTE RECV_SIZE DUP(?)
hdrBuf       BYTE HDR_MAX DUP(?)
lineBuf      BYTE LINE_MAX DUP(?)
outBuf       BYTE OUT_MAX DUP(?)
toolBuf      BYTE TOOL_MAX DUP(?)
errBuf       BYTE ERR_MAX DUP(?)

.code
main PROC
    cld                                     ; 문자열 명령어가 주소를 증가시키도록
    INVOKE GetStdHandle, STD_OUTPUT_HANDLE  ; 화면 출력 핸들
    mov hOut, eax
    INVOKE GetStdHandle, STD_INPUT_HANDLE   ; 키보드 입력 핸들
    mov hIn, eax
    INVOKE SetConsoleTitleA, OFFSET szTitle
    INVOKE WSAStartup, 0202h, OFFSET wsaData ; 윈속 2.2 사용 시작

    call ShowBanner                         ; 로고 출력
    call CheckAI                            ; AI 서버가 켜져 있는지 확인

MN_loop:                                    ; 입력 -> 처리 반복
    mov eax, CLR_PROMPT
    call SetColor
    mov edx, OFFSET szPrompt                ; "you> "
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor

    call ReadLine                           ; 한 줄 입력 -> inBuf (UTF-8)
    cmp eofFlag, 0
    jne MN_quit
    mov esi, OFFSET inBuf
    call SkipSpaces
    cmp BYTE PTR [esi], 0                   ; 빈 줄이면 다시 입력
    je MN_loop

    mov fromAI, 0                           ; 사람이 직접 입력한 명령
    call RunCommand                         ; 스킬이면 실행하고 EAX = 1
    test eax, eax
    jnz MN_next
    mov esi, OFFSET inBuf                   ; 스킬이 아니면 AI에게 질문
    call AskAI
MN_next:
    call NewLine
    cmp quitFlag, 0
    je MN_loop
MN_quit:
    INVOKE WSACleanup
    INVOKE ExitProcess, 0
main ENDP

; 출력 / 입력

; PrintStr : EDX 문자열 출력
PrintStr PROC USES eax ecx
    call StrLen                     ; EAX = 길이
    mov ecx, eax
    call PrintStrN
    ret
PrintStr ENDP

; PrintStrN : EDX부터 ECX 바이트 출력 (UTF-8 -> UTF-16)
PrintStrN PROC USES eax ebx ecx edx esi
    test ecx, ecx
    jz PN_done
    mov esi, edx                    ; 원본 주소
    mov ebx, ecx                    ; 원본 길이
    cmp ebx, WBUF_CHARS
    jbe PN_conv
    mov ebx, WBUF_CHARS             ; 너무 길면 버퍼 크기만큼만
PN_conv:
    INVOKE MultiByteToWideChar, CP_UTF8, 0, esi, ebx, OFFSET wBuf, WBUF_CHARS
    INVOKE WriteConsoleW, hOut, OFFSET wBuf, eax, OFFSET charsWritten, 0
    test eax, eax
    jnz PN_done
    ; 콘솔이 아닐 때(파일로 리다이렉트 등)는 UTF-8 그대로 기록
    INVOKE WriteFile, hOut, esi, ebx, OFFSET charsWritten, 0
PN_done:
    ret
PrintStrN ENDP

; StrLen : EDX 문자열 길이 -> EAX
StrLen PROC USES ecx edi
    mov edi, edx
    xor eax, eax                    ; AL = 0 (찾을 값)
    mov ecx, -1                     ; 최대 반복 횟수 (사실상 무한)
    repne scasb
    not ecx                         ; ECX = 길이 + 1
    dec ecx
    mov eax, ecx
    ret
StrLen ENDP

; NewLine : 줄바꿈 출력
NewLine PROC USES edx
    mov edx, OFFSET szCRLF
    call PrintStr
    ret
NewLine ENDP

; SetColor : EAX = 글자색 (CLR_xxx)
SetColor PROC USES eax ecx edx
    INVOKE SetConsoleTextAttribute, hOut, eax
    ret
SetColor ENDP

; NumToStr : EAX -> 10진 문자열 (EDX)
NumToStr PROC USES eax ebx edi
    mov edi, OFFSET numBuf + 11     ; 버퍼의 맨 끝
    mov BYTE PTR [edi], 0
    mov ebx, 10
NS_loop:
    xor edx, edx                    ; div는 EDX:EAX(64비트)를 나눈다
    div ebx                         ; EAX = 몫, EDX = 나머지
    add dl, '0'                     ; 숫자 -> 문자 ('0' = 30h)
    dec edi
    mov [edi], dl
    test eax, eax
    jnz NS_loop
    mov edx, edi
    ret
NumToStr ENDP

; PrintDec : EAX(부호 없는 정수)를 10진수로 출력
PrintDec PROC USES edx
    call NumToStr
    call PrintStr
    ret
PrintDec ENDP

; PrintInt : EAX(부호 있는 정수)를 출력
PrintInt PROC USES eax edx
    test eax, eax
    jns PI_pos                      ; 부호 비트(SF)가 0이면 양수
    mov edx, OFFSET szMinus
    call PrintStr
    neg eax                         ; 2의 보수 -> 절댓값
PI_pos:
    call PrintDec
    ret
PrintInt ENDP

; Print2 : EAX(0~99)를 두 자리로 출력 (예: 7 -> 07)
Print2 PROC USES edx
    cmp eax, 10
    jae P2_print
    mov edx, OFFSET szZero
    call PrintStr
P2_print:
    call PrintDec
    ret
Print2 ENDP

; ReadLine : 한 줄 입력 -> inBuf (UTF-8)
ReadLine PROC USES eax ecx edx
    INVOKE ReadConsoleW, hIn, OFFSET inBufW, INPUT_MAX, OFFSET charsRead, 0
    test eax, eax
    jz RL_eof
    mov ecx, charsRead
    test ecx, ecx
    jz RL_eof
RL_trim:                                    ; 끝의 \r \n 공백 탭 지우기
    test ecx, ecx
    jz RL_conv
    movzx eax, WORD PTR [inBufW + ecx*2 - 2]
    cmp eax, 13
    je RL_cut
    cmp eax, 10
    je RL_cut
    cmp eax, ' '
    je RL_cut
    cmp eax, 9
    jne RL_conv
RL_cut:
    dec ecx
    jmp RL_trim
RL_conv:
    xor eax, eax
    test ecx, ecx
    jz RL_store
    INVOKE WideCharToMultiByte, CP_UTF8, 0, OFFSET inBufW, ecx, OFFSET inBuf, INBUF_SIZE-1, 0, 0
RL_store:
    mov BYTE PTR [inBuf + eax], 0           ; 변환된 길이 뒤에 0
    ret
RL_eof:
    mov eofFlag, 1
    mov BYTE PTR inBuf, 0
    ret
ReadLine ENDP

; 문자열 함수

; SkipSpaces : ESI가 가리키는 공백/탭을 건너뜀 (출력: ESI)
SkipSpaces PROC
SS_loop:
    cmp BYTE PTR [esi], ' '
    je SS_next
    cmp BYTE PTR [esi], 9
    jne SS_done
SS_next:
    inc esi
    jmp SS_loop
SS_done:
    ret
SkipSpaces ENDP

; CopyWordLower : 첫 단어를 소문자로 EDI에 복사
CopyWordLower PROC USES eax ecx edi
CW_loop:
    mov al, [esi]
    cmp al, ' '
    je CW_end
    cmp al, 9
    je CW_end
    cmp al, ':'
    je CW_end
    test al, al
    jz CW_end
    cmp al, 'A'
    jb CW_store
    cmp al, 'Z'
    ja CW_store
    or al, 20h                      ; 대문자 -> 소문자 : 5번 비트(20h)만 켜면 됨
CW_store:
    test ecx, ecx
    jz CW_skip                      ; 최대 길이를 넘은 글자는 버림
    mov [edi], al
    inc edi
    dec ecx
CW_skip:
    inc esi
    jmp CW_loop
CW_end:
    mov BYTE PTR [edi], 0
    ret
CopyWordLower ENDP

; StrEqual : ESI, EDI 비교 (같으면 ZF=1)
StrEqual PROC USES eax ecx esi edi
    push edi
    mov edi, esi
    xor eax, eax
    mov ecx, -1
    repne scasb                     ; ESI 문자열의 0 찾기
    not ecx                         ; ECX = 길이 + 1 (끝의 0까지 비교)
    pop edi
    repe cmpsb                      ; 다른 바이트가 나오면 멈춤
    ret                             ; (pop과 ret은 플래그를 바꾸지 않음)
StrEqual ENDP

; StartsWith : ESI가 EDI로 시작하면 EAX = 그 다음 주소, 아니면 0
StartsWith PROC USES ebx esi edi
SW_loop:
    mov bl, [edi]
    test bl, bl
    jz SW_yes
    cmp bl, [esi]
    jne SW_no
    inc esi
    inc edi
    jmp SW_loop
SW_yes:
    mov eax, esi
    ret
SW_no:
    xor eax, eax
    ret
StartsWith ENDP

; FindStr : ESI에서 EDI 찾기 (EAX = 찾은 곳 다음 주소, 없으면 0)
FindStr PROC USES ebx ecx edx esi
FS_outer:
    cmp BYTE PTR [esi], 0
    je FS_none
    mov ebx, esi                    ; 이 위치부터 비교
    mov edx, edi                    ; 패턴 처음
FS_inner:
    mov cl, [edx]
    test cl, cl
    jz FS_found                     ; 패턴 끝까지 같았다
    cmp cl, [ebx]
    jne FS_next
    inc ebx
    inc edx
    jmp FS_inner
FS_next:
    inc esi                         ; 한 칸 옮겨서 다시
    jmp FS_outer
FS_found:
    mov eax, ebx
    ret
FS_none:
    xor eax, eax
    ret
FindStr ENDP

; AppendStr : ESI를 EDI 뒤에 붙이기
AppendStr PROC USES eax esi
AS_loop:
    lodsb
    test al, al
    jz AS_end
    stosb
    jmp AS_loop
AS_end:
    mov BYTE PTR [edi], 0
    ret
AppendStr ENDP

; AppendJsonEscaped : JSON 이스케이프해서 붙이기
AppendJsonEscaped PROC USES eax ebx esi
AJ_loop:
    cmp edi, OFFSET reqBody + REQ_LIMIT     ; 버퍼 넘침 방지
    jae AJ_end
    lodsb
    test al, al
    jz AJ_end
    cmp al, '"'
    je AJ_backslash
    cmp al, '\'
    je AJ_backslash
    cmp al, 10
    je AJ_nl
    cmp al, 13
    je AJ_cr
    cmp al, 9
    je AJ_tab
    cmp al, 20h
    jb AJ_ctrl
    stosb                                   ; 보통 글자는 그대로
    jmp AJ_loop
AJ_nl:
    mov al, 'n'
    jmp AJ_backslash
AJ_cr:
    mov al, 'r'
    jmp AJ_backslash
AJ_tab:
    mov al, 't'
AJ_backslash:                               ; \ 를 먼저 쓰고 AL을 쓴다
    mov BYTE PTR [edi], '\'
    inc edi
    stosb
    jmp AJ_loop
AJ_ctrl:                                    ; \u00XX (XX = 16진수 두 자리)
    movzx ebx, al
    mov BYTE PTR [edi], '\'
    mov BYTE PTR [edi+1], 'u'
    mov BYTE PTR [edi+2], '0'
    mov BYTE PTR [edi+3], '0'
    mov eax, ebx
    shr eax, 4                              ; 윗자리 4비트
    mov al, [hexDigits + eax]
    mov [edi+4], al
    and ebx, 0Fh                            ; 아랫자리 4비트
    mov al, [hexDigits + ebx]
    mov [edi+5], al
    add edi, 6
    jmp AJ_loop
AJ_end:
    mov BYTE PTR [edi], 0
    ret
AppendJsonEscaped ENDP

; 명령 처리

; FindEntry : 표에서 이름 찾기 (EBX=표, ECX=개수, EDX=크기, EDI=이름 -> EAX)
FindEntry PROC USES ebx ecx esi
FE_loop:
    mov esi, [ebx]                  ; 항목의 첫 필드 = 이름 주소
    call StrEqual
    je FE_found
    add ebx, edx                    ; 다음 항목 (항목 크기만큼 이동)
    loop FE_loop
    xor eax, eax
    ret
FE_found:
    mov eax, ebx
    ret
FindEntry ENDP

; RunCommand : 첫 단어가 스킬이면 실행 (EAX=1), 아니면 0
RunCommand PROC USES ebx ecx edx esi edi
    call SkipSpaces
    mov edi, OFFSET cmdWord
    mov ecx, CMD_MAX
    call CopyWordLower              ; 첫 단어 -> cmdWord (소문자)
    cmp BYTE PTR [esi], ':'         ; "open: notepad" 같은 형태도 허용
    jne RC_args
    inc esi
RC_args:
    call SkipSpaces
    mov argPtr, esi                 ; 나머지 = 인자

    mov ebx, OFFSET skillTable      ; 스킬 표에서 찾기
    mov ecx, SKILL_COUNT
    mov edx, SIZEOF SKILL
    mov edi, OFFSET cmdWord
    call FindEntry
    test eax, eax
    jz RC_none
    mov ebx, eax                    ; EBX = 찾은 SKILL 항목 주소

    cmp fromAI, 0                   ; AI가 부른 거라면 권한 확인
    je RC_run
    cmp (SKILL PTR [ebx]).aiAllowed, 0
    je RC_denied
RC_run:
    mov eax, CLR_AI
    call SetColor
    mov edx, OFFSET szClaw          ; "claw> "
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    mov esi, argPtr                 ; 스킬에게 인자 전달 (ESI)
    call (SKILL PTR [ebx]).pFunc    ; 표에 저장된 주소로 간접 호출
    mov eax, 1
    ret
RC_denied:
    mov edx, OFFSET szNoPerm
    call PrintStr
    mov eax, 1
    ret
RC_none:
    xor eax, eax
    ret
RunCommand ENDP

; 스킬 (ESI = 인자)

; help
Skill_Help PROC USES eax ebx ecx edx
    mov edx, OFFSET szHelpHead
    call PrintStr
    mov ebx, OFFSET skillTable
    mov ecx, SKILL_COUNT
SH_loop:
    mov edx, OFFSET szPad
    call PrintStr
    mov eax, CLR_PROMPT
    call SetColor
    mov edx, (SKILL PTR [ebx]).pName
    call PrintStr
    call StrLen                     ; EAX = 이름 길이
    push ecx
    mov ecx, 7
    sub ecx, eax                    ; 줄을 맞출 공백 수
    jle SH_noPad
SH_pad:
    mov edx, OFFSET szSpace
    call PrintStr
    loop SH_pad
SH_noPad:
    pop ecx
    mov eax, CLR_NORMAL
    call SetColor
    mov edx, (SKILL PTR [ebx]).pDesc
    call PrintStr
    call NewLine
    add ebx, SIZEOF SKILL           ; 다음 항목
    dec ecx
    jnz SH_loop
    mov edx, OFFSET szHelpTail
    call PrintStr
    ret
Skill_Help ENDP

; time
Skill_Time PROC USES eax ebx edx
    INVOKE GetLocalTime, OFFSET sysTime
    mov edx, OFFSET szNow
    call PrintStr
    movzx eax, sysTime.wYear
    call PrintDec
    mov edx, OFFSET szYear
    call PrintStr
    movzx eax, sysTime.wMonth
    call PrintDec
    mov edx, OFFSET szMonth
    call PrintStr
    movzx eax, sysTime.wDay
    call PrintDec
    mov edx, OFFSET szDayOpen
    call PrintStr
    movzx ebx, sysTime.wDayOfWeek   ; 0 = 일요일 ~ 6 = 토요일
    mov edx, [dayTable + ebx*4]     ; 주소 표 + 배율 인덱스 (DWORD = 4바이트)
    call PrintStr
    mov edx, OFFSET szDayClose
    call PrintStr
    movzx eax, sysTime.wHour
    call Print2
    mov edx, OFFSET szColon
    call PrintStr
    movzx eax, sysTime.wMinute
    call Print2
    mov edx, OFFSET szColon
    call PrintStr
    movzx eax, sysTime.wSecond
    call Print2
    mov edx, OFFSET szTimeEnd
    call PrintStr
    ret
Skill_Time ENDP

; calc : 재귀 하향 파서
;     식   = 항 { (+ | -) 항 }
;     항   = 인수 { (* | / | %) 인수 }
;     인수 = 숫자 | ( 식 ) | - 인수
Skill_Calc PROC USES eax ebx ecx edx esi edi
    cmp BYTE PTR [esi], 0
    je SC_usage
    mov exprStart, esi
    mov calcErr, 0
    mov calcEsp, esp                ; 오류 시 돌아올 스택 위치 저장
    call ParseExpr                  ; EAX = 계산 결과
    call SkipSpaces
    cmp BYTE PTR [esi], 0           ; 식을 끝까지 다 읽었나?
    jne SC_syntax
    mov ebx, eax
    mov edx, exprStart              ; "식 = 결과" 출력
    call PrintStr
    mov edx, OFFSET szCalcEq
    call PrintStr
    mov eax, ebx
    call PrintInt
    call NewLine
    ret
SC_syntax:
    mov calcErr, 1
CalcRecover::                       ; CalcError가 ESP를 되돌린 뒤 여기로 온다
    mov eax, CLR_ERROR
    call SetColor
    mov edx, OFFSET szCalcErr
    cmp calcErr, 2
    jne SC_notZero
    mov edx, OFFSET szDivZero
SC_notZero:
    cmp calcErr, 3
    jne SC_print
    mov edx, OFFSET szOverflow
SC_print:
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    ret
SC_usage:
    mov edx, OFFSET szCalcUsage
    call PrintStr
    ret
Skill_Calc ENDP

; CalcError : 오류 나면 ESP 되돌리고 CalcRecover로
CalcError PROC
    mov calcErr, eax
    mov esp, calcEsp                ; 스택 포인터를 저장해 둔 값으로 되돌림
    jmp CalcRecover
CalcError ENDP

; ParseExpr : 식 (+, -)
ParseExpr PROC USES ebx ecx
    call ParseTerm
PE_loop:
    call SkipSpaces
    mov bl, [esi]
    cmp bl, '+'
    je PE_op
    cmp bl, '-'
    je PE_op
    ret                             ; 더 이상 + - 가 없으면 끝
PE_op:
    inc esi
    push eax                        ; 왼쪽 값 보관
    push ebx                        ; 연산자 보관
    call ParseTerm                  ; EAX = 오른쪽 값
    pop ebx
    mov ecx, eax                    ; ECX = 오른쪽
    pop eax                         ; EAX = 왼쪽
    cmp bl, '+'
    je PE_add
    sub eax, ecx
    jo PE_over                      ; 부호 있는 넘침 (OF = 1)
    jmp PE_loop
PE_add:
    add eax, ecx
    jo PE_over
    jmp PE_loop
PE_over:
    mov eax, 3
    jmp CalcError
ParseExpr ENDP

; ParseTerm : 항 (*, /, %)
ParseTerm PROC USES ebx ecx edx
    call ParseFactor
PT_loop:
    call SkipSpaces
    mov bl, [esi]
    cmp bl, '*'
    je PT_op
    cmp bl, '/'
    je PT_op
    cmp bl, '%'
    je PT_op
    ret
PT_op:
    inc esi
    push eax
    push ebx
    call ParseFactor
    pop ebx
    mov ecx, eax                    ; ECX = 오른쪽
    pop eax                         ; EAX = 왼쪽
    cmp bl, '*'
    jne PT_div
    imul eax, ecx                   ; 부호 있는 곱셈
    jo PT_over                      ; 결과가 32비트를 넘으면 OF = 1
    jmp PT_loop
PT_div:
    test ecx, ecx
    jz PT_zero                      ; 0으로 나누기 방지
    cmp ecx, -1                     ; -2147483648 / -1 도 넘침
    jne PT_doDiv
    cmp eax, 80000000h
    je PT_over
PT_doDiv:
    cdq                             ; EAX의 부호를 EDX로 확장 -> EDX:EAX
    idiv ecx                        ; EAX = 몫, EDX = 나머지
    cmp bl, '%'
    jne PT_loop
    mov eax, edx                    ; % 이면 나머지를 결과로
    jmp PT_loop
PT_zero:
    mov eax, 2
    jmp CalcError
PT_over:
    mov eax, 3
    jmp CalcError
ParseTerm ENDP

; ParseFactor : 숫자, 괄호, 부호
ParseFactor PROC USES ebx
    call SkipSpaces
    mov bl, [esi]
    cmp bl, '('
    je PF_paren
    cmp bl, '-'
    je PF_neg
    cmp bl, '+'
    je PF_plus
    cmp bl, '0'
    jb PF_syntax
    cmp bl, '9'
    ja PF_syntax
    xor eax, eax                    ; 숫자 읽기 : 값 = 값 * 10 + 숫자
PF_digit:
    movzx ebx, BYTE PTR [esi]
    sub ebx, '0'
    cmp ebx, 9                      ; 부호 없는 비교 : '0'~'9'가 아니면 끝
    ja PF_done
    imul eax, eax, 10
    jo PF_over
    add eax, ebx
    jo PF_over
    inc esi
    jmp PF_digit
PF_done:
    ret
PF_paren:
    inc esi
    call ParseExpr                  ; 재귀 : 괄호 안의 식
    call SkipSpaces
    cmp BYTE PTR [esi], ')'
    jne PF_syntax
    inc esi
    ret
PF_neg:
    inc esi
    call ParseFactor                ; 재귀 : -(-3) 같은 것도 가능
    neg eax
    jo PF_over
    ret
PF_plus:
    inc esi
    call ParseFactor
    ret
PF_syntax:
    mov eax, 1
    jmp CalcError
PF_over:
    mov eax, 3
    jmp CalcError
ParseFactor ENDP

; memo 내용 : memory.md에 추가
; memo : 저장된 내용 보기
Skill_Memo PROC USES eax ebx ecx edx esi edi
    cmp BYTE PTR [esi], 0
    je SM_show
    mov ebx, esi                    ; EBX = 기억할 내용
    INVOKE CreateFileA, OFFSET szMemFile, GENERIC_WRITE, FILE_SHARE_READ, 0, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, 0
    cmp eax, INVALID_HANDLE
    je SM_fail
    mov esi, eax                    ; ESI = 파일 핸들
    INVOKE SetFilePointer, esi, 0, 0, FILE_END  ; 파일 끝으로 (이어 쓰기)
    mov edi, OFFSET memLine         ; 한 줄 만들기 : "- " + 내용 + CRLF
    push esi
    mov esi, OFFSET szMemoBullet
    call AppendStr
    mov esi, ebx
    call AppendStr
    mov esi, OFFSET szCRLF
    call AppendStr
    pop esi
    mov ecx, edi
    sub ecx, OFFSET memLine         ; 줄 길이
    INVOKE WriteFile, esi, OFFSET memLine, ecx, OFFSET bytesIO, 0
    INVOKE CloseHandle, esi
    mov edx, OFFSET szMemoSaved
    call PrintStr
    mov edx, ebx
    call PrintStr
    call NewLine
    ret
SM_show:
    call LoadMemory                 ; EAX = 읽은 바이트 수
    test eax, eax
    jz SM_empty
    mov edx, OFFSET szMemoHead
    call PrintStr
    mov esi, OFFSET memBuf
SM_line:                            ; 한 줄씩 들여 써서 출력
    cmp BYTE PTR [esi], 0
    je SM_done
    mov edx, esi                    ; EDX = 줄 시작
SM_eol:
    mov al, [esi]
    test al, al
    jz SM_print
    inc esi
    cmp al, 10
    jne SM_eol
SM_print:
    mov ecx, esi
    sub ecx, edx                    ; ECX = 줄 길이
    push edx
    mov edx, OFFSET szPad
    call PrintStr
    pop edx
    call PrintStrN
    jmp SM_line
SM_done:
    ret
SM_empty:
    mov edx, OFFSET szMemoEmpty
    call PrintStr
    ret
SM_fail:
    mov edx, OFFSET szMemoFail
    call PrintStr
    ret
Skill_Memo ENDP

; LoadMemory : memory.md -> memBuf
LoadMemory PROC USES ebx ecx edx
    mov bytesIO, 0
    INVOKE CreateFileA, OFFSET szMemFile, GENERIC_READ, FILE_SHARE_READ, 0, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, 0
    cmp eax, INVALID_HANDLE
    je LM_none
    mov ebx, eax
    INVOKE ReadFile, ebx, OFFSET memBuf, MEM_MAX-1, OFFSET bytesIO, 0
    INVOKE CloseHandle, ebx
    mov eax, bytesIO
    cmp eax, MEM_MAX-1
    jb LM_term
LM_back:                            ; 버퍼가 꽉 찼으면 마지막 줄바꿈까지만 사용
    test eax, eax                   ; (UTF-8 글자가 중간에 잘리지 않도록)
    jz LM_term
    cmp BYTE PTR [memBuf + eax - 1], 10
    je LM_term
    dec eax
    jmp LM_back
LM_term:
    mov BYTE PTR [memBuf + eax], 0
    ret
LM_none:
    mov BYTE PTR memBuf, 0
    xor eax, eax
    ret
LoadMemory ENDP

; open : 허용된 프로그램만 실행
Skill_Open PROC USES eax ebx ecx edx esi edi
    cmp BYTE PTR [esi], 0
    je SO_usage
    mov edi, OFFSET appWord
    mov ecx, 31
    call CopyWordLower              ; 프로그램 이름 -> appWord (소문자)
    mov ebx, OFFSET appTable
    mov ecx, APP_COUNT
    mov edx, SIZEOF APPENTRY
    mov edi, OFFSET appWord
    call FindEntry                  ; 스킬 표 검색과 같은 함수를 재사용
    test eax, eax
    jz SO_deny
    mov ebx, (APPENTRY PTR [eax]).pExe
    INVOKE ShellExecuteA, 0, OFFSET szShellOpen, ebx, 0, 0, SW_SHOWNORMAL
    cmp eax, 32                     ; 32보다 크면 성공
    jbe SO_fail
    mov edx, OFFSET szOpenOk
    call PrintStr
    mov edx, ebx
    call PrintStr
    call NewLine
    ret
SO_deny:
    mov edx, OFFSET szOpenDeny
    call PrintStr
    ret
SO_fail:
    mov edx, OFFSET szOpenFail
    call PrintStr
    ret
SO_usage:
    mov edx, OFFSET szOpenUsage
    call PrintStr
    ret
Skill_Open ENDP

; sys : CPU, 메모리 정보
Skill_Sys PROC USES eax ebx ecx edx esi edi
    ; CPU 이름 (cpuid 80000002h~80000004h)
    mov eax, 80000000h
    cpuid                           ; EAX = 지원하는 최대 확장 기능 번호
    cmp eax, 80000004h
    jb SY_vendor
    mov edi, OFFSET cpuBrand        ; 80000002h~80000004h : 이름 48바이트
    mov esi, 80000002h
SY_brand:
    mov eax, esi
    cpuid                           ; 16바이트씩 EAX, EBX, ECX, EDX에
    mov [edi], eax
    mov [edi+4], ebx
    mov [edi+8], ecx
    mov [edi+12], edx
    add edi, 16
    inc esi
    cmp esi, 80000004h
    jbe SY_brand
    mov BYTE PTR [edi], 0
    jmp SY_printCpu
SY_vendor:                          ; 이름이 없으면 제조사 (EBX, EDX, ECX 순서)
    xor eax, eax
    cpuid
    mov DWORD PTR cpuBrand, ebx
    mov DWORD PTR cpuBrand+4, edx
    mov DWORD PTR cpuBrand+8, ecx
    mov BYTE PTR cpuBrand+12, 0
SY_printCpu:
    mov edx, OFFSET szCpu
    call PrintStr
    mov esi, OFFSET cpuBrand
    call SkipSpaces                 ; 앞쪽 공백 건너뛰기
    mov edx, esi
    call PrintStr
    call NewLine

    ; 논리 프로세서 수
    INVOKE GetSystemInfo, OFFSET sysInfo
    mov edx, OFFSET szPad
    call PrintStr
    mov edx, OFFSET szCores
    call PrintStr
    mov eax, sysInfo.dwNumberOfProcessors
    call PrintDec
    mov edx, OFFSET szCoresUnit
    call PrintStr

    ; 메모리 (GB)
    mov memStat.dwLength, SIZEOF MEMORYSTATUSEX
    INVOKE GlobalMemoryStatusEx, OFFSET memStat
    mov eax, DWORD PTR memStat.ullTotalPhys     ; 아래 32비트
    mov edx, DWORD PTR memStat.ullTotalPhys+4   ; 위 32비트
    shrd eax, edx, 20               ; EDX:EAX >> 20  ->  MB 단위 (2^20 = 1MB)
    imul eax, eax, 10               ; GB * 10 = MB * 10 / 1024
    shr eax, 10
    xor edx, edx
    mov ecx, 10
    div ecx                         ; EAX = 정수 부분, EDX = 소수 첫째 자리
    mov ebx, eax
    mov esi, edx
    mov edx, OFFSET szPad
    call PrintStr
    mov edx, OFFSET szRam
    call PrintStr
    mov eax, ebx
    call PrintDec
    mov edx, OFFSET szDot
    call PrintStr
    mov eax, esi
    call PrintDec
    mov edx, OFFSET szGbUse
    call PrintStr
    mov eax, memStat.dwMemoryLoad
    call PrintDec
    mov edx, OFFSET szPctEnd
    call PrintStr
    ret
Skill_Sys ENDP

; exit
Skill_Exit PROC USES edx
    mov quitFlag, 1
    mov edx, OFFSET szBye
    call PrintStr
    ret
Skill_Exit ENDP

; 시작 화면
ShowBanner PROC USES eax edx
    mov eax, CLR_TITLE
    call SetColor
    mov edx, OFFSET szLogo
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    mov edx, OFFSET szSub
    call PrintStr
    ret
ShowBanner ENDP

; CheckAI : 시작할 때 AI 서버 연결 확인
CheckAI PROC USES eax ecx edx
    mov eax, CLR_DIM
    call SetColor
    mov edx, OFFSET szChecking
    call PrintStr
    call AI_Connect
    mov edx, OFFSET szEraseLine
    call PrintStr
    cmp eax, -1
    je CA_off
    INVOKE closesocket, eax
    mov eax, CLR_AI
    call SetColor
    mov edx, OFFSET szAiOn
    jmp CA_print
CA_off:
    mov edx, OFFSET szAiOff
CA_print:
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    mov edx, OFFSET szHint
    call PrintStr
    ret
CheckAI ENDP

; AI 연동 (Winsock + HTTP)

; AI_Connect : 127.0.0.1:8080 에 TCP 연결
AI_Connect PROC USES ebx ecx edx
    INVOKE socket, AF_INET, SOCK_STREAM, IPPROTO_TCP
    cmp eax, -1
    je AC_fail
    mov ebx, eax                            ; EBX = 소켓
    mov sockAddr.sin_family, AF_INET
    mov ax, AI_PORT                         ; 8080 = 1F90h
    xchg al, ah                             ; 바이트 순서 뒤집기 -> 901Fh
    mov sockAddr.sin_port, ax               ;   메모리에는 1F 90 (빅 엔디언)
    mov sockAddr.sin_addr, 0100007Fh        ; 127.0.0.1 -> 메모리에 7F 00 00 01
    INVOKE connect, ebx, OFFSET sockAddr, SIZEOF SOCKADDR_IN
    test eax, eax
    jnz AC_close                            ; 0이 아니면 연결 실패
    mov timeoutMs, AI_TIMEOUT_MS            ; 답을 기다릴 최대 시간
    INVOKE setsockopt, ebx, SOL_SOCKET, SO_RCVTIMEO, OFFSET timeoutMs, 4
    mov eax, ebx
    ret
AC_close:
    INVOKE closesocket, ebx
AC_fail:
    mov eax, -1
    ret
AI_Connect ENDP

; AskAI : AI에게 질문하고 답 출력
AskAI PROC USES eax ebx ecx edx esi edi
    mov questionPtr, esi
    mov eax, CLR_DIM
    call SetColor
    mov edx, OFFSET szThinking              ; "claw> 생각 중..."
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    INVOKE GetTickCount
    mov startTick, eax

    call AI_Connect                         ; 1) 서버 연결
    cmp eax, -1
    jne AK_connected
    mov edx, OFFSET szEraseLine
    call PrintStr
    mov eax, CLR_ERROR
    call SetColor
    mov edx, OFFSET szAiDown
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    ret
AK_connected:
    mov hSock, eax
    call BuildBody                          ; 2) JSON 본문 -> reqBody
    mov bodyLen, eax
    mov edi, OFFSET reqHead                 ; 3) HTTP 머리말 -> reqHead
    mov esi, OFFSET httpHead
    call AppendStr
    mov eax, bodyLen
    call NumToStr                           ;    Content-Length 숫자
    mov esi, edx
    call AppendStr
    mov esi, OFFSET httpEnd
    call AppendStr
    mov ecx, edi
    sub ecx, OFFSET reqHead
    mov edx, OFFSET reqHead                 ; 4) 보내기
    call SendAll
    mov edx, OFFSET reqBody
    mov ecx, bodyLen
    call SendAll
    call ReceiveStream                      ; 5) 받으면서 바로 출력
    INVOKE closesocket, hSock
    call FinishAnswer                       ; 6) 마무리 (통계, 도구 실행)
    ret
AskAI ENDP

; BuildBody : 요청 JSON 만들기 (EAX = 길이)
BuildBody PROC USES ebx ecx edx esi edi
    mov edi, OFFSET reqBody
    mov esi, OFFSET jsonHead
    call AppendStr
    mov esi, OFFSET sysPrompt               ; 이미 JSON 형식으로 적어 둔 규칙
    call AppendStr
    call LoadMemory                         ; 기억(memory.md)도 같이 보냄
    mov esi, OFFSET memBuf
    test eax, eax
    jnz BD_mem
    mov esi, OFFSET szNoMemory
BD_mem:
    call AppendJsonEscaped
    mov esi, OFFSET jsonMid
    call AppendStr
    mov esi, questionPtr                    ; 사용자 질문
    call AppendJsonEscaped
    mov esi, OFFSET jsonTail
    call AppendStr
    mov eax, edi
    sub eax, OFFSET reqBody                 ; 길이 = 끝 주소 - 시작 주소
    ret
BuildBody ENDP

; SendAll : 다 보낼 때까지 send 반복
SendAll PROC USES eax ebx ecx edx esi
    mov esi, edx
    mov ebx, ecx
SA_loop:
    test ebx, ebx
    jz SA_done
    INVOKE send, hSock, esi, ebx, 0         ; EAX = 실제로 보낸 바이트 수
    cmp eax, 0
    jle SA_done                             ; 오류면 중단 (받기에서 처리)
    add esi, eax
    sub ebx, eax
    jmp SA_loop
SA_done:
    ret
SendAll ENDP

; ReceiveStream : 받은 바이트를 하나씩 처리
ReceiveStream PROC USES eax ecx esi
    xor eax, eax
    mov httpState, eax
    mov httpStatus, eax
    mov hdrLen, eax
    mov last4, eax
    mov chunked, eax
    mov chunkState, CS_SIZE
    mov chunkSize, eax
    mov lineLen, eax
    mov outLen, eax
    mov toolState, TS_TEXT
    mov toolLen, eax
    mov toolReady, eax
    mov tokenCount, eax
    mov firstOut, eax
    mov errLen, eax
RS_recv:
    INVOKE recv, hSock, OFFSET recvBuf, RECV_SIZE, 0
    cmp eax, 0
    jle RS_end                      ; 0 = 서버가 연결을 닫음, -1 = 오류/시간 초과
    mov ecx, eax
    mov esi, OFFSET recvBuf
RS_byte:
    mov al, [esi]
    call HttpByte                   ; 바이트 하나씩 처리
    inc esi
    loop RS_byte
    jmp RS_recv
RS_end:
    cmp lineLen, 0                  ; 줄바꿈 없이 끝난 마지막 줄 처리
    je RS_ret
    call ProcessLine
RS_ret:
    ret
ReceiveStream ENDP

; HttpByte : 헤더와 본문 나누기
HttpByte PROC USES eax ebx
    cmp httpState, 1
    je HB_body
    mov ebx, hdrLen                 ; --- 헤더 부분 ---
    cmp ebx, HDR_MAX-1
    jae HB_window
    cmp al, 'A'                     ; 소문자로 저장 (대소문자 구분 없이 검색)
    jb HB_store
    cmp al, 'Z'
    ja HB_store
    or al, 20h
HB_store:
    mov [hdrBuf + ebx], al
    inc hdrLen
HB_window:
    mov ebx, last4                  ; 최근 4바이트를 레지스터 하나에 유지
    shl ebx, 8                      ;   (왼쪽으로 밀고 새 바이트를 넣음)
    mov bl, al
    mov last4, ebx
    cmp ebx, 0D0A0D0Ah              ; \r \n \r \n 이 연달아 왔나?
    jne HB_ret
    mov ebx, hdrLen
    mov BYTE PTR [hdrBuf + ebx], 0
    call ParseHeader                ; 상태 코드, chunked 여부 확인
    mov httpState, 1
    jmp HB_ret
HB_body:                            ; --- 본문 부분 ---
    cmp chunked, 0
    je HB_plain
    call ChunkByte
    jmp HB_ret
HB_plain:
    call BodyByte
HB_ret:
    ret
HttpByte ENDP

; ParseHeader : 상태 코드, chunked 확인
ParseHeader PROC USES eax ebx ecx esi edi
    xor eax, eax
    mov esi, OFFSET hdrBuf + 9      ; 9번째 글자부터 숫자 3개
    mov ecx, 3
PH_digit:
    movzx ebx, BYTE PTR [esi]
    sub ebx, '0'
    cmp ebx, 9
    ja PH_bad
    imul eax, eax, 10
    add eax, ebx
    inc esi
    loop PH_digit
    mov httpStatus, eax
    jmp PH_chunk
PH_bad:
    mov httpStatus, 0
PH_chunk:
    mov esi, OFFSET hdrBuf
    mov edi, OFFSET patChunked      ; "transfer-encoding: chunked" 인가?
    call FindStr
    test eax, eax
    setnz al                        ; 찾았으면 AL = 1
    movzx eax, al
    mov chunked, eax
    ret
ParseHeader ENDP

; ChunkByte : chunked 풀기
ChunkByte PROC USES eax ebx
    mov ebx, chunkState
    cmp ebx, CS_DATA
    je CB_data
    cmp ebx, CS_SIZE
    je CB_size
    cmp ebx, CS_EXT
    je CB_ext
    cmp ebx, CS_DATA_END
    je CB_dataEnd
    jmp CB_ret                      ; CS_DONE : 나머지는 무시
CB_size:
    cmp al, 10
    je CB_sizeDone
    cmp al, ';'
    je CB_toExt
    call HexValue                   ; EAX = 0~15 (16진수 숫자가 아니면 -1)
    cmp eax, -1
    je CB_ret                       ; \r 등은 무시
    mov ebx, chunkSize
    shl ebx, 4                      ; 크기 * 16 + 새 자리
    or ebx, eax
    mov chunkSize, ebx
    jmp CB_ret
CB_toExt:
    mov chunkState, CS_EXT
    jmp CB_ret
CB_ext:
    cmp al, 10
    jne CB_ret
CB_sizeDone:
    cmp chunkSize, 0
    jne CB_toData
    mov chunkState, CS_DONE         ; 크기 0 = 마지막 조각
    jmp CB_ret
CB_toData:
    mov chunkState, CS_DATA
    jmp CB_ret
CB_data:
    call BodyByte                   ; 조각 안의 실제 데이터
    dec chunkSize
    jnz CB_ret
    mov chunkState, CS_DATA_END
    jmp CB_ret
CB_dataEnd:
    cmp al, 10                      ; 데이터 뒤 \r\n 의 \n 을 만나면 다음 조각
    jne CB_ret
    mov chunkState, CS_SIZE
    mov chunkSize, 0
CB_ret:
    ret
ChunkByte ENDP

; HexValue : 16진수 글자 -> 값 (아니면 -1)
HexValue PROC
    movzx eax, al
    cmp al, '0'
    jb HV_bad
    cmp al, '9'
    jbe HV_digit
    or al, 20h                      ; 대문자 -> 소문자
    cmp al, 'a'
    jb HV_bad
    cmp al, 'f'
    ja HV_bad
    sub eax, 'a' - 10
    ret
HV_digit:
    sub eax, '0'
    ret
HV_bad:
    mov eax, -1
    ret
HexValue ENDP

; BodyByte : 줄 단위로 모으기
BodyByte PROC USES ebx
    cmp httpStatus, 200
    jne BY_error
    cmp al, 10
    je BY_eol
    cmp al, 13
    je BY_ret
    mov ebx, lineLen
    cmp ebx, LINE_MAX-1
    jae BY_ret
    mov [lineBuf + ebx], al
    inc lineLen
    jmp BY_ret
BY_eol:
    call ProcessLine
    jmp BY_ret
BY_error:
    mov ebx, errLen
    cmp ebx, ERR_MAX-1
    jae BY_ret
    mov [errBuf + ebx], al
    inc errLen
BY_ret:
    ret
BodyByte ENDP

; ProcessLine : SSE 한 줄 처리
ProcessLine PROC USES eax ebx esi edi
    mov ebx, lineLen
    mov BYTE PTR [lineBuf + ebx], 0
    mov lineLen, 0
    mov esi, OFFSET lineBuf
    mov edi, OFFSET patData         ; "data:" 로 시작하는 줄만
    call StartsWith
    test eax, eax
    jz PL_ret
    mov esi, eax
    mov edi, OFFSET patContent      ; "content": 찾기
    call FindStr
    test eax, eax
    jz PL_ret
    mov esi, eax
    call SkipSpaces
    cmp BYTE PTR [esi], '"'         ; 문자열이 아니면 (null 등) 건너뜀
    jne PL_ret
    inc esi
    cmp BYTE PTR [esi], '"'         ; 빈 문자열도 건너뜀
    je PL_ret
    inc tokenCount
    call DecodeJsonString
    call FlushOut                   ; 이번 조각을 바로 화면에
PL_ret:
    ret
ProcessLine ENDP

; DecodeJsonString : JSON 문자열 풀기
DecodeJsonString PROC USES eax ebx ecx esi
DJ_loop:
    lodsb
    test al, al
    jz DJ_end
    cmp al, '"'                     ; 닫는 따옴표 = 문자열 끝
    je DJ_end
    cmp al, '\'
    je DJ_escape
    call ContentByte
    jmp DJ_loop
DJ_escape:
    lodsb
    test al, al
    jz DJ_end
    cmp al, 'n'
    je DJ_nl
    cmp al, 't'
    je DJ_tab
    cmp al, 'u'
    je DJ_unicode
    cmp al, 'r'
    je DJ_loop                      ; \r \b \f 는 버림
    cmp al, 'b'
    je DJ_loop
    cmp al, 'f'
    je DJ_loop
    call ContentByte                ; \" \\ \/ -> 그 글자 그대로
    jmp DJ_loop
DJ_nl:
    mov al, 10
    call ContentByte
    jmp DJ_loop
DJ_tab:
    mov al, ' '
    call ContentByte
    jmp DJ_loop
DJ_unicode:                         ; \uXXXX -> 코드 포인트 -> UTF-8
    xor ebx, ebx
    mov ecx, 4
DJ_hex:
    lodsb
    call HexValue
    cmp eax, -1
    je DJ_end
    shl ebx, 4
    or ebx, eax
    loop DJ_hex
    mov eax, ebx
    call EmitUtf8
    jmp DJ_loop
DJ_end:
    ret
DecodeJsonString ENDP

; EmitUtf8 : 코드 포인트 -> UTF-8
EmitUtf8 PROC USES eax ebx
    mov ebx, eax
    cmp ebx, 80h
    jb EU_one
    cmp ebx, 800h
    jb EU_two
    cmp ebx, 0D800h
    jb EU_three
    cmp ebx, 0E000h
    jb EU_bad                       ; 서로게이트(이모지 반쪽)는 '?'
EU_three:
    mov eax, ebx
    shr eax, 12
    or al, 0E0h
    call ContentByte
    mov eax, ebx
    shr eax, 6
    and al, 3Fh
    or al, 80h
    call ContentByte
    jmp EU_last
EU_two:
    mov eax, ebx
    shr eax, 6
    or al, 0C0h
    call ContentByte
EU_last:
    mov eax, ebx
    and al, 3Fh
    or al, 80h
    call ContentByte
    ret
EU_one:
    mov eax, ebx
    call ContentByte
    ret
EU_bad:
    mov al, '?'
    call ContentByte
    ret
EmitUtf8 ENDP

; ContentByte : [[태그]] 거르는 상태 기계
ContentByte PROC USES eax ebx
    mov ebx, toolState
    cmp ebx, TS_TAG
    je CT_tag
    cmp ebx, TS_OPEN1
    je CT_open1
    cmp ebx, TS_CLOSE1
    je CT_close1
    cmp al, '['                     ; TS_TEXT
    jne CT_out
    mov toolState, TS_OPEN1
    jmp CT_ret
CT_out:
    call OutByte
    jmp CT_ret
CT_open1:
    cmp al, '['
    je CT_beginTag
    push eax                        ; '[' 하나뿐이었으면 원래 글자였으므로 출력
    mov al, '['
    call OutByte
    pop eax
    mov toolState, TS_TEXT
    jmp CT_out
CT_beginTag:
    mov toolState, TS_TAG
    jmp CT_ret
CT_tag:
    cmp al, ']'
    je CT_toClose
    call ToolAppend
    jmp CT_ret
CT_toClose:
    mov toolState, TS_CLOSE1
    jmp CT_ret
CT_close1:
    cmp al, ']'
    je CT_endTag
    push eax                        ; ']' 하나뿐이면 태그 내용의 일부
    mov al, ']'
    call ToolAppend
    pop eax
    call ToolAppend
    mov toolState, TS_TAG
    jmp CT_ret
CT_endTag:
    mov toolState, TS_TEXT
    cmp toolLen, 0
    je CT_ret
    mov toolReady, 1                ; 실행할 도구가 생김 (첫 번째 태그만)
CT_ret:
    ret
ContentByte ENDP

; ToolAppend : 태그 글자 모으기
ToolAppend PROC USES ebx
    cmp toolReady, 0
    jne TA_ret
    mov ebx, toolLen
    cmp ebx, TOOL_MAX-1
    jae TA_ret
    mov [toolBuf + ebx], al
    inc toolLen
TA_ret:
    ret
ToolAppend ENDP

; TrimUtf8 : 끝에 잘린 UTF-8 글자 버리기
TrimUtf8 PROC USES eax ecx edx
    mov ecx, ebx                    ; ECX = 끝에서부터 거꾸로 보는 위치
    xor edx, edx                    ; EDX = 끝에서부터 센 바이트 수
TU_back:
    test ecx, ecx
    jz TU_done
    dec ecx
    inc edx
    movzx eax, BYTE PTR [esi + ecx]
    and al, 0C0h                    ; 위 2비트만 보기
    cmp al, 80h                     ; 10xxxxxx = 이어지는 바이트 -> 더 앞으로
    jne TU_lead
    cmp edx, 4
    jb TU_back
    jmp TU_done                     ; 이상한 바이트열은 그대로 둠
TU_lead:
    movzx eax, BYTE PTR [esi + ecx] ; 글자의 첫 바이트
    cmp eax, 80h
    jb TU_done                      ; ASCII = 1바이트 글자 (완전함)
    cmp eax, 0F0h
    jae TU_need4
    cmp eax, 0E0h
    jae TU_need3
    mov eax, 2
    jmp TU_check
TU_need3:
    mov eax, 3
    jmp TU_check
TU_need4:
    mov eax, 4
TU_check:
    cmp edx, eax                    ; 실제 바이트 수 >= 필요한 바이트 수?
    jae TU_done                     ; 완전한 글자
    mov ebx, ecx                    ; 모자라면 그 글자 첫 바이트 앞에서 자름
TU_done:
    ret
TrimUtf8 ENDP

; OutByte : 출력 버퍼에 추가
OutByte PROC USES ebx
    cmp firstOut, 0
    jne OB_store
    cmp outLen, 0
    jne OB_store
    cmp al, ' '
    je OB_ret
    cmp al, 10
    je OB_ret
OB_store:
    mov ebx, outLen
    cmp ebx, OUT_MAX-1
    jb OB_put
    call FlushOut                   ; 가득 차면 먼저 출력
    xor ebx, ebx
OB_put:
    mov [outBuf + ebx], al
    inc ebx
    mov outLen, ebx
OB_ret:
    ret
OutByte ENDP

; FlushOut : 출력 버퍼 비우기
FlushOut PROC USES ecx edx
    cmp outLen, 0
    je FO_ret
    call BeginAnswer                ; 처음이면 "생각 중..." 을 지우고 "claw> "
    mov edx, OFFSET outBuf
    mov ecx, outLen
    call PrintStrN
    mov outLen, 0
FO_ret:
    ret
FlushOut ENDP

; BeginAnswer : 답 시작
BeginAnswer PROC USES eax edx
    cmp firstOut, 0
    jne BA_ret
    mov firstOut, 1
    mov edx, OFFSET szEraseLine
    call PrintStr
    mov eax, CLR_AI
    call SetColor
    mov edx, OFFSET szClaw
    call PrintStr
    mov eax, CLR_BRIGHT
    call SetColor
BA_ret:
    ret
BeginAnswer ENDP

; FinishAnswer : 답 끝 (시간 표시, 태그 실행)
FinishAnswer PROC USES eax ebx ecx edx esi
    call FlushOut
    cmp httpStatus, 200
    jne FA_error
    cmp firstOut, 0                 ; 글이 하나도 없었나?
    jne FA_stats
    cmp toolReady, 0
    jne FA_begin
    mov edx, OFFSET szEraseLine     ; 글도 도구도 없음
    call PrintStr
    mov edx, OFFSET szAiEmpty
    call PrintStr
    ret
FA_begin:
    call BeginAnswer                ; 도구 태그만 온 경우
    mov edx, OFFSET szToolOnly
    call PrintStr
FA_stats:                           ; "  (1.84초, 42토큰)"
    INVOKE GetTickCount
    sub eax, startTick
    mov ebx, eax                    ; EBX = 걸린 시간 (ms)
    mov eax, CLR_DIM
    call SetColor
    mov edx, OFFSET szStat1
    call PrintStr
    mov eax, ebx
    xor edx, edx
    mov ecx, 1000
    div ecx                         ; EAX = 초, EDX = 나머지 ms
    mov esi, edx
    call PrintDec
    mov edx, OFFSET szDot
    call PrintStr
    mov eax, esi
    xor edx, edx
    mov ecx, 10
    div ecx                         ; 1/100초 단위
    call Print2
    mov edx, OFFSET szStat2
    call PrintStr
    mov eax, tokenCount
    call PrintDec
    mov edx, OFFSET szStat3
    call PrintStr
    mov eax, CLR_NORMAL
    call SetColor
    call NewLine

    cmp toolReady, 0                ; 도구 태그가 있었으면 실행
    je FA_ret
    mov ebx, toolLen
    mov esi, OFFSET toolBuf
    call TrimUtf8                   ; 너무 길어 잘린 한글 글자는 떼어 냄
    mov BYTE PTR [toolBuf + ebx], 0
    mov eax, CLR_TOOL
    call SetColor
    mov edx, OFFSET szToolRun       ; "[스킬 실행] time"
    call PrintStr
    mov edx, OFFSET toolBuf
    call PrintStr
    call NewLine
    mov eax, CLR_NORMAL
    call SetColor
    mov fromAI, 1                   ; AI가 부른 것으로 표시 (권한 확인용)
    mov esi, OFFSET toolBuf
    call RunCommand                 ; 사람이 입력한 것과 같은 길로 실행
    mov fromAI, 0
    test eax, eax
    jnz FA_ret
    mov edx, OFFSET szToolUnknown
    call PrintStr
FA_ret:
    ret
FA_error:
    mov edx, OFFSET szEraseLine
    call PrintStr
    mov eax, CLR_ERROR
    call SetColor
    cmp httpStatus, 0
    je FA_noResp
    mov edx, OFFSET szAiHttpErr     ; "AI 서버 오류: HTTP 503"
    call PrintStr
    mov eax, httpStatus
    call PrintDec
    call NewLine
    cmp httpStatus, 503
    jne FA_body
    mov edx, OFFSET szAiLoading
    call PrintStr
    jmp FA_errEnd
FA_body:
    mov ebx, errLen
    mov BYTE PTR [errBuf + ebx], 0
    mov edx, OFFSET szPad
    call PrintStr
    mov edx, OFFSET errBuf
    call PrintStr
    call NewLine
    jmp FA_errEnd
FA_noResp:
    mov edx, OFFSET szAiNoResp
    call PrintStr
FA_errEnd:
    mov eax, CLR_NORMAL
    call SetColor
    ret
FinishAnswer ENDP

END main
