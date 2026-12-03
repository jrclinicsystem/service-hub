import { useQuery, useQueryClient } from "@tanstack/react-query";
import { CalendarClock, Plus } from "lucide-react";
import { useDeferredValue, useRef, useState, type FormEvent } from "react";
import { toast } from "sonner";

import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { supabase } from "@/integrations/supabase/client";
import { moneyCents, parsePaymentAmount, paymentBusinessDate } from "@/lib/finance-money";
import { feeAmounts, installmentSchedule, type InstallmentState } from "@/lib/recurring-card";

const PAGE_SIZE = 25;
const selectStyle = "h-10 w-full rounded-md border border-input bg-background px-3 text-sm";
const currency = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });
const money = (amount: number) => currency.format(amount);
const dateLabel = (date: string | null) => (date ? date.split("-").reverse().join("/") : "—");

const statuses = {
  upcoming: "A vencer",
  today: "Vence hoje",
  overdue: "Em atraso",
  refused: "Recusada",
  received: "Recebida",
  cancelled: "Cancelada",
};
type DisplayStatus = keyof typeof statuses;
type Option = { id: string; name: string };
type Installment = {
  id: string;
  contract_id: string;
  installment_number: number;
  installment_count: number;
  patient_name: string;
  description: string;
  due_date: string;
  original_due_date: string;
  gross_amount: number;
  fee_amount: number;
  net_amount: number;
  state: InstallmentState;
  display_status: DisplayStatus;
  refusal_reason: string | null;
  received_at: string | null;
  revision: number;
  notes: string;
};
type Overview = {
  rows: Installment[];
  count: number;
  pending: number;
  overdue: number;
  refused: number;
  net_received: number;
  next_due: string | null;
};
type Quote = { fee_version: string; percent: number; fixed: number };
type Lookups = { clients: Option[]; professionals: Option[]; services: Option[] };
type Routine =
  | "get_recurring_card_overview"
  | "recurring_card_lookups"
  | "recurring_card_fee_quote"
  | "create_recurring_card_contract"
  | "act_recurring_card_installment"
  | "cancel_recurring_card_future";

async function recurringRpc<T>(
  name: Routine,
  args: Record<string, string | number | boolean | null>,
) {
  const client = supabase as unknown as {
    rpc: (
      name: Routine,
      args: Record<string, unknown>,
    ) => PromiseLike<{ data: T; error: { message: string } | null }>;
  };
  const { data, error } = await client.rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
}

const actionLabels = {
  receive: "Confirmar recebimento",
  refuse: "Registrar recusa",
  retry: "Reagendar",
  edit: "Editar parcela",
  cancel: "Cancelar parcela",
  reverse: "Estornar recebimento",
  cancelFuture: "Cancelar próximas parcelas",
};
type Action = keyof typeof actionLabels;

export function FinanceRecurringCard() {
  const queryClient = useQueryClient();
  const [filters, setFilters] = useState({ query: "", status: "", from: "", to: "", page: 0 });
  const [creating, setCreating] = useState(false);
  const [selected, setSelected] = useState<{ row: Installment; action: Action }>();
  const name = useDeferredValue(filters.query);
  const invalidDates = Boolean(filters.from && filters.to && filters.from > filters.to);
  const overview = useQuery({
    queryKey: [
      "recurring-card-overview",
      name,
      filters.status,
      filters.from,
      filters.to,
      filters.page,
    ],
    queryFn: () =>
      recurringRpc<Overview>("get_recurring_card_overview", {
        _query: name,
        _status: filters.status || null,
        _from: filters.from || null,
        _to: filters.to || null,
        _page: filters.page,
      }),
    enabled: !invalidDates,
    retry: false,
  });

  async function refresh() {
    await Promise.all(
      [
        "recurring-card-overview",
        "finance-full-v2",
        "finance-reception-v2",
        "finance-professional-v2",
        "finance-completion-report",
        "finance-completion-lookups",
        "cash-session-reconciliation",
        "finance-commission-payments-grouped",
        "professional-own-commissions",
      ].map((key) => queryClient.invalidateQueries({ queryKey: [key] })),
    );
  }

  const data = overview.data;
  const updateFilter = (patch: Partial<typeof filters>) =>
    setFilters((current) => ({ ...current, page: 0, ...patch }));

  return (
    <section
      id="recorrencias"
      className="scroll-mt-40 space-y-4 rounded-3xl border border-border bg-card p-4 shadow-soft sm:p-6"
    >
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="flex items-center gap-3">
          <CalendarClock className="size-6 text-primary" aria-hidden />
          <h2 className="text-xl font-semibold">Cartão recorrente</h2>
        </div>
        <Button type="button" onClick={() => setCreating(true)}>
          <Plus className="mr-1 size-4" /> Nova recorrência
        </Button>
      </div>
      {data && (
        <dl className="grid grid-cols-2 gap-2 xl:grid-cols-5">
          {[
            ["Em aberto", money(data.pending)],
            ["Em atraso", money(data.overdue)],
            ["Recusas", data.refused],
            ["Líquido recebido", money(data.net_received)],
            ["Próximo vencimento", dateLabel(data.next_due)],
          ].map(([label, value]) => (
            <div key={label} className="rounded-xl bg-primary-soft/40 px-3 py-2">
              <dt className="text-xs text-muted-foreground">{label}</dt>
              <dd className="break-words text-sm font-semibold">{value}</dd>
            </div>
          ))}
        </dl>
      )}
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <label className="grid gap-1 text-sm">
          Buscar parcela
          <Input
            value={filters.query}
            onChange={(e) => updateFilter({ query: e.target.value })}
            placeholder="Paciente ou descrição"
          />
        </label>
        <label className="grid gap-1 text-sm">
          Situação
          <select
            className={selectStyle}
            aria-label="Situação"
            value={filters.status}
            onChange={(e) => updateFilter({ status: e.target.value })}
          >
            <option value="">Todas</option>
            {Object.entries(statuses).map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </label>
        <label className="grid gap-1 text-sm">
          Vencimento de
          <Input
            type="date"
            value={filters.from}
            onChange={(e) => updateFilter({ from: e.target.value })}
          />
        </label>
        <label className="grid gap-1 text-sm">
          Vencimento até
          <Input
            type="date"
            value={filters.to}
            onChange={(e) => updateFilter({ to: e.target.value })}
          />
        </label>
      </div>
      {invalidDates && (
        <p role="alert" className="text-sm text-destructive">
          O fim do período deve ser igual ou posterior ao início.
        </p>
      )}
      {overview.isLoading && (
        <p role="status" className="text-sm text-muted-foreground">
          Carregando parcelas…
        </p>
      )}
      {overview.error && (
        <p role="alert" className="text-sm text-destructive">
          Não foi possível carregar as recorrências. {overview.error.message}
        </p>
      )}
      {data?.rows.length === 0 && (
        <p className="text-sm text-muted-foreground">Nenhuma parcela neste filtro.</p>
      )}
      {data && data.rows.length > 0 && (
        <ul aria-label="Parcelas recorrentes" className="space-y-2">
          {data.rows.map((row) => (
            <li
              key={row.id}
              className="grid min-w-0 gap-3 rounded-xl border border-border p-3 sm:grid-cols-2 xl:grid-cols-3"
            >
              <div className="min-w-0 break-words">
                <strong className="block">{row.patient_name}</strong>
                <p className="text-sm">
                  {row.description} · {row.installment_number}/{row.installment_count}
                </p>
                <p className="mt-1 text-xs text-muted-foreground">
                  Vence em {dateLabel(row.due_date)}
                  {row.due_date !== row.original_due_date && (
                    <> · original {dateLabel(row.original_due_date)}</>
                  )}
                  {row.received_at && (
                    <> · recebido em {dateLabel(paymentBusinessDate(new Date(row.received_at)))}</>
                  )}
                </p>
              </div>
              <div className="min-w-0 text-sm">
                <Badge variant={row.display_status === "overdue" ? "destructive" : "outline"}>
                  {statuses[row.display_status]}
                </Badge>
                <p className="mt-1">
                  Bruto {money(row.gross_amount)} · taxa {money(row.fee_amount)} · líquido{" "}
                  {money(row.net_amount)}
                </p>
                {row.refusal_reason && (
                  <p className="break-words text-xs text-muted-foreground">
                    Motivo: {row.refusal_reason}
                  </p>
                )}
              </div>
              <div className="flex flex-wrap items-start gap-1 sm:col-span-2 xl:col-span-1 xl:justify-end">
                {row.state === "received" && (
                  <Button
                    type="button"
                    size="sm"
                    variant="outline"
                    onClick={() => setSelected({ row, action: "reverse" })}
                  >
                    Estornar
                  </Button>
                )}
                {(row.state === "pending" || row.state === "refused") && (
                  <>
                    <Button
                      type="button"
                      size="sm"
                      onClick={() => setSelected({ row, action: "receive" })}
                    >
                      Receber
                    </Button>
                    {row.state === "pending" && (
                      <Button
                        type="button"
                        size="sm"
                        variant="outline"
                        onClick={() => setSelected({ row, action: "refuse" })}
                      >
                        Recusar
                      </Button>
                    )}
                    <select
                      className={`${selectStyle} h-8 w-auto max-w-full`}
                      aria-label={`Outras ações da parcela ${row.installment_number}`}
                      value=""
                      onChange={(e) => {
                        const action = e.target.value as Action;
                        if (action) setSelected({ row, action });
                      }}
                    >
                      <option value="">Mais ações</option>
                      <option value="retry">Reagendar</option>
                      {row.due_date >= paymentBusinessDate() && (
                        <option value="edit">Editar parcela</option>
                      )}
                      <option value="cancel">Cancelar parcela</option>
                      <option value="cancelFuture">Cancelar próximas parcelas</option>
                    </select>
                  </>
                )}
              </div>
            </li>
          ))}
        </ul>
      )}
      {data && (data.count > PAGE_SIZE || filters.page > 0) && (
        <div className="flex flex-wrap items-center justify-end gap-3 text-sm">
          <span>
            {data.count} parcelas · página {filters.page + 1}
          </span>
          <Button
            type="button"
            size="sm"
            variant="outline"
            disabled={filters.page === 0}
            onClick={() => updateFilter({ page: filters.page - 1 })}
          >
            Anterior
          </Button>
          <Button
            type="button"
            size="sm"
            variant="outline"
            disabled={(filters.page + 1) * PAGE_SIZE >= data.count}
            onClick={() => updateFilter({ page: filters.page + 1 })}
          >
            Próxima
          </Button>
        </div>
      )}
      <Dialog open={creating} onOpenChange={setCreating}>
        {creating && (
          <CreateContract
            onSaved={() => {
              setCreating(false);
              void refresh();
            }}
          />
        )}
      </Dialog>
      <Dialog
        open={Boolean(selected)}
        onOpenChange={(open) => {
          if (!open) setSelected(undefined);
        }}
      >
        {selected && (
          <InstallmentAction
            {...selected}
            onSaved={() => {
              setSelected(undefined);
              void refresh();
            }}
          />
        )}
      </Dialog>
    </section>
  );
}

function CreateContract({ onSaved }: { onSaved: () => void }) {
  const [form, setForm] = useState({
    client: "",
    description: "",
    amount: "",
    mode: "total" as "total" | "each",
    count: "1",
    start: "1",
    due: paymentBusinessDate(),
    professional: "",
    service: "",
    notes: "",
  });
  const [clientName, setClientName] = useState("");
  const [saving, setSaving] = useState(false);
  const submission = useRef<{ payload: string; key: string } | undefined>(undefined);
  const pending = useRef(false);
  const lookupName = useDeferredValue(clientName);
  const clients = useQuery({
    queryKey: ["recurring-card-clients", lookupName],
    queryFn: () => recurringRpc<Lookups>("recurring_card_lookups", { _name: lookupName }),
    retry: false,
  });
  const businessDate = paymentBusinessDate();
  const limit =
    form.mode === "total" ? 999999999999 * Math.min(600, Number(form.count)) : undefined;
  const amount = parsePaymentAmount(form.amount, limit);
  let schedule: ReturnType<typeof installmentSchedule> = [];
  let validation = "";
  if (amount !== null && amount > 0 && form.due) {
    try {
      schedule = installmentSchedule(
        amount,
        Number(form.count),
        form.due,
        form.mode,
        Number(form.start),
      );
    } catch (error) {
      validation = (error as Error).message;
    }
  }
  const first = schedule[0];
  const quote = useQuery({
    queryKey: ["recurring-card-quote", first?.gross, businessDate],
    queryFn: () =>
      recurringRpc<Quote>("recurring_card_fee_quote", {
        _amount: first!.gross,
        _on_date: businessDate,
      }),
    enabled: Boolean(first),
    retry: false,
  });
  let totals = { gross: 0, fee: 0, net: 0 };
  if (quote.data && schedule.length) {
    try {
      totals = schedule.reduce((sum, row) => {
        const amounts = feeAmounts(row.gross, quote.data!.percent, quote.data!.fixed);
        return {
          gross: sum.gross + moneyCents(amounts.gross),
          fee: sum.fee + moneyCents(amounts.fee),
          net: sum.net + moneyCents(amounts.net),
        };
      }, totals);
    } catch (error) {
      validation = (error as Error).message;
    }
  }
  const update = <K extends keyof typeof form>(key: K, value: (typeof form)[K]) =>
    setForm((previous) => ({ ...previous, [key]: value }));

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (
      pending.current ||
      !form.client ||
      !form.description.trim() ||
      !first ||
      amount === null ||
      !quote.data ||
      validation
    )
      return;
    const args = {
      _client_id: form.client,
      _description: form.description.trim(),
      _amount: amount,
      _count: Number(form.count),
      _first_due: form.due,
      _mode: form.mode,
      _starting_installment: Number(form.start),
      _notes: form.notes.trim(),
      _professional_id: form.professional || null,
      _service_id: form.service || null,
      _expected_fee_version: quote.data.fee_version,
    };
    const payload = JSON.stringify(args);
    if (submission.current?.payload !== payload)
      submission.current = { payload, key: crypto.randomUUID() };
    pending.current = true;
    setSaving(true);
    try {
      await recurringRpc<string>("create_recurring_card_contract", {
        ...args,
        _creation_key: submission.current.key,
      });
      toast.success("Recorrência cadastrada.");
      onSaved();
    } catch (error) {
      const message = (error as Error).message;
      toast.error("Não foi possível cadastrar.", { description: message });
      if (message.includes("taxa mudou") || message.includes("Regras de taxa"))
        void quote.refetch();
    } finally {
      pending.current = false;
      setSaving(false);
    }
  }

  return (
    <DialogContent className="max-h-[90dvh] w-[calc(100%-1.5rem)] overflow-y-auto rounded-xl sm:max-w-2xl">
      <DialogHeader>
        <DialogTitle>Nova recorrência</DialogTitle>
        <DialogDescription>
          As parcelas entram em contas a receber. Confirme cada cobrança após o pagamento.
        </DialogDescription>
      </DialogHeader>
      <form onSubmit={(event) => void save(event)} className="space-y-4">
        <fieldset disabled={saving} className="grid gap-3 sm:grid-cols-2">
          <label className="grid gap-1 text-sm">
            Buscar paciente
            <Input
              value={clientName}
              placeholder="Digite ao menos dois caracteres"
              onChange={(e) => {
                setClientName(e.target.value);
                update("client", "");
              }}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Paciente
            <select
              required
              className={selectStyle}
              aria-label="Paciente"
              value={form.client}
              onChange={(e) => update("client", e.target.value)}
            >
              <option value="">Selecione</option>
              {clients.data?.clients.map((row) => (
                <option key={row.id} value={row.id}>
                  {row.name}
                </option>
              ))}
            </select>
          </label>
          {clients.error && (
            <p role="alert" className="text-sm text-destructive sm:col-span-2">
              {clients.error.message}
            </p>
          )}
          <label className="grid gap-1 text-sm sm:col-span-2">
            Descrição
            <Input
              required
              maxLength={150}
              value={form.description}
              onChange={(e) => update("description", e.target.value)}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Tipo de valor
            <select
              className={selectStyle}
              value={form.mode}
              onChange={(e) => update("mode", e.target.value === "each" ? "each" : "total")}
            >
              <option value="total">Total do contrato</option>
              <option value="each">Valor por parcela</option>
            </select>
          </label>
          <label className="grid gap-1 text-sm">
            Valor (R$)
            <Input
              required
              inputMode="decimal"
              placeholder="0,00"
              value={form.amount}
              onChange={(e) => update("amount", e.target.value)}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Quantidade de parcelas
            <Input
              required
              type="number"
              min={1}
              max={600}
              value={form.count}
              onChange={(e) => update("count", e.target.value)}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Primeira parcela a cadastrar
            <Input
              required
              type="number"
              min={1}
              max={Number(form.count) || 1}
              value={form.start}
              onChange={(e) => update("start", e.target.value)}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Primeiro vencimento a cadastrar
            <Input
              required
              type="date"
              value={form.due}
              onChange={(e) => update("due", e.target.value)}
            />
          </label>
          <label className="grid gap-1 text-sm">
            Profissional (opcional)
            <select
              className={selectStyle}
              value={form.professional}
              onChange={(e) => update("professional", e.target.value)}
            >
              <option value="">Sem profissional</option>
              {clients.data?.professionals.map((row) => (
                <option key={row.id} value={row.id}>
                  {row.name}
                </option>
              ))}
            </select>
          </label>
          <label className="grid gap-1 text-sm">
            Serviço (opcional)
            <select
              className={selectStyle}
              value={form.service}
              onChange={(e) => update("service", e.target.value)}
            >
              <option value="">Sem serviço</option>
              {clients.data?.services.map((row) => (
                <option key={row.id} value={row.id}>
                  {row.name}
                </option>
              ))}
            </select>
          </label>
          <label className="grid gap-1 text-sm">
            Observação (opcional)
            <Input
              maxLength={500}
              value={form.notes}
              onChange={(e) => update("notes", e.target.value)}
            />
          </label>
        </fieldset>
        {first && quote.data && !validation && (
          <div className="rounded-xl bg-primary-soft/40 p-3 text-sm" aria-live="polite">
            <p>
              {schedule.length} parcelas · {dateLabel(first.due)} a{" "}
              {dateLabel(schedule.at(-1)!.due)}
            </p>
            <p>
              Bruto {money(totals.gross / 100)} · taxa {money(totals.fee / 100)} · líquido{" "}
              {money(totals.net / 100)}
            </p>
          </div>
        )}
        {quote.isFetching && (
          <p role="status" className="text-sm">
            Calculando taxa…
          </p>
        )}
        {(validation || quote.error) && (
          <p role="alert" className="text-sm text-destructive">
            {validation || quote.error?.message}
          </p>
        )}
        <DialogFooter>
          <Button
            type="submit"
            disabled={
              saving || !quote.data || quote.isFetching || Boolean(validation) || !form.client
            }
          >
            {saving ? "Cadastrando…" : "Cadastrar recorrência"}
          </Button>
        </DialogFooter>
      </form>
    </DialogContent>
  );
}

function InstallmentAction({
  row,
  action,
  onSaved,
}: {
  row: Installment;
  action: Action;
  onSaved: () => void;
}) {
  const today = paymentBusinessDate();
  const [date, setDate] = useState(
    action === "receive" ? today : row.due_date < today ? today : row.due_date,
  );
  const [amount, setAmount] = useState(row.gross_amount.toFixed(2).replace(".", ","));
  const [description, setDescription] = useState(row.description);
  const [reason, setReason] = useState(action === "edit" ? row.notes : "");
  const [confirmed, setConfirmed] = useState(false);
  const [saving, setSaving] = useState(false);
  const pending = useRef(false);
  const receiptTime = useRef<{ day: string; at: string } | undefined>(undefined);
  const dated = action === "receive" || action === "retry" || action === "edit";

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending.current || (action === "receive" && !confirmed)) return;
    const editedAmount = action === "edit" ? parsePaymentAmount(amount) : null;
    if (action === "edit" && (!editedAmount || !description.trim())) {
      toast.error("Informe valor e descrição válidos.");
      return;
    }
    if (action === "receive" && receiptTime.current?.day !== date) {
      receiptTime.current = {
        day: date,
        at: date === today ? new Date().toISOString() : `${date}T12:00:00-03:00`,
      };
    }
    pending.current = true;
    setSaving(true);
    try {
      if (action === "cancelFuture") {
        const count = await recurringRpc<number>("cancel_recurring_card_future", {
          _contract_id: row.contract_id,
          _reason: reason.trim() || null,
        });
        toast.success(count === 1 ? "1 parcela cancelada." : `${count} parcelas canceladas.`);
      } else {
        await recurringRpc("act_recurring_card_installment", {
          _id: row.id,
          _action: action,
          _revision: row.revision,
          _effective_at: action === "receive" ? (receiptTime.current?.at ?? null) : null,
          _due_date: action === "retry" || action === "edit" ? date : null,
          _amount: editedAmount,
          _reason: action === "edit" ? reason.trim() : reason.trim() || null,
          _description: action === "edit" ? description.trim() : null,
          _confirmed: confirmed,
        });
        toast.success("Parcela atualizada.");
      }
      onSaved();
    } catch (error) {
      toast.error("Não foi possível atualizar a parcela.", {
        description: (error as Error).message,
      });
    } finally {
      pending.current = false;
      setSaving(false);
    }
  }

  return (
    <DialogContent className="max-h-[90dvh] w-[calc(100%-1.5rem)] overflow-y-auto rounded-xl">
      <DialogHeader>
        <DialogTitle>{actionLabels[action]}</DialogTitle>
        <DialogDescription>
          {row.patient_name} · {row.description} · parcela {row.installment_number}/
          {row.installment_count} · {money(row.gross_amount)}
        </DialogDescription>
      </DialogHeader>
      <form className="space-y-4" onSubmit={(event) => void submit(event)}>
        <fieldset disabled={saving} className="grid gap-3">
          {dated && (
            <label className="grid gap-1 text-sm">
              {action === "receive" ? "Data do recebimento" : "Novo vencimento"}
              <Input
                required
                type="date"
                min={action === "receive" ? undefined : today}
                max={action === "receive" ? today : undefined}
                value={date}
                onChange={(e) => setDate(e.target.value)}
              />
            </label>
          )}
          {action === "receive" && (
            <label className="flex items-start gap-2 text-sm">
              <input
                required
                type="checkbox"
                checked={confirmed}
                onChange={(e) => setConfirmed(e.target.checked)}
                className="mt-1"
              />
              Confirmo que a cobrança foi recebida.
            </label>
          )}
          {action === "edit" && (
            <>
              <label className="grid gap-1 text-sm">
                Valor (R$)
                <Input
                  required
                  inputMode="decimal"
                  value={amount}
                  onChange={(e) => setAmount(e.target.value)}
                />
              </label>
              <label className="grid gap-1 text-sm">
                Descrição
                <Input
                  required
                  maxLength={150}
                  value={description}
                  onChange={(e) => setDescription(e.target.value)}
                />
              </label>
            </>
          )}
          {action === "cancelFuture" && (
            <p className="text-sm">
              Cancela as parcelas em aberto com vencimento a partir de hoje.
            </p>
          )}
          {action !== "receive" && (
            <label className="grid gap-1 text-sm">
              {action === "edit"
                ? "Observação"
                : action === "refuse"
                  ? "Motivo da recusa"
                  : "Motivo (opcional)"}
              <Input
                required={action === "refuse"}
                maxLength={500}
                value={reason}
                onChange={(e) => setReason(e.target.value)}
              />
            </label>
          )}
        </fieldset>
        <DialogFooter>
          <Button
            type="submit"
            variant={
              action === "reverse" || action.startsWith("cancel") ? "destructive" : "default"
            }
            disabled={saving || (action === "receive" && !confirmed)}
          >
            {saving ? "Salvando…" : actionLabels[action]}
          </Button>
        </DialogFooter>
      </form>
    </DialogContent>
  );
}
