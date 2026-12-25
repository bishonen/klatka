# What Klatka uses from others

Klatka's own code is under the MIT licence (see `LICENSE`). The parts below keep their own.

## Inside the app

| Part | Licence | What it does |
|---|---|---|
| [ffmpeg](https://ffmpeg.org) 8.1.4 | LGPL 2.1 or later | Reads videos and makes the small working copies. Built unchanged by `scripts/fetch-tools.sh` without any GPL parts. It is a separate program that you can replace: `Klatka.app/Contents/Helpers/ffmpeg`. Source address, build options and licence text are in `Contents/Resources/Licences` |
| [ExifTool](https://exiftool.org) 13.71 by Phil Harvey | Same terms as Perl (Artistic License or GPL) | Reads dates and places |
| [Natural Earth](https://www.naturalearthdata.com) | Public domain | Coastlines and borders on the maps |

## Downloaded at the first start

`Models.swift` pins the exact version and checksum of every model.

| Part | Licence | What it does |
|---|---|---|
| [SigLIP 2](https://huggingface.co/google/siglip2-base-patch16-256) by Google, [Core ML version](https://huggingface.co/FluidInference/siglip2-base-patch16-256-coreml) by FluidInference | Apache 2.0 | Knows what a picture shows |
| [Depth Anything V2 Small](https://huggingface.co/apple/coreml-depth-anything-v2-small), Core ML version by Apple | Apache 2.0 | Estimates how far away things are |
| [BiRefNet HR matting](https://huggingface.co/ZhengPeng7/BiRefNet_HR-matting), [Core ML version](https://huggingface.co/ajx91/BiRefNet_HR-matting-CoreML) by ajx91 | MIT | Cuts people out, down to the hair |
| [LaMa](https://github.com/advimman/lama), [Core ML version](https://huggingface.co/mlboydaisuke/LaMa-CoreML) by mlboydaisuke | Apache 2.0 | Paints the background behind them |
| [GeoNames](https://www.geonames.org) | CC BY 4.0 | Names of towns |

Only the *Small* model of Depth Anything V2 is under Apache 2.0. The larger ones may not be used commercially, so please don't swap them in.

## Music

No song is part of this repository. `Resources/free-music.json` is a list of addresses, titles and licences. A song is downloaded when somebody uses it.

- Scott Buckley and Kevin MacLeod: CC BY 4.0
- Selected albums on the Internet Archive: CC BY 3.0, CC BY 4.0 or CC0

If you publish a film with a CC BY song, name the musician. "Copy credit" in the app gives you the line.

## Pictures in the README

Listed with their authors in [`docs/CREDITS.md`](docs/CREDITS.md).
