# QiFi Debt Posting and Account Ledgers Design

## Goal

Repair QiFi's existing transaction entry, journal posting, and account-ledger navigation without creating a second finance model. The centralized QiApi remains the accounting authority at `https://api.qially.com/v1/finance/...`.

## Root Cause

QiFi currently conflates cash direction with accounting classification. The shared transaction form turns a positive or negative display amount into an income or expense assumption, filters most Asset and Liability accounts out of its account selector, and defaults context-created ledger transactions to Suspense. QiApi then derives a fixed two-line journal from the signed transaction amount, a Financial Account, and one category account.

This model cannot represent a cash-free opening debt, a credit purchase, or a debt payment split between principal and interest. The frontend also treats a transaction's Financial Account as the primary side when filtering and rendering, so an account ledger does not reliably show every journal line posted to a selected Chart of Accounts account.

The existing Accountability opening-debt RPC correctly debits Opening Balance Equity and credits a Liability, but it bypasses the transaction model. Keeping that as independent accounting behavior would prevent consistent editing, transaction-detail links, and reuse by the shared form.

## Canonical Posting Model

QiApi will own a canonical posting service. Callers send a posting template and positive display amounts; the server validates the referenced active ledger accounts, resolves any Financial Account to its `defaultLedgerAccountId`, constructs journal lines, verifies total debits equal total credits, and performs the mutation.

### Transaction Amount Semantics

Template-aware transactions separate concepts that the legacy signed `amount` field conflates:

- `display_amount`: the positive event amount shown to the user;
- `cash_effect_amount`: the signed movement through a Financial Account, nullable for a cash-free event and zero only where an explicit no-cash representation is needed for compatibility;
- `posting_template`: the server-recognized accounting event;
- template-specific posting context containing ledger-account roles, principal, interest, and optional obligation context.

An opening debt has a positive `display_amount`, a null `cash_effect_amount`, no Financial Account, and an `opening_debt` template. It is neither income nor expense. A debt payment has a negative cash effect equal to principal plus interest, but only its Interest Expense journal line is an expense.

The legacy `amount` column and signed request behavior remain supported for existing records and callers. New template-aware views, reports, Assistant calculations, receipt requirements, sent/received summaries, and forecasts derive accounting classification and account impact from authoritative journal lines and posting metadata rather than the legacy amount sign.

Implementation includes a repository-wide audit of every `amount < 0`, `amount > 0`, sign-based sort/filter, and other signed-amount assumption in the frontend and central API. Each consumer is explicitly classified as legacy-compatible cash presentation or converted to journal-derived template-aware behavior.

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

### Template Account Roles

Every active account type is searchable through the reusable selector, but each template restricts each role:

- Opening debt: configured Opening Balance Equity debit and selected active Liability credit.
- Borrowed funds: Asset-backed Financial Account debit and selected active Liability credit.
- Purchase on credit: selected active Expense or Asset debit and selected active Liability credit.
- Debt payment: selected active Liability debit for principal, configured active Interest Expense debit for optional interest, and Asset-backed Financial Account credit for total.
- General money out: selected valid posting-account debit and Asset-backed Financial Account credit.
- General money in: Asset-backed Financial Account debit and selected valid posting-account credit.
- Transfer or adjustment: explicit active debit and credit ledger accounts.

Archived accounts render historical records but cannot be selected for new postings. Same-account lines are rejected unless a future template explicitly defines and validates a multi-line use case.

### Protected System Accounts

Opening Balance Equity, Interest Expense, Import Suspense, and other reserved accounts are resolved through protected workspace system-account configuration or stable protected IDs, never display names. The posting RPC verifies existence, active state, and required type before use. Configured or referenced system accounts cannot be deleted or changed to an incompatible type.

### Financial Account Optionality

`financial_account_id` becomes nullable through the database, generated types, mappers, schemas, routes, client types, and UI. Opening debt and explicit journal adjustments are normal transactions without a Financial Account. Transaction details, filters, reports, and ledger rendering tolerate its absence and show the actual journal accounts.

## Opening Debt and Accountability

An opening debt entered through the shared form creates one normal transaction, one linked journal entry, and its balanced lines without requiring a Financial Account. The transaction records the posting template and relevant ledger-account context needed for safe editing.

The same canonical service optionally creates an Accountability obligation in the same database operation. The operation stores explicit links among transaction, journal entry, obligation, liability account, and counterparty. A caller-supplied idempotency key prevents retries from creating duplicate transactions, journals, or obligations.

The Accountability opening-debt flow calls this same service with obligation creation enabled. The old `create_opening_debt` RPC remains only as a compatibility wrapper if a live caller still needs it; it delegates accounting work to the canonical implementation.

Existing obligations remain readable. Editing obligation metadata such as due date, notes, or repayment tracking does not alter journal amounts. Accounting amount changes are rejected from the obligation endpoint and must use the linked transaction correction workflow.

### Genuine Atomicity and Idempotency

One database RPC/function provides the transaction boundary for transaction creation, journal entry creation, journal-line insertion, optional obligation creation, relationship links, repayment history, and idempotency record. No route performs a sequence of inserts followed by compensating cleanup.

The database enforces a unique idempotency key scoped by workspace and operation type. Repeating a completed key returns the existing linked transaction, journal, and obligation result. Concurrent duplicate requests cannot create duplicate accounting records. Any validation or write failure rolls back every part of the mutation, including the idempotency record.

### Repayment Integration

A debt payment may reference an existing obligation. The atomic posting operation links the payment transaction to that obligation, records an immutable repayment-history item, applies only principal to outstanding principal, and keeps interest separate. It rejects principal greater than the remaining balance unless a future explicit overpayment treatment is selected. The journal remains the accounting authority; the obligation and repayment records provide operational tracking.

## Transaction Editing

Editing a transaction sends the complete posting template and expected transaction identity. QiApi checks the transaction's audit state before changing accounting:

- An unlocked, unreconciled manual draft may be edited in place atomically, retaining one journal-entry relationship without appending duplicate lines.
- A reconciled, locked, reported, imported-finalized, or otherwise posted transaction cannot have journal lines silently replaced. The API rejects direct editing and requires an explicit correction operation that creates a reversal and replacement posting linked to the original.

Changing an opening-debt amount is an accounting correction. For an editable draft, the atomic correction updates its Opening Balance Equity debit, Liability credit, and linked obligation principal reference. For a protected transaction, reversal-and-repost preserves the original journal, creates linked reversing and replacement entries, and updates operational obligation state through the correction relationship.

Obligation due dates, notes, collection status, and repayment notes remain independently editable. Obligation-only routes reject changes to original principal. Legacy transactions without stored template metadata retain compatible display and request behavior, subject to the same audit-state protection.

## Frontend Entry Model

`TransactionForm` remains the reusable surface for manual posts, contextual account creation, and transaction editing.

The form separates:

- cash direction: Money out, Money in, or Transfer / adjustment;
- accounting event: general posting or one of the four debt events;
- account roles: Posting account, Other account, Counter account, Liability account, and cash/bank account as appropriate.

The reusable ledger-account selector lists every active Asset, Liability, Equity, Revenue, Expense, Clearing, and Suspense account and displays code, name, and type. Archived accounts remain visible only when required to render an existing legacy transaction; they cannot be newly selected.

For `financialAccountId` context, the form preselects that Financial Account as the source and resolves its default ledger only for posting. For `ledgerAccountId` context, it preselects that Chart of Accounts account as the current posting account. It never confuses those identifiers and never replaces valid context with `suspense-uncategorized`.

Receipt review, imported-transaction approval, recurring schedules, and Accountability retain purpose-built interfaces. They share posting-template types, role validation, reusable account selectors, payload builders, API methods, and the canonical server posting service. No specialized flow maintains independent debit/credit guesses.

## Account Navigation and Ledger View

Clicking an account row on `/accounts` uses router navigation to `/transactions?ledgerAccountId=<account-id>`. A separate visible Details/Edit action opens the existing inspection UI without triggering row navigation.

The transactions route derives its selected account directly from URL search parameters on every render, so refresh, copied URLs, Back, and Forward preserve context.

When `ledgerAccountId` is present, the page renders an account-ledger view from authoritative journal lines rather than signed transaction amounts. It shows account code, name, type, current balance, date, description, counterparty, debit, credit, running balance, and a link to full transaction details when one exists. Journal lines without a transaction show journal-entry description, source, and metadata instead of a broken link.

Running balance uses:

- Asset and Expense: debit minus credit;
- Liability, Equity, and Revenue: credit minus debit;
- Clearing and Suspense: the existing established normal-balance rule stored for the account.

Every journal line for the selected account is included regardless of whether the account was formerly labeled source or category.

Ledger rows are ordered deterministically for calculation by effective entry date, posting timestamp, journal entry ID, and journal line ID. Running balances are calculated oldest-to-newest. The UI may display newest-first, but each row retains the running balance calculated at its deterministic chronological position.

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

QiApi unit, database, and route tests cover each posting template, active-account and balance validation, idempotent opening debt, shared-form and Accountability equivalence, obligation linking, safe transaction correction, legacy expense/income compatibility, recurring and imported posting paths, and debit/credit equality.

Regression coverage also proves:

- opening debt has no income or expense classification;
- cash-free transactions succeed without a Financial Account;
- a failed posting leaves no partial transaction, journal, obligation, repayment, or idempotency record;
- duplicate idempotency keys return the existing result;
- reconciled or otherwise protected transactions cannot be silently rewritten;
- reversal-and-repost preserves the original audit trail;
- sign-based reports remain correct for legacy transactions;
- template-aware reports derive meaning from journal lines;
- obligation principal decreases only by payment principal, never interest;
- repayment history is preserved;
- ledger ordering and running balances are deterministic.

Production smoke verifies Asset and Liability ledger URLs, contextual entry, expense posting, opening debt, borrowed funds, credit purchase, principal-only payment, principal-plus-interest payment, balances, journal lines, transaction details, and browser navigation behavior.

## Release

Changes are committed directly to each repository's `main` branch in focused commits. QiApi is deployed only after its tests, TypeScript, lint, and deployment validation pass. The frontend is deployed only after its tests, TypeScript, production build, and `git diff --check` pass. Production smoke follows both deployments and records exact commit and deployment identifiers.
