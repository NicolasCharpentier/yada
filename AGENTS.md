# Yada

Local voice dictation for macOS, in Blood (pinned in `app/package.blood`), C, Objective-C and Metal.
Two principles: **opinionated** (few settings, strong choices) and **efficient** (it maintains itself).

## Read first
- [app/README.md](app/README.md): build, test, measure, architecture.
- [app/NOTES-BLOOD.md](app/NOTES-BLOOD.md): traps of the language, of the canvas and of macOS.

## Loop
From `app/`, with `export PATH="$HOME/.blood/bin:$PATH"`:
`blood check`, then `blood build -o build/yada`, then `blood test`. For anything visual, also
`./build/yada --capture --theme gallium` (exit code 1 if a shader fails; tests do not compile shaders).

## Rules
- Code, comments, logs and docs are in English. The interface is moving to English: the setup page is, the rest is still in French.
- The outlet protocol (`app/OUTLET.md`) has clients in other repositories: a change breaks them.
- These French names are formats that existing files rely on. Never rename them: `historique.jsonl` and
  `dernieres-dictees.json` with their keys, `Application Support/yada/modeles`.
- A theme is a pure function of `State`: same state, same frame. No hidden memory.
- `Session` is pure too: behaviors are tested without a window.
- The settings interface is keyboard first: everything works without a mouse, and a click does the same.
- Never commit personal recordings, transcripts, or anything from `~/Library/Application Support/yada/`.
