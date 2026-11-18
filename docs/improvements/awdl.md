# AWDL suppression

The Improvements tab has one persistent Boolean, `suppressAWDL`, default OFF.

| Suppress AWDL | Game Mode integration | Result |
| --- | --- | --- |
| OFF | Either | Release MacGameFix suppression; allow normal macOS AWDL behavior. |
| ON | ON | Suppress only when the read-only macOS Game Mode probe reports actual On. |
| ON | OFF | Suppress system-wide while MacGameFix is running. |

Unknown/unavailable Game Mode releases suppression. Automatic/Forced policy, fullscreen, app category and Gaming Focus are not treated as actual activity. The integration switch selects context; exclusions do not change the system-wide actual Game Mode signal.

The existing agent (not a new menu item) and, if needed, the main window renew requests every three seconds. Closing the window leaves the existing agent responsible. Disabling that agent means the window must remain running. Stopping both releases suppression within 12 seconds, including in system-wide mode. The preference survives restarts; suppression itself is deliberately leased, not a persistent network-off setting.

## Privileged boundary

`app/awdl/mgf-awdl.m` is a standalone launchd service installed only after administrator authorization. It uses a root-owned Unix socket in `/var/run`. Kernel-supplied peer audit tokens identify the client; Security.framework checks the code against a root-owned designated requirement pinned at installation. Only the active non-root console user is accepted. The protocol supports only allow/suppress and returns bounded JSON status; it cannot execute commands or select arbitrary interfaces/files.

The daemon uses AF_ROUTE notifications plus a 500 ms reconciliation/expiry check and SIOCGIFFLAGS/SIOCSIFFLAGS for awdl0. It preserves other flags. Release raises the interface once only after MacGameFix took ownership; OFF does not continually force it up or override other software. A root-owned recovery marker written before suppression and launchd KeepAlive restore the interface following a daemon crash. SIGTERM also restores it. Missing interfaces and ioctl failures appear as errors, never successful suppression.

`Repair Helper…` replaces the helper, refreshes its client signature requirement and restarts it. Ad-hoc app rebuilds change the client requirement, so repair is needed after replacing the app. It is not automatically repaired without administrator authorization. Paths:

- `/Library/PrivilegedHelperTools/io.github.macgamefix.awdl`
- `/Library/PrivilegedHelperTools/io.github.macgamefix.awdl.requirement`
- `/Library/LaunchDaemons/io.github.macgamefix.awdl.plist`
- `/var/run/io.github.macgamefix.awdl.socket`
- `/var/db/io.github.macgamefix.awdl.suppressed` (recovery marker)
- `/var/log/io.github.macgamefix.awdl.log`

AirDrop, AirPlay and other peer-to-peer features may be unavailable during suppression. Avoid enabling another AWDL controller at the same time: interface flags have no system ownership arbitration. OFF relinquishes our control; it cannot guarantee another controller leaves AWDL up.

## Scope and verification

No application rules, exclusions, troubleshooting pane, force controls, Control Center extension or AWDL menu integration. Attribution ships alongside the helper in `NOTICE.md`.

Build-only verification does not establish real privilege enforcement or network behavior. Manual checks still required: administrator install/repair, client authorization, OFF/ON in both contexts, actual Game Mode transitions, unknown probe, close window/quit agent, daemon kill/recovery, sleep/wake, console-user changes and coexistence with system networking. No live network changes are part of build verification.
