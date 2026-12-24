# MassKillGuard

Stops commands that would end a large part of what is running on a Mac.

## Overview

`pkill -f 'cat' -u me -n` looks like it ends the newest process called `cat`. On macOS `pkill` reads no options after the first pattern, so it searches for `cat`, `-u`, `me` and `-n`, finds `cat` in `/Applications`, and ends almost every app. There is no undo.

`mass-kill-guard` is a background service that prevents this in two ways:

- **`pkill` and `killall`** are looked at before they start. The guard works out whom they would end, by the same rules as the tools themselves. When that is too much they do not start, and nobody ends.
- **Every other signal** is looked at when it is sent, whoever sends it: a loop with `kill`, `xargs`, a script in any language, `kill -1`. Once one source has gone too far, the rest is spared.

Too much means five different programs, two conversations with coding agents, or the server of [herdr](https://herdr.dev). A hundred processes of the same program are fine, and so is ending what one has started oneself.

## Requirements

- macOS 26 or later, with System Integrity Protection turned off. The guard uses Endpoint Security, and without a provisioning profile from Apple macOS only runs such a program when protection is off.
- Xcode 26 or later to build it.
- [swift-endpoint-security](https://github.com/Mx-Iris/swift-endpoint-security), expected at the path in `MassKillGuardPackage/Package.swift`.

## Installation

```sh
./install.sh               # builds, installs and starts it; run it again to update
./install.sh --uninstall   # removes it with its settings and its log
```

`pkill` and `killall` are stopped from then on. Other signals are only written down at first, so that you can see whether anything useful would be stopped. Turn that on when the log looks right:

```sh
mass-kill-guard log
sudo mass-kill-guard enforce
```

## Usage

| Command | What it does |
|---|---|
| `mass-kill-guard check pkill -f cat` | Shows whom a command would end, without running it |
| `mass-kill-guard status` | Shows whether the guard runs, and what it did in the last 7 days |
| `mass-kill-guard log` | Shows the latest mass kills; `--json` with every detail |
| `sudo mass-kill-guard allow` | Lets the next mass kill within 60 seconds go ahead |
| `sudo mass-kill-guard pause` | Stops nothing for 15 minutes and only writes it down; `--for` takes up to 3600 seconds |
| `sudo mass-kill-guard resume` | Ends a pause early |
| `sudo mass-kill-guard enforce` | Stops other signals too |
| `sudo mass-kill-guard observe` | Goes back to writing them down |

A command that was stopped only shows `Killed: 9`, or `Operation not permitted` for a signal. A notification tells what it was and how to allow it.

When the guard is stuck or not running, everything goes ahead.

## Testing

`Scripts/run-virtual-machine-checks.zsh` and `Scripts/check-installation.zsh` build here and end processes for real in a virtual machine. Nothing is run on the Mac you work on.
