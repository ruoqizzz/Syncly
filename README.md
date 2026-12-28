# Syncly（同帧同看）— Co-Browsing & Watch-Together Browser for iPhone, iPad & Apple Vision Pro

An App Store compliant co-browsing and HTML5 `<video>` synchronization browser built natively for **iOS 16+ / iPadOS 16+ / visionOS 2+**.

## Architecture
- **Dual Sync Engines**:
  - **Apple FaceTime SharePlay** (`GroupActivities`, always free, zero-server E2EE, visionOS `.sideBySide` spatial seating).
  - **6-Digit Private Room Code** (`URLSessionWebSocketTask` + Cloudflare Workers Hibernatable Durable Object in `Server/src/index.ts`; zero DB, zero logging, Couple Pro symmetry).
- **StoreKit 2 One-Time Lifetime Pro** (`com.ruoqi.syncly.pro.lifetime`, Non-Consumable, Family Sharing, strictly dynamic `product.displayPrice`).

## Pre-Submission Deployment Checklist
1. **Deploy 6-Digit Room Relay Worker**:
   ```bash
   cd Server && npm install && npx wrangler deploy
   ```
   Verify `curl https://<your-worker>.<your-subdomain>.workers.dev/health` returns `ok`, then set `SynclyRelayBaseURL` in `App_iOS/Info.plist` and `App_visionOS/Info.plist`.
2. **Publish GitHub Pages (`docs/`)**:
   Push this repo to GitHub, enable GitHub Pages from `/docs`, verify HTTP 200 on `index.html`, `privacy.html`, and `support.html`, and update `privacyURL` / `supportURL` in `Shared/Views/RoomAndPaywallSheets.swift` and `docs/support.html` with your live URLs.
