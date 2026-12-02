<div align="center">
  <img src="./assets/genieterm-logo.png" alt="" width="80">
  <h1>GenieTerm</h1>
  <p>Run commands, edit remote files and reconnect to SSH sessions in one workspace.</p>
  <p>
    <a href="https://ry3ng.github.io/GenieTerm/#download"><strong>Download GenieTerm</strong></a> ·
    <a href="#install">Installation help</a> ·
    <a href="https://github.com/Ry3nG/GenieTerm/releases/latest">Release notes</a>
  </p>
  <p>macOS · Windows · Linux &nbsp; / &nbsp; Apache-2.0</p>
</div>

## Install

**New to GenieTerm?** [Download GenieTerm Desktop](https://ry3ng.github.io/GenieTerm/#download). Choose the package for your system.

| System             | Recommended download           | How to install                                                               |
| ------------------ | ------------------------------ | ---------------------------------------------------------------------------- |
| macOS 13+          | DMG for Apple silicon or Intel | Check **About This Mac** for your chip, then drag GenieTerm to Applications. |
| Windows x64        | EXE installer                  | Run the installer for your user account.                                     |
| Linux x64 or arm64 | AppImage                       | Make the file executable and launch it. Requires glibc 2.28+ and FUSE 2.     |

Both Mac apps lack Apple notarization. The Windows installer is unsigned. Your system may warn you on first launch. On Ubuntu 23.10 or later, use the Debian package to keep the app sandbox enabled.

**Already using GenieTerm?** Open **Check for Updates** in your current app. Updating keeps your workspace and settings. No import is needed. If you use a Debian package or GenieTerm Native, install the update manually. On Windows, **Restart Now** runs the installer. To keep an unpacked copy, turn off **Install on quit** and use the new ZIP.

<details>
<summary>Low-memory Mac edition · Apple silicon</summary>

[GenieTerm Native](https://ry3ng.github.io/GenieTerm/#native) is an optional Mac app that uses less memory for terminal sessions. It checks for updates and verifies the ZIP. Quit the app and replace it manually. macOS can block an updated app, so keep the previous copy until the new one opens.

To copy a Desktop workspace, quit Desktop and choose **Import a Copy** on the first native launch. The apps keep separate profiles and do not sync. Shells start fresh and saved credentials must be re-entered. If you already use Native or Preview, quit it and install the new native app to keep the same profile. [Features, measurements and limits](./docs/architecture/native-terminal.md).

</details>

<details>
<summary>Installation help and other packages</summary>

- **Mac** — If macOS blocks an app you downloaded from the official release and trust, see [Apple’s guidance on Mac security warnings](https://support.apple.com/en-us/102445).
- **Linux** — For the AppImage, run `chmod +x` with the downloaded filename. On Debian or Ubuntu, you can install the `.deb` with `sudo apt install ./package.deb`, replacing `package.deb` with the downloaded filename. Choose x64 for `x86_64` or arm64 for `aarch64` in the output of `uname -m`.
- **Windows** — A ZIP is available for users who need an unpacked copy. [Windows installation and terminal notes](./docs/windows.md).

[All release files and checksums](https://github.com/Ry3nG/GenieTerm/releases/latest)

</details>

## Inside GenieTerm Desktop

<a href="https://ry3ng.github.io/GenieTerm/">
  <img src="./site/media/overview.jpg" alt="Watch the GenieTerm film: a coding agent working on a remote project, with its completed edits and tests beside the laptop." width="100%">
</a>

<p align="center"><a href="https://ry3ng.github.io/GenieTerm/"><strong>▶ Watch the product film · 1:43</strong></a></p>

Connect to an SSH host and install the offered `genie` helper to enable durable sessions. Open **Quick Start** in the command palette for a tour of the workspace.

| In your workspace | What it does                                                                          |
| ----------------- | ------------------------------------------------------------------------------------- |
| **Terminal**      | Command blocks and durable SSH sessions for shells and coding agents.                 |
| **Files**         | Browse, edit and download remote folders over your existing connection.               |
| **Host**          | Inspect GPUs, processes and ports. Forward remote services.                           |
| **Command AI**    | Write, fix and explain commands, or carry reviewed context into Codex or Claude Code. |

No account or telemetry. [How Command AI works](./docs/architecture/command-ai.md).

<table>
<tr>
<td width="50%"><strong>Terminal / agent session</strong><br><a href="./site/img/ui/terminal-reattached.png"><img src="./site/img/ui/terminal-reattached.png" alt="Generated terminal example showing a coding agent's completed changes and 42 passing tests after reconnecting."></a></td>
<td width="50%"><strong>Files / project browser</strong><br><a href="./site/img/ui/files.png"><img src="./site/img/ui/files.png" alt="Files in a remote project."></a></td>
</tr>
<tr>
<td width="50%"><strong>Host / machine overview</strong><br><a href="./site/img/ui/host.png"><img src="./site/img/ui/host.png" alt="GPU, CPU, memory and processes on a remote host."></a></td>
<td width="50%"><strong>Command AI / review a fix</strong><br><a href="./site/img/ui/command-ai.png"><img src="./site/img/ui/command-ai.png" alt="Command AI explaining a build error and suggesting commands."></a></td>
</tr>
</table>

## Contribute

[Contributing guide](./CONTRIBUTING.md) · [Issues](https://github.com/Ry3nG/GenieTerm/issues)

## Project

[Product direction](./docs/product-direction.md) · [Architecture](./docs/architecture/README.md) · [Release notes](./docs/releases/) · [Security](./SECURITY.md) · [Code of conduct](./CODE_OF_CONDUCT.md)

GenieTerm began as a fork of [Wave Terminal](https://github.com/wavetermdev/waveterm). Licensed under [Apache-2.0](./LICENSE); see [NOTICE](./NOTICE) and [ACKNOWLEDGEMENTS.md](./ACKNOWLEDGEMENTS.md).
