# Viola Cafe Setup, Remote Owner Access & Platform Build Guide

## 1. Quick Start (Development / Café Server)

### Prerequisites
- Dart SDK 3.4+ & Flutter 3.24+
- PostgreSQL 15 or 16

### Start Database & Backend
```bash
cp .env.example .env
# Edit .env with your PostgreSQL password, strong JWT_SECRET, and KPRA config

cd backend
dart pub get
dart run bin/migrate.dart
dart run bin/seed.dart
dart run bin/server.dart
```
The API listens on `http://0.0.0.0:8080`, WebSocket sync on `ws://<host>:8080/ws`. Customer QR menus and public ordering routes are turned off (HTTP 410).

### Seeded Demo Accounts (Change Passwords Before Go-Live!)
| Role | Username | Password | Approval PIN |
|---|---|---|---|
| Owner | `owner` | `owner123` | `1111` |
| Manager | `manager` | `manager123` | `2222` |

Only the Owner and Manager can sign in. Older Cashier, Waiter, Kitchen, Purchasing and Accountant accounts are switched off by migration `007_owner_manager_only.sql` (their history is kept). The Owner decides what each Manager may open under **Settings → Access**.

Optional: `dart run bin/demo_history.dart` adds 30 days of clearly flagged demo bills (`--remove` deletes them). The app labels them "Demo data".

---

## 2. Deployment & Secure Remote Owner Access

Viola Cafe supports two production topologies so the **owner's phone can access live café data securely from anywhere**:

### Option A — Cloud VPS (Recommended for Multi-Branch)
1. Provision an Ubuntu 24.04 VPS (e.g., DigitalOcean / AWS / Hetzner) with a domain `pos.yourcafe.pk`.
2. Copy `.env.example` to `.env`, set a 64-char random `JWT_SECRET` and strong `PG_PASSWORD`.
3. Enable the `caddy` service in `docker-compose.yml` to automatically obtain Let's Encrypt TLS certificates.
4. Run `docker compose up -d --build`.
5. Point Windows tills, waiter phones, kitchen tablets, and the owner's phone to `https://pos.yourcafe.pk`.

### Option B — Self-Hosted at the Café (Zero Cloud Dependency)
1. Run PostgreSQL + Viola Cafe backend on the café's Windows counter PC or a local Linux mini-PC on the café LAN.
2. Counter tills, kitchen KDS, and waiter phones connect over LAN (`http://192.168.1.10:8080`).
3. For **secure remote access from the owner's phone outside the café**, choose one of:
   - **Tailscale (Simplest & Most Secure — Zero Open Ports):** Install Tailscale on the café server and the owner's phone. Use the café server's MagicDNS HTTPS URL (`https://viola-cafe-server.<tailnet>.ts.net`) in the Flutter app's Server URL field.
   - **Cloudflare Tunnel (`cloudflared`):** Expose `http://localhost:8080` through an authenticated Cloudflare Tunnel at `https://pos.yourcafe.pk` with automatic TLS and no router port forwarding.

---

## 3. KPRA RIMS Setup (Official Pakistan Tax Compliance)

Follow the official KPRA Restaurant APIs documentation (`https://posregistration.kpra.gov.pk/docs`):

### Recommended Path — KPRA RIMS Windows Utility (Local Queuing)
1. Download the official installer from `https://kpra.gov.pk/api/kpra-rims-setup.zip`.
2. Run the setup wizard as Administrator on the counter Windows PC and enter the café's live KPRA **NTN**, **POS ID**, and **Key**.
3. Verify the local dashboard at `http://localhost:3000/login.html`.
4. In Viola Cafe **Settings → Branches → Configure KPRA**, select **KPRA RIMS Windows Utility (`http://localhost:3000/api/invoice`)**, enter NTN, POS ID, and Key (stored only in PostgreSQL/backend, never sent to frontend).

### Alternative Path — Direct Live KPRA API (HTTPS)
1. Select **Direct Live KPRA RIMS API** (`https://kpra.gov.pk/api/rims-integration`) and Credit Note URL (`https://kpra.gov.pk/api/kpra-credit-note`).
2. Route each branch through **one** configured path only to guarantee zero duplicate submissions.

---

## 4. Platform Build Instructions

### Windows Desktop (.exe / MSIX) — Run on a Windows 10/11 Machine
```powershell
cd app
flutter pub get
flutter build windows --release
# Output: app\build\windows\x64\runner\Release\viola_cafe_app.exe
```
Prerequisites: Visual Studio 2022 with "Desktop development with C++".

### Android (.apk / .aab) — Works on Linux, macOS, and Windows
```bash
cd app
flutter pub get
flutter build apk --release        # Direct sideload APK
flutter build appbundle --release  # Google Play Store bundle
```
Configure `android/key.properties` with your release keystore before Play Store upload.

### iOS (.ipa) — Run on macOS with Xcode 15+
```bash
cd app
flutter pub get
flutter build ipa --release
```
Configure your Apple Developer Team & Provisioning Profile in `app/ios/Runner.xcworkspace`.

### Web (Optional Browser Admin / KDS)
```bash
cd app
flutter build web --release
```
