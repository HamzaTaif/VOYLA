# Viola Cafe: Owner and Manager One-Page Guide

Currency: PKR. Times and report dates use Pakistan time (PKT). Only two people sign in: the **Owner** and the **Manager**. There is no customer QR menu, self-ordering or public ordering in this deployment.

## 1. Sign in (Windows PC and phone)
1. Open **Viola Cafe** on the Windows PC or the Android/iOS phone.
2. Use **Server address** on the sign-in screen once, and enter the café's HTTPS address. Every device must use the same address.
3. Enter your username and password, then press **Sign in**. Both roles open on **Overview**.
   - Owner: runs the business and decides what the Manager may do (**Settings → Access**).
   - Manager: runs the day with the permissions the Owner has given. Anything not allowed is hidden in the app and refused by the server.
   - Development logins only: `owner` / `owner123`, `manager` / `manager123`. Change both passwords before opening.

## 2. Where things are
| Desktop sidebar | Phone | What is inside |
|---|---|---|
| Overview | Home | Net sales, bills, average bill, hourly or daily chart, **Needs attention**, recent sales, best sellers |
| Sales → Sell, Menu and prices | Sales | Billing, orders, cash shift; menu and prices |
| Operations → Tables, Kitchen | More | Tables and reservations; New / Preparing / Ready queue |
| Stock | More | Ingredients, purchases received, waste, counts, recipes |
| Purchasing → Suppliers, Invoices, Excel imports | More | Supplier ledger and vouchers; invoices; the two Excel imports |
| Accounts → Profit and expenses, KPRA invoices | More | Profit, expenses, cashbook, ledger; KPRA queue |
| Reports | Reports | Hourly sales, best sellers and payments, sales summary, food cost and waste |
| Settings | More | Owner only: Business, KPRA connection, Printers, Access. Everyone: Offline sync, Excel templates |

## 3. Make a sale (Sales → Sell)
1. Open a cash shift first: **Sales → Shift → Open shift**, enter the starting cash.
2. Search the menu or pick a category, then tap an item. Choose size and extras. Use **+** and **−** in the cart.
3. Dine-in, table, customer, notes and discount are behind **Order details**.
4. To serve another guest, press **New order** (separate cart). **Hold order for later (F8)** keeps a cart; **Orders → Resume** brings it back.
5. Press **Pay** (or **F9**). Choose Cash, Card Terminal, JazzCash, EasyPaisa or Bank Transfer, or turn on **Split payment**. If the payment fails the cart stays as it was.
6. No internet? The sale is saved on the device and shows **Waiting to sync**. It uploads once, when the connection returns.

## 4. Receipt, print and KPRA status
After payment a dialog shows three separate lines:
- **Sale saved**: the bill number. This is already final.
- **Printer**: Printed, Simulated, or Failed. If it failed, fix paper or cable and press **Retry print**. It reprints the same sale. Never ring the order again.
- **KPRA**: Queued, Sent, Confirmed or Failed. Press **Send to KPRA now** or **Retry KPRA**; failed invoices also retry on their own.

Reprint later: **Sales → Orders**, open the bill, **Reprint** (80 mm or 58 mm). Reprints say DUPLICATE. Void or refund: **Refund or void**, give a reason; a user with approval permission confirms with a PIN. The KPRA verification QR stays on every receipt.

## 5. Close a shift
**Sales → Shift → Close shift**. Count the drawer and enter the actual cash. Viola Cafe shows opening cash + cash sales + cash in − cash out = expected cash, then the difference, and totals by payment method. Use **Cash in or out** during the day for drops and petty cash.

## 6. Reports on the phone
1. **Home** shows today's net sales, bills and average bill, then the chart and short rows for low stock, overdue supplier invoices and KPRA items. Tap a row to open that record.
2. **Reports** opens a list. Choose **Hourly sales**, pick a date, tap an hour bar, then tap the bills.
3. **Best sellers and payments** shows horizontal bars. Change the date range at the top and tap a row for its bills.
4. **Hourly sales → Export to Excel** downloads one row per date and hour.
**Net sales** is sales before sales tax, after discounts and refunds. A refund is taken off the original sale's date. Seeded demo bills are labelled **Demo data**.

## 7. Excel imports (Purchasing → Excel imports)
Three steps for both imports: **Choose file → Review → Confirm**.
- **Review** lists what will import, and every problem with its **exact Excel row number** (duplicate invoice, unknown ingredient, wrong unit). Fix the file in Excel and press **Upload corrected file**. Nothing is saved until you press **Confirm**; a green **Import saved** message follows.
- Your own column names? Match each column in the mapping step.
- Templates: **Settings → Excel templates**, or the `templates/` folder.

| Template | Used for |
|---|---|
| `viola_cafe_supplier_invoice_template.xlsx` | Supplier invoices (Purchasing → Excel imports) |
| `viola_cafe_recipes_template.xlsx` | Recipes (Purchasing → Excel imports) |
| `viola_cafe_menu_template.xlsx` | Menu preparation |
| `viola_cafe_opening_stock_template.xlsx` | Opening stock |
| `viola_cafe_opening_supplier_balances_template.xlsx` | Opening supplier balances |

## 8. Supplier ledger
**Purchasing → Suppliers**: pick a supplier, filter, tap any row to open its voucher, then **Back to ledger**; the supplier, filter and scroll position are kept. **Supplier balance** is everything owed to that supplier. **Invoice balance** is what remains on one invoice.
