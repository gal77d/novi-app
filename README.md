# Novi

Novi as a web app (works on iPad, Add to Home Screen, offline).

- **App:** https://gal77d.github.io/novi-app/app/
- **Website:** https://gal77d.github.io/novi-app/

## Structure
```
docs/            ← GitHub Pages (Settings → Pages → Branch: main, folder: /docs)
├── index.html   ← Novi website
└── app/         ← the Novi app
    ├── index.html   (the whole app)
    ├── sw.js        (offline)
    ├── lib/         (pdf.js for importing books)
    └── icon-*.png, novi-mascot.png
```

Swift Playgrounds version (7.10.106, runs on iPadOS 18+): `swift/Novi-Playgrounds-7.10.106.swiftpm`

## AI (no API key in the browser)
The web app signs in with a 6-digit email code (Supabase) and sends AI requests to
the Novi cloud server (`backend/novi-ai`, Cloudflare Worker). The OpenAI key lives
only in the Worker's secrets. The Supabase *publishable* key in the app is public by design.

`backend/novi-ai/deploy.mjs` is the single-file Worker: paste it into
Cloudflare → Workers → novi-ai → Edit code → Deploy. It allows browser requests
only from https://gal77d.github.io.
Earlier Swift versions are in this repo's git history.
