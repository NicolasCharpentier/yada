# Yada: Yet Another Dictation App

Voice dictation for macOS, 100% local. Press Option+Space (or the shortcut you choose), talk, and your words appear live at the
bottom of the screen. Press it again to review them, then Enter sends them to the app you were in.

- **Live text.** A streaming model shows words as you speak; a more precise one rereads each sentence.
- **Local.** Audio and text never leave your Mac.
- **Opinionated.** Few settings, strong defaults, keyboard first.
- **French and English**, even mixed. The interface is in English.

> Work in progress. There is no installer yet: you build it from source, on an Apple Silicon Mac with
> macOS 15 or later.

## Build and install

You need the Xcode command line tools, `cmake`, `ninja`, [Blood](app/README.md#install-blood) 0.0.23,
and 3.1 GB of disk. At first launch, Yada downloads its two models from Hugging Face (no account) into
`~/Library/Application Support/yada/modeles/`; it is the only thing it ever fetches:

| Model | File |
|---|---|
| [handy-computer/nemotron-3.5-asr-streaming-0.6b-gguf](https://huggingface.co/handy-computer/nemotron-3.5-asr-streaming-0.6b-gguf) | `nemotron-3.5-asr-streaming-0.6b-Q8_0.gguf` |
| [handy-computer/cohere-transcribe-2.0-gguf](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf) | `cohere-transcribe-2.0-Q8_0.gguf` |

```sh
./install.sh                   # sets up local signing, builds, installs to /Applications/Yada.app and launches
```

For local development (without touching `/Applications/Yada.app`):

```sh
app/scripts/setup-signing.sh   # once: a local certificate, so that macOS remembers the permissions
./run-app.sh                   # builds, signs and launches app/build/Yada.app
```

## Uninstall

Settings, then "Uninstall Yada": your dictations, settings, models and permissions are deleted, then the app
itself is moved to the Trash. Without a window: `/Applications/Yada.app/Contents/MacOS/yada --uninstall --yes`.

## What is in here

| Folder | Content |
|---|---|
| [app/](app/README.md) | The app, written in [Blood](https://github.com/anomalyco/blood), with C, Objective-C and Metal |
| [vendor/](vendor/README.md) | `transcribe.cpp`, the engine that runs the models, with a small patch |
| `showcase.sh` | Every window of a theme at once, to work on the design |

Another app can borrow Yada's microphone and transcription through a local WebSocket: see
[OUTLET.md](app/OUTLET.md).

## License

[0BSD](LICENSE): do what you want with it. `vendor/` keeps its own licenses (MIT), and so do the models.
