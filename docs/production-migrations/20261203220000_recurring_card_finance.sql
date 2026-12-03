-- TARGET: JR CLINIC ldrqcbqaekmohwpneekx ONLY.
-- Not applied by this change: available migration tools target another database.
-- Requires the existing finance tables, finance_has_role, calculate_payment_fee,
-- calculate_professional_commission and existing cash protection triggers.
-- Apply through lov_database--migration only when connected to the target project.
DO $$ BEGIN
  IF to_regclass('public.financial_access') IS NULL
     OR to_regprocedure('public.calculate_payment_fee(uuid,numeric,integer,date)') IS NULL
     OR to_regprocedure('public.finance_has_role(text[])') IS NULL THEN
    RAISE EXCEPTION 'JR Clinic financial prerequisites missing; do not apply to another database.';
  END IF;
END $$;

INSERT INTO public.payment_methods(code,name,is_card,is_cash,is_active,sort_order)
VALUES ('card_recurring','Cartão recorrente',true,false,true,35)
ON CONFLICT (code) DO NOTHING;

CREATE OR REPLACE FUNCTION public.finance_validate_fee_percent()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
BEGIN
  IF new.fee_percent IS NULL OR new.fee_percent < 0 OR new.fee_percent > 100
     OR new.fee_percent::text IN ('NaN','Infinity','-Infinity') THEN
    RAISE EXCEPTION 'A taxa deve ficar entre 0 e 100%%.';
  END IF;
  IF (new.installments_min <> 1 OR new.installments_max <> 1) AND EXISTS (
    SELECT 1 FROM public.payment_methods pm WHERE pm.id = new.payment_method_id AND pm.code = 'card_recurring'
  ) THEN RAISE EXCEPTION 'Configure a taxa de cartão recorrente para 1x.'; END IF;
  RETURN new;
END $$;
CREATE TRIGGER finance_validate_fee_percent BEFORE INSERT OR UPDATE OF fee_percent,installments_min,installments_max,payment_method_id
ON public.payment_method_fees FOR EACH ROW EXECUTE FUNCTION public.finance_validate_fee_percent();

CREATE TABLE public.recurring_card_contracts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  client_id uuid NOT NULL REFERENCES public.clients(id),
  professional_id uuid REFERENCES public.professionals(id),
  service_id uuid REFERENCES public.services(id),
  description text NOT NULL,
  notes text NOT NULL DEFAULT '',
  installment_count integer NOT NULL CHECK (installment_count BETWEEN 1 AND 600),
  starting_installment integer NOT NULL DEFAULT 1,
  first_due_date date NOT NULL,
  anchor_day integer NOT NULL CHECK (anchor_day BETWEEN 1 AND 31),
  fee_snapshot jsonb NOT NULL,
  creation_key uuid NOT NULL UNIQUE,
  creation_request jsonb NOT NULL,
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (starting_installment BETWEEN 1 AND installment_count)
);
REVOKE ALL ON public.recurring_card_contracts FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.recurring_card_contracts TO authenticated;
GRANT ALL ON public.recurring_card_contracts TO service_role;
ALTER TABLE public.recurring_card_contracts ENABLE ROW LEVEL SECURITY;
CREATE POLICY recurring_card_contracts_finance_read ON public.recurring_card_contracts
FOR SELECT TO authenticated USING (public.finance_has_role(ARRAY['admin','finance','reception']));

CREATE TABLE public.recurring_card_installments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  contract_id uuid NOT NULL REFERENCES public.recurring_card_contracts(id),
  installment_number integer NOT NULL,
  due_date date NOT NULL,
  original_due_date date NOT NULL,
  gross_amount numeric(12,2) NOT NULL CHECK (gross_amount > 0),
  fee_amount numeric(12,2) NOT NULL CHECK (fee_amount >= 0),
  net_amount numeric(12,2) NOT NULL CHECK (net_amount >= 0),
  fee_snapshot jsonb NOT NULL,
  state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','received','refused','cancelled')),
  refusal_reason text,
  notes text NOT NULL DEFAULT '',
  receivable_id uuid UNIQUE REFERENCES public.accounts_receivable(id),
  financial_entry_id uuid UNIQUE REFERENCES public.financial_entries(id),
  received_at timestamptz,
  revision integer NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(contract_id,installment_number),
  CHECK (gross_amount = fee_amount + net_amount),
  CHECK ((state = 'received') = (financial_entry_id IS NOT NULL AND received_at IS NOT NULL))
);
REVOKE ALL ON public.recurring_card_installments FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.recurring_card_installments TO authenticated;
GRANT ALL ON public.recurring_card_installments TO service_role;
ALTER TABLE public.recurring_card_installments ENABLE ROW LEVEL SECURITY;
CREATE POLICY recurring_card_installments_finance_read ON public.recurring_card_installments
FOR SELECT TO authenticated USING (public.finance_has_role(ARRAY['admin','finance','reception']));
CREATE INDEX recurring_card_installments_due_idx ON public.recurring_card_installments(state,due_date);
CREATE INDEX recurring_card_contracts_client_idx ON public.recurring_card_contracts(client_id);
CREATE INDEX recurring_card_contracts_professional_idx ON public.recurring_card_contracts(professional_id);
CREATE INDEX recurring_card_contracts_service_idx ON public.recurring_card_contracts(service_id);

ALTER TABLE public.accounts_receivable ADD COLUMN recurring_card_installment_id uuid UNIQUE REFERENCES public.recurring_card_installments(id);
ALTER TABLE public.financial_entries ADD COLUMN recurring_card_installment_id uuid REFERENCES public.recurring_card_installments(id);
ALTER TABLE public.financial_entries ADD COLUMN payment_fee_snapshot jsonb;
ALTER TABLE public.financial_entry_payments ADD COLUMN payment_fee_snapshot jsonb;
CREATE UNIQUE INDEX recurring_card_one_realized_entry ON public.financial_entries(recurring_card_installment_id)
WHERE recurring_card_installment_id IS NOT NULL AND status = 'received';

-- Keep the legacy precedence and make exact ties deterministic in both the calculator and snapshots.
CREATE OR REPLACE FUNCTION public.calculate_payment_fee(
  _payment_method_id uuid, _amount numeric, _installments integer DEFAULT 1, _on_date date DEFAULT CURRENT_DATE
) RETURNS numeric LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT coalesce(round(_amount*f.fee_percent/100.0 + f.fixed_fee,2),0)
  FROM public.payment_method_fees f
  WHERE f.payment_method_id = _payment_method_id AND f.is_active
    AND _installments BETWEEN f.installments_min AND f.installments_max
    AND f.effective_from <= _on_date AND (f.effective_to IS NULL OR f.effective_to >= _on_date)
  ORDER BY f.effective_from DESC,f.created_at DESC,f.id DESC LIMIT 1;
$$;

-- Financial entries and payment details have distinct row types.
CREATE FUNCTION public.finance_capture_entry_fee_snapshot()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE rule jsonb; business_date date;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF old.status = 'received' OR (new.status <> 'received' AND old.payment_fee_snapshot IS NOT NULL) THEN
      new.payment_fee_snapshot := old.payment_fee_snapshot;
      RETURN new;
    END IF;
  END IF;
  new.payment_fee_snapshot := NULL;
  IF new.status <> 'received' THEN RETURN new; END IF;
  business_date := (coalesce(new.received_at,new.occurred_at) AT TIME ZONE 'America/Fortaleza')::date;
  IF new.recurring_card_installment_id IS NOT NULL THEN
    SELECT i.fee_snapshot->'configuration' INTO rule
    FROM public.recurring_card_installments i WHERE i.id = new.recurring_card_installment_id;
  ELSE
    SELECT to_jsonb(f) INTO rule FROM public.payment_method_fees f
    WHERE f.payment_method_id = new.payment_method_id AND f.is_active
      AND new.installments BETWEEN f.installments_min AND f.installments_max
      AND f.effective_from <= business_date AND (f.effective_to IS NULL OR f.effective_to >= business_date)
    ORDER BY f.effective_from DESC,f.created_at DESC,f.id DESC LIMIT 1;
    IF round(new.charged_amount*(rule->>'fee_percent')::numeric/100.0 + (rule->>'fixed_fee')::numeric,2)
       IS DISTINCT FROM new.card_fee_amount THEN rule := NULL; END IF;
  END IF;
  new.payment_fee_snapshot := jsonb_build_object('configuration',rule,'gross',new.charged_amount,
    'fee',new.card_fee_amount,'net',new.net_amount,'date',business_date);
  RETURN new;
END $$;

CREATE FUNCTION public.finance_capture_part_fee_snapshot()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE parent public.financial_entries%rowtype; rule jsonb; business_date date;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    new.payment_fee_snapshot := old.payment_fee_snapshot;
    RETURN new;
  END IF;
  SELECT * INTO STRICT parent FROM public.financial_entries fe WHERE fe.id = new.financial_entry_id;
  IF parent.recurring_card_installment_id IS NOT NULL THEN
    IF new.payment_method_id IS DISTINCT FROM parent.payment_method_id
       OR new.amount <> parent.charged_amount OR new.fee_amount <> parent.card_fee_amount
       OR new.net_amount <> parent.net_amount OR new.installments <> 1 THEN
      RAISE EXCEPTION 'Detalhe de pagamento incompatível com o recebimento da parcela.';
    END IF;
    new.payment_fee_snapshot := parent.payment_fee_snapshot;
    RETURN new;
  END IF;
  business_date := (coalesce(parent.received_at,parent.occurred_at) AT TIME ZONE 'America/Fortaleza')::date;
  SELECT to_jsonb(f) INTO rule FROM public.payment_method_fees f
  WHERE f.payment_method_id = new.payment_method_id AND f.is_active
    AND new.installments BETWEEN f.installments_min AND f.installments_max
    AND f.effective_from <= business_date AND (f.effective_to IS NULL OR f.effective_to >= business_date)
  ORDER BY f.effective_from DESC,f.created_at DESC,f.id DESC LIMIT 1;
  IF round(new.amount*(rule->>'fee_percent')::numeric/100.0 + (rule->>'fixed_fee')::numeric,2)
     IS DISTINCT FROM new.fee_amount THEN rule := NULL; END IF;
  new.payment_fee_snapshot := jsonb_build_object('configuration',rule,'gross',new.amount,
    'fee',new.fee_amount,'net',new.net_amount,'date',business_date);
  RETURN new;
END $$;
CREATE TRIGGER finance_capture_entry_fee_snapshot BEFORE INSERT OR UPDATE ON public.financial_entries
FOR EACH ROW EXECUTE FUNCTION public.finance_capture_entry_fee_snapshot();
CREATE TRIGGER finance_capture_part_fee_snapshot BEFORE INSERT OR UPDATE ON public.financial_entry_payments
FOR EACH ROW EXECUTE FUNCTION public.finance_capture_part_fee_snapshot();

-- Staff keep their finance access. Professionals may read details only for their assigned entries.
DROP POLICY IF EXISTS financial_entry_payments_read ON public.financial_entry_payments;
CREATE POLICY financial_entry_payments_read ON public.financial_entry_payments FOR SELECT TO authenticated
USING (
  public.finance_has_role(ARRAY['admin','finance','reception'])
  OR (public.finance_has_role(ARRAY['professional'])
    AND EXISTS (
      SELECT 1 FROM public.financial_entries fe
      JOIN public.financial_access fa ON fa.professional_id = fe.professional_id
      WHERE fe.id = financial_entry_id AND fa.user_id = auth.uid()
        AND fa.is_active AND fa.role = 'professional'
    ))
);

CREATE OR REPLACE FUNCTION public.recurring_card_due_date(_first date,_offset integer)
RETURNS date LANGUAGE sql IMMUTABLE SET search_path = '' AS $$
  SELECT (date_trunc('month',_first::timestamp) + make_interval(months => _offset))::date
    + (least(extract(day FROM _first)::integer,
        extract(day FROM date_trunc('month',_first::timestamp) + make_interval(months => _offset + 1) - interval '1 day')::integer) - 1);
$$;

-- Use the current production calculator, not a replacement of its fee precedence.
-- Validate the selected rate against its actual monetary result before saving.
CREATE OR REPLACE FUNCTION public.recurring_card_fee_quote(_amount numeric,_on_date date)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE method_id uuid; fee numeric; config public.payment_method_fees%rowtype;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN RAISE EXCEPTION 'Acesso financeiro insuficiente.'; END IF;
  IF _amount IS NULL OR _amount <= 0 OR _amount::text IN ('NaN','Infinity','-Infinity') OR _on_date IS NULL THEN RAISE EXCEPTION 'Valor ou data inválidos.'; END IF;
  SELECT id INTO method_id FROM public.payment_methods WHERE code = 'card_recurring' AND is_active;
  IF method_id IS NULL THEN RAISE EXCEPTION 'Cartão recorrente não configurado.'; END IF;
  fee := public.calculate_payment_fee(method_id,round(_amount,2),1,_on_date);
  SELECT * INTO config FROM public.payment_method_fees f
  WHERE f.payment_method_id = method_id AND f.is_active AND _on_date >= f.effective_from
    AND (f.effective_to IS NULL OR _on_date <= f.effective_to)
    AND f.installments_min = 1 AND f.installments_max = 1
  ORDER BY f.effective_from DESC,f.created_at DESC,f.id DESC LIMIT 1;
  IF NOT FOUND OR fee IS NULL OR fee IS DISTINCT FROM round(round(_amount,2)*config.fee_percent/100.0 + config.fixed_fee,2) THEN RAISE EXCEPTION 'Configure a taxa do cartão recorrente para 1x; o cálculo deve corresponder à regra financeira vigente.'; END IF;
  IF fee > round(_amount,2) THEN RAISE EXCEPTION 'Taxa maior que o valor da parcela.'; END IF;
  RETURN jsonb_build_object('payment_method_id',method_id,'fee_id',config.id,'fee_version',md5(to_jsonb(config)::text),'percent',config.fee_percent,
    'fixed',config.fixed_fee,'gross',round(_amount,2),'fee',fee,'net',round(_amount,2)-fee,'configuration',to_jsonb(config));
END $$;

CREATE OR REPLACE FUNCTION public.create_recurring_card_contract(
  _client_id uuid,_description text,_amount numeric,_count integer,_first_due date,
  _mode text,_starting_installment integer,_notes text,_professional_id uuid,_service_id uuid,_creation_key uuid,
  _expected_fee_version text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE contract_id uuid; client_name text; cents bigint; base bigint; remainder bigint;
  n integer; gross numeric; quote jsonb; installment_id uuid; linked_receivable_id uuid;
  request jsonb;
  existing public.recurring_card_contracts%rowtype;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN RAISE EXCEPTION 'Acesso financeiro insuficiente.'; END IF;
  -- Serializes retries, including concurrent creation requests.
  IF _creation_key IS NULL THEN RAISE EXCEPTION 'Chave de criação obrigatória.'; END IF;
  request := jsonb_build_array(_client_id,trim(_description),_amount,_count,_first_due,_mode,_starting_installment,
    coalesce(_notes,''),_professional_id,_service_id,_expected_fee_version);
  PERFORM pg_advisory_xact_lock(hashtextextended(_creation_key::text,0));
  SELECT * INTO existing FROM public.recurring_card_contracts WHERE creation_key = _creation_key;
  IF FOUND THEN
    IF existing.created_by <> auth.uid() THEN RAISE EXCEPTION 'Chave de criação já utilizada.'; END IF;
    IF existing.creation_request IS DISTINCT FROM request THEN RAISE EXCEPTION 'Já existe um contrato com esta chave e outros dados.'; END IF;
    RETURN existing.id;
  END IF;
  IF nullif(trim(_description),'') IS NULL OR char_length(trim(_description)) > 150 OR char_length(_notes) > 500 OR _first_due IS NULL OR _amount IS NULL OR _amount <= 0
     OR _amount::text IN ('NaN','Infinity','-Infinity') OR _amount > 5999999999994 OR NOT isfinite(_first_due) OR _count IS NULL OR _count NOT BETWEEN 1 AND 600
     OR _starting_installment IS NULL OR _starting_installment NOT BETWEEN 1 AND _count OR _mode NOT IN ('total','each') OR _mode IS NULL THEN
    RAISE EXCEPTION 'Preencha paciente, descrição, valor, parcelas e vencimento válidos.';
  END IF;
  SELECT name INTO client_name FROM public.clients WHERE id = _client_id AND is_active AND deleted_at IS NULL;
  IF client_name IS NULL THEN RAISE EXCEPTION 'Paciente ativo não encontrado.'; END IF;
  IF _professional_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.professionals WHERE id = _professional_id AND is_active AND deleted_at IS NULL) THEN RAISE EXCEPTION 'Profissional não encontrada.'; END IF;
  IF _service_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.services WHERE id = _service_id AND is_active) THEN RAISE EXCEPTION 'Serviço não encontrado.'; END IF;
  cents := round(_amount*100)::bigint;
  base := CASE WHEN _mode = 'total' THEN cents / _count ELSE cents END;
  remainder := CASE WHEN _mode = 'total' THEN cents % _count ELSE 0 END;
  IF base < 1 THEN RAISE EXCEPTION 'Cada parcela deve ter pelo menos um centavo.'; END IF;
  IF base + (CASE WHEN remainder > 0 THEN 1 ELSE 0 END) > 999999999999 THEN RAISE EXCEPTION 'Valor da parcela acima do limite.'; END IF;
  quote := public.recurring_card_fee_quote((base + CASE WHEN _starting_installment <= remainder THEN 1 ELSE 0 END)::numeric/100,
    (now() AT TIME ZONE 'America/Fortaleza')::date);
  IF _expected_fee_version IS NULL OR quote->>'fee_version' <> _expected_fee_version THEN RAISE EXCEPTION 'A taxa mudou. Confira a prévia atualizada antes de salvar.'; END IF;
  INSERT INTO public.recurring_card_contracts(client_id,professional_id,service_id,description,notes,installment_count,starting_installment,first_due_date,anchor_day,fee_snapshot,creation_key,creation_request,created_by)
  VALUES(_client_id,_professional_id,_service_id,trim(_description),coalesce(_notes,''),_count,_starting_installment,_first_due,extract(day FROM _first_due),quote,_creation_key,request,auth.uid()) RETURNING id INTO contract_id;
  FOR n IN _starting_installment.._count LOOP
    gross := (base + CASE WHEN n <= remainder THEN 1 ELSE 0 END)::numeric / 100;
    quote := public.recurring_card_fee_quote(gross,(now() AT TIME ZONE 'America/Fortaleza')::date);
    IF quote->>'fee_version' <> _expected_fee_version THEN RAISE EXCEPTION 'Regras de taxa incompatíveis com a divisão das parcelas.'; END IF;
    INSERT INTO public.recurring_card_installments(contract_id,installment_number,due_date,original_due_date,gross_amount,fee_amount,net_amount,fee_snapshot)
    VALUES(contract_id,n,public.recurring_card_due_date(_first_due,n-_starting_installment),public.recurring_card_due_date(_first_due,n-_starting_installment),gross,(quote->>'fee')::numeric,(quote->>'net')::numeric,quote)
    RETURNING id INTO installment_id;
    PERFORM set_config('jrclinic.recurring_installment',installment_id::text,true);
    INSERT INTO public.accounts_receivable(client_id,service_id,client_name_snapshot,service_name_snapshot,original_amount,due_date,installments,created_by,notes,recurring_card_installment_id)
    VALUES(_client_id,_service_id,client_name,trim(_description),gross,public.recurring_card_due_date(_first_due,n-_starting_installment),1,auth.uid(),coalesce(_notes,''),installment_id) RETURNING id INTO linked_receivable_id;
    UPDATE public.recurring_card_installments SET receivable_id = linked_receivable_id WHERE id = installment_id;
  END LOOP;
  PERFORM set_config('jrclinic.recurring_installment','',true);
  INSERT INTO public.financial_audit_log(entity_type,entity_id,action,actor_id,new_data,metadata)
  VALUES('recurring_card_contract',contract_id,'insert',auth.uid(),jsonb_build_object('count',_count,'starting_installment',_starting_installment),jsonb_build_object('prior_installments_not_imported',_starting_installment-1));
  RETURN contract_id;
END $$;

-- Block legacy generic edit/receive/reversal/delete paths for recurring rows.
-- Only the authorized, serialized RPC below may mutate them.
CREATE OR REPLACE FUNCTION public.finance_guard_recurring_row()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE installment_id uuid;
BEGIN
  IF TG_OP = 'DELETE' THEN installment_id := old.recurring_card_installment_id;
  ELSE installment_id := new.recurring_card_installment_id;
    IF TG_OP = 'UPDATE' AND old.recurring_card_installment_id IS DISTINCT FROM new.recurring_card_installment_id
       AND old.recurring_card_installment_id IS NOT NULL THEN RAISE EXCEPTION 'Vínculo da recorrência é imutável.'; END IF;
  END IF;
  IF TG_OP <> 'DELETE' AND installment_id IS NULL AND EXISTS (
    SELECT 1 FROM public.payment_methods pm WHERE pm.id = new.payment_method_id AND pm.code = 'card_recurring'
  ) THEN
    RAISE EXCEPTION 'Cartão recorrente exige uma parcela vinculada.';
  END IF;
  IF installment_id IS NOT NULL AND (current_user IN ('authenticated','anon')
    OR coalesce(current_setting('jrclinic.recurring_installment',true),'') <> installment_id::text) THEN
    RAISE EXCEPTION 'Utilize as ações de Cartão recorrente para esta parcela.';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN old; END IF;
  RETURN new;
END $$;
CREATE TRIGGER finance_guard_recurring_receivable BEFORE INSERT OR UPDATE OR DELETE ON public.accounts_receivable
FOR EACH ROW EXECUTE FUNCTION public.finance_guard_recurring_row();
CREATE TRIGGER finance_guard_recurring_entry BEFORE INSERT OR UPDATE OR DELETE ON public.financial_entries
FOR EACH ROW EXECUTE FUNCTION public.finance_guard_recurring_row();

-- Guard dependent payment and cash rows as well as their parent entry. Mixed legacy rows
-- may omit financial_entry_id on later parts, so also validate the reserved method.
CREATE FUNCTION public.finance_guard_recurring_payment()
RETURNS trigger LANGUAGE plpgsql SET search_path = '' AS $$
DECLARE entry_id uuid; installment_id uuid; method_id uuid; previous_installment_id uuid;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    SELECT recurring_card_installment_id INTO previous_installment_id
    FROM public.financial_entries WHERE id = old.financial_entry_id;
  END IF;
  IF TG_OP = 'DELETE' THEN
    entry_id := old.financial_entry_id;
    method_id := old.payment_method_id;
  ELSE
    entry_id := new.financial_entry_id;
    method_id := new.payment_method_id;
  END IF;
  SELECT recurring_card_installment_id INTO installment_id FROM public.financial_entries WHERE id = entry_id;
  IF installment_id IS NULL AND EXISTS (
    SELECT 1 FROM public.payment_methods pm WHERE pm.id = method_id AND pm.code = 'card_recurring'
  ) THEN RAISE EXCEPTION 'Cartão recorrente exige uma parcela vinculada.'; END IF;
  IF previous_installment_id IS NOT NULL AND previous_installment_id IS DISTINCT FROM installment_id THEN
    RAISE EXCEPTION 'Vínculo da recorrência é imutável.';
  END IF;
  IF installment_id IS NOT NULL AND (current_user IN ('authenticated','anon')
    OR coalesce(current_setting('jrclinic.recurring_installment',true),'') <> installment_id::text) THEN
    RAISE EXCEPTION 'Utilize as ações de Cartão recorrente para esta parcela.';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN old; END IF;
  RETURN new;
END $$;
CREATE TRIGGER finance_guard_recurring_payment BEFORE INSERT OR UPDATE OR DELETE ON public.financial_entry_payments
FOR EACH ROW EXECUTE FUNCTION public.finance_guard_recurring_payment();
CREATE TRIGGER finance_guard_recurring_movement BEFORE INSERT OR UPDATE OR DELETE ON public.cash_movements
FOR EACH ROW EXECUTE FUNCTION public.finance_guard_recurring_payment();

CREATE OR REPLACE FUNCTION public.act_recurring_card_installment(
  _id uuid,_action text,_revision integer,_effective_at timestamptz DEFAULT NULL,
  _due_date date DEFAULT NULL,_amount numeric DEFAULT NULL,_reason text DEFAULT NULL,_description text DEFAULT NULL,
  _confirmed boolean DEFAULT false
) RETURNS public.recurring_card_installments LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE i public.recurring_card_installments%rowtype; old_i public.recurring_card_installments%rowtype;
  c public.recurring_card_contracts%rowtype; entry_id uuid; session_id uuid; calc record;
  commission numeric := 0; fee numeric; net numeric; effective_date date; client_name text; professional_name text;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN RAISE EXCEPTION 'Acesso financeiro insuficiente.'; END IF;
  SELECT * INTO i FROM public.recurring_card_installments WHERE id = _id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Parcela não encontrada.'; END IF;
  SELECT * INTO c FROM public.recurring_card_contracts WHERE id = i.contract_id;
  old_i := i;
  -- Receipt/reversal retries do not mutate money twice.
  IF char_length(_reason) > 500 OR char_length(trim(_description)) > 150 THEN
    RAISE EXCEPTION 'A descrição ou observação excede o limite.';
  END IF;
  IF _action = 'receive' AND _confirmed IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Confirme que a cobrança foi recebida antes de registrar a parcela.';
  END IF;
  IF _action = 'receive' AND i.state = 'received'
      AND _revision = i.revision - 1 AND _effective_at = i.received_at THEN RETURN i; END IF;
  IF _revision IS NULL OR _revision <> i.revision THEN RAISE EXCEPTION 'Esta parcela foi alterada. Atualize a lista.'; END IF;
  PERFORM set_config('jrclinic.recurring_installment',i.id::text,true);
  IF _action = 'receive' THEN
    IF i.state NOT IN ('pending','refused') OR _effective_at IS NULL OR NOT isfinite(_effective_at) OR _effective_at > now() THEN RAISE EXCEPTION 'Recebimento ou data efetiva inválidos.'; END IF;
    effective_date := (_effective_at AT TIME ZONE 'America/Fortaleza')::date;
    SELECT id INTO session_id FROM public.cash_sessions WHERE business_date = effective_date AND status = 'open' ORDER BY opened_at DESC LIMIT 1 FOR SHARE;
    IF session_id IS NULL THEN RAISE EXCEPTION 'Abra o caixa da data efetiva antes de registrar o recebimento.'; END IF;
    SELECT name INTO client_name FROM public.clients WHERE id = c.client_id;
    SELECT name INTO professional_name FROM public.professionals WHERE id = c.professional_id;
    -- Immutable installment snapshot, never current fee settings at receipt time.
    INSERT INTO public.financial_entries(client_id,professional_id,service_id,patient_name_snapshot,professional_name_snapshot,service_name_snapshot,
      occurred_at,received_at,original_amount,discount_amount,charged_amount,card_fee_amount,net_amount,payment_method_id,installments,status,source,created_by,notes,recurring_card_installment_id)
    VALUES(c.client_id,c.professional_id,c.service_id,client_name,professional_name,c.description,_effective_at,_effective_at,i.gross_amount,0,i.gross_amount,i.fee_amount,i.net_amount,
      (i.fee_snapshot->>'payment_method_id')::uuid,1,'received','accounts_receivable',auth.uid(),'Cartão recorrente · parcela '||i.installment_number||'/'||c.installment_count||'. '||c.notes,i.id)
    RETURNING id INTO entry_id;
    IF c.professional_id IS NOT NULL THEN
      SELECT * INTO calc FROM public.calculate_professional_commission(c.professional_id,i.gross_amount,i.gross_amount,i.net_amount,effective_date) LIMIT 1;
      IF FOUND THEN
        commission := round(coalesce(calc.commission_amount,0),2);
        IF commission > i.net_amount THEN RAISE EXCEPTION 'Comissão calculada maior que o líquido.'; END IF;
        INSERT INTO public.professional_commissions(financial_entry_id,professional_id,commission_type,calculation_base,base_amount,percentage,fixed_amount,commission_amount,clinic_amount,created_by)
        VALUES(entry_id,c.professional_id,calc.commission_type,calc.calculation_base,calc.base_amount,calc.percentage,calc.fixed_amount,commission,round(i.net_amount-commission,2),auth.uid());
      END IF;
    END IF;
    INSERT INTO public.cash_movements(cash_session_id,movement_type,payment_method_id,financial_entry_id,amount,description,occurred_at,created_by)
    VALUES(session_id,'income',(i.fee_snapshot->>'payment_method_id')::uuid,entry_id,i.gross_amount,'Cartão recorrente — parcela '||i.installment_number,_effective_at,auth.uid());
    -- Existing reconciliation uses gross movements; reporting uses entry net.
    -- There is deliberately no second expense/deduction for the fee.
    INSERT INTO public.financial_entry_payments(financial_entry_id,payment_method_id,amount,fee_amount,net_amount,installments,created_by)
    VALUES(entry_id,(i.fee_snapshot->>'payment_method_id')::uuid,i.gross_amount,i.fee_amount,i.net_amount,1,auth.uid());
    UPDATE public.accounts_receivable SET status='paid',amount_received=original_amount,paid_at=_effective_at,payment_method_id=(i.fee_snapshot->>'payment_method_id')::uuid,updated_at=now() WHERE id=i.receivable_id;
    UPDATE public.recurring_card_installments SET state='received',received_at=_effective_at,financial_entry_id=entry_id,revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
  ELSIF _action = 'reverse' THEN
    IF i.state <> 'received' OR i.financial_entry_id IS NULL THEN RAISE EXCEPTION 'Somente recebimentos podem ser estornados.'; END IF;
    -- Same restrictions as the existing receivable reversal, with explicit linkage.
    PERFORM 1 FROM public.professional_commissions WHERE financial_entry_id=i.financial_entry_id FOR UPDATE;
    IF EXISTS(SELECT 1 FROM public.professional_commissions pc WHERE pc.financial_entry_id=i.financial_entry_id
      AND (pc.paid_amount > 0 OR EXISTS(SELECT 1 FROM public.professional_commission_payments p WHERE p.commission_id=pc.id)
        OR EXISTS(SELECT 1 FROM public.professional_settlement_items si WHERE si.commission_id=pc.id))) THEN
      RAISE EXCEPTION 'Reverta pagamentos de comissão e remova o fechamento antes de estornar.';
    END IF;
    -- Coordinate with cash closing using the same cash session row as receipt.
    PERFORM 1 FROM public.cash_sessions cs
    WHERE cs.id IN (SELECT cm.cash_session_id FROM public.cash_movements cm WHERE cm.financial_entry_id=i.financial_entry_id)
    ORDER BY cs.id FOR UPDATE;
    DELETE FROM public.cash_movements WHERE financial_entry_id=i.financial_entry_id; -- closed-cash trigger remains authoritative
    UPDATE public.professional_commissions SET status='cancelled',updated_at=now() WHERE financial_entry_id=i.financial_entry_id;
    UPDATE public.financial_entries SET status='refunded',updated_at=now() WHERE id=i.financial_entry_id;
    UPDATE public.accounts_receivable SET status='pending',amount_received=0,paid_at=NULL,payment_method_id=NULL,updated_at=now() WHERE id=i.receivable_id;
    UPDATE public.recurring_card_installments SET state='pending',received_at=NULL,financial_entry_id=NULL,revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
  ELSIF _action IN ('refuse','retry','edit','cancel') THEN
    IF i.state NOT IN ('pending','refused') THEN RAISE EXCEPTION 'Parcela recebida ou cancelada não pode ser alterada.'; END IF;
    IF _action = 'refuse' THEN
      IF nullif(trim(_reason),'') IS NULL THEN RAISE EXCEPTION 'Informe o motivo da recusa.'; END IF;
      UPDATE public.recurring_card_installments SET state='refused',refusal_reason=nullif(trim(_reason),''),revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
    ELSIF _action IN ('retry','edit') THEN
      IF _due_date IS NULL OR NOT isfinite(_due_date) THEN RAISE EXCEPTION 'Informe a nova data.'; END IF;
      IF _action = 'edit' AND i.due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN RAISE EXCEPTION 'Edite somente parcelas futuras; use tentar novamente para vencidas.'; END IF;
      IF _due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN RAISE EXCEPTION 'Nova tentativa deve ser hoje ou futura.'; END IF;
      IF _action = 'edit' AND (_amount IS NULL OR _amount <= 0 OR _amount::text IN ('NaN','Infinity','-Infinity') OR round(_amount,2) <= 0 OR round(_amount,2) > 9999999999.99) THEN RAISE EXCEPTION 'Valor inválido.'; END IF;
      IF _action = 'edit' THEN
        fee := round(round(_amount,2)*(i.fee_snapshot->>'percent')::numeric/100+(i.fee_snapshot->>'fixed')::numeric,2);
        net := round(_amount,2)-fee;
        IF net < 0 THEN RAISE EXCEPTION 'Taxa maior que o valor da parcela.'; END IF;
        UPDATE public.recurring_card_installments SET gross_amount=round(_amount,2),fee_amount=fee,net_amount=net,
          fee_snapshot=fee_snapshot||jsonb_build_object('gross',round(_amount,2),'fee',fee,'net',net),notes=coalesce(_reason,notes) WHERE id=i.id;
      END IF;
      UPDATE public.recurring_card_installments SET state='pending',due_date=_due_date,refusal_reason=NULL,revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
      UPDATE public.accounts_receivable SET original_amount=i.gross_amount,due_date=i.due_date,notes=i.notes,
        service_name_snapshot=coalesce(nullif(trim(_description),''),service_name_snapshot),updated_at=now() WHERE id=i.receivable_id;
    ELSE
      UPDATE public.recurring_card_installments SET state='cancelled',notes=coalesce(_reason,notes),revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
      UPDATE public.accounts_receivable SET status='cancelled',updated_at=now() WHERE id=i.receivable_id;
    END IF;
  ELSE RAISE EXCEPTION 'Ação inválida.';
  END IF;
  INSERT INTO public.financial_audit_log(entity_type,entity_id,action,actor_id,old_data,new_data,metadata)
  VALUES('recurring_card_installment',i.id,'update',auth.uid(),to_jsonb(old_i),to_jsonb(i),jsonb_build_object('operation',_action,'reason',_reason));
  RETURN i;
END $$;

CREATE OR REPLACE FUNCTION public.cancel_recurring_card_future(_contract_id uuid,_reason text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE row public.recurring_card_installments%rowtype; changed integer := 0;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN RAISE EXCEPTION 'Acesso financeiro insuficiente.'; END IF;
  FOR row IN SELECT * FROM public.recurring_card_installments WHERE contract_id=_contract_id AND state IN ('pending','refused')
    AND due_date >= (now() AT TIME ZONE 'America/Fortaleza')::date ORDER BY id FOR UPDATE LOOP
    PERFORM public.act_recurring_card_installment(row.id,'cancel',row.revision,NULL,NULL,NULL,_reason);
    changed := changed + 1;
  END LOOP;
  RETURN changed;
END $$;

CREATE VIEW public.recurring_card_schedule WITH (security_invoker=true) AS
SELECT i.id,i.contract_id,i.installment_number,i.due_date,i.original_due_date,i.gross_amount,i.fee_amount,i.net_amount,
  i.state,i.refusal_reason,i.notes,i.received_at,i.revision,c.client_id,c.professional_id,c.service_id,
  ar.service_name_snapshot AS description,c.installment_count,
  ar.client_name_snapshot AS patient_name,
  CASE WHEN i.state <> 'pending' THEN i.state WHEN i.due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN 'overdue'
    WHEN i.due_date = (now() AT TIME ZONE 'America/Fortaleza')::date THEN 'today' ELSE 'upcoming' END AS display_status
FROM public.recurring_card_installments i JOIN public.recurring_card_contracts c ON c.id=i.contract_id
JOIN public.accounts_receivable ar ON ar.id=i.receivable_id;
REVOKE ALL ON public.recurring_card_schedule FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.recurring_card_schedule TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.recurring_card_fee_quote(numeric,date),public.create_recurring_card_contract(uuid,text,numeric,integer,date,text,integer,text,uuid,uuid,uuid,text),
  public.act_recurring_card_installment(uuid,text,integer,timestamptz,date,numeric,text,text,boolean),public.cancel_recurring_card_future(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.recurring_card_fee_quote(numeric,date),public.create_recurring_card_contract(uuid,text,numeric,integer,date,text,integer,text,uuid,uuid,uuid,text),
  public.act_recurring_card_installment(uuid,text,integer,timestamptz,date,numeric,text,text,boolean),public.cancel_recurring_card_future(uuid,text) TO authenticated;

-- Keep ordinary credit totals separate from recurring card in both open and closed cash.
ALTER TABLE public.cash_sessions ADD COLUMN total_recurring_card numeric(12,2) NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.close_cash_session(_session_id uuid, _counted_cash numeric, _note text DEFAULT NULL)
RETURNS public.cash_sessions LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  s public.cash_sessions%rowtype;
  totals record;
  actor_label text;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN
    RAISE EXCEPTION 'Acesso financeiro insuficiente';
  END IF;
  SELECT * INTO s FROM public.cash_sessions WHERE id=_session_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Caixa não encontrado'; END IF;
  IF s.status <> 'open' THEN RAISE EXCEPTION 'Este caixa já está fechado'; END IF;
  IF _counted_cash < 0 THEN RAISE EXCEPTION 'Valor contado inválido'; END IF;

  SELECT au.email INTO actor_label FROM auth.users au WHERE au.id=auth.uid();
  SELECT
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='cash'),0) AS cash,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='pix'),0) AS pix,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='debit'),0) AS debit,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='credit'),0) AS credit,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='card_recurring'),0) AS recurring_card,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='payment_link'),0) AS link,
    coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='expense' AND pm.code='cash'),0) AS cash_out
  INTO totals FROM public.cash_movements cm LEFT JOIN public.payment_methods pm ON pm.id=cm.payment_method_id
  WHERE cm.cash_session_id=_session_id;

  UPDATE public.cash_sessions
  SET total_cash=totals.cash,total_pix=totals.pix,total_debit=totals.debit,total_credit=totals.credit,
      total_recurring_card=totals.recurring_card,total_link=totals.link,total_cash_expenses=totals.cash_out,
      expected_cash=round(opening_cash+totals.cash-totals.cash_out,2),counted_cash=round(_counted_cash,2),
      difference_amount=round(_counted_cash-(opening_cash+totals.cash-totals.cash_out),2),
      closed_by=auth.uid(),closed_by_label=coalesce(actor_label,'Usuário'),closed_at=now(),
      closing_note=nullif(trim(_note),''),status='closed',locked_at=now(),updated_at=now()
  WHERE id=_session_id RETURNING * INTO s;
  INSERT INTO public.financial_audit_log(entity_type,entity_id,action,actor_id,new_data)
  VALUES('cash_sessions',s.id,'close',auth.uid(),to_jsonb(s));
  RETURN s;
END $$;
REVOKE ALL ON FUNCTION public.close_cash_session(uuid,numeric,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.close_cash_session(uuid,numeric,text) TO authenticated;

CREATE OR REPLACE VIEW public.financial_cash_report WITH (security_invoker=true) AS
 WITH movement_totals AS (
         SELECT cm.cash_session_id,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'cash'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_cash,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'pix'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_pix,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'pix_machine'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_pix_machine,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'debit'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_debit,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'credit'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_credit,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'income'::text) AND (pm.code = 'payment_link'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_link,
            round(COALESCE(sum(
                CASE
                    WHEN (cm.movement_type = 'income'::text) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2) AS total_received,
            (round(COALESCE(sum(
                CASE
                    WHEN ((cm.movement_type = 'expense'::text) AND (pm.code = 'cash'::text)) THEN cm.amount
                    ELSE (0)::numeric
                END), (0)::numeric), 2))::numeric(12,2) AS total_cash_expenses,
            coalesce(sum(cm.amount) FILTER (WHERE cm.movement_type='income' AND pm.code='card_recurring'),0)::numeric(12,2) AS total_recurring_card
           FROM (cash_movements cm
             LEFT JOIN payment_methods pm ON ((pm.id = cm.payment_method_id)))
          GROUP BY cm.cash_session_id
        ), latest_correction AS (
         SELECT DISTINCT ON (x.cash_session_id) x.id,
            x.cash_session_id,
            x.corrected_counted_cash,
            x.corrected_note,
            x.corrected_opening_cash,
            x.reason,
            x.created_by,
            x.created_at,
            x.actor_label
           FROM cash_session_corrections x
          ORDER BY x.cash_session_id, x.created_at DESC, x.id DESC
        )
 SELECT cs.id AS cash_session_id,
    cs.business_date,
    cs.status,
    cs.opened_by,
    cs.opened_by_label,
    cs.opened_at,
    cs.closed_by,
    cs.closed_by_label,
    cs.closed_at,
    COALESCE(c.corrected_opening_cash, cs.opening_cash) AS opening_cash,
    (COALESCE(mt.total_cash, cs.total_cash, (0)::numeric))::numeric(12,2) AS total_cash,
    (COALESCE(mt.total_pix, cs.total_pix, (0)::numeric))::numeric(12,2) AS total_pix,
    (COALESCE(mt.total_debit, cs.total_debit, (0)::numeric))::numeric(12,2) AS total_debit,
    (COALESCE(mt.total_credit, cs.total_credit, (0)::numeric))::numeric(12,2) AS total_credit,
    (COALESCE(mt.total_link, cs.total_link, (0)::numeric))::numeric(12,2) AS total_link,
    (COALESCE(mt.total_debit, cs.total_debit, (0)::numeric) + COALESCE(mt.total_credit, cs.total_credit, (0)::numeric) + COALESCE(mt.total_recurring_card,cs.total_recurring_card,0)) AS total_card,
    COALESCE(mt.total_received, ((((COALESCE(cs.total_cash, (0)::numeric) + COALESCE(cs.total_pix, (0)::numeric)) + COALESCE(cs.total_debit, (0)::numeric)) + COALESCE(cs.total_credit, (0)::numeric)) + COALESCE(cs.total_link, (0)::numeric) + cs.total_recurring_card), (0)::numeric) AS total_received,
    (COALESCE(mt.total_cash_expenses, cs.total_cash_expenses, (0)::numeric))::numeric(12,2) AS total_cash_expenses,
    (round(((COALESCE(c.corrected_opening_cash, cs.opening_cash, (0)::numeric) + COALESCE(mt.total_cash, cs.total_cash, (0)::numeric)) - COALESCE(mt.total_cash_expenses, cs.total_cash_expenses, (0)::numeric)), 2))::numeric(12,2) AS expected_cash,
    COALESCE(c.corrected_counted_cash, cs.counted_cash) AS counted_cash,
    (
        CASE
            WHEN (COALESCE(c.corrected_counted_cash, cs.counted_cash) IS NULL) THEN NULL::numeric
            ELSE round((COALESCE(c.corrected_counted_cash, cs.counted_cash) - ((COALESCE(c.corrected_opening_cash, cs.opening_cash, (0)::numeric) + COALESCE(mt.total_cash, cs.total_cash, (0)::numeric)) - COALESCE(mt.total_cash_expenses, cs.total_cash_expenses, (0)::numeric))), 2)
        END)::numeric(12,2) AS difference_amount,
    COALESCE(c.corrected_note, cs.closing_note) AS closing_note,
    cs.locked_at,
    c.id AS correction_id,
    c.reason AS correction_reason,
    c.created_by AS corrected_by,
    c.created_at AS corrected_at,
    cs.id,
    (COALESCE(mt.total_pix_machine, (0)::numeric))::numeric(12,2) AS total_pix_machine,
    ((COALESCE(mt.total_cash, cs.total_cash, (0)::numeric) - COALESCE(mt.total_cash_expenses, cs.total_cash_expenses, (0)::numeric)))::numeric(12,2) AS cash_result,
    c.actor_label AS correction_actor_label,
    coalesce(mt.total_recurring_card,cs.total_recurring_card,0)::numeric(12,2) AS total_recurring_card
   FROM ((cash_sessions cs
     LEFT JOIN movement_totals mt ON ((mt.cash_session_id = cs.id)))
     LEFT JOIN latest_correction c ON ((c.cash_session_id = cs.id)));

CREATE OR REPLACE VIEW public.accounts_receivable_with_status WITH (security_invoker=true) AS
 SELECT id,
    appointment_id,
    client_id,
    service_id,
    client_name_snapshot,
    service_name_snapshot,
    original_amount,
    amount_received,
    due_date,
    status,
    payment_method_id,
    paid_at,
    created_by,
    notes,
    created_at,
    updated_at,
    installments,
        CASE
            WHEN ((status = 'pending'::text) AND (due_date < ((now() AT TIME ZONE 'America/Fortaleza'::text))::date)) THEN 'overdue'::text
            ELSE status
        END AS display_status,
    (due_date - ((now() AT TIME ZONE 'America/Fortaleza'::text))::date) AS days_until_due,
        CASE
            WHEN (status <> 'pending'::text) THEN 'none'::text
            WHEN (due_date < ((now() AT TIME ZONE 'America/Fortaleza'::text))::date) THEN 'overdue'::text
            WHEN (due_date = ((now() AT TIME ZONE 'America/Fortaleza'::text))::date) THEN 'due_today'::text
            WHEN (due_date <= (((now() AT TIME ZONE 'America/Fortaleza'::text))::date + 3)) THEN 'due_soon'::text
            ELSE 'none'::text
        END AS alert_status,
    ar.recurring_card_installment_id
   FROM accounts_receivable ar;

CREATE FUNCTION public.get_recurring_card_overview(
  _query text DEFAULT '', _status text DEFAULT NULL, _from date DEFAULT NULL,
  _to date DEFAULT NULL, _page integer DEFAULT 0
) RETURNS jsonb LANGUAGE sql STABLE SET search_path = '' AS $$
  WITH matching AS MATERIALIZED (
    SELECT * FROM public.recurring_card_schedule s
    WHERE (_from IS NULL OR s.due_date >= _from) AND (_to IS NULL OR s.due_date <= _to)
      AND strpos(lower(concat_ws(' ',s.patient_name,s.description)),lower(left(trim(coalesce(_query,'')),100))) > 0
  ), filtered AS MATERIALIZED (
    SELECT * FROM matching WHERE _status IS NULL OR display_status = _status
  ), page AS (
    SELECT * FROM filtered ORDER BY due_date,id
    LIMIT 25 OFFSET greatest(coalesce(_page,0),0)::bigint * 25
  )
  SELECT jsonb_build_object(
    'rows',coalesce((SELECT jsonb_agg(to_jsonb(p) ORDER BY p.due_date,p.id) FROM page p),'[]'::jsonb),
    'count',(SELECT count(*) FROM filtered),
    'pending',coalesce(sum(gross_amount) FILTER (WHERE state IN ('pending','refused')),0),
    'overdue',coalesce(sum(gross_amount) FILTER (WHERE state IN ('pending','refused')
      AND due_date < (now() AT TIME ZONE 'America/Fortaleza')::date),0),
    'refused',count(*) FILTER (WHERE state = 'refused'),
    'net_received',coalesce(sum(net_amount) FILTER (WHERE state = 'received'),0),
    'next_due',min(due_date) FILTER (WHERE state = 'pending' AND due_date >= (now() AT TIME ZONE 'America/Fortaleza')::date)
  ) FROM matching;
$$;

CREATE FUNCTION public.recurring_card_lookups(_name text DEFAULT '')
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN
    RAISE EXCEPTION 'Acesso financeiro insuficiente.' USING errcode = '42501';
  END IF;
  RETURN jsonb_build_object(
    'clients',coalesce((SELECT jsonb_agg(x ORDER BY x.name,x.id) FROM (
      SELECT c.id,c.name FROM public.clients c
      WHERE c.is_active AND c.deleted_at IS NULL AND char_length(trim(_name)) >= 2
        AND strpos(lower(c.name),lower(left(trim(_name),100))) > 0
      ORDER BY c.name,c.id LIMIT 30
    ) x),'[]'::jsonb),
    'professionals',coalesce((SELECT jsonb_agg(x ORDER BY x.name,x.id) FROM (
      SELECT p.id,p.name FROM public.professionals p WHERE p.is_active AND p.deleted_at IS NULL
    ) x),'[]'::jsonb),
    'services',coalesce((SELECT jsonb_agg(x ORDER BY x.name,x.id) FROM (
      SELECT s.id,s.name FROM public.services s WHERE s.is_active
    ) x),'[]'::jsonb)
  );
END $$;

REVOKE ALL ON FUNCTION public.get_recurring_card_overview(text,text,date,date,integer),
  public.recurring_card_lookups(text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_recurring_card_overview(text,text,date,date,integer),
  public.recurring_card_lookups(text) TO authenticated;
REVOKE ALL ON FUNCTION public.finance_validate_fee_percent(),public.finance_capture_entry_fee_snapshot(),
  public.finance_capture_part_fee_snapshot(),public.finance_guard_recurring_row(),
  public.finance_guard_recurring_payment() FROM PUBLIC,anon,authenticated;


-- Legacy blockers found in isolated homologation.
CREATE OR REPLACE FUNCTION public.link_appointment_client_by_contact()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE v_id uuid; v_count integer; v_phone text;
BEGIN
  IF new.client_id IS NOT NULL THEN RETURN new; END IF;
  v_phone := regexp_replace(coalesce(new.patient_phone,''),'[^0-9]','','g');
  IF v_phone <> '' THEN
    SELECT (array_agg(m.id))[1], count(*) INTO v_id, v_count
      FROM (SELECT c.id FROM public.clients c WHERE c.is_active AND c.deleted_at IS NULL
            AND regexp_replace(coalesce(c.whatsapp,''),'[^0-9]','','g')=v_phone LIMIT 2) m;
    IF v_count=1 THEN new.client_id:=v_id; RETURN new; END IF;
  END IF;
  IF nullif(trim(coalesce(new.patient_name,'')),'') IS NOT NULL THEN
    SELECT (array_agg(m.id))[1], count(*) INTO v_id, v_count
      FROM (SELECT c.id FROM public.clients c WHERE c.is_active AND c.deleted_at IS NULL
            AND lower(trim(c.name))=lower(trim(new.patient_name)) LIMIT 2) m;
    IF v_count=1 THEN new.client_id:=v_id; END IF;
  END IF;
  RETURN new;
END;
$function$;
-- Private, transaction-scoped authorization. No caller-controlled GUC.
CREATE TABLE private.finance_appointment_completion_context (
  transaction_id bigint NOT NULL, appointment_id uuid NOT NULL, actor_id uuid NOT NULL,
  PRIMARY KEY (transaction_id, appointment_id, actor_id)
);
ALTER TABLE private.finance_appointment_completion_context ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON private.finance_appointment_completion_context FROM PUBLIC, anon, authenticated, service_role;
CREATE OR REPLACE FUNCTION public.guard_appointment_user_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  jwt_role text := coalesce((select auth.jwt()) ->> 'role', '');
  is_admin boolean := false;
  is_linked_professional boolean := false;
  response_matches boolean := false;
  failed_unpaid boolean := false;
  local_now timestamp := now() at time zone 'America/Fortaleza';
begin
  if jwt_role = 'service_role' then
    return new;
  end if;

  is_admin := public.is_current_user_admin();
  if is_admin then
    return new;
  end if;

  -- Only the owner executing a scoped completion RPC may enter this branch.
  IF current_user = 'postgres' AND auth.uid() IS NOT NULL
     AND public.finance_has_role(ARRAY['finance','reception'])
     AND old.status IN ('confirmado','atendido') AND new.status IN ('confirmado','atendido')
     AND NOT (old.status='atendido' AND new.status<>'atendido')
     AND (to_jsonb(new) - ARRAY['custom_price','professional_name_snapshot',
       'payment_received','payment_method_code','installments','discount_type',
       'discount_value','receivable_due_date','manual_commission_amount',
       'manual_commission_reason','status','attended_at','status_updated_at','updated_at']::text[])
       IS NOT DISTINCT FROM
       (to_jsonb(old) - ARRAY['custom_price','professional_name_snapshot',
       'payment_received','payment_method_code','installments','discount_type',
       'discount_value','receivable_due_date','manual_commission_amount',
       'manual_commission_reason','status','attended_at','status_updated_at','updated_at']::text[])
  THEN
    IF EXISTS (SELECT 1 FROM private.finance_appointment_completion_context ctx
      WHERE ctx.transaction_id=txid_current() AND ctx.appointment_id=old.id AND ctx.actor_id=auth.uid())
    THEN RETURN new; END IF;
  END IF;

  is_linked_professional := old.professional_id is not null
    and private.staff_can_manage_professional(old.professional_id);

  if is_linked_professional
     and old.status = 'pendente'
     and new.status in ('confirmado', 'cancelado') then
    select exists (
      select 1
      from public.appointment_professional_responses apr
      where apr.appointment_id = old.id
        and apr.professional_id = old.professional_id
        and apr.response = case when new.status = 'confirmado' then 'confirmado' else 'recusado' end
    ) into response_matches;

    if response_matches
       and (to_jsonb(new) - array['status','updated_at','status_updated_at']::text[])
           is not distinct from
           (to_jsonb(old) - array['status','updated_at','status_updated_at']::text[]) then
      return new;
    end if;
  end if;

  if is_linked_professional
     and old.status = 'confirmado'
     and new.status = 'atendido'
     and (old.scheduled_date + old.scheduled_time::time) <= local_now then
    if (to_jsonb(new) - array['status','updated_at','status_updated_at','attended_at']::text[])
       is not distinct from
       (to_jsonb(old) - array['status','updated_at','status_updated_at','attended_at']::text[]) then
      return new;
    end if;
  end if;

  if is_linked_professional
     and old.payment_choice = 'onsite'
     and new.payment_choice = 'onsite'
     and new.service_price_snapshot is not null
     and new.service_price_snapshot >= 0
     and coalesce(new.deposit_percent, 0) = 0
     and coalesce(new.deposit_amount, 0) = 0
     and new.balance_amount is not distinct from new.service_price_snapshot then
    if (to_jsonb(new) - array['service_price_snapshot','balance_amount','deposit_percent','deposit_amount','updated_at']::text[])
       is not distinct from
       (to_jsonb(old) - array['service_price_snapshot','balance_amount','deposit_percent','deposit_amount','updated_at']::text[]) then
      return new;
    end if;
  end if;

  if (select auth.uid()) is null or old.user_id is distinct from (select auth.uid()) then
    raise exception 'Você não pode alterar este agendamento.';
  end if;

  failed_unpaid := old.status = 'aguardando_pagamento'
    and exists (
      select 1 from public.payments p
      where p.appointment_id = old.id and p.status = 'failed'
    )
    and not exists (
      select 1 from public.payments p
      where p.appointment_id = old.id and p.status = 'approved'
    );

  if old.status <> 'cancelado'
     and old.scheduled_date >= current_date
     and not failed_unpaid then
    raise exception 'Somente agendamentos cancelados, não pagos ou já realizados podem ser removidos do histórico.';
  end if;

  if (to_jsonb(new) - 'user_hidden_at') is distinct from (to_jsonb(old) - 'user_hidden_at') then
    raise exception 'Somente a visibilidade do histórico pode ser alterada pelo paciente.';
  end if;

  return new;
end;
$function$;
CREATE OR REPLACE FUNCTION public.complete_appointment_financially(_appointment_id uuid, _original_amount numeric DEFAULT NULL::numeric, _payment_received boolean DEFAULT true, _payment_method_code text DEFAULT NULL::text, _installments integer DEFAULT 1, _discount_type text DEFAULT NULL::text, _discount_value numeric DEFAULT 0, _receivable_due_date date DEFAULT NULL::date, _manual_commission_amount numeric DEFAULT NULL::numeric, _manual_commission_reason text DEFAULT NULL::text)
 RETURNS appointments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  a public.appointments%rowtype;
  service_name text;
  service_price numeric;
  professional_name text;
  amount numeric;
  entry public.financial_entries%rowtype;
  happened_at timestamptz := now();
  _is_package boolean := false;
  _has_pending_sessions boolean := false;
  _effective_received boolean;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then
    raise exception 'Acesso insuficiente para finalizar atendimento.';
  end if;

  select * into a from public.appointments where id = _appointment_id for update;
  if not found then raise exception 'Atendimento não encontrado.'; end if;

  _is_package := public.appointment_has_package_sessions(_appointment_id);
  if _is_package then
    select exists(
      select 1
      from public.appointment_sessions ps
      where ps.appointment_id = _appointment_id
        and ps.status = 'pending'
    ) into _has_pending_sessions;
  end if;

  if a.status not in ('confirmado','atendido') then
    raise exception 'Somente atendimentos confirmados podem ser finalizados.';
  end if;
  if a.status = 'atendido' and not _is_package then
    raise exception 'Este atendimento já está finalizado.';
  end if;
  if _is_package and _has_pending_sessions then
    raise exception 'Conclua todas as sessões do pacote antes de registrar o financeiro.';
  end if;
  if a.professional_id is null then raise exception 'Defina o profissional antes de finalizar.'; end if;

  select s.name, s.price into service_name, service_price
  from public.services s where s.id = a.service_id;
  if not found then raise exception 'Serviço do atendimento não foi encontrado.'; end if;

  select p.name into professional_name
  from public.professionals p
  where p.id = a.professional_id and p.deleted_at is null;
  if professional_name is null then raise exception 'Profissional do atendimento não foi encontrado ou está inativo.'; end if;

  amount := coalesce(_original_amount, a.custom_price, a.service_price_snapshot, service_price, 0);
  if amount < 0 then raise exception 'Valor do procedimento inválido.'; end if;
  if coalesce(_installments,1) < 1 then raise exception 'Quantidade de parcelas inválida.'; end if;

  _effective_received := case when round(amount,2) = 0 then true else coalesce(_payment_received,true) end;

  if _effective_received and amount > 0 and nullif(trim(_payment_method_code),'') is null then
    raise exception 'Informe a forma de pagamento.';
  end if;
  if not _effective_received and amount > 0 and _receivable_due_date is null then
    raise exception 'Informe o vencimento do valor a receber.';
  end if;
  if round(amount,2) = 0 and coalesce(_manual_commission_amount,0) <> 0 then
    raise exception 'Atendimento de R$ 0,00 não pode gerar comissão manual.';
  end if;
  if _manual_commission_amount is not null and nullif(trim(_manual_commission_reason),'') is null then
    raise exception 'Informe o motivo do ajuste manual da comissão.';
  end if;

  INSERT INTO private.finance_appointment_completion_context(transaction_id,appointment_id,actor_id)
  VALUES (txid_current(),_appointment_id,auth.uid());

  update public.appointments
     set custom_price = round(amount,2),
         professional_name_snapshot = professional_name,
         payment_received = _effective_received,
         payment_method_code = case when _effective_received and amount > 0 then _payment_method_code else null end,
         installments = coalesce(_installments,1),
         discount_type = case when amount = 0 then null else nullif(trim(_discount_type),'') end,
         discount_value = case when amount = 0 then 0 else coalesce(_discount_value,0) end,
         receivable_due_date = case when _effective_received or amount = 0 then null else _receivable_due_date end,
         manual_commission_amount = case when amount = 0 then null else _manual_commission_amount end,
         manual_commission_reason = case when amount = 0 or _manual_commission_amount is null then null else nullif(trim(_manual_commission_reason),'') end,
         status = 'atendido',
         attended_at = coalesce(attended_at,happened_at),
         status_updated_at = happened_at
   where id = _appointment_id
   returning * into a;
  DELETE FROM private.finance_appointment_completion_context ctx
  WHERE ctx.transaction_id=txid_current() AND ctx.appointment_id=_appointment_id AND ctx.actor_id=auth.uid();


  if round(amount,2) = 0 then
    return a;
  end if;

  select * into entry
  from public.register_attended_financial_entry(
    a.id,a.client_id,a.professional_id,a.service_id,a.patient_name,
    professional_name,service_name,amount,
    case when _effective_received and amount > 0 then _payment_method_code else null end,
    coalesce(_installments,1),nullif(trim(_discount_type),''),coalesce(_discount_value,0),
    a.cost_center_code,_manual_commission_amount,_manual_commission_reason,happened_at,_effective_received
  );

  if _effective_received and entry.status = 'pending' and entry.received_at is not null then
    update public.financial_entries
       set status = 'received', occurred_at = happened_at, updated_at = now()
     where id = entry.id
     returning * into entry;
  end if;

  if not _effective_received and entry.charged_amount > 0 then
    insert into public.accounts_receivable(
      appointment_id,client_id,service_id,client_name_snapshot,service_name_snapshot,
      original_amount,amount_received,due_date,status,payment_method_id,installments,created_by,notes
    ) values (
      a.id,a.client_id,a.service_id,a.patient_name,service_name,
      entry.charged_amount,0,_receivable_due_date,'pending',null,
      coalesce(_installments,1),auth.uid(),
      'Gerado automaticamente ao concluir atendimento sem recebimento.'
    )
    on conflict(appointment_id) where appointment_id is not null and status <> 'cancelled' do nothing;
  end if;

  return a;
end;
$function$;
CREATE OR REPLACE FUNCTION public.complete_appointment_financially_mixed(_appointment_id uuid, _payments jsonb, _original_amount numeric DEFAULT NULL::numeric, _discount_type text DEFAULT NULL::text, _discount_value numeric DEFAULT 0, _manual_commission_amount numeric DEFAULT NULL::numeric, _manual_commission_reason text DEFAULT NULL::text)
 RETURNS appointments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  a public.appointments%rowtype;
  v_service_name text; v_service_price numeric; v_professional_name text;
  v_amount numeric; v_discount numeric := 0; v_charged numeric; v_total_payments numeric;
  v_total_fee numeric := 0; v_net numeric; v_entry public.financial_entries%rowtype;
  v_payment jsonb; v_method_id uuid; v_payment_amount numeric; v_fee numeric; v_installments integer;
  v_session_id uuid; v_mixed_method_id uuid; v_center_id uuid; v_commission record;
  v_commission_value numeric := 0; v_commission_kind text; v_commission_base text;
  v_commission_percentage numeric; v_commission_fixed numeric; v_manual_override boolean := false;
  v_now timestamptz := now(); v_payment_index integer := 0;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then raise exception 'Acesso insuficiente para finalizar atendimento.'; end if;
  if jsonb_typeof(_payments) <> 'array' or jsonb_array_length(_payments) < 2 then raise exception 'Informe pelo menos duas formas de pagamento.'; end if;
  select * into a from public.appointments ap where ap.id=_appointment_id for update;
  if not found then raise exception 'Atendimento não encontrado.'; end if;
  if a.status <> 'confirmado' then raise exception 'Somente atendimentos confirmados podem ser finalizados.'; end if;
  if a.professional_id is null then raise exception 'Defina o profissional antes de finalizar.'; end if;
  select s.name,s.price into v_service_name,v_service_price from public.services s where s.id=a.service_id;
  if not found then raise exception 'Serviço do atendimento não foi encontrado.'; end if;
  select p.name into v_professional_name from public.professionals p where p.id=a.professional_id and p.deleted_at is null;
  if v_professional_name is null then raise exception 'Profissional não encontrado ou inativo.'; end if;
  v_amount:=coalesce(_original_amount,a.custom_price,a.service_price_snapshot,v_service_price,0);
  if v_amount<0 then raise exception 'Valor original inválido.'; end if;
  if _discount_type is null or nullif(trim(_discount_type),'') is null then v_discount:=0;
  elsif _discount_type='percent' then if coalesce(_discount_value,0)<0 or _discount_value>100 then raise exception 'Percentual de desconto inválido.'; end if; v_discount:=round(v_amount*coalesce(_discount_value,0)/100.0,2);
  elsif _discount_type='amount' then v_discount:=round(coalesce(_discount_value,0),2);
  else raise exception 'Tipo de desconto inválido.'; end if;
  if v_discount<0 or v_discount>v_amount then raise exception 'Desconto inválido.'; end if;
  v_charged:=round(v_amount-v_discount,2);
  select coalesce(sum((x->>'amount')::numeric),0) into v_total_payments from jsonb_array_elements(_payments) x;
  if abs(round(v_total_payments,2)-v_charged)>0.009 then raise exception 'A soma dos pagamentos (%) precisa ser igual ao valor final (%).',round(v_total_payments,2),v_charged; end if;
  select cs.id into v_session_id from public.cash_sessions cs where cs.business_date=(v_now at time zone 'America/Fortaleza')::date and cs.status='open' order by cs.opened_at desc limit 1;
  if v_session_id is null then raise exception 'Abra o caixa do dia antes de finalizar um atendimento recebido.'; end if;
  for v_payment in select * from jsonb_array_elements(_payments) loop
    v_payment_amount:=round((v_payment->>'amount')::numeric,2); v_installments:=coalesce(nullif(v_payment->>'installments','')::integer,1);
    if v_payment_amount<=0 then raise exception 'Todos os pagamentos precisam ter valor maior que zero.'; end if;
    if v_installments<1 or v_installments>12 then raise exception 'Parcelas inválidas.'; end if;
    select pm.id into v_method_id from public.payment_methods pm where pm.code=(v_payment->>'method_code') and pm.is_active=true limit 1;
    if v_method_id is null then raise exception 'Forma de pagamento inválida: %',coalesce(v_payment->>'method_code',''); end if;
    v_fee:=coalesce(public.calculate_payment_fee(v_method_id,v_payment_amount,v_installments,(v_now at time zone 'America/Fortaleza')::date),0);
    if v_fee>v_payment_amount then raise exception 'Taxa maior que uma das parcelas recebidas.'; end if;
    v_total_fee:=v_total_fee+v_fee;
  end loop;
  v_total_fee:=round(v_total_fee,2); v_net:=round(v_charged-v_total_fee,2);
  select pm.id into v_mixed_method_id from public.payment_methods pm where pm.code='mixed' limit 1;
  if a.cost_center_code is not null then select cc.id into v_center_id from public.cost_centers cc where cc.code=a.cost_center_code and cc.is_active=true limit 1; end if;
  if v_center_id is null and a.service_id is not null then select scc.cost_center_id into v_center_id from public.service_cost_centers scc join public.cost_centers cc on cc.id=scc.cost_center_id where scc.service_id=a.service_id and cc.is_active=true limit 1; end if;
  INSERT INTO private.finance_appointment_completion_context(transaction_id,appointment_id,actor_id)
  VALUES (txid_current(),_appointment_id,auth.uid());

  update public.appointments ap set custom_price=v_amount,professional_name_snapshot=v_professional_name,payment_received=true,payment_method_code='mixed',installments=1,discount_type=nullif(trim(_discount_type),''),discount_value=coalesce(_discount_value,0),receivable_due_date=null,manual_commission_amount=_manual_commission_amount,manual_commission_reason=case when _manual_commission_amount is null then null else nullif(trim(_manual_commission_reason),'') end,status=case when (select count(*) from public.appointment_sessions ps where ps.appointment_id=_appointment_id)>1 and exists(select 1 from public.appointment_sessions ps where ps.appointment_id=_appointment_id and ps.status='pending') then 'confirmado' else 'atendido' end,attended_at=case when (select count(*) from public.appointment_sessions ps where ps.appointment_id=_appointment_id)>1 and exists(select 1 from public.appointment_sessions ps where ps.appointment_id=_appointment_id and ps.status='pending') then ap.attended_at else v_now end,status_updated_at=v_now where ap.id=_appointment_id returning * into a;
  DELETE FROM private.finance_appointment_completion_context ctx
  WHERE ctx.transaction_id=txid_current() AND ctx.appointment_id=_appointment_id AND ctx.actor_id=auth.uid();

  insert into public.financial_entries(appointment_id,client_id,professional_id,service_id,patient_name_snapshot,professional_name_snapshot,service_name_snapshot,occurred_at,original_amount,discount_type,discount_value,discount_amount,charged_amount,card_fee_amount,net_amount,payment_method_id,installments,cost_center_id,status,received_at,source,discount_applied_by,created_by,notes)
  values(a.id,a.client_id,a.professional_id,a.service_id,a.patient_name,v_professional_name,v_service_name,v_now,round(v_amount,2),nullif(trim(_discount_type),''),coalesce(_discount_value,0),v_discount,v_charged,v_total_fee,v_net,v_mixed_method_id,1,v_center_id,'received',v_now,'appointment',case when v_discount>0 then auth.uid() else null end,auth.uid(),'Pagamento misto') returning * into v_entry;
  if _manual_commission_amount is not null then if _manual_commission_amount<0 or _manual_commission_amount>v_net then raise exception 'Comissão manual inválida.'; end if; if nullif(trim(_manual_commission_reason),'') is null then raise exception 'Informe o motivo do ajuste manual da comissão.'; end if; v_commission_value:=round(_manual_commission_amount,2);v_commission_kind:='manual';v_commission_base:='manual';v_manual_override:=true;
  else select * into v_commission from public.calculate_professional_commission(a.professional_id,v_amount,v_charged,v_net,(v_now at time zone 'America/Fortaleza')::date) limit 1; if found then v_commission_value:=round(coalesce(v_commission.commission_amount,0),2);v_commission_kind:=v_commission.commission_type;v_commission_base:=v_commission.calculation_base;v_commission_percentage:=v_commission.percentage;v_commission_fixed:=v_commission.fixed_amount; else v_commission_value:=0;v_commission_kind:='manual';v_commission_base:='manual'; end if; end if;
  if v_commission_value>v_net then raise exception 'Comissão calculada maior que o valor líquido.'; end if;
  insert into public.professional_commissions(financial_entry_id,professional_id,commission_type,calculation_base,base_amount,percentage,fixed_amount,commission_amount,clinic_amount,is_manual_override,override_reason,created_by) values(v_entry.id,a.professional_id,v_commission_kind,v_commission_base,case v_commission_base when 'original' then round(v_amount,2) when 'after_discount' then v_charged when 'net_after_fees' then v_net else v_net end,v_commission_percentage,v_commission_fixed,v_commission_value,round(v_net-v_commission_value,2),v_manual_override,case when v_manual_override then nullif(trim(_manual_commission_reason),'') else null end,auth.uid());
  for v_payment in select * from jsonb_array_elements(_payments) loop
    v_payment_index:=v_payment_index+1; v_payment_amount:=round((v_payment->>'amount')::numeric,2); v_installments:=coalesce(nullif(v_payment->>'installments','')::integer,1);
    select pm.id into v_method_id from public.payment_methods pm where pm.code=(v_payment->>'method_code') and pm.is_active=true limit 1;
    v_fee:=coalesce(public.calculate_payment_fee(v_method_id,v_payment_amount,v_installments,(v_now at time zone 'America/Fortaleza')::date),0);
    insert into public.financial_entry_payments(financial_entry_id,payment_method_id,amount,fee_amount,net_amount,installments,created_by) values(v_entry.id,v_method_id,v_payment_amount,v_fee,round(v_payment_amount-v_fee,2),v_installments,auth.uid());
    insert into public.cash_movements(cash_session_id,movement_type,payment_method_id,financial_entry_id,amount,description,occurred_at,created_by) values(v_session_id,'income',v_method_id,case when v_payment_index=1 then v_entry.id else null end,v_payment_amount,'Atendimento finalizado — pagamento misto · entrada '||v_entry.id::text,v_now,auth.uid());
  end loop;
  return a;
end;
$function$;

REVOKE ALL ON FUNCTION public.complete_appointment_financially_mixed(uuid,jsonb,numeric,text,numeric,numeric,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.complete_appointment_financially_mixed(uuid,jsonb,numeric,text,numeric,numeric,text) TO authenticated,service_role;

NOTIFY pgrst, 'reload schema';
