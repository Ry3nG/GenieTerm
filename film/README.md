# GenieTerm 2 product film

The `GenieTerm2` composition uses native macOS captures. It runs for 32 seconds at 1920×1080 and 60 fps.

From this directory, run:

```sh
npm ci
npm run studio
npm run render
```

The default render is silent. To include a soundtrack, place the audio file in `public/` and pass its filename as the Remotion `audio` prop. The checked-in screenshots and fonts are sufficient for the default composition.
