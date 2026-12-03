import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";

export function paymentBusinessDate() {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Fortaleza", year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date());
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
}

const money = (v: number) => v.toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
export function PaymentFeePreview({ method, gross, installments = 1, date }: { method: string; gross: number; installments?: number; date: string }) {
  const query = useQuery({
    queryKey: ["payment-fee-preview", method, gross, installments, date],
    enabled: Boolean(method && gross > 0 && Number.isFinite(gross) && Number.isInteger(installments) && installments >= 1 && date),
    queryFn: async () => {
      const db = supabase as any;
      const result = await db.from("payment_methods").select("id").eq("code", method).eq("is_active", true).single();
      if (result.error) throw result.error;
      const fee = await db.rpc("calculate_payment_fee", { _payment_method_id: result.data.id, _amount: gross, _installments: installments, _on_date: date });
      if (fee.error) throw fee.error;
      return Number(fee.data ?? 0);
    },
    staleTime: 0,
  });
  if (!method || !Number.isFinite(gross) || gross <= 0 || !Number.isInteger(installments) || installments < 1 || !date) return null;
  return <div aria-live="polite" className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted-foreground">
    <span>Bruto (após descontos): <strong>{money(gross)}</strong></span>
    {query.isFetching ? <span>Calculando taxa…</span> : query.error ? <span role="alert" className="text-destructive">Não foi possível consultar a taxa.</span> : query.data !== undefined ? <><span>Taxa: <strong>{money(query.data)}</strong></span><span>Líquido antes de comissões: <strong className="text-foreground">{money(Math.round((gross - query.data) * 100) / 100)}</strong></span></> : null}
  </div>;
}