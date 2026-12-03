import { describe, expect, it } from "vitest";

import {
  chargedPaymentAmount,
  netAfterFee,
  parsePaymentAmount,
  paymentBusinessDate,
} from "./finance-money";

describe("prévia monetária", () => {
  it("arredonda o desconto de 50% sobre R$ 2,01 antes de calcular o bruto", () => {
    expect(chargedPaymentAmount(2.01, "percent", "50")).toBe(1);
  });

  it("arredonda o desconto e os valores informados com a regra de meio centavo do PostgreSQL", () => {
    expect(parsePaymentAmount("1.234,565")).toBe(1234.57);
    expect(chargedPaymentAmount(2.01, "amount", "1,005")).toBe(1);
    expect(netAfterFee(1500, 52.35)).toBe(1447.65);
  });

  it("recusa descontos acima do bruto ou de 100% e entradas inválidas", () => {
    expect(chargedPaymentAmount(1, "percent", "100,01")).toBeNull();
    expect(chargedPaymentAmount(1, "amount", "1,01")).toBeNull();
    expect(parsePaymentAmount("-1,00")).toBeNull();
    expect(parsePaymentAmount("")).toBeNull();
  });

  it("usa a data de Fortaleza na virada de dia UTC", () => {
    expect(paymentBusinessDate(new Date("2026-12-04T01:59:00Z"))).toBe("2026-12-03");
    expect(paymentBusinessDate(new Date("2026-12-04T03:00:00Z"))).toBe("2026-12-04");
  });
});
