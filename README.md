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

```sh
./build.sh    # makes ~/Applications/Set.app
```

It uses a private Apple framework, so a macOS update could break it.
