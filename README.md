<img width="2560" height="1280" alt="899b612c-f08e-40a1-8bfa-dfb7ddc55e72" src="https://github.com/user-attachments/assets/b1d9eb74-0056-4218-b48b-e9214d8299b4" />

# Caps Pulse

Caps Pulse turns your Caps Lock indicator light into a status light for your AI agents. It pulses while the agent is thinking and blinks twice when the agent needs you.

It never turns Caps Lock itself on, so your typing isn't affected.

## Works with

- Claude and ChatGPT apps for Mac
- Claude Code and Codex in Terminal or a code editor
- Hermes Agent (Desktop, CLI, TUI and local gateway) via shell hooks

## Requirements

- a MacBook with Apple silicon, for its built-in keyboard
- macOS 26 or later
- Claude and ChatGPT set to English

## Install

1. Download [Caps-Pulse.dmg](https://github.com/ilyamiskov/caps-pulse/releases/latest/download/Caps-Pulse.dmg) and open it.
2. Drag Caps Pulse into the Applications folder.
3. Open it from there. If macOS blocks it, click Done, then go to System Settings → Privacy & Security, scroll down and click Open Anyway.
4. Click the key icon in the menu bar, then Connect next to Claude or ChatGPT, and follow the steps. macOS needs your permission before Caps Pulse can see when an app is working. On macOS 27.3 and later, you can limit that to Claude and ChatGPT.

If you use Codex, it also asks you to trust the new hooks once. Type `/hooks` in Codex to do that.

### Connect Hermes

1. Open Caps Pulse and choose **Connect** beside Hermes.
2. Select your Hermes profile and confirm the one-time connection warning. Caps Pulse uses Hermes's configuration CLI to preserve existing hooks, and records consent only for its own exact lifecycle commands using Hermes's documented manual allowlist.
3. Wait up to 30 seconds, then send a message in Hermes. If the light does not respond, reopen the chat or restart Hermes. Caps Pulse runs short configuration commands in the background and does not open or leave a Terminal session. Choose **Uninstall** beside Hermes to remove only Caps Pulse's hooks and their approvals. Other hooks, profiles and approval settings are preserved.

For a Hermes-only run, launch the installed app executable with `--hermes-only`. This skips watching Claude/ChatGPT and configuring their hooks for that launch; normal launches keep the original behavior. It does not remove existing hooks.

Hermes does not need Accessibility permission. The configuration uses supported [Hermes event hooks](https://hermes-agent.nousresearch.com/docs/user-guide/features/hooks), including the human-input request/resolved pair where available. Use a recent Hermes release supporting those events. Each profile/session has its own marker, and only real blocking prompts trigger attention. Completed turns blink until seen or dismissed, including when a one-shot CLI exits. Interrupted/failed turns and reset/deleted sessions clear their markers. “Hook received” means a recent Hermes status marker was observed, not that every configured hook is enabled. As with the existing terminal agents, working signals stop after 15 minutes without a lifecycle heartbeat if a process crashes or a hook is missed.

To update, quit Caps Pulse and do the same with the new version. macOS may ask you to give permission again.

### Install from Terminal

Paste this into Terminal and press Return. It downloads the latest version, puts it in the Applications folder and opens it. To update, run it again.

```
curl -fsSL https://raw.githubusercontent.com/ilyamiskov/caps-pulse/main/install.sh | bash
```

You can read [install.sh](install.sh) first to see what it does. You still connect Claude and ChatGPT as in step 4.

## Use

Click the key icon in the menu bar for the settings. `⌃⌥L` turns Caps Pulse on and off in any app, and you can change that shortcut in the menu.

To hide the key icon, turn off Show menu bar icon. The light keeps working. To see the menu again, open Caps Pulse from the Applications folder.

| Light | Meaning |
| --- | --- |
| Pulses slowly | An agent is working |
| Blinks twice, repeatedly | An agent is done or needs your answer |
| Off | Nothing is happening |

It doesn't blink for a finished answer if you're already in that app.

## Privacy

Caps Pulse runs only on your Mac and does not collect any data.

- It goes online only to check for updates. Once a day, and when you choose Check for Updates, it asks GitHub for the latest version and what’s new in it. You can turn the daily check off in the menu.
- In Claude and ChatGPT, it looks for buttons such as Stop and Allow by their names. It does not read your conversations.
- For Claude Code and Codex, it adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, after saving a backup. They tell Caps Pulse when a turn starts, ends or needs you. It keeps no prompts or answers.

- For Hermes, you choose which profile receives its shell hooks. Caps Pulse stores only hashed profile/session identifiers, opaque prompt identifiers and status markers, not prompts, answers or tool data. Connecting Hermes adds only Caps Pulse’s exact hook commands and matching per-event approvals after the one-time consent warning. Uninstall removes only these hooks and approvals through Hermes. Broad automatic hook approval is never enabled.

To remove the hooks, delete the entries that contain `CapsPulse --hook`; for Hermes also remove the entries ending in `--hook --hermes` and revoke those commands through Hermes' hook management.

## Good to know

- The light can only be on or off, so the pulse is made of very short flashes.
- Apple doesn't document the way this app controls the light, so a macOS update could break it.
- Only chats that are open on screen are followed.

## Contributing

By sending a change, you agree that it can be used in Caps Pulse in any way, including in future versions under a different license.

## Thank you

- [@mfauzaan](https://github.com/mfauzaan) for the option to hide the menu bar icon and support for the Rex terminal

## License

© 2026 Ilya Miskov. All rights reserved. You may use the app and read its code, but not reuse the code. See [LICENSE.md](LICENSE.md) and [THIRD-PARTY.md](THIRD-PARTY.md).

Made by [@ilyamiskov](https://x.com/ilyamiskov). Not affiliated with Anthropic, OpenAI or Apple.
