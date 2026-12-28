# Changelog

All notable changes to Retouch are recorded here.

## [Unreleased]

- Print errors of the command also with `RUBYOPT=-W0`, which turns warnings off.
- Make a sheet of paper, a whiteboard, or a sign straight that a photo shows from the side, with `perspective` and the four corners.
- Show an image as people with color blindness see it with `colorblind`, to check a chart or a page.
- Read a folder whose name has brackets or braces, such as `photos [1]`. Its name was taken for a pattern.
- Return the main colors of an image and their shares with `palette(colors: 5)` and `retouch info photo.jpg --palette 5`, for example for the colors of a page or a chart.
- Edit images inside of a `Ractor`, except for `text` and `badge`. It needs the next version of Tessel.
- Edit many files with about a quarter less computing time. The processes of `--jobs` and `Retouch.batch(jobs:)` take the next file when they are done with one, instead of ending after each file.
- Read PGM and PBM images, for example from a scanner, with the next version of Tessel.
- Resize to a percentage of one side and a number of pixels of the other, as with `50%x30!`. The width became 400 times too large for an image of 400 pixels.
- End `retouch help` with status 2 for an unknown operation, like the other usage errors.
- Show how to write a size when `resize`, `thumbnail`, or `crop` get several numbers.

## [0.10.0] - 2026-12-28

- Print the version with `retouch -v` too, as the other commands of rbgfx do.
- Take images, and objects with a `to_image` method, such as charts of Inkplot and sketches of Gesso, in `Retouch.open`, `overlay`, `montage`, and `append`.
- Name the operation that has a wrong number, as in `round: not a whole number: "big"`.
- Turn a picture of heights into a normal map for 3D programs with `normalmap(height: 10, tile: false)` and `retouch bricks.png normalmap --height 10 --tile`.
- Write Japanese and Chinese text in columns with `text(..., vertical: true, height: 400)` and `text TEXT --vertical --height 400`. It needs Glyphic 0.8.0.
- Say that operations have no dashes for `retouch photo.png --resize 50%` or `-resize`, which failed with a message about the output folder.
- Resize animations in which little moves, such as screen recordings, in about half the time, with the same pixels.
- Edit animations with many frames a little faster, by starting one process per job instead of one per frame.
- Edit long screen recordings, with up to 500 million pixels in all frames. The limit was 100 million, or 5 seconds of 1280x720.
- Describe several images, patterns, folders, and the standard input with `retouch info`. More than one image gives a JSON array.
- Make large JPEG photos much smaller in less time when the command starts with `resize`, such as `resize 800x600` for a photo of 12 megapixels. The photo is then read at a part of its size, as for `thumbnail`, which changes some pixels slightly.
- Take several fonts for `text` and `badge`, for example to draw color emoji: `--font "Hiragino Sans" --font "Apple Color Emoji"`. It needs Glyphic 0.8.0.
- Name the command that lists fonts for the missing characters in the warning about them. It needs Glyphic 0.8.0.
- Number the steps of a guide with `badge`, a disc with a short label, as in `retouch screen.png badge 1 60 80 -o steps.png`.
- Describe `sepia` and `ellipse` in the RBS signatures.
- Write icons for websites and Windows, as in `Retouch.open("logo.png").save("favicon.ico")`, in 16, 32, 48, and 256 pixels.
- Change only the format of files in the command, as in `retouch photo.png -o photo.jpg`. It asked for an operation.
- Edit every frame of an animation in the command, as in `retouch recording.gif text "v1.2" -o marked.gif`. It accepted no GIF output.
- Read an image from the standard input, and write a PNG to the standard output, with `-` as in `retouch - resize 640x -o -`.
- Draw an edge around letters with `outline:` in `text`, or `--outline "#000"` in the command. Captions stay readable on photos.
- Let the lines of `text` reach both edges of its `width:` with `align: :justify`, or `--align justify` in the command. This needs Glyphic 0.8.0 or newer.
- Draw arrows with smooth edges and a sharper head, which grows with `width:`. `head: 0` draws a plain line.
- Say which value is not a number in the command, in place of a message of Ruby.

## [0.9.0] - 2026-12-26

- Work on up to eight files at a time in the command, one for each processor. It worked on one without `--jobs`.
- Name an installed font in `text`, as in `--font "Hiragino Sans"`, with Glyphic 0.7.0 or newer, and warn about characters that the font does not have. Japanese text without a font became `???` silently.
- Draw text such as `売上` from the command where no locale is set, as in cron jobs and containers.
- Draw circles and ovals with `ellipse`, for example around a button in a screenshot.
- Give a photo the brown colors of old prints with `sepia`.
- Turn all colors along the color circle with `hue`, for example `retouch icon.png hue 120 -o green.png`.
- Fill what is transparent with a color or a gradient, as in `retouch window.png round 12 shadow 16 pad 32 background '#7c3aed' '#06b6d4' -o framed.png`.
- Take a folder in place of a list of files, as in `retouch photos/ resize 50% -o small/` and `Retouch.montage("photos")`.
- Sort the files of a glob by the numbers in their names, so that `frame10.png` follows `frame9.png` in an animation. It followed `frame1.png`.
- Change `brightness`, `contrast`, `gamma`, `levels`, and `invert` of opaque images in about a tenth to a third of the time. `normalize` and `threshold` take about half as long.
- Blur, sharpen, and resize in 10 to 30% less time.
- Clear a color of a photo with `transparent` in about a third of the time.
- Raise an error for a wrong argument or option, such as `blur(4, regoin: "9x9")`, where the operation is called and with the options that exist. It appeared only in `save`.
- Name the valid values when an option has an unknown one, and the closest operation when a name is misspelled.
- End without a list of running methods when Ctrl-C stops the command.

## [0.8.0] - 2026-12-26

- Add `threshold`, which turns a scan into black and white. It finds the level between ink and paper itself.
- Make thumbnails and contact sheets of large JPEG photos several times faster. A thumbnail of 320 pixels from a photo of 12 megapixels takes about 1.8 seconds in place of 9. `Retouch.open("photo.jpg", thumbnail: "320x240")` does the same in Ruby. Colors differ by about one level from before. Needs a Tessel newer than 0.5.0.
- Show the time of each operation with `--verbose`. It was always 0.000 seconds.
- Run the command with YJIT on Ruby 3.3 or newer. Reading and changing photos takes about half the time, and writing them as JPEG a third.

## [0.7.0] - 2026-12-25

- Read and write JPEG files with Tessel 0.5.0 or newer. `save("photo.jpg", quality: 80)` and `--quality 80` set the quality.

## [0.6.0] - 2026-12-25

- Darken everything except one or more regions of a screenshot with `spotlight("320x48+40+60")`, also in the command.

## [0.5.0] - 2026-12-25

- Add `width:` and `align:` to `text`, and `--width` and `--align` to the command, to wrap long text and to align its lines. Long titles ran over the edge of the image. Needs Glyphic 0.2.0 or newer.
- Draw text of TrueType and OpenType fonts with smooth edges. The edges were jagged, so image snapshots of such text change. `antialias: false` and `--no-antialias` draw it as before. Needs Glyphic 0.2.0 or newer.
- Keep the RGB color profile of a PNG file, so screenshots from a Mac and photos in Display P3 no longer turn duller. Files with a profile become about 500 bytes to a few kilobytes larger. `strip: true` and `--strip` leave it out. Needs Tessel 0.4.0 or newer.
- Turn photos upright when they are read. A phone photo that was converted to PNG was saved on its side, although viewers show it upright. Coordinates now count from the top left corner that viewers show, and a `rotate` that corrected such a photo is no longer needed. Needs Tessel 0.4.0 or newer.
- Decode a GIF file only up to the wanted frame in `Retouch.open` and in `open_gif` with `frame:`. The first frame of a long screen recording took many seconds or failed at the pixel limit. Needs Flipbook 0.6.0 or newer.
- Add `transparent` to replace a color with transparency, with `fuzz:` for similar colors.
- Add `optimize: true` to `save` and `--optimize` to the command, to write the same pixels as a PNG file that is usually smaller. `Retouch.batch` accepts the options of `save`.
- Fix `extend` in the command and in `Retouch.open(path).extend(width, height)`. Both raised `TypeError`.
- Accept a color name after `border`, `rect`, and `arrow` in the command, as in `border 4 steelblue`. Only colors that start with `#` worked. Needs Tessel 0.4.0 or newer.
- Add `levels` to stretch the tones between a black and a white level, and `normalize` to find these levels automatically.
- Add `jobs:` to `Retouch.montage` and `Retouch.append`, and apply `--jobs` to `montage`, `append`, `spritesheet`, `animate`, and `diff`, to read several images at a time. The command accepted `--jobs` for them and ignored it.
- Rotate by any angle about four times faster, and seven times with YJIT, and give the turned image smooth edges. The edges were jagged and lost half a pixel, so image snapshots change there. Inside, a few channels change by one level.
- Need less memory for contact sheets, because each image is resized as soon as it is read.
- Speed up `blur` about 2.7 times at sigma 3 and 10 times at sigma 20 on opaque images, more on images with a few transparent pixels, and `sharpen` with it. About one channel in a million changes by one level.
- Sharpen opaque images about 1.7 times faster, and make a color of a photo transparent about twice as fast. The images are the same.

## [0.4.0] - 2026-12-24

- Speed up resizing, blurring, rotation, `flop`, `trim`, `overlay`, `watermark`, `diff`, `pixelate`, `info`, and color operations without changing their output.
- Speed up `blur`, `sharpen`, and `resize` further, most of all without YJIT. Blurred translucent pixels now round exact halves up, so a few channels change by one level.
- Blend each pixel of translucent rectangle outlines and arrows once instead of darkening overlaps.
- Process existing input files whose names contain `[`, `{`, `*`, or `?` instead of skipping them.
- Stop writing the detected input format into the text metadata of saved PNG files.
- Report an unsupported format instead of failing with `NoMethodError` for empty input files.
- Pack spritesheet images that fill `max_width` when a gap is set.
- Name the misspelled operation instead of reporting a missing one, and check the output format before processing.
- Show the syntax of an operation with `retouch OPERATION --help`, and add `retouch --version`.
- Accept a plain width such as `640` as a geometry, as ImageMagick does.
- Add `margin:` and `--margin` to `overlay` and `watermark`.
- Add `region:` and `--region` to `blur` and `pixelate`.
- Add `round` for rounded corners and `shadow` for a soft drop shadow.
- Add `tile:` and `--tile` to `montage` to resize each image, so that a folder of screenshots becomes a contact sheet.
- Add `Retouch.montage` and `Retouch.append`, which take paths, globs, pipelines, and images and return a pipeline.
- Add `line_width:` and `--line-width` to `rect` for thicker outlines.
- List the valid positions when a gravity is unknown, and name `force: true` when a batch would overwrite a file.
- Accept a folder as the output of one or more inputs, such as `-o small/` and `to: "small/"`.
- Report an output format that cannot be written before a batch processes its first file.
- Show the background, color, and dithering options in the help of `append`, `spritesheet`, `animate`, and `text`.

## [0.3.2] - 2026-09-26

- Reject batch outputs that resolve to the same file through symlinks or hard links.

## [0.3.1] - 2026-09-25

- Preserve colors and transparency more consistently when resizing images.
- Require Flipbook 0.4.0 for GIF and APNG support.

## [0.3.0] - 2026-09-25

- Add color, quantization, convolution, pixelation, compositing, annotation, and multi-image operations.
- Add glob-based batch transforms, output templates, and process workers.
- Add optional Glyphic text and Flipbook 0.3.0+ GIF reading, GIF output, and APNG output integrations.

## [0.1.0] - 2026-09-25

Initial release
