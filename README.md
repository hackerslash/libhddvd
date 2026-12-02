# libhddvd

[![libhddvd](https://github.com/hackerslash/libhddvd/actions/workflows/lib.yml/badge.svg)](https://github.com/hackerslash/libhddvd/actions/workflows/lib.yml)

A C library that plays HD DVDs, menus included, in any media player: what libbluray is to Blu-ray and libdvdnav
to DVD. It has no player dependency; [isoplay](https://github.com/hackerslash/isoplay) uses it with mpv.

## What it plays

- **Advanced Content (HDi)**, the interactive menus of most studio discs: the playlist and Title Timeline,
  markup, scripts, animations, menu sounds, games, picture-in-picture and commentary audio, and what discs save
  (kept between sessions).
- **Standard Content**, the DVD-style discs: navigation commands, button menus, stills, angle blocks and
  sub-picture subtitles.
- **Encrypted (AACS) discs**, with the disc's key in a `KEYDB.cfg`.
- From an `.iso`, a disc folder, or any image the host reads through a callback (over the network, say).

The host's player gets byte ranges of the disc's EVOB files (MPEG-2 program streams FFmpeg decodes) and a
graphics plane with the menus and subtitles to put over the video. Track menus, trick play (fast forward, slow
motion, frame steps) and angles go through the same API.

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

The whole API is in [`include/hddvd.h`](include/hddvd.h): keys (`hddvd_key`, Annex V codes) and the mouse
(`hddvd_mouse`), disc files (`hddvd_file_*`, decrypted as they are read), and the track menu (`hddvd_tracks`,
`hddvd_select`). [`examples/play.c`](examples/play.c) is a complete program.

## Build

With [Zig](https://ziglang.org) 0.17 (Linux also needs `libasound2-dev`):

```sh
zig build                                   # zig-out/lib, zig-out/include/hddvd.h, zig-out/lib/pkgconfig
zig build -Dtarget=x86_64-windows-gnu       # hddvd.dll
zig build test                              # unit tests
zig build render                            # hddvd-render: plays a disc headless, saves the menus as images
python3 tools/make_test_disc.py OUT         # small Standard and Advanced Content test discs (needs ffmpeg)
```

Builds for macOS, Windows and Linux are attached to each [release](https://github.com/hackerslash/libhddvd/releases).

## Notes

- **Keys**: `KEYDB.cfg` in the libaacs format, at `hddvd_options_t.keydb` or where libaacs looks
  (`~/.config/aacs/`, `~/Library/Preferences/aacs/` on macOS, `%APPDATA%\aacs\` on Windows). When the key is
  missing, `hddvd_open` fails and the log names the disc ID.
- **Saved data** goes to `storage.bin` under `~/Library/Application Support/libhddvd/`, `%APPDATA%\libhddvd\` or
  `$XDG_DATA_HOME/libhddvd/`; `HDDVD_STORAGE` names another file.
- **Trust**: Advanced Content is untrusted by default (no network, no script diagnostics); set `trust_content`
  only for content you trust. Disc signatures are not verified.
- `HDDVD_TRACE=1` logs every exception a disc's scripts throw.

## Not supported

- Network features (U-Control online content, streamed video, cookies): scripts see an offline player.
- Advanced Subtitles (the HDi text format; sub-picture subtitles play), reverse trick play, video capture and
  image scaling, markup audio objects, full Restricted Mode, secondary video started by script or with
  `sync="none"`, timed layout transitions and the sub video's luma key, and Standard Content started from HDi.
- Standard Content: interleaved (seamless) angle blocks play all angles mixed; karaoke, parental management.
- AACS without a key database (drive or device keys), segment keys, recordable discs.

Built from the HD DVD specification at [amp64/hddvd-docs](https://github.com/amp64/hddvd-docs); where discs
rely on players that behave differently, the library follows the discs
([details](docs/spec-differences.md)).

## Credits

Thanks to the authors of [vlc-hddvd](https://github.com/chubiduwa/vlc-hddvd), whose HD DVD code libhddvd
includes. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) has the licenses of the code in the binaries
(QuickJS-ng, RtAudio, stb).

## License

LGPL 2.1 or later.
