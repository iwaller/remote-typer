# 0015. Dock beside the remote session window

- Status: Accepted
- Date: 2026-12-08

## Context and Problem Statement

RemoteTyper floats over the remote desktop so the user can type into UU Remote
without hunting for the window. That works when the window stays put. When the
remote window is dragged, resized, or covered, the floating window stays where it
was, and the user has to move it by hand. Can RemoteTyper sit flush against the
remote session and follow it, without covering the remote picture?

## Considered Options

1. Keep a floating window only; the user places it by hand
2. Dock beside the remote session window (left, right, top or bottom), follow it,
   and fall back to the floating layout when docking is off
3. Embed RemoteTyper inside the remote app somehow

## Decision Outcome

Chosen option: **2**.

- Docking attaches to the remote **session** window, not the remote app's home or
  shell window. UU Remote's home window has a toolbar or split group; the session
  window does not. If only the home window is open, RemoteTyper does not dock.
- Each target app remembers its edge and, separately, the side size and the bar
  size. An unused orientation uses a fitting size: side = min width and the
  session height; bar = the session width and min height.
- While docked, the window uses a normal window level and stays immediately above
  the session window so other apps can't sit in the gap. Traffic lights are
  hidden; the chrome shrinks to the dock control, remote input mode, Chinese
  method, the editor and Send.
- While undocked, the window keeps floating by default
  (`.floating` with `.canJoinAllSpaces` and `.fullScreenAuxiliary`), matching the
  previous layout. A setting turns that off when the user doesn't want it always
  on top.
- RemoteTyper never moves or clicks the mouse. Docking only remembers thickness
  (side width or bar height); the length along the session always follows the
  session window. Status stays visible in every dock layout. After sending, or
  when the docked window becomes key, focus returns to RemoteTyper's text field
  so keystrokes do not keep going to the remote app.
- Filling the empty draft from the clipboard when the session appears is opt-in
  and never replaces text already in the field.
- A 200 ms timer follows the session while docked and reuses one
  `sessionWindow` lookup per tick.

### Consequences

- Good: the typing UI stays next to the remote picture while the remote window
  moves, and undocked use still floats the way it did before.
- Good: per-app memory restores the last edge and size after a relaunch.
- Bad: docking polls the window list while attached; AXObserver would be lighter
  but needs more wiring per target app.
- Bad: distinguishing session from shell depends on Accessibility roles; an
  unknown remote app falls back to its frontmost sizable window.

## Pros and Cons of the Options

### 1. Floating only

- Good: simplest; already shipped.
- Bad: the user keeps repositioning the window whenever the remote moves.

### 2. Dock beside the session

- Good: follows the remote; undocked behavior can stay floating.
- Bad: needs session detection, follow logic and extra settings.

### 3. Embed in the remote app

- Good: one window to manage.
- Bad: not possible for third-party remote clients without their cooperation.
