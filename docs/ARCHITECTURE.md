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

**Home Assistant is mirrored.** One WebSocket keeps all states current. After a change OpenSky waits for the device to report the new state.

**Animations belong to the window server.** The logo is built from Core Animation layers. The app process sleeps while it moves, and silence is not sent to the recogniser while nobody talks to OpenSky.

## Known limits

- Apple's fast recogniser works in blocks of about a second. In 1 of 32 measured alignments the last short word was lost. OpenSky then asks again instead of guessing.
- With synthetic voices, “Pixel” was recognised in 9 of 9 cases and “OpenSky” in 8 of 9. Other names can be added, but test them first with `opensky-cli voices`.
- Spoken replies have an echo guard based on text. There is no acoustic echo cancellation.

## Testing

```sh
zsh scripts/test.sh                       # offline tests
swift run -c release opensky-cli eval 2   # spoken requests against simulated devices, needs a key
swift run -c release opensky-cli voices /tmp/clips fast "OpenSky" "OpenSky, turn off the light"
OPENSKY_HOME=/tmp/sky .build/release/OpenSky --simulate clip.aiff   # whole app, recording instead of microphone
.build/release/OpenSky --pose /tmp/shots dark                       # pictures of every state
```

`OPENSKY_HOME` moves settings, plans and logs to another folder.
