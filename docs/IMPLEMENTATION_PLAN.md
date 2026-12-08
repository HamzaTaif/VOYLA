# Viola Cafe Management System — Implementation Plan & Feature Checklist

**Target Market:** Real café operations in Pakistan (PKR currency, `Asia/Karachi` PKT local time, JazzCash / EasyPaisa / Card / Cash payments, 58 mm & 80 mm thermal printers, KPRA RIMS tax compliance).  
**Stack:** Flutter & Dart (Windows desktop, Android, iOS, Owner and Manager only) + Shared Dart Backend (Shelf) + PostgreSQL.

---

## Architecture & Core Design Decisions

1. **Precision Monetary Math:** All money stored in integer **paisa** (`1 PKR = 100 paisa`) in PostgreSQL (`BIGINT`) and shared Dart `Money` value objects to prevent floating-point drift across discounts, GST/sales tax, split bills, refunds, recipes, and double-entry ledgers.
2. **Timezone:** All timestamps stored in UTC (`TIMESTAMPTZ`) and converted to café local business time (`Asia/Karachi`, `UTC+5`) for receipts, KPRA `date_time` (`YYYY-MM-DD HH:MM:SS`), shifts, and date-by-hour reporting.
3. **Single Source of Truth & Remote Access:** Shared Dart REST + WebSocket API backed by PostgreSQL. Supports cloud hosting or self-hosted café server behind TLS reverse proxy (Caddy/Tailscale/Cloudflare Tunnel) with JWT authentication + RBAC so the owner's phone accesses live café data securely from anywhere.
4. **Idempotency & Offline Resilience:** Every checkout, stock movement, supplier posting, and KPRA submission carries a client/server `idempotency_key`. The Windows till caches menu data and persists offline orders locally across app restarts, syncing safely on reconnect and surfacing any conflicts to managers.
5. **KPRA RIMS Compliance:** Follows `https://posregistration.kpra.gov.pk/docs` exactly:
   - Single configured route per branch: **KPRA RIMS Windows Utility** (`http://localhost:3000/api/invoice`) OR **Direct Live KPRA API** (`https://kpra.gov.pk/api/rims-integration`), plus a local test simulator mode for lab/CI verification.
   - Exact required JSON keys (`ntn`, `pos_id`, `key`, `invoice_no`, `amount`, `tax_rate`, `tax_amount`, `total_amount`, `date_time`, optional `payment_mode`), with credentials kept strictly in protected backend config.
   - Credit Note API (`https://kpra.gov.pk/api/kpra-credit-note`) for full/partial voids and refunds.
   - Verification QR URL (`https://kpra.gov.pk/api/?pos_id=<POS_ID>&invoice_no=<INVOICE_NO>`) on 58 mm / 80 mm thermal receipts and digital receipts.
   - Durable retry queue with duplicate invoice protection.

---

## Staged Delivery Plan

- **Stage 1 — Project Setup, Shared Core, Database & End-to-End Sale:**
  - Monorepo workspace (`packages/viola_shared`, `backend`, `app`, `templates`, `docs`).
  - PostgreSQL schema migrations (`001`–`006`), seed data (realistic Pakistani café menu, staff roles, ingredients, recipes, suppliers, CoA).
  - Auth/JWT + RBAC + Manager Approval + Audit Trail.
  - End-to-end sale: waiter opens table order → kitchen KDS receives → cashier takes payment → recipe stock deducts → double-entry accounting posts → KPRA invoice queues/submits → receipt with QR prints → owner dashboard updates live.
- **Stage 2 — POS, Shifts, Printers, Menu, Kitchen, Tables, Reservations (internal use only):**
  - Full Counter POS (dine-in/takeaway/pickup/delivery, order sources, variants/modifiers/combos, multi-order tabs, hold/resume, split by guest/item, discounts/taxes, cash+change/card/digital wallets/split payments, voids/partial & full refunds).
  - Cashier shifts (open/close, cash in/out, expected vs counted cash, payment breakdown).
  - 58 mm / 80 mm receipt & kitchen ticket generator, test print, non-duplicating print retry.
  - Menu manager with live sold-out/price sync to the till. Customer-facing QR menu and self-ordering are disabled (HTTP 410).
  - Table floor plan (assign/move/join/split, multi-guest), reservations, walk-in waitlist, KDS stations.
- **Stage 3 — Suppliers, Purchases, Inventory, Recipes & Excel Imports:**
  - Ingredients with unit conversions (`g`, `kg`, `mL`, `L`, `pcs`), stock by branch & storage location, low-stock alerts, movements, transfers, department issues, counts, adjustments, waste.
  - Recipes per item/variant with automatic sale deduction and configurable void/refund stock policy (prepared food recorded as waste by default, not silently returned to usable stock).
  - Suppliers, POs, invoices (duplicate detection), GRNs, purchase returns.
  - Excel templates + Supplier Invoice import (column mapper, preview, validation, duplicate flagging) + Bulk Recipe import (multi-ingredient, row-level errors, preview).
- **Stage 4 — Accounting, Supplier Ledger, Staff/HR & Loyalty:**
  - Chart of Accounts, automated double-entry journals, vouchers, expenses, cash/bank accounts, traceable reversals.
  - Full & partial supplier payments, invoice balances/due dates/overdue, interactive Supplier Ledger opening Purchase Vouchers & Payment Vouchers.
  - Cashbook, Payables Aging, Trial Balance, Profit & Loss reports.
  - Staff clock-in/out, shifts, attendance & hours worked reports; Customer profiles, loyalty earn/redeem, promos, repeat visit reports.
- **Stage 5 — Reports, Date×Hour Analytics, Owner Mobile Experience & Offline Sync:**
  - Daily sales, payment breakdowns, cash closing, best sellers, food cost, waste, purchasing, supplier & staff reports, Excel export & printable views.
  - Hourly sales grouped by **both business date and hour** with drill-down transactions and Excel export.
  - Owner mobile home screen (live sales, open orders, low stock, supplier balances, KPRA status, last synced timestamp, permitted approvals & actions).
  - Windows till offline cache, restart-safe queue, idempotent sync & manager conflict resolution.
- **Stage 6 — Flutter UI Polish, Full Acceptance Verification & Handoff Deliverables:**
  - Complete Windows/Android/iOS responsive Flutter UI across all roles & modules.
  - Automated end-to-end verification of all 7 acceptance checks against live PostgreSQL + KPRA test simulator.
  - Flutter analyze, unit/widget tests, available platform builds, Docker Compose, setup/backup/restore & go-live handoff docs.

---

## Feature Checklist

- [x] **Core & Auth**: Multi-branch/register model, JWT auth, 2 active roles (`owner`, `manager` with Owner-assigned permissions), backend RBAC enforcement, manager approval & audit history
- [x] **1. Counter POS & Payments**: Dine-in/takeaway/pickup/delivery, order sources, search, variants/modifiers/combos/notes, hold/resume, multi-orders, discounts/taxes, cash/card/wallet/split payments, split bill by guest/item, 58/80mm receipts & reprint, manager-approved voids & full/partial refunds, cashier shifts, printer setup & test
- [x] **2. Menu, Kitchen, Tables & Reservations**: Full menu CRUD + sold-out, station-routed KDS with timers & statuses, table floor plan (assign/move/join/split, multi-guest, waiter mobile orders), reservations & walk-in waitlist
- [x] **3. Suppliers, Purchases, Inventory & Recipes**: Suppliers/POs/invoices/GRN/returns/payables, branch & storage location stock, issues/transfers/counts/adjustments/waste, unit conversions (`g`/`kg`/`mL`/`L`/`pcs`), low-stock alerts & valuation, item/variant recipes with sale deduction & void/refund stock handling, Excel supplier invoice import (template + column mapping + preview + duplicate check), Excel bulk recipe import (multi-ingredient + unit validation + row errors + preview)
- [x] **4. Accounts & Supplier Ledger**: Chart of Accounts, journals, vouchers, expenses, cash/bank, auto-posting from sales/tax/purchases/payments/refunds/COGS, full & partial supplier payments, interactive Supplier Ledger with Purchase & Payment Vouchers, Cashbook, Payables Aging, Trial Balance, P&L, traceable reversals
- [x] **5. Staff, Customers & Loyalty**: RBAC & audit history, clock-in/out & attendance/hours reports, customer profiles, order history, loyalty points earn/redeem, promos, repeat visit & loyalty reports
- [x] **6. Reports & Owner Phone App**: Sales/payment/cash/best-sellers/inventory/waste/food-cost/purchasing/staff reports, Date×Hour hourly sales grid with drill-down & Excel export, filters & printable views, Owner mobile live dashboard with last-synced indicator & permitted actions
- [x] **7. KPRA Invoicing**: Official RIMS spec (`localhost:3000/api/invoice` utility + `https://kpra.gov.pk/api/rims-integration` direct + simulator), protected credentials, pending/submitted/failed tracking, durable retry & duplicate protection, Credit Note API for voids/refunds, verification QR on receipts
- [x] **8. Reliability, Settings & Handoff**: Multi-branch settings, cloud & self-hosted deployment with secure remote access, Windows offline mode surviving restart + conflict view, precise math & idempotency, printer retry without duplicate sale, Excel templates & sample data, migrations, backup/restore & build/handoff docs
- [x] **Acceptance Checks 1–7**: All 7 end-to-end scenarios verified with passing automated tests & build checks
