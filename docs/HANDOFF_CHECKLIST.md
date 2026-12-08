# Viola Cafe Client Go-Live & Handoff Checklist

Before switching Viola Cafe from test mode to live café operations, verify and sign off on every item below:

## 1. Live KPRA RIMS Registration & Compliance
- [ ] Register café entity and each KPK branch on `https://posregistration.kpra.gov.pk`.
- [ ] Obtain live **NTN**, **POS ID**, and **API Key** from KPRA My Business portal (contact KPRA support `ad.web@kpra.gov.pk` if needed).
- [ ] Choose **one** approved submission path per branch:
  - [ ] **Recommended:** Install KPRA RIMS Windows Utility (`https://kpra.gov.pk/api/kpra-rims-setup.zip`) on counter Windows PC, verify `http://localhost:3000/login.html`, and set Viola Cafe branch route mode to `windows_utility`.
  - [ ] **Alternative:** Set branch route mode to `direct_api` (`https://kpra.gov.pk/api/rims-integration`) with verified outbound HTTPS connectivity.
- [ ] Replace test credentials (`K123456` / `KPRA@123a`) with live KPRA credentials in protected backend settings (never store in Flutter source).
- [ ] Issue one Rs. 10 live test receipt, scan the printed QR (`https://kpra.gov.pk/api/?pos_id=...&invoice_no=...`) on a phone camera to verify KPRA portal confirmation, then issue a matching KPRA Credit Note to cancel the test bill.

## 2. Thermal Printer & Hardware Verification
- [ ] Connect 80 mm counter receipt printer (USB Windows spooler or LAN TCP port `9100`) and run **Settings → Printers → Test Print**.
- [ ] Verify KPRA QR code scans cleanly on both **58 mm** and **80 mm** paper rolls.
- [ ] Connect Espresso Bar and Hot Kitchen printers / KDS tablets and test a live dine-in order.
- [ ] Verify cash drawer kick pulse (if connected via RJ11 to receipt printer).

## 3. Security, Remote Access & Accounts
- [ ] Generate a strong 64-character `JWT_SECRET` and strong PostgreSQL password in `.env`.
- [ ] Change all seeded staff passwords (`owner`, `manager`, `cashier`, `waiter`, `kitchen`, `purchasing`, `accountant`) and manager approval PINs.
- [ ] Verify Owner's Android/iOS phone connects securely over HTTPS (Cloud VPS + Caddy TLS, Tailscale, or Cloudflare Tunnel) from cellular data outside the café.
- [ ] Enable automated nightly `pg_dump` backups with off-site copy and perform one test restore.

## 4. App Signing & Platform Builds (Not Available on Linux Build Host)
- [ ] **Windows Desktop (.exe):** Compile on a Windows 10/11 machine with Visual Studio C++ (`flutter build windows --release`) and optionally sign with a Windows Authenticode certificate.
- [ ] **Android Release Signing:** Generate a production upload keystore (`keytool -genkey`) and configure `app/android/key.properties` before Play Store distribution.
- [ ] **iOS Release Build (.ipa):** Compile & sign on macOS with Xcode and your Apple Developer account (`flutter build ipa --release`).

## 5. Café Opening Data Import
- [ ] Import real café menu, recipes, opening stock, and opening supplier balances using the provided `.xlsx` templates in `templates/`.
- [x] Customer QR menus and public ordering are switched off for this deployment (`/qr/*` and `/api/public/*` return HTTP 410). Do not print table-tent QR codes. The KPRA verification QR on receipts is unaffected.
