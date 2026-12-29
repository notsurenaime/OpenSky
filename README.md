<h1 align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.png"><img src="docs/images/banner.png" alt="OpenSky, a fast, quiet voice assistant for the Mac"></picture></h1>

<p align="center">
<a href="https://github.com/notsurenaime/OpenSky/actions/workflows/test.yml"><img src="https://github.com/notsurenaime/OpenSky/actions/workflows/test.yml/badge.svg?branch=main" alt="Tests"></a>
<img src="https://img.shields.io/badge/macOS-26%2B-1f6feb" alt="macOS 26 or later">
<img src="https://img.shields.io/badge/Swift-6.2-f05138" alt="Swift 6.2">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0--or--later-3a7d44" alt="License: AGPL 3.0 or later"></a>
</p>

<p align="center"><a href="#install">Install</a> · <a href="#privacy-and-safety">Privacy</a> · <a href="docs/ARCHITECTURE.md">Architecture</a> · <a href="CHANGELOG.md">Changelog</a> · <a href="README.de.md">Deutsch</a></p>

OpenSky controls your home, music, video, apps and the web by voice. It is free software.

Say “OpenSky, make the living room cosy and play some soft jazz”. It starts planning while you are still speaking, does both things, and closes again.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/states-dark.png"><img src="docs/images/states.png" alt="OpenSky while listening, planning, finishing, answering, asking for confirmation and reporting an error"></picture>

## What it does

| | |
|---|---|
| **Home** | Talks to Home Assistant directly over its WebSocket. Lights, switches, scenes, covers, climate, vacuums. Devices report back before OpenSky says “done”. |
| **Music and video** | Any MCP player can take the role “Music” or “Video”. |
| **Web** | Searches through your own SearXNG instance, reads pages and names its sources. |
| **Pictures** | “What do you see?”, “what is in this picture?”: looks at the front window, the screen, a copied picture or a file. “Take a screenshot” saves it where macOS puts them and copies it. |
| **Apps** | Presses buttons and fills in fields through macOS Accessibility, with its own pointer, and checks at the control itself that it worked. If a click needs the mouse, it is put back right away. Say “show numbers”, then “click 7”, for anything hard to name. Long jobs run on until the goal shows on screen: it uses the menu bar, waits for pages, and takes another way when a step fails. |
| **Mac** | Bluetooth, Wi-Fi, dark mode, Night Shift, brightness and paired headphones directly, any page of System Settings, apps, windows, volume, clipboard, timers, calendar, reminders, notes. |
| **Workspace** | A window for search, background analyses, notes and activity (⌃⌥⇧Space). Its texts are German only for now. |
| **Everything else** | Every MCP server you connect. OpenSky searches their tools only when it needs one, so a hundred extra tools cost nothing. |

## Conversation

- **It waits for the thought, not for a fixed pause.** “Set a timer for …” keeps listening. “Turn off the light” is done.
- **Answers to “OpenSky” and to “Sky”.** Talk about the TV channel (“Sky Sport shows …”) does not start it.
- **Follow up without the wake word.** After a reply, a model on your Mac decides whether you mean OpenSky or the person next to you.
- **Interrupt any time.** Say “stop”, give a new order, click, or press Esc twice.
- **Corrections count.** “No, fifteen” changes the timer you just set. While a request is still running, “no, the green one” needs no wake word either.

## Fast and cheap

Measured on an M5 with DeepSeek V4.1 Flash through OpenRouter:

| | |
|---|---|
| End of speech to first text or finished action | 0.6 s median in spoken test dialogs, longer when a search or several steps are needed |
| Planning, single step | 420 to 450 ms median, 490 to 590 ms at the 90th percentile |
| Prompt tokens served from cache | 96 % |
| Cost per request | about $0.00005 to $0.00006 |
| Idle | about 0.5 % of one core, 19 MB, measured with a silent audio source |

These numbers come from one fixed provider. OpenRouter now chooses the provider unless you name one in Settings, so speed and price can differ.

How: connections stay open, the prompt prefix never changes, planning starts before you finish, a finished action needs no second model call, and sentences that worked before run without the model at all. A monthly limit (default $2) stops surprises.

## Install

You need macOS 26 or later on Apple silicon (developed and tested on 27.2), Xcode 26 or later, and an [OpenRouter](https://openrouter.ai) key. Any other service with the OpenAI chat format works too.

```sh
git clone https://github.com/notsurenaime/OpenSky.git
cd OpenSky
zsh scripts/build.sh
cp -R dist/OpenSky.app /Applications/
open /Applications/OpenSky.app
```

The setup window asks for the key, the microphone and, if you want app control, Accessibility. Home Assistant signs in through your browser.

Local builds are signed ad hoc, so macOS asks for permissions again after an update. `build.sh` uses an “Apple Development” certificate if you have one. A free Apple Account is enough: Xcode → Settings → Accounts → Manage Certificates. Without one, run `zsh scripts/identity.sh` once. That keeps the permissions too, but the keychain still asks once per build. To pick a certificate yourself: `SIGN_IDENTITY="…" zsh scripts/build.sh`.

| Shortcut | |
|---|---|
| ⌃⌥Space | Talk. Hold it to talk until you let go. |
| ⌃⌥Space twice | Type instead |
| ⌃⌥⇧Space | Open the workspace |
| Esc twice | Stop |

## Privacy and safety

- Speech is recognised on the Mac. Audio is never stored or sent.
- Overheard speech is judged on the Mac before any of it may reach the language model.
- Your request goes to the model as text, together with device names and, for app control, visible labels. Providers that keep or train on data are excluded.
- Sending, deleting, buying and publishing always need your yes. The rule is enforced in code, not by the model.
- Password fields are never touched. In terminals, password managers and banking apps every step needs your yes.
- Secrets live in the keychain. There is no telemetry.

Details: [docs/PRIVACY.md](docs/PRIVACY.md), [SECURITY.md](SECURITY.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Development

```sh
zsh scripts/test.sh     # offline tests, no devices, microphone or network
zsh scripts/build.sh    # builds and signs dist/OpenSky.app
```

| Folder | |
|---|---|
| [`Sources/OpenSkyCore`](Sources/OpenSkyCore) | Planner, tools, connections and voice logic. Testable without a screen. |
| [`Sources/OpenSky`](Sources/OpenSky) | The app: capsule, microphone, pointer, windows |
| [`Sources/opensky-cli`](Sources/opensky-cli) | The same engine on the command line, for tests and measurements |
| [`Tests`](Tests) | Offline tests |
| [`docs`](docs) | Architecture, privacy, pictures |

See [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request.

## License

[GNU AGPL 3.0 or later](LICENSE). You may use, change and share OpenSky. If you distribute a modified version, or let people use one over a network, you must offer them its complete source under the same license.

OpenSky is an independent project. It is not affiliated with OpenAI, Home Assistant, the OpenSky Network or OpenSkydive.
