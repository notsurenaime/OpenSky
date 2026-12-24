# Privacy

| Data | Where it goes |
|---|---|
| Microphone audio | Apple's recogniser on this Mac. Not stored, not sent. |
| Speech before the wake word | Recognised in memory and dropped. |
| Speech in the follow-up window | Judged by Apple's model on this Mac. Only sentences meant for OpenSky continue. |
| Your request as text | The language model you configured. |
| Device names, states, notes, front app name | Sent with a request, because planning needs them. |
| Visible labels of the front window | Only when a request needs app control. Password fields are never read. |
| Picture of the front window | Only for apps that do not describe their controls, and only if macOS allows it. Text is read on this Mac, then the picture is dropped. The text is treated like visible labels. |
| Search terms | Your SearXNG instance. |
| Keys and tokens | Login keychain. |
| Event log (`~/Library/Logs/OpenSky/events.jsonl`) | On this Mac. Timings and error types, no content. |
| Conversation log | Off by default. On this Mac when you switch it on. |
| Learned plans and notes (`~/Library/Application Support/OpenSky`) | On this Mac. Clear them in Settings. |

With OpenRouter, OpenSky asks for providers that do not collect data (`data_collection: deny`). There is no telemetry and no account.
