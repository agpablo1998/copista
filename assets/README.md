# Assets

- `copista-logo.png`, `copista-logo-transparent.png`: the wordmark.
- `icon-1024.png`, `AppIcon.icns`: the app icon.
- `logo.html`, `logo-transparent.html`, `icon.html`: what the images are rendered from.

Typeface: Chalkboard SE Bold, which ships with macOS. Blue `#1B22F2` on beige `#F3EADA`.

To regenerate after editing the HTML (needs Google Chrome):

```bash
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
"$chrome" --headless=new --hide-scrollbars --window-size=1600,700 --screenshot=copista-logo.png logo.html
"$chrome" --headless=new --hide-scrollbars --default-background-color=00000000 --window-size=1600,700 --screenshot=copista-logo-transparent.png logo-transparent.html
"$chrome" --headless=new --hide-scrollbars --default-background-color=00000000 --window-size=1024,1024 --screenshot=icon-1024.png icon.html

mkdir -p AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s icon-1024.png --out AppIcon.iconset/icon_${s}x${s}.png
  sips -z $((s * 2)) $((s * 2)) icon-1024.png --out AppIcon.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns AppIcon.iconset -o AppIcon.icns
```
