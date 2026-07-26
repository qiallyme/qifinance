-- QiFi clean financial core reset.
-- Archive dirty seed data before applying this reset:
--   public.qifi_dirty_seed_archives.archive_name = '2026-07-05_qifi_dirty_seed_archive.json'

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ---------------------------------------------------------------------------
-- Dirty legacy tables are no longer the live financial core.
-- The archive table is intentionally preserved.
-- ---------------------------------------------------------------------------

DROP TABLE IF EXISTS public.finance_ledger_entries CASCADE;
DROP TABLE IF EXISTS public.finance_master_transactions CASCADE;
DROP TABLE IF EXISTS public.finance_import_raw_rows CASCADE;
DROP TABLE IF EXISTS public.finance_import_batches CASCADE;
DROP TABLE IF EXISTS public.finance_transaction_rules CASCADE;
DROP TABLE IF EXISTS public.finance_categories CASCADE;
DROP TABLE IF EXISTS public.finance_statements CASCADE;
DROP TABLE IF EXISTS public.finance_recurring_schedules CASCADE;
DROP TABLE IF EXISTS public.finance_attachments CASCADE;
DROP TABLE IF EXISTS public.finance_obligations CASCADE;
DROP TABLE IF EXISTS public.finance_counterparties CASCADE;
DROP TABLE IF EXISTS public.finance_accounts CASCADE;

-- ---------------------------------------------------------------------------
-- Ownership boundary
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.organizations (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.workspaces (
    id TEXT PRIMARY KEY,
    organization_id TEXT NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    currency TEXT NOT NULL DEFAULT 'USD',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- Clean accounting dimensions
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.ledger_accounts (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    code TEXT NOT NULL,
    name TEXT NOT NULL,
    type TEXT NOT NULL CHECK (type IN ('asset', 'liability', 'equity', 'revenue', 'expense', 'clearing', 'suspense')),
    normal_balance TEXT NOT NULL CHECK (normal_balance IN ('debit', 'credit')),
    parent_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    description TEXT NOT NULL DEFAULT '',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (workspace_id, code),
    UNIQUE (workspace_id, name),
    CONSTRAINT ledger_payable_not_asset CHECK (
      NOT (type = 'asset' AND name ~* '(payable|current liabilities)')
    ),
    CONSTRAINT ledger_no_tax_form_names CHECK (
      name !~* '(schedule\\s*c|1040|form\\s+1040|tax\\s+line|line\\s+[0-9]+)'
    )
);

CREATE TABLE IF NOT EXISTS public.financial_accounts (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    institution TEXT,
    account_mask TEXT,
    account_kind TEXT NOT NULL CHECK (account_kind IN ('cash', 'checking', 'savings', 'credit_card', 'loan', 'wallet', 'platform', 'other')),
    source_provider TEXT,
    current_balance NUMERIC(15, 2) NOT NULL DEFAULT 0,
    currency TEXT NOT NULL DEFAULT 'USD',
    default_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (workspace_id, name)
);

CREATE TABLE IF NOT EXISTS public.categories (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    default_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (workspace_id, name)
);

CREATE TABLE IF NOT EXISTS public.tax_mappings (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    category_id TEXT REFERENCES public.categories(id) ON DELETE CASCADE,
    ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE CASCADE,
    tax_form TEXT NOT NULL,
    tax_line TEXT NOT NULL,
    label TEXT NOT NULL,
    notes TEXT NOT NULL DEFAULT '',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT tax_mapping_has_target CHECK (category_id IS NOT NULL OR ledger_account_id IS NOT NULL)
);

-- ---------------------------------------------------------------------------
-- Import and transaction pipeline
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.import_batches (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    financial_account_id TEXT REFERENCES public.financial_accounts(id) ON DELETE SET NULL,
    file_name TEXT NOT NULL,
    row_count INTEGER NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'staged' CHECK (status IN ('staged', 'reviewing', 'committed', 'failed')),
    column_mapping JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.import_rows_raw (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    import_batch_id UUID NOT NULL REFERENCES public.import_batches(id) ON DELETE CASCADE,
    row_number INTEGER NOT NULL,
    raw_data JSONB NOT NULL DEFAULT '{}'::jsonb,
    raw_hash TEXT NOT NULL DEFAULT '',
    normalized_status TEXT NOT NULL DEFAULT 'pending' CHECK (normalized_status IN ('pending', 'processed', 'ignored', 'error')),
    suggested_category_id TEXT REFERENCES public.categories(id) ON DELETE SET NULL,
    suggested_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    suggested_counterparty TEXT,
    memo TEXT NOT NULL DEFAULT '',
    error_message TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    financial_account_id TEXT REFERENCES public.financial_accounts(id) ON DELETE SET NULL,
    import_batch_id UUID REFERENCES public.import_batches(id) ON DELETE SET NULL,
    raw_row_id UUID REFERENCES public.import_rows_raw(id) ON DELETE SET NULL,
    transaction_date DATE NOT NULL,
    posted_date DATE,
    description_raw TEXT NOT NULL DEFAULT '',
    description_clean TEXT NOT NULL,
    counterparty TEXT NOT NULL DEFAULT '',
    amount NUMERIC(15, 2) NOT NULL,
    display_amount NUMERIC(15, 2) CHECK (display_amount IS NULL OR display_amount > 0),
    cash_effect_amount NUMERIC(15, 2),
    posting_template TEXT CHECK (
      posting_template IS NULL OR posting_template IN (
        'general_out',
        'general_in',
        'adjustment',
        'opening_debt',
        'borrowed_funds',
        'credit_purchase',
        'debt_payment'
      )
    ),
    posting_context JSONB NOT NULL DEFAULT '{}'::jsonb,
    currency TEXT NOT NULL DEFAULT 'USD',
    category_id TEXT REFERENCES public.categories(id) ON DELETE SET NULL,
    classification_status TEXT NOT NULL DEFAULT 'unclassified' CHECK (classification_status IN ('unclassified', 'suggested', 'classified', 'needs_review')),
    journal_status TEXT NOT NULL DEFAULT 'not_posted' CHECK (journal_status IN ('not_posted', 'draft', 'posted')),
    tags TEXT[] NOT NULL DEFAULT '{}',
    source_metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    primary_journal_entry_id UUID,
    reversal_of_transaction_id UUID REFERENCES public.transactions(id) ON DELETE RESTRICT,
    replacement_for_transaction_id UUID REFERENCES public.transactions(id) ON DELETE RESTRICT,
    corrected_by_transaction_id UUID REFERENCES public.transactions(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.journal_entries (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    transaction_id UUID REFERENCES public.transactions(id) ON DELETE CASCADE,
    entry_date DATE NOT NULL,
    description TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'posted', 'void')),
    source TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('manual', 'import', 'assistant', 'system')),
    obligation_id TEXT,
    reversal_of_journal_entry_id UUID REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
    replacement_for_journal_entry_id UUID REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
    corrected_by_journal_entry_id UUID REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    posted_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS public.journal_lines (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    journal_entry_id UUID NOT NULL REFERENCES public.journal_entries(id) ON DELETE CASCADE,
    ledger_account_id TEXT NOT NULL REFERENCES public.ledger_accounts(id) ON DELETE RESTRICT,
    debit NUMERIC(15, 2) NOT NULL DEFAULT 0,
    credit NUMERIC(15, 2) NOT NULL DEFAULT 0,
    memo TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT journal_line_one_side CHECK (
      debit >= 0 AND credit >= 0 AND debit <> credit
    )
);

CREATE TABLE IF NOT EXISTS public.classification_rules (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    pattern TEXT NOT NULL,
    match_field TEXT NOT NULL DEFAULT 'description' CHECK (match_field IN ('description', 'counterparty', 'raw_data')),
    suggested_category_id TEXT REFERENCES public.categories(id) ON DELETE SET NULL,
    suggested_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    suggested_tags TEXT[] NOT NULL DEFAULT '{}',
    suggested_counterparty TEXT NOT NULL DEFAULT '',
    description TEXT NOT NULL DEFAULT '',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT classification_rule_has_target CHECK (
      suggested_category_id IS NOT NULL OR suggested_ledger_account_id IS NOT NULL
    )
);

-- ---------------------------------------------------------------------------
-- Lean app-support tables retained outside the core accounting boundary.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.counterparties (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    tags TEXT[] NOT NULL DEFAULT '{}',
    is_business BOOLEAN NOT NULL DEFAULT TRUE,
    relationship_type TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    UNIQUE (workspace_id, name)
);

CREATE TABLE IF NOT EXISTS public.obligations (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    counterparty_id TEXT REFERENCES public.counterparties(id) ON DELETE SET NULL,
    transaction_id UUID REFERENCES public.transactions(id) ON DELETE SET NULL,
    replacement_transaction_id UUID REFERENCES public.transactions(id) ON DELETE SET NULL,
    correction_of_obligation_id TEXT REFERENCES public.obligations(id) ON DELETE RESTRICT,
    liability_ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE RESTRICT,
    amount NUMERIC(15, 2) NOT NULL,
    type TEXT NOT NULL,
    description TEXT NOT NULL,
    due_date DATE,
    status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'resolved', 'disputed')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Canonical template-aware finance posting.
CREATE TABLE IF NOT EXISTS public.finance_system_accounts (
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    account_key TEXT NOT NULL CHECK (
      account_key IN ('opening_balance_equity', 'interest_expense', 'import_suspense')
    ),
    ledger_account_id TEXT NOT NULL REFERENCES public.ledger_accounts(id) ON DELETE RESTRICT,
    required_type TEXT NOT NULL CHECK (
      required_type IN ('asset', 'liability', 'equity', 'revenue', 'expense', 'clearing', 'suspense')
    ),
    CONSTRAINT finance_system_account_role_type_check CHECK (
      (account_key = 'opening_balance_equity' AND required_type = 'equity')
      OR (account_key = 'interest_expense' AND required_type = 'expense')
      OR (account_key = 'import_suspense' AND required_type = 'suspense')
    ),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (workspace_id, account_key),
    UNIQUE (workspace_id, ledger_account_id)
);

CREATE TABLE IF NOT EXISTS public.finance_posting_idempotency (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    operation_type TEXT NOT NULL,
    idempotency_key TEXT NOT NULL,
    transaction_id UUID REFERENCES public.transactions(id) ON DELETE RESTRICT,
    journal_entry_id UUID REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
    obligation_id TEXT REFERENCES public.obligations(id) ON DELETE RESTRICT,
    result JSONB,
    completed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CHECK (BTRIM(operation_type) <> ''),
    CHECK (BTRIM(idempotency_key) <> ''),
    UNIQUE (workspace_id, operation_type, idempotency_key)
);

CREATE TABLE IF NOT EXISTS public.obligation_repayments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    obligation_id TEXT NOT NULL REFERENCES public.obligations(id) ON DELETE RESTRICT,
    transaction_id UUID NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
    journal_entry_id UUID NOT NULL REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
    principal_amount NUMERIC(15, 2) NOT NULL,
    interest_amount NUMERIC(15, 2) NOT NULL,
    remaining_principal NUMERIC(15, 2) NOT NULL,
    reversal_of_repayment_id UUID REFERENCES public.obligation_repayments(id) ON DELETE RESTRICT,
    is_reversal BOOLEAN NOT NULL DEFAULT FALSE,
    notes TEXT NOT NULL DEFAULT '',
    paid_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT obligation_repayment_amounts_check CHECK (
      (is_reversal AND principal_amount <= 0 AND interest_amount <= 0)
      OR
      (NOT is_reversal AND principal_amount >= 0 AND interest_amount >= 0
        AND principal_amount + interest_amount > 0)
    ),
    CHECK (remaining_principal >= 0),
    UNIQUE (transaction_id)
);

ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_primary_journal_entry_id_fkey;
ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_primary_journal_entry_id_fkey
  FOREIGN KEY (primary_journal_entry_id) REFERENCES public.journal_entries(id) ON DELETE SET NULL;

ALTER TABLE public.journal_entries
  DROP CONSTRAINT IF EXISTS journal_entries_obligation_id_fkey;
ALTER TABLE public.journal_entries
  ADD CONSTRAINT journal_entries_obligation_id_fkey
  FOREIGN KEY (obligation_id) REFERENCES public.obligations(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.attachments (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    transaction_id UUID REFERENCES public.transactions(id) ON DELETE SET NULL,
    financial_account_id TEXT REFERENCES public.financial_accounts(id) ON DELETE SET NULL,
    statement_id TEXT,
    counterparty_id TEXT REFERENCES public.counterparties(id) ON DELETE SET NULL,
    obligation_id TEXT REFERENCES public.obligations(id) ON DELETE SET NULL,
    schedule_id TEXT,
    file_name TEXT NOT NULL,
    file_type TEXT NOT NULL,
    data_url TEXT,
    bucket_name TEXT,
    object_path TEXT,
    file_size BIGINT,
    raw_ocr_text TEXT,
    parsed_ocr_json JSONB,
    processing_status TEXT,
    uploaded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    notes TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS public.statements (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    financial_account_id TEXT REFERENCES public.financial_accounts(id) ON DELETE SET NULL,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    opening_balance NUMERIC(15, 2) NOT NULL DEFAULT 0,
    closing_balance NUMERIC(15, 2) NOT NULL DEFAULT 0,
    is_reconciled BOOLEAN NOT NULL DEFAULT FALSE,
    reconciled_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.transactions
  ADD COLUMN IF NOT EXISTS reconciliation_id TEXT;

ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_reconciliation_id_fkey;

ALTER TABLE public.transactions
  ADD CONSTRAINT transactions_reconciliation_id_fkey
  FOREIGN KEY (reconciliation_id) REFERENCES public.statements(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.recurring_transactions (
    id TEXT PRIMARY KEY,
    workspace_id TEXT NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    amount NUMERIC(15, 2) NOT NULL,
    financial_account_id TEXT REFERENCES public.financial_accounts(id) ON DELETE SET NULL,
    category_id TEXT REFERENCES public.categories(id) ON DELETE SET NULL,
    ledger_account_id TEXT REFERENCES public.ledger_accounts(id) ON DELETE SET NULL,
    frequency TEXT NOT NULL CHECK (frequency IN ('weekly', 'monthly', 'quarterly', 'yearly')),
    next_due_date DATE NOT NULL,
    tags TEXT[] NOT NULL DEFAULT '{}',
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------------------
-- Guardrails
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.qifi_assert_classification_rule_targets_active()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.suggested_category_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.categories
    WHERE id = NEW.suggested_category_id AND is_active = TRUE
  ) THEN
    RAISE EXCEPTION 'classification rule cannot target inactive or missing category %', NEW.suggested_category_id;
  END IF;

  IF NEW.suggested_ledger_account_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.ledger_accounts
    WHERE id = NEW.suggested_ledger_account_id AND is_active = TRUE
  ) THEN
    RAISE EXCEPTION 'classification rule cannot target inactive or missing ledger account %', NEW.suggested_ledger_account_id;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.qifi_assert_posted_journal_balances()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
  debit_total NUMERIC(15, 2);
  credit_total NUMERIC(15, 2);
  line_count INTEGER;
BEGIN
  IF NEW.status <> 'posted' THEN
    RETURN NEW;
  END IF;

  SELECT
    COALESCE(SUM(debit), 0),
    COALESCE(SUM(credit), 0),
    COUNT(*)
  INTO debit_total, credit_total, line_count
  FROM public.journal_lines
  WHERE journal_entry_id = NEW.id;

  IF line_count < 2 OR debit_total <> credit_total THEN
    RAISE EXCEPTION 'posted journal entry % must balance; debit %, credit %, lines %',
      NEW.id, debit_total, credit_total, line_count;
  END IF;

  NEW.posted_at = COALESCE(NEW.posted_at, NOW());
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.qifi_prevent_posted_journal_line_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
  parent_status TEXT;
BEGIN
  SELECT status INTO parent_status
  FROM public.journal_entries
  WHERE id = COALESCE(NEW.journal_entry_id, OLD.journal_entry_id);

  IF parent_status = 'posted' THEN
    RAISE EXCEPTION 'posted journal entry lines cannot be modified';
  END IF;

  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_classification_rules_active_targets ON public.classification_rules;
CREATE TRIGGER trg_classification_rules_active_targets
BEFORE INSERT OR UPDATE ON public.classification_rules
FOR EACH ROW EXECUTE FUNCTION public.qifi_assert_classification_rule_targets_active();

DROP TRIGGER IF EXISTS trg_posted_journal_balances ON public.journal_entries;
CREATE TRIGGER trg_posted_journal_balances
BEFORE INSERT OR UPDATE OF status ON public.journal_entries
FOR EACH ROW EXECUTE FUNCTION public.qifi_assert_posted_journal_balances();

DROP TRIGGER IF EXISTS trg_posted_journal_line_mutation ON public.journal_lines;
CREATE TRIGGER trg_posted_journal_line_mutation
BEFORE UPDATE OR DELETE ON public.journal_lines
FOR EACH ROW EXECUTE FUNCTION public.qifi_prevent_posted_journal_line_mutation();

-- ---------------------------------------------------------------------------
-- Indexes
-- ---------------------------------------------------------------------------

CREATE INDEX IF NOT EXISTS idx_financial_accounts_workspace ON public.financial_accounts(workspace_id, is_active);
CREATE INDEX IF NOT EXISTS idx_ledger_accounts_workspace_code ON public.ledger_accounts(workspace_id, code);
CREATE INDEX IF NOT EXISTS idx_categories_workspace ON public.categories(workspace_id, is_active);
CREATE INDEX IF NOT EXISTS idx_import_rows_raw_batch ON public.import_rows_raw(import_batch_id);
CREATE INDEX IF NOT EXISTS idx_transactions_date ON public.transactions(transaction_date DESC);
CREATE INDEX IF NOT EXISTS idx_transactions_financial_account ON public.transactions(financial_account_id);
CREATE INDEX IF NOT EXISTS idx_transactions_reconciliation ON public.transactions(reconciliation_id);
CREATE INDEX IF NOT EXISTS idx_journal_entries_transaction ON public.journal_entries(transaction_id);
CREATE INDEX IF NOT EXISTS idx_journal_lines_entry ON public.journal_lines(journal_entry_id);
CREATE INDEX IF NOT EXISTS idx_journal_lines_ledger_account ON public.journal_lines(ledger_account_id);
CREATE INDEX IF NOT EXISTS idx_classification_rules_workspace ON public.classification_rules(workspace_id, is_active);
CREATE INDEX IF NOT EXISTS idx_attachments_transaction ON public.attachments(transaction_id);
CREATE INDEX IF NOT EXISTS idx_finance_posting_idempotency_lookup
  ON public.finance_posting_idempotency(workspace_id, operation_type, idempotency_key);
CREATE INDEX IF NOT EXISTS idx_obligation_repayments_obligation
  ON public.obligation_repayments(obligation_id, paid_at, id);
CREATE INDEX IF NOT EXISTS idx_transactions_primary_journal
  ON public.transactions(primary_journal_entry_id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_transactions_one_reversal_per_original
  ON public.transactions(reversal_of_transaction_id)
  WHERE reversal_of_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_transactions_one_replacement_per_original
  ON public.transactions(replacement_for_transaction_id)
  WHERE replacement_for_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_journal_entries_one_reversal_per_original
  ON public.journal_entries(reversal_of_journal_entry_id)
  WHERE reversal_of_journal_entry_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_journal_entries_one_replacement_per_original
  ON public.journal_entries(replacement_for_journal_entry_id)
  WHERE replacement_for_journal_entry_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- Clean seed
-- ---------------------------------------------------------------------------

INSERT INTO public.organizations (id, name) VALUES
  ('org-default', 'QiFi')
ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, updated_at = NOW();

INSERT INTO public.workspaces (id, organization_id, name, currency) VALUES
  ('default', 'org-default', 'QiFi Workspace', 'USD')
ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, currency = EXCLUDED.currency, updated_at = NOW();

INSERT INTO public.ledger_accounts (id, workspace_id, code, name, type, normal_balance, parent_ledger_account_id, description) VALUES
  ('ledger-assets', 'default', '1000', 'Assets', 'asset', 'debit', NULL, 'Asset accounts'),
  ('ledger-cash-on-hand', 'default', '1010', 'Cash on Hand', 'asset', 'debit', 'ledger-assets', 'Physical cash'),
  ('ledger-bank-accounts', 'default', '1020', 'Bank Accounts', 'asset', 'debit', 'ledger-assets', 'Checking and savings bank balances'),
  ('ledger-undeposited-funds', 'default', '1030', 'Undeposited Funds', 'asset', 'debit', 'ledger-assets', 'Funds received but not deposited'),
  ('ledger-accounts-receivable', 'default', '1100', 'Accounts Receivable', 'asset', 'debit', 'ledger-assets', 'Customer receivables'),
  ('ledger-prepaid-expenses', 'default', '1200', 'Prepaid Expenses', 'asset', 'debit', 'ledger-assets', 'Prepaid expense assets'),
  ('ledger-fixed-assets', 'default', '1500', 'Fixed Assets', 'asset', 'debit', 'ledger-assets', 'Long-lived business assets'),
  ('ledger-accumulated-depreciation', 'default', '1590', 'Accumulated Depreciation', 'asset', 'credit', 'ledger-fixed-assets', 'Contra-asset depreciation'),
  ('ledger-liabilities', 'default', '2000', 'Liabilities', 'liability', 'credit', NULL, 'Liability accounts'),
  ('ledger-accounts-payable', 'default', '2010', 'Accounts Payable', 'liability', 'credit', 'ledger-liabilities', 'Vendor payables'),
  ('ledger-credit-cards-payable', 'default', '2020', 'Credit Cards Payable', 'liability', 'credit', 'ledger-liabilities', 'Credit card balances'),
  ('ledger-sales-tax-payable', 'default', '2030', 'Sales Tax Payable', 'liability', 'credit', 'ledger-liabilities', 'Sales tax obligations'),
  ('ledger-payroll-tax-payable', 'default', '2040', 'Payroll Tax Payable', 'liability', 'credit', 'ledger-liabilities', 'Payroll tax obligations'),
  ('ledger-loans-payable', 'default', '2100', 'Loans Payable', 'liability', 'credit', 'ledger-liabilities', 'Loan balances'),
  ('ledger-accrued-liabilities', 'default', '2200', 'Accrued Liabilities', 'liability', 'credit', 'ledger-liabilities', 'Accrued obligations'),
  ('ledger-equity', 'default', '3000', 'Equity', 'equity', 'credit', NULL, 'Owner equity'),
  ('ledger-owner-contributions', 'default', '3010', 'Owner Contributions', 'equity', 'credit', 'ledger-equity', 'Owner contributions'),
  ('ledger-owner-draws', 'default', '3020', 'Owner Draws', 'equity', 'debit', 'ledger-equity', 'Owner draws'),
  ('ledger-opening-balance-equity', 'default', '3090', 'Opening Balance Equity', 'equity', 'credit', 'ledger-equity', 'Opening balance offset'),
  ('ledger-income', 'default', '4000', 'Income', 'revenue', 'credit', NULL, 'Income accounts'),
  ('ledger-service-income', 'default', '4010', 'Service Income', 'revenue', 'credit', 'ledger-income', 'Service revenue'),
  ('ledger-platform-gig-income', 'default', '4020', 'Platform/Gig Income', 'revenue', 'credit', 'ledger-income', 'Platform and gig income'),
  ('ledger-reimbursements', 'default', '4030', 'Reimbursements', 'revenue', 'credit', 'ledger-income', 'Reimbursed expenses'),
  ('ledger-other-income', 'default', '4090', 'Other Income', 'revenue', 'credit', 'ledger-income', 'Other income'),
  ('ledger-expenses', 'default', '5000', 'Expenses', 'expense', 'debit', NULL, 'Expense accounts'),
  ('ledger-advertising-marketing', 'default', '5010', 'Advertising & Marketing', 'expense', 'debit', 'ledger-expenses', 'Promotion and ads'),
  ('ledger-auto-vehicle', 'default', '5020', 'Auto & Vehicle', 'expense', 'debit', 'ledger-expenses', 'Vehicle expenses'),
  ('ledger-fuel', 'default', '5021', 'Fuel', 'expense', 'debit', 'ledger-auto-vehicle', 'Fuel expenses'),
  ('ledger-repairs-maintenance', 'default', '5022', 'Repairs & Maintenance', 'expense', 'debit', 'ledger-auto-vehicle', 'Repairs and maintenance'),
  ('ledger-insurance', 'default', '5023', 'Insurance', 'expense', 'debit', 'ledger-auto-vehicle', 'Insurance expense'),
  ('ledger-parking-tolls', 'default', '5024', 'Parking & Tolls', 'expense', 'debit', 'ledger-auto-vehicle', 'Parking and tolls'),
  ('ledger-meals', 'default', '5030', 'Meals', 'expense', 'debit', 'ledger-expenses', 'Meal expenses'),
  ('ledger-phone-internet', 'default', '5040', 'Phone & Internet', 'expense', 'debit', 'ledger-expenses', 'Phone and internet'),
  ('ledger-software-subscriptions', 'default', '5050', 'Software & Subscriptions', 'expense', 'debit', 'ledger-expenses', 'Software and subscriptions'),
  ('ledger-office-supplies', 'default', '5060', 'Office Supplies', 'expense', 'debit', 'ledger-expenses', 'Office supplies'),
  ('ledger-rent-lodging', 'default', '5070', 'Rent / Lodging', 'expense', 'debit', 'ledger-expenses', 'Rent and lodging'),
  ('ledger-professional-fees', 'default', '5080', 'Professional Fees', 'expense', 'debit', 'ledger-expenses', 'Legal, admin, and professional fees'),
  ('ledger-bank-fees', 'default', '5090', 'Bank Fees', 'expense', 'debit', 'ledger-expenses', 'Bank and processing fees'),
  ('ledger-interest-expense', 'default', '5095', 'Interest Expense', 'expense', 'debit', 'ledger-expenses', 'Interest paid on debt obligations'),
  ('ledger-taxes-licenses', 'default', '5100', 'Taxes & Licenses', 'expense', 'debit', 'ledger-expenses', 'Business taxes and licenses'),
  ('ledger-uncategorized-expense', 'default', '5990', 'Uncategorized Expense', 'expense', 'debit', 'ledger-expenses', 'Expenses needing review'),
  ('ledger-clearing', 'default', '9000', 'Clearing', 'clearing', 'debit', NULL, 'Clearing accounts'),
  ('ledger-import-suspense', 'default', '9010', 'Import Suspense', 'suspense', 'debit', 'ledger-clearing', 'Unknown import classifications'),
  ('ledger-transfer-clearing', 'default', '9020', 'Transfer Clearing', 'clearing', 'debit', 'ledger-clearing', 'Transfers between financial accounts'),
  ('ledger-personal-review-needed', 'default', '9030', 'Personal Review Needed', 'suspense', 'debit', 'ledger-clearing', 'Personal or ambiguous transactions')
ON CONFLICT (id) DO UPDATE SET
  code = EXCLUDED.code,
  name = EXCLUDED.name,
  type = EXCLUDED.type,
  normal_balance = EXCLUDED.normal_balance,
  parent_ledger_account_id = EXCLUDED.parent_ledger_account_id,
  description = EXCLUDED.description,
  is_active = TRUE,
  updated_at = NOW();

INSERT INTO public.finance_system_accounts (
  workspace_id,
  account_key,
  ledger_account_id,
  required_type
) VALUES
  ('default', 'opening_balance_equity', 'ledger-opening-balance-equity', 'equity'),
  ('default', 'interest_expense', 'ledger-interest-expense', 'expense'),
  ('default', 'import_suspense', 'ledger-import-suspense', 'suspense')
ON CONFLICT (workspace_id, account_key) DO UPDATE SET
  ledger_account_id = EXCLUDED.ledger_account_id,
  required_type = EXCLUDED.required_type,
  updated_at = NOW();

INSERT INTO public.financial_accounts (id, workspace_id, name, institution, account_mask, account_kind, source_provider, current_balance, currency, default_ledger_account_id) VALUES
  ('fa-square-checking', 'default', 'Square Checking', 'Square', NULL, 'checking', 'manual', 0, 'USD', 'ledger-bank-accounts'),
  ('fa-cash-app', 'default', 'Cash App', 'Cash App', NULL, 'wallet', 'manual', 0, 'USD', 'ledger-bank-accounts'),
  ('fa-cash-on-hand', 'default', 'Cash on Hand', NULL, NULL, 'cash', 'manual', 0, 'USD', 'ledger-cash-on-hand'),
  ('fa-chase-credit-card', 'default', 'Chase Credit Card', 'JPMorgan Chase', NULL, 'credit_card', 'manual', 0, 'USD', 'ledger-credit-cards-payable'),
  ('fa-mission-lane-card', 'default', 'Mission Lane Card', 'Mission Lane', NULL, 'credit_card', 'manual', 0, 'USD', 'ledger-credit-cards-payable'),
  ('fa-bridgecrest-loan', 'default', 'Bridgecrest Loan', 'Bridgecrest', NULL, 'loan', 'manual', 0, 'USD', 'ledger-loans-payable')
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name,
  institution = EXCLUDED.institution,
  account_kind = EXCLUDED.account_kind,
  default_ledger_account_id = EXCLUDED.default_ledger_account_id,
  updated_at = NOW();

INSERT INTO public.categories (id, workspace_id, name, description, default_ledger_account_id) VALUES
  ('cat-gas', 'default', 'Gas', 'Vehicle fuel', 'ledger-fuel'),
  ('cat-hotel', 'default', 'Hotel', 'Travel lodging', 'ledger-rent-lodging'),
  ('cat-food', 'default', 'Food', 'Meals and food', 'ledger-meals'),
  ('cat-lyft-rental', 'default', 'Lyft Rental', 'Rideshare vehicle rental', 'ledger-auto-vehicle'),
  ('cat-phone', 'default', 'Phone', 'Phone service', 'ledger-phone-internet'),
  ('cat-software', 'default', 'Software', 'Software and subscriptions', 'ledger-software-subscriptions'),
  ('cat-legal-admin', 'default', 'Legal/Admin', 'Professional and admin fees', 'ledger-professional-fees'),
  ('cat-personal-draw', 'default', 'Personal Draw', 'Owner personal draw', 'ledger-owner-draws'),
  ('cat-bank-fees', 'default', 'Bank Fees', 'Bank and processor fees', 'ledger-bank-fees'),
  ('cat-uncategorized', 'default', 'Uncategorized', 'Needs classification', 'ledger-import-suspense')
ON CONFLICT (id) DO UPDATE SET
  name = EXCLUDED.name,
  description = EXCLUDED.description,
  default_ledger_account_id = EXCLUDED.default_ledger_account_id,
  is_active = TRUE,
  updated_at = NOW();

INSERT INTO public.tax_mappings (id, workspace_id, category_id, ledger_account_id, tax_form, tax_line, label, notes) VALUES
  ('tax-gas-schedule-c-9', 'default', 'cat-gas', 'ledger-fuel', 'Schedule C', 'Line 9', 'Vehicle Fuel', ''),
  ('tax-software-schedule-c-18', 'default', 'cat-software', 'ledger-software-subscriptions', 'Schedule C', 'Line 18 or 27a', 'Software', ''),
  ('tax-meals-schedule-c-24b', 'default', 'cat-food', 'ledger-meals', 'Schedule C', 'Line 24b', 'Meals', ''),
  ('tax-professional-fees-schedule-c-17', 'default', 'cat-legal-admin', 'ledger-professional-fees', 'Schedule C', 'Line 17', 'Professional Services', '')
ON CONFLICT (id) DO UPDATE SET
  category_id = EXCLUDED.category_id,
  ledger_account_id = EXCLUDED.ledger_account_id,
  tax_form = EXCLUDED.tax_form,
  tax_line = EXCLUDED.tax_line,
  label = EXCLUDED.label,
  updated_at = NOW();

INSERT INTO public.classification_rules (id, workspace_id, pattern, suggested_category_id, suggested_ledger_account_id, suggested_tags, suggested_counterparty, description) VALUES
  ('rule-gas', 'default', 'gas', 'cat-gas', 'ledger-fuel', ARRAY['vehicle'], '', 'Fuel purchases'),
  ('rule-shell', 'default', 'shell', 'cat-gas', 'ledger-fuel', ARRAY['vehicle'], 'Shell', 'Shell fuel purchases'),
  ('rule-hotel', 'default', 'hotel', 'cat-hotel', 'ledger-rent-lodging', ARRAY['travel'], '', 'Hotel and lodging'),
  ('rule-github', 'default', 'github', 'cat-software', 'ledger-software-subscriptions', ARRAY['software'], 'GitHub', 'GitHub subscriptions'),
  ('rule-google', 'default', 'google', 'cat-software', 'ledger-software-subscriptions', ARRAY['software'], 'Google', 'Google subscriptions'),
  ('rule-phone', 'default', 'phone', 'cat-phone', 'ledger-phone-internet', ARRAY['utilities'], '', 'Phone service')
ON CONFLICT (id) DO UPDATE SET
  pattern = EXCLUDED.pattern,
  suggested_category_id = EXCLUDED.suggested_category_id,
  suggested_ledger_account_id = EXCLUDED.suggested_ledger_account_id,
  suggested_tags = EXCLUDED.suggested_tags,
  suggested_counterparty = EXCLUDED.suggested_counterparty,
  description = EXCLUDED.description,
  is_active = TRUE,
  updated_at = NOW();

-- ---------------------------------------------------------------------------
-- RLS and explicit Data API grants.
-- The Worker uses service_role, but grants keep PostgREST access intentional.
-- ---------------------------------------------------------------------------

ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.financial_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.ledger_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tax_mappings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.import_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.import_rows_raw ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.classification_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.counterparties ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.obligations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.finance_system_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.finance_posting_idempotency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.obligation_repayments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attachments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.recurring_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.qifi_dirty_seed_archives ENABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE, DELETE ON
  public.organizations,
  public.workspaces,
  public.financial_accounts,
  public.ledger_accounts,
  public.categories,
  public.tax_mappings,
  public.import_batches,
  public.import_rows_raw,
  public.transactions,
  public.journal_entries,
  public.journal_lines,
  public.classification_rules,
  public.counterparties,
  public.obligations,
  public.attachments,
  public.statements,
  public.recurring_transactions
TO service_role;

GRANT SELECT, INSERT, UPDATE ON public.finance_system_accounts TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.finance_posting_idempotency TO service_role;
GRANT SELECT, INSERT ON public.obligation_repayments TO service_role;

GRANT SELECT, INSERT ON public.qifi_dirty_seed_archives TO service_role;

-- ---------------------------------------------------------------------------
-- Canonical finance posting functions, protection triggers, and RPC grants.
-- Keep synchronized with 20260726090000_canonical_finance_posting.sql.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.qifi_validate_finance_system_account()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_account_type TEXT;
  v_is_active BOOLEAN;
  v_account_workspace TEXT;
BEGIN
  SELECT type, is_active, workspace_id
  INTO v_account_type, v_is_active, v_account_workspace
  FROM public.ledger_accounts
  WHERE id = NEW.ledger_account_id;

  IF NOT FOUND
    OR v_account_workspace <> NEW.workspace_id
    OR NOT v_is_active
    OR v_account_type <> NEW.required_type
  THEN
    RAISE EXCEPTION
      'configured system account % must be an active % account in workspace %',
      NEW.account_key,
      NEW.required_type,
      NEW.workspace_id;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.qifi_prevent_system_account_deletion()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM public.finance_system_accounts
    WHERE workspace_id = OLD.workspace_id
      AND ledger_account_id = OLD.id
  ) THEN
    RAISE EXCEPTION 'configured system account % cannot be deleted', OLD.id;
  END IF;
  RETURN OLD;
END;
$$;

CREATE OR REPLACE FUNCTION public.qifi_prevent_system_account_change()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_required_type TEXT;
BEGIN
  SELECT required_type
  INTO v_required_type
  FROM public.finance_system_accounts
  WHERE workspace_id = OLD.workspace_id
    AND ledger_account_id = OLD.id;

  IF FOUND AND (
    NOT NEW.is_active
    OR NEW.workspace_id <> OLD.workspace_id
    OR NEW.type <> v_required_type
  ) THEN
    RAISE EXCEPTION
      'configured system account % must remain active with type %',
      OLD.id,
      v_required_type;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.qifi_prevent_repayment_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
BEGIN
  RAISE EXCEPTION 'obligation repayment history is immutable';
END;
$$;

DROP TRIGGER IF EXISTS trg_finance_system_account_valid
  ON public.finance_system_accounts;
CREATE TRIGGER trg_finance_system_account_valid
BEFORE INSERT OR UPDATE
ON public.finance_system_accounts
FOR EACH ROW
EXECUTE FUNCTION public.qifi_validate_finance_system_account();

DROP TRIGGER IF EXISTS trg_ledger_system_account_delete
  ON public.ledger_accounts;
CREATE TRIGGER trg_ledger_system_account_delete
BEFORE DELETE
ON public.ledger_accounts
FOR EACH ROW
EXECUTE FUNCTION public.qifi_prevent_system_account_deletion();

DROP TRIGGER IF EXISTS trg_ledger_system_account_change
  ON public.ledger_accounts;
CREATE TRIGGER trg_ledger_system_account_change
BEFORE UPDATE OF workspace_id, type, is_active
ON public.ledger_accounts
FOR EACH ROW
EXECUTE FUNCTION public.qifi_prevent_system_account_change();

DROP TRIGGER IF EXISTS trg_obligation_repayment_immutable
  ON public.obligation_repayments;
CREATE TRIGGER trg_obligation_repayment_immutable
BEFORE UPDATE OR DELETE
ON public.obligation_repayments
FOR EACH ROW
EXECUTE FUNCTION public.qifi_prevent_repayment_mutation();

CREATE OR REPLACE FUNCTION public.qifi_finance_posting_core(
  p_workspace_id TEXT,
  p_payload JSONB,
  p_existing_transaction_id UUID DEFAULT NULL,
  p_existing_journal_entry_id UUID DEFAULT NULL,
  p_existing_obligation_id TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_template TEXT := p_payload->>'postingTemplate';
  v_context JSONB := COALESCE(p_payload->'context', '{}'::JSONB);
  v_display_amount NUMERIC(15, 2);
  v_cash_effect_amount NUMERIC(15, 2);
  v_requested_cash_effect NUMERIC(15, 2);
  v_financial_account_id TEXT := NULLIF(p_payload->>'financialAccountId', '');
  v_cash_ledger_account_id TEXT;
  v_debit_account_id TEXT;
  v_credit_account_id TEXT;
  v_system_account_id TEXT;
  v_interest_account_id TEXT;
  v_liability_account_id TEXT;
  v_linked_liability_account_id TEXT;
  v_requested_liability_account_id TEXT;
  v_posting_account_id TEXT;
  v_account_type TEXT;
  v_transaction_id UUID := COALESCE(p_existing_transaction_id, gen_random_uuid());
  v_journal_entry_id UUID := COALESCE(
    p_existing_journal_entry_id,
    gen_random_uuid()
  );
  v_obligation_id TEXT := p_existing_obligation_id;
  v_repayment_id UUID;
  v_transaction_date DATE := COALESCE(
    NULLIF(p_payload->>'transactionDate', '')::DATE,
    CURRENT_DATE
  );
  v_description TEXT := COALESCE(
    NULLIF(BTRIM(p_payload->>'description'), ''),
    REPLACE(INITCAP(v_template), '_', ' ')
  );
  v_counterparty TEXT := COALESCE(p_payload->>'counterparty', '');
  v_currency TEXT := COALESCE(NULLIF(p_payload->>'currency', ''), 'USD');
  v_source TEXT := COALESCE(NULLIF(p_payload->>'source', ''), 'manual');
  v_journal_status TEXT := COALESCE(
    NULLIF(p_payload->>'journalStatus', ''),
    'posted'
  );
  v_category_id TEXT := NULLIF(p_payload->>'categoryId', '');
  v_obligation_enabled BOOLEAN := COALESCE(
    (p_payload->'obligation'->>'enabled')::BOOLEAN,
    FALSE
  );
  v_counterparty_id TEXT;
  v_principal_amount NUMERIC(15, 2) := 0;
  v_interest_amount NUMERIC(15, 2) := 0;
  v_debit_total NUMERIC(15, 2);
  v_credit_total NUMERIC(15, 2);
  v_remaining_principal NUMERIC(15, 2);
  v_applied_principal NUMERIC(15, 2) := 0;
  v_result JSONB;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.workspaces WHERE id = p_workspace_id
  ) THEN
    RAISE EXCEPTION 'workspace % does not exist', p_workspace_id;
  END IF;

  IF v_template IS NULL OR v_template NOT IN (
    'general_out',
    'general_in',
    'adjustment',
    'opening_debt',
    'borrowed_funds',
    'credit_purchase',
    'debt_payment'
  ) THEN
    RAISE EXCEPTION 'unsupported posting template %', v_template;
  END IF;

  v_display_amount := (p_payload->>'displayAmount')::NUMERIC(15, 2);
  IF v_display_amount IS NULL OR v_display_amount <= 0 THEN
    RAISE EXCEPTION 'display amount must be positive';
  END IF;

  IF p_payload ? 'cashEffectAmount'
    AND JSONB_TYPEOF(p_payload->'cashEffectAmount') <> 'null'
  THEN
    v_requested_cash_effect :=
      (p_payload->>'cashEffectAmount')::NUMERIC(15, 2);
  END IF;

  IF v_source NOT IN ('manual', 'import', 'assistant', 'system') THEN
    RAISE EXCEPTION 'unsupported journal source %', v_source;
  END IF;
  IF v_journal_status NOT IN ('draft', 'posted') THEN
    RAISE EXCEPTION 'journal status must be draft or posted';
  END IF;

  IF v_financial_account_id IS NOT NULL THEN
    SELECT fa.default_ledger_account_id
    INTO v_cash_ledger_account_id
    FROM public.financial_accounts fa
    JOIN public.ledger_accounts la
      ON la.id = fa.default_ledger_account_id
     AND la.workspace_id = fa.workspace_id
    WHERE fa.id = v_financial_account_id
      AND fa.workspace_id = p_workspace_id
      AND fa.is_active
      AND la.is_active
      AND la.type = 'asset';

    IF NOT FOUND THEN
      RAISE EXCEPTION
        'active asset-backed financial account % not found',
        v_financial_account_id;
    END IF;
  END IF;

  IF v_template = 'general_out' THEN
    IF v_cash_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'general_out requires an active asset-backed financial account';
    END IF;
    v_posting_account_id := NULLIF(v_context->>'postingAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_posting_account_id
        AND workspace_id = p_workspace_id
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active posting account % not found', v_posting_account_id;
    END IF;
    v_debit_account_id := v_posting_account_id;
    v_credit_account_id := v_cash_ledger_account_id;
    v_cash_effect_amount := -v_display_amount;
  ELSIF v_template = 'general_in' THEN
    IF v_cash_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'general_in requires an active asset-backed financial account';
    END IF;
    v_posting_account_id := NULLIF(v_context->>'postingAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_posting_account_id
        AND workspace_id = p_workspace_id
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active posting account % not found', v_posting_account_id;
    END IF;
    v_debit_account_id := v_cash_ledger_account_id;
    v_credit_account_id := v_posting_account_id;
    v_cash_effect_amount := v_display_amount;
  ELSIF v_template = 'adjustment' THEN
    IF v_financial_account_id IS NOT NULL THEN
      RAISE EXCEPTION 'adjustment does not use a financial account';
    END IF;
    v_debit_account_id := NULLIF(v_context->>'debitAccountId', '');
    v_credit_account_id := NULLIF(v_context->>'creditAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_debit_account_id
        AND workspace_id = p_workspace_id
        AND is_active
    ) OR NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_credit_account_id
        AND workspace_id = p_workspace_id
        AND is_active
    ) THEN
      RAISE EXCEPTION 'adjustment requires active debit and credit accounts';
    END IF;
    v_cash_effect_amount := NULL;
  ELSIF v_template = 'opening_debt' THEN
    IF v_financial_account_id IS NOT NULL THEN
      RAISE EXCEPTION 'opening_debt does not use a financial account';
    END IF;
    SELECT fsa.ledger_account_id
    INTO v_system_account_id
    FROM public.finance_system_accounts fsa
    JOIN public.ledger_accounts la
      ON la.id = fsa.ledger_account_id
    WHERE fsa.workspace_id = p_workspace_id
      AND fsa.account_key = 'opening_balance_equity'
      AND fsa.required_type = 'equity'
      AND la.workspace_id = p_workspace_id
      AND la.type = 'equity'
      AND la.is_active;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'active opening balance equity system account is missing';
    END IF;
    v_liability_account_id := NULLIF(v_context->>'liabilityAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_liability_account_id
        AND workspace_id = p_workspace_id
        AND type = 'liability'
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active liability account % not found', v_liability_account_id;
    END IF;
    v_cash_effect_amount := NULL;
    v_debit_account_id := v_system_account_id;
    v_credit_account_id := v_liability_account_id;
  ELSIF v_template = 'borrowed_funds' THEN
    IF v_cash_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'borrowed_funds requires an active asset-backed financial account';
    END IF;
    v_liability_account_id := NULLIF(v_context->>'liabilityAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_liability_account_id
        AND workspace_id = p_workspace_id
        AND type = 'liability'
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active liability account % not found', v_liability_account_id;
    END IF;
    v_debit_account_id := v_cash_ledger_account_id;
    v_credit_account_id := v_liability_account_id;
    v_cash_effect_amount := v_display_amount;
  ELSIF v_template = 'credit_purchase' THEN
    IF v_financial_account_id IS NOT NULL THEN
      RAISE EXCEPTION 'credit_purchase does not use a financial account';
    END IF;
    v_posting_account_id := COALESCE(
      NULLIF(v_context->>'purchaseAccountId', ''),
      NULLIF(v_context->>'postingAccountId', '')
    );
    SELECT type
    INTO v_account_type
    FROM public.ledger_accounts
    WHERE id = v_posting_account_id
      AND workspace_id = p_workspace_id
      AND is_active;
    IF NOT FOUND OR v_account_type NOT IN ('expense', 'asset') THEN
      RAISE EXCEPTION
        'active expense or asset account % not found',
        v_posting_account_id;
    END IF;
    v_liability_account_id := NULLIF(v_context->>'liabilityAccountId', '');
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_liability_account_id
        AND workspace_id = p_workspace_id
        AND type = 'liability'
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active liability account % not found', v_liability_account_id;
    END IF;
    v_debit_account_id := v_posting_account_id;
    v_credit_account_id := v_liability_account_id;
    v_cash_effect_amount := NULL;
  ELSE
    IF v_cash_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'debt_payment requires an active asset-backed financial account';
    END IF;
    v_obligation_id := COALESCE(
      v_obligation_id,
      NULLIF(v_context->>'obligationId', ''),
      NULLIF(p_payload->>'obligationId', '')
    );
    IF v_obligation_id IS NULL THEN
      RAISE EXCEPTION 'debt_payment requires an obligation';
    END IF;

    SELECT amount, liability_ledger_account_id
    INTO v_remaining_principal, v_linked_liability_account_id
    FROM public.obligations
    WHERE id = v_obligation_id
      AND workspace_id = p_workspace_id
      AND status IN ('active', 'disputed')
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'active obligation % not found', v_obligation_id;
    END IF;
    IF v_linked_liability_account_id IS NULL THEN
      RAISE EXCEPTION
        'obligation % has no linked liability account',
        v_obligation_id;
    END IF;
    v_requested_liability_account_id :=
      NULLIF(v_context->>'liabilityAccountId', '');
    IF v_requested_liability_account_id IS NOT NULL
      AND v_requested_liability_account_id
        <> v_linked_liability_account_id
    THEN
      RAISE EXCEPTION
        'debt payment liability must match linked obligation liability';
    END IF;
    v_liability_account_id := v_linked_liability_account_id;
    IF NOT EXISTS (
      SELECT 1
      FROM public.ledger_accounts
      WHERE id = v_liability_account_id
        AND workspace_id = p_workspace_id
        AND type = 'liability'
        AND is_active
    ) THEN
      RAISE EXCEPTION 'active liability account % not found', v_liability_account_id;
    END IF;

    v_principal_amount := COALESCE(
      NULLIF(v_context->>'principalAmount', '')::NUMERIC(15, 2),
      v_display_amount
    );
    v_interest_amount := COALESCE(
      NULLIF(v_context->>'interestAmount', '')::NUMERIC(15, 2),
      0
    );
    IF v_principal_amount < 0
      OR v_interest_amount < 0
      OR v_principal_amount + v_interest_amount <> v_display_amount
    THEN
      RAISE EXCEPTION 'principal plus interest must equal display amount';
    END IF;
    IF v_principal_amount > v_remaining_principal THEN
      RAISE EXCEPTION 'principal exceeds remaining obligation balance';
    END IF;
    IF v_interest_amount > 0 THEN
      SELECT fsa.ledger_account_id
      INTO v_interest_account_id
      FROM public.finance_system_accounts fsa
      JOIN public.ledger_accounts la
        ON la.id = fsa.ledger_account_id
      WHERE fsa.workspace_id = p_workspace_id
        AND fsa.account_key = 'interest_expense'
        AND fsa.required_type = 'expense'
        AND la.workspace_id = p_workspace_id
        AND la.type = 'expense'
        AND la.is_active;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'active interest expense system account is missing';
      END IF;
    END IF;
    v_debit_account_id := v_liability_account_id;
    v_credit_account_id := v_cash_ledger_account_id;
    v_cash_effect_amount := -v_display_amount;
  END IF;

  IF v_debit_account_id = v_credit_account_id
    OR (
      v_interest_account_id IS NOT NULL
      AND v_interest_account_id = v_credit_account_id
    )
  THEN
    RAISE EXCEPTION 'debit and credit accounts must differ';
  END IF;

  IF v_requested_cash_effect IS NOT NULL
    AND v_requested_cash_effect IS DISTINCT FROM v_cash_effect_amount
  THEN
    RAISE EXCEPTION
      'cash effect % does not match template-derived amount %',
      v_requested_cash_effect,
      v_cash_effect_amount;
  END IF;

  IF p_existing_transaction_id IS NULL THEN
    INSERT INTO public.transactions (
      id,
      workspace_id,
      financial_account_id,
      transaction_date,
      posted_date,
      description_raw,
      description_clean,
      counterparty,
      amount,
      display_amount,
      cash_effect_amount,
      currency,
      category_id,
      classification_status,
      journal_status,
      posting_template,
      posting_context,
      source_metadata
    ) VALUES (
      v_transaction_id,
      p_workspace_id,
      v_financial_account_id,
      v_transaction_date,
      CASE WHEN v_journal_status = 'posted' THEN v_transaction_date END,
      v_description,
      v_description,
      v_counterparty,
      COALESCE(v_cash_effect_amount, v_display_amount),
      v_display_amount,
      v_cash_effect_amount,
      v_currency,
      v_category_id,
      'classified',
      v_journal_status,
      v_template,
      v_context,
      COALESCE(p_payload->'sourceMetadata', '{}'::JSONB)
    );

    INSERT INTO public.journal_entries (
      id,
      workspace_id,
      transaction_id,
      entry_date,
      description,
      status,
      source
    ) VALUES (
      v_journal_entry_id,
      p_workspace_id,
      v_transaction_id,
      v_transaction_date,
      v_description,
      'draft',
      v_source
    );
  ELSE
    UPDATE public.transactions
    SET financial_account_id = v_financial_account_id,
        transaction_date = v_transaction_date,
        posted_date = CASE
          WHEN v_journal_status = 'posted' THEN v_transaction_date
        END,
        description_raw = v_description,
        description_clean = v_description,
        counterparty = v_counterparty,
        amount = COALESCE(v_cash_effect_amount, v_display_amount),
        display_amount = v_display_amount,
        cash_effect_amount = v_cash_effect_amount,
        currency = v_currency,
        category_id = v_category_id,
        classification_status = 'classified',
        journal_status = v_journal_status,
        posting_template = v_template,
        posting_context = v_context,
        source_metadata = COALESCE(
          p_payload->'sourceMetadata',
          source_metadata
        ),
        updated_at = NOW()
    WHERE id = v_transaction_id
      AND workspace_id = p_workspace_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'editable transaction % not found', v_transaction_id;
    END IF;

    DELETE FROM public.journal_lines
    WHERE journal_entry_id = v_journal_entry_id;

    UPDATE public.journal_entries
    SET entry_date = v_transaction_date,
        description = v_description,
        status = 'draft',
        source = v_source,
        posted_at = NULL
    WHERE id = v_journal_entry_id
      AND transaction_id = v_transaction_id
      AND workspace_id = p_workspace_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION
        'editable journal entry % not found',
        v_journal_entry_id;
    END IF;
  END IF;

  IF v_template = 'debt_payment' THEN
    IF v_principal_amount > 0 THEN
      INSERT INTO public.journal_lines (
        workspace_id,
        journal_entry_id,
        ledger_account_id,
        debit,
        credit,
        memo
      ) VALUES (
        p_workspace_id,
        v_journal_entry_id,
        v_debit_account_id,
        v_principal_amount,
        0,
        'Debt principal'
      );
    END IF;
    IF v_interest_amount > 0 THEN
      INSERT INTO public.journal_lines (
        workspace_id,
        journal_entry_id,
        ledger_account_id,
        debit,
        credit,
        memo
      ) VALUES (
        p_workspace_id,
        v_journal_entry_id,
        v_interest_account_id,
        v_interest_amount,
        0,
        'Debt interest'
      );
    END IF;
    INSERT INTO public.journal_lines (
      workspace_id,
      journal_entry_id,
      ledger_account_id,
      debit,
      credit,
      memo
    ) VALUES (
      p_workspace_id,
      v_journal_entry_id,
      v_credit_account_id,
      0,
      v_display_amount,
      v_description
    );
  ELSE
    INSERT INTO public.journal_lines (
      workspace_id,
      journal_entry_id,
      ledger_account_id,
      debit,
      credit,
      memo
    ) VALUES
      (
        p_workspace_id,
        v_journal_entry_id,
        v_debit_account_id,
        v_display_amount,
        0,
        v_description
      ),
      (
        p_workspace_id,
        v_journal_entry_id,
        v_credit_account_id,
        0,
        v_display_amount,
        v_description
      );
  END IF;

  SELECT COALESCE(SUM(debit), 0), COALESCE(SUM(credit), 0)
  INTO v_debit_total, v_credit_total
  FROM public.journal_lines
  WHERE journal_entry_id = v_journal_entry_id;
  IF v_debit_total <= 0 OR v_debit_total <> v_credit_total THEN
    RAISE EXCEPTION
      'journal entry is not balanced: debit %, credit %',
      v_debit_total,
      v_credit_total;
  END IF;

  IF v_journal_status = 'posted' THEN
    UPDATE public.journal_entries
    SET status = 'posted',
        posted_at = NOW()
    WHERE id = v_journal_entry_id;
  END IF;

  UPDATE public.transactions
  SET primary_journal_entry_id = v_journal_entry_id
  WHERE id = v_transaction_id;

  IF v_template IN ('opening_debt', 'borrowed_funds', 'credit_purchase')
    AND (v_obligation_enabled OR v_obligation_id IS NOT NULL)
  THEN
    v_counterparty_id := COALESCE(
      NULLIF(p_payload->'obligation'->>'counterpartyId', ''),
      (
        SELECT counterparty_id
        FROM public.obligations
        WHERE id = v_obligation_id
      )
    );
    IF v_counterparty_id IS NULL OR NOT EXISTS (
      SELECT 1
      FROM public.counterparties
      WHERE id = v_counterparty_id
        AND workspace_id = p_workspace_id
    ) THEN
      RAISE EXCEPTION 'obligation requires a workspace counterparty';
    END IF;

    IF v_obligation_id IS NULL THEN
      v_obligation_id := 'obl-' || gen_random_uuid()::TEXT;
      INSERT INTO public.obligations (
        id,
        workspace_id,
        counterparty_id,
        transaction_id,
        amount,
        type,
        description,
        due_date,
        incurred_date,
        status,
        originating_journal_entry_id,
        liability_ledger_account_id
      ) VALUES (
        v_obligation_id,
        p_workspace_id,
        v_counterparty_id,
        v_transaction_id,
        v_display_amount,
        COALESCE(
          NULLIF(p_payload->'obligation'->>'type', ''),
          'i_owe'
        ),
        v_description,
        NULLIF(p_payload->'obligation'->>'dueDate', '')::DATE,
        v_transaction_date,
        'active',
        v_journal_entry_id,
        v_liability_account_id
      );
    ELSE
      SELECT COALESCE(SUM(principal_amount), 0)
      INTO v_applied_principal
      FROM public.obligation_repayments
      WHERE obligation_id = v_obligation_id;

      IF v_display_amount < v_applied_principal THEN
        RAISE EXCEPTION
          'corrected principal cannot be less than applied principal';
      END IF;

      UPDATE public.obligations
      SET counterparty_id = v_counterparty_id,
          transaction_id = v_transaction_id,
          replacement_transaction_id = CASE
            WHEN transaction_id <> v_transaction_id
            THEN v_transaction_id
            ELSE replacement_transaction_id
          END,
          amount = v_display_amount - v_applied_principal,
          description = v_description,
          due_date = COALESCE(
            NULLIF(p_payload->'obligation'->>'dueDate', '')::DATE,
            due_date
          ),
          incurred_date = v_transaction_date,
          status = CASE
            WHEN v_display_amount - v_applied_principal = 0 THEN 'resolved'
            ELSE 'active'
          END,
          settled_at = CASE
            WHEN v_display_amount - v_applied_principal = 0
            THEN COALESCE(settled_at, NOW())
            ELSE NULL
          END,
          settlement_transaction_id = CASE
            WHEN v_display_amount - v_applied_principal = 0
            THEN settlement_transaction_id
            ELSE NULL
          END,
          settlement_journal_entry_id = CASE
            WHEN v_display_amount - v_applied_principal = 0
            THEN settlement_journal_entry_id
            ELSE NULL
          END,
          originating_journal_entry_id = v_journal_entry_id,
          liability_ledger_account_id = v_liability_account_id,
          updated_at = NOW()
      WHERE id = v_obligation_id
        AND workspace_id = p_workspace_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'linked obligation % not found', v_obligation_id;
      END IF;
    END IF;
    UPDATE public.journal_entries
    SET obligation_id = v_obligation_id
    WHERE id = v_journal_entry_id;
  ELSIF v_template = 'debt_payment' THEN
    UPDATE public.obligations
    SET amount = amount - v_principal_amount,
        status = CASE
          WHEN amount - v_principal_amount = 0 THEN 'resolved'
          ELSE status
        END,
        settled_at = CASE
          WHEN amount - v_principal_amount = 0 THEN NOW()
          ELSE NULL
        END,
        settlement_transaction_id = CASE
          WHEN amount - v_principal_amount = 0 THEN v_transaction_id
          ELSE settlement_transaction_id
        END,
        settlement_journal_entry_id = CASE
          WHEN amount - v_principal_amount = 0 THEN v_journal_entry_id
          ELSE settlement_journal_entry_id
        END,
        updated_at = NOW()
    WHERE id = v_obligation_id
      AND workspace_id = p_workspace_id
    RETURNING amount INTO v_remaining_principal;

    INSERT INTO public.obligation_repayments (
      workspace_id,
      obligation_id,
      transaction_id,
      journal_entry_id,
      principal_amount,
      interest_amount,
      remaining_principal,
      notes
    ) VALUES (
      p_workspace_id,
      v_obligation_id,
      v_transaction_id,
      v_journal_entry_id,
      v_principal_amount,
      v_interest_amount,
      v_remaining_principal,
      COALESCE(v_context->>'repaymentNotes', '')
    )
    RETURNING id INTO v_repayment_id;
  END IF;

  SELECT JSONB_BUILD_OBJECT(
    'transaction', TO_JSONB(t),
    'journalEntry', TO_JSONB(je),
    'journalLines', COALESCE(
      (
        SELECT JSONB_AGG(TO_JSONB(jl) ORDER BY jl.created_at, jl.id)
        FROM public.journal_lines jl
        WHERE jl.journal_entry_id = je.id
      ),
      '[]'::JSONB
    ),
    'obligation', (
      SELECT TO_JSONB(o)
      FROM public.obligations o
      WHERE o.id = v_obligation_id
    ),
    'repayment', (
      SELECT TO_JSONB(r)
      FROM public.obligation_repayments r
      WHERE r.id = v_repayment_id
    )
  )
  INTO v_result
  FROM public.transactions t
  JOIN public.journal_entries je
    ON je.id = t.primary_journal_entry_id
  WHERE t.id = v_transaction_id;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.post_finance_transaction(
  p_workspace_id TEXT,
  p_operation_type TEXT,
  p_idempotency_key TEXT,
  p_payload JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_idempotency_id UUID;
  v_existing_result JSONB;
  v_result JSONB;
  v_transaction_id UUID;
  v_journal_entry_id UUID;
  v_obligation_id TEXT;
BEGIN
  IF NULLIF(BTRIM(p_operation_type), '') IS NULL THEN
    RAISE EXCEPTION 'operation type is required';
  END IF;
  IF NULLIF(BTRIM(p_idempotency_key), '') IS NULL THEN
    RAISE EXCEPTION 'idempotency key is required';
  END IF;

  INSERT INTO public.finance_posting_idempotency (
    workspace_id,
    operation_type,
    idempotency_key
  ) VALUES (
    p_workspace_id,
    p_operation_type,
    p_idempotency_key
  )
  ON CONFLICT (workspace_id, operation_type, idempotency_key) DO NOTHING
  RETURNING id INTO v_idempotency_id;

  IF v_idempotency_id IS NULL THEN
    SELECT result
    INTO v_existing_result
    FROM public.finance_posting_idempotency
    WHERE workspace_id = p_workspace_id
      AND operation_type = p_operation_type
      AND idempotency_key = p_idempotency_key;
    IF v_existing_result IS NULL THEN
      RAISE EXCEPTION 'idempotent posting is incomplete';
    END IF;
    RETURN v_existing_result;
  END IF;

  v_result := public.qifi_finance_posting_core(
    p_workspace_id,
    p_payload
  );
  v_transaction_id := (v_result->'transaction'->>'id')::UUID;
  v_journal_entry_id := (v_result->'journalEntry'->>'id')::UUID;
  v_obligation_id := NULLIF(v_result->'obligation'->>'id', '');

  UPDATE public.finance_posting_idempotency
  SET transaction_id = v_transaction_id,
      journal_entry_id = v_journal_entry_id,
      obligation_id = v_obligation_id,
      result = v_result,
      completed_at = NOW()
  WHERE id = v_idempotency_id;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.correct_finance_transaction(
  p_workspace_id TEXT,
  p_transaction_id UUID,
  p_idempotency_key TEXT,
  p_payload JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_idempotency_id UUID;
  v_existing_result JSONB;
  v_original public.transactions%ROWTYPE;
  v_original_journal public.journal_entries%ROWTYPE;
  v_original_obligation_id TEXT;
  v_original_repayment public.obligation_repayments%ROWTYPE;
  v_editable BOOLEAN;
  v_reversal_transaction_id UUID;
  v_reversal_journal_entry_id UUID;
  v_replacement_transaction_id UUID;
  v_replacement_journal_entry_id UUID;
  v_replacement_payload JSONB;
  v_result JSONB;
BEGIN
  IF NULLIF(BTRIM(p_idempotency_key), '') IS NULL THEN
    RAISE EXCEPTION 'idempotency key is required';
  END IF;

  INSERT INTO public.finance_posting_idempotency (
    workspace_id,
    operation_type,
    idempotency_key
  ) VALUES (
    p_workspace_id,
    'correct_finance_transaction',
    p_idempotency_key
  )
  ON CONFLICT (workspace_id, operation_type, idempotency_key) DO NOTHING
  RETURNING id INTO v_idempotency_id;

  IF v_idempotency_id IS NULL THEN
    SELECT result
    INTO v_existing_result
    FROM public.finance_posting_idempotency
    WHERE workspace_id = p_workspace_id
      AND operation_type = 'correct_finance_transaction'
      AND idempotency_key = p_idempotency_key;
    IF v_existing_result IS NULL THEN
      RAISE EXCEPTION 'idempotent correction is incomplete';
    END IF;
    RETURN v_existing_result;
  END IF;

  SELECT *
  INTO v_original
  FROM public.transactions
  WHERE id = p_transaction_id
    AND workspace_id = p_workspace_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'transaction % not found', p_transaction_id;
  END IF;
  IF v_original.corrected_by_transaction_id IS NOT NULL THEN
    RAISE EXCEPTION
      'transaction % has already been corrected',
      p_transaction_id;
  END IF;

  SELECT *
  INTO v_original_journal
  FROM public.journal_entries
  WHERE id = COALESCE(
    v_original.primary_journal_entry_id,
    (
      SELECT id
      FROM public.journal_entries
      WHERE transaction_id = p_transaction_id
      ORDER BY created_at, id
      LIMIT 1
    )
  )
    AND workspace_id = p_workspace_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'linked journal entry is missing';
  END IF;

  SELECT id
  INTO v_original_obligation_id
  FROM public.obligations
  WHERE workspace_id = p_workspace_id
    AND transaction_id = p_transaction_id
  ORDER BY created_at, id
  LIMIT 1
  FOR UPDATE;

  v_editable :=
    v_original_journal.status = 'draft'
    AND v_original_journal.source = 'manual'
    AND v_original.reconciliation_id IS NULL
    AND v_original.import_batch_id IS NULL
    AND v_original.raw_row_id IS NULL
    AND NOT EXISTS (
      SELECT 1
      FROM public.obligation_repayments
      WHERE transaction_id = v_original.id
    )
    AND COALESCE((v_original.posting_context->>'locked')::BOOLEAN, FALSE)
      = FALSE;

  IF v_editable THEN
    v_result := public.qifi_finance_posting_core(
      p_workspace_id,
      p_payload,
      v_original.id,
      v_original_journal.id,
      v_original_obligation_id
    ) || JSONB_BUILD_OBJECT(
      'correction',
      JSONB_BUILD_OBJECT(
        'mode', 'in_place',
        'originalTransactionId', v_original.id
      )
    );
  ELSE
    v_reversal_transaction_id := gen_random_uuid();
    v_reversal_journal_entry_id := gen_random_uuid();

    INSERT INTO public.transactions (
      id,
      workspace_id,
      financial_account_id,
      transaction_date,
      posted_date,
      description_raw,
      description_clean,
      counterparty,
      amount,
      display_amount,
      cash_effect_amount,
      currency,
      category_id,
      classification_status,
      journal_status,
      tags,
      source_metadata,
      reconciliation_id,
      posting_template,
      posting_context,
      reversal_of_transaction_id
    ) VALUES (
      v_reversal_transaction_id,
      p_workspace_id,
      v_original.financial_account_id,
      COALESCE(
        NULLIF(p_payload->>'transactionDate', '')::DATE,
        CURRENT_DATE
      ),
      CURRENT_DATE,
      '[Reversal] ' || v_original.description_raw,
      '[Reversal] ' || v_original.description_clean,
      v_original.counterparty,
      -v_original.amount,
      COALESCE(v_original.display_amount, ABS(v_original.amount)),
      -v_original.cash_effect_amount,
      v_original.currency,
      v_original.category_id,
      'classified',
      'posted',
      v_original.tags,
      JSONB_BUILD_OBJECT('correction', TRUE),
      NULL,
      v_original.posting_template,
      COALESCE(v_original.posting_context, '{}'::JSONB)
        || JSONB_BUILD_OBJECT('reversalOfTransactionId', v_original.id),
      v_original.id
    );

    INSERT INTO public.journal_entries (
      id,
      workspace_id,
      transaction_id,
      entry_date,
      description,
      status,
      source,
      reversal_of_journal_entry_id,
      obligation_id
    ) VALUES (
      v_reversal_journal_entry_id,
      p_workspace_id,
      v_reversal_transaction_id,
      COALESCE(
        NULLIF(p_payload->>'transactionDate', '')::DATE,
        CURRENT_DATE
      ),
      '[Reversal] ' || v_original_journal.description,
      'draft',
      'system',
      v_original_journal.id,
      v_original_obligation_id
    );

    INSERT INTO public.journal_lines (
      workspace_id,
      journal_entry_id,
      ledger_account_id,
      debit,
      credit,
      memo
    )
    SELECT
      workspace_id,
      v_reversal_journal_entry_id,
      ledger_account_id,
      credit,
      debit,
      '[Reversal] ' || memo
    FROM public.journal_lines
    WHERE journal_entry_id = v_original_journal.id;

    UPDATE public.journal_entries
    SET status = 'posted',
        posted_at = NOW()
    WHERE id = v_reversal_journal_entry_id;
    UPDATE public.transactions
    SET primary_journal_entry_id = v_reversal_journal_entry_id
    WHERE id = v_reversal_transaction_id;

    SELECT *
    INTO v_original_repayment
    FROM public.obligation_repayments
    WHERE transaction_id = v_original.id;

    IF FOUND THEN
      UPDATE public.obligations
      SET amount = amount + v_original_repayment.principal_amount,
          status = 'active',
          settled_at = NULL,
          settlement_transaction_id = NULL,
          settlement_journal_entry_id = NULL,
          updated_at = NOW()
      WHERE id = v_original_repayment.obligation_id;

      INSERT INTO public.obligation_repayments (
        workspace_id,
        obligation_id,
        transaction_id,
        journal_entry_id,
        principal_amount,
        interest_amount,
        remaining_principal,
        reversal_of_repayment_id,
        is_reversal,
        notes
      )
      SELECT
        p_workspace_id,
        v_original_repayment.obligation_id,
        v_reversal_transaction_id,
        v_reversal_journal_entry_id,
        -v_original_repayment.principal_amount,
        -v_original_repayment.interest_amount,
        amount,
        v_original_repayment.id,
        TRUE,
        'Accounting correction reversal'
      FROM public.obligations
      WHERE id = v_original_repayment.obligation_id;
    END IF;

    v_replacement_payload :=
      JSONB_SET(
        JSONB_SET(
          p_payload,
          '{journalStatus}',
          '"posted"'::JSONB,
          TRUE
        ),
        '{source}',
        '"system"'::JSONB,
        TRUE
      );
    v_result := public.qifi_finance_posting_core(
      p_workspace_id,
      v_replacement_payload,
      NULL,
      NULL,
      v_original_obligation_id
    );
    v_replacement_transaction_id :=
      (v_result->'transaction'->>'id')::UUID;
    v_replacement_journal_entry_id :=
      (v_result->'journalEntry'->>'id')::UUID;

    UPDATE public.transactions
    SET corrected_by_transaction_id = v_replacement_transaction_id
    WHERE id = v_original.id;
    UPDATE public.transactions
    SET replacement_for_transaction_id = v_original.id
    WHERE id = v_replacement_transaction_id;
    UPDATE public.journal_entries
    SET corrected_by_journal_entry_id = v_replacement_journal_entry_id
    WHERE id = v_original_journal.id;
    UPDATE public.journal_entries
    SET replacement_for_journal_entry_id = v_original_journal.id
    WHERE id = v_replacement_journal_entry_id;

    v_result := v_result || JSONB_BUILD_OBJECT(
      'correction',
      JSONB_BUILD_OBJECT(
        'mode', 'reversal_repost',
        'originalTransactionId', v_original.id,
        'originalJournalEntryId', v_original_journal.id,
        'reversalTransactionId', v_reversal_transaction_id,
        'reversalJournalEntryId', v_reversal_journal_entry_id,
        'replacementTransactionId', v_replacement_transaction_id,
        'replacementJournalEntryId', v_replacement_journal_entry_id
      )
    );
  END IF;

  UPDATE public.finance_posting_idempotency
  SET transaction_id = (v_result->'transaction'->>'id')::UUID,
      journal_entry_id = (v_result->'journalEntry'->>'id')::UUID,
      obligation_id = NULLIF(v_result->'obligation'->>'id', ''),
      result = v_result,
      completed_at = NOW()
  WHERE id = v_idempotency_id;

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_opening_debt(
  p_counterparty_id TEXT,
  p_liability_account_id TEXT,
  p_amount NUMERIC,
  p_description TEXT,
  p_incurred_date DATE,
  p_due_date DATE DEFAULT NULL
)
RETURNS public.obligations
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_workspace_id TEXT;
  v_result JSONB;
  v_obligation public.obligations%ROWTYPE;
BEGIN
  SELECT workspace_id
  INTO v_workspace_id
  FROM public.counterparties
  WHERE id = p_counterparty_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'counterparty % not found', p_counterparty_id;
  END IF;

  v_result := public.post_finance_transaction(
    v_workspace_id,
    'opening_debt_compatibility',
    gen_random_uuid()::TEXT,
    JSONB_BUILD_OBJECT(
      'postingTemplate', 'opening_debt',
      'displayAmount', p_amount,
      'financialAccountId', NULL,
      'transactionDate', p_incurred_date,
      'description', p_description,
      'context', JSONB_BUILD_OBJECT(
        'liabilityAccountId', p_liability_account_id
      ),
      'obligation', JSONB_BUILD_OBJECT(
        'enabled', TRUE,
        'counterpartyId', p_counterparty_id,
        'dueDate', p_due_date
      )
    )
  );

  SELECT *
  INTO v_obligation
  FROM public.obligations
  WHERE id = v_result->'obligation'->>'id';
  RETURN v_obligation;
END;
$$;

REVOKE ALL ON FUNCTION public.qifi_validate_finance_system_account()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.qifi_prevent_system_account_deletion()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.qifi_prevent_system_account_change()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.qifi_prevent_repayment_mutation()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.qifi_finance_posting_core(
  TEXT,
  JSONB,
  UUID,
  UUID,
  TEXT
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.post_finance_transaction(
  TEXT,
  TEXT,
  TEXT,
  JSONB
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.correct_finance_transaction(
  TEXT,
  UUID,
  TEXT,
  JSONB
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.create_opening_debt(
  TEXT,
  TEXT,
  NUMERIC,
  TEXT,
  DATE,
  DATE
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.post_finance_transaction(
  TEXT,
  TEXT,
  TEXT,
  JSONB
) TO service_role;
GRANT EXECUTE ON FUNCTION public.correct_finance_transaction(
  TEXT,
  UUID,
  TEXT,
  JSONB
) TO service_role;
GRANT EXECUTE ON FUNCTION public.create_opening_debt(
  TEXT,
  TEXT,
  NUMERIC,
  TEXT,
  DATE,
  DATE
) TO service_role;
