# Meeting Recorder site

Website for Meeting Recorder, a native meeting recorder for macOS.

Static site served by GitHub Pages from the `gh-pages` branch of this repository. Edit `index.html` on that branch and push. The footer names the current version (Version 0.1.0): update the footer version with each release.

## Analytics

The site, never the app, reports to its own PostHog project, named Meeting Recorder. The snippet at the top of `index.html` and `404.html` carries the project's public token and turns on pageviews, page leaves, autocapture of clicks and exception capture. Every link to `Meeting-Recorder.dmg` also sends a `dmg_download` event whose `placement` property names the section of the link: `top` (the hero), `install` or `support`. This counts clicks on the download links; GitHub's release download count, which the `metrics` branch saves daily, counts the files actually served, Homebrew installs and in-app updates included. The project's settings also turn on web vitals and dead-click capture, and its filter for internal and test users hides events whose host is `localhost` or `127.0.0.1`, so checks of a local copy stay out of the numbers. The privacy section of the page says what the site collects: keep it in step with the snippet.
