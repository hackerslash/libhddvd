# libhddvd

[![libhddvd](https://github.com/hackerslash/libhddvd/actions/workflows/lib.yml/badge.svg)](https://github.com/hackerslash/libhddvd/actions/workflows/lib.yml)

A C library that plays HD DVDs, menus included, in any media player: what libbluray is to Blu-ray and libdvdnav
to DVD.

The library reads the disc (an `.iso` image, a folder, or any image the host can read through a callback, such
as one over the network), decrypts AACS discs, and runs HD DVD Advanced Content (the playlist, the Title Timeline
and the disc's HDi applications: markup, scripts, animations, menu sounds, games) and Standard Content (the
`HVDVD_TS` navigation commands, button menus and sub-picture subtitles). It tells the host's player
what to play: byte ranges of the disc's EVOB files, which are MPEG-2 program streams any FFmpeg-based player
decodes. It draws the menus and subtitles into a graphics plane the host puts over the video, and gives the
layouts and levels for picture-in-picture and commentary audio.

It has no dependency on any player; [isoplay](https://github.com/hackerslash/isoplay) uses it with mpv.

## Use

```c
#include <hddvd.h>

hddvd_options_t o = {.path = "disc.iso"};
hddvd_t *h = hddvd_open(&o);
for (;;) {
    hddvd_step(h);                      /* run the disc; then again after hddvd_next_due() µs */
    hddvd_out_t out;
    while (hddvd_take(h, &out)) {       /* what to play, select, pause, lay out */
        if (out.kind == HDDVD_OUT_PLAY) { /* play bytes [out.start, out.end) of HVDVD_TS/<out.evob> */ }
    }
    hddvd_render(h, plane, stride);     /* the menus and subtitles, premultiplied BGRA over the video */
    hddvd_set_pts(h, player_pts_90khz); /* where the player is */
}
```

The whole API is in [`include/hddvd.h`](include/hddvd.h); [`examples/play.c`](examples/play.c) is a complete
program:

```sh
cc examples/play.c $(pkg-config --cflags --libs libhddvd) -o play && ./play disc.iso
```

Remote control keys go in with `hddvd_key` (Annex V key codes, `HDDVD_VK_*`), the mouse with `hddvd_mouse`. The
host reads disc files through `hddvd_file_*`, which decrypt as they read. For a track menu, `hddvd_tracks` lists
the audio and subtitle streams of what plays (and, in a Standard Content angle block, its angles), and
`hddvd_select` picks one the way the disc's own menus do.

## Build

With [Zig](https://ziglang.org) 0.17:

```sh
zig build                                   # zig-out/lib, zig-out/include/hddvd.h, zig-out/lib/pkgconfig
zig build -Dtarget=x86_64-windows-gnu       # hddvd.dll
zig build test                              # unit tests
zig build render                            # hddvd-render: plays a disc headless, saves the menus as images
```

`tools/make_test_disc.py OUT` writes a small Standard Content and an Advanced Content test disc (needs ffmpeg).
The Standard Content intro is a menu: two buttons, Play (the feature) and Replay, held on a still until one is
pressed. The feature's chapter 2 is an angle block of two angles.

Linux needs `libasound2-dev` (menu sounds). Builds for macOS, Windows and Linux are attached to each
[release](https://github.com/hackerslash/libhddvd/releases).

## Encrypted discs

AACS discs need the disc's key in a key database, `KEYDB.cfg` (the libaacs format: one line per disc,
`<disc ID> = <title> | V | <volume unique key>`), at `hddvd_options_t.keydb` or where libaacs looks:

| System | Location |
|---|---|
| macOS | `~/Library/Preferences/aacs/KEYDB.cfg` or `~/.config/aacs/KEYDB.cfg` |
| Windows | `%APPDATA%\aacs\KEYDB.cfg` |
| Linux | `~/.config/aacs/KEYDB.cfg` |

When the key is missing, `hddvd_open` fails and the log names the disc ID to look for.

## Trick play

Forward only. The remote's `HDDVD_VK_FF` steps through 2×, 4×, 8× and 16×, `HDDVD_VK_SF` through ½× and ¼×,
each then back to normal; `HDDVD_VK_STEP_NEXT` / `HDDVD_VK_STEP_PREV` pause and show the next or previous frame.
Discs can catch these keys, or call `Playlist.fastForward`, `slowForward` and `stepForward` / `stepBackward`
themselves; Standard Content discs that prohibit scanning ignore them. Either way the host is told through
`hddvd_take`:

- `HDDVD_OUT_SPEED`: play at `value / 1000` times normal speed (1000: normal again);
- `HDDVD_OUT_STEP`: from a pause, show the next (`value` 1) or previous (-1) frame.

Play and Pause return to normal speed (on Advanced Content discs, a new title too). Reverse speeds are not offered.

## Persistent storage

What discs save (game scores, bookmarks, settings) is kept between sessions in one file:
`~/Library/Application Support/libhddvd/storage.bin` on macOS, `%APPDATA%\libhddvd\storage.bin` on Windows,
`$XDG_DATA_HOME/libhddvd/storage.bin` (or `~/.local/share/...`) elsewhere. `HDDVD_STORAGE` names another file.

## Debugging

`HDDVD_TRACE=1` logs every exception the disc's scripts throw, caught or not.

## Content trust

Advanced Content is untrusted by default. Disc, File Cache and in-memory session storage are available. Network
downloads and script diagnostics are disabled, and playlists requesting a streaming buffer are rejected; set
`trust_content` only for content you trust. Disc signatures are not verified.

## Spec coverage

Based on the HD DVD specification from https://github.com/amp64/hddvd-docs. The navigation, markup, timing and
script APIs are implemented; a few details may differ, and where discs rely on a different behaviour than the
spec describes, the library follows the discs. Not implemented yet:

- Standard Content: angle blocks whose angles are interleaved (seamless angle change) play as stored, all angles
  mixed; karaoke and parental management are not implemented.
- Timed layout changes land at once; the sub video's luma key is not applied.

Advanced Content (HDi):

- Network: HTTP requests, network data sources, streamed secondary video and cookies (Annex Y). Scripts see an
  offline player.
- Advanced Subtitles.
- Playing Standard Content from Advanced Content (`StandardContentPlayer.play` does nothing).
- Secondary video played from a file by script (`SecondaryVideoPlayer.play`), and clips with `sync="none"`.
- Reverse trick play (fast and slow reverse): forward speeds, slow motion and frame steps both ways do play.
- Video capture (`MainVideo.capture`) and image scaling (`changeImageSize`).
- The markup audio object (`audio/x-wav` objects in a page).
- Full Restricted Mode (Annex X), including signature authentication and read-only arbitrary XML documents.
  Network resource access is restricted by default; see `trust_content`.

Decryption (AACS):

- Segment and sequence keys, and audio-only title keys (no known disc uses them).
- Keys from a drive or device keys: a key database (`KEYDB.cfg`) is required.
- Recordable discs (UDF VAT or sparable partitions).

### Differences from the spec

Where discs were authored against players that behave differently from the specification, the library follows
the discs:

- `Chapter.number`, and the chapter event's `oldValue`/`newValue`, count from 0 (the chapter's index in
  `Title.chapters`). The spec numbers chapters from 1.
- An application's scripts run as one program, in manifest order, rather than as separate scripts: a script may
  use a variable that a later one declares.
- An explicit `navUp`/`navDown`/… of `none` blocks that direction; the spec treats `none` like an unset value.
- `getProperty("backgroundImage")` returns absolute URIs, not the URI as written.
- `changeLayout`'s crop rectangle applies to the scaled video.
- Scripts may use `arguments` and `caller` on functions, which older script engines provided.
- Playlists and markup are parsed leniently (for example integers where the spec has booleans).
- Boolean arguments of DOM methods (`useCapture`, `deep`…) default to false when missing; the spec's argument
  rules would throw.
- `document.createElement` on a page creates an element in the page's namespace, so it is laid out.
- A scheduled event exactly at the time a jump or a title starts from does not fire (discs resume at the time an
  event fired and would get it again); one at 00:00:00:00 fires when a title starts from its beginning.
- A title's first track events go only to the applications running before the title began.
- An `application_end` sent because the title ended or a jump left it cannot be cancelled: the title has already
  changed.
- `dispatchEvent` always returns true: events reach each application later, as queued work items.

## Credits

Thanks to the authors of [vlc-hddvd](https://github.com/chubiduwa/vlc-hddvd), whose HD DVD code libhddvd
includes. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) has the licenses of the code in the binaries
(QuickJS-ng, RtAudio, stb).

## License

LGPL 2.1 or later.
