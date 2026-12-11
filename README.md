# voice-assistant
Claude 데스크톱 앱을 손대지 않고 쓰는 한국어 음성비서예요. 말하고 잠깐 멈추면 자동으로 전송되고, 답은 소리로 읽어 줘요. 취소, 대기, 마이크 끄기 같은 음성 명령도 지원해요

Hands-free Korean voice assistant for the Claude desktop app. Speak, pause, and your message is sent automatically. Replies are read aloud, with simple voice commands such as cancel, wait, and mic off.

# voice-assistant

Hands-free Korean voice assistant for the Claude desktop app.

## What it does

- Auto send: speak, pause for about 4 seconds, and the message is sent. Saying "over" (Korean: 오버) sends it right away.
- Read aloud: replies are read with a Korean voice. Detailed requests such as "explain" or "check" are read in full, short ones briefly.
- Voice commands: cancel, wait, resume, mic off, mic on, and settings such as auto send on or off.
- Works even when the Claude window is in the background.
- Recognizes common mis-hearings of "over", such as 오바, 우버, and 우와.

## How it works

1. over_send (Windows program): watches the Claude input box, sends the message, reads replies aloud, and turns the mic back on.
2. Instructions and skill: rules for how Claude understands and answers voice input.

## Files

- `over_send/over_send.ps1`: the main Windows program (PowerShell). `over_send.py` is the same program in Python; run only one of them.
- `over_send/start_voice_assistant.ps1` and `.vbs`: auto start launcher (opens the Claude app and runs over_send once).
- `over_send/over_send_settings.example.json`: example settings. The real file is `%USERPROFILE%\VoiceAssistant\over_send_settings.json`.
- `instructions/instructions.txt`: project instructions. Fill in the glossary section with your own terms.
- `skill/voice-assistant/SKILL.md`: the voice-assistant skill. Zip the `voice-assistant` folder to upload it.
- `docs/`: user guide (Korean, Word).

## Requirements

- Windows 10 or 11, 8 GB RAM recommended, a microphone (a headset works best), and the Claude desktop app.

## Install

1. Upload the skill zip in Claude settings under Skills.
2. In your project instructions, add one line: always follow the voice-assistant skill.
3. Install over_send and register it to start with Windows.

## Verify

- Say a short question without "over" and wait 4 seconds. It should be sent and answered.
- Ask "explain this". The reply should be read in full.

## Settings

Say "auto send off", "auto send on", or "auto send 5 seconds" to change the pause time.

## Notes

- Personal project, not affiliated with Anthropic. Claude is a trademark of Anthropic.
- Do not commit API keys, personal names, or email addresses.

## License

MIT.

---

# voice-assistant (한국어)

Claude 데스크톱 앱을 손대지 않고 쓰는 한국어 음성비서입니다.

## 주요 기능

- 자동 전송: 말을 하고 4초쯤 멈추면 자동으로 전송됩니다. "오버"라고 하면 바로 보냅니다.
- 소리로 읽기: 답은 한국어 음성으로 읽어 줍니다. "설명해 줘", "확인해 줘"처럼 자세히 물으면 끝까지 읽고, 짧은 지시에는 짧게 읽습니다.
- 음성 명령: 취소, 대기, 대기 취소, 마이크 끄기와 켜기, 자동 전송 켜기와 끄기 같은 설정을 말로 합니다.
- Claude 창이 뒤에 있어도 동작합니다.
- 오바, 우버, 우와 같은 오인식도 오버로 봅니다.

## 구성

1. over_send(윈도우 프로그램): Claude 입력창을 지켜보고 전송하고, 답을 소리로 읽고, 마이크를 다시 켭니다.
2. 지시문과 스킬: 음성 지시를 어떻게 이해하고 답할지 정한 규칙입니다.

## 파일 구성

- `over_send/over_send.ps1`: 윈도우 프로그램 본체(PowerShell). `over_send.py`는 같은 기능의 파이썬판이며 둘 중 하나만 실행합니다.
- `over_send/start_voice_assistant.ps1`, `.vbs`: 자동 시작용 실행 파일(Claude 앱을 열고 over_send를 한 번만 실행).
- `over_send/over_send_settings.example.json`: 설정 예시. 실제 설정 파일은 `%USERPROFILE%\VoiceAssistant\over_send_settings.json`입니다.
- `instructions/instructions.txt`: 프로젝트 지시문. 사내 용어 사전 부분을 본인 용어로 채워 쓰세요.
- `skill/voice-assistant/SKILL.md`: voice-assistant 스킬. `voice-assistant` 폴더를 압축해서 올립니다.
- `docs/`: 사용 가이드 매뉴얼(워드).

## 필요 사항

- Windows 10 또는 11, 메모리 8기가 권장, 마이크(헤드셋 권장), Claude 데스크톱 앱.

## 설치

1. Claude 설정의 스킬에서 스킬 압축 파일을 올립니다.
2. 프로젝트 지시문에 "이 프로젝트에서는 항상 voice-assistant 스킬의 규칙을 따른다" 한 줄을 넣습니다.
3. over_send를 설치하고 윈도우 시작 시 자동 실행되도록 등록합니다.

## 확인 방법

- 오버 없이 짧게 질문하고 4초 기다립니다. 전송되고 답이 와야 합니다.
- "이 기능 설명해 줘"라고 합니다. 답을 끝까지 읽어 주면 정상입니다.

## 설정

"자동 전송 꺼", "자동 전송 켜", "자동 전송 5초"라고 말하면 멈춤 시간을 바꿉니다.

## 참고

- 개인 프로젝트이며 Anthropic과 관련이 없습니다. Claude는 Anthropic의 상표입니다.
- API 키, 개인 이름, 메일 주소는 올리지 마세요.

## 라이선스

MIT.
