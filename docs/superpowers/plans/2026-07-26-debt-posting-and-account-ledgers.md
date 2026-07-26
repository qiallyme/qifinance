# QiFi Debt Posting and Account Ledgers Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make QiApi atomically post template-aware balanced transactions and make QiFi navigate, render, and create transactions in true Chart of Accounts context.

**Architecture:** A Supabase migration adds explicit posting semantics, protected system-account configuration, idempotency, obligation repayment links, and one transactional RPC. QiApi validates and delegates all template-aware creates/corrections to that RPC while retaining the legacy signed-amount contract. QiFi shares posting types, role validators, selectors, and payload builders across its specialized entry surfaces and renders account ledgers from authoritative journal lines.

**Tech Stack:** PostgreSQL/Supabase RPC and RLS, TypeScript 5.9 QiApi on Hono/Cloudflare Workers, Vitest, React 19, React Router 7, TypeScript 5.8, Node test runner, Vite, Cloudflare Wrangler.

## Global Constraints

- Production finance API remains `https://api.qially.com/v1/finance/...`; do not restore the retired QiFi Worker.
- `display_amount` is positive event magnitude; `cash_effect_amount` is signed Financial Account movement and nullable for cash-free transactions.
- New template-aware accounting meaning comes from journal lines and posting metadata, never amount sign.
- Financial Accounts are optional for opening debt and explicit adjustments.
- Transaction, journal, lines, optional obligation/repayment, links, and idempotency commit in one database transaction.
- Protected accounting history is reversed and reposted; only unlocked unreconciled manual drafts may be edited in place.
- Archived accounts render history but cannot be selected for new postings.
- Opening Balance Equity, Interest Expense, and Suspense resolve by protected ID/configuration, never display name.
- Run tests, TypeScript, production builds, `git diff --check`, production deployment, and real-route smoke before completion.

---

### Task 1: Database Contract and Atomic Posting RPC

**Files:**
- Create: `supabase/migrations/20260726090000_canonical_finance_posting.sql`
- Modify: `supabase/migrations/schema.sql`
- Test: `C:/QiLabs/25_QiWorkers/251_QiApi/test/finance-posting-rpc.spec.ts`

**Interfaces:**
- Produces enum/check values `general_out`, `general_in`, `adjustment`, `opening_debt`, `borrowed_funds`, `credit_purchase`, `debt_payment`.
- Produces RPC `post_finance_transaction(p_workspace_id text, p_operation_type text, p_idempotency_key text, p_payload jsonb) returns jsonb`.
- Produces RPC `correct_finance_transaction(p_workspace_id text, p_transaction_id uuid, p_idempotency_key text, p_payload jsonb) returns jsonb`.
- Produces protected system-account rows keyed by `opening_balance_equity`, `interest_expense`, and `import_suspense`.

- [ ] **Step 1: Add failing RPC contract tests**

Test SQL-facing route fixtures for: cash-free opening debt, no partial records after invalid account failure, duplicate `(workspace_id, operation_type, idempotency_key)` returning the same IDs, principal/interest repayment history, and protected-transaction correction producing reversal plus replacement.

```ts
expect(result.transaction.financial_account_id).toBeNull();
expect(lines).toEqual(expect.arrayContaining([
  expect.objectContaining({ ledger_account_id: "ledger-opening-balance-equity", debit: 100, credit: 0 }),
  expect.objectContaining({ ledger_account_id: liabilityId, debit: 0, credit: 100 }),
]));
expect(await countRowsForKey(idempotencyKey)).toBe(1);
```

- [ ] **Step 2: Run the focused test and verify red**

Run: `npm test -- --run test/finance-posting-rpc.spec.ts` in `C:/QiLabs/25_QiWorkers/251_QiApi`  
Expected: FAIL because the RPC and columns do not exist.

- [ ] **Step 3: Add schema and constraints**

Add nullable `transactions.financial_account_id`, `display_amount numeric(15,2)`, `cash_effect_amount numeric(15,2)`, `posting_template text`, and `posting_context jsonb`; explicit transaction/journal/obligation link columns; `finance_system_accounts`; `finance_posting_idempotency` with `UNIQUE(workspace_id, operation_type, idempotency_key)`; and `obligation_repayments` with separate principal and interest.

- [ ] **Step 4: Implement transactional RPCs**

Within one PL/pgSQL call: validate positive display amounts, active/type-correct role accounts, protected system accounts, balance equality, remaining obligation principal, and edit eligibility; insert or return the idempotent result; create all linked rows; and rely on exception rollback rather than cleanup. Implement reversal-and-repost for protected records.

- [ ] **Step 5: Protect configured system accounts**

Add database triggers that reject deletion, archival, or incompatible type changes for configured system accounts.

- [ ] **Step 6: Update canonical schema and verify green**

Run the focused RPC test and migration/schema checks.  
Expected: PASS with no surviving partial rows and stable duplicate results.

- [ ] **Step 7: Commit database work in QiFi**

```powershell
git add supabase/migrations/20260726090000_canonical_finance_posting.sql supabase/migrations/schema.sql
git commit -m "feat: add atomic canonical finance posting"
```

### Task 2: QiApi Posting Types, Validation, and Routes

**Files:**
- Modify: `C:/QiLabs/25_QiWorkers/251_QiApi/src/modules/finance/schemas.ts`
- Modify: `C:/QiLabs/25_QiWorkers/251_QiApi/src/modules/finance/mappers.ts`
- Modify: `C:/QiLabs/25_QiWorkers/251_QiApi/src/modules/finance/services.ts`
- Modify: `C:/QiLabs/25_QiWorkers/251_QiApi/src/modules/finance/routes.ts`
- Modify: `C:/QiLabs/25_QiWorkers/251_QiApi/src/types/database.generated.ts`
- Test: `C:/QiLabs/25_QiWorkers/251_QiApi/test/finance-accounting.spec.ts`
- Test: `C:/QiLabs/25_QiWorkers/251_QiApi/test/finance-schedule.spec.ts`
- Test: `C:/QiLabs/25_QiWorkers/251_QiApi/test/finance-import.spec.ts`

**Interfaces:**
- Consumes database RPCs from Task 1.
- Produces `PostingTemplateInputSchema`, `PostingContextSchema`, and `PostingResult`.
- Produces `POST /v1/finance/transactions/post` and `POST /v1/finance/transactions/:id/correct`.
- Keeps legacy `POST/PATCH /transactions` compatible.

- [ ] **Step 1: Add failing API tests**

Cover all seven templates, missing Financial Account for opening debt/adjustment, role rejection, inactive/same account rejection, balance equality, legacy expense/income behavior, protected edit rejection, and correction links.

- [ ] **Step 2: Run focused API tests and verify red**

Run: `npm test -- --run test/finance-accounting.spec.ts test/finance-schedule.spec.ts test/finance-import.spec.ts`.

- [ ] **Step 3: Define request and response schemas**

```ts
type PostingRequest = {
  idempotencyKey: string;
  postingTemplate: PostingTemplate;
  displayAmount: number;
  cashEffectAmount?: number | null;
  financialAccountId?: string | null;
  context: PostingContext;
  obligation?: { enabled: boolean; counterpartyId: string; dueDate?: string | null; notes?: string };
};
```

- [ ] **Step 4: Delegate template-aware mutations to RPC**

Routes authenticate workspace, validate syntax, call the atomic RPC once, and return transaction/journal/obligation IDs. Remove the route-level Financial Account requirement for template-aware posts. Keep legacy `replaceJournalEntries` only for compatible legacy requests.

- [ ] **Step 5: Route Accountability through the canonical service**

Change `/obligations/opening-debt` into a compatibility adapter that builds `opening_debt` payload with obligation enabled and calls the same RPC. It must return the linked transaction and journal IDs.

- [ ] **Step 6: Update recurring/import/receipt posting adapters**

Specialized routes build the shared posting payload; finalized imported records become protected. Preserve raw signed import semantics while producing authoritative journal metadata.

- [ ] **Step 7: Regenerate/update database types and verify**

Run: `npm run cf-typegen`, `npm run typecheck`, focused tests.  
Expected: all pass.

- [ ] **Step 8: Commit QiApi**

```powershell
git -c safe.directory=C:/QiLabs/25_QiWorkers/251_QiApi -C C:/QiLabs/25_QiWorkers/251_QiApi add src test
git -c safe.directory=C:/QiLabs/25_QiWorkers/251_QiApi -C C:/QiLabs/25_QiWorkers/251_QiApi commit -m "feat: post canonical balanced finance transactions"
```

### Task 3: Shared QiFi Posting Contract and Account Roles

**Files:**
- Create: `app/qifinance-web/src/lib/posting.ts`
- Create: `app/qifinance-web/src/lib/posting.test.ts`
- Modify: `app/qifinance-web/src/types.ts`
- Modify: `app/qifinance-web/src/lib/qifinanceApi.ts`
- Modify: `app/qifinance-web/src/store.tsx`
- Modify: `app/qifinance-web/src/components/SearchableAccountSelect.tsx`

**Interfaces:**
- Produces `PostingTemplate`, `PostingRequest`, `PostingContext`, `PostingResult`.
- Produces `allowedAccountTypes(template, role)`, `validatePostingDraft(draft, accounts, financialAccounts)`, and `buildPostingRequest(draft)`.
- Produces store methods `postTransaction(request)` and `correctTransaction(id, request)` that always call `refreshApiState()` after success.

- [ ] **Step 1: Write failing posting-role tests**

Assert every active account type is searchable globally, while opening debt accepts Liability only, credit purchase accepts Expense/Asset, payment interest accepts Expense, inactive accounts fail, and contextual IDs remain distinct.

- [ ] **Step 2: Run and verify red**

Run: `npm test -- src/lib/posting.test.ts` in `app/qifinance-web`.

- [ ] **Step 3: Implement shared types, validators, and payload builders**

Use positive user-entered amounts and generate `crypto.randomUUID()` idempotency keys once per save attempt.

- [ ] **Step 4: Extend API client and authoritative store refresh**

Map nullable Financial Account, display/cash amounts, template context, journal IDs, and obligation IDs without browser-created journal lines.

- [ ] **Step 5: Generalize the account selector**

Display `code · name · type`; accept an allowed-type predicate; include inactive selected values only in read/edit rendering.

- [ ] **Step 6: Run tests and TypeScript**

Run: `npm test -- src/lib/posting.test.ts` and `npm run lint`.  
Expected: PASS.

- [ ] **Step 7: Commit shared frontend contract**

```powershell
git add app/qifinance-web/src
git commit -m "feat: share canonical transaction posting contract"
```

### Task 4: Manual and Contextual Transaction Form

**Files:**
- Modify: `app/qifinance-web/src/components/TransactionForm.tsx`
- Create: `app/qifinance-web/src/lib/transactionFormModel.ts`
- Create: `app/qifinance-web/src/lib/transactionFormModel.test.ts`
- Modify: `app/qifinance-web/src/components/LedgerView.tsx`

**Interfaces:**
- Consumes Task 3 posting helpers.
- Produces form model initialization for `financialAccountId`, `ledgerAccountId`, and existing transaction.

- [ ] **Step 1: Add failing model tests**

Cover neutral Money out/Money in/Transfer labels, four debt events, positive display amount, ledger-context preselection without Suspense, Financial-to-default-ledger resolution, all role filters, and edit reconstruction from journal lines.

- [ ] **Step 2: Run and verify red**

Run: `npm test -- src/lib/transactionFormModel.test.ts`.

- [ ] **Step 3: Implement the form model**

Keep Financial Account IDs and Ledger Account IDs in separate fields. Derive visible roles and validation from `postingTemplate`, never from amount sign alone.

- [ ] **Step 4: Refactor TransactionForm**

Add the smallest debt-event selector; show principal and optional interest for debt payment; optionally enable debt tracking for opening debt; use Posting/Other/Counter account wording; and submit canonical payloads.

- [ ] **Step 5: Pass URL context from LedgerView**

For ledger context, render `Add transaction to this account` and preselect the Chart of Accounts account. For financial context, preselect the Financial Account. Do not pass `suspense-uncategorized` when valid context exists.

- [ ] **Step 6: Verify form tests and TypeScript**

Run focused tests and `npm run lint`.

- [ ] **Step 7: Commit manual entry**

```powershell
git add app/qifinance-web/src/components/TransactionForm.tsx app/qifinance-web/src/components/LedgerView.tsx app/qifinance-web/src/lib/transactionFormModel*
git commit -m "feat: add contextual debt transaction entry"
```

### Task 5: Chart of Accounts Navigation and Deterministic Ledger

**Files:**
- Modify: `app/qifinance-web/src/components/ChartOfAccountsView.tsx`
- Modify: `app/qifinance-web/src/components/LedgerView.tsx`
- Create: `app/qifinance-web/src/lib/accountLedger.ts`
- Create: `app/qifinance-web/src/lib/accountLedger.test.ts`
- Modify: `app/qifinance-web/src/lib/financeMath.ts`

**Interfaces:**
- Produces `buildAccountLedger(account, journalEntries, journalLines, transactions)` with deterministic chronological running balances.

- [ ] **Step 1: Add failing navigation and ledger-model tests**

Test `/accounts` Liability row URL, direct URL selection, all lines for the account, normal-balance rules, tie ordering by date/timestamp/entry/line IDs, and journal-only row fallback.

- [ ] **Step 2: Run and verify red**

Run: `npm test -- src/lib/accountLedger.test.ts`.

- [ ] **Step 3: Change row navigation**

Use `navigate('/transactions?ledgerAccountId=' + encodeURIComponent(id))` for row clicks. Add a separate visible Details/Edit button that stops propagation and opens the drawer.

- [ ] **Step 4: Implement authoritative ledger model**

Sort oldest-to-newest by the four required keys; calculate debit/credit and running balance using account normal balance; optionally reverse only presentation order.

- [ ] **Step 5: Render account-ledger header and table**

Show code, name, type, current balance, date, description, counterparty, debit, credit, running balance, and transaction-details link or journal source fallback.

- [ ] **Step 6: Verify focused tests and TypeScript**

- [ ] **Step 7: Commit navigation and ledger**

```powershell
git add app/qifinance-web/src/components/ChartOfAccountsView.tsx app/qifinance-web/src/components/LedgerView.tsx app/qifinance-web/src/lib/accountLedger*
git commit -m "feat: navigate chart accounts to full ledgers"
```

### Task 6: Accountability Opening Debt and Repayments

**Files:**
- Modify: `app/qifinance-web/src/components/AccountabilityView.tsx`
- Modify: `app/qifinance-web/src/lib/qifinanceApi.ts`
- Modify: `app/qifinance-web/src/types.ts`
- Create: `app/qifinance-web/src/lib/debtTracking.test.ts`
- Test: `C:/QiLabs/25_QiWorkers/251_QiApi/test/finance-allocations.spec.ts`

**Interfaces:**
- Consumes canonical opening-debt and debt-payment API methods.
- Displays linked transaction, journal, outstanding principal, and immutable repayment history.

- [ ] **Step 1: Add failing equivalence and repayment tests**

Assert shared-form and Accountability opening debt have identical lines, one transaction only, linked obligation/journal IDs, retry stability, principal-only reduction, separate interest, and overpayment rejection.

- [ ] **Step 2: Run and verify red**

- [ ] **Step 3: Replace independent Accountability posting**

Build the same `opening_debt` payload with obligation enabled. Metadata editing omits principal. Repayment submits `debt_payment` with `obligationId`.

- [ ] **Step 4: Render links and repayment history**

Keep legacy obligations readable when link fields are null.

- [ ] **Step 5: Verify focused API/frontend tests**

- [ ] **Step 6: Commit Accountability integration**

```powershell
git add app/qifinance-web/src
git commit -m "feat: link debt accounting and repayment tracking"
```

### Task 7: Specialized Entry Adapters and Sign-Semantics Audit

**Files:**
- Modify: `app/qifinance-web/src/components/ReceiptInboxView.tsx`
- Modify: `app/qifinance-web/src/components/ReviewQueueView.tsx`
- Modify: `app/qifinance-web/src/components/ForecastView.tsx`
- Modify: `app/qifinance-web/src/components/ReconciliationView.tsx`
- Modify: `app/qifinance-web/src/components/ReportsView.tsx`
- Modify: `app/qifinance-web/src/components/CounterpartyView.tsx`
- Modify: `app/qifinance-web/src/components/EvidenceView.tsx`
- Modify: `app/qifinance-web/src/components/LedgerView.tsx`
- Modify: `app/qifinance-web/src/lib/receiptMatching.ts`
- Create: `app/qifinance-web/src/lib/transactionSemantics.ts`
- Create: `app/qifinance-web/src/lib/transactionSemantics.test.ts`

**Interfaces:**
- Produces `cashEffect(tx)`, `eventAmount(tx)`, `hasExpenseImpact(tx, lines, accounts)`, `hasRevenueImpact(...)`, and counterparty cash-flow helpers.

- [ ] **Step 1: Add failing legacy/template semantics tests**

Prove legacy sign reports remain unchanged, opening debt is neither revenue nor expense, debt principal is not expense, interest alone is expense, and receipt requirements follow expense/cash-payment journal impact.

- [ ] **Step 2: Run and verify red**

- [ ] **Step 3: Implement semantic helpers**

Use `cashEffectAmount` for template-aware cash presentation and fall back to legacy `amount`. Use journal lines for classification.

- [ ] **Step 4: Replace audited sign assumptions**

Update every repository match from the recorded `rg` audit. Recurring schedules, raw import rows, and reconciliation cash matching may retain signed planned/raw cash values; add comments/tests distinguishing them from accounting classification.

- [ ] **Step 5: Update specialized posting adapters**

Receipt, review, recurring generation, and reconciliation keep their own UI but call shared payload builders and API methods.

- [ ] **Step 6: Re-run the audit**

Run: `rg -n "amount\\s*[<>]=?\\s*0|\\.amount\\s*[<>]=?" app/qifinance-web/src C:/QiLabs/25_QiWorkers/251_QiApi/src`.  
Expected: remaining matches are tested legacy/raw cash comparisons, not template-aware accounting classification.

- [ ] **Step 7: Run tests and commit**

```powershell
git add app/qifinance-web/src
git commit -m "fix: derive transaction meaning from journal postings"
```

### Task 8: Full Regression Verification

**Files:**
- Modify: `scripts/smoke-production.mjs`
- Modify: `scripts/audit-production-browser.mjs`
- Modify: `.github/workflows/production-smoke.yml`

**Interfaces:**
- Verifies all required debt scenarios and navigation behavior against production.

- [ ] **Step 1: Add smoke assertions before deployment**

Cover Asset/Liability ledger URLs, direct refresh, contextual preselection, expense/income compatibility, opening debt, borrowed funds, credit purchase, principal payment, interest payment, balanced totals, obligation history, and correction rejection.

- [ ] **Step 2: Run QiApi verification**

Run in `251_QiApi`: `npm run typecheck`, `npm run lint`, `npm test`, `npm run build:check`.

- [ ] **Step 3: Run QiFi verification**

Run in `app/qifinance-web`: `npm test`, `npm run lint`, `npm run build`.

- [ ] **Step 4: Run repository hygiene checks**

Run `git diff --check` in both repositories and inspect `git status -sb`.

- [ ] **Step 5: Commit smoke coverage**

```powershell
git add scripts/smoke-production.mjs scripts/audit-production-browser.mjs .github/workflows/production-smoke.yml
git commit -m "test: cover production debt posting and ledgers"
```

### Task 9: Deploy, Smoke, and Record Evidence

**Files:**
- Modify: `todo.md`

**Interfaces:**
- Produces exact QiFi/QiApi commit IDs, Worker deployment version, frontend deployment URL/version, and production smoke evidence.

- [ ] **Step 1: Push both clean main branches**

Push QiApi and QiFi only after Task 8 is green.

- [ ] **Step 2: Apply the production database migration**

Use the repository's linked Supabase deployment path and verify the new RPC/configuration before API traffic uses it.

- [ ] **Step 3: Deploy QiApi**

Run `npm run deploy:production` in `251_QiApi`; record Worker version and health response.

- [ ] **Step 4: Deploy QiFi**

Run the existing frontend production deployment command; record deployment URL/version.

- [ ] **Step 5: Run authenticated API smoke**

Run `npm run smoke:production` in `app/qifinance-web`.

- [ ] **Step 6: Run browser smoke**

Run `npm run audit:production-browser`; explicitly verify Back, Forward, refresh, and copied ledger URL.

- [ ] **Step 7: Record evidence and final commit**

Update `todo.md` with commits, deployment IDs, routes, scenarios, and any remaining limitation; run `git diff --check`; commit the evidence.
