# Contributing

Issues and pull requests are welcome.

- Run `zsh scripts/test.sh`. For changes to prompts or tools, run `opensky-cli eval` too and include the result.
- Tests must not touch real devices, the microphone or the network.
- Every user-facing text exists in German and English: `L("deutsch", "english")`.
- New actions that send, delete, publish or cost money must return `.confirm` from `risk`.
- No secrets, private host names or recordings of real people in the repository.

Contributions are licensed under the AGPL 3.0 or later, like the rest of the project.
