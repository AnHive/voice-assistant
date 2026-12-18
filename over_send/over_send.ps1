# Claude desktop: auto-send when the prompt box ends with "오버" (or is just "실행"),
# then turn the mic back on once Claude's reply has finished.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public class FgWin {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct LII { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
  // milliseconds since the last keyboard or mouse input
  public static uint IdleMs() { LII l = new LII(); l.cbSize = 8; GetLastInputInfo(ref l); return (uint)Environment.TickCount - l.dwTime; }
}
"@
$AE   = [System.Windows.Automation.AutomationElement]
$Desc = [System.Windows.Automation.TreeScope]::Descendants
$PatValue  = [System.Windows.Automation.ValuePattern]::Pattern
$PatToggle = [System.Windows.Automation.TogglePattern]::Pattern
$PatInvoke = [System.Windows.Automation.InvokePattern]::Pattern
$BtnType = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
function New-BtnCond($name) {
  New-Object System.Windows.Automation.AndCondition(
    (New-Object System.Windows.Automation.PropertyCondition($AE::NameProperty, $name)), $BtnType)
}
$boxCond  = New-Object System.Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'tiptap ProseMirror')
$micCond  = New-BtnCond 'Press and hold to record'
$sendCond = New-BtnCond 'Send'
$stopCond = New-BtnCond 'Stop'

# ends with 오버, or the whole message is a short approval: 실행 / 실행해 / 실행해줘 / 응 실행
$trigOver = '(오버|우버|오바|우와|\bover)[\s\.\,\!\?]*$'   # 오버 (also misheard as 우버/오바/우와, only at the very end) or English over (any case)
# short approval: up to 8 chars before 실행 (e.g. 응, 맞아, 좋아), optional 해/해줘/해주세요
$trigRun  = '^[^\r\n]{0,8}?실행(해(줘|주세요)?)?[\s\.\,\!\?]*$'
$trigCancel = '취소[\s\.\,\!\?]*$'
# 대기 (at end) turns standby on; 대기 취소 turns it off
$trigWaitOn  = '대기[\s\.\,\!\?]*$'
$trigWaitOff = '대기\s*취소[\s\.\,\!\?]*'
$standby = $false; $keep = ''
$stableMs = 1000
# reading length: when the sent message asks for details (설명해줘, 확인해줘, 자세히, 왜, 어떻게, 방법, 하나씩 ...),
# read the whole reply; other messages get the short reading (first sentence). Settings file keys:
#   read_mode: "auto" (detail asks read all, the rest short) | "short" (only 전체 읽기 reads all) | "full" (always all)
#   short_sentences: sentences in the short reading (1 = first sentence)
#   detail_words / short_words: regex pieces; a short word (짧게, 간단히, 요약만) wins over a detail word
# voice: "읽기 자동" / "읽기 짧게" / "읽기 자세히" at the end of the box text.
$trigFull = '전체\s*읽|끝까지|다\s*읽어|모두\s*읽|전부\s*읽'   # explicit full reading (전체 읽기 kept for compatibility)
$defDetail = @('설명', '확인\s*(좀\s*)?해', '자세', '구체적', '상세', '세부', '하나씩', '하나하나', '빠짐\s*없이', '낱낱이', '차근차근',
  '풀어서', '정리해서', '더\s*(알려|말해|자세|설명|읽어|들려)', '이어서\s*(읽|말)', '계속\s*(읽어|말해)',
  '내용\s*(을|를|은|이)?\s*(말해|읽어|알려|들려)', '읽어\s*(줘|주세요|봐)', '들려\s*(줘|주세요)',
  '어떻게\s*(하|해|가능|되는|된|작동|동작|만들|쓰|사용|진행)', '왜\s*(그런|그래|안|이렇|그렇|그랬|된|되)', '이유', '방법', '절차', '과정',
  '순서', '단계', '차이', '장단점', '무슨\s*뜻', '뜻이\s*뭐', '전부\s*(말|알려)', '모두\s*(말|알려)')
$defShort = @('짧게', '간단히', '간단하게', '요약만', '한\s*줄로', '한\s*마디로', '핵심만')
# a reply that tells the user to do something themselves (직접, 눌러 주세요, 붙여 넣어 주세요 ...) is always read to the end
$defAction = @('직접\s*(해|하셔|하실|눌러|입력|붙여|올려|열어|만들|로그인|설치|확인해)', '하실\s*일', '할\s*일이\s*(있|두|세|하나)', '해\s*주셔야',
  '하셔야\s*(해요|합니다|돼요)', '(눌러|입력해|붙여\s*넣어|올려|선택해|열어|만들어|로그인해|설치해|허용해|다시\s*시작해|저장해)\s*주세요')
$readMode = 'auto'; $shortSentences = 1; $detailWords = $defDetail; $shortWords = $defShort; $actionWords = $defAction
function Test-ActionReply($body) {
  if (-not $body) { return $false }
  if ($script:readMode -eq 'full') { return $true }
  $aw = Join-Words $script:actionWords
  return [bool]($aw -and $body -match $aw)
}
$trigReadCmd = '읽기\s*(모드\s*)?(을|를)?\s*(자동|짧게|짧은|자세히|자세하게|길게|전체)\s*(으로|로)?\s*(해\s*(줘|주세요)?|바꿔\s*(줘|주세요)?)?[\s\.\,\!\?]*((오버|우버|오바|우와|over)[\s\.\,\!\?]*)?$'
function Join-Words($list) { (@($list) | Where-Object { $_ } | ForEach-Object { '(?:' + $_ + ')' }) -join '|' }
# true when the sent message asks for the details (read the whole reply)
function Test-DetailAsk($text) {
  $t = $text -replace $trigOver, ''
  if ($t -match $trigFull) { return $true }
  if ($script:readMode -eq 'full') { return $true }
  if ($script:readMode -eq 'short') { return $false }
  $sw = Join-Words $script:shortWords
  if ($sw -and $t -match $sw) { return $false }
  $dw = Join-Words $script:detailWords
  return [bool]($dw -and $t -match $dw)
}
# short reading: the first sentence (from the reply marker), or the first N sentences of the body
function Get-ShortSay($first, $body) {
  if ($script:shortSentences -le 1 -or $body -eq '') { return $first }
  $s = @([regex]::Split($body, '(?<=[\.\?\!])\s+|\r?\n') | Where-Object { $_.Trim() -ne '' })
  ($s | Select-Object -First $script:shortSentences) -join ' '
}

# pause send: when the mic is on and the box text has not grown for N seconds, send without 오버.
# settings file (shared with over_send.py): C:\Users\<you>\VoiceAssistant\over_send_settings.json
#   { "pause_send": true, "pause_seconds": 4 }
# voice: "자동 전송 꺼" / "자동 전송 켜" / "자동 전송 4초" at the end of the box text.
$cfgPath = Join-Path $env:USERPROFILE 'VoiceAssistant\over_send_settings.json'
$pauseOn = $true; $pauseMs = 4000; $cfgTime = [datetime]::MinValue
function Save-Config {
  $dir = Split-Path $cfgPath
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
  $o = [ordered]@{ pause_send = $script:pauseOn; pause_seconds = ($script:pauseMs / 1000); read_mode = $script:readMode;
    short_sentences = $script:shortSentences; detail_words = @($script:detailWords); short_words = @($script:shortWords); action_words = @($script:actionWords) }
  $json = $o | ConvertTo-Json -Depth 3
  [IO.File]::WriteAllText($cfgPath, $json, (New-Object Text.UTF8Encoding($false)))
  $script:cfgTime = (Get-Item $cfgPath).LastWriteTime
}
function Read-Config {
  try {
    if (-not (Test-Path $cfgPath)) { Save-Config; return }
    $t = (Get-Item $cfgPath).LastWriteTime
    if ($t -eq $script:cfgTime) { return }
    $script:cfgTime = $t
    $c = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -ne $c.pause_send) { $script:pauseOn = [bool]$c.pause_send }
    if ($c.pause_seconds -and [double]$c.pause_seconds -ge 1 -and [double]$c.pause_seconds -le 30) { $script:pauseMs = [int]([double]$c.pause_seconds * 1000) }
    if ($c.read_mode -in @('auto', 'short', 'full')) { $script:readMode = [string]$c.read_mode }
    if ($c.short_sentences -and [int]$c.short_sentences -ge 1 -and [int]$c.short_sentences -le 10) { $script:shortSentences = [int]$c.short_sentences }
    foreach ($k in 'detail_words', 'short_words', 'action_words') {
      if ($null -ne $c.$k) {
        # keep only pieces that are valid regex
        $ok = @(@($c.$k) | Where-Object { $p = $_; try { [void][regex]::new([string]$p); $true } catch { Write-Log ('bad ' + $k + ': ' + $p); $false } })
        if ($k -eq 'detail_words') { $script:detailWords = $ok } elseif ($k -eq 'short_words') { $script:shortWords = $ok } else { $script:actionWords = $ok }
      }
    }
    Write-Log ('settings pause_send=' + $script:pauseOn + ' pause_ms=' + $script:pauseMs + ' read_mode=' + $script:readMode + ' short_sentences=' + $script:shortSentences + ' detail_words=' + @($script:detailWords).Count)
    # add the reading keys to an older settings file so they can be edited there
    if ($null -eq $c.read_mode -or $null -eq $c.detail_words -or $null -eq $c.action_words) { Save-Config }
  } catch { Write-Log ('settings error ' + $_.Exception.Message) }
}
$trigPauseCmd = '자동\s*전송\s*(켜|꺼|끄|(\d+(\.\d+)?|한|두|세|네|다섯|여섯|일|이|삼|사|오|육|칠|팔|구|십)\s*초)(줘|주세요|기)?[\s\.\,\!\?]*((오버|우버|오바|우와|over)[\s\.\,\!\?]*)?$'
$numWords = @{ '한'=1; '두'=2; '세'=3; '네'=4; '다섯'=5; '여섯'=6; '일'=1; '이'=2; '삼'=3; '사'=4; '오'=5; '육'=6; '칠'=7; '팔'=8; '구'=9; '십'=10 }
$lastSpoke = Get-Date
# a sent message asking to turn the mic off: keep it off after the reply
$trigMicOff = '마이크\s*(을|를)?\s*(꺼\s*(줘|주세요)?|끄(고|기|자)|중지|정지|멈춰|그만)(?![지졌져진])'
$trigMicOn = '마이크\s*(을|를)?\s*(다시\s*)?(켜|키어|켜\s*줘|켜\s*주세요|올려)'
# sent text that stops mid-sentence (pause send on 그리고, 그런데, a particle or a comma): Claude may stay silent,
# so turn the mic back on right away instead of waiting for a reply
$trigUnfinished = '(그리고|그래서|그런데|근데|하지만|그러니까|그러면|그럼|또는|및|와|과|을|를|에|에서|에게|한테|하고|랑|이랑|은|는|의|로|으로|도|면|고|서|며|는데|인데|,|…)[\s\.\,…]*$'
$micHold = $false   # the user asked for the mic off: never turn it on until asked or turned on by hand
$lastInputAt = Get-Date   # last keyboard/mouse input; text that grows with no input around it came from dictation

$log = Join-Path $env:TEMP 'over_send.log'
function Write-Log($m) { Add-Content -Path $log -Value ((Get-Date -Format 'HH:mm:ss.fff') + ' ' + $m) -Encoding UTF8 }
function Get-Tail($s) { if ($s.Length -gt 12) { $s.Substring($s.Length - 12) } else { $s } }
function Get-BoxText($b) { ([string]$b.GetCurrentPattern($PatValue).Current.Value).Trim() }

# keys go to the foreground window, so focus the box first and check that Claude really came to the front;
# never type into another app when Claude is behind it
function Send-BoxKeys($b, $keys) {
  try { $b.SetFocus() } catch {}
  Start-Sleep -Milliseconds 120
  $fh = [FgWin]::GetForegroundWindow(); $fp = 0; [void][FgWin]::GetWindowThreadProcessId($fh, [ref]$fp)
  $pp = Get-Process -Id $fp -ErrorAction SilentlyContinue
  if (-not $pp -or $pp.ProcessName -ne 'Claude') { Write-Log 'keys skipped (Claude not in front)'; return $false }
  [System.Windows.Forms.SendKeys]::SendWait($keys); $true
}
function Set-BoxText($b, $text) {
  try { $b.GetCurrentPattern($PatValue).SetValue($text) } catch {}
  Start-Sleep -Milliseconds 150
  if ((Get-BoxText $b) -eq $text.Trim()) { return }
  # fallback: select all and paste through the clipboard
  $old = $null; try { $old = [System.Windows.Forms.Clipboard]::GetText() } catch {}
  if ($text -eq '') { [void](Send-BoxKeys $b '^a{DELETE}') }
  else { [System.Windows.Forms.Clipboard]::SetText($text); [void](Send-BoxKeys $b '^a^v') }
  Start-Sleep -Milliseconds 150
  if ($old) { try { [System.Windows.Forms.Clipboard]::SetText($old) } catch {} }
}

# full text of the latest Claude reply (all paragraphs shown on screen)
$TxtType = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
$Walker  = [System.Windows.Automation.TreeWalker]::ControlViewWalker
function Get-LastReplyBody($w) {
  $r = @($w.FindAll($Desc, $BtnType) | Where-Object { $_.Current.Name -like 'Show message actions for Claude responded*' })
  if ($r.Count -eq 0) { return '' }
  $grp = $Walker.GetParent($r[-1])
  $parts = @($grp.FindAll($Desc, $TxtType) | ForEach-Object { $_.Current.Name } | Where-Object {
    $_ -and $_.Trim() -ne '' -and $_ -notlike 'Thread details*' -and $_ -notlike 'Claude responded:*' -and
    $_ -ne 'now' -and $_ -notmatch '^\d+\s*(m|min|h|hr)' -and
    $_ -notmatch '^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),' })
  ($parts -join "`n").Trim()
}

function Get-LastReply($w) {
  $r = @($w.FindAll($Desc, $BtnType) | Where-Object { $_.Current.Name -like 'Show message actions for Claude responded*' })
  if ($r.Count -gt 0) { $r[-1].Current.Name } else { '' }
}

Add-Type -AssemblyName System.Speech
$tts = New-Object System.Speech.Synthesis.SpeechSynthesizer
try { $tts.SelectVoice('Microsoft Heami Desktop') } catch {}
$tts.Rate = 1

# Claude replies: each one has a hidden text "Claude responded: <first sentence>" inside its message group
function Get-ReplyMarkers($w) {
  @($w.FindAll($Desc, $TxtType) | Where-Object { $_.Current.Name -like 'Claude responded:*' })
}
function Get-ReplyBodyOf($marker) {
  $grp = $Walker.GetParent($marker)
  $parts = @($grp.FindAll($Desc, $TxtType) | ForEach-Object { $_.Current.Name } | Where-Object {
    $_ -and $_.Trim() -ne '' -and $_ -notlike 'Claude responded:*' -and $_ -notlike 'Thread details*' -and
    $_ -ne 'now' -and $_ -ne 'You' -and $_ -notmatch '^\d+\s*(m|min|h|hr)( ago)?$' -and
    $_ -notmatch '^(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday),' })
  ($parts -join "`n").Trim()
}
# Claude window: the foreground one if Claude is in front, else Claude's main window
function Get-ClaudeWindow {
  $fh = [FgWin]::GetForegroundWindow(); $fp = 0; [void][FgWin]::GetWindowThreadProcessId($fh, [ref]$fp)
  $pp = Get-Process -Id $fp -ErrorAction SilentlyContinue
  if ($pp -and $pp.ProcessName -eq 'Claude') { return $AE::FromHandle($fh) }
  $cp = Get-Process -Name Claude -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1
  if ($cp) { return $AE::FromHandle($cp.MainWindowHandle) }
  $null
}
function Get-Mic($w) { $m = $w.FindFirst($Desc, $micCond); if ($m) { $m.GetCurrentPattern($PatToggle) } else { $null } }
# while dictating, the app (2026-12-11 layout) shows a "Stop dictation" button instead of the mic button
$stopDictCond = New-BtnCond 'Stop dictation'
function Test-MicOn($w) {
  try {
    if ($w.FindFirst($Desc, $stopDictCond)) { return $true }
    $mt = Get-Mic $w
    return ($mt -and [string]$mt.Current.ToggleState -eq 'On')
  } catch { return $false }
}
function Stop-Mic($w) {
  $sd = $w.FindFirst($Desc, $stopDictCond)
  # "Stop dictation" is the same toggle button as the mic, renamed while on (it has no Invoke pattern)
  if ($sd) { $sd.GetCurrentPattern($PatToggle).Toggle(); Start-Sleep -Milliseconds 300; return $true }
  $mt = Get-Mic $w
  if ($mt -and [string]$mt.Current.ToggleState -eq 'On') { $mt.Toggle(); return $true }
  $false
}
# 2026-12-18: turn the mic on and check that it really came on; try again up to 3 times.
# The app sometimes ignores a toggle sent right after reading aloud, and failures used to be silent.
function Start-Mic($w) {
  if ($script:micHold) { return $false }
  for ($i = 0; $i -lt 3; $i++) {
    if (Test-MicOn $w) { if ($i -gt 0) { Write-Log ('mic on (try ' + ($i + 1) + ')') }; return $true }
    $m = $null
    try { $m = $w.FindFirst($Desc, $micCond) } catch {}
    if (-not $m) { Write-Log 'mic button not found' }
    else {
      try { $m.GetCurrentPattern($PatToggle).Toggle(); Write-Log 'mic toggled' }
      catch {
        $e1 = $_.Exception.Message
        # the button may only offer Invoke in a newer app layout
        try { $m.GetCurrentPattern($PatInvoke).Invoke(); Write-Log 'mic invoked' }
        catch { Write-Log ('mic toggle error ' + $e1 + ' / ' + $_.Exception.Message) }
      }
    }
    Start-Sleep -Milliseconds 600
  }
  $ok = Test-MicOn $w
  Write-Log $(if ($ok) { 'mic on' } else { 'mic on failed after 3 tries' })
  return $ok
}
# read a reply aloud; mute the mic while speaking so the voice is not typed into the box.
# after a message sent by voice, turn the mic on when the reading is done.
function Invoke-SpeakReply($w, $text) {
  $text = $text -replace '[\*#`_>\|]', ' '
  $wasOn = $false
  try { $wasOn = Stop-Mic $w } catch {}
  if ($text.Trim() -ne '') {
    try { $tts.Speak($text); Write-Log 'spoke reply' } catch { Write-Log ('tts error ' + $_.Exception.Message) }
  }
  # keep micAfter: a later reply in the same turn (or the result after a quick first answer) must also
  # turn the mic back on after it is read. It ends when the voice send is older than $micWaitS.
  try {
    if ($script:micAfter -or $wasOn) { Start-Sleep -Milliseconds 300; [void](Start-Mic $w) }
  } catch { Write-Log ('mic on error ' + $_.Exception.Message) }
  $script:lastSpoke = Get-Date
}
function Update-ReplyState($w) {
  $n = @(Get-ReplyMarkers $w | ForEach-Object { $_.Current.Name })
  $script:prevCount = $n.Count
  $script:prevLast = if ($n.Count -gt 0) { $n[-1] } else { '' }
}

# only one copy: a second over_send.ps1, or the Python version running, would send every message twice
$mtx = New-Object System.Threading.Mutex($false, 'Local\over_send_ps1')
if (-not $mtx.WaitOne(0)) { Write-Log 'already running, exit'; exit }
$py = Get-CimInstance Win32_Process -Filter "Name like 'python%'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'over_send\.py' }
if ($py) { Write-Log 'refused: over_send.py running'; exit }
Write-Log 'started'
Read-Config
$box = $null; $boxWin = [IntPtr]::Zero; $lastClaudeH = [IntPtr]::Zero
$last = ''; $since = Get-Date; $sent = ''
$prevCount = -1; $prevLast = ''; $tick = 0; $prevNames = @()
$micAfter = $false; $sentAt = Get-Date; $readFull = $false
# 2026-12-18: after a voice send, every reply read aloud within this many seconds turns the mic back on.
# (It used to be dropped after 60 s with no reply, so a reply to a long task left the mic off: the app's
# dictation stops by itself after a quiet minute, and nothing turned it on again after reading.)
$micWaitS = 900; $nudged = $false

while ($true) {
  Start-Sleep -Milliseconds 200
  # every second: read any new Claude reply (sent by voice, by hand, or arriving late), even in the background
  $tick++
  if ($tick % 25 -eq 0) { Read-Config }
  if ($tick % 5 -eq 0) {
    try {
      $cw = Get-ClaudeWindow
      if ($cw) {
        $marks = @(Get-ReplyMarkers $cw)
        $names = @($marks | ForEach-Object { $_.Current.Name })
        # new reply = the last reply changed while the previous last one is still on screen
        # (the app drops and re-adds old messages while scrolling, so counts alone are not reliable)
        $isNew = $false
        if ($names.Count -gt 0 -and $prevCount -ge 0) {
          $prevOcc = @($prevNames | Where-Object { $_ -eq $prevLast }).Count
          $nowOcc  = @($names | Where-Object { $_ -eq $prevLast }).Count
          if ($prevCount -eq 0) { $isNew = $true }
          elseif ($names[-1] -ne $prevLast -and $nowOcc -gt 0) { $isNew = $true }
          elseif ($names[-1] -eq $prevLast -and $nowOcc -gt $prevOcc -and $names.Count -gt 1 -and $names[-2] -eq $prevLast) { $isNew = $true }
        }
        if ($isNew) {
          Write-Log 'new reply'
          # wait until the reply stops changing (a long detailed answer may stream for longer)
          $body = Get-ReplyBodyOf $marks[-1]
          $waitN = if ($readFull) { 60 } else { 20 }
          for ($j = 0; $j -lt $waitN; $j++) {
            Start-Sleep -Milliseconds 400
            $marks = @(Get-ReplyMarkers $cw)
            $b2 = Get-ReplyBodyOf $marks[-1]
            if ($b2 -eq $body) { break }
            $body = $b2
          }
          $say = Get-ShortSay ($marks[-1].Current.Name -replace '^Claude responded:\s*', '') $body
          if (-not $readFull -and (Test-ActionReply $body)) { $readFull = $true; Write-Log 'reply asks the user to act' }
          if ($readFull -and $body -ne '') { $say = $body; Write-Log ('reading full reply (' + $body.Length + ' chars)') }
          else { Write-Log 'reading short reply' }
          $readFull = $false
          Invoke-SpeakReply $cw $say
          $box = $null   # the prompt box element may have been replaced while reading: find it again
          $names = @(Get-ReplyMarkers $cw | ForEach-Object { $_.Current.Name })
        }
        if ($names.Count -ne $prevCount) { Write-Log ('watch replies ' + $prevCount + ' -> ' + $names.Count) }
        $prevCount = $names.Count; $script:prevNames = $names
        $prevLast = if ($names.Count -gt 0) { $names[-1] } else { '' }
      }
      # no reply within 2 minutes after a voice send: turn the mic back on anyway
      # no reply within 60 s: stop waiting (the mic was already turned on after sending; dictation may have
      # stopped by itself after 1 min of silence, so turn it on only if it is off)
      if ($micAfter -and -not $nudged -and ((Get-Date) - $sentAt).TotalSeconds -gt 60 -and $cw) {
        $nudged = $true; Write-Log 'no reply in 60 s, still waiting'
        try { [void](Start-Mic $cw) } catch { Write-Log ('mic on error ' + $_.Exception.Message) }
      }
      if ($micAfter -and ((Get-Date) - $sentAt).TotalSeconds -gt $micWaitS) { $micAfter = $false; Write-Log 'voice send window over' }
      # mic turned on by hand after 마이크 꺼: stop holding it off
      if ($micHold -and $cw -and ($tick % 25 -eq 0) -and (Test-MicOn $cw)) { $micHold = $false; Write-Log 'mic hold off (mic on by hand)' }
    } catch { Write-Log ('watch error ' + $_.Exception.Message) }
  }
  try {
    $h = [FgWin]::GetForegroundWindow()
    $fpid = 0; [void][FgWin]::GetWindowThreadProcessId($h, [ref]$fpid)
    $p = Get-Process -Id $fpid -ErrorAction Stop
    # keep watching the Claude window even when another window is in front: the app's dictation keeps typing
    # into its box after the focus moves away, and the Send button works without focus
    $isFg = ($p.ProcessName -eq 'Claude')
    if ($isFg) { $lastClaudeH = $h }
    elseif ($lastClaudeH -and [FgWin]::IsWindow($lastClaudeH)) { $h = $lastClaudeH }
    else { continue }

    if (-not $box -or $boxWin -ne $h) {
      $win = $AE::FromHandle($h)
      $box = $win.FindFirst($Desc, $boxCond)
      $boxWin = $h
      if (-not $box) { continue }
    }

    $val = Get-BoxText $box
    if ($val -ne $last) {
      $last = $val; $since = Get-Date
      $lastInputAt = $since.AddMilliseconds(-[double][FgWin]::IdleMs())
      if ($val -ne '') { Write-Log ('text ...' + (Get-Tail $val)) }
      continue
    }
    if ($val -eq '' -or $val -eq $sent) { continue }
    $stableFor = ((Get-Date) - $since).TotalMilliseconds

    # 대기 mode: ignore everything said until "대기 취소"
    if ($standby) {
      $rest = if ($val.StartsWith($keep)) { $val.Substring($keep.Length) } else { $val }
      $m = [regex]::Match($rest, $trigWaitOff)
      if ($m.Success) {
        $standby = $false
        $newText = ($keep + ' ' + $rest.Substring($m.Index + $m.Length)).Trim()
        Set-BoxText $box $newText
        Write-Log 'standby off'
        try { $tts.Speak('받아쓰기를 다시 시작합니다.') } catch {}
        Start-Sleep -Milliseconds 1500       # let any echo of the voice reach the box
        Set-BoxText $box $newText
        $last = ''
      } elseif ($stableFor -ge 800 -and $val -ne $keep) {
        Set-BoxText $box $keep
        $last = ''
      }
      continue
    }
    if ($val -match $trigWaitOn -and $stableFor -ge 500) {
      $keep = ($val -replace $trigWaitOn, '').Trim()
      $standby = $true
      Set-BoxText $box $keep
      Write-Log 'standby on'
      try { $tts.Speak('대기 모드입니다.') } catch {}
      $last = ''
      continue
    }

    # 취소: clear the box, keep listening
    if ($val -match $trigCancel -and ((Get-Date) - $since).TotalMilliseconds -ge $stableMs) {
      try { $box.GetCurrentPattern($PatValue).SetValue('') } catch {}
      Start-Sleep -Milliseconds 200
      if ((Get-BoxText $box) -ne '') {
        [void](Send-BoxKeys $box '^a{DELETE}')
        Start-Sleep -Milliseconds 200
      }
      if ((Get-BoxText $box) -eq '') { Write-Log 'cancel cleared' } else { Write-Log 'cancel failed'; $sent = $val }
      $last = ''
      continue
    }

    # 자동 전송 켜 / 꺼 / N초: change the pause-send setting by voice
    $m = [regex]::Match($val, $trigPauseCmd)
    if ($m.Success -and $stableFor -ge $stableMs) {
      $arg = $m.Groups[1].Value; $say = ''
      if ($arg -eq '켜') { $pauseOn = $true; $say = '자동 전송을 켰습니다.' }
      elseif ($arg -match '^(꺼|끄)$') { $pauseOn = $false; $say = '자동 전송을 껐습니다. 오버라고 말하면 보냅니다.' }
      else {
        $n = $m.Groups[2].Value
        $sec = if ($numWords.ContainsKey($n)) { [double]$numWords[$n] } else { [double]::Parse($n, [Globalization.CultureInfo]::InvariantCulture) }
        if ($sec -lt 1) { $sec = 1 }; if ($sec -gt 30) { $sec = 30 }
        $pauseMs = [int]($sec * 1000); $pauseOn = $true; $say = ('자동 전송 대기 시간을 ' + $sec + '초로 바꿨습니다.')
      }
      Save-Config
      Write-Log ('settings by voice pause_send=' + $pauseOn + ' pause_ms=' + $pauseMs)
      Set-BoxText $box ($val.Substring(0, $m.Index).Trim())
      $cwm = $AE::FromHandle($h); $micWas = $false
      try { $micWas = Stop-Mic $cwm } catch {}
      try { $tts.Speak($say) } catch {}
      if ($micWas) { try { [void](Start-Mic $cwm) } catch {} }
      $lastSpoke = Get-Date; $last = ''
      continue
    }

    # 읽기 자동 / 짧게 / 자세히: change the reading length by voice
    $m = [regex]::Match($val, $trigReadCmd)
    if ($m.Success -and $stableFor -ge $stableMs) {
      $arg = $m.Groups[3].Value
      if ($arg -eq '자동') { $readMode = 'auto'; $say = '읽기를 자동으로 바꿨습니다. 설명이나 확인을 부탁하시면 끝까지 읽고, 나머지는 짧게 읽습니다.' }
      elseif ($arg -match '^짧') { $readMode = 'short'; $say = '읽기를 짧게 바꿨습니다. 전체 읽기라고 하시면 끝까지 읽습니다.' }
      else { $readMode = 'full'; $say = '읽기를 자세히로 바꿨습니다. 답을 항상 끝까지 읽습니다.' }
      Save-Config
      Write-Log ('settings by voice read_mode=' + $readMode)
      Set-BoxText $box ($val.Substring(0, $m.Index).Trim())
      $cwm = $AE::FromHandle($h); $micWas = $false
      try { $micWas = Stop-Mic $cwm } catch {}
      try { $tts.Speak($say) } catch {}
      if ($micWas) { try { [void](Start-Mic $cwm) } catch {} }
      $lastSpoke = Get-Date; $last = ''
      continue
    }

    # send now on 오버 (or misheard 우버/오바/우와/over) or a short 실행 approval, after 1 s of no change
    $why = ''
    if (($val -match $trigOver) -or ($val -match $trigRun)) {
      if ($stableFor -lt $stableMs) { continue }
      $why = 'trigger'
    } else {
      # pause send: no 오버, but the text stopped growing while dictating.
      # not while a voice-sent message is still waiting for its reply, nor right after reading aloud.
      if (-not $pauseOn -or $stableFor -lt $pauseMs) { continue }
      if (((Get-Date) - $lastSpoke).TotalMilliseconds -lt $pauseMs) { continue }
      if ($val.Length -lt 2) { continue }
      # dictating: mic shows on, or no keyboard/mouse input for 1.5 s before the last change (typing would be)
      if ((($since - $lastInputAt).TotalMilliseconds -lt 1500) -and -not (Test-MicOn $AE::FromHandle($h))) { continue }
      $why = 'pause'
    }
    Write-Log ('send by ' + $why)

    # send: press the Send button, fall back to Enter
    $win = $AE::FromHandle($h)
    $sendBtn = $win.FindFirst($Desc, $sendCond)
    if ($sendBtn) { $sendBtn.GetCurrentPattern($PatInvoke).Invoke(); Write-Log 'send button' }
    elseif (Send-BoxKeys $box '{ENTER}') { Write-Log 'enter key' }
    else { Write-Log 'no send button'; continue }
    $sent = $val
    Start-Sleep -Milliseconds 800
    $after = ''
    try { $after = Get-BoxText ($win.FindFirst($Desc, $boxCond)) } catch {}
    if ($after -ne '') {
      Write-Log 'still in box, trying Enter'
      [void](Send-BoxKeys $box '{ENTER}')
      Start-Sleep -Milliseconds 800
      try { $after = Get-BoxText ($win.FindFirst($Desc, $boxCond)) } catch {}
      if ($after -ne '') { Write-Log 'send failed'; $box = $null; continue }
    }
    Write-Log 'sent ok'

    # the reply watcher above reads Claude's answer and turns the mic back on afterwards
    $micAfter = $true; $sentAt = Get-Date; $readFull = Test-DetailAsk $sent; $nudged = $false
    Write-Log ($(if ($readFull) { 'detail ask: will read the whole reply' } else { 'normal ask: short reading' }))
    if ($sent -match $trigMicOff) {
      $micAfter = $false; $micHold = $true
      try { [void](Stop-Mic $win) } catch {}
      Write-Log 'mic off (asked), held off'
    } elseif ($sent -match $trigMicOn) {
      $micHold = $false
      Start-Sleep -Milliseconds 700
      try { [void](Start-Mic $win) } catch {}
      Write-Log 'mic on (asked)'
    } else {
      # listen again right away, finished or not: Claude may stay silent (unfinished text) or answer
      # with a card that is not read aloud. A reply is still read with the mic muted, then the mic comes back.
      Start-Sleep -Milliseconds 700
      try { [void](Start-Mic $win) } catch {}
      Write-Log ($(if ($sent -match $trigUnfinished) { 'unfinished, mic on now' } else { 'mic on now' }))
    }
    $box = $null
  } catch {
    Write-Log ('error ' + $_.Exception.Message)
    $box = $null
  }
}
