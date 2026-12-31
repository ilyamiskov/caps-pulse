<img width="2560" height="1280" alt="899b612c-f08e-40a1-8bfa-dfb7ddc55e72" src="https://github.com/user-attachments/assets/b1d9eb74-0056-4218-b48b-e9214d8299b4" />

# Caps Pulse

Caps Pulse turns a light on your MacBook keyboard into a status light for your AI agents. It can use the Caps Lock indicator, the keyboard backlight, or both. By default, it pulses while the agent is thinking and blinks twice when the agent needs you or finishes.

It never turns Caps Lock itself on, so your typing isn't affected.

## Works with

- Claude and ChatGPT apps for Mac
- Claude Code and Codex in Terminal or a code editor
- OpenCode desktop app and CLI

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

For OpenCode, click the key icon in the menu bar and choose Connect next to OpenCode in Connections. Caps Pulse installs the plugin at `~/.config/opencode/plugins/caps-pulse.js` and shows Connected. Reopen OpenCode to load the plugin; it may also pick it up automatically.

To update, quit Caps Pulse and do the same with the new version. macOS may ask you to give permission again.

### Install from Terminal

Paste this into Terminal and press Return. It downloads the latest version, puts it in the Applications folder and opens it. To update, run it again.

```
curl -fsSL https://raw.githubusercontent.com/ilyamiskov/caps-pulse/main/install.sh | bash
```

You can read [install.sh](install.sh) first to see what it does. You still connect Claude and ChatGPT as in step 4.

## Use

Click the key icon in the menu bar for the settings. `⌃⌥L` turns Caps Pulse on and off in any app, and you can change that shortcut in the menu.

To hide the key icon, turn off Show menu bar icon. The light keeps working, and the switch shows the hint "Reopen Caps Pulse to see these settings again." To get the settings back, open Caps Pulse again from Applications, Spotlight, or the Dock. Caps Pulse then opens a separate Caps Pulse Settings window instead of the menu.

By default:

| Light | Meaning |
| --- | --- |
| Pulses every 1.6 s | An agent is working |
| Blinks 2 times, 150 ms flashes, 1.2 s pause | An agent is finished or needs an answer |
| Off | Nothing is happening |

Pulse, Blink and Steady follow each card's settings; the table shows the defaults. It doesn't signal a finished answer if you're already in that app.

### Light settings

The Light section of the settings has three tabs: Thinking, Waiting and Finished. The selected tab shows one card with that signal's settings:

- Enabled: turn it off and Caps Pulse stays dark for that state.
- Light source: Caps (the Caps Lock indicator), Keyboard (the keyboard backlight), or Both.
- Style: Pulse, Blink or Steady.
- Pulse period: for Pulse, how often the light pulses, from 0.5 to 3 s.
- Blink pattern: for Blink, 1, 2 or 3 flashes.
- Flash length and Pause: for Blink, how long each flash lasts, from 50 to 500 ms, and how long the light waits before the blinks repeat, from 0.3 to 3 s.
- Steady has no rhythm settings: the light stays on.
- Max brightness: for Keyboard and Both, how brightly the keyboard backlight glows for that signal, from 5 to 100 %. It starts at 100 %. Type a value or use the arrows. It scales only the backlight; the Caps Lock light stays either on or off.
- Follow ambient light: for Keyboard and Both, dims the keyboard backlight in the dark to about 30 % of Max brightness and raises it toward Max brightness in a bright room, up to Max brightness at 1000 lux or more. It is off by default. Without a sensor reading, or on a Mac with no readable sensor, the backlight stays at Max brightness.
- Max brightness and Follow ambient light belong to each card. They appear only when the light source is Keyboard or Both, and your values stay when you switch the light source.
- Duration: Forever or Timed. Timed stops the light for that signal after a set number of seconds, from 1 to 3600; it starts at 30 s when you switch to Timed. Type the number of seconds or use the arrows.
- Test: plays the light once. With Timed, it plays for exactly the number of seconds you set; with Forever, it plays an 8-second preview.

When a signal is Timed, the light stops when the time is up, even if the agent is still working or waiting, or has finished. The sessions stay listed in Caps Pulse, with their Stop Blinking button, until the agent moves on; only the light stops. The next time that signal happens, it lights up for the full duration again.

By default, Thinking pulses every 1.6 s, and Waiting and Finished blink 2 times with 150 ms flashes and a 1.2 s pause. All three are enabled, use the Caps Lock light, and are set to Forever, with Max brightness at 100 % and Follow ambient light off.

The Keyboard and Both options use a private, undocumented macOS feature. Each card has its own light source. While Caps Pulse shows a status on the backlight, it takes over keyboard brightness and turns off automatic keyboard brightness. It restores your original brightness and automatic brightness when the status ends, when you change the light source, or when Caps Pulse quits. If the backlight isn't available, Caps Pulse uses the Caps Lock light instead.

## Privacy

Caps Pulse runs only on your Mac and does not collect any data.

- It goes online only to check for updates. Once a day, and when you choose Check for Updates, it asks GitHub for the latest version and what’s new in it. You can turn the daily check off in the menu.
- In Claude and ChatGPT, it looks for buttons such as Stop and Allow by their names. It does not read your conversations.
- For Claude Code and Codex, it adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, after saving a backup. They tell Caps Pulse when a turn starts, ends or needs you. It keeps no prompts or answers.
- For OpenCode, it adds a plugin at `~/.config/opencode/plugins/caps-pulse.js`. The plugin only reports turn, execution, permission-request and form events, and writes status markers. It sends no prompts, answers, file contents or tool data, and Caps Pulse never reads your conversations.
- When Follow ambient light is on, Caps Pulse reads the light level from your Mac's built-in ambient light sensor, only to adjust the keyboard backlight brightness. It reads the sensor locally and stores or sends nothing.

To remove the hooks, delete the entries that contain `CapsPulse --hook`. To disconnect OpenCode, remove `~/.config/opencode/plugins/caps-pulse.js`, or restore `caps-pulse.js.before-caps-pulse` if Caps Pulse backed up a different file there.

## Good to know

- Thinking, Waiting and Finished each have their own style, rhythm, light source and duration, so the three signals can look different.
- The Caps Lock light can only be on or off, so its pulse is made of very short flashes. The keyboard backlight dims smoothly instead.
- Apple doesn't document the way this app controls the Caps Lock light and the keyboard backlight, or how it reads the ambient light sensor, so a macOS update could break any of them.
- Only chats that are open on screen are followed.

## Contributing

By sending a change, you agree that it can be used in Caps Pulse in any way, including in future versions under a different license.

## Thank you

- [@mfauzaan](https://github.com/mfauzaan) for the option to hide the menu bar icon and support for the Rex terminal

## License

© 2026 Ilya Miskov. All rights reserved. You may use the app and read its code, but not reuse the code. See [LICENSE.md](LICENSE.md) and [THIRD-PARTY.md](THIRD-PARTY.md).

Made by [@ilyamiskov](https://x.com/ilyamiskov). Not affiliated with Anthropic, OpenAI or Apple.
