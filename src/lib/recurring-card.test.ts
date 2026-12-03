import { describe, expect, it } from "vitest";
import { anchoredDueDate, feeAmounts, installmentSchedule, installmentStatus } from "./recurring-card";

describe("cartão recorrente", () => {
  it("calcula R$ 1.500 a 3,49% em centavos", () => {
    expect(feeAmounts(1500, "3.49")).toEqual({ gross: 1500, fee: 52.35, net: 1447.65 });
  });
  it("arredonda meio centavo para cima", () => {
    expect(feeAmounts(1, "0.5").fee).toBe(0.01);
  });
  it("valida o intervalo de 0 a 100%", () => {
    expect(feeAmounts(100, 0).net).toBe(100);
    expect(feeAmounts(100, 100).net).toBe(0);
    expect(() => feeAmounts(100, "100.01")).toThrow();
  });
  it("preserva o dia 31 após fevereiro", () => {
    expect(anchoredDueDate("2027-01-31", 1)).toBe("2027-02-28");
    expect(anchoredDueDate("2027-01-31", 2)).toBe("2027-03-31");
  });
  it("funciona na virada de ano e em ano bissexto", () => {
    expect(anchoredDueDate("2027-12-31", 2)).toBe("2028-02-29");
    expect(anchoredDueDate("2027-12-31", 3)).toBe("2028-03-31");
  });
  it("divide o total sem perder centavos", () => {
    const rows = installmentSchedule(100, 3, "2027-01-31", "total");
    expect(rows.map(r => r.gross)).toEqual([33.34, 33.33, 33.33]);
  });
  it("não inventa recebimentos de parcelas anteriores", () => {
    const rows = installmentSchedule(1500, 6, "2027-01-31", "total", 4);
    expect(rows.map(r => r.number)).toEqual([4, 5, 6]);
    expect(rows[0]?.due).toBe("2027-01-31");
  });
  it("não confunde vencimento ou recusa com recebimento", () => {
    expect(installmentStatus("refused", "2026-01-01", "2026-12-03")).toBe("refused");
    expect(installmentStatus("pending", "2026-01-01", "2026-12-03")).toBe("overdue");
    expect(installmentStatus("pending", "2026-12-03", "2026-12-03")).toBe("today");
  });
});