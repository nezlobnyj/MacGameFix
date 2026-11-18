# Game fan ramping

The existing fan helper can ramp to 100% for selected Windows games started
normally through CrossOver or NotProton. **Improvements → Fans → Select Games…**
opens a native SwiftUI selection dialog. No temperature monitoring, fan curve,
or speed-percentage setting is added.

## CrossOver and executable-path opt-in

The console user's persistent selection file is:

```text
~/Library/Application Support/MacGameFix/fan-games.conf
```

The dialog lists games with identified executables. Check games, then Save;
choices persist across launches. **Add Executable…** opens a native file picker
for games whose actual .exe is not identified. Cancel leaves selections unchanged.
The dialog edits the same text file, which can also be edited manually.

Put one absolute macOS filesystem path to an actual Windows game executable on
each line. Do not quote paths containing spaces. Blank lines and lines starting
with `#` are ignored. For example:

```text
# Real game executables, not shortcut .app files or Windows launchers.
/Users/your-name/Library/Application Support/CrossOver/Bottles/Your Game/drive_c/Games/Your Game/Game.exe
```

Add a game once; the choice persists across launches. Remove its line to opt out.
The file is re-read while the helper runs, so no application or daemon restart
is required. Do not edit it while concurrently changing bottles in CrossOver.
The file must be a regular file owned by the logged-in user, at most 64 KiB;
up to 128 executable paths are accepted. Symlinks to the selection file are not
followed. Symlinks in executable paths are resolved to their exact target.

Selection applies to that executable regardless of whether MacGameFix is open,
or which shortcut launched it. Starting CrossOver, a bottle, Steam, or a shell
without the actual selected executable does not start the ramp. The same exe
filename in a different bottle is not a match.

If a shortcut starts a bootstrap which then runs a separate shipping executable,
list the **shipping executable**, not the bootstrap. This does not recursively
scan directories or add additional executables to the game library.

## Existing NotProton opt-in

`MGF_FANS=max` before `%command%` continues to opt a NotProton launch in. The
helper retains its checks for a `compatibilitytools.d` launcher,
`waitforexitandrun`, and the matching last launch-log entry containing the exact
`MGF_FANS=max` word. It also requires a real Windows game process descended from
that launcher, with a mapped executable in that game's directory. The launcher
shell alone never keeps fan control active.

A real shipping child inherits that verified opt-in within the same game folder.
It supersedes a still-running bootstrap for the lifetime of that bootstrap PID.
Recognized Wine services and common launchers/crash reporters are excluded.
The executable-path file is also available for NotProton games where a custom
launcher/handoff does not meet those checks.

## Runtime behavior

- Resolve a Windows PE image actually mapped into a live Wine process. The Wine
  loader's native path or its renamed `Game.exe` link is not sufficient by itself.
- Cache the image mapping and verify it again with PID and birth timestamp. A
  recycled PID, zombie, or changed image does not inherit an old opt-in.
- Reconcile live processes approximately once per second. Exit, crash, and forced
  termination have the same result: restore automatic control when no opted-in
  executable remains. Multiple selected games share one ramp, with no reset when
  an additional game starts. Removing a path cancels that path's request; a
  NotProton launch with its own `MGF_FANS=max` request still qualifies separately.
- Ramp each fan from measured RPM (or its reported minimum) to its own maximum
  in half-second steps over ten seconds after forced mode is accepted. Do not
  request less than the current measured speed during that ramp. Hardware spin-up
  and SMC unlock time may add delay; this is a ramp in requested RPM.
- If the last game exits during the ramp, cancel it and restore automatic mode.
- Retain an ownership marker before the first manual write, including partial
  failures. Restore automatic mode on control failure or normal daemon shutdown;
  retry failed restoration. On daemon restart, recover recorded manual control
  before considering currently running games. SIGKILL cannot execute cleanup;
  restoration then depends on launchd restarting the helper successfully.

Only mapped, readable PE executables with matching Wine process names qualify.
If macOS/Wine/FEX prevents verification of the mapping, the helper does not fall
back to treating a shell as the game. Unusual launchers and unsupported mapping
layouts may therefore need further compatibility work.

## Deployment and validation

The helper version is now 2. Rebuilding bundles the new helper but does not
replace an already installed privileged copy. Use the existing **Improvements →
Fans → Update…** action to install the bundled helper, or enable Fans if absent.
Installing/updating is the existing administrator-authorized operation.

Compilation is checked without running the helper against the SMC. No gameplay,
fan-speed experiment, or test suite was run for this change. Runtime behavior on
the actual CrossOver/NotProton engine must still be verified before claiming
hardware validation.

The broader, deferred design is [adaptive-game-fans.txt](../designs/adaptive-game-fans.txt).
