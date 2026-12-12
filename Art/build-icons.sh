#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
assets=App/Assets.xcassets
icons=$assets/AppIcon.appiconset
mkdir -p "$icons" "$assets/Songbird.imageset"
echo '{"info":{"author":"xcode","version":1}}' > "$assets/Contents.json"
magick Art/Songbird.png -resize 1024x1024! -alpha off -strip "$icons/iOS.png"
magick Art/Songbird.png -resize 256x256! -strip "$assets/Songbird.imageset/Bird.png"
echo '{"images":[{"idiom":"universal","filename":"Bird.png","scale":"1x"}],"info":{"author":"xcode","version":1}}' > "$assets/Songbird.imageset/Contents.json"
{
echo '{"images":[{"idiom":"universal","platform":"ios","size":"1024x1024","filename":"iOS.png"}'
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    file="Mac-$size-$scale.png"
    magick "$icons/iOS.png" \( +clone -alpha transparent -fill white -draw 'roundrectangle 0,0 1023,1023 224,224' \) -compose CopyOpacity -composite -compose Over -resize "$((size*scale*83/100))x" -background none -gravity center -extent "$((size*scale))x$((size*scale))" "$icons/$file"
    printf ',{"idiom":"mac","size":"%sx%s","scale":"%sx","filename":"%s"}\n' "$size" "$size" "$scale" "$file"
  done
done
echo '],"info":{"author":"xcode","version":1}}'
} > "$icons/Contents.json"
