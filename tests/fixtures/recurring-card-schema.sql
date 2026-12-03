-- Isolated fixture. Definitions mirror the JR Clinic finance catalog inspected on 2026-12-03.
-- Supporting tables are reduced to the columns these routines use. No production records.

DO $$ BEGIN CREATE ROLE anon NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE authenticated NOLOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE ROLE service_role NOLOGIN BYPASSRLS; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
GRANT USAGE ON SCHEMA auth TO authenticated,anon,service_role;
CREATE TABLE room_reservations(id uuid PRIMARY KEY);
CREATE TABLE cost_centers(id uuid PRIMARY KEY);
CREATE TABLE financial_expenses(id uuid PRIMARY KEY);
CREATE TABLE professional_settlements(id uuid PRIMARY KEY);
CREATE TABLE categories(id text PRIMARY KEY);
CREATE TABLE professional_commission_rules(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), professional_id uuid, is_active boolean, effective_from date, effective_to date, created_at timestamptz DEFAULT now(), calculation_base text, commission_type text, percentage numeric, fixed_amount numeric);

CREATE TABLE public."accounts_receivable" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"appointment_id" uuid,
"client_id" uuid,
"service_id" uuid,
"client_name_snapshot" text NOT NULL,
"service_name_snapshot" text,
"original_amount" numeric(12,2) NOT NULL,
"amount_received" numeric(12,2) DEFAULT 0 NOT NULL,
"due_date" date NOT NULL,
"status" text DEFAULT 'pending'::text NOT NULL,
"payment_method_id" uuid,
"paid_at" timestamp with time zone,
"created_by" uuid,
"notes" text,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
"installments" integer DEFAULT 1 NOT NULL,
"room_reservation_id" uuid,
CHECK ((amount_received >= (0)::numeric)),
CHECK ((amount_received <= original_amount)),
CHECK ((installments >= 1)),
CHECK ((original_amount > (0)::numeric)),
PRIMARY KEY (id),
CHECK ((status = ANY (ARRAY['pending'::text, 'paid'::text, 'cancelled'::text]))));
CREATE TABLE public."cash_movements" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"cash_session_id" uuid NOT NULL,
"movement_type" text NOT NULL,
"payment_method_id" uuid,
"financial_entry_id" uuid,
"expense_id" uuid,
"amount" numeric(12,2) NOT NULL,
"description" text,
"occurred_at" timestamp with time zone DEFAULT now() NOT NULL,
"created_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
CHECK ((amount > (0)::numeric)),
CHECK ((movement_type = ANY (ARRAY['income'::text, 'expense'::text, 'adjustment'::text]))),
PRIMARY KEY (id));
CREATE TABLE public."cash_sessions" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"business_date" date NOT NULL,
"opened_by" uuid NOT NULL,
"opened_at" timestamp with time zone DEFAULT now() NOT NULL,
"opening_cash" numeric(12,2) DEFAULT 0 NOT NULL,
"status" text DEFAULT 'open'::text NOT NULL,
"total_cash" numeric(12,2) DEFAULT 0 NOT NULL,
"total_pix" numeric(12,2) DEFAULT 0 NOT NULL,
"total_debit" numeric(12,2) DEFAULT 0 NOT NULL,
"total_credit" numeric(12,2) DEFAULT 0 NOT NULL,
"total_link" numeric(12,2) DEFAULT 0 NOT NULL,
"total_cash_expenses" numeric(12,2) DEFAULT 0 NOT NULL,
"expected_cash" numeric(12,2),
"counted_cash" numeric(12,2),
"difference_amount" numeric(12,2),
"closed_by" uuid,
"closed_at" timestamp with time zone,
"closing_note" text,
"locked_at" timestamp with time zone,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
"opened_by_label" text,
"closed_by_label" text,
CHECK ((opening_cash >= (0)::numeric)),
PRIMARY KEY (id),
CHECK ((status = ANY (ARRAY['open'::text, 'closed'::text]))));
CREATE TABLE public."clients" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"name" text NOT NULL,
"whatsapp" text NOT NULL,
"birth_date" date NOT NULL,
"birthday_benefit_type" text DEFAULT 'soft_lips'::text NOT NULL,
"birthday_discount_percent" numeric(5,2),
"birthday_custom_benefit" text,
"is_active" boolean DEFAULT true NOT NULL,
"created_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
"email" text,
"auth_user_id" uuid,
"observation" text,
"deleted_at" timestamp with time zone,
CHECK ((birthday_benefit_type = ANY (ARRAY['soft_lips'::text, 'percent'::text, 'custom'::text]))),
CHECK (((birthday_discount_percent IS NULL) OR ((birthday_discount_percent > (0)::numeric) AND (birthday_discount_percent <= (100)::numeric)))),
CHECK (((char_length(btrim(name)) >= 2) AND (char_length(btrim(name)) <= 120))),
PRIMARY KEY (id),
CHECK (((char_length(btrim(whatsapp)) >= 10) AND (char_length(btrim(whatsapp)) <= 40))));
CREATE TABLE public."financial_access" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"user_id" uuid NOT NULL,
"role" text NOT NULL,
"professional_id" uuid,
"is_active" boolean DEFAULT true NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
PRIMARY KEY (id),
CHECK ((role = ANY (ARRAY['admin'::text, 'finance'::text, 'reception'::text, 'professional'::text]))),
UNIQUE (user_id, role));
CREATE TABLE public."financial_audit_log" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"entity_type" text NOT NULL,
"entity_id" uuid,
"action" text NOT NULL,
"actor_id" uuid,
"old_data" jsonb,
"new_data" jsonb,
"metadata" jsonb DEFAULT '{}'::jsonb NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
CHECK ((action = ANY (ARRAY['insert'::text, 'update'::text, 'delete'::text, 'close'::text, 'reopen'::text, 'pay'::text, 'partial_pay'::text, 'cancel'::text, 'override'::text, 'edit_pending'::text, 'generate_historical'::text, 'create_plan'::text]))),
PRIMARY KEY (id));
CREATE TABLE public."financial_entries" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"appointment_id" uuid,
"client_id" uuid,
"professional_id" uuid,
"service_id" uuid,
"patient_name_snapshot" text,
"professional_name_snapshot" text,
"service_name_snapshot" text,
"occurred_at" timestamp with time zone DEFAULT now() NOT NULL,
"original_amount" numeric(12,2) NOT NULL,
"discount_type" text,
"discount_value" numeric(12,4) DEFAULT 0 NOT NULL,
"discount_amount" numeric(12,2) DEFAULT 0 NOT NULL,
"charged_amount" numeric(12,2) NOT NULL,
"card_fee_amount" numeric(12,2) DEFAULT 0 NOT NULL,
"net_amount" numeric(12,2) NOT NULL,
"payment_method_id" uuid,
"installments" integer DEFAULT 1 NOT NULL,
"cost_center_id" uuid,
"status" text DEFAULT 'received'::text NOT NULL,
"received_at" timestamp with time zone,
"source" text DEFAULT 'appointment'::text NOT NULL,
"discount_applied_by" uuid,
"created_by" uuid,
"notes" text,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
"room_reservation_id" uuid,
CHECK ((card_fee_amount >= (0)::numeric)),
CHECK ((charged_amount >= (0)::numeric)),
CHECK ((discount_amount <= original_amount)),
CHECK ((charged_amount = round((original_amount - discount_amount), 2))),
CHECK ((net_amount = round((charged_amount - card_fee_amount), 2))),
CHECK ((discount_amount >= (0)::numeric)),
CHECK (((discount_type IS NULL) OR (discount_type = ANY (ARRAY['percent'::text, 'amount'::text])))),
CHECK ((discount_value >= (0)::numeric)),
CHECK ((installments >= 1)),
CHECK ((net_amount >= (0)::numeric)),
CHECK ((original_amount >= (0)::numeric)),
PRIMARY KEY (id),
CHECK ((source = ANY (ARRAY['appointment'::text, 'manual'::text, 'accounts_receivable'::text, 'room_reservation'::text, 'client_budget'::text]))),
CHECK ((status = ANY (ARRAY['pending'::text, 'received'::text, 'cancelled'::text, 'refunded'::text]))));
CREATE TABLE public."financial_entry_payments" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"financial_entry_id" uuid NOT NULL,
"payment_method_id" uuid NOT NULL,
"amount" numeric(12,2) NOT NULL,
"fee_amount" numeric(12,2) DEFAULT 0 NOT NULL,
"net_amount" numeric(12,2) NOT NULL,
"installments" integer DEFAULT 1 NOT NULL,
"created_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
CHECK ((amount > (0)::numeric)),
CHECK ((fee_amount >= (0)::numeric)),
CHECK (((installments >= 1) AND (installments <= 12))),
CHECK ((net_amount >= (0)::numeric)),
PRIMARY KEY (id));
CREATE TABLE public."payment_method_fees" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"payment_method_id" uuid NOT NULL,
"fee_percent" numeric(7,4) DEFAULT 0 NOT NULL,
"fixed_fee" numeric(12,2) DEFAULT 0 NOT NULL,
"installments_min" integer DEFAULT 1 NOT NULL,
"installments_max" integer DEFAULT 1 NOT NULL,
"effective_from" date DEFAULT ((now() AT TIME ZONE 'America/Fortaleza'::text))::date NOT NULL,
"effective_to" date,
"is_active" boolean DEFAULT true NOT NULL,
"created_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
CHECK ((installments_max >= installments_min)),
CHECK (((effective_to IS NULL) OR (effective_to >= effective_from))),
CHECK ((fee_percent >= (0)::numeric)),
CHECK ((fixed_fee >= (0)::numeric)),
CHECK ((installments_min >= 1)),
PRIMARY KEY (id));
CREATE TABLE public."payment_methods" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"code" text NOT NULL,
"name" text NOT NULL,
"is_card" boolean DEFAULT false NOT NULL,
"is_cash" boolean DEFAULT false NOT NULL,
"is_active" boolean DEFAULT true NOT NULL,
"sort_order" integer DEFAULT 0 NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
UNIQUE (code),
PRIMARY KEY (id));
CREATE TABLE public."professional_commission_payments" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"commission_id" uuid NOT NULL,
"amount" numeric(12,2) NOT NULL,
"expense_id" uuid NOT NULL,
"paid_at" timestamp with time zone DEFAULT now() NOT NULL,
"paid_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"payment_method_id" uuid,
CHECK ((amount > (0)::numeric)),
UNIQUE (expense_id),
PRIMARY KEY (id));
CREATE TABLE public."professional_commissions" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"financial_entry_id" uuid NOT NULL,
"professional_id" uuid NOT NULL,
"commission_type" text NOT NULL,
"calculation_base" text NOT NULL,
"base_amount" numeric(12,2) DEFAULT 0 NOT NULL,
"percentage" numeric(7,4),
"fixed_amount" numeric(12,2),
"commission_amount" numeric(12,2) NOT NULL,
"clinic_amount" numeric(12,2) NOT NULL,
"status" text DEFAULT 'pending'::text NOT NULL,
"paid_at" timestamp with time zone,
"paid_by" uuid,
"is_manual_override" boolean DEFAULT false NOT NULL,
"override_reason" text,
"created_by" uuid,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
"paid_amount" numeric(12,2) DEFAULT 0 NOT NULL,
CHECK ((base_amount >= (0)::numeric)),
CHECK ((calculation_base = ANY (ARRAY['original'::text, 'after_discount'::text, 'net_after_fees'::text, 'manual'::text]))),
CHECK ((clinic_amount >= (0)::numeric)),
CHECK ((commission_amount >= (0)::numeric)),
CHECK ((commission_type = ANY (ARRAY['percentage'::text, 'fixed_per_patient'::text, 'manual'::text]))),
UNIQUE (financial_entry_id, professional_id),
CHECK (((fixed_amount IS NULL) OR (fixed_amount >= (0)::numeric))),
CHECK (((paid_amount >= (0)::numeric) AND (paid_amount <= commission_amount))),
CHECK (((percentage IS NULL) OR ((percentage >= (0)::numeric) AND (percentage <= (100)::numeric)))),
PRIMARY KEY (id),
CHECK ((status = ANY (ARRAY['pending'::text, 'paid'::text, 'cancelled'::text]))));
CREATE TABLE public."professional_settlement_items" ("settlement_id" uuid NOT NULL,
"commission_id" uuid NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
PRIMARY KEY (settlement_id, commission_id));
CREATE TABLE public."professionals" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"name" text NOT NULL,
"specialty" text DEFAULT ''::text NOT NULL,
"is_active" boolean DEFAULT true NOT NULL,
"sort_order" integer DEFAULT 0 NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"avatar_url" text,
"deleted_at" timestamp with time zone,
UNIQUE (name),
PRIMARY KEY (id));
CREATE TABLE public."services" ("id" uuid DEFAULT gen_random_uuid() NOT NULL,
"slug" text NOT NULL,
"name" text NOT NULL,
"category_id" text NOT NULL,
"professional" text DEFAULT ''::text NOT NULL,
"professional_role" text DEFAULT ''::text NOT NULL,
"duration_min" integer DEFAULT 30 NOT NULL,
"price" numeric(10,2) DEFAULT 0 NOT NULL,
"rating" numeric(2,1) DEFAULT 5 NOT NULL,
"reviews_count" integer DEFAULT 0 NOT NULL,
"summary" text DEFAULT ''::text NOT NULL,
"description" text DEFAULT ''::text NOT NULL,
"includes" text[] DEFAULT '{}'::text[] NOT NULL,
"preparation" text[] DEFAULT '{}'::text[] NOT NULL,
"is_active" boolean DEFAULT true NOT NULL,
"created_at" timestamp with time zone DEFAULT now() NOT NULL,
"session_count" integer DEFAULT 1 NOT NULL,
"archived_at" timestamp with time zone,
PRIMARY KEY (id),
CHECK (((session_count >= 1) AND (session_count <= 50))),
UNIQUE (slug));
ALTER TABLE public."accounts_receivable" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id);
ALTER TABLE public."accounts_receivable" ADD FOREIGN KEY (room_reservation_id) REFERENCES room_reservations(id) ON DELETE SET NULL;
ALTER TABLE public."cash_movements" ADD FOREIGN KEY (cash_session_id) REFERENCES cash_sessions(id) ON DELETE RESTRICT;
ALTER TABLE public."cash_movements" ADD FOREIGN KEY (expense_id) REFERENCES financial_expenses(id);
ALTER TABLE public."cash_movements" ADD FOREIGN KEY (financial_entry_id) REFERENCES financial_entries(id);
ALTER TABLE public."cash_movements" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id);
ALTER TABLE public."clients" ADD FOREIGN KEY (auth_user_id) REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public."clients" ADD FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;
ALTER TABLE public."financial_entries" ADD FOREIGN KEY (cost_center_id) REFERENCES cost_centers(id);
ALTER TABLE public."financial_entries" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id);
ALTER TABLE public."financial_entries" ADD FOREIGN KEY (room_reservation_id) REFERENCES room_reservations(id) ON DELETE SET NULL;
ALTER TABLE public."financial_entry_payments" ADD FOREIGN KEY (financial_entry_id) REFERENCES financial_entries(id) ON DELETE CASCADE;
ALTER TABLE public."financial_entry_payments" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id);
ALTER TABLE public."payment_method_fees" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id) ON DELETE CASCADE;
ALTER TABLE public."professional_commission_payments" ADD FOREIGN KEY (commission_id) REFERENCES professional_commissions(id) ON DELETE CASCADE;
ALTER TABLE public."professional_commission_payments" ADD FOREIGN KEY (expense_id) REFERENCES financial_expenses(id) ON DELETE RESTRICT;
ALTER TABLE public."professional_commission_payments" ADD FOREIGN KEY (payment_method_id) REFERENCES payment_methods(id) ON DELETE RESTRICT;
ALTER TABLE public."professional_commissions" ADD FOREIGN KEY (financial_entry_id) REFERENCES financial_entries(id) ON DELETE CASCADE;
ALTER TABLE public."professional_settlement_items" ADD FOREIGN KEY (commission_id) REFERENCES professional_commissions(id) ON DELETE RESTRICT;
ALTER TABLE public."professional_settlement_items" ADD FOREIGN KEY (settlement_id) REFERENCES professional_settlements(id) ON DELETE CASCADE;
ALTER TABLE public."services" ADD FOREIGN KEY (category_id) REFERENCES categories(id);
CREATE OR REPLACE FUNCTION public.calculate_payment_fee(_payment_method_id uuid, _amount numeric, _installments integer DEFAULT 1, _on_date date DEFAULT CURRENT_DATE)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$ select coalesce(round((_amount*f.fee_percent/100.0)+f.fixed_fee,2),0) from public.payment_method_fees f where f.payment_method_id=_payment_method_id and f.is_active=true and _installments between f.installments_min and f.installments_max and f.effective_from<=_on_date and (f.effective_to is null or f.effective_to>=_on_date) order by f.effective_from desc,f.created_at desc limit 1; $function$
;
CREATE OR REPLACE FUNCTION public.calculate_professional_commission(_professional_id uuid, _original_amount numeric, _discounted_amount numeric, _net_after_fees numeric, _on_date date DEFAULT CURRENT_DATE)
 RETURNS TABLE(commission_type text, calculation_base text, base_amount numeric, percentage numeric, fixed_amount numeric, commission_amount numeric)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$ declare r public.professional_commission_rules%rowtype; b numeric; begin select * into r from public.professional_commission_rules where professional_id=_professional_id and is_active=true and effective_from<=_on_date and (effective_to is null or effective_to>=_on_date) order by effective_from desc,created_at desc limit 1; if not found then return; end if; b:=case r.calculation_base when 'original' then _original_amount when 'after_discount' then _discounted_amount else _net_after_fees end; return query select r.commission_type,r.calculation_base,round(coalesce(b,0),2),r.percentage,r.fixed_amount,case when r.commission_type='percentage' then round(coalesce(b,0)*r.percentage/100.0,2) when r.commission_type='fixed_per_patient' then round(r.fixed_amount,2) else 0::numeric end; end; $function$
;
CREATE OR REPLACE FUNCTION public.finance_has_role(_roles text[])
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.financial_access fa where fa.user_id=auth.uid() and fa.is_active=true and fa.role=any(_roles));
$function$
;
CREATE OR REPLACE FUNCTION public.finance_audit_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare _entity_id uuid; begin _entity_id:=case when tg_op='DELETE' then old.id else new.id end; insert into public.financial_audit_log(entity_type,entity_id,action,actor_id,old_data,new_data) values(tg_table_name,_entity_id,lower(tg_op),auth.uid(),case when tg_op in('UPDATE','DELETE') then to_jsonb(old) else null end,case when tg_op in('INSERT','UPDATE') then to_jsonb(new) else null end); return case when tg_op='DELETE' then old else new end; end; $function$
;
CREATE OR REPLACE FUNCTION public.finance_guard_cash_movement_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session_id uuid;
  v_status text;
  v_override_expense_id text;
  v_expense_id uuid;
begin
  v_session_id := case when tg_op = 'DELETE' then old.cash_session_id else new.cash_session_id end;
  v_expense_id := case when tg_op = 'DELETE' then old.expense_id else new.expense_id end;

  select cs.status into v_status
  from public.cash_sessions cs
  where cs.id = v_session_id;

  if v_status is null then
    raise exception 'Caixa não encontrado.';
  end if;

  if v_status <> 'open' then
    v_override_expense_id := current_setting('app.closed_cash_expense_mutation_id', true);

    if tg_op in ('UPDATE', 'DELETE')
       and v_expense_id is not null
       and v_override_expense_id = v_expense_id::text
       and public.finance_has_role(array['admin']) then
      return case when tg_op = 'DELETE' then old else new end;
    end if;

    raise exception 'Movimentos de um caixa fechado não podem ser alterados diretamente.';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.finance_guard_closed_cash_session()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
begin
  if old.status = 'closed' then
    raise exception 'Caixa fechado é imutável no histórico bruto. Use o fluxo auditado de alteração.' using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.finance_require_open_cash_for_received_entry()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$
declare _business_date date;
begin
  if new.status='received'
     and coalesce(new.charged_amount,0) > 0
     and coalesce(new.source,'appointment') <> 'manual'
     and (tg_op='INSERT' or old.status is distinct from 'received') then
    _business_date := (coalesce(new.received_at,new.occurred_at,now()) at time zone 'America/Fortaleza')::date;
    if not exists(select 1 from public.cash_sessions cs where cs.business_date=_business_date and cs.status='open') then
      raise exception 'Abra o caixa do dia antes de registrar um recebimento.';
    end if;
  end if;
  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.finance_set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public'
AS $function$ begin new.updated_at = now(); return new; end; $function$
;
CREATE OR REPLACE FUNCTION private.set_updated_at()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  new.updated_at = now();
  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.register_manual_financial_entry(_description text, _amount numeric, _payment_method_code text, _installments integer DEFAULT 1, _occurred_at timestamp with time zone DEFAULT now(), _notes text DEFAULT NULL::text)
 RETURNS financial_entries
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_entry public.financial_entries%rowtype;
  v_method_id uuid;
  v_fee numeric(12,2) := 0;
  v_net numeric(12,2);
  v_session_id uuid;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then raise exception 'Acesso insuficiente para registrar entrada manual.'; end if;
  if nullif(trim(_description),'') is null then raise exception 'Informe a descrição da entrada.'; end if;
  if _amount is null or _amount <= 0 then raise exception 'Informe um valor maior que zero.'; end if;
  if coalesce(_installments,1) < 1 or coalesce(_installments,1) > 12 then raise exception 'Parcelas inválidas.'; end if;

  select id into v_method_id from public.payment_methods where code=_payment_method_code and is_active=true limit 1;
  if v_method_id is null then raise exception 'Forma de pagamento não encontrada.'; end if;

  v_fee := coalesce(public.calculate_payment_fee(v_method_id,round(_amount,2),coalesce(_installments,1),(_occurred_at at time zone 'America/Fortaleza')::date),0);
  if v_fee > _amount then raise exception 'Taxa maior que o valor da entrada.'; end if;
  v_net := round(_amount-v_fee,2);

  insert into public.financial_entries(
    appointment_id,client_id,professional_id,service_id,patient_name_snapshot,professional_name_snapshot,service_name_snapshot,
    occurred_at,original_amount,discount_type,discount_value,discount_amount,charged_amount,card_fee_amount,net_amount,
    payment_method_id,installments,cost_center_id,status,received_at,source,created_by,notes
  ) values (
    null,null,null,null,null,null,trim(_description),_occurred_at,round(_amount,2),null,0,0,round(_amount,2),v_fee,v_net,
    v_method_id,coalesce(_installments,1),null,'received',_occurred_at,'manual',auth.uid(),nullif(trim(_notes),'')
  ) returning * into v_entry;

  insert into public.financial_entry_payments(financial_entry_id,payment_method_id,amount,fee_amount,net_amount,installments,created_by)
  values(v_entry.id,v_method_id,round(_amount,2),v_fee,v_net,coalesce(_installments,1),auth.uid());

  select cs.id into v_session_id from public.cash_sessions cs
  where cs.business_date=(_occurred_at at time zone 'America/Fortaleza')::date and cs.status='open'
  order by cs.opened_at desc limit 1;

  if v_session_id is not null then
    insert into public.cash_movements(cash_session_id,movement_type,payment_method_id,financial_entry_id,amount,description,occurred_at,created_by)
    values(v_session_id,'income',v_method_id,v_entry.id,round(_amount,2),'Entrada manual — '||trim(_description),_occurred_at,auth.uid());
  end if;

  return v_entry;
end;
$function$
;
CREATE TRIGGER accounts_receivable_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.accounts_receivable FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER accounts_receivable_set_updated_at BEFORE UPDATE ON public.accounts_receivable FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER cash_movements_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.cash_movements FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER cash_movements_guard_closed_session BEFORE INSERT OR DELETE OR UPDATE ON public.cash_movements FOR EACH ROW EXECUTE FUNCTION finance_guard_cash_movement_mutation();
CREATE TRIGGER cash_sessions_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.cash_sessions FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER cash_sessions_guard_closed_update BEFORE DELETE OR UPDATE ON public.cash_sessions FOR EACH ROW EXECUTE FUNCTION finance_guard_closed_cash_session();
CREATE TRIGGER cash_sessions_set_updated_at BEFORE UPDATE ON public.cash_sessions FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER set_clients_updated_at BEFORE UPDATE ON public.clients FOR EACH ROW EXECUTE FUNCTION private.set_updated_at();
CREATE TRIGGER financial_access_set_updated_at BEFORE UPDATE ON public.financial_access FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER financial_entries_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.financial_entries FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER financial_entries_require_open_cash BEFORE INSERT OR UPDATE OF status ON public.financial_entries FOR EACH ROW EXECUTE FUNCTION finance_require_open_cash_for_received_entry();
CREATE TRIGGER financial_entries_set_updated_at BEFORE UPDATE ON public.financial_entries FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER payment_method_fees_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.payment_method_fees FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER payment_method_fees_set_updated_at BEFORE UPDATE ON public.payment_method_fees FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER payment_methods_set_updated_at BEFORE UPDATE ON public.payment_methods FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
CREATE TRIGGER professional_commissions_finance_audit AFTER INSERT OR DELETE OR UPDATE ON public.professional_commissions FOR EACH ROW EXECUTE FUNCTION finance_audit_trigger();
CREATE TRIGGER professional_commissions_set_updated_at BEFORE UPDATE ON public.professional_commissions FOR EACH ROW EXECUTE FUNCTION finance_set_updated_at();
ALTER TABLE public."accounts_receivable" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."accounts_receivable" TO authenticated,anon;
ALTER TABLE public."financial_entries" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."financial_entries" TO authenticated,anon;
ALTER TABLE public."financial_entry_payments" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."financial_entry_payments" TO authenticated,anon;
ALTER TABLE public."cash_movements" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."cash_movements" TO authenticated,anon;
ALTER TABLE public."cash_sessions" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."cash_sessions" TO authenticated,anon;
ALTER TABLE public."financial_access" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."financial_access" TO authenticated,anon;
ALTER TABLE public."payment_methods" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."payment_methods" TO authenticated,anon;
ALTER TABLE public."payment_method_fees" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."payment_method_fees" TO authenticated,anon;
ALTER TABLE public."professional_commissions" ENABLE ROW LEVEL SECURITY; GRANT SELECT,INSERT,UPDATE,DELETE ON public."professional_commissions" TO authenticated,anon;
CREATE POLICY "accounts_receivable_admin_finance" ON public."accounts_receivable" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "accounts_receivable_reception_select" ON public."accounts_receivable" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['reception'::text]));
CREATE POLICY "cash_movements_admin_finance" ON public."cash_movements" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "cash_movements_reception_select" ON public."cash_movements" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['reception'::text]));
CREATE POLICY "cash_sessions_admin_finance" ON public."cash_sessions" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "cash_sessions_reception" ON public."cash_sessions" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['reception'::text]));
CREATE POLICY "financial_access_admin_manage" ON public."financial_access" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text]));
CREATE POLICY "financial_access_read_own" ON public."financial_access" FOR SELECT TO authenticated USING (((user_id = auth.uid()) OR finance_has_role(ARRAY['admin'::text])));
CREATE POLICY "financial_entries_admin_finance" ON public."financial_entries" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "financial_entries_professional_own" ON public."financial_entries" FOR SELECT TO authenticated USING ((finance_has_role(ARRAY['professional'::text]) AND (professional_id = ( SELECT fa.professional_id
   FROM financial_access fa
  WHERE ((fa.user_id = auth.uid()) AND (fa.role = 'professional'::text) AND (fa.is_active = true))
 LIMIT 1))));
CREATE POLICY "financial_entry_payments_read" ON public."financial_entry_payments" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text, 'reception'::text, 'professional'::text]));
CREATE POLICY "payment_method_fees_manage" ON public."payment_method_fees" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "payment_method_fees_read" ON public."payment_method_fees" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text, 'reception'::text, 'professional'::text]));
CREATE POLICY "payment_methods_manage" ON public."payment_methods" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "payment_methods_read" ON public."payment_methods" FOR SELECT TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text, 'reception'::text, 'professional'::text]));
CREATE POLICY "professional_commissions_admin_finance" ON public."professional_commissions" FOR ALL TO authenticated USING (finance_has_role(ARRAY['admin'::text, 'finance'::text])) WITH CHECK (finance_has_role(ARRAY['admin'::text, 'finance'::text]));
CREATE POLICY "professional_commissions_own" ON public."professional_commissions" FOR SELECT TO authenticated USING ((finance_has_role(ARRAY['professional'::text]) AND (professional_id = ( SELECT fa.professional_id
   FROM financial_access fa
  WHERE ((fa.user_id = auth.uid()) AND (fa.role = 'professional'::text) AND (fa.is_active = true))
 LIMIT 1))));

ALTER TABLE cost_centers ADD COLUMN code text,ADD COLUMN is_active boolean;
CREATE TABLE service_cost_centers(service_id uuid,cost_center_id uuid);
CREATE TABLE appointments(id uuid PRIMARY KEY,client_id uuid,professional_id uuid,service_id uuid,patient_name text,status text,custom_price numeric,service_price_snapshot numeric,cost_center_code text,professional_name_snapshot text,payment_received boolean,payment_method_code text,installments integer,discount_type text,discount_value numeric,receivable_due_date date,manual_commission_amount numeric,manual_commission_reason text,attended_at timestamptz,status_updated_at timestamptz);
CREATE TABLE appointment_services(appointment_id uuid,session_count integer);
CREATE TABLE appointment_sessions(appointment_id uuid,status text);
CREATE UNIQUE INDEX ON accounts_receivable(appointment_id) WHERE appointment_id IS NOT NULL AND status <> 'cancelled';
CREATE OR REPLACE FUNCTION public.appointment_has_package_sessions(_appointment_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select coalesce(
    exists(
      select 1
      from public.appointment_services aps
      where aps.appointment_id = _appointment_id
        and coalesce(aps.session_count, 1) > 1
    )
    or (
      not exists(
        select 1 from public.appointment_services aps where aps.appointment_id = _appointment_id
      )
      and (select count(*) from public.appointment_sessions ps where ps.appointment_id = _appointment_id) > 1
    ),
    false
  );
$function$
;
CREATE OR REPLACE FUNCTION public.register_attended_financial_entry(_appointment_id uuid, _client_id uuid, _professional_id uuid, _service_id uuid, _patient_name text, _professional_name text, _service_name text, _original_amount numeric, _payment_method_code text, _installments integer DEFAULT 1, _discount_type text DEFAULT NULL::text, _discount_value numeric DEFAULT 0, _cost_center_code text DEFAULT NULL::text, _manual_commission_amount numeric DEFAULT NULL::numeric, _manual_commission_reason text DEFAULT NULL::text, _occurred_at timestamp with time zone DEFAULT now(), _received boolean DEFAULT true)
 RETURNS financial_entries
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  e public.financial_entries%rowtype;
  method_id uuid;
  center_id uuid;
  discount_amount numeric := 0;
  charged numeric;
  fee numeric := 0;
  net numeric;
  c record;
  commission_value numeric := 0;
  commission_kind text;
  commission_base text;
  commission_percentage numeric;
  commission_fixed numeric;
  manual_override boolean := false;
  session_id uuid;
  a public.appointments%rowtype;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then
    raise exception 'Acesso financeiro insuficiente.';
  end if;
  if _appointment_id is null then raise exception 'appointment_id é obrigatório'; end if;
  if _professional_id is null then raise exception 'professional_id é obrigatório'; end if;
  if _original_amount is null or _original_amount < 0 then raise exception 'Valor original inválido'; end if;
  if coalesce(_installments,1) < 1 then raise exception 'Parcelas inválidas'; end if;

  select * into a from public.appointments where id = _appointment_id;
  if not found then raise exception 'Atendimento não encontrado.'; end if;
  if a.status <> 'atendido' and not (
    a.status = 'confirmado'
    and (select count(*) from public.appointment_sessions ps where ps.appointment_id = a.id) > 1
  ) then
    raise exception 'O atendimento precisa estar atendido ou ser um pacote confirmado.';
  end if;
  if a.professional_id is distinct from _professional_id then
    raise exception 'Profissional financeiro divergente do atendimento.';
  end if;

  select * into e
  from public.financial_entries
  where appointment_id = _appointment_id
    and status <> 'cancelled'
  order by created_at desc
  limit 1;
  if found then return e; end if;

  if _cost_center_code is not null then
    select id into center_id
    from public.cost_centers
    where code = _cost_center_code and is_active = true
    limit 1;
  end if;
  if center_id is null and _service_id is not null then
    select scc.cost_center_id into center_id
    from public.service_cost_centers scc
    join public.cost_centers cc on cc.id = scc.cost_center_id
    where scc.service_id = _service_id and cc.is_active = true
    limit 1;
  end if;

  if _discount_type is null then
    discount_amount := 0;
  elsif _discount_type = 'percent' then
    if coalesce(_discount_value,0) < 0 or _discount_value > 100 then
      raise exception 'Percentual de desconto inválido';
    end if;
    discount_amount := round(_original_amount * _discount_value / 100.0, 2);
  elsif _discount_type = 'amount' then
    discount_amount := round(coalesce(_discount_value,0),2);
  else
    raise exception 'Tipo de desconto inválido';
  end if;

  if discount_amount < 0 or discount_amount > _original_amount then
    raise exception 'Desconto inválido';
  end if;

  charged := round(_original_amount - discount_amount, 2);

  if _received and charged > 0 then
    select id into method_id
    from public.payment_methods
    where code = _payment_method_code and is_active = true
    limit 1;
    if method_id is null then
      raise exception 'Forma de pagamento não encontrada: %', coalesce(_payment_method_code,'(não informada)');
    end if;

    select cs.id into session_id
    from public.cash_sessions cs
    where cs.business_date = (_occurred_at at time zone 'America/Fortaleza')::date
      and cs.status = 'open'
    order by cs.opened_at desc
    limit 1;
    if session_id is null then
      raise exception 'Abra o caixa do dia antes de finalizar um atendimento recebido.';
    end if;

    fee := coalesce(public.calculate_payment_fee(
      method_id,
      charged,
      _installments,
      (_occurred_at at time zone 'America/Fortaleza')::date
    ),0);
  else
    method_id := null;
    session_id := null;
    fee := 0;
  end if;

  if fee > charged then raise exception 'Taxa maior que o valor recebido'; end if;
  net := round(charged - fee, 2);

  insert into public.financial_entries(
    appointment_id,client_id,professional_id,service_id,
    patient_name_snapshot,professional_name_snapshot,service_name_snapshot,
    occurred_at,original_amount,discount_type,discount_value,discount_amount,
    charged_amount,card_fee_amount,net_amount,payment_method_id,installments,
    cost_center_id,status,received_at,source,discount_applied_by,created_by
  ) values (
    _appointment_id,_client_id,_professional_id,_service_id,
    nullif(trim(_patient_name),''),nullif(trim(_professional_name),''),nullif(trim(_service_name),''),
    _occurred_at,round(_original_amount,2),_discount_type,coalesce(_discount_value,0),discount_amount,
    charged,fee,net,method_id,_installments,center_id,
    case when _received then 'received' else 'pending' end,
    case when _received then _occurred_at else null end,
    'appointment',case when discount_amount > 0 then auth.uid() else null end,auth.uid()
  ) returning * into e;

  if charged = 0 then
    commission_value := 0;
    commission_kind := 'manual';
    commission_base := 'manual';
    commission_percentage := null;
    commission_fixed := null;
    manual_override := false;
  elsif _manual_commission_amount is not null then
    if _manual_commission_amount < 0 or _manual_commission_amount > net then
      raise exception 'Comissão manual inválida';
    end if;
    if nullif(trim(_manual_commission_reason),'') is null then
      raise exception 'Informe o motivo do ajuste manual da comissão';
    end if;
    commission_value := round(_manual_commission_amount,2);
    commission_kind := 'manual';
    commission_base := 'manual';
    manual_override := true;
  else
    select * into c
    from public.calculate_professional_commission(
      _professional_id,
      _original_amount,
      charged,
      net,
      (_occurred_at at time zone 'America/Fortaleza')::date
    ) limit 1;

    if found then
      commission_value := round(coalesce(c.commission_amount,0),2);
      commission_kind := c.commission_type;
      commission_base := c.calculation_base;
      commission_percentage := c.percentage;
      commission_fixed := c.fixed_amount;
    else
      commission_value := 0;
      commission_kind := 'manual';
      commission_base := 'manual';
    end if;
  end if;

  if commission_value > net then raise exception 'Comissão calculada maior que o valor líquido'; end if;

  insert into public.professional_commissions(
    financial_entry_id,professional_id,commission_type,calculation_base,
    base_amount,percentage,fixed_amount,commission_amount,clinic_amount,
    is_manual_override,override_reason,created_by
  ) values (
    e.id,_professional_id,commission_kind,commission_base,
    case commission_base
      when 'original' then round(_original_amount,2)
      when 'after_discount' then charged
      when 'net_after_fees' then net
      else net
    end,
    commission_percentage,commission_fixed,commission_value,
    round(net - commission_value,2),manual_override,
    case when manual_override then nullif(trim(_manual_commission_reason),'') else null end,
    auth.uid()
  );

  if _received and charged > 0 then
    insert into public.cash_movements(
      cash_session_id,movement_type,payment_method_id,financial_entry_id,
      amount,description,occurred_at,created_by
    ) values (
      session_id,'income',method_id,e.id,charged,'Atendimento finalizado',_occurred_at,auth.uid()
    );
  end if;

  return e;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.set_payment_method_fee(_payment_method_code text, _fee_percent numeric, _fixed_fee numeric DEFAULT 0, _installments_min integer DEFAULT 1, _installments_max integer DEFAULT 1, _effective_from date DEFAULT ((now() AT TIME ZONE 'America/Fortaleza'::text))::date)
 RETURNS payment_method_fees
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare _method_id uuid; _fee public.payment_method_fees%rowtype; begin if not public.finance_has_role(array['admin','finance']) then raise exception 'Acesso financeiro insuficiente.'; end if; if _fee_percent<0 or _fixed_fee<0 then raise exception 'Taxa inválida.'; end if; if _installments_min<1 or _installments_max<_installments_min then raise exception 'Faixa de parcelas inválida.'; end if; select pm.id into _method_id from public.payment_methods pm where pm.code=_payment_method_code and pm.is_active=true limit 1; if _method_id is null then raise exception 'Forma de pagamento não encontrada.'; end if; if exists(select 1 from public.payment_method_fees f where f.payment_method_id=_method_id and f.is_active=true and f.effective_from>=_effective_from and f.effective_from<>_effective_from and int4range(f.installments_min,f.installments_max,'[]')&&int4range(_installments_min,_installments_max,'[]')) then raise exception 'Já existe uma taxa futura conflitante para esta faixa de parcelas.'; end if; update public.payment_method_fees f set effective_to=_effective_from-1,updated_at=now() where f.payment_method_id=_method_id and f.is_active=true and f.effective_from<_effective_from and (f.effective_to is null or f.effective_to>=_effective_from) and int4range(f.installments_min,f.installments_max,'[]')&&int4range(_installments_min,_installments_max,'[]'); update public.payment_method_fees f set is_active=false,updated_at=now() where f.payment_method_id=_method_id and f.is_active=true and f.effective_from=_effective_from and int4range(f.installments_min,f.installments_max,'[]')&&int4range(_installments_min,_installments_max,'[]'); insert into public.payment_method_fees(payment_method_id,fee_percent,fixed_fee,installments_min,installments_max,effective_from,is_active,created_by) values(_method_id,round(_fee_percent,4),round(_fixed_fee,2),_installments_min,_installments_max,_effective_from,true,auth.uid()) returning * into _fee; return _fee; end; $function$
;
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
$function$
;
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
  update public.appointments ap set custom_price=v_amount,professional_name_snapshot=v_professional_name,payment_received=true,payment_method_code='mixed',installments=1,discount_type=nullif(trim(_discount_type),''),discount_value=coalesce(_discount_value,0),receivable_due_date=null,manual_commission_amount=_manual_commission_amount,manual_commission_reason=case when _manual_commission_amount is null then null else nullif(trim(_manual_commission_reason),'') end,status=case when (select count(*) from public.appointment_sessions ps where ps.appointment_id=_appointment_id)>1 and exists(select 1 from public.appointment_sessions ps where ps.appointment_id=_appointment_id and ps.status='pending') then 'confirmado' else 'atendido' end,attended_at=case when (select count(*) from public.appointment_sessions ps where ps.appointment_id=_appointment_id)>1 and exists(select 1 from public.appointment_sessions ps where ps.appointment_id=_appointment_id and ps.status='pending') then ap.attended_at else v_now end,status_updated_at=v_now where ap.id=_appointment_id returning * into a;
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
$function$
;
INSERT INTO payment_methods(code,name,is_card,is_cash,is_active,sort_order) VALUES ('pix','Pix fictício',false,false,true,2),('mixed','Misto fictício',false,false,true,3);
INSERT INTO professionals(id,name) VALUES('00000000-0000-4000-8000-000000000051','Profissional fictícia');
INSERT INTO categories(id) VALUES('fixture');
INSERT INTO services(id,slug,name,category_id,price) VALUES('00000000-0000-4000-8000-000000000052','fixture','Serviço fictício','fixture',100);
INSERT INTO appointments(id,client_id,professional_id,service_id,patient_name,status)
SELECT ('00000000-0000-4000-8000-00000000005'||n)::uuid,'00000000-0000-4000-8000-000000000010','00000000-0000-4000-8000-000000000051','00000000-0000-4000-8000-000000000052','Paciente fictícia','confirmado' FROM generate_series(3,5) n;


ALTER TABLE cost_centers ADD COLUMN name text;
CREATE TABLE expense_categories(id uuid PRIMARY KEY,name text);
ALTER TABLE financial_expenses ADD COLUMN expense_date date,ADD COLUMN description text,ADD COLUMN amount numeric,ADD COLUMN paid boolean,ADD COLUMN paid_at timestamptz,ADD COLUMN account_payable_id uuid,ADD COLUMN category_id uuid,ADD COLUMN cost_center_id uuid,ADD COLUMN payment_method_id uuid,ADD COLUMN notes text;
CREATE TABLE accounts_payable(amount numeric,status text,due_date date);
CREATE TABLE cash_session_corrections(id uuid,cash_session_id uuid,corrected_counted_cash numeric,corrected_note text,corrected_opening_cash numeric,reason text,created_by uuid,created_at timestamptz,actor_label text);
CREATE VIEW public.accounts_receivable_with_status WITH (security_invoker=true) AS  SELECT id,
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
        END AS alert_status
   FROM accounts_receivable ar;
CREATE VIEW public.financial_cash_report WITH (security_invoker=true) AS  WITH movement_totals AS (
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
                END), (0)::numeric), 2))::numeric(12,2) AS total_cash_expenses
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
    (COALESCE(mt.total_debit, cs.total_debit, (0)::numeric) + COALESCE(mt.total_credit, cs.total_credit, (0)::numeric)) AS total_card,
    COALESCE(mt.total_received, ((((COALESCE(cs.total_cash, (0)::numeric) + COALESCE(cs.total_pix, (0)::numeric)) + COALESCE(cs.total_debit, (0)::numeric)) + COALESCE(cs.total_credit, (0)::numeric)) + COALESCE(cs.total_link, (0)::numeric)), (0)::numeric) AS total_received,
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
    c.actor_label AS correction_actor_label
   FROM ((cash_sessions cs
     LEFT JOIN movement_totals mt ON ((mt.cash_session_id = cs.id)))
     LEFT JOIN latest_correction c ON ((c.cash_session_id = cs.id)));
CREATE VIEW public.financial_report_entries WITH (security_invoker=true) AS  SELECT fe.id AS entry_id,
    fe.appointment_id,
    ((
        CASE
            WHEN (fe.status = 'received'::text) THEN COALESCE(fe.received_at, fe.occurred_at)
            ELSE fe.occurred_at
        END AT TIME ZONE 'America/Fortaleza'::text))::date AS business_date,
    fe.occurred_at,
    fe.received_at,
    fe.client_id,
    fe.patient_name_snapshot,
    fe.professional_id,
    fe.professional_name_snapshot,
    fe.service_id,
    fe.service_name_snapshot,
    fe.original_amount,
    fe.discount_type,
    fe.discount_value,
    fe.discount_amount,
    fe.charged_amount,
    fe.card_fee_amount,
    fe.net_amount,
    fe.installments,
    fe.status,
    fe.source,
    pm.id AS payment_method_id,
    pm.code AS payment_method_code,
    pm.name AS payment_method_name,
    cc.id AS cost_center_id,
    cc.code AS cost_center_code,
    cc.name AS cost_center_name,
    pc.id AS commission_id,
    pc.commission_type,
    pc.calculation_base,
    pc.commission_amount,
    pc.clinic_amount,
    pc.status AS commission_status,
    pc.is_manual_override,
    pc.override_reason
   FROM (((financial_entries fe
     LEFT JOIN payment_methods pm ON ((pm.id = fe.payment_method_id)))
     LEFT JOIN cost_centers cc ON ((cc.id = fe.cost_center_id)))
     LEFT JOIN professional_commissions pc ON (((pc.financial_entry_id = fe.id) AND (pc.status <> 'cancelled'::text))));
CREATE VIEW public.financial_report_expenses WITH (security_invoker=true) AS  SELECT fx.id AS expense_id,
    fx.expense_date,
    fx.description,
    fx.amount,
    fx.paid,
    fx.paid_at,
    fx.account_payable_id,
    ec.id AS category_id,
    ec.name AS category_name,
    cc.id AS cost_center_id,
    cc.code AS cost_center_code,
    cc.name AS cost_center_name,
    pm.id AS payment_method_id,
    pm.code AS payment_method_code,
    pm.name AS payment_method_name,
    fx.notes
   FROM (((financial_expenses fx
     LEFT JOIN expense_categories ec ON ((ec.id = fx.category_id)))
     LEFT JOIN cost_centers cc ON ((cc.id = fx.cost_center_id)))
     LEFT JOIN payment_methods pm ON ((pm.id = fx.payment_method_id)));
CREATE OR REPLACE FUNCTION public.get_financial_dashboard(_from date DEFAULT (date_trunc('month'::text, (now() AT TIME ZONE 'America/Fortaleza'::text)))::date, _to date DEFAULT ((now() AT TIME ZONE 'America/Fortaleza'::text))::date)
 RETURNS TABLE(metric text, value numeric)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
declare
  _today date := (now() at time zone 'America/Fortaleza')::date;
  _month_start date := date_trunc('month', (now() at time zone 'America/Fortaleza'))::date;
begin
  if not public.finance_has_role(array['admin','finance']) then
    raise exception 'Acesso financeiro insuficiente.';
  end if;

  return query
  with range_entries as (
    select *
    from public.financial_entries fe
    where fe.status = 'received'
      and (COALESCE(fe.received_at, fe.occurred_at) AT TIME ZONE 'America/Fortaleza')::date between _from and _to
  ),
  range_expenses as (
    select fx.*, ec.name as category_name
    from public.financial_expenses fx
    left join public.expense_categories ec on ec.id = fx.category_id
    where fx.paid = true
      and fx.expense_date between _from and _to
  ),
  range_commissions as (
    select pc.*
    from public.professional_commissions pc
    join range_entries re on re.id = pc.financial_entry_id
    where pc.status <> 'cancelled'
  ),
  today_entries as (
    select *
    from public.financial_entries fe
    where fe.status = 'received'
      and (COALESCE(fe.received_at, fe.occurred_at) AT TIME ZONE 'America/Fortaleza')::date = _today
  ),
  month_entries as (
    select *
    from public.financial_entries fe
    where fe.status = 'received'
      and (COALESCE(fe.received_at, fe.occurred_at) AT TIME ZONE 'America/Fortaleza')::date between _month_start and _today
  )
  select 'revenue'::text, coalesce((select sum(charged_amount) from range_entries),0)::numeric
  union all select 'received', coalesce((select sum(charged_amount) from range_entries),0)::numeric
  union all select 'revenue_today', coalesce((select sum(charged_amount) from today_entries),0)::numeric
  union all select 'revenue_month', coalesce((select sum(charged_amount) from month_entries),0)::numeric
  union all select 'net_revenue', coalesce((select sum(net_amount) from range_entries),0)::numeric
  union all select 'expenses', coalesce((select sum(amount) from range_expenses),0)::numeric
  union all select 'commissions', coalesce((select sum(commission_amount) from range_commissions),0)::numeric
  union all select 'clinic_result',
    (coalesce((select sum(net_amount) from range_entries),0) - coalesce((select sum(amount) from range_expenses),0))::numeric
  union all select 'available_balance',
    (coalesce((select sum(fe.net_amount) from public.financial_entries fe
                where fe.status = 'received'
                  and (COALESCE(fe.received_at, fe.occurred_at) AT TIME ZONE 'America/Fortaleza')::date <= _to),0)
     - coalesce((select sum(fx.amount) from public.financial_expenses fx
                where fx.paid = true and fx.expense_date <= _to),0))::numeric
  union all select 'payable_pending', coalesce((select sum(amount) from public.accounts_payable where status='pending' and due_date>=_today),0)::numeric
  union all select 'payable_overdue', coalesce((select sum(amount) from public.accounts_payable where status='pending' and due_date<_today),0)::numeric
  union all select 'payable_due_soon', coalesce((select sum(amount) from public.accounts_payable where status='pending' and due_date between _today and _today+3),0)::numeric
  union all select 'receivable_pending', coalesce((select sum(original_amount-amount_received) from public.accounts_receivable where status='pending'),0)::numeric
  union all select 'receivable_overdue', coalesce((select sum(original_amount-amount_received) from public.accounts_receivable where status='pending' and due_date<_today),0)::numeric
  union all select 'receivable_due_soon', coalesce((select sum(original_amount-amount_received) from public.accounts_receivable where status='pending' and due_date between _today and _today+3),0)::numeric;
end;
$function$
;
GRANT SELECT ON financial_report_entries,financial_cash_report,accounts_receivable_with_status,financial_expenses,accounts_payable,expense_categories,cash_session_corrections,cost_centers TO authenticated;

-- Auditable, read-only explanation of cash totals, including split payments.
-- Only existing finance operators can inspect a session. No historical data changes.
CREATE OR REPLACE FUNCTION public.get_cash_session_reconciliation(_session_id uuid)
RETURNS TABLE (
  movement_id uuid,
  movement_type text,
  amount numeric,
  occurred_at timestamptz,
  payment_method_code text,
  payment_method_name text,
  description text,
  patient_name text,
  service_name text,
  financial_source text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF auth.uid() IS NULL OR NOT public.finance_has_role(ARRAY['admin','finance','reception']) THEN
    RAISE EXCEPTION 'Acesso financeiro insuficiente.' USING errcode = '42501';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.cash_sessions cs WHERE cs.id = _session_id) THEN
    RAISE EXCEPTION 'Caixa não encontrado.' USING errcode = '22023';
  END IF;

  RETURN QUERY
  SELECT cm.id, cm.movement_type, cm.amount, cm.occurred_at,
         pm.code, pm.name, cm.description,
         fe.patient_name_snapshot, fe.service_name_snapshot, fe.source
    FROM public.cash_movements cm
    LEFT JOIN public.payment_methods pm ON pm.id = cm.payment_method_id
    LEFT JOIN public.financial_entries fe ON fe.id = cm.financial_entry_id
   WHERE cm.cash_session_id = _session_id
   ORDER BY cm.occurred_at DESC, cm.created_at DESC, cm.id DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_cash_session_reconciliation(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_cash_session_reconciliation(uuid) TO authenticated;

ALTER TABLE auth.users ADD COLUMN email text;

CREATE UNIQUE INDEX ON public.cash_movements(financial_entry_id) WHERE financial_entry_id IS NOT NULL;
CREATE OR REPLACE FUNCTION public.receive_account_receivable(_receivable_id uuid, _payment_method_code text, _received_at timestamp with time zone DEFAULT now())
 RETURNS accounts_receivable
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  _ar public.accounts_receivable%rowtype;
  _entry public.financial_entries%rowtype;
  _method_id uuid;
  _fee numeric:=0;
  _net numeric:=0;
  _session_id uuid;
  _commission public.professional_commissions%rowtype;
  _calc record;
  _entry_found boolean:=false;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then
    raise exception 'Acesso financeiro insuficiente.';
  end if;

  select * into _ar from public.accounts_receivable ar where ar.id=_receivable_id for update;
  if not found then raise exception 'Conta a receber não encontrada.'; end if;
  if _ar.status<>'pending' then raise exception 'A conta a receber já foi processada.'; end if;

  select pm.id into _method_id from public.payment_methods pm
    where pm.code=_payment_method_code and pm.is_active=true limit 1;
  if _method_id is null then raise exception 'Forma de pagamento inválida.'; end if;

  if _ar.appointment_id is not null then
    select * into _entry from public.financial_entries fe
      where fe.appointment_id=_ar.appointment_id and fe.status<>'cancelled'
      order by fe.created_at desc limit 1 for update;
    _entry_found := found;
  elsif _ar.room_reservation_id is not null then
    select * into _entry from public.financial_entries fe
      where fe.room_reservation_id=_ar.room_reservation_id and fe.status<>'cancelled'
      order by fe.created_at desc limit 1 for update;
    _entry_found := found;
  end if;

  if _entry_found then
    _fee:=coalesce(public.calculate_payment_fee(_method_id,_entry.charged_amount,_entry.installments,(_received_at at time zone 'America/Fortaleza')::date),0);
    if _fee>_entry.charged_amount then raise exception 'Taxa maior que o valor recebido.'; end if;
    _net:=round(_entry.charged_amount-_fee,2);

    update public.financial_entries
      set payment_method_id=_method_id,card_fee_amount=_fee,net_amount=_net,status='received',received_at=_received_at,updated_at=now()
      where id=_entry.id returning * into _entry;

    select * into _commission from public.professional_commissions pc
      where pc.financial_entry_id=_entry.id limit 1 for update;
    if found then
      if _commission.is_manual_override then
        if _commission.commission_amount>_net then raise exception 'A comissão manual é maior que o valor líquido recebido.'; end if;
        update public.professional_commissions
          set clinic_amount=round(_net-commission_amount,2),updated_at=now()
          where id=_commission.id;
      elsif _entry.professional_id is not null then
        select * into _calc from public.calculate_professional_commission(
          _entry.professional_id,_entry.original_amount,_entry.charged_amount,_net,
          (_entry.occurred_at at time zone 'America/Fortaleza')::date
        ) limit 1;
        if found then
          if _calc.commission_amount>_net then raise exception 'Comissão calculada maior que o valor líquido recebido.'; end if;
          update public.professional_commissions
            set commission_type=_calc.commission_type,calculation_base=_calc.calculation_base,
                base_amount=_calc.base_amount,percentage=_calc.percentage,fixed_amount=_calc.fixed_amount,
                commission_amount=_calc.commission_amount,clinic_amount=round(_net-_calc.commission_amount,2),updated_at=now()
            where id=_commission.id;
        else
          update public.professional_commissions set commission_amount=0,clinic_amount=_net,updated_at=now()
            where id=_commission.id;
        end if;
      end if;
    end if;

    select cs.id into _session_id from public.cash_sessions cs
      where cs.business_date=(_received_at at time zone 'America/Fortaleza')::date and cs.status='open'
      order by cs.opened_at desc limit 1;
    if _session_id is not null then
      insert into public.cash_movements(
        cash_session_id,movement_type,payment_method_id,financial_entry_id,amount,description,occurred_at,created_by
      ) values (
        _session_id,'income',_method_id,_entry.id,_entry.charged_amount,'Recebimento de conta a receber',_received_at,auth.uid()
      ) on conflict(financial_entry_id) where financial_entry_id is not null do nothing;
    end if;
  else
    _fee:=coalesce(public.calculate_payment_fee(_method_id,_ar.original_amount,_ar.installments,(_received_at at time zone 'America/Fortaleza')::date),0);
    _net:=round(_ar.original_amount-_fee,2);
    insert into public.financial_entries(
      appointment_id,room_reservation_id,client_id,service_id,patient_name_snapshot,professional_name_snapshot,
      service_name_snapshot,occurred_at,original_amount,discount_amount,charged_amount,card_fee_amount,net_amount,
      payment_method_id,installments,status,received_at,source,created_by,notes
    ) values (
      _ar.appointment_id,_ar.room_reservation_id,_ar.client_id,_ar.service_id,_ar.client_name_snapshot,
      case when _ar.room_reservation_id is not null then 'Locação de sala' else null end,
      _ar.service_name_snapshot,_received_at,_ar.original_amount,0,_ar.original_amount,_fee,_net,
      _method_id,_ar.installments,'received',_received_at,
      case when _ar.room_reservation_id is not null then 'room_reservation' else 'accounts_receivable' end,
      auth.uid(),'Recebimento de conta a receber.'
    ) returning * into _entry;
  end if;

  update public.accounts_receivable
    set amount_received=original_amount,status='paid',payment_method_id=_method_id,paid_at=_received_at,updated_at=now()
    where id=_ar.id returning * into _ar;

  if _ar.room_reservation_id is not null then
    update public.room_reservations
      set payment_received=true,payment_method_code=_payment_method_code,updated_at=now()
      where id=_ar.room_reservation_id;
  end if;

  insert into public.financial_audit_log(entity_type,entity_id,action,actor_id,new_data,metadata)
    values('accounts_receivable',_ar.id,'pay',auth.uid(),to_jsonb(_ar),jsonb_build_object('payment_method_code',_payment_method_code));
  return _ar;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.reverse_account_receivable_payment(_receivable_id uuid)
 RETURNS accounts_receivable
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  _ar public.accounts_receivable%rowtype;
  _old_ar public.accounts_receivable%rowtype;
  _entry public.financial_entries%rowtype;
  _commission public.professional_commissions%rowtype;
  _calc record;
  _has_paid_commission boolean := false;
  _in_settlement boolean := false;
begin
  if not public.finance_has_role(array['admin','finance','reception']) then
    raise exception 'Acesso financeiro insuficiente.';
  end if;

  select * into _ar
  from public.accounts_receivable ar
  where ar.id = _receivable_id
  for update;
  if not found then raise exception 'Conta a receber não encontrada.'; end if;
  if _ar.status <> 'paid' then raise exception 'Somente contas já recebidas podem ter a baixa revertida.'; end if;
  _old_ar := _ar;

  if _ar.appointment_id is not null then
    select * into _entry
    from public.financial_entries fe
    where fe.appointment_id = _ar.appointment_id and fe.status <> 'cancelled'
    order by fe.created_at desc limit 1 for update;
  elsif _ar.room_reservation_id is not null then
    select * into _entry
    from public.financial_entries fe
    where fe.room_reservation_id = _ar.room_reservation_id and fe.status <> 'cancelled'
    order by fe.created_at desc limit 1 for update;
  else
    select * into _entry
    from public.financial_entries fe
    where fe.source = 'accounts_receivable'
      and fe.client_id is not distinct from _ar.client_id
      and fe.service_id is not distinct from _ar.service_id
      and fe.patient_name_snapshot is not distinct from _ar.client_name_snapshot
      and fe.charged_amount = _ar.original_amount
      and fe.status = 'received'
      and fe.received_at = _ar.paid_at
    order by fe.created_at desc limit 1 for update;
  end if;

  if _entry.id is not null then
    select * into _commission
    from public.professional_commissions pc
    where pc.financial_entry_id = _entry.id and pc.status <> 'cancelled'
    limit 1 for update;

    if found then
      select exists(
        select 1 from public.professional_commission_payments p
        where p.commission_id = _commission.id
      ) into _has_paid_commission;
      select exists(
        select 1 from public.professional_settlement_items si
        where si.commission_id = _commission.id
      ) into _in_settlement;
      if _has_paid_commission or coalesce(_commission.paid_amount,0) > 0 then
        raise exception 'A comissão desta entrada já possui pagamento. Reverta a comissão antes da conta a receber.';
      end if;
      if _in_settlement then
        raise exception 'A comissão desta entrada faz parte de um fechamento. Remova-a do fechamento antes de reverter a conta.';
      end if;
    end if;

    delete from public.cash_movements where financial_entry_id = _entry.id;

    if _ar.appointment_id is null and _ar.room_reservation_id is null and _entry.source = 'accounts_receivable' then
      delete from public.financial_entries where id = _entry.id;
    else
      update public.financial_entries
      set payment_method_id = null,
          card_fee_amount = 0,
          net_amount = charged_amount,
          status = 'pending',
          received_at = null,
          updated_at = now()
      where id = _entry.id
      returning * into _entry;

      if _commission.id is not null then
        if _commission.is_manual_override then
          if _commission.commission_amount > _entry.net_amount then
            raise exception 'A comissão manual é maior que o valor pendente.';
          end if;
          update public.professional_commissions
          set clinic_amount = round(_entry.net_amount - commission_amount,2), updated_at = now()
          where id = _commission.id;
        elsif _entry.professional_id is not null then
          select * into _calc
          from public.calculate_professional_commission(
            _entry.professional_id,_entry.original_amount,_entry.charged_amount,_entry.net_amount,
            (_entry.occurred_at at time zone 'America/Fortaleza')::date
          ) limit 1;
          if found then
            update public.professional_commissions
            set commission_type=_calc.commission_type,
                calculation_base=_calc.calculation_base,
                base_amount=_calc.base_amount,
                percentage=_calc.percentage,
                fixed_amount=_calc.fixed_amount,
                commission_amount=_calc.commission_amount,
                clinic_amount=round(_entry.net_amount-_calc.commission_amount,2),
                updated_at=now()
            where id=_commission.id;
          else
            update public.professional_commissions
            set commission_amount=0, clinic_amount=_entry.net_amount, updated_at=now()
            where id=_commission.id;
          end if;
        end if;
      end if;
    end if;
  end if;

  update public.accounts_receivable
  set amount_received = 0,
      status = 'pending',
      payment_method_id = null,
      paid_at = null,
      updated_at = now()
  where id = _ar.id
  returning * into _ar;

  if _ar.room_reservation_id is not null then
    update public.room_reservations
    set payment_received=false, payment_method_code=null, updated_at=now()
    where id=_ar.room_reservation_id;
  end if;

  insert into public.financial_audit_log(entity_type,entity_id,action,actor_id,old_data,new_data,metadata)
  values('accounts_receivable',_ar.id,'update',auth.uid(),to_jsonb(_old_ar),to_jsonb(_ar),jsonb_build_object('reason','reverse_payment'));

  return _ar;
end;
$function$
;
CREATE OR REPLACE VIEW public.financial_report_ledger WITH (security_invoker=true) AS
 SELECT 'entry'::text AS record_type,
    fe.id AS record_id,
    ((CASE WHEN fe.status = 'received'::text THEN COALESCE(fe.received_at, fe.occurred_at) ELSE fe.occurred_at END) AT TIME ZONE 'America/Fortaleza'::text)::date AS business_date,
    fe.professional_id,
    fe.professional_name_snapshot,
    fe.service_id,
    fe.service_name_snapshot,
    fe.payment_method_id,
    pm.name AS payment_method_name,
    NULL::uuid AS category_id,
    NULL::text AS category_name,
    fe.cost_center_id,
    cc.name AS cost_center_name,
    fe.status,
    fe.charged_amount AS gross_amount,
    fe.card_fee_amount AS fee_amount,
    fe.net_amount,
    COALESCE(pc.commission_amount, 0::numeric) AS commission_amount,
    COALESCE(pc.clinic_amount, fe.net_amount)::numeric AS clinic_amount,
    0::numeric AS expense_amount,
    fe.net_amount::numeric AS result_amount
   FROM financial_entries fe
     LEFT JOIN payment_methods pm ON pm.id = fe.payment_method_id
     LEFT JOIN cost_centers cc ON cc.id = fe.cost_center_id
     LEFT JOIN professional_commissions pc ON pc.financial_entry_id = fe.id AND pc.status <> 'cancelled'::text
  WHERE fe.status <> 'cancelled'::text
UNION ALL
 SELECT 'expense'::text AS record_type,
    fx.id AS record_id,
    fx.expense_date AS business_date,
    NULL::uuid AS professional_id,
    NULL::text AS professional_name_snapshot,
    NULL::uuid AS service_id,
    NULL::text AS service_name_snapshot,
    fx.payment_method_id,
    pm.name AS payment_method_name,
    fx.category_id,
    ec.name AS category_name,
    fx.cost_center_id,
    cc.name AS cost_center_name,
        CASE
            WHEN fx.paid THEN 'paid'::text
            ELSE 'pending'::text
        END AS status,
    0::numeric AS gross_amount,
    0::numeric AS fee_amount,
    0::numeric AS net_amount,
    0::numeric AS commission_amount,
    0::numeric AS clinic_amount,
    fx.amount AS expense_amount,
    - fx.amount::numeric AS result_amount
   FROM financial_expenses fx
     LEFT JOIN payment_methods pm ON pm.id = fx.payment_method_id
     LEFT JOIN expense_categories ec ON ec.id = fx.category_id
     LEFT JOIN cost_centers cc ON cc.id = fx.cost_center_id;;


GRANT SELECT ON public.financial_report_ledger TO authenticated;
CREATE OR REPLACE FUNCTION public.get_financial_report_breakdowns(_from date, _to date, _professional_id uuid DEFAULT NULL::uuid, _service_id uuid DEFAULT NULL::uuid, _payment_method_id uuid DEFAULT NULL::uuid, _expense_category_id uuid DEFAULT NULL::uuid, _cost_center_id uuid DEFAULT NULL::uuid, _status text DEFAULT NULL::text)
 RETURNS TABLE(section text, report_key text, label text, quantity bigint, gross_amount numeric, fee_amount numeric, net_amount numeric, commission_amount numeric, clinic_amount numeric, expense_amount numeric, result_amount numeric)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
begin
  if not public.finance_has_role(array['admin','finance']) then
    raise exception 'Acesso financeiro insuficiente.';
  end if;
  if _from is null or _to is null or _from > _to then
    raise exception 'Período inválido.';
  end if;

  return query
  with filtered as (
    select l.*
    from public.financial_report_ledger l
    where l.business_date between _from and _to
      and (_professional_id is null or (l.record_type='entry' and l.professional_id=_professional_id))
      and (_service_id is null or (l.record_type='entry' and l.service_id=_service_id))
      and (_payment_method_id is null or l.payment_method_id=_payment_method_id)
      and (_expense_category_id is null or (l.record_type='expense' and l.category_id=_expense_category_id))
      and (_cost_center_id is null or l.cost_center_id=_cost_center_id)
      and (
        (_status is not null and l.status=_status)
        or (_status is null and ((l.record_type='entry' and l.status='received') or (l.record_type='expense' and l.status='paid')))
      )
  ),
  grouped as (
    select 'day'::text section, to_char(f.business_date,'YYYY-MM-DD') report_key, to_char(f.business_date,'DD/MM/YYYY') label,
      count(*)::bigint quantity, coalesce(sum(f.gross_amount),0)::numeric gross_amount, coalesce(sum(f.fee_amount),0)::numeric fee_amount,
      coalesce(sum(f.net_amount),0)::numeric net_amount, coalesce(sum(f.commission_amount),0)::numeric commission_amount,
      coalesce(sum(f.clinic_amount),0)::numeric clinic_amount, coalesce(sum(f.expense_amount),0)::numeric expense_amount,
      coalesce(sum(f.result_amount),0)::numeric result_amount
    from filtered f group by f.business_date
    union all
    select 'week', to_char(date_trunc('week',f.business_date)::date,'YYYY-MM-DD'), 'Semana de '||to_char(date_trunc('week',f.business_date)::date,'DD/MM/YYYY'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f group by date_trunc('week',f.business_date)::date
    union all
    select 'fortnight', to_char(date_trunc('month',f.business_date)::date,'YYYY-MM')||case when extract(day from f.business_date)<=15 then '-1' else '-2' end,
      case when extract(day from f.business_date)<=15 then '1ª quinzena de ' else '2ª quinzena de ' end||to_char(f.business_date,'MM/YYYY'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f
    group by date_trunc('month',f.business_date)::date, case when extract(day from f.business_date)<=15 then 1 else 2 end,
      to_char(f.business_date,'MM/YYYY'), extract(day from f.business_date)<=15
    union all
    select 'month', to_char(date_trunc('month',f.business_date)::date,'YYYY-MM'), to_char(f.business_date,'MM/YYYY'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f group by date_trunc('month',f.business_date)::date,to_char(f.business_date,'MM/YYYY')
    union all
    select 'professional', coalesce(f.professional_id::text,'sem-profissional'), coalesce(f.professional_name_snapshot,'Sem profissional'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, 0::numeric, coalesce(sum(f.net_amount),0)::numeric
    from filtered f where f.record_type='entry' group by f.professional_id,f.professional_name_snapshot
    union all
    select 'service', coalesce(f.service_id::text,'sem-servico'), coalesce(f.service_name_snapshot,'Sem serviço'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, 0::numeric, coalesce(sum(f.net_amount),0)::numeric
    from filtered f where f.record_type='entry' group by f.service_id,f.service_name_snapshot
    union all
    select 'payment_method', coalesce(f.payment_method_id::text,'sem-forma'), coalesce(f.payment_method_name,'Sem forma de pagamento'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f group by f.payment_method_id,f.payment_method_name
    union all
    select 'expense_category', coalesce(f.category_id::text,'sem-categoria'), coalesce(f.category_name,'Sem categoria'),
      count(*)::bigint, 0::numeric, 0::numeric, 0::numeric, 0::numeric, 0::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f where f.record_type='expense' group by f.category_id,f.category_name
    union all
    select 'cost_center', coalesce(f.cost_center_id::text,'sem-centro'), coalesce(f.cost_center_name,'Sem centro de custo'),
      count(*)::bigint, coalesce(sum(f.gross_amount),0)::numeric, coalesce(sum(f.fee_amount),0)::numeric, coalesce(sum(f.net_amount),0)::numeric,
      coalesce(sum(f.commission_amount),0)::numeric, coalesce(sum(f.clinic_amount),0)::numeric, coalesce(sum(f.expense_amount),0)::numeric,
      coalesce(sum(f.result_amount),0)::numeric
    from filtered f group by f.cost_center_id,f.cost_center_name
  )
  select g.section,g.report_key,g.label,g.quantity,g.gross_amount,g.fee_amount,g.net_amount,g.commission_amount,g.clinic_amount,g.expense_amount,g.result_amount
  from grouped g
  order by g.section,g.report_key;
end;
$function$
;

-- Reproduce the legacy guards omitted by the earlier isolated fixture.
ALTER TABLE public.appointments ADD COLUMN user_id uuid, ADD COLUMN patient_phone text,
  ADD COLUMN scheduled_date date DEFAULT current_date, ADD COLUMN scheduled_time time DEFAULT '12:00',
  ADD COLUMN updated_at timestamptz, ADD COLUMN payment_choice text, ADD COLUMN deposit_percent numeric,
  ADD COLUMN deposit_amount numeric, ADD COLUMN balance_amount numeric, ADD COLUMN user_hidden_at timestamptz;
CREATE TABLE public.appointment_professional_responses(appointment_id uuid,professional_id uuid,response text);
CREATE TABLE public.payments(appointment_id uuid,status text);
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('role',current_setting('role',true))
$$;
CREATE FUNCTION public.is_current_user_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT public.finance_has_role(ARRAY['admin'])
$$;
CREATE FUNCTION private.staff_can_manage_professional(uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
  SELECT EXISTS(SELECT 1 FROM public.financial_access fa WHERE fa.user_id=auth.uid() AND fa.is_active AND fa.role='professional' AND fa.professional_id=$1)
$$;
GRANT USAGE ON SCHEMA private TO authenticated,anon,service_role;
-- Intentionally grant direct updates only in the fixture to test the trigger.
GRANT SELECT,UPDATE ON public.appointments TO authenticated;
CREATE OR REPLACE FUNCTION public.link_appointment_client_by_contact()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_id uuid;
  v_count integer;
  v_phone text;
begin
  if new.client_id is not null then return new; end if;
  v_phone := regexp_replace(coalesce(new.patient_phone,''),'\\D','','g');
  if v_phone <> '' then
    select min(c.id), count(*) into v_id, v_count
    from public.clients c
    where c.is_active=true and regexp_replace(coalesce(c.whatsapp,''),'\\D','','g')=v_phone;
    if v_count=1 then new.client_id:=v_id; return new; end if;
  end if;
  if nullif(trim(coalesce(new.patient_name,'')),'') is not null then
    select min(c.id), count(*) into v_id, v_count
    from public.clients c
    where c.is_active=true and lower(trim(c.name))=lower(trim(new.patient_name));
    if v_count=1 then new.client_id:=v_id; end if;
  end if;
  return new;
end;
$function$;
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
CREATE TRIGGER appointments_link_client_by_contact BEFORE INSERT OR UPDATE OF patient_name,patient_phone,client_id ON public.appointments FOR EACH ROW EXECUTE FUNCTION public.link_appointment_client_by_contact();
CREATE TRIGGER guard_appointment_user_update BEFORE UPDATE ON public.appointments FOR EACH ROW EXECUTE FUNCTION public.guard_appointment_user_update();
