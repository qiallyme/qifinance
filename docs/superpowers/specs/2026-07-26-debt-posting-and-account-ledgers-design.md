# QiFi Debt Posting and Account Ledgers Design

## Goal

Repair QiFi's existing transaction entry, journal posting, and account-ledger navigation without creating a second finance model. The centralized QiApi remains the accounting authority at `https://api.qially.com/v1/finance/...`.

## Root Cause

QiFi currently conflates cash direction with accounting classification. The shared transaction form turns a positive or negative display amount into an income or expense assumption, filters most Asset and Liability accounts out of its account selector, and defaults context-created ledger transactions to Suspense. QiApi then derives a fixed two-line journal from the signed transaction amount, a Financial Account, and one category account.

This model cannot represent a cash-free opening debt, a credit purchase, or a debt payment split between principal and interest. The frontend also treats a transaction's Financial Account as the primary side when filtering and rendering, so an account ledger does not reliably show every journal line posted to a selected Chart of Accounts account.

The existing Accountability opening-debt RPC correctly debits Opening Balance Equity and credits a Liability, but it bypasses the transaction model. Keeping that as independent accounting behavior would prevent consistent editing, transaction-detail links, and reuse by the shared form.

## Canonical Posting Model

QiApi will own a canonical posting service. Callers send a posting template and positive display amounts; the server validates the referenced active ledger accounts, resolves any Financial Account to its `defaultLedgerAccountId`, constructs journal lines, verifies total debits equal total credits, and performs the mutation.

The supported templates are:

| Template | Debit | Credit |
| --- | --- | --- |
| General money out | selected posting account | selected cash/bank Asset account |
| General money in | selected cash/bank Asset account | selected posting account |
| Transfer or adjustment | explicitly selected debit account | explicitly selected credit account |
| Opening debt | Opening Balance Equity | selected Liability account |
| Borrowed funds received | selected cash/bank Asset account | selected Liability account |
| Purchase on credit | selected Expense or Asset account | selected Liability account |
| Debt payment | selected Liability account for principal plus Interest Expense for interest | selected cash/bank Asset account for total |

The API will reject zero or negative display amounts, missing accounts, inactive accounts, identical accounts on opposite sides, invalid account types for a selected template, and unbalanced lines. Principal is never an Expense; only the interest component uses Interest Expense.

Existing sign-based transaction requests remain accepted for compatibility and continue to produce their established balanced two-line journals. New and updated QiFi entry points use posting templates.

## Opening Debt and Accountability

An opening debt entered through the shared form creates one normal transaction, one linked journal entry, and its balanced lines without requiring a Financial Account. The transaction records the posting template and relevant ledger-account context needed for safe editing.

The same canonical service optionally creates an Accountability obligation in the same server-side operation. The operation stores explicit links among transaction, journal entry, obligation, liability account, and counterparty. A caller-supplied idempotency key prevents retries from creating duplicate transactions, journals, or obligations.

The Accountability opening-debt flow calls this same service with obligation creation enabled. The old `create_opening_debt` RPC remains only as a compatibility wrapper if a live caller still needs it; it delegates accounting work to the canonical implementation.

Existing obligations remain readable. Editing obligation metadata such as due date, notes, or repayment tracking does not alter journal amounts. Accounting amount changes are rejected from the obligation endpoint and must use the linked transaction correction workflow.

## Transaction Editing

Editing a transaction sends the complete posting template and expected transaction identity. QiApi validates the replacement posting before changing authoritative state, then replaces the linked journal lines as one logical operation. The transaction keeps a single journal entry relationship, and retries do not append duplicate lines.

Changing an opening-debt amount updates its debit to Opening Balance Equity and credit to the linked Liability. If the transaction has a linked obligation, its accounting principal reference is updated only through this correction workflow; obligation-only edits cannot change it.

Legacy transactions without stored template metadata remain editable through their existing sign-based compatibility behavior. Their historical category values and journal records are preserved.

## Frontend Entry Model

The shared `TransactionForm` becomes the one reusable entry surface for manual posts, account-ledger context, edits, Receipt Inbox creation, recurring schedules, and imported-transaction approval.

The form separates:

- cash direction: Money out, Money in, or Transfer / adjustment;
- accounting event: general posting or one of the four debt events;
- account roles: Posting account, Other account, Counter account, Liability account, and cash/bank account as appropriate.

The reusable ledger-account selector lists every active Asset, Liability, Equity, Revenue, Expense, Clearing, and Suspense account and displays code, name, and type. Archived accounts remain visible only when required to render an existing legacy transaction; they cannot be newly selected.

For `financialAccountId` context, the form preselects that Financial Account as the source and resolves its default ledger only for posting. For `ledgerAccountId` context, it preselects that Chart of Accounts account as the current posting account. It never confuses those identifiers and never replaces valid context with `suspense-uncategorized`.

## Account Navigation and Ledger View

Clicking an account row on `/accounts` uses router navigation to `/transactions?ledgerAccountId=<account-id>`. A separate visible Details/Edit action opens the existing inspection UI without triggering row navigation.

The transactions route derives its selected account directly from URL search parameters on every render, so refresh, copied URLs, Back, and Forward preserve context.

When `ledgerAccountId` is present, the page renders an account-ledger view from authoritative journal lines rather than signed transaction amounts. It shows account code, name, type, current balance, date, description, counterparty, debit, credit, running balance, and a link to full transaction details. Journal lines without a transaction remain readable, but canonical opening debts have a transaction link.

Running balance uses:

- Asset and Expense: debit minus credit;
- Liability, Equity, and Revenue: credit minus debit;
- Clearing and Suspense: the existing established normal-balance rule stored for the account.

Every journal line for the selected account is included regardless of whether the account was formerly labeled source or category.

## State Refresh

After every successful create, edit, approval, schedule generation, or obligation mutation, the existing store refreshes authoritative finance state from QiApi. The browser does not synthesize or persist an independent ledger.

## Compatibility

- Existing transactions and legacy category identifiers remain readable.
- Existing sign-based API clients continue to work.
- Existing Accountability records remain readable.
- The retired standalone QiFi API Worker is not restored.
- The centralized QiApi and current Supabase-backed journal tables remain the sole finance implementation.

## Testing

Frontend tests cover Chart of Accounts row navigation, URL persistence, complete account-line rendering, normal-balance running totals, contextual preselection, all active account types, editing, and shared form behavior.

QiApi unit and route tests cover each posting template, active-account and balance validation, idempotent opening debt, shared-form and Accountability equivalence, obligation linking, safe transaction correction, legacy expense/income compatibility, recurring and imported posting paths, and debit/credit equality.

Production smoke verifies Asset and Liability ledger URLs, contextual entry, expense posting, opening debt, borrowed funds, credit purchase, principal-only payment, principal-plus-interest payment, balances, journal lines, transaction details, and browser navigation behavior.

## Release

Changes are committed directly to each repository's `main` branch in focused commits. QiApi is deployed only after its tests, TypeScript, lint, and deployment validation pass. The frontend is deployed only after its tests, TypeScript, production build, and `git diff --check` pass. Production smoke follows both deployments and records exact commit and deployment identifiers.
