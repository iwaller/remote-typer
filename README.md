# RemoteTyper

RemoteTyper is a small macOS app that types text into a remote desktop window by
synthesizing keystrokes. It's meant for remote sessions where pasting is blocked:
you write or paste the text on your Mac, and RemoteTyper types it into UU Remote,
or another remote desktop app you choose, one key at a time.

It runs on macOS 15 and later. It's early (0.1.4) and has been tried against one
setup: Mac → UU Remote → a Windows PC ("home") → Chrome → a JumpServer web
terminal → Linux servers. Typing has also been checked in Citrix Viewer. See
[docs/design.md](docs/design.md) for why it works the way it does and what's still
untested.

## Installing

Download `RemoteTyper-arm64.dmg` from
[Releases](https://github.com/iwaller/remote-typer/releases), open it and drag
RemoteTyper into Applications. It needs an Apple silicon Mac.

The app isn't notarized by Apple, so the first launch is blocked. Open
**System Settings → Privacy & Security** and click **Open Anyway** next to
RemoteTyper.

To update, choose **RemoteTyper → Check for Updates…**. RemoteTyper downloads the
new version, checks its signature, replaces itself and restarts. The permissions
carry over. Coming from 0.1.0 or 0.1.1, macOS asks for them one last time: those
versions were signed differently.

## Using it

1. Check that the menu at the top left shows UU Remote (RemoteTyper picks it
   automatically when it's running), or choose the app to type into.
2. Type or paste the text.
3. Look at the remote's input method indicator (the 中/英 icon in the lower-right
   corner of the Windows taskbar) and set **Remote input** to match: EN or 中.
4. Click **Send** or press ⌘↩. RemoteTyper brings the target app to the front and
   starts typing. Press Esc, or click **Stop**, to stop.

With **中** selected, RemoteTyper presses the remote's switch key once before
typing and then flips the setting back to EN.

RemoteTyper never presses Return unless you turn on "Press Return at line breaks"
in Settings. Without it, text that contains line breaks isn't sent until you confirm
"Send with Return" for that one send, so a multi-line paste can't run commands by
accident. In an editor (a SQL editor, Notepad++), Return only starts a new line.

It also stops on its own if the target app loses focus, and it refuses to start
if the text contains characters the current settings can't type, listing them.

Use the dock control in the top row to pin RemoteTyper to the left, right, top or
bottom of the remote desktop session window. While docked it follows that window and
hides the chrome you don't need for typing; choose **Off** to put it back where it
was. Docking remembers the edge and the thickness per target app; the length along
the session window always matches the session. Settings can turn off the usual
floating window when undocked, and optionally fill an empty draft from the
clipboard when the remote session comes to the front. RemoteTyper never moves the
mouse.

## Detecting the remote input method

RemoteTyper can't ask the remote machine which input method is active, but it can
see the remote's taskbar in the remote desktop window. Once calibrated, it compares a
screenshot of the 中/英 indicator with two reference images before each send.

To calibrate, open Settings (the slider icon at the top right) and click
**Calibrate** under **Remote 中/EN**. RemoteTyper presses the switch key twice in
the remote, so the remote ends up as it was, and finds the indicator from what
changed, starting at the right end of the taskbar. If the indicator shows 中 and 英
(or A, EN), it works out which is which by itself; otherwise click the image that
shows English. If it can't find the indicator, drag a rough box around it; to pick
the area yourself, choose **Select the Indicator Area…** from the arrow next to
**Recalibrate**. If the
EN and 中 thumbnails come out the wrong way round, click **Swap**.

**Remote input** then switches to **Auto**. If the indicator is ambiguous, Auto
stops and asks you to choose EN or 中 by hand. Only the remote desktop window is
captured, so RemoteTyper's own window can sit on top of it. The calibration is
saved per app and window size, so windowed and full screen are calibrated once each.

## Typing methods

UU Remote forwards key codes, not characters, so RemoteTyper has these ways to type:

| Method | Used for | Notes |
| --- | --- | --- |
| A. Key codes | Letters and symbols (default) | Same as real keys; the remote input method must be EN |
| D. bash escapes | Chinese (default) | Rewritten as `$'\uXXXX'` and typed with method A; the server's shell turns it back into Chinese |
| E. PowerShell | Chinese in Windows programs | Typed as a PowerShell command that shows the text and copies it to the Windows clipboard; paste it where needed |
| C. Option + keypad | Optional for letters and symbols | Becomes Alt + keypad digits on Windows. Chinese comes out as `?`, so it isn't used for Chinese |

Choose **Chinese to: Bash** (method D) or **PowerShell** (method E) in the main
window's top row: Bash when typing into a Linux command line, PowerShell when typing
into a PowerShell window on Windows (not directly into Notepad or other programs). Either way, the main window shows the text that will actually
be typed. It only
works at a bash 4.2+ or zsh prompt with a UTF-8 locale; in vi or a Windows program the
escapes are typed literally. Check a server once with `echo $'\u4e2d'`.

There is no method B. Sending Unicode strings directly was tried and doesn't work
through UU Remote; every character arrives as the letter "a".

## Permissions

Accessibility is required to send keystrokes. Screen Recording is optional and only
used to detect the remote input method.

On first launch RemoteTyper opens a window explaining both. Click **Allow** and
System Settings opens with a bar on top of the permission list; drag RemoteTyper
from that bar into the list, or turn on its switch if it's already there.
RemoteTyper notices Accessibility within a second. Screen Recording only takes
effect after a restart, so after allowing it the window's button changes to
**Reopen RemoteTyper**. The window is also in the app menu under **Permissions…**.

RemoteTyper doesn't use the system's own permission prompts, which only add the
app to the list switched off and get in the way of the explanation window. On
macOS 27 the Accessibility setting is called "Device Control and Data Access".

## Building

You need Xcode 26 or later (Swift 6.2).

```sh
scripts/build-app.sh          # release build, signed, at build/RemoteTyper.app
scripts/build-app.sh debug
open build/RemoteTyper.app
```

The script signs with the "Apple Development" certificate in your keychain. Use
another identity with `CODESIGN_IDENTITY="..." scripts/build-app.sh`. A stable
identity matters: with ad-hoc signing (`-`), macOS forgets the permissions every
time you rebuild.

Tests cover the logic in `RemoteTyperCore`: key mapping, Alt codes, the typing
plan, indicator detection and update checks.

Publishing a release is described in
[docs/development.md](docs/development.md#releasing).

```sh
swift test
```

The app icon is drawn in code. To change it, edit
`Tools/make-icon/make-icon.swift` and run `Tools/make-icon/make-icon.sh`, which
writes `Resources/AppIcon.icns`.

## Layout

```
Sources/
  RemoteTyperCore/   logic with no AppKit: key map, Alt codes, typing plan, indicator detection
  RemoteTyper/       the app (AppKit): main window, settings, key synthesis, screenshots, permission guide
Tests/               tests for RemoteTyperCore
Resources/           Info.plist, app icon, UI strings (en, zh-Hans)
Tools/make-icon/     draws the app icon
Tools/update-signing/ signs release packages for the updater
docs/                design notes, test plan, development guide
AGENTS.md            guidelines for coding agents
LESSONS.md           problems already hit, with causes and fixes
```

## Known limitations

- Method C (Option + keypad) hasn't been confirmed end to end yet; see the test
  plan in [docs/design.md](docs/design.md).
- Only the US keyboard layout is mapped for method A.
- Calibration is per window size; a new window size needs calibrating once.
- No history or logs are kept, by design: the text often contains passwords.

## Credits

The permission window and the drag-into-System-Settings bar come from Barlet.
