<div align="center">
  <img src="./assets/genieterm-logo.png" alt="" width="80">
  <h1>GenieTerm</h1>
  <p>An open-source terminal for working across machines.</p>
  <p>
    <a href="https://ry3ng.github.io/GenieTerm/"><strong>Explore the product</strong></a> ·
    <a href="https://github.com/Ry3nG/GenieTerm/releases/latest"><strong>Download</strong></a> ·
    <a href="./CONTRIBUTING.md"><strong>Contribute</strong></a>
  </p>
  <p>macOS · Linux · Windows &nbsp; / &nbsp; Apache-2.0</p>
</div>

<a href="https://ry3ng.github.io/GenieTerm/">
  <img src="./site/media/overview.jpg" alt="Watch the GenieTerm film: a coding agent working on a remote project, with its completed edits and tests beside the laptop." width="100%">
</a>

<p align="center"><a href="https://ry3ng.github.io/GenieTerm/"><strong>▶ Watch the product film · 1:43</strong></a></p>

Terminal, remote files, host tools and your own AI, in one workspace. Use the shortcuts in the tab bar to change SSH connections, open Files or Host, or find an earlier command. Fix and Explain stay in the terminal where you ran the command.

| In your workspace | What it does                                                                          |
| ----------------- | ------------------------------------------------------------------------------------- |
| **Terminal**      | Command blocks and durable SSH sessions for shells and coding agents.                 |
| **Files**         | Browse, edit and download remote folders over your existing connection.               |
| **Host**          | Inspect GPUs, processes and ports. Forward remote services.                           |
| **Command AI**    | Write, fix and explain commands, or carry reviewed context into Codex or Claude Code. |

No account or telemetry. [How Command AI works](./docs/architecture/command-ai.md).

## Look inside

<table>
<tr>
<td width="50%"><strong>Terminal / agent session</strong><br><a href="./site/img/ui/terminal-reattached.png"><img src="./site/img/ui/terminal-reattached.png" alt="Generated terminal example showing a coding agent's completed changes and 42 passing tests after reconnecting."></a></td>
<td width="50%"><strong>Files / project browser</strong><br><a href="./site/img/ui/files.png"><img src="./site/img/ui/files.png" alt="The DirectoryPreview component showing an example remote project's files."></a></td>
</tr>
<tr>
<td width="50%"><strong>Host / machine overview</strong><br><a href="./site/img/ui/host.png"><img src="./site/img/ui/host.png" alt="The HostView component with example GPU, CPU, memory and process metrics."></a></td>
<td width="50%"><strong>Command AI / review a fix</strong><br><a href="./site/img/ui/command-ai.png"><img src="./site/img/ui/command-ai.png" alt="The CommandAiSheet component explaining a build error and proposing commands."></a></td>
</tr>
</table>

## Install

[**Latest stable release →**](https://github.com/Ry3nG/GenieTerm/releases/latest)

**Apple silicon Macs** can also use [GenieTerm Native](./docs/architecture/native-terminal.md) on macOS 13 or later. The Rust terminal and Mac workspace use less memory for shells and load web views on demand. Download the native ZIP, unzip it and move the app to Applications. It checks for updates and verifies the download. You replace the app yourself.

Quit Desktop before the first native launch to copy your workspaces, settings and history. Desktop keeps its original profile. Shells start fresh and saved credentials need to be entered again. Preview users can quit Preview and open the new app with their existing native profile.

The cross-platform Desktop edition ships in these formats.

| Platform              | Install                                                                       | Updates                                                 |
| --------------------- | ----------------------------------------------------------------------------- | ------------------------------------------------------- |
| **macOS 13+**         | Apple silicon or Intel DMG. Drag GenieTerm into Applications.                 | In the app                                              |
| **Linux x64 / arm64** | Debian / Ubuntu: `.deb`. Other distributions: AppImage. Requires glibc 2.28+. | AppImage: in the app. `.deb`: download the new package. |
| **Windows x64**       | Per-user `.exe` installer or unpacked `.zip` from the stable release.         | Installer: in the app. ZIP: replace the app files.      |

**First launch on macOS:** the app is not notarized. After the first launch attempt, use **System Settings → Privacy & Security → Open Anyway**.

**Linux:** install the downloaded package with `sudo apt install ./GenieTerm-linux-*.deb`, or make an AppImage executable with `chmod +x GenieTerm-linux-*.AppImage`. AppImage requires libfuse2. On Ubuntu 23.10 and later, use the `.deb` to keep Chromium's sandbox enabled.

**Windows:** the installer is unsigned, so Windows may show an unknown-publisher or SmartScreen warning. Download it from this repository's releases. Install the new EXE over an earlier preview to retain your settings and workspaces. [Windows installation and terminal notes](./docs/windows.md).

Connect to an SSH host and install the offered `genie` helper to enable durable sessions, command blocks and Host. The command palette's **Quick Start** walks through the workspace.

## Contribute

[Contributing guide](./CONTRIBUTING.md) · [Issues](https://github.com/Ry3nG/GenieTerm/issues)

## Project

[Product direction](./docs/product-direction.md) · [Architecture](./docs/architecture/README.md) · [Release notes](./docs/releases/) · [Security](./SECURITY.md) · [Code of conduct](./CODE_OF_CONDUCT.md)

GenieTerm began as a fork of [Wave Terminal](https://github.com/wavetermdev/waveterm). Licensed under [Apache-2.0](./LICENSE); see [NOTICE](./NOTICE) and [ACKNOWLEDGEMENTS.md](./ACKNOWLEDGEMENTS.md).
