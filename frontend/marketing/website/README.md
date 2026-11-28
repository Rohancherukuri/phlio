# Phlio website

The public download site for Phlio: what the app does, Foxy, and the Android
download (iPhone shows "coming soon"). Plain HTML/CSS/JS, no build step.

```
index.html     page
styles.css     Phlio theme (flat colours, no gradients or glows)
main.js        reveals, hero tilt, menu, downloads, toast, QR code
config.js      where the APK lives, version text
assets/        fonts, logo, app screenshots, Foxy stickers, Foxy promo video
```

## Preview

```powershell
cd frontend/marketing/website
python -m http.server 8080      # then open http://localhost:8080
```

## The Android download

`config.js` → `apkUrl` (default `downloads/phlio.apk`, next to the page).

1. Build the app: `cd frontend/ui; flutter build apk --release --dart-define-from-file=dart_defines.cloud.json`
2. Either copy `build/app/outputs/flutter-apk/app-release.apk` to
   `frontend/marketing/website/downloads/phlio.apk`, **or** (better for big
   files) upload it to a GitHub Release and set `apkUrl` to that asset's URL.

If the APK isn't there yet, the button says the Android app is almost ready
instead of failing. The QR code (desktop only) always points at `apkUrl`.

## Hosting

Any static host works: Render static site (root `frontend/marketing/website`,
publish directory `.`), Netlify, Cloudflare Pages or GitHub Pages. Serve
`.apk` files as `application/vnd.android.package-archive` so phones offer to
install them.

Uses the app's own assets: `frontend/ui/assets` (fonts, logo),
`frontend/marketing/design_screens` (screenshots, status bar cropped), the
Foxy sticker set (`assets/foxy`, cut out from the white originals with a
die-cut white edge) and `output_assets/promo_v1.mp4` (Foxy's dance + logo). QR codes: qrcode-generator 1.4.4 (MIT, vendored in
`assets/js`).
