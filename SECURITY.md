# Security

Please report vulnerabilities privately through GitHub's “Report a vulnerability” on this repository, not in a public issue.

## What OpenSky defends against

- **Instructions hidden in content.** Web pages, search results, window text and tool results are data. The model is told so, but the important part does not rely on the model: risky steps are detected in code and shown to you with their exact content.
- **Wrong clicks.** Before every step the window is read again and the control is found again. If it changed, nothing is clicked. If you click or type, OpenSky stops.
- **Smuggling data out.** Once text from outside is part of a conversation, opening an address that nobody named, or keeping a lasting note nobody asked for, needs your yes.
- **Accidental approval.** Only a whole utterance that is nothing but a yes approves. OpenSky ignores its own voice.
- **Private addresses.** Page reading refuses local and private network addresses, also after redirects.
- **Secrets in the wrong place.** Keys and tokens live in the login keychain. Logs contain no spoken or written content unless you switch the conversation log on.

## What it cannot promise

- Detection of risky controls uses their labels. An unlabelled or misleading button can slip through. Watch the pointer.
- MCP servers you connect run with your user rights. Only connect servers you trust.
- A reachable microphone hears everyone. Anyone in the room can give orders. Risky ones still ask for a yes, but that yes can be spoken too.
