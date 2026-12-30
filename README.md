![Two song waveforms above a pair of decks and a mixer](docs/app.png)

# Set

**Alpha:** it works, but it's rough and features may be missing.

A DJ app where your trackpad is the mixer. Drop a song on each side, hold a key, and move your fingers.

| Hold | Your fingers control |
|---|---|
| **Option** | Both volumes and the crossfader |
| **Control** | The filters |
| **Shift** + click | Play, pause, restart |
| **Command** + click | 16 sound pads |

`W` `S` and `↑` `↓` change the speed of each song. `A` or `B` matches the beat.

**[Download for Mac](https://github.com/zacfink/apps/releases/latest/download/Set.zip)** (Apple silicon or Intel, macOS 13 or later)

Drag it to Applications and open it. The first time, macOS blocks it: go to **System Settings › Privacy & Security** and press **Open Anyway**.

Or build it yourself with `./build.sh`.

It uses a private Apple framework, so a macOS update could break it.
