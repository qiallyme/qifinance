-- Canonical template-aware finance posting.
-- A PostgreSQL function call is one transaction: any raised error rolls back
-- the transaction, journal, obligation, repayment, links, and idempotency row.

ALTER TABLE public.transactions
  ALTER COLUMN financial_account_id DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS display_amount NUMERIC(15, 2),
  ADD COLUMN IF NOT EXISTS cash_effect_amount NUMERIC(15, 2),
  ADD COLUMN IF NOT EXISTS posting_template TEXT,
  ADD COLUMN IF NOT EXISTS posting_context JSONB NOT NULL DEFAULT '{}'::JSONB,
  ADD COLUMN IF NOT EXISTS primary_journal_entry_id UUID,
  ADD COLUMN IF NOT EXISTS reversal_of_transaction_id UUID,
  ADD COLUMN IF NOT EXISTS replacement_for_transaction_id UUID,
  ADD COLUMN IF NOT EXISTS corrected_by_transaction_id UUID;

ALTER TABLE public.transactions
  DROP CONSTRAINT IF EXISTS transactions_posting_template_check,
  ADD CONSTRAINT transactions_posting_template_check CHECK (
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
  DROP CONSTRAINT IF EXISTS transactions_display_amount_check,
  ADD CONSTRAINT transactions_display_amount_check CHECK (
    display_amount IS NULL OR display_amount > 0
  ),
  DROP CONSTRAINT IF EXISTS transactions_primary_journal_entry_id_fkey,
  ADD CONSTRAINT transactions_primary_journal_entry_id_fkey
    FOREIGN KEY (primary_journal_entry_id)
    REFERENCES public.journal_entries(id) ON DELETE SET NULL,
  DROP CONSTRAINT IF EXISTS transactions_reversal_of_transaction_id_fkey,
  ADD CONSTRAINT transactions_reversal_of_transaction_id_fkey
    FOREIGN KEY (reversal_of_transaction_id)
    REFERENCES public.transactions(id) ON DELETE RESTRICT,
  DROP CONSTRAINT IF EXISTS transactions_replacement_for_transaction_id_fkey,
  ADD CONSTRAINT transactions_replacement_for_transaction_id_fkey
    FOREIGN KEY (replacement_for_transaction_id)
    REFERENCES public.transactions(id) ON DELETE RESTRICT,
  DROP CONSTRAINT IF EXISTS transactions_corrected_by_transaction_id_fkey,
  ADD CONSTRAINT transactions_corrected_by_transaction_id_fkey
    FOREIGN KEY (corrected_by_transaction_id)
    REFERENCES public.transactions(id) ON DELETE RESTRICT;

ALTER TABLE public.journal_entries
  ADD COLUMN IF NOT EXISTS obligation_id TEXT,
  ADD COLUMN IF NOT EXISTS reversal_of_journal_entry_id UUID,
  ADD COLUMN IF NOT EXISTS replacement_for_journal_entry_id UUID,
  ADD COLUMN IF NOT EXISTS corrected_by_journal_entry_id UUID;

ALTER TABLE public.journal_entries
  DROP CONSTRAINT IF EXISTS journal_entries_reversal_of_journal_entry_id_fkey,
  ADD CONSTRAINT journal_entries_reversal_of_journal_entry_id_fkey
    FOREIGN KEY (reversal_of_journal_entry_id)
    REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
  DROP CONSTRAINT IF EXISTS journal_entries_replacement_for_journal_entry_id_fkey,
  ADD CONSTRAINT journal_entries_replacement_for_journal_entry_id_fkey
    FOREIGN KEY (replacement_for_journal_entry_id)
    REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
  DROP CONSTRAINT IF EXISTS journal_entries_corrected_by_journal_entry_id_fkey,
  ADD CONSTRAINT journal_entries_corrected_by_journal_entry_id_fkey
    FOREIGN KEY (corrected_by_journal_entry_id)
    REFERENCES public.journal_entries(id) ON DELETE RESTRICT;

ALTER TABLE public.obligations
  ADD COLUMN IF NOT EXISTS liability_ledger_account_id TEXT,
  ADD COLUMN IF NOT EXISTS replacement_transaction_id UUID,
  ADD COLUMN IF NOT EXISTS correction_of_obligation_id TEXT;

ALTER TABLE public.obligations
  DROP CONSTRAINT IF EXISTS obligations_liability_ledger_account_id_fkey,
  ADD CONSTRAINT obligations_liability_ledger_account_id_fkey
    FOREIGN KEY (liability_ledger_account_id)
    REFERENCES public.ledger_accounts(id) ON DELETE RESTRICT,
  DROP CONSTRAINT IF EXISTS obligations_replacement_transaction_id_fkey,
  ADD CONSTRAINT obligations_replacement_transaction_id_fkey
    FOREIGN KEY (replacement_transaction_id)
    REFERENCES public.transactions(id) ON DELETE SET NULL,
  DROP CONSTRAINT IF EXISTS obligations_correction_of_obligation_id_fkey,
  ADD CONSTRAINT obligations_correction_of_obligation_id_fkey
    FOREIGN KEY (correction_of_obligation_id)
    REFERENCES public.obligations(id) ON DELETE RESTRICT;

ALTER TABLE public.journal_entries
  DROP CONSTRAINT IF EXISTS journal_entries_obligation_id_fkey,
  ADD CONSTRAINT journal_entries_obligation_id_fkey
    FOREIGN KEY (obligation_id)
    REFERENCES public.obligations(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS public.finance_system_accounts (
  workspace_id TEXT NOT NULL
    REFERENCES public.workspaces(id) ON DELETE CASCADE,
  account_key TEXT NOT NULL CHECK (
    account_key IN (
      'opening_balance_equity',
      'interest_expense',
      'import_suspense'
    )
  ),
  ledger_account_id TEXT NOT NULL
    REFERENCES public.ledger_accounts(id) ON DELETE RESTRICT,
  required_type TEXT NOT NULL CHECK (
    required_type IN (
      'asset',
      'liability',
      'equity',
      'revenue',
      'expense',
      'clearing',
      'suspense'
    )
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
  workspace_id TEXT NOT NULL
    REFERENCES public.workspaces(id) ON DELETE CASCADE,
  operation_type TEXT NOT NULL,
  idempotency_key TEXT NOT NULL,
  transaction_id UUID
    REFERENCES public.transactions(id) ON DELETE RESTRICT,
  journal_entry_id UUID
    REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
  obligation_id TEXT
    REFERENCES public.obligations(id) ON DELETE RESTRICT,
  result JSONB,
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  CHECK (BTRIM(operation_type) <> ''),
  CHECK (BTRIM(idempotency_key) <> ''),
  UNIQUE (workspace_id, operation_type, idempotency_key)
);

CREATE TABLE IF NOT EXISTS public.obligation_repayments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id TEXT NOT NULL
    REFERENCES public.workspaces(id) ON DELETE CASCADE,
  obligation_id TEXT NOT NULL
    REFERENCES public.obligations(id) ON DELETE RESTRICT,
  transaction_id UUID NOT NULL
    REFERENCES public.transactions(id) ON DELETE RESTRICT,
  journal_entry_id UUID NOT NULL
    REFERENCES public.journal_entries(id) ON DELETE RESTRICT,
  principal_amount NUMERIC(15, 2) NOT NULL,
  interest_amount NUMERIC(15, 2) NOT NULL,
  remaining_principal NUMERIC(15, 2) NOT NULL,
  reversal_of_repayment_id UUID
    REFERENCES public.obligation_repayments(id) ON DELETE RESTRICT,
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

CREATE INDEX IF NOT EXISTS idx_finance_posting_idempotency_lookup
  ON public.finance_posting_idempotency (
    workspace_id,
    operation_type,
    idempotency_key
  );
CREATE INDEX IF NOT EXISTS idx_obligation_repayments_obligation
  ON public.obligation_repayments (obligation_id, paid_at, id);
CREATE INDEX IF NOT EXISTS idx_transactions_primary_journal
  ON public.transactions (primary_journal_entry_id);
CREATE INDEX IF NOT EXISTS idx_transactions_correction_links
  ON public.transactions (
    reversal_of_transaction_id,
    replacement_for_transaction_id
  );
CREATE UNIQUE INDEX IF NOT EXISTS uq_transactions_one_reversal_per_original
  ON public.transactions (reversal_of_transaction_id)
  WHERE reversal_of_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_transactions_one_replacement_per_original
  ON public.transactions (replacement_for_transaction_id)
  WHERE replacement_for_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_journal_entries_one_reversal_per_original
  ON public.journal_entries (reversal_of_journal_entry_id)
  WHERE reversal_of_journal_entry_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_journal_entries_one_replacement_per_original
  ON public.journal_entries (replacement_for_journal_entry_id)
  WHERE replacement_for_journal_entry_id IS NOT NULL;

INSERT INTO public.ledger_accounts (
  id,
  workspace_id,
  code,
  name,
  type,
  normal_balance,
  parent_ledger_account_id,
  description,
  is_active
)
SELECT
  'ledger-interest-expense',
  workspace_id,
  '5095',
  'Interest Expense',
  'expense',
  'debit',
  CASE
    WHEN workspace_id = 'default' THEN 'ledger-expenses'
    ELSE NULL
  END,
  'Interest paid on debt obligations',
  TRUE
FROM public.workspaces
WHERE id = 'default'
ON CONFLICT (id) DO UPDATE SET
  type = EXCLUDED.type,
  normal_balance = EXCLUDED.normal_balance,
  description = EXCLUDED.description,
  is_active = TRUE,
  updated_at = NOW();

INSERT INTO public.finance_system_accounts (
  workspace_id,
  account_key,
  ledger_account_id,
  required_type
)
SELECT
  workspace_id,
  account_key,
  ledger_account_id,
  required_type
FROM (
  SELECT
    'default'::TEXT AS workspace_id,
    'opening_balance_equity'::TEXT AS account_key,
    'ledger-opening-balance-equity'::TEXT AS ledger_account_id,
    'equity'::TEXT AS required_type
  UNION ALL
  SELECT
    'default',
    'interest_expense',
    'ledger-interest-expense',
    'expense'
  UNION ALL
  SELECT
    'default',
    'import_suspense',
    'ledger-import-suspense',
    'suspense'
) configured
WHERE EXISTS (
  SELECT 1
  FROM public.workspaces
  WHERE id = configured.workspace_id
)
ON CONFLICT (workspace_id, account_key) DO UPDATE SET
  ledger_account_id = EXCLUDED.ledger_account_id,
  required_type = EXCLUDED.required_type,
  updated_at = NOW();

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

ALTER TABLE public.finance_system_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.finance_posting_idempotency ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.obligation_repayments ENABLE ROW LEVEL SECURITY;

GRANT SELECT, INSERT, UPDATE
  ON public.finance_system_accounts
  TO service_role;
GRANT SELECT, INSERT, UPDATE
  ON public.finance_posting_idempotency
  TO service_role;
GRANT SELECT, INSERT
  ON public.obligation_repayments
  TO service_role;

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
