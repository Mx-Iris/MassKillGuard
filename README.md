# MassKillGuard

Stops commands that would end a large part of what is running on a Mac.

## Overview

`pkill -f 'cat' -u me -n` looks like it ends the newest process called `cat`. On macOS `pkill` reads no options after the first pattern, so it searches for `cat`, `-u`, `me` and `-n`, finds `cat` in `/Applications`, and ends almost every app. There is no undo.

MassKillGuard is an app in the menu bar with a system extension. The extension does the work, also when the app is not open, and stops such commands in two ways:

- **`pkill` and `killall`** are looked at before they start. The guard works out whom they would end, by the same rules as the tools themselves. When that is too much they do not start, and nobody ends.
- **Every other signal that is sent to end something** is looked at one by one, whoever sends it: a loop with `kill`, `xargs`, a script in any language, `kill -1`. Once one source has gone too far, the rest is spared. These signals are HUP, INT, QUIT, ABRT, KILL and TERM; all others are left alone, because programs use them to talk to each other.

Too much means five different programs, two conversations with coding agents, or the server of [herdr](https://herdr.dev). A hundred processes of the same program are fine, and so is ending what one has started oneself.

You can also list apps to protect. What is sent to end one of these is stopped, even when it is the only one. Quitting them yourself, in the Dock or in Activity Monitor for instance, works as before.

The app shows what was stopped and why. To let a mass kill go ahead, to pause the guard or to change its settings, somebody has to enter the password of an administrator, so an agent cannot do any of that by itself.

## Requirements

- macOS 26 or later.
- System Integrity Protection turned off.
- Xcode 27.2 to build it, the only version it was built with so far.

There is no download yet. The extension uses Endpoint Security, and to give it to others in a form that runs on every Mac takes an entitlement for distribution from Apple, which MassKillGuard does not have so far. Until then you build it yourself, it is signed ad hoc, and macOS only runs that while System Integrity Protection is off.

> [!WARNING]
> System Integrity Protection guards the whole Mac against harmful programs. Do not turn it off just for MassKillGuard. To try it, use a virtual machine.

## Installation

Run this as yourself, while you are logged in at the screen:

```sh
git clone https://github.com/Mx-Iris/MassKillGuard.git
cd MassKillGuard
./install.sh --ad-hoc
```

It builds everything, installs it and opens the app. The first time, macOS wants you to allow the extension: turn on MassKillGuard in System Settings > General > Login Items & Extensions > Endpoint Security Extensions. The script and the window of the app both wait for that. The window also offers to turn on notifications.

`pkill` and `killall` are stopped from then on. Other signals are only recorded at first, so that you can see whether anything useful would be stopped. Those to something that is set to be protected, such as the server of herdr, are always stopped. When the list in the window looks right, choose Settings… in the menu and set "Other signals" to "Stop".

To protect an app, add it to "Protected Apps" in the same window, or drag it there from the Finder. "Main process" keeps the app open and is enough for most; "All processes" also protects everything else inside of it, such as the compilers in Xcode.

**Updating** is `git pull` and then the same command. The settings and the log stay, and nobody has to allow the extension again.

**Another Mac** can do the building:

```sh
./install.sh --ad-hoc --build-only <directory>   # on the Mac that builds
./install.sh --products <directory>              # on the Mac that gets it
```

## Uninstalling

```sh
./install.sh --uninstall
```

macOS asks for the password of an administrator on the screen before it lets go of the extension. After that the script removes the app, the command line, the settings and the log. When you cancel, nothing is removed. When macOS needs a restart first, the script says so; run it once more after that.

Do not delete the app with `rm`: its extension would go on, and only the app can have it removed. If that has happened, install it again and then uninstall it.

## Command line

Everything also works in a terminal, for instance when the app does not:

| Command | What it does |
|---|---|
| `mass-kill-guard check pkill -f cat` | Shows whom a command would end and whether, and why, it would be stopped, without running it |
| `mass-kill-guard status` | Shows whether the guard runs, which apps are protected, and what it did in the last 7 days |
| `mass-kill-guard log` | Shows the latest mass kills; `--json` with every detail |
| `sudo mass-kill-guard allow` | Lets the next kill that would be stopped within 60 seconds go ahead, even of something protected |
| `sudo mass-kill-guard pause` | Stops nothing for 15 minutes, not even kills of what is protected, and only records it; `--for` takes up to 3600 seconds |
| `sudo mass-kill-guard resume` | Ends a pause early |
| `sudo mass-kill-guard enforce` | Stops other signals too |
| `sudo mass-kill-guard observe` | Goes back to only recording them, except to what is protected |

A command that was stopped only shows `Killed: 9`, or `Operation not permitted` for a signal. A notification tells what it was and how to allow it.

When the guard is stuck or not running, everything goes ahead.

## Development

`MassKillGuard.xcodeproj` has the app and the extension. Nearly all of their code is in `MassKillGuardPackage`, with the command line, the unit tests and a program that ends processes for real to see who is spared. It talks to Endpoint Security through [swift-endpoint-security](https://github.com/Mx-Iris/swift-endpoint-security), a Swift package by the same author. A Debug build of the app has no extension and talks to the one that is installed, which only answers programs of its own team when a team has signed it.

### Checks

The scripts build on the Mac you work on, but run everything in a macOS virtual machine, never on that Mac. The virtual machine needs System Integrity Protection turned off, its user logged in at the screen, key-based ssh, and `sudo` without a password.

| Script | What it does |
|---|---|
| `Scripts/run-virtual-machine-checks.zsh <user@host>` | Unit tests, and the checks with a guard of their own; `--installed` checks the extension that is installed there instead |
| `Scripts/check-installation.zsh <user@host>` | Installs and updates there; `--restart` also restarts, `--uninstall` checks that nothing is left |
| `Scripts/check-app.zsh <user@host>` | What the app shows and does; `--update` installs the current sources first |

The first installation there needs somebody to allow the extension, and uninstalling needs somebody to enter the password. The scripts say when.

### Signing with a certificate

Without `--ad-hoc`, `install.sh` has Xcode sign with the development certificate of the team in the project, which is the author's. The result runs on the Macs that are registered with the team. So far that was only tried with System Integrity Protection turned off.

To use another team, it needs the Endpoint Security entitlement from Apple, for development at least. Change `DEVELOPMENT_TEAM` in the project, and the identifiers that begin with `com.JH.MassKillGuard`, which belong to the author's team: they are in the project, the `Info.plist` of the extension, `GuardService.swift`, `install.sh` and `Scripts`. Then turn the entitlement on for the identifier of the extension. The script checks this before it installs anything, because macOS ends a program as soon as it starts when its provisioning profile does not allow what it claims.

- **It expires.** A development certificate and its provisioning profile last a year at most. The script tells the day when it has installed the app. Run it once more before that, which also has Xcode renew what expires: afterwards macOS may not start the extension any more, and nothing guards the Mac. What is signed ad hoc does not expire.
- **Changing the signature**, from ad hoc to a certificate or back, makes it a different extension for macOS. The script then asks for the password on the screen to remove the old one, and the new one has to be allowed again. The settings and the log stay.
- **Another Mac** that gets what was built needs no certificate, but has to be registered with the team.

### Documentation

The other documents are in Chinese: see [Documentations](Documentations/README.md).

## License

MassKillGuard is available under the MIT license. See [LICENSE](LICENSE).
