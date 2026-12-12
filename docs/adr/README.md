# Architecture Decision Records

Each file records one decision: the problem, the options considered, what was chosen
and what it costs. The format is [MADR](https://adr.github.io/madr/).

| No. | Decision | Status |
| --- | --- | --- |
| [0001](0001-run-on-the-mac-with-appkit.md) | Run on the Mac, built with AppKit | Accepted |
| [0002](0002-no-unicode-key-events.md) | Don't type with Unicode key events | Accepted |
| [0003](0003-type-chinese-with-alt-codes.md) | Type Chinese with Alt codes | Superseded by 0008 |
| [0004](0004-detect-remote-input-method-from-screenshots.md) | Detect the remote input method from screenshots, with a manual override | Accepted; calibration superseded by 0014 |
| [0005](0005-permission-guide-instead-of-system-prompts.md) | Guide permissions with Barlet's window, not system prompts | Accepted |
| [0006](0006-sign-with-apple-development-certificate.md) | Sign with the Apple Development certificate | Accepted |
| [0007](0007-official-swift-tooling-for-code-quality.md) | Use Apple's own tooling for code quality | Accepted |
| [0008](0008-type-chinese-as-bash-escapes.md) | Type Chinese as bash escapes | Accepted |
| [0009](0009-keep-the-compact-single-window-layout.md) | Keep the compact single-window layout | Accepted |
| [0010](0010-type-chinese-for-windows-through-powershell.md) | Type Chinese for Windows programs through PowerShell | Accepted |
| [0011](0011-update-from-signed-github-releases.md) | Update from signed GitHub releases | Accepted; signing superseded by 0012 |
| [0012](0012-sign-releases-with-a-self-signed-certificate.md) | Sign releases with a self-signed certificate | Accepted |
| [0013](0013-run-checks-through-the-harness-makefile.md) | Run checks through the harness Makefile | Accepted |
| [0014](0014-calibrate-automatically-and-keep-the-calibration.md) | Calibrate automatically and keep the calibration | Accepted |
| [0015](0015-dock-beside-the-remote-session-window.md) | Dock beside the remote session window | Accepted |

## Writing a new record

Copy the outline below into `NNNN-short-title.md` with the next number, and add a row
to the table. Don't rewrite an accepted record when a decision changes: write a new
one, and set the old one's status to "Superseded by NNNN".

```markdown
# NNNN. Title

- Status: Proposed | Accepted | Superseded by NNNN
- Date: YYYY-MM-DD

## Context and Problem Statement
## Considered Options
## Decision Outcome
### Consequences
## Pros and Cons of the Options
## More Information
```
