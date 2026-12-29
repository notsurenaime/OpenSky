# Architecture

```
microphone → Ear → TurnTaker → Session → Assistant → tools
             on-device ASR      who speaks   UI state    plan, act      Home, Music, Video, Web, Screen, Mac, MCP …
```

- **`OpenSkyCore`** holds everything that can be tested without a screen.
- **`OpenSky`** is the app: logo, capsule, pointer, settings.
- **`opensky-cli`** uses the same engine: `ask`, `connections`, `eval`, `hear`, `voices`.

## Folders

| `Sources/OpenSkyCore` | |
|---|---|
| `Assistant` | Planner, engine, model client, plan cache, background jobs |
| `Voice` | Recognition and turn taking |
| `Screen` | Reading windows, acting in them, checking the effect |
| `Home` | Home Assistant |
| `Connections` | MCP servers and import |
| `Tools` | Mac, media, web, pictures, calendar, timers, notes |
| `Workspace` | Project and file search |
| `Support` | Settings, secrets, JSON, logs |

| `Sources/OpenSky` | |
|---|---|
| `Capsule` | Logo, capsule and session state |
| `Voice` | Microphone and spoken replies |
| `Control` | Pointer, numbers, control check |
| `Windows` | Settings and workspace |
| `Support` | Hotkeys, notifications, pictures for the README |

## Decisions

**Turn taking is logic, not a timer.** `TurnTaker` gets words and silence and decides. Unfinished sentences wait, finished ones do not. It checks that the recogniser has covered all speech before it commits.

**Planning runs ahead.** A likely end of sentence starts the model call. Planning has no side effects. If you keep talking, the result is thrown away.

**One call per action.** A tool reports whether its result is final. Then the turn ends without asking the model again.

**The prompt prefix is byte-stable.** Tools, rules, notes and device lists come first and change rarely. Time and live state come last. That is why nearly all prompt tokens come from the cache.

**The plan cache learns only safe sentences.** It stores plans the model made, that worked, for sentences that stand on their own. “Turn it off” is never stored. A correction within 20 seconds removes the entry.

**A step counts only if its own control says so.** `Effect` compares the window before and after. A switch has to flip, a field has to hold the text, a list has to move in the right direction. A clock that ticks elsewhere proves nothing. Each step also checks that the same window is still in front.

**Shortcuts are characters, not positions.** `KeyMap` asks the active keyboard layout which key produces a character, so ⌘Z works on German and French keyboards.

**Noise is what never pauses.** The loudness floor is the quietest moment of the last three seconds. If noise still hides the end of a sentence, it ends once no new words arrive.

**Home Assistant is mirrored.** One WebSocket keeps all states current. After a change OpenSky waits for the device to report the new state.

**Nothing is drawn without a reason.** The logo is a glass lens that a small Metal shader draws ([Lens.swift](../Sources/OpenSky/Capsule/Lens.swift)). Frames are drawn only while someone talks, a task runs or the lens is still settling. At rest the last frame stands and the app sleeps. Silence is not sent to the recogniser while nobody talks to OpenSky.

**Opening is not finishing.** An opened app or page ends a request only if opening was the request. A failed step on this Mac goes back to the planner, which takes another way. Refusals, lost connections and a person who takes over still stop the job, as do 80 steps, 15 minutes or six failures in a row.

**Settings have a front door.** `SystemTool` switches Bluetooth, Wi-Fi, appearance, Night Shift and brightness itself and reads the state back. Apart from Wi-Fi and paired devices these use private system functions, looked up by name, so a system without them only loses that switch.

## Known limits

- Long jobs are scored on a pretended Mac (`opensky-cli jobs`): 11 of 11 in three rounds. That shows planning and recovery, not how well a real app describes its controls.
- Follow-ups without the name: 27 of 28 were accepted and 20 of 22 remarks to other people ignored.

- Apple's fast recogniser works in blocks of about a second. In 1 of 32 measured alignments the last short word was lost. OpenSky then asks again instead of guessing.
- “OpenSky” is matched by sound, because recognisers spell it in many ways. The robotic system voices are still misheard often. “Pixel” is easier to recognise. Other names can be added, but test them first with `opensky-cli voices`.
- In loud steady noise (speech about 12 dB louder) one of four test sentences lost its wake word. Quieter fans and hum caused no misses.
- “Sky” alone was recognised in 33 of 36 synthetic German recordings. Of 16 unrelated sentences one was taken for a call: “Ski, Snowboard und Schlitten …”.
- A correction without the wake word is judged on the Mac. With 43 test sentences, 22 of 23 corrections were accepted and 16 of 20 remarks to other people were ignored.
- Spoken replies have an echo guard based on text. There is no acoustic echo cancellation.

## Testing

```sh
zsh scripts/test.sh                       # offline tests
swift run -c release opensky-cli jobs     # long jobs on a pretended Mac, needs a key
swift run -c release opensky-cli eval 2   # spoken requests against simulated devices, needs a key
swift run -c release opensky-cli meant correct "turn on the red light" "no, the green one"
swift run -c release opensky-cli voices /tmp/clips fast "OpenSky" "OpenSky, turn off the light"
OPENSKY_HOME=/tmp/sky .build/release/OpenSky --simulate clip.aiff   # whole app, recording instead of microphone
.build/release/OpenSky --pose /tmp/shots dark                       # pictures of every state
open -n -W dist/OpenSky.app --args --check /tmp/check.txt            # clicks and types in a real test window, needs Accessibility
```

`OPENSKY_HOME` moves settings, plans and logs to another folder.

## Playback confirmation and desktop actions

A NotchMusic command may return a playback receipt. The fast path requires
Pear, a nonempty track ID, an unpaused output and evidence from audio or
progress. OpenSky rejects stale, stopped and contradictory receipts. Other
players use status reads with increasing intervals and the expected ID when
available. No command is resent by the verification loop. The music_start
event measures service time separately from extra verification time. An
inline confirmation can include renderer startup in service_ms. Neither
duration measures time to the first audible sample.

Desktop calls that share focus (mac, settings, picture, screen) run in
order. Other independent services may run concurrently. A failed operation
blocks later operations in the same desktop batch. Before acting, OpenSky
rechecks the window, page, target identity, focus and protected controls.
AX identifiers stay local. OCR is read again for an OCR target. A failed
wait cannot authorize subsequent steps. A missing window after an action
leaves the result unconfirmed. This can also happen for intentional closes.

The screen event contains verification time and read count. Slow or
incomplete accessibility reads emit ax_scan with timing, node count and
completeness, without labels or field contents. The native --check command
uses a separate frontmost test window and temporarily moves the pointer.
Run checks one at a time and isolate them from real activity logs with
OPENSKY_HOME. Compare multiple runs of the same scenarios on the same Mac.

### Workspace in 0.2.0

The menu and Control-Option-Shift-Space open the same native window. Command-1
through Command-4 switch views. The voice hotkey has its own Carbon event ID.
Use the workspace pose option to render all four views offscreen in an isolated
OPENSKY_HOME. A real user's project names can appear in the search view.

- WorkspaceIndex holds names and URLs in memory. A small project, app and settings
  index loads first. A bounded breadth-first scan of Code, Projects and Developer
  builds an inverted index of adjacent UTF-8 bytes. The rarest pair narrows the
  candidates before full substring verification. Spotlight supplements these
  results after the user stops typing. Each query owns its cancellable task.
- Project inspection resolves one known directory and runs status, log, diff
  statistics and a bounded read of existing log tails concurrently. No build is
  executed. A local report can be transferred to a draft for deliberate submission.
  FocusContext reads AX attributes of the original application. Selection requires
  a dedicated tool call. Sending workspace information to the model is gated.
- Assistant merges identical independent reads within a batch. Web search may
  retry once after a transport failure. Rechecking the monthly meter before each
  request limits overshoot. Already in-flight calls can still incur charges.
- JobQueue holds two independent read-only conversations and up to ten active
  jobs. They have no general device tools, notes, desktop state or nested jobs.
  Web tools require the web flag. Streams report changes to the UI. The optional
  private archive stores at most 40 entries. Interrupted work is never replayed
  automatically. Jobs are cancelled at shutdown.
- LifeLog uses the existing Codex HTTPS endpoint and in-memory headers on demand.
  Only time_usage with grouped minutes and a 1–31 day Berlin range is exposed.
  Notes are managed separately. Signals uses opt-in local notifications for
  jobs, cost thresholds and upcoming events. Calendar titles stay out of alerts.
- Report.streaming reads production timing logs only. Player-side first signal,
  playback position and verification are distinct from acoustic output. Timers
  exclude voice recognition and model planning.

Run the optional integration tests only with a separate OPENSKY_HOME and
SKY_WORKSPACE_SMOKE=1. They inspect this checkout and request grouped Lifelog
minutes using the local Codex connection. The default tests use fixtures.
