<img width="2560" height="1280" alt="899b612c-f08e-40a1-8bfa-dfb7ddc55e72" src="https://github.com/user-attachments/assets/b1d9eb74-0056-4218-b48b-e9214d8299b4" />

# Caps Pulse

Caps Pulse turns a light on your MacBook keyboard into a status light for your AI agents. It can use the Caps Lock indicator, the keyboard backlight, or both. By default, it pulses while the agent is thinking and blinks twice when the agent needs you.

It never turns Caps Lock itself on, so your typing isn't affected.

## Works with

- Claude and ChatGPT apps for Mac
- Claude Code and Codex in Terminal or a code editor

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

To update, quit Caps Pulse and do the same with the new version. macOS may ask you to give permission again.

### Install from Terminal

Paste this into Terminal and press Return. It downloads the latest version, puts it in the Applications folder and opens it. To update, run it again.

```
curl -fsSL https://raw.githubusercontent.com/ilyamiskov/caps-pulse/main/install.sh | bash
```

You can read [install.sh](install.sh) first to see what it does. You still connect Claude and ChatGPT as in step 4.

## Use

Click the key icon in the menu bar for the settings. `⌃⌥L` turns Caps Pulse on and off in any app, and you can change that shortcut in the menu.

To hide the key icon, turn off Show menu bar icon. The light keeps working. To get the settings back, open Caps Pulse again from Applications, Spotlight, or the Dock.

By default:

| Light | Meaning |
| --- | --- |
| Pulses slowly | An agent is working |
| Blinks 2 times, repeatedly | An agent is finished or needs an answer |
| Off | Nothing is happening |

It doesn't blink for a finished answer if you're already in that app.

### Light settings

The Light section of the key icon menu holds the light settings:

- Light source: Caps (the Caps Lock indicator), Keyboard (the keyboard backlight), or Both.
- Thinking, Needs an answer, Finished: turn one off and Caps Pulse stays dark for that state.
- Blink pattern: 1, 2 or 3 flashes. Needs an answer and Finished use it.
- Flash length and Pause: how long each flash lasts, and how long the light waits before the blinks repeat.

The Keyboard and Both options use a private, undocumented macOS feature. While Caps Pulse shows a status on the backlight, it takes over keyboard brightness and turns off automatic keyboard brightness. It restores your original brightness and automatic brightness when the status ends, when you change the light source, or when Caps Pulse quits. If the backlight isn't available, Caps Pulse uses the Caps Lock light instead.

## Privacy

Caps Pulse runs only on your Mac and does not collect any data.

- It goes online only to check for updates. Once a day, and when you choose Check for Updates, it asks GitHub for the latest version and what’s new in it. You can turn the daily check off in the menu.
- In Claude and ChatGPT, it looks for buttons such as Stop and Allow by their names. It does not read your conversations.
- For Claude Code and Codex, it adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, after saving a backup. They tell Caps Pulse when a turn starts, ends or needs you. It keeps no prompts or answers.

To remove the hooks, delete the entries that contain `CapsPulse --hook`.

## Good to know

- The Caps Lock light can only be on or off, so its pulse is made of very short flashes. The keyboard backlight dims smoothly instead.
- Apple doesn't document the way this app controls the Caps Lock light or the keyboard backlight, so a macOS update could break either.
- Only chats that are open on screen are followed.

## Contributing

By sending a change, you agree that it can be used in Caps Pulse in any way, including in future versions under a different license.

## Thank you

- [@mfauzaan](https://github.com/mfauzaan) for the option to hide the menu bar icon and support for the Rex terminal

## License

© 2026 Ilya Miskov. All rights reserved. You may use the app and read its code, but not reuse the code. See [LICENSE.md](LICENSE.md) and [THIRD-PARTY.md](THIRD-PARTY.md).

Made by [@ilyamiskov](https://x.com/ilyamiskov). Not affiliated with Anthropic, OpenAI or Apple.
