# Architecture

```
microphone → Ear → TurnTaker → Session → Assistant → tools
             on-device ASR      who speaks   UI state    plan, act      Home, Music, Video, Web, Screen, Mac, MCP …
```

- **`OpenSkyCore`** holds everything that can be tested without a screen.
- **`OpenSky`** is the app: logo, capsule, pointer, settings.
- **`opensky-cli`** uses the same engine: `ask`, `connections`, `eval`, `hear`, `voices`.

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

**Nothing is drawn without a reason.** The logo is a glass lens that a small Metal shader draws ([Lens.swift](../Sources/OpenSky/Lens.swift)). Frames are drawn only while someone talks, a task runs or the lens is still settling. At rest the last frame stands and the app sleeps. Silence is not sent to the recogniser while nobody talks to OpenSky.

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
