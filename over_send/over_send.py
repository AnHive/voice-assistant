"""over_send.py - Python version of over_send.ps1 (voice assistant for the Claude desktop app).

What it does (same as the PowerShell version):
  - Watches the Claude desktop app's prompt box through Windows UI Automation.
  - Sends the message when the text ends with "오버", or is a short "실행" approval.
  - "취소" clears the box. "대기" ignores speech until "대기 취소".
  - Reads Claude's reply aloud with the Heami Korean voice (a detail ask such as 설명해줘, 확인해줘, 자세히, 왜, 어떻게 reads the whole reply).
  - Turns the mic back on after the reply.
  - Pause send: while the mic is on, sends without 오버 once the text stops growing for N seconds.
    Settings (shared with over_send.ps1): %USERPROFILE%/VoiceAssistant/over_send_settings.json
      { "pause_send": true, "pause_seconds": 4 }
    Voice: "자동 전송 꺼" / "자동 전송 켜" / "자동 전송 4초" at the end of the text.

Needs: Windows, Python 3, comtypes, pywin32 (both already installed on this PC).
Run:   pythonw over_send.py          (no window)
Check: python over_send.py --check   (finds the Claude window, prints what it sees, then exits)
"""
import ctypes
import json
import os
import re
import sys
import time
from ctypes import wintypes
from datetime import datetime

import comtypes
import comtypes.client
import pythoncom
import win32api
import win32clipboard
import win32com.client
import win32event
import win32gui
import win32process
import winerror

comtypes.client.GetModule('UIAutomationCore.dll')
from comtypes.gen import UIAutomationClient as UIA  # noqa: E402

# ---------------------------------------------------------------- settings
TRIG_OVER = re.compile(r'(오버|우버|오바|우와|\bover)[\s\.\,\!\?]*$', re.IGNORECASE)  # 오버 (also misheard as 우버/오바/우와, only at the very end) or English over
TRIG_RUN = re.compile(r'^[^\r\n]{0,8}?실행(해(줘|주세요)?)?[\s\.\,\!\?]*$')
TRIG_CANCEL = re.compile(r'취소[\s\.\,\!\?]*$')
TRIG_WAIT_ON = re.compile(r'대기[\s\.\,\!\?]*$')
TRIG_WAIT_OFF = re.compile(r'대기\s*취소[\s\.\,\!\?]*')
# reading length (same as over_send.ps1): a sent message that asks for details (설명해줘, 확인해줘, 자세히, 왜,
# 어떻게, 방법, 하나씩 ...) gets the whole reply read aloud; other messages get the short reading (first sentence).
# Settings keys: read_mode auto|short|full, short_sentences, detail_words, short_words (regex pieces; short wins).
# Voice: "읽기 자동" / "읽기 짧게" / "읽기 자세히".
TRIG_FULL = re.compile(r'전체\s*읽|끝까지|다\s*읽어|모두\s*읽|전부\s*읽')  # explicit full reading (전체 읽기 kept)
DEF_DETAIL = ['설명', r'확인\s*(좀\s*)?해', '자세', '구체적', '상세', '세부', '하나씩', '하나하나', r'빠짐\s*없이', '낱낱이', '차근차근',
              '풀어서', '정리해서', r'더\s*(알려|말해|자세|설명|읽어|들려)', r'이어서\s*(읽|말)', r'계속\s*(읽어|말해)',
              r'내용\s*(을|를|은|이)?\s*(말해|읽어|알려|들려)', r'읽어\s*(줘|주세요|봐)', r'들려\s*(줘|주세요)',
              r'어떻게\s*(하|해|가능|되는|된|작동|동작|만들|쓰|사용|진행)', r'왜\s*(그런|그래|안|이렇|그렇|그랬|된|되)', '이유', '방법',
              '절차', '과정', '순서', '단계', '차이', '장단점', r'무슨\s*뜻', r'뜻이\s*뭐', r'전부\s*(말|알려)', r'모두\s*(말|알려)']
# a reply that tells the user to do something themselves (직접, 눌러 주세요, 붙여 넣어 주세요 ...) is always read to the end
DEF_ACTION = [r'직접\s*(해|하셔|하실|눌러|입력|붙여|올려|열어|만들|로그인|설치|확인해)', r'하실\s*일', r'할\s*일이\s*(있|두|세|하나)',
              r'해\s*주셔야', r'하셔야\s*(해요|합니다|돼요)',
              r'(눌러|입력해|붙여\s*넣어|올려|선택해|열어|만들어|로그인해|설치해|허용해|다시\s*시작해|저장해)\s*주세요']
DEF_SHORT = ['짧게', '간단히', '간단하게', '요약만', r'한\s*줄로', r'한\s*마디로', '핵심만']
TRIG_READ_CMD = re.compile(r'읽기\s*(모드\s*)?(을|를)?\s*(자동|짧게|짧은|자세히|자세하게|길게|전체)\s*(으로|로)?'
                           r'\s*(해\s*(줘|주세요)?|바꿔\s*(줘|주세요)?)?[\s\.\,\!\?]*((오버|우버|오바|우와|over)[\s\.\,\!\?]*)?$',
                           re.IGNORECASE)
STABLE_MS = 1000
TRIG_PAUSE_CMD = re.compile(r'자동\s*전송\s*(켜|꺼|끄|(\d+(\.\d+)?|한|두|세|네|다섯|여섯|일|이|삼|사|오|육|칠|팔|구|십)\s*초)'
                            r'(줘|주세요|기)?[\s\.\,\!\?]*((오버|우버|오바|우와|over)[\s\.\,\!\?]*)?$', re.IGNORECASE)
NUM_WORDS = {'한': 1, '두': 2, '세': 3, '네': 4, '다섯': 5, '여섯': 6, '일': 1, '이': 2, '삼': 3, '사': 4, '오': 5,
             '육': 6, '칠': 7, '팔': 8, '구': 9, '십': 10}
CFG_PATH = os.path.join(os.environ.get('USERPROFILE', '.'), 'VoiceAssistant', 'over_send_settings.json')
POLL_S = 0.2
VOICE_NAME = 'Heami'
LOG = os.path.join(os.environ.get('TEMP', '.'), 'over_send_py.log')

# UI Automation ids
PROP_NAME, PROP_CONTROLTYPE, PROP_CLASSNAME = 30005, 30003, 30012
CT_BUTTON, CT_TEXT = 50000, 50020
PAT_INVOKE, PAT_VALUE, PAT_TOGGLE = 10000, 10002, 10015
SCOPE_DESC = 4
BOX_CLASS = 'tiptap ProseMirror'
MIC_NAME, SEND_NAME, STOP_NAME = 'Press and hold to record', 'Send', 'Stop'
STOP_DICT_NAME = 'Stop dictation'  # shown instead of the mic button while dictating (2026-12-11 layout)
REPLY_PREFIX = 'Show message actions for Claude responded'


def log(msg):
    with open(LOG, 'a', encoding='utf-8') as f:
        f.write(datetime.now().strftime('%H:%M:%S.%f')[:-3] + ' ' + msg + '\n')


# ---------------------------------------------------------------- UI Automation helpers
uia = comtypes.client.CreateObject(UIA.CUIAutomation, interface=UIA.IUIAutomation)
walker = uia.ControlViewWalker


def cond_prop(prop, value):
    return uia.CreatePropertyCondition(prop, value)


def cond_button(name):
    return uia.CreateAndCondition(cond_prop(PROP_NAME, name), cond_prop(PROP_CONTROLTYPE, CT_BUTTON))


BOX_COND = cond_prop(PROP_CLASSNAME, BOX_CLASS)
BTN_COND = cond_prop(PROP_CONTROLTYPE, CT_BUTTON)
TXT_COND = cond_prop(PROP_CONTROLTYPE, CT_TEXT)
MIC_COND, SEND_COND, STOP_COND = cond_button(MIC_NAME), cond_button(SEND_NAME), cond_button(STOP_NAME)
STOP_DICT_COND = cond_button(STOP_DICT_NAME)


def find_first(el, cond):
    try:
        found = el.FindFirst(SCOPE_DESC, cond)
        return found if found else None
    except comtypes.COMError:
        return None


def find_all(el, cond):
    arr = el.FindAll(SCOPE_DESC, cond)
    return [arr.GetElement(i) for i in range(arr.Length)] if arr else []


def pattern(el, pid, iface):
    return el.GetCurrentPattern(pid).QueryInterface(iface)


def box_text(box):
    try:
        return (pattern(box, PAT_VALUE, UIA.IUIAutomationValuePattern).CurrentValue or '').strip()
    except (comtypes.COMError, AttributeError):
        return ''


shell = win32com.client.Dispatch('WScript.Shell')


def get_clip():
    try:
        win32clipboard.OpenClipboard()
        try:
            return win32clipboard.GetClipboardData(win32clipboard.CF_UNICODETEXT)
        finally:
            win32clipboard.CloseClipboard()
    except Exception:
        return None


def set_clip(text):
    try:
        win32clipboard.OpenClipboard()
        try:
            win32clipboard.EmptyClipboard()
            win32clipboard.SetClipboardData(win32clipboard.CF_UNICODETEXT, text)
        finally:
            win32clipboard.CloseClipboard()
    except Exception:
        pass


def send_box_keys(box, keys):
    """Keys go to the foreground window: focus the box, check Claude really came to the front,
    and never type into another app when Claude is behind it."""
    try:
        box.SetFocus()
    except Exception:
        pass
    time.sleep(0.12)
    if not claude_foreground():
        log('keys skipped (Claude not in front)')
        return False
    shell.SendKeys(keys)
    return True


def set_box_text(box, text):
    try:
        pattern(box, PAT_VALUE, UIA.IUIAutomationValuePattern).SetValue(text)
    except Exception:
        pass
    time.sleep(0.15)
    if box_text(box) == text.strip():
        return
    # fallback: select all and paste through the clipboard
    old = get_clip()
    if text == '':
        send_box_keys(box, '^a{DELETE}')
    else:
        set_clip(text)
        send_box_keys(box, '^a^v')
    time.sleep(0.15)
    if old:
        set_clip(old)


def last_reply_button(win):
    btns = [b for b in find_all(win, BTN_COND) if (b.CurrentName or '').startswith(REPLY_PREFIX)]
    return btns[-1] if btns else None


def last_reply(win):
    b = last_reply_button(win)
    return b.CurrentName if b else ''


MARK_PREFIX = 'Claude responded:'  # hidden text inside every Claude reply (2026-12-11 app layout)
BODY_SKIP = re.compile(r'^\d+\s*(m|min|h|hr)( ago)?$|^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),')


def reply_markers(win):
    return [t for t in find_all(win, TXT_COND) if (t.CurrentName or '').startswith(MARK_PREFIX)]


def reply_names(win):
    return [t.CurrentName for t in reply_markers(win)]


def reply_body_of(marker):
    grp = walker.GetParentElement(marker)
    parts = []
    for t in find_all(grp, TXT_COND):
        s = (t.CurrentName or '').strip()
        if not s or s in ('now', 'You') or s.startswith(MARK_PREFIX) or s.startswith('Thread details') or BODY_SKIP.search(s):
            continue
        parts.append(s)
    return '\n'.join(parts).strip()


def clean_reply(text):
    text = re.sub(r'^(Show message actions for )?Claude responded:\s*', '', text)
    return re.sub(r'[\*#`_>\|]', ' ', text)


SKIP_RE = re.compile(r'^\d+\s*(m|min|h|hr)|^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),')


def last_reply_body(win):
    b = last_reply_button(win)
    if not b:
        return ''
    grp = walker.GetParentElement(b)
    parts = []
    for t in find_all(grp, TXT_COND):
        s = (t.CurrentName or '').strip()
        if not s or s == 'now' or s.startswith('Thread details') or s.startswith('Claude responded:') or SKIP_RE.search(s):
            continue
        parts.append(s)
    return '\n'.join(parts).strip()


# ---------------------------------------------------------------- foreground window
_k32 = ctypes.windll.kernel32


def process_name(pid):
    h = _k32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not h:
        return ''
    try:
        buf = ctypes.create_unicode_buffer(1024)
        size = wintypes.DWORD(1024)
        if _k32.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(size)):
            return os.path.splitext(os.path.basename(buf.value))[0]
        return ''
    finally:
        _k32.CloseHandle(h)


def claude_foreground():
    hwnd = win32gui.GetForegroundWindow()
    if not hwnd:
        return None
    _, pid = win32process.GetWindowThreadProcessId(hwnd)
    return hwnd if process_name(pid).lower() == 'claude' else None


# ---------------------------------------------------------------- voice
class Voice:
    def __init__(self):
        self.sp = win32com.client.Dispatch('SAPI.SpVoice')
        for v in self.sp.GetVoices():
            if VOICE_NAME.lower() in v.GetDescription().lower():
                self.sp.Voice = v
                break
        self.sp.Rate = 1

    def say(self, text):
        try:
            self.sp.Speak(text)
        except Exception as e:
            log('tts error ' + str(e))


# ---------------------------------------------------------------- single instance
def powershell_version_running():
    try:
        wmi = win32com.client.GetObject('winmgmts:')
        for p in wmi.ExecQuery("select CommandLine from Win32_Process where Name='powershell.exe'"):
            if p.CommandLine and 'over_send.ps1' in p.CommandLine:
                return True
    except Exception:
        pass
    return False


def any_claude_window():
    """The foreground Claude window, else any visible Claude window."""
    hwnd = claude_foreground()
    if hwnd:
        return hwnd
    wins = _claude_windows()
    return wins[0] if wins else None


def get_mic(win):
    mic = find_first(win, MIC_COND)
    return pattern(mic, PAT_TOGGLE, UIA.IUIAutomationTogglePattern) if mic else None


def mic_on(win):
    try:
        if find_first(win, STOP_DICT_COND):
            return True
        tp = get_mic(win)
        return bool(tp and tp.CurrentToggleState == 1)
    except Exception:
        return False


def stop_mic(win):
    sd = find_first(win, STOP_DICT_COND)
    if sd:
        # "Stop dictation" is the same toggle button as the mic, renamed while on (it has no Invoke pattern)
        pattern(sd, PAT_TOGGLE, UIA.IUIAutomationTogglePattern).Toggle()
        time.sleep(0.3)
        return True
    tp = get_mic(win)
    if tp and tp.CurrentToggleState == 1:
        tp.Toggle()
        return True
    return False


MIC_HOLD = [False]  # the user asked for the mic off: never turn it on until asked or turned on by hand


def start_mic(win):
    if MIC_HOLD[0] or mic_on(win):
        return
    tp = get_mic(win)
    if tp:
        tp.Toggle()
        log('mic toggled')


class _LII(ctypes.Structure):
    _fields_ = [('cbSize', wintypes.UINT), ('dwTime', wintypes.DWORD)]


def idle_ms():
    """Milliseconds since the last keyboard or mouse input."""
    li = _LII(ctypes.sizeof(_LII), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(li))
    return (ctypes.windll.kernel32.GetTickCount() - li.dwTime) & 0xFFFFFFFF


TRIG_MIC_OFF = re.compile(r'마이크\s*(을|를)?\s*(꺼\s*(줘|주세요)?|끄(고|기|자)|중지|정지|멈춰|그만)(?![지졌져진])')
TRIG_MIC_ON = re.compile(r'마이크\s*(을|를)?\s*(다시\s*)?(켜|키어|켜\s*줘|켜\s*주세요|올려)')
# sent text that stops mid-sentence (pause send on 그리고, 그런데, a particle or a comma): Claude may stay silent,
# so turn the mic back on right away instead of waiting for a reply
TRIG_UNFINISHED = re.compile(r'(그리고|그래서|그런데|근데|하지만|그러니까|그러면|그럼|또는|및|와|과|을|를|에|에서|에게|한테|하고|랑|이랑'
                             r'|은|는|의|로|으로|도|면|고|서|며|는데|인데|,|…)[\s\.\,…]*$')
LAST_SPOKE = [0.0]  # time.monotonic() when reading aloud last ended


def speak_muted(voice, win, text, mic_on_after=False):
    """Read text aloud with the mic off, so the voice is not typed into the box.
    mic_on_after: turn the mic on afterwards (after a message sent by voice)."""
    text = clean_reply(text)
    was_on = False
    try:
        was_on = stop_mic(win)
    except Exception:
        pass
    if text.strip():
        voice.say(text)
        log('spoke reply')
    try:
        if mic_on_after or was_on:
            start_mic(win)
    except Exception:
        pass
    LAST_SPOKE[0] = time.monotonic()


# ---------------------------------------------------------------- pause-send settings
class Config:
    def __init__(self):
        self.pause_on, self.pause_ms, self.mtime = True, 4000, None
        self.read_mode, self.short_sentences = 'auto', 1
        self.detail_words, self.short_words, self.action_words = list(DEF_DETAIL), list(DEF_SHORT), list(DEF_ACTION)

    def save(self):
        os.makedirs(os.path.dirname(CFG_PATH), exist_ok=True)
        with open(CFG_PATH, 'w', encoding='utf-8') as f:
            json.dump({'pause_send': self.pause_on, 'pause_seconds': self.pause_ms / 1000,
                       'read_mode': self.read_mode, 'short_sentences': self.short_sentences,
                       'detail_words': self.detail_words, 'short_words': self.short_words,
                       'action_words': self.action_words},
                      f, ensure_ascii=False, indent=2)
        self.mtime = os.path.getmtime(CFG_PATH)

    @staticmethod
    def _join(words):
        return '|'.join('(?:%s)' % w for w in words if w)

    def detail_ask(self, text):
        """True when the sent message asks for the details: read the whole reply."""
        t = TRIG_OVER.sub('', text)
        if TRIG_FULL.search(t) or self.read_mode == 'full':
            return True
        if self.read_mode == 'short':
            return False
        sw, dw = self._join(self.short_words), self._join(self.detail_words)
        if sw and re.search(sw, t, re.IGNORECASE):
            return False
        return bool(dw and re.search(dw, t, re.IGNORECASE))

    def action_reply(self, body):
        """True when the reply tells the user to do something themselves: read it to the end."""
        if not body:
            return False
        if self.read_mode == 'full':
            return True
        aw = self._join(self.action_words)
        return bool(aw and re.search(aw, body))

    def short_say(self, first, body):
        """Short reading: the first sentence (reply marker), or the first N sentences of the body."""
        if self.short_sentences <= 1 or not body:
            return first
        s = [x for x in re.split(r'(?<=[\.\?\!])\s+|\r?\n', body) if x.strip()]
        return ' '.join(s[:self.short_sentences])

    def load(self):
        try:
            if not os.path.exists(CFG_PATH):
                self.save()
                return
            t = os.path.getmtime(CFG_PATH)
            if t == self.mtime:
                return
            self.mtime = t
            with open(CFG_PATH, encoding='utf-8-sig') as f:
                c = json.load(f)
            if 'pause_send' in c:
                self.pause_on = bool(c['pause_send'])
            sec = float(c.get('pause_seconds') or 0)
            if 1 <= sec <= 30:
                self.pause_ms = int(sec * 1000)
            if c.get('read_mode') in ('auto', 'short', 'full'):
                self.read_mode = c['read_mode']
            try:
                n = int(c.get('short_sentences') or 0)
                if 1 <= n <= 10:
                    self.short_sentences = n
            except (TypeError, ValueError):
                pass
            for k in ('detail_words', 'short_words', 'action_words'):
                if isinstance(c.get(k), list):
                    ok = []
                    for w in c[k]:
                        try:
                            re.compile(str(w))
                            ok.append(str(w))
                        except re.error:
                            log('bad %s: %s' % (k, w))
                    setattr(self, k, ok)
            log('settings pause_send=%s pause_ms=%d read_mode=%s short_sentences=%d detail_words=%d'
                % (self.pause_on, self.pause_ms, self.read_mode, self.short_sentences, len(self.detail_words)))
            if 'read_mode' not in c or 'detail_words' not in c or 'action_words' not in c:
                self.save()  # add the reading keys to an older settings file so they can be edited there
        except Exception as e:
            log('settings error ' + str(e))


def check():
    print('voice:', Voice().sp.Voice.GetDescription())
    print('PowerShell over_send running:', powershell_version_running())
    for hwnd in _claude_windows():
        win = uia.ElementFromHandle(hwnd)
        print('Claude window:', win32gui.GetWindowText(hwnd))
        box = find_first(win, BOX_COND)
        print('  prompt box found:', bool(box), '| text:', repr(box_text(box)[-30:]) if box else '')
        print('  send button:', bool(find_first(win, SEND_COND)), '| mic button:', bool(find_first(win, MIC_COND)))
        print('  last reply:', last_reply(win)[:80])


def _claude_windows():
    out = []

    def cb(h, _):
        if win32gui.IsWindowVisible(h) and win32gui.GetWindowText(h):
            _, pid = win32process.GetWindowThreadProcessId(h)
            if process_name(pid).lower() == 'claude':
                out.append(h)
    win32gui.EnumWindows(cb, None)
    return out


# ---------------------------------------------------------------- main loop
def main():
    mutex = win32event.CreateMutex(None, False, 'Local\\over_send_py')
    if win32api.GetLastError() == winerror.ERROR_ALREADY_EXISTS:
        print('over_send.py is already running.')
        return
    if powershell_version_running():
        print('over_send.ps1 is running. Stop it first so messages are not sent twice.')
        log('refused: over_send.ps1 running')
        return

    voice = Voice()
    log('started')
    cfg = Config()
    cfg.load()
    box, box_win, last_claude = None, None, None
    last, since, sent = '', time.monotonic(), ''
    standby, keep = False, ''
    last_input = time.monotonic()  # last keyboard/mouse input seen when the text last changed
    prev_count, prev_last, tick, prev_names = -1, '', 0, []
    mic_after, sent_at, read_full = False, 0.0, False

    while True:
        time.sleep(POLL_S)
        # every second: read any new Claude reply (sent by voice, by hand, or arriving late), even in the background
        tick += 1
        if tick % 25 == 0:
            cfg.load()
        if tick % 5 == 0:
            try:
                ch = any_claude_window()
                cw = uia.ElementFromHandle(ch) if ch else None
                if cw:
                    marks = reply_markers(cw)
                    names = [m.CurrentName for m in marks]
                    # new reply = the last reply changed while the previous last one is still on screen
                    # (the app drops and re-adds old messages while scrolling, so counts alone are not reliable)
                    is_new = False
                    if names and prev_count >= 0:
                        prev_occ, now_occ = prev_names.count(prev_last), names.count(prev_last)
                        if prev_count == 0:
                            is_new = True
                        elif names[-1] != prev_last and now_occ > 0:
                            is_new = True
                        elif (names[-1] == prev_last and now_occ > prev_occ and len(names) > 1
                              and names[-2] == prev_last):
                            is_new = True
                    if is_new:
                        log('new reply')
                        body = reply_body_of(marks[-1])
                        # wait until the reply stops changing (a long detailed answer may stream for longer)
                        for _ in range(60 if read_full else 20):
                            time.sleep(0.4)
                            marks = reply_markers(cw)
                            b2 = reply_body_of(marks[-1])
                            if b2 == body:
                                break
                            body = b2
                        say = cfg.short_say(marks[-1].CurrentName, body)
                        if not read_full and cfg.action_reply(body):
                            read_full = True
                            log('reply asks the user to act')
                        if read_full and body:
                            say = body
                            log('reading full reply (%d chars)' % len(body))
                        else:
                            log('reading short reply')
                        read_full = False
                        speak_muted(voice, cw, say, mic_after)
                        mic_after = False
                        names = reply_names(cw)
                    prev_count, prev_names = len(names), names
                    prev_last = names[-1] if names else ''
                    # no reply within 60 s after a voice send: turn the mic back on anyway
                    if mic_after and time.monotonic() - sent_at > 60:
                        log('no reply in 60 s')  # the mic was already turned on after sending
                        mic_after = False
                        try:
                            start_mic(cw)
                        except Exception:
                            pass
                    # mic turned on by hand after 마이크 꺼: stop holding it off
                    if MIC_HOLD[0] and tick % 25 == 0 and mic_on(cw):
                        MIC_HOLD[0] = False
                        log('mic hold off (mic on by hand)')
            except Exception as e:
                log('watch error ' + str(e))
        try:
            # keep watching the Claude window even when another window is in front: the app's dictation keeps
            # typing into its box after the focus moves away, and the Send button works without focus
            hwnd = claude_foreground()
            is_fg = bool(hwnd)
            if is_fg:
                last_claude = hwnd
            elif last_claude and win32gui.IsWindow(last_claude):
                hwnd = last_claude
            else:
                continue
            if box is None or box_win != hwnd:
                win = uia.ElementFromHandle(hwnd)
                box, box_win = find_first(win, BOX_COND), hwnd
                if box is None:
                    continue

            val = box_text(box)
            if val != last:
                last, since = val, time.monotonic()
                last_input = since - idle_ms() / 1000
                if val:
                    log('text ...' + val[-12:])
                continue
            if val == '' or val == sent:
                continue
            stable_ms = (time.monotonic() - since) * 1000

            # 대기 mode: ignore everything said until "대기 취소"
            if standby:
                rest = val[len(keep):] if val.startswith(keep) else val
                m = TRIG_WAIT_OFF.search(rest)
                if m:
                    standby = False
                    new_text = (keep + ' ' + rest[m.end():]).strip()
                    set_box_text(box, new_text)
                    log('standby off')
                    voice.say('받아쓰기를 다시 시작합니다.')
                    time.sleep(1.5)
                    set_box_text(box, new_text)
                    last = ''
                elif stable_ms >= 800 and val != keep:
                    set_box_text(box, keep)
                    last = ''
                continue
            if TRIG_WAIT_ON.search(val) and stable_ms >= 500:
                keep = TRIG_WAIT_ON.sub('', val).strip()
                standby = True
                set_box_text(box, keep)
                log('standby on')
                voice.say('대기 모드입니다.')
                last = ''
                continue

            # 취소: clear the box, keep listening
            if TRIG_CANCEL.search(val) and stable_ms >= STABLE_MS:
                set_box_text(box, '')
                if box_text(box) == '':
                    log('cancel cleared')
                else:
                    log('cancel failed')
                    sent = val
                last = ''
                continue

            # 자동 전송 켜 / 꺼 / N초: change the pause-send setting by voice
            m = TRIG_PAUSE_CMD.search(val)
            if m and stable_ms >= STABLE_MS:
                arg = m.group(1)
                if arg == '켜':
                    cfg.pause_on, say = True, '자동 전송을 켰습니다.'
                elif arg in ('꺼', '끄'):
                    cfg.pause_on, say = False, '자동 전송을 껐습니다. 오버라고 말하면 보냅니다.'
                else:
                    n = m.group(2)
                    sec = float(NUM_WORDS.get(n) or n)
                    sec = min(max(sec, 1), 30)
                    cfg.pause_on, cfg.pause_ms = True, int(sec * 1000)
                    say = '자동 전송 대기 시간을 %g초로 바꿨습니다.' % sec
                cfg.save()
                log('settings by voice pause_send=%s pause_ms=%d' % (cfg.pause_on, cfg.pause_ms))
                set_box_text(box, val[:m.start()].strip())
                w = uia.ElementFromHandle(hwnd)
                was = False
                try:
                    was = stop_mic(w)
                except Exception:
                    pass
                voice.say(say)
                if was:
                    try:
                        start_mic(w)
                    except Exception:
                        pass
                LAST_SPOKE[0] = time.monotonic()
                last = ''
                continue

            # 읽기 자동 / 짧게 / 자세히: change the reading length by voice
            m = TRIG_READ_CMD.search(val)
            if m and stable_ms >= STABLE_MS:
                arg = m.group(3)
                if arg == '자동':
                    cfg.read_mode, say = 'auto', '읽기를 자동으로 바꿨습니다. 설명이나 확인을 부탁하시면 끝까지 읽고, 나머지는 짧게 읽습니다.'
                elif arg.startswith('짧'):
                    cfg.read_mode, say = 'short', '읽기를 짧게 바꿨습니다. 전체 읽기라고 하시면 끝까지 읽습니다.'
                else:
                    cfg.read_mode, say = 'full', '읽기를 자세히로 바꿨습니다. 답을 항상 끝까지 읽습니다.'
                cfg.save()
                log('settings by voice read_mode=' + cfg.read_mode)
                set_box_text(box, val[:m.start()].strip())
                w = uia.ElementFromHandle(hwnd)
                was = False
                try:
                    was = stop_mic(w)
                except Exception:
                    pass
                voice.say(say)
                if was:
                    try:
                        start_mic(w)
                    except Exception:
                        pass
                LAST_SPOKE[0] = time.monotonic()
                last = ''
                continue

            # send now on 오버 (or misheard 우버/오바/우와/over) or a short 실행 approval, after 1 s of no change
            if TRIG_OVER.search(val) or TRIG_RUN.search(val):
                if stable_ms < STABLE_MS:
                    continue
                why = 'trigger'
            else:
                # pause send: no 오버, but the text stopped growing while dictating.
                # not while a voice-sent message still waits for its reply, nor right after reading aloud.
                if not cfg.pause_on or stable_ms < cfg.pause_ms:
                    continue
                if (time.monotonic() - LAST_SPOKE[0]) * 1000 < cfg.pause_ms or len(val) < 2:
                    continue
                # dictating: mic shows on, or no keyboard/mouse input for 1.5 s before the last change (typing would be)
                if (since - last_input) < 1.5 and not mic_on(uia.ElementFromHandle(hwnd)):
                    continue
                why = 'pause'
            log('send by ' + why)

            # send: press the Send button, fall back to Enter
            win = uia.ElementFromHandle(hwnd)
            btn = find_first(win, SEND_COND)
            if btn:
                pattern(btn, PAT_INVOKE, UIA.IUIAutomationInvokePattern).Invoke()
                log('send button')
            elif not send_box_keys(box, '{ENTER}'):
                log('no send button')
                continue
            else:
                log('enter key')
            sent = val
            time.sleep(0.8)
            nb = find_first(win, BOX_COND)
            if nb and box_text(nb) != '':
                log('still in box, trying Enter')
                send_box_keys(box, '{ENTER}')
                time.sleep(0.8)
                nb = find_first(win, BOX_COND)
                if nb and box_text(nb) != '':
                    log('send failed')
                    box = None
                    continue
            log('sent ok')

            # the reply watcher above reads the answer and turns the mic back on afterwards
            mic_after, sent_at, read_full = True, time.monotonic(), cfg.detail_ask(sent)
            log('detail ask: will read the whole reply' if read_full else 'normal ask: short reading')
            if TRIG_MIC_OFF.search(sent):
                mic_after, MIC_HOLD[0] = False, True
                try:
                    stop_mic(win)
                except Exception:
                    pass
                log('mic off (asked), held off')
            else:
                # listen again right away, finished or not: Claude may stay silent (unfinished text) or answer
                # with a card that is not read aloud. A reply is still read with the mic muted, then the mic comes back.
                asked = bool(TRIG_MIC_ON.search(sent))
                if asked:
                    MIC_HOLD[0] = False
                time.sleep(0.7)
                try:
                    start_mic(win)
                except Exception:
                    pass
                log('mic on (asked)' if asked else 'unfinished, mic on now' if TRIG_UNFINISHED.search(sent) else 'mic on now')
            box = None
        except Exception as e:
            log('error ' + str(e))
            box = None


if __name__ == '__main__':
    if '--check' in sys.argv:
        check()
    else:
        main()
