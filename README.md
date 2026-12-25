# Set

A two-deck DJ app for Mac. Hold a key and the trackpad becomes the mixer, reading where each finger is.

| Hold | Trackpad does |
|---|---|
| Option | Deck A fader, crossfader, Deck B fader |
| Control | Filters for Deck A and Deck B |
| Shift + click | Play, pause, back to start |
| Command + click | 4 by 4 sound pads |

Drop an audio file on either half of the window to load that deck.

```sh
./build.sh    # builds ~/Applications/Set.app
```

It reads the trackpad through a private Apple framework, so a macOS update could break it. The icon comes from `letter-icons`. The two built-in songs (`songs/`) are not in git.
