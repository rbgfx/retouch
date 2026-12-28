<h1 align="center">Retouch</h1>

<p align="center">A small Ruby image editor for PNG, JPEG, PPM, and BMP.</p>

<p align="center">
  <a href="https://github.com/rbgfx/retouch/actions/workflows/main.yml"><img src="https://github.com/rbgfx/retouch/actions/workflows/main.yml/badge.svg" alt="CI"></a>
  <a href="https://www.ruby-lang.org/"><img src="https://img.shields.io/badge/ruby-%3E%3D3.1-CC342D?logo=ruby&amp;logoColor=white" alt="Ruby 3.1+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-750014.svg" alt="MIT license"></a>
</p>

Retouch provides a small image-processing API and CLI backed by [Tessel](https://github.com/rbgfx/tessel). It runs in pure Ruby and is intended for screenshots, pixel art, and CI image tasks. WebP and color management are outside its current scope.

## Install

```sh
gem install retouch
```

Install optional integrations only when needed:

```sh
gem install glyphic   # text and montage labels
gem install flipbook -v '>= 0.4.0'  # GIF reading, GIF output, and APNG output
```

## Ruby API

Pipelines are lazy: each operation returns a new pipeline, and rendering starts at `to_image` or `save`.

```ruby
require "retouch"

Retouch.open("screenshot.png")
  .resize("640x")
  .brightness(8)
  .border(1, "#303846")
  .save("small.png")
```

`Retouch.open` and `overlay` also take a `Tessel::Image`, and objects with a `to_image` method, such as a chart of [Inkplot](https://github.com/rbgfx/inkplot) or a sketch of [Gesso](https://github.com/rbgfx/gesso). `montage` and `append` take them between files.

Available operations include `resize`, `thumbnail`, `crop`, `trim`, `pad`, `extend`, `border`, `rotate`, `perspective`, `flip`, `flop`, `grayscale`, `invert`, `brightness`, `contrast`, `gamma`, `levels`, `normalize`, `threshold`, `saturate`, `hue`, `colorblind`, `sepia`, `tint`, `opacity`, `transparent`, `quantize`, `blur`, `sharpen`, `pixelate`, `normalmap`, `spotlight`, `overlay`, `watermark`, `text`, `rect`, `ellipse`, `arrow`, `badge`, `round`, `shadow`, and `background`.

```ruby
image = Retouch.open("screen.png")
  .resize("800x")
  .overlay("logo.png", gravity: :south_east, margin: 16, opacity: 0.8, mode: :multiply)
  .text("Build passed", at: :north_west, size: 18, background: "#18202ddd")
image.save("annotated.png")
```

`retouch help text` lists the options of an operation. The Ruby methods take the same names, so `--at south-east` is `at: :south_east`. Pass `font: "path/to/font.ttf"` to `text` for real letter shapes. Without it, text uses Glyphic's small bitmap font, which has the letters of European languages. With Glyphic 0.7.0 or newer, `font:` also takes the name of an installed font, such as `"Hiragino Sans"` for Japanese text. With Glyphic 0.8.0 or newer, it takes several fonts, and each character comes from the first one that has it: `font: ["Hiragino Sans", "Apple Color Emoji"]` draws Japanese text with color emoji. On the command line, repeat `--font`. Text of a font file has smooth edges, and `antialias: false` draws them hard.

`outline:` draws an edge around the letters, which keeps captions readable on photos. It gets wider with the size, unless you pass `outline_width:`:

```ruby
Retouch.open("photo.jpg")
  .text("Kyoto, 2026", at: :south, size: 48, font: "Hiragino Sans", outline: "#000000")
  .save("caption.jpg")
```

`width:` wraps long text, for example for the title of a social preview card. The lines are aligned like the position: centered at `:center`, `:north`, and `:south`, and at the right edge at `:east`. `align:` chooses `:left`, `:center`, or `:right` instead, or `:justify` for lines that reach both edges, which needs Glyphic 0.8 or newer:

```ruby
Retouch.from_image(Tessel::Image.new(1200, 630, fill: "#101827"))
  .text("How we moved four hundred scheduled jobs from cron to a queue", at: :center, width: 1040, size: 64)
  .save("card.png")
```

`vertical: true` writes Japanese and Chinese text in columns from top to bottom, and `height:` breaks them. It needs Glyphic 0.8 or newer:

```ruby
Retouch.open("photo.png")
  .text("古都の秋、紅葉の路", at: :east, size: 56, font: "Hiragino Mincho ProN", outline: "#000000", vertical: true, height: 400)
  .save("poster.png")
```

Point at something with a thick outline and an arrow. `ellipse` takes the same values as `rect` and draws a circle or an oval inside of that area. `arrow` goes from its first point to its second one, and draws a plain line with `head: 0`:

```ruby
Retouch.open("screen.png")
  .rect(40, 60, 320, 48, "#e11d48", line_width: 4)
  .arrow(520, 220, 370, 115, "#e11d48", width: 4, head: 18)
  .save("pointed.png")
```

Number the steps of a guide with `badge`, which draws a disc with a short label. The position is the middle of the disc. `size:` is its diameter, 32 by default. The label is white or black, whichever is easier to read, unless `text_color:` names a color:

```ruby
Retouch.open("screen.png")
  .badge(1, 60, 80)
  .badge(2, 380, 115, "#2563eb", size: 40)
  .save("steps.png")
```

`brightness` adds a channel value from -255 to 255. `contrast` and `saturate` use 1 as unchanged; `gamma` also uses 1 as unchanged. `hue` turns all colors by an angle in degrees and keeps their lightness, so `hue(120)` makes red things green. `tint` takes `amount: 0..1`, and `opacity` takes a multiplier from 0 to 1. `quantize` accepts 2–256 colors and Tessel's `:none`, `:ordered`, or `:floyd_steinberg` dithering. `blur` and `sharpen` take a Gaussian sigma. `pixelate(size)` averages each size-by-size block.

`colorblind` shows an image as people see it whose eyes lack the cones for green light. Check with it whether a chart or a page tells something by color alone. `:protanopia` and `:tritanopia` stand for red and blue light:

```ruby
Retouch.open("dashboard.png").colorblind.save("deuteranopia.png")
Retouch.open("dashboard.png").colorblind(:protanopia).save("protanopia.png")
```

`normalmap` turns a picture of heights, where white is high and black is low, into a normal map, with which 3D programs such as [Caustics](https://github.com/rbgfx/caustics) make a flat wall look like bricks. `height:` is how many pixels white stands above black, 10 by default, and a negative one turns bumps into dents. `tile: true` is for textures that repeat, whose edges must fit together. Blur a photo a little first, because its noise becomes bumps too:

```ruby
Retouch.open("bricks.png").blur(1).normalmap(height: 6, tile: true).save("bricks_normal.png")
```

`perspective` makes a sheet of paper, a whiteboard, or a sign straight that a photo shows from the side. It takes the four corners in pixels, clockwise from the top left one. `size:` sets the shape of the result, because a photo does not tell how long the sides really are:

```ruby
Retouch.open("receipt.jpg").perspective(130, 60, 520, 20, 600, 430, 40, 380, size: "800x600").normalize.save("receipt.png")
```

Scans, dim photos, and washed-out screenshots often use only a part of the range from black to white. `normalize` finds that part and stretches it. It ignores the darkest and lightest 0.1% of the channel values, so that a few stray pixels do not count. `clip:` sets another share, and `clip: 0` ignores none. `levels(black, white)` stretches the levels that you name, and `gamma:` above 1 brightens the tones between them:

```ruby
Retouch.open("scan.png").normalize.save("clear.png")
Retouch.open("scan.png").levels(24, 220, gamma: 1.2).save("clear.png")
```

`threshold` turns every pixel black or white, for example to clean a scanned text before character recognition. It finds the level between ink and paper itself. Pass a level from 0 to 255 to choose it: pixels that are darker turn black. With `optimize: true`, the PNG file becomes very small:

```ruby
Retouch.open("scan.png").threshold.save("text.png", optimize: true)
Retouch.open("scan.png").threshold(150).save("text.png")
```

`palette` returns the main colors with their shares, the largest first, for example to match a page or a chart to a photo. Each one is a color of the image, not a mixture. The shares of large images are close estimates:

```ruby
Retouch.open("photo.jpg").palette(colors: 3)
# => [{ color: "#88aacc", share: 0.7205 }, { color: "#de345a", share: 0.1609 }, { color: "#f4f1ea", share: 0.1186 }]
```

`blur` and `pixelate` accept `region:` to change only part of a screenshot. Blurred or pixelated text can sometimes be recovered, so cover real secrets with a filled `rect`:

```ruby
Retouch.open("screen.png")
  .pixelate(12, region: "240x60+40+120")
  .rect(40, 200, 240, 24, "#000000", fill: true)
  .save("shared.png")
```

`spotlight` darkens everything except one or more regions, to show where to look. `amount:` from 0 to 1 sets how dark the rest gets (default 0.6), and `color:` changes the black:

```ruby
Retouch.open("screen.png").spotlight("320x48+40+60", "120x32+500+300").save("look.png")
```

Save as `.ico` to make an icon for a website or a Windows program. The file holds the image in 16, 32, 48, and 256 pixels, without the sizes that are larger than the image. Transparent edges make it square:

```ruby
Retouch.open("logo.png").save("favicon.ico")
```

`round` cuts the corners of a screenshot, and `shadow` puts a soft shadow behind it. The canvas grows to hold the shadow and stays transparent. Add `pad` with a color to place the result on a background:

```ruby
Retouch.open("window.png")
  .round(12)
  .shadow(16)
  .pad(24, color: "#cbd5e1")
  .save("framed.png")
```

`shadow(sigma)` takes the Gaussian sigma of its blur. The options are `color:` with its opacity (default `#00000080`) and the offset `x:` and `y:` in pixels. `y:` is half of sigma by default, so the light comes from above.

`background` fills everything that is transparent. Two colors make a gradient, which suits a screenshot on a web page. `angle:` works as in CSS: 180, the default, goes from top to bottom, and 90 from left to right:

```ruby
Retouch.open("window.png")
  .round(12)
  .shadow(16)
  .pad(32)
  .background("#7c3aed", "#06b6d4", angle: 135)
  .save("framed.png")
```

`transparent` clears every pixel of a color, such as the white background of a logo. `fuzz:` also clears similar colors, up to that difference in each channel:

```ruby
Retouch.open("logo.png").transparent("#ffffff", fuzz: 12).trim.save("logo-clear.png")
```

`save(path, optimize: true)` writes the same pixels as a PNG file that is usually smaller: with a palette for up to 256 colors, and without an alpha channel for opaque images. Quantize first when a screenshot may lose some colors, which often halves the file. Palettes need Tessel 0.3.0 or newer:

```ruby
Retouch.open("screen.png").quantize(colors: 256).save("published.png", optimize: true)
```

With Tessel 0.4.0 or newer, photos open upright, as viewers show them, even when a phone stored them sideways. A single image also keeps its color profile, such as Display P3 in screenshots from a Mac, so its colors look the same. Colors that you name are used in that profile too. `save(path, strip: true)` leaves out the profile and the text metadata.

`save("photo.jpg", quality: 80)` writes a JPEG file, with a quality of 90 unless you set it. Transparent pixels turn white.

`Retouch.batch` applies one pipeline to many files. Add `force: true` to replace existing files. It takes the options of `save` too, such as `optimize: true`:

```ruby
Retouch.batch("screens/*.png", to: "small/", jobs: 4) { |image| image.resize("50%").border(1, "#303846") }
```

`Retouch.montage` arranges images in a grid, and `Retouch.append` puts them in a row or column. Both take paths, globs, pipelines, and Tessel images, and return a pipeline. `tile:` resizes each image first, which turns a folder of screenshots into a contact sheet. `labels: true` writes the file names below the images. `jobs:` reads and resizes several images at a time:

```ruby
Retouch.montage("screens/*.png", cols: 3, tile: "320x200", gap: 12, labels: true, background: "#f1f5f9", jobs: 4).save("contact.png")
Retouch.append(["before.png", "after.png"], direction: :horizontal, gap: 16).save("compared.png")
```

GIF frames can be read as composited Tessel images:

```ruby
frames = Retouch.open_gif("animation.gif")
first_frame = Retouch.open_gif("animation.gif", frame: :first).to_image
```

Drawing and composite methods accept hex colors, including alpha (`#rrggbbaa`). `overlay` and `watermark` place an image by `gravity:`, and `margin:` keeps it that many pixels away from the edges. `x:` and `y:` set an exact position instead. Blend modes are `normal`, `multiply`, `screen`, `overlay`, `darken`, `lighten`, and `add`. `text` and `montage` labels need Glyphic; without it, those calls explain how to install the optional gem.

## CLI

```sh
retouch photo.png -o photo.jpg
retouch logo.png -o favicon.ico
retouch screen.png resize 640x --filter lanczos3 -o small.png
retouch screen.png grayscale contrast 1.1 -o adjusted.png
retouch scan.png normalize -o clear.png
retouch scan.png levels 24 220 --gamma 1.2 -o clear.png
retouch scan.png threshold --optimize -o text.png
retouch screen.png crop 320x200+40+20 text "v1.2" --at south-east --size 18 -o crop.png
retouch blank.png text "A long title" --at center --width 1040 --size 64 -o card.png
retouch screen.png pixelate 12 --region 240x60+40+120 -o shared.png
retouch dashboard.png colorblind protanopia -o protanopia.png
retouch screen.png spotlight 320x48+40+60 --amount 0.5 -o look.png
retouch window.png round 12 shadow 16 pad 24 --color '#cbd5e1' -o framed.png
retouch window.png round 12 shadow 16 pad 32 background '#7c3aed' '#06b6d4' --angle 135 -o framed.png
retouch photo.jpg perspective 130 60 520 20 600 430 40 380 --size 800x600 -o sheet.png
retouch logo.png transparent '#ffffff' --fuzz 12 trim -o logo-clear.png
retouch 'screens/*.png' quantize --colors 256 --optimize -o published/
retouch base.png overlay logo.png --gravity south-east --margin 16 --opacity 0.8 -o marked.png
retouch screen.png rect 40 60 320 48 '#e11d48' --line-width 4 -o pointed.png
retouch a.png b.png c.png montage --cols 3 --gap 8 -o sheet.png
retouch 'screens/*.png' montage --cols 3 --tile 320x200 --gap 12 --label -o contact.png
retouch before.png after.png append --direction horizontal --gap 16 -o row.png
retouch frames/ animate --fps 24 -o preview.gif
retouch 'frames/*.png' animate --delay 0.08 -o preview.apng
retouch recording.gif text "v1.2" --at south-east -o marked.gif
retouch expected.png actual.png diff -o diff.png
retouch info screen.png
retouch info screens/ | jq '.[] | select(.width > 1920) | .path'
retouch info photo.jpg --palette 5 | jq -r '.palette[].color'
```

With a `.gif` or `.apng` output, the operations change every frame of a GIF or APNG file, and the speed stays the same. Other outputs get the first frame. This needs Flipbook 0.6.0 or newer.

`-` stands for the standard input, and after `-o` for a PNG on the standard output:

```sh
curl -s https://example.com/photo.jpg | retouch - resize 640x sharpen 1 -o photo.png
retouch screen.png crop 320x200+40+20 -o - | termvas view -
```

Run the same operations on many files by naming a folder that ends in `/`. It is created when it is missing, and each output keeps the name of its input. The command works on up to eight files at a time, one for each processor, and `--jobs` changes that number. Name a folder, or quote a glob to let Retouch expand it. The images follow the numbers in their names, so `frame10.png` comes after `frame9.png`:

```sh
retouch 'screens/*.png' resize 50% border 1 '#303846' -o small/
```

Use an output template to choose the names or another format:

```sh
retouch 'screens/*.png' thumbnail 320x -o 'thumbs/{name}-{index:03}.png'
```

In Ruby, pass the size to `open`. For large JPEG photos, this and the command, also when it starts with `resize`, are several times faster than `open(path).thumbnail`, because Tessel then reads the photo at a part of its size. Needs a Tessel newer than 0.5.0:

```ruby
Retouch.open("photo.jpg", thumbnail: "320x240").save("photo-small.jpg")
```

Templates support `{name}`, `{ext}`, `{dir}`, `{index}`, and zero-padded `{index:03}`. Duplicate output paths and accidental overwrites are rejected; use `--force` to replace existing files. Without `Process.fork`, jobs run sequentially. `spritesheet` writes a JSON sidecar with each image's coordinates and packs with a simple maximum-rectangles heuristic.

Geometry accepts `WIDTHxHEIGHT`, `WIDTH` or `WIDTHx`, `xHEIGHT`, percentages, `!` to stretch, `^` to cover, and `>` to shrink only. Crop offsets may be positive or negative. Resize filters are `nearest`, `bilinear`, `bicubic`, and `lanczos3`.

## How Retouch differs from ImageMagick

Retouch uses ImageMagick-style geometry as a familiar shorthand, but it does not implement the full ImageMagick command language or promise pixel-for-pixel compatibility. It is a small Ruby library and CLI built on Tessel, supports a narrower set of formats and operations, and does not provide a WebP codec or color management. Choose ImageMagick when broad format support or mature photo-processing filters matter; choose Retouch for lightweight PNG-centered Ruby and CI workflows.

Global options include `--dry-run`, `--verbose`, `--quiet`, `--strip`, `--optimize`, `--level 0..9` for PNG, and `--quality 1..100` for JPEG. `retouch help OPERATION` or `retouch OPERATION --help` shows that operation's syntax.

## Formats and limits

- PNG, PPM, and BMP input and output through Tessel, and JPEG with Tessel 0.5.0 or newer. The next version of Tessel also reads PGM and PBM.
- ICO output with one PNG file for each size.
- GIF input and GIF/APNG output through optional Flipbook 0.4.0 or newer. `animate` selects GIF or APNG from the output extension; `--fps` and `--delay` are mutually exclusive, and delay is in seconds.
- Multi-image `diff` compares RGBA channels exactly by default and returns a magenta diff image plus the changed-pixel ratio in the Ruby API.
- Large photographic images can be slow in pure Ruby: reading a JPEG file of 12 megapixels takes about 7 seconds, or 3 with `ruby --yjit`, which the `retouch` command turns on by itself on Ruby 3.3 or newer. WebP and color-managed workflows are not supported.

On Ruby 4.0.10, blurring an opaque 1920×1080 image took 0.7 seconds of CPU time on an Apple silicon Mac, at σ=3 and at σ=20, with and without YJIT. Rows with transparent pixels take several times longer. Results depend on Ruby and hardware; use `--verbose` to measure your own workload.

## Development

```sh
bundle install
bundle exec rake verify
```

## License

MIT. See [LICENSE](LICENSE).
