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

Swift Playgrounds version (7.10.107, runs on iPadOS 18+, free AI): `swift/Novi-Playgrounds-7.10.107.swiftpm`

## AI (free, no API key)
The web app sends AI requests to `https://novi-ai.gal-shenkar.workers.dev`, a Cloudflare
Worker in Gal's own account (`backend/novi-ai-free/worker.js`). It uses Cloudflare
Workers AI through the Worker's `AI` binding, so there is no API key anywhere.
Free plan: 10,000 Neurons a day; above that, requests fail until 00:00 UTC (no charge).
The Worker only accepts browser requests from https://gal77d.github.io.

`backend/novi-ai` is the older server from another Cloudflare account (OpenAI + Supabase);
the web app no longer uses it.
Earlier Swift versions are in this repo's git history.
