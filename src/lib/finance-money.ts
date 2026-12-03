const BUSINESS_TIME_ZONE = "America/Fortaleza";
const businessDate = new Intl.DateTimeFormat("en-CA", {
  timeZone: BUSINESS_TIME_ZONE,
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
});

export const RECURRING_CARD_METHOD = "card_recurring";
export const normalizeBrazilianAmount = (value: string) =>
  value
    .trim()
    .replace(/\./g, "")
    .replace(",", ".")
    .replace(/^\.(?=\d)/, "0.")
    .replace(/(\d)\.$/, "$1");

export function paymentBusinessDate(date = new Date()) {
  const parts = Object.fromEntries(
    businessDate.formatToParts(date).map(({ type, value }) => [type, value]),
  );
  return `${parts["year"]}-${parts["month"]}-${parts["day"]}`;
}

function decimal(value: string | number) {
  const text = String(value);
  if (!/^\d+(\.\d+)?$/.test(text)) throw new Error("Valor monetário inválido.");
  const fraction = text.split(".")[1] ?? "";
  if (fraction.length > 20) throw new Error("Precisão monetária inválida.");
  return { units: BigInt(text.replace(".", "")), scale: 10n ** BigInt(fraction.length) };
}

function roundedDivision(numerator: bigint, denominator: bigint) {
  return (2n * numerator + denominator) / (2n * denominator);
}

export function moneyCents(value: string | number): number {
  const { units, scale } = decimal(value);
  const result = Number(roundedDivision(units * 100n, scale));
  if (!Number.isSafeInteger(result)) throw new Error("Valor fora do limite.");
  return result;
}

export function parsePaymentAmount(value: string, maxCents = 999999999999): number | null {
  try {
    const cents = moneyCents(normalizeBrazilianAmount(value));
    return cents <= maxCents ? cents / 100 : null;
  } catch {
    return null;
  }
}

export function chargedPaymentAmount(
  gross: number | null,
  discountType: string,
  rawDiscount: string,
): number | null {
  if (gross === null) return null;
  if (discountType === "none") return gross;
  try {
    const original = BigInt(moneyCents(gross));
    const discount = normalizeBrazilianAmount(rawDiscount);
    const { units, scale } = decimal(discount);
    if (discountType === "percent" && units > 100n * scale) return null;
    const reduction =
      discountType === "percent"
        ? roundedDivision(original * units, scale * 100n)
        : BigInt(moneyCents(discount));
    return reduction <= original ? Number(original - reduction) / 100 : null;
  } catch {
    return null;
  }
}

export function netAfterFee(gross: number, fee: number) {
  return (moneyCents(gross) - moneyCents(fee)) / 100;
}
