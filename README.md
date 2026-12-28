# BitChord N

BitChord for iPhone, with NetEase Cloud Music as its source of sound.

It is a separate app from [BitChord](https://github.com/lalith14/BitChord), with its own name, ID, downloads and settings. Both can be on the same iPhone.

## Where things come from

| Part | From |
|---|---|
| Search, Home, recommendations, library, playlists | YouTube Music |
| Sound | NetEase first, YouTube when NetEase doesn't have the song or is slow |

When a film song comes in several languages, the app picks the one you tapped. If it can't tell which is right, YouTube plays.

## Install

1. In Feather, add this source: `https://raw.githubusercontent.com/lalith14/bitchord-netease/feather-source/source.json`
2. Sign and install **BitChord N**.

## Good to know

- NetEase is asked through [ncm.squid.wtf](https://ncm.squid.wtf), which is not an official NetEase service. It sees the song names and can slow down or stop at any time.
- Songs belong to NetEase and their rights holders. Check their terms before you use this.

## Credits

- [BitChord](https://github.com/K007-K/BitChord) by Karthik (K007-K), GPL-3.0. This is a modified version of it: see [LICENSE](LICENSE).
- The NetEase lookup is adapted from [sheem-netease](https://github.com/deeeeone/sheem-netease) by deeeeone, MIT.
- Everything else it builds on is in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
