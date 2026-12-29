# Privacy

| Data | Where it goes |
|---|---|
| Microphone audio | Apple's recogniser on this Mac. Not stored, not sent. |
| Speech before the wake word | Recognised in memory and dropped. |
| Speech in the follow-up window | Judged by Apple's model on this Mac. Only sentences meant for OpenSky continue. |
| Your request as text | The language model you configured. |
| Device names, states, notes, front app name | Sent with a request, because planning needs them. |
| Visible labels of the front window | Only when a request needs app control. Password fields are never read. |
| Picture of the front window, to find controls | Only for apps that do not describe their controls, and only if macOS allows it. Text is read on this Mac, then the picture is dropped. The text is treated like visible labels. |
| Pictures you ask about (window, screen, clipboard, file) | The language model you configured, and only when a request needs them. Password managers and OpenSky's own windows are left out. A picture stays in memory for the next follow-ups, at most three minutes after the last turn. Switch it off under Settings → General. |
| Screenshots you ask for | The screenshot folder of this Mac and the clipboard. Not sent. |
| Search terms | Your SearXNG instance. |
| Keys and tokens | Login keychain. |
| Event log (`~/Library/Logs/OpenSky/events.jsonl`) | On this Mac. Timings, loudness, counts and error types, no words. |
| Test mode | Only when you start it (“start test mode” or the menu). For one hour the conversation log runs as well, including sentences in the follow-up window that turn out not to be meant for OpenSky. Ends by itself. |
| Conversation log | Off by default. On this Mac when you switch it on. |
| Background jobs | Request and result stay in memory. With “save jobs” on, the last 40 are kept on this Mac. The request goes to the language model, web research only if you allow it. |
| Screen time from Lifelog | Off by default. Read from your own Lifelog server as minutes per group. Goes to the language model only after your yes. |
| Learned plans and notes (`~/Library/Application Support/OpenSky`) | On this Mac. Clear them in Settings. |

With OpenRouter, OpenSky asks for providers that do not collect data (`data_collection: deny`). There is no telemetry and no account.
