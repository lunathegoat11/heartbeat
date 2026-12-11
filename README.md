# Heartbeat

A free, open-source activity monitor that lives in your Mac's menu bar.

Your Mac runs hundreds of processes. Heartbeat folds them into the apps they belong to (Chrome's helpers under Chrome, VS Code's terminals under VS Code) so you can see which app is really using your CPU, memory, power and disk, and quit it if you want.

- **Menu bar:** CPU and memory as a value, a small graph, or both. They turn red only when something is wrong (CPU above 90%, or macOS reporting memory pressure).
- **Dropdown:** CPU with per-core bars, memory breakdown, and the busiest apps.
- **Apps window:** every app with its processes nested under it. Sort by CPU, memory, power, disk or network, search by name or PID, export to CSV, and Quit / Force Quit. Heartbeat always asks before quitting anything.
- **Process inspector:** double-click any process to see its command line, parent, code signature (Apple, developer, or ad hoc; hardened runtime; sandbox), open files and listening ports.
- **Disk, network, GPU and battery:** live charts, free space per drive, battery health and cycle count, and which apps keep your Mac awake.
- **History:** one reading a minute, kept for 30 days to a year, with charts from 1 hour to 1 year and each app's average use.
- **Alerts:** a notification when an app keeps the CPU busy, keeps growing in memory, or hammers the disk or network, with a Quit button.
- **Themes:** Classic, Ocean, Ember, Forest and Grape.
- **Sensors:** chip, SSD and battery temperatures, whether macOS is slowing the Mac to cool it, fan speeds on Macs with fans, and GPU power. Celsius or Fahrenheit.
- **For developers:**
  - **Ports:** every dev server, its project, how long it has run, and whether other devices on your network can reach it. Open it in the browser or stop it.
  - **Agents:** running Claude Code, Codex, Gemini CLI, Aider, Cursor Agent, opencode, Goose, Amp and Copilot CLI sessions, by project, with the CPU and memory of everything they started.
  - **Docker:** containers from Docker Desktop, OrbStack, Colima or Rancher, with Start, Stop and Restart.
  - **Homebrew:** installed packages, which are outdated, and services you can start and stop. Heartbeat runs brew with auto-update and analytics off.
  - **Drives:** which apps have files open on an external drive, with Quit Them and Eject.
- **Devices:** which apps are playing sound or using the microphone, and battery levels for AirPods, Magic Keyboard, Mouse and Trackpad.
- **AI usage:** Claude Code tokens for your current 5-hour session, today and the week, and the Codex limit percentages Codex records, with Claw'd keeping you company. Read from their logs on your Mac, with no sign-in.
- **Share:** turn your Mac's vitals into a tidy image (Overview › Share). It has no app names or personal details.
- **`heartbeat` command:** the same data in your terminal, as a table or JSON (`apps`, `processes`, `summary`, `ports`, `agents`, `sensors`, `audio`, `bluetooth`, `ai`).
- **For AI assistants:** `heartbeat mcp` is a read-only MCP server, so Claude and other assistants can answer "what's slowing my Mac down?".
- **Private:** no account, no analytics, no network. Everything stays on your Mac.
- **Light:** samples every 5 seconds in the background, and every second only while the window is open.

## Install

**Download:** get the latest `Heartbeat-x.y.z.dmg` from [Releases](../../releases) and drag Heartbeat to Applications.

**Or with Homebrew:**

```bash
brew tap lunathegoat11/tap
brew trust --cask lunathegoat11/tap/heartbeat
brew install --cask lunathegoat11/tap/heartbeat
```

The middle line tells Homebrew you trust this one cask from a personal tap. Newer Homebrew asks for that before installing from any tap that isn't its own.

**First launch:** right-click Heartbeat in Applications and choose **Open**, then **Open** again. Heartbeat is free and isn't signed with a paid Apple developer certificate, so macOS asks once. If macOS says the app "is damaged", run `xattr -dr com.apple.quarantine /Applications/Heartbeat.app` and open it again.

Requires macOS 15 Sequoia or later. One download runs on both Apple silicon and Intel Macs (Intel gets less testing).

### Command line

The command ships inside the app:

```bash
sudo ln -sf /Applications/Heartbeat.app/Contents/Resources/heartbeat /usr/local/bin/heartbeat
```

```bash
heartbeat                 # busiest apps
heartbeat processes       # busiest processes
heartbeat summary --json  # whole-Mac CPU and memory as JSON
```

## Use with Shortcuts

- **Open a tab:** add an **Open URLs** action with `heartbeat://ports`, `heartbeat://sensors`, `heartbeat://battery` or any other tab name.
- **Get numbers:** add a **Run Shell Script** action with `/Applications/Heartbeat.app/Contents/Resources/heartbeat summary --json`, then **Get Dictionary from Input**.

## Use with AI assistants (MCP)

Heartbeat can answer questions for Claude and other assistants that speak the Model Context Protocol. Its tools only read: they can't quit, stop or change anything.

For Claude Code:

```bash
claude mcp add heartbeat -- /Applications/Heartbeat.app/Contents/Resources/heartbeat mcp
```

For Claude Desktop and other apps, add a server whose command is `/Applications/Heartbeat.app/Contents/Resources/heartbeat` with the argument `mcp`.

Tools: `get_summary`, `list_apps`, `list_processes`, `list_ports`, `list_agents`, `get_sensors`, `get_history`, `get_ai_usage`, `list_audio`, `list_bluetooth_batteries`.

## Build from source

Needs Xcode 16 or later. There are no third-party dependencies.

```bash
swift test                # run the tests
Scripts/build-app.sh      # builds build/Heartbeat.app
open build/Heartbeat.app
```

Layout:

- `Sources/HeartbeatKit`: all the measuring, with no UI (CPU, memory, processes, app grouping, disk, network, GPU, battery, history, alerts, inspector)
- `Sources/HeartbeatApp`: the menu bar app (SwiftUI + AppKit)
- `Sources/heartbeat`: the command-line tool
- `Tests/HeartbeatKitTests`: tests

## Roadmap

- [x] **0.1:** menu bar CPU and memory, processes grouped by app, Quit / Force Quit, CLI
- [x] **0.2:** disk, network, GPU, battery; process inspector; history from 1 hour to 1 year; alerts; themes
- [x] **0.3:** developer tools: ports and dev servers, coding-agent sessions, Docker, Homebrew, open files per drive
- [x] **0.4:** temperatures, fan speeds, thermal state, GPU power
- [x] **0.5:** apps using sound and the microphone, Bluetooth batteries, AI plan usage, MCP server, Shortcuts links, share image
- [ ] **Later:** per-app volume, native Shortcuts actions, fan control (needs a signed privileged helper), Neural Engine power where macOS allows it
- [ ] **0.5:** per-app volume, Bluetooth device batteries, Shortcuts

## How it measures

Heartbeat reads the same kernel counters Activity Monitor uses (`host_processor_info`, `host_statistics64`, `proc_pid_rusage`, IOKit for disk, GPU and battery). Per-app network comes from macOS's own `nettop` and is only measured while Heartbeat's window is open. History lives in `~/Library/Application Support/Heartbeat/history.sqlite`. To group processes by app it asks macOS which app is *responsible* for each process. That uses a private function, so Heartbeat falls back to grouping by app bundle if a future macOS removes it.

Temperatures come from Apple silicon's sensors through a private HID interface, and fans from the System Management Controller. Heartbeat only reads the SMC; it never changes fan speeds. On some Macs and macOS versions, the CPU and Neural Engine energy counters only update for admin tools, so Heartbeat hides what it can't read instead of guessing.

Usage of other users' processes (most of macOS's own daemons) can only be partly read without admin rights, so those show "–" for some columns.

## Contributing

Issues and pull requests are welcome. Please run `swift test` before sending a change.

## Thanks

Claw'd, the little pixel friend on the AI Usage tab, is fan art of Claude Code's mascot. Heartbeat is a community project and isn't affiliated with or endorsed by Anthropic.

## Licence

MIT. See [LICENSE](LICENSE).
