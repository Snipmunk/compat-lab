# Snipmunk compatibility lab

[Snipmunk](https://snipmunk.app) is a text expander for Android, Windows, macOS, Linux and browsers. It has to work in
every program people type in. This repository starts test computers on GitHub-hosted runners, installs the published
Snipmunk builds there and checks that shortcuts expand in real programs.

- `.github/workflows/desk.yml` starts one test computer ("desk") on request and ends it when nobody uses it.
- `desk/` holds the small control server that runs on it: screenshot, keyboard, mouse, commands, files. It listens on
  the local interface only, is reached through a temporary tunnel and answers only with a token.

The desks hold no accounts, no customer data and no private keys. Everything on them is test data and disappears with
the runner.
