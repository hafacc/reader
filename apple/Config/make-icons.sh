#!/bin/sh
# Regenerate the iPhone app icon from the logo, ../design/icons/logo.svg: the light icon as drawn
# there (the navy tile, full bleed), a dark one on black and a tinted (grayscale on black) one, each
# a 1024 px square with no alpha (iOS rounds the corners; the App Store refuses an icon with an
# alpha channel). Writes them and their Contents.json into
# App/Resources/Assets.xcassets/AppIcon.appiconset.
# Needs rsvg-convert and sips. Run from anywhere: sh apple/Config/make-icons.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
source="$here/../design/icons/logo.svg"
out="$here/App/Resources/Assets.xcassets/AppIcon.appiconset"
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
mkdir -p "$out"

# the tile's square corners, since iOS rounds them itself
light='s/ rx="[^"]*"//'
# the marks on black, as iOS's dark icons are
dark='s/ rx="[^"]*"//; s/#16233f/#000000/'
# grayscale on black, which iOS tints; the dot darker than the arcs, as in Android's themed icon
tinted='s/ rx="[^"]*"//; s/#16233f/#000000/; s/#f39a1e/#9e9e9e/; s/#8fb4ec/#d6d6d6/'

render() { # name sed-script
  sed -e "$2" "$source" > "$work/$1.svg"
  rsvg-convert -w 1024 -h 1024 "$work/$1.svg" -o "$work/$1.png"
  # through JPEG and back to drop the alpha channel
  sips -s format jpeg -s formatOptions 100 "$work/$1.png" --out "$work/$1.jpg" > /dev/null
  sips -s format png "$work/$1.jpg" --out "$out/$1.png" > /dev/null
}

render icon-1024 "$light"
render icon-1024-dark "$dark"
render icon-1024-tinted "$tinted"

cat > "$out/Contents.json" <<'JSON'
{
  "images" : [
    {
      "filename" : "icon-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [ { "appearance" : "luminosity", "value" : "dark" } ],
      "filename" : "icon-1024-dark.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    },
    {
      "appearances" : [ { "appearance" : "luminosity", "value" : "tinted" } ],
      "filename" : "icon-1024-tinted.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
JSON
