![Orange and blue sound waves above a trackpad with three glowing fingertips on it](docs/cover.png)

# Set

A two-deck DJ app with no controller. You already have one: it's the trackpad.

Drop a song on each half of the window. Then hold a key, and the trackpad turns into something else:

| Hold | And your fingers are on |
|---|---|
| **Option** | Deck A's fader, the crossfader and Deck B's fader |
| **Control** | The two filters |
| **Shift** + click | Play, pause and back to the start |
| **Command** + click | A 4 by 4 grid of sound pads |

Every finger counts, so you can ride both faders at once.

**Any time:** `W` and `S` change Deck A's tempo, `↑` and `↓` change Deck B's. `A` or `B` matches that deck to the other one.

## Build it

```sh
./build.sh    # builds ~/Applications/Set.app
```

It reads the trackpad through a private Apple framework, so a macOS update could break it. The two built-in songs aren't in git.
