# Design Notes

Status as of 2026-11-24: the app runs on the Mac and types letters and symbols
correctly (test 1). Unicode typing (method B) and Alt codes (method C) both fail for
Chinese. Chinese is now rewritten as bash escapes (method D), which still needs a test
on a server (test 6).

## 1. Summary

RemoteTyper runs on the local Mac and is built with AppKit. Nothing is installed
on the Windows PC or on the servers.

| Requirement | Status |
| --- | --- |
| Window floats above other apps | Done; whether it stays above UU Remote in full screen is untested |
| Types text as keystrokes | Done |
| Letters and symbols | Work when the remote input method is EN (test 1) |
| Chinese | Rewritten as bash escapes for shell commands (method D); B and C don't work |
| Knowing whether the remote is in 中 or EN | Detected from a screenshot, or set by hand (section 3.3) |

Next step: tests 5 and 6 in section 4.

The reasons behind the main choices are recorded as decision records in
[adr/](adr/README.md). This document describes how the pieces fit together.

## 2. The chain

```text
+-----------+  UU Remote  +----------------------+  VPN   +------------------+  SSH   +-------------+
| Local Mac | ----------> | home (Windows)       | -----> | JumpServer       | -----> | Linux       |
| RemoteTyper|            | Chrome, web terminal |        | web terminal     |        | servers     |
+-----------+             +----------------------+        +------------------+        +-------------+
```

RemoteTyper synthesizes key events on the Mac and sends them to the UU Remote
window. UU Remote forwards them to home, where Chrome passes them through the web
terminal to the server. Typing by hand along this chain doesn't drop characters.

## 3. Input methods

### 3.1 Three layers

| Layer | Effect | Handling |
| --- | --- | --- |
| Local Mac | A Chinese input method intercepts synthesized keys | RemoteTyper switches to an English keyboard while typing, then restores it |
| home | Confirmed: forwarded letters become pinyin candidates | Make sure it's EN before typing (section 3.3) |
| Linux terminal | No input method | Nothing to do |

Only the home layer needs attention. "Remote input method" below always means
home's input method; its 中/英 indicator is in the lower-right corner of the
Windows taskbar.

### 3.2 Typing methods

| Method | Letters | Chinese | Affected by the remote input method |
| --- | --- | --- | --- |
| A. Key codes | Yes | No | Yes, must be EN |
| B. Unicode | No | No | n/a |
| C. Option + keypad | Yes | No, each character becomes `?` | No |
| D. bash escapes | n/a | At a bash or zsh prompt only | Yes, typed with method A |
| E. PowerShell | n/a | Shown and copied in a PowerShell window, then pasted | Yes, typed with method A |

- **Method A** is the closest to real keystrokes and the default for letters and
  symbols.
- **Method B** doesn't work through UU Remote and has been removed; see
  [ADR 0002](adr/0002-no-unicode-key-events.md).
- **Method C** holds Option and types the character's code on the keypad. On home
  this becomes Alt + keypad digits. Windows keeps only the low byte of codes above
  255, so Chinese becomes `?`; see [ADR 0003](adr/0003-type-chinese-with-alt-codes.md).
  It is kept as a setting for letters and symbols.
- **Method D**, the default for Chinese, rewrites each run of Chinese as bash
  `$'\uXXXX'` escapes and types the result with method A. The server's shell turns
  the escapes back into Chinese. The main window shows the rewritten text before
  sending. See [ADR 0008](adr/0008-type-chinese-as-bash-escapes.md).
- **Method E**, for Windows programs, types a PowerShell command that rebuilds the
  text, shows it and copies it to the Windows clipboard. Type it into a PowerShell
  window on home, press Return, then paste. See
  [ADR 0010](adr/0010-type-chinese-for-windows-through-powershell.md).

### 3.3 Detecting the remote input method

RemoteTyper takes a screenshot of home's 中/英 indicator inside the UU Remote window.
Why this approach, and what else was considered, is in
[ADR 0004](adr/0004-detect-remote-input-method-from-screenshots.md).

1. **Calibrate:** press the switch key twice and find the indicator from what
   changed, keeping one reference image per state
   ([ADR 0014](adr/0014-calibrate-automatically-and-keep-the-calibration.md)).
2. **Detect:** capture the same area and compare its grayscale pixels with both
   references. The closer one wins. If neither is close, the result is "unknown".

Only the UU Remote window is captured, so RemoteTyper's own window can cover it.
The area is stored relative to the window's top-left corner and survives moving
the window. Calibrations are saved per app and window size. A new window size,
changing the remote input method, or hiding the taskbar means calibrating again.

The **Remote input** control on the main window has three settings, and the user
can change it at any time:

| Setting | Before typing |
| --- | --- |
| Auto | Detect. If 中, press the switch key once and detect again |
| EN | Type straight away |
| 中 | Press the switch key once, wait, type, and set the control back to EN |

Auto detection:

```text
capture --> EN -----------------------------------------> type
        \-> 中 --> press switch key once --> wait --> capture --> EN: type
        |                                                     \-> otherwise: stop
        \-> unknown --> stop and ask the user to choose EN or 中
```

The switch key is pressed only once; pressing it again would switch back to 中.
It defaults to Shift and the wait to 800 ms; both are in Settings.

## 4. Test plan

Test in Notepad on home first, then repeat in the web terminal. Don't test
directly at a server prompt.

| No. | Action | Expected | Result |
| --- | --- | --- | --- |
| 0 | Type "测试" by hand | Note where the candidate window appears | On home |
| 1 | Remote in EN, method A, type `Test_01 -a "x" \| ~/$` | Every character matches | Passed: an 80-character grep command matched in Notepad++ |
| 2 | Remote in 中, repeat test 1 | Do letters become candidates? | Yes |
| 3 | Method B, type "你好" | Characters match | Failed: became `a'a` |
| 4 | Method C, type "测试 abc" | Chinese and English match | Failed: each Chinese character became `?` |
| 5 | Click Calibrate with the remote in 中, then send in Auto | Finds the indicator, labels 英 and 中, the remote is back in 中; Auto switches to EN before typing | Passed on UU Remote with Microsoft Pinyin; self-test differences 0 and 35 |
| 6 | Method D at a server prompt: `echo $'\u4e2d'`, then a grep with Chinese | Prints 中; grep matches the Chinese | Pending |
| 7 | Method E in a PowerShell window on home, then paste into Notepad++ | Shows the text; the paste matches | Manual `Set-Clipboard` check passed; app command pending |

Test 4 did show that UU Remote forwards Option as Alt and forwards keypad keys; the
`?` comes from Windows, not from the forwarding. Method C still needs Num Lock on at
home: with it off, keypad digits act as arrow and Home keys, which the web terminal may
turn into control sequences.

Test 6 needs bash 4.2 or later (CentOS 7 has 4.2) or zsh, with a UTF-8 locale.

## 5. Implementation

### 5.1 Features

- A floating window by default. The top row has the target app, the remote input setting and
  "Chinese to" (Bash or PowerShell, named after the window typed into), each with a label;
  below are the text, a preview of what will
  be typed, the status and the Send button. Everything else is in a Settings popover. The Chinese method is on the main window because it changes
  with the target: bash for the JumpServer terminal, PowerShell for Windows programs.
  The dock control can pin the window to one edge of the remote **session** window so it
  follows that window; see [ADR 0015](adr/0015-dock-beside-the-remote-session-window.md).
  While docked it uses a normal window level next to the session; while undocked it
  floats again unless that is turned off in Settings.
- UU Remote is selected automatically; RemoteTyper brings it to the front to type.
- Typing method and speed are configurable; the default is 10 characters a second.
  At 20, one space was dropped in Notepad++ while its autocomplete list opened.
- Esc or Stop ends typing; it also stops when the target app loses focus. Dragging
  RemoteTyper's own window only pauses typing: after the mouse is released, the target is
  brought back to the front and typing continues.
- Return is never pressed unless enabled; otherwise text with line breaks needs a
  confirmation for that send.
- Unsupported characters are listed before anything is typed.
- **Check for Updates…** in the app menu installs signed releases from GitHub
  ([ADR 0011](adr/0011-update-from-signed-github-releases.md)).

No history or logs are kept, so customer data and passwords don't end up on disk.
Settings are saved, and so are the calibration images, cropped to the indicator.

### 5.2 Technology

| Area | Choice |
| --- | --- |
| UI | AppKit, see [ADR 0001](adr/0001-run-on-the-mac-with-appkit.md) |
| Key synthesis | `CGEvent` |
| Mac input method | Carbon `TISSelectInputSource` |
| Screenshots | ScreenCaptureKit, target window only |
| Permissions | Barlet's permission guide, see [ADR 0005](adr/0005-permission-guide-instead-of-system-prompts.md) |
| Build and signing | Swift Package Manager plus `scripts/build-app.sh`, see [ADR 0006](adr/0006-sign-with-apple-development-certificate.md) |

## 6. Risks

| Risk | Mitigation |
| --- | --- |
| Paste is blocked on purpose, for security | Get the customer's agreement before using this |
| Multi-line text runs commands | Return is off by default; check before running |
| Network lag drops or reorders keys | Lower the speed; send in smaller pieces |
| UU Remote in full screen covers the window | The window can float over full-screen apps; untested |
| Video compression adds noise to screenshots | Compare mean differences; choose by hand when unsure |

## 7. Open questions

1. Has the customer agreed to simulated keyboard input?
2. Chinese in vi on a server, where neither escapes nor paste work: pinyin with OCR of
   the candidate window. See [ADR 0008](adr/0008-type-chinese-as-bash-escapes.md).
