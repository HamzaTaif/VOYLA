# Viola Cafe Management System (Pakistan)

A café operations platform built with **Flutter & Dart** (Windows desktop, Android, iOS, Web) and a **shared Dart backend + PostgreSQL**. Two people sign in, the Owner and the Manager, and the counter, kitchen queue and phone all work from the same live data.

Designed specifically for cafés in Pakistan: **PKR** precision accounting (integer paisa), **Asia/Karachi (PKT)** local reporting, **Cash / Card / JazzCash / EasyPaisa / Split Payments**, **58 mm & 80 mm thermal receipts**, and official **KPRA RIMS** restaurant invoicing + Credit Notes + verification QR codes (`https://posregistration.kpra.gov.pk/docs`).

---

## Repository Structure

| Path | Description |
|---|---|
| `packages/viola_shared/` | Pure Dart shared domain package: precision `Money` (integer paisa), `UnitConverter` (`g`/`kg`/`mL`/`L`/`pcs`), `PktTime`, RBAC `StaffRole` & `Permissions`, KPRA QR helper |
| `backend/` | Shared Dart REST + WebSocket API server (`Shelf`), PostgreSQL migrations (`001`–`008`), double-entry accounting engine, inventory/recipe deduction, Excel import/export, KPRA RIMS worker, and KPRA test simulator |
| `app/` | Unified Flutter app for Windows desktop, Android, iOS, and Web — adaptive sidebar/bottom-nav UI with role-specific home screens and restart-safe Windows offline till queue |
| `templates/` | Pre-generated downloadable `.xlsx` Excel templates (menu, recipes, supplier invoices, opening stock, opening supplier balances) |
| `docs/` | Complete 13-page illustrated PDF manual (`Viola_Cafe_Complete_Guide.pdf`), setup/remote-access/platform build guide, PostgreSQL backup/restore guide, client go-live handoff checklist, and one-page Owner & Manager guide (`OWNER_AND_MANAGER_ONE_PAGE_GUIDE.md/.html`) |

---

## Implemented Modules

1. **Counter POS & Payments**: Dine-in, takeaway, pickup, delivery; order sources (`counter`, `waiter_app`, `phone`, `online_menu`); variants, modifiers, combos, notes; multi-order tabs; hold/resume; split bill by guest or item; discounts/promos/tax; cash+change, card, JazzCash, EasyPaisa, split payments; 58/80 mm receipts & reprint; manager-approved voids & full/partial refunds; cashier shifts & cash in/out; thermal printer setup, test print & non-duplicating print retry.
2. **Menu, Kitchen, Tables & Reservations**: Full menu/combo/promo/sold-out management; internal ordering only (customer-facing QR menus, self-ordering and public ordering routes are switched off and answer HTTP 410); station-routed Kitchen Display System (KDS) with wait timers & statuses; table floor plan (assign/move/join/unjoin, waiter mobile orders); reservations & walk-in waitlist seating.
3. **Suppliers, Purchases, Inventory & Recipes**: Branch & storage location stock; unit conversions (`g`, `kg`, `mL`, `L`, `pcs`); low-stock alerts & valuation; transfers, department issues, counts, adjustments, waste; item & variant recipes with automatic sale deduction and non-auto-restocking refund waste rule; column-mapped Excel Supplier Invoice import (with duplicate flagging); bulk multi-ingredient Excel Recipe import (with exact row-level unit errors).
4. **Accounts & Supplier Ledger**: Chart of Accounts, automated double-entry journals (sales, tax, COGS, purchases, payments, refunds, waste), expenses, traceable journal reversals, full/partial supplier payments, interactive Supplier Ledger opening Purchase & Payment Vouchers, Cashbook, Payables Aging, Trial Balance, and Profit & Loss.
5. **Staff, Customers & Loyalty**: two active roles, **Owner** (full access, manages access and business settings) and **Manager** (runs day-to-day operations with the permissions the Owner assigns; enforced by the API as well as the screens), manager PIN approvals, audit history, staff clock-in/out & attendance hours reports, customer profiles, order history, loyalty earn & redeem, repeat-visit reports.
6. **Reports & Owner's Phone App**: Daily sales, payment breakdown, best sellers, food cost & waste, **Date × Hour** hourly sales grid (preserving separate daily rows across entire months + transaction drill-down + `.xlsx` export), and live Owner Mobile Dashboard with last-synced timestamp.
7. **KPRA RIMS Invoicing**: Official RIMS spec (`http://localhost:3000/api/invoice` Windows utility OR `https://kpra.gov.pk/api/rims-integration` direct HTTPS + test simulator), protected server-side credentials, Credit Note API for voids/refunds, verification QR URL on printed & digital receipts, durable retry queue, duplicate protection.
8. **Reliability, Offline Till & Handoff**: Multi-branch settings, Docker Compose + HTTPS/Tailscale remote access, restart-safe Windows offline till queue with idempotent sync & manager conflict review, backups, and full handoff docs.

---

## Quick Start & Full Illustrated Manual

- **Full Illustrated Feature, API & Local Setup Manual (PDF):** [docs/Viola_Cafe_Complete_Guide.pdf](docs/Viola_Cafe_Complete_Guide.pdf)
- **Setup, Remote Access & Platform Builds:** [docs/SETUP_AND_DEPLOYMENT.md](docs/SETUP_AND_DEPLOYMENT.md)
- **Backups & Restore:** [docs/BACKUP_AND_RESTORE.md](docs/BACKUP_AND_RESTORE.md)
- **Client Handoff Checklist:** [docs/HANDOFF_CHECKLIST.md](docs/HANDOFF_CHECKLIST.md)
