import { addMonths, format, getDaysInMonth, parseISO, startOfMonth } from "date-fns";

export function moneyCents(value: string | number): number {
  const text = String(value);
  if (!/^\d+(\.\d+)?$/.test(text)) throw new Error("Valor monetário inválido.");
  const [whole = "0", fraction = ""] = text.split(".");
  const cents = BigInt(whole) * 100n + BigInt((fraction + "00").slice(0, 2)) + (Number(fraction[2] ?? "0") >= 5 ? 1n : 0n);
  const result = Number(cents);
  if (!Number.isSafeInteger(result)) throw new Error("Valor fora do limite.");
  return result;
}

export function feeAmounts(gross: number, percent: string | number, fixed = 0) {
  const p = String(percent);
  if (!/^\d+(\.\d+)?$/.test(p) || Number(p) > 100) throw new Error("A taxa deve ficar entre 0 e 100%.");
  const decimals = p.split(".")[1]?.length ?? 0;
  const numerator = BigInt(p.replace(".", ""));
  const denominator = 100n * 10n ** BigInt(decimals);
  const cents = moneyCents(gross);
  const fee = Number((BigInt(cents) * numerator * 2n + denominator) / (denominator * 2n)) + moneyCents(fixed);
  if (fee > cents) throw new Error("Taxa maior que o valor da parcela.");
  return { gross: cents / 100, fee: fee / 100, net: (cents - fee) / 100 };
}

export function anchoredDueDate(first: string, offset: number) {
  const base = parseISO(first);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(first) || Number.isNaN(base.getTime()) || format(base, "yyyy-MM-dd") !== first || !Number.isInteger(offset) || offset < 0)
    throw new Error("Data de vencimento inválida.");
  const month = addMonths(startOfMonth(base), offset);
  month.setDate(Math.min(base.getDate(), getDaysInMonth(month)));
  return format(month, "yyyy-MM-dd");
}

export function installmentSchedule(amount: number, count: number, first: string, mode: "total" | "each", start = 1) {
  if (!Number.isInteger(count) || count < 1 || count > 600 || !Number.isInteger(start) || start < 1 || start > count)
    throw new Error("Quantidade ou parcela inicial inválida.");
  const cents = moneyCents(amount);
  const base = mode === "total" ? Math.floor(cents / count) : cents;
  const remainder = mode === "total" ? cents % count : 0;
  if (base < 1) throw new Error("Cada parcela deve ter pelo menos um centavo.");
  return Array.from({ length: count - start + 1 }, (_, index) => ({
    number: start + index,
    due: anchoredDueDate(first, index),
    gross: (base + (start + index <= remainder ? 1 : 0)) / 100,
  }));
}

export type InstallmentState = "pending" | "received" | "refused" | "cancelled";
export function installmentStatus(state: InstallmentState, due: string, today: string) {
  return state !== "pending" ? state : due < today ? "overdue" : due === today ? "today" : "upcoming";
}