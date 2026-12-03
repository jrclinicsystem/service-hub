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
  RETURN new;
END $$;
CREATE TRIGGER finance_validate_fee_percent BEFORE INSERT OR UPDATE OF fee_percent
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
  created_by uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (starting_installment BETWEEN 1 AND installment_count)
);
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
  CHECK (gross_amount = fee_amount + net_amount)
);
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

-- Captures applicable configuration and amounts only for NEW receipts/parts.
-- No backfill, fee recalculation, or changes to the existing monetary calculations.
CREATE OR REPLACE FUNCTION public.finance_capture_fee_snapshot()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE config jsonb; gross numeric; fee numeric; net numeric; business_date date;
BEGIN
  IF TG_TABLE_NAME = 'financial_entries' THEN
    IF new.status <> 'received' OR (TG_OP = 'UPDATE' AND old.status = 'received') THEN RETURN new; END IF;
    gross := new.charged_amount; fee := new.card_fee_amount; net := new.net_amount;
    business_date := (coalesce(new.received_at,new.occurred_at) AT TIME ZONE 'America/Fortaleza')::date;
  ELSE
    gross := new.amount; fee := new.fee_amount; net := new.net_amount;
    SELECT (coalesce(fe.received_at,fe.occurred_at) AT TIME ZONE 'America/Fortaleza')::date
    INTO business_date FROM public.financial_entries fe WHERE fe.id = new.financial_entry_id;
  END IF;
  SELECT coalesce(jsonb_agg(to_jsonb(f) ORDER BY f.effective_from DESC,f.created_at DESC),'[]'::jsonb)
  INTO config FROM public.payment_method_fees f
  WHERE f.payment_method_id = new.payment_method_id AND f.is_active
    AND business_date >= f.effective_from AND (f.effective_to IS NULL OR business_date <= f.effective_to)
    AND new.installments BETWEEN f.installments_min AND f.installments_max;
  IF TG_TABLE_NAME = 'financial_entries' AND new.recurring_card_installment_id IS NOT NULL THEN
    SELECT i.fee_snapshot INTO config FROM public.recurring_card_installments i WHERE i.id = new.recurring_card_installment_id;
  END IF;
  new.payment_fee_snapshot := jsonb_build_object('configuration',config,'gross',gross,'fee',fee,'net',net,'date',business_date);
  RETURN new;
END $$;
CREATE TRIGGER finance_capture_entry_fee_snapshot BEFORE INSERT OR UPDATE OF status ON public.financial_entries
FOR EACH ROW EXECUTE FUNCTION public.finance_capture_fee_snapshot();
CREATE TRIGGER finance_capture_part_fee_snapshot BEFORE INSERT ON public.financial_entry_payments
FOR EACH ROW EXECUTE FUNCTION public.finance_capture_fee_snapshot();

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
    AND 1 BETWEEN f.installments_min AND f.installments_max
    AND round(round(_amount,2)*f.fee_percent/100 + f.fixed_fee,2) = fee
  ORDER BY f.effective_from DESC,f.created_at DESC,f.id DESC LIMIT 1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Configure a taxa do cartão recorrente para 1x; o cálculo deve corresponder à regra financeira vigente.'; END IF;
  IF fee > round(_amount,2) THEN RAISE EXCEPTION 'Taxa maior que o valor da parcela.'; END IF;
  RETURN jsonb_build_object('payment_method_id',method_id,'fee_id',config.id,'percent',config.fee_percent,
    'fixed',config.fixed_fee,'gross',round(_amount,2),'fee',fee,'net',round(_amount,2)-fee,'configuration',to_jsonb(config));
END $$;

CREATE OR REPLACE FUNCTION public.create_recurring_card_contract(
  _client_id uuid,_description text,_amount numeric,_count integer,_first_due date,
  _mode text,_starting_installment integer,_notes text,_professional_id uuid,_service_id uuid,_creation_key uuid,
  _expected_fee_id uuid
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE contract_id uuid; client_name text; cents bigint; base bigint; remainder bigint;
  n integer; gross numeric; quote jsonb; installment_id uuid; receivable_id uuid;
  existing public.recurring_card_contracts%rowtype;
BEGIN
  IF NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN RAISE EXCEPTION 'Acesso financeiro insuficiente.'; END IF;
  -- Serializes retries, including concurrent creation requests.
  IF _creation_key IS NULL THEN RAISE EXCEPTION 'Chave de criação obrigatória.'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(_creation_key::text,0));
  SELECT * INTO existing FROM public.recurring_card_contracts WHERE creation_key = _creation_key;
  IF FOUND THEN
    IF existing.created_by <> auth.uid() THEN RAISE EXCEPTION 'Chave de criação já utilizada.'; END IF;
    RETURN existing.id;
  END IF;
  IF nullif(trim(_description),'') IS NULL OR _first_due IS NULL OR _amount IS NULL OR _amount <= 0
     OR _amount::text IN ('NaN','Infinity','-Infinity') OR _count IS NULL OR _count NOT BETWEEN 1 AND 600
     OR _starting_installment IS NULL OR _starting_installment NOT BETWEEN 1 AND _count OR _mode NOT IN ('total','each') OR _mode IS NULL THEN
    RAISE EXCEPTION 'Preencha paciente, descrição, valor, parcelas e vencimento válidos.';
  END IF;
  SELECT name INTO client_name FROM public.clients WHERE id = _client_id AND is_active AND deleted_at IS NULL;
  IF client_name IS NULL THEN RAISE EXCEPTION 'Paciente ativo não encontrado.'; END IF;
  IF _professional_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.professionals WHERE id = _professional_id AND is_active AND deleted_at IS NULL) THEN RAISE EXCEPTION 'Profissional não encontrada.'; END IF;
  IF _service_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.services WHERE id = _service_id) THEN RAISE EXCEPTION 'Serviço não encontrado.'; END IF;
  cents := round(_amount*100)::bigint;
  base := CASE WHEN _mode = 'total' THEN cents / _count ELSE cents END;
  remainder := CASE WHEN _mode = 'total' THEN cents % _count ELSE 0 END;
  IF base < 1 THEN RAISE EXCEPTION 'Cada parcela deve ter pelo menos um centavo.'; END IF;
  quote := public.recurring_card_fee_quote((base + CASE WHEN _starting_installment <= remainder THEN 1 ELSE 0 END)::numeric/100,
    (now() AT TIME ZONE 'America/Fortaleza')::date);
  IF _expected_fee_id IS NULL OR (quote->>'fee_id')::uuid <> _expected_fee_id THEN RAISE EXCEPTION 'A taxa mudou. Confira a prévia atualizada antes de salvar.'; END IF;
  INSERT INTO public.recurring_card_contracts(client_id,professional_id,service_id,description,notes,installment_count,starting_installment,first_due_date,anchor_day,fee_snapshot,creation_key,created_by)
  VALUES(_client_id,_professional_id,_service_id,trim(_description),coalesce(_notes,''),_count,_starting_installment,_first_due,extract(day FROM _first_due),quote,_creation_key,auth.uid()) RETURNING id INTO contract_id;
  FOR n IN _starting_installment.._count LOOP
    gross := (base + CASE WHEN n <= remainder THEN 1 ELSE 0 END)::numeric / 100;
    quote := public.recurring_card_fee_quote(gross,(now() AT TIME ZONE 'America/Fortaleza')::date);
    IF (quote->>'fee_id')::uuid <> _expected_fee_id THEN RAISE EXCEPTION 'Regras de taxa incompatíveis com a divisão das parcelas.'; END IF;
    INSERT INTO public.recurring_card_installments(contract_id,installment_number,due_date,original_due_date,gross_amount,fee_amount,net_amount,fee_snapshot)
    VALUES(contract_id,n,public.recurring_card_due_date(_first_due,n-_starting_installment),public.recurring_card_due_date(_first_due,n-_starting_installment),gross,(quote->>'fee')::numeric,(quote->>'net')::numeric,quote)
    RETURNING id INTO installment_id;
    PERFORM set_config('jrclinic.recurring_installment',installment_id::text,true);
    INSERT INTO public.accounts_receivable(client_id,service_id,client_name_snapshot,service_name_snapshot,original_amount,due_date,installments,created_by,notes,recurring_card_installment_id)
    VALUES(_client_id,_service_id,client_name,trim(_description),gross,public.recurring_card_due_date(_first_due,n-_starting_installment),1,auth.uid(),coalesce(_notes,''),installment_id) RETURNING id INTO receivable_id;
    UPDATE public.recurring_card_installments SET receivable_id = create_recurring_card_contract.receivable_id WHERE id = installment_id;
  END LOOP;
  INSERT INTO public.financial_audit_log(entity_type,entity_id,action,actor_id,new_data,metadata)
  VALUES('recurring_card_contract',contract_id,'create',auth.uid(),jsonb_build_object('count',_count,'starting_installment',_starting_installment),jsonb_build_object('prior_installments_not_imported',_starting_installment-1));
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

CREATE OR REPLACE FUNCTION public.act_recurring_card_installment(
  _id uuid,_action text,_revision integer,_effective_at timestamptz DEFAULT NULL,
  _due_date date DEFAULT NULL,_amount numeric DEFAULT NULL,_reason text DEFAULT NULL,_description text DEFAULT NULL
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
  IF _action = 'receive' AND i.state = 'received' THEN RETURN i; END IF;
  IF _action = 'reverse' AND i.state = 'pending' AND i.financial_entry_id IS NULL THEN RETURN i; END IF;
  IF _revision IS NULL OR _revision <> i.revision THEN RAISE EXCEPTION 'Esta parcela foi alterada. Atualize a lista.'; END IF;
  PERFORM set_config('jrclinic.recurring_installment',i.id::text,true);
  IF _action = 'receive' THEN
    IF i.state NOT IN ('pending','refused') OR _effective_at IS NULL OR _effective_at > now() THEN RAISE EXCEPTION 'Recebimento ou data efetiva inválidos.'; END IF;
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
    DELETE FROM public.cash_movements WHERE financial_entry_id=i.financial_entry_id; -- closed-cash trigger remains authoritative
    UPDATE public.professional_commissions SET status='cancelled',updated_at=now() WHERE financial_entry_id=i.financial_entry_id;
    UPDATE public.financial_entries SET status='refunded',updated_at=now() WHERE id=i.financial_entry_id;
    UPDATE public.accounts_receivable SET status='pending',amount_received=0,paid_at=NULL,payment_method_id=NULL,updated_at=now() WHERE id=i.receivable_id;
    UPDATE public.recurring_card_installments SET state='pending',received_at=NULL,financial_entry_id=NULL,revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
  ELSIF _action IN ('refuse','retry','edit','cancel') THEN
    IF i.state NOT IN ('pending','refused') THEN RAISE EXCEPTION 'Parcela recebida ou cancelada não pode ser alterada.'; END IF;
    IF _action = 'refuse' THEN
      UPDATE public.recurring_card_installments SET state='refused',refusal_reason=nullif(trim(_reason),''),revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
    ELSIF _action IN ('retry','edit') THEN
      IF _due_date IS NULL THEN RAISE EXCEPTION 'Informe a nova data.'; END IF;
      IF _action = 'edit' AND i.due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN RAISE EXCEPTION 'Edite somente parcelas futuras; use tentar novamente para vencidas.'; END IF;
      IF _action = 'retry' AND _due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN RAISE EXCEPTION 'Nova tentativa deve ser hoje ou futura.'; END IF;
      IF _action = 'edit' AND (_amount IS NULL OR _amount <= 0 OR _amount::text IN ('NaN','Infinity','-Infinity')) THEN RAISE EXCEPTION 'Valor inválido.'; END IF;
      IF _action = 'edit' THEN
        fee := round(round(_amount,2)*(i.fee_snapshot->>'percent')::numeric/100+(i.fee_snapshot->>'fixed')::numeric,2);
        net := round(_amount,2)-fee;
        IF net < 0 THEN RAISE EXCEPTION 'Taxa maior que o valor da parcela.'; END IF;
        UPDATE public.recurring_card_installments SET gross_amount=round(_amount,2),fee_amount=fee,net_amount=net,
          fee_snapshot=fee_snapshot||jsonb_build_object('gross',round(_amount,2),'fee',fee,'net',net),notes=coalesce(_reason,notes) WHERE id=i.id;
      END IF;
      UPDATE public.recurring_card_installments SET state='pending',due_date=_due_date,revision=revision+1,updated_at=now() WHERE id=i.id RETURNING * INTO i;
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
SELECT i.*,c.client_id,c.professional_id,c.service_id,c.description,c.notes AS contract_notes,c.installment_count,c.starting_installment,c.anchor_day,
  ar.client_name_snapshot AS patient_name,
  CASE WHEN i.state <> 'pending' THEN i.state WHEN i.due_date < (now() AT TIME ZONE 'America/Fortaleza')::date THEN 'overdue'
    WHEN i.due_date = (now() AT TIME ZONE 'America/Fortaleza')::date THEN 'today' ELSE 'upcoming' END AS display_status
FROM public.recurring_card_installments i JOIN public.recurring_card_contracts c ON c.id=i.contract_id
JOIN public.accounts_receivable ar ON ar.id=i.receivable_id;
GRANT SELECT ON public.recurring_card_schedule TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.recurring_card_fee_quote(numeric,date),public.create_recurring_card_contract(uuid,text,numeric,integer,date,text,integer,text,uuid,uuid,uuid,uuid),
  public.act_recurring_card_installment(uuid,text,integer,timestamptz,date,numeric,text,text),public.cancel_recurring_card_future(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.recurring_card_fee_quote(numeric,date),public.create_recurring_card_contract(uuid,text,numeric,integer,date,text,integer,text,uuid,uuid,uuid,uuid),
  public.act_recurring_card_installment(uuid,text,integer,timestamptz,date,numeric,text,text),public.cancel_recurring_card_future(uuid,text) TO authenticated;
