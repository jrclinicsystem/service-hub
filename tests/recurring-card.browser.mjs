import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { createServer } from "node:net";
import { after, before, test } from "node:test";
import { chromium, expect } from "@playwright/test";
import postgres from "postgres";

const database = new URL(
  process.env.JR_TEST_DATABASE_URL ?? "postgres://localhost/jr_recurring_browser",
);
if (
  !["localhost", "127.0.0.1", "[::1]"].includes(database.hostname) ||
  !database.pathname.startsWith("/jr_recurring_")
) {
  throw new Error("Use a new local PostgreSQL database named jr_recurring_*.");
}
const sql = postgres(database.toString(), { max: 5, onnotice: () => {} });
let origin;
const user = {
  id: "00000000-0000-4000-8000-000000000011",
  aud: "authenticated",
  role: "authenticated",
  email: "teste@example.invalid",
  app_metadata: {},
  user_metadata: {},
  created_at: "2026-01-01T00:00:00Z",
};
const appHost = "ldrqcbqaekmohwpneekx.supabase.co";
const today = () => new Date().toLocaleDateString("sv-SE", { timeZone: "America/Fortaleza" });
const read = (file) => readFile(new URL(file, import.meta.url), "utf8");
let server;
let browser;

before(async () => {
  const [check] = await sql`select to_regclass('public.financial_entries') as entries`;
  assert.equal(check.entries, null, "Use an empty disposable database.");
  await sql.unsafe(await read("./fixtures/recurring-card-schema.sql"));
  await sql.unsafe(await read("./fixtures/recurring-card-seed.sql"));
  await sql.begin(async (transaction) => {
    await transaction.unsafe(
      await read("../docs/production-migrations/20261203220000_recurring_card_finance.sql"),
    );
  });
  await sql`insert into public.payment_method_fees(payment_method_id,fee_percent,installments_max,effective_from)
    select id,3.49,1,'2000-01-01' from public.payment_methods where code='card_recurring'`;

  const port = await new Promise((resolve, reject) => {
    const listener = createServer()
      .on("error", reject)
      .listen(0, "127.0.0.1", () => {
        const { port } = listener.address();
        listener.close(() => resolve(port));
      });
  });
  origin = `http://127.0.0.1:${port}`;
  const localFetchOnly = `
    const fetchLocal = globalThis.fetch;
    globalThis.fetch = (input, options) => {
      const url = new URL(typeof input === "string" || input instanceof URL ? input : input.url);
      if (url.hostname !== "127.0.0.1" && url.hostname !== "localhost") {
        return Promise.reject(new Error("Network disabled for the isolated test server"));
      }
      return fetchLocal(input, options);
    };
  `;
  server = spawn(
    process.execPath,
    [
      "--import",
      "data:text/javascript," + encodeURIComponent(localFetchOnly),
      "node_modules/vite/bin/vite.js",
      "dev",
      "--host",
      "127.0.0.1",
      "--port",
      String(port),
      "--strictPort",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );
  let startupErrors = "";
  server.stderr.on("data", (chunk) => {
    startupErrors = (startupErrors + chunk).slice(-4000);
  });
  let ready = false;
  for (let attempt = 0; attempt < 25 && !ready; attempt++) {
    if (server.exitCode !== null) break;
    try {
      const response = await fetch(origin + "/admin/financeiro", {
        signal: AbortSignal.timeout(1000),
      });
      ready = response.ok;
      await response.body?.cancel();
    } catch {
      // Vite may still be starting.
    }
    if (!ready) await new Promise((resolve) => setTimeout(resolve, 250));
  }
  if (!ready) throw new Error("The isolated Vite server did not start. " + startupErrors);
  browser = await chromium.launch({
    executablePath: process.env.JR_CHROMIUM_PATH,
    args: ["--no-sandbox"],
  });
});
after(async () => {
  await browser?.close();
  server?.kill();
  await sql.end();
});

const argsByRoutine = {
  get_recurring_card_overview: ["_query", "_status", "_from", "_to", "_page"],
  recurring_card_lookups: ["_name"],
  recurring_card_fee_quote: ["_amount", "_on_date"],
  create_recurring_card_contract: [
    "_client_id",
    "_description",
    "_amount",
    "_count",
    "_first_due",
    "_mode",
    "_starting_installment",
    "_notes",
    "_professional_id",
    "_service_id",
    "_creation_key",
    "_expected_fee_version",
  ],
  act_recurring_card_installment: [
    "_id",
    "_action",
    "_revision",
    "_effective_at",
    "_due_date",
    "_amount",
    "_reason",
    "_description",
    "_confirmed",
  ],
  cancel_recurring_card_future: ["_contract_id", "_reason"],
  calculate_payment_fee: ["_payment_method_id", "_amount", "_installments", "_on_date"],
  register_manual_financial_entry: [
    "_description",
    "_amount",
    "_payment_method_code",
    "_installments",
    "_occurred_at",
    "_notes",
  ],
  set_payment_method_fee: [
    "_payment_method_code",
    "_fee_percent",
    "_fixed_fee",
    "_installments_min",
    "_installments_max",
    "_effective_from",
  ],
};

async function runRoutine(name, body) {
  return sql.begin(async (tx) => {
    await tx`select set_config('request.jwt.claim.sub',${user.id},true)`;
    await tx`set local role authenticated`;
    if (name === "get_financial_dashboard") {
      return tx`select * from get_financial_dashboard(${body._from},${body._to})`;
    }
    if (!Object.hasOwn(argsByRoutine, name)) return [];
    const keys = argsByRoutine[name];
    const query = `select public.${name}(${keys.map((_, index) => "$" + (index + 1)).join(",")}) as result`;
    const [row] = await tx.unsafe(
      query,
      keys.map((key) => body[key] ?? null),
    );
    return row.result;
  });
}

async function openFinance(viewport) {
  const context = await browser.newContext({ viewport, serviceWorkers: "block" });
  const calls = [];
  const session = {
    access_token: "audit.fake.token",
    refresh_token: "fake-refresh",
    expires_at: Math.floor(Date.now() / 1000) + 3600,
    expires_in: 3600,
    token_type: "bearer",
    user,
  };
  await context.addInitScript(
    (value) => localStorage.setItem("sb-ldrqcbqaekmohwpneekx-auth-token", JSON.stringify(value)),
    session,
  );
  await context.route("**/*", async (route) => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin === origin) return route.continue();
    if (url.hostname !== appHost) return route.abort();
    const name = url.pathname.split("/").at(-1);
    let data = [];
    let status = 200;
    try {
      if (request.method() === "OPTIONS") data = null;
      else if (name === "user") data = user;
      else if (name === "is_current_user_admin") data = true;
      else if (name === "financial_access") data = [{ role: "admin", professional_id: null }];
      else if (name === "payment_methods") {
        const code = url.searchParams.get("code")?.slice(3);
        const methods =
          await sql`select * from payment_methods where is_active order by sort_order`;
        data = code ? methods.find((method) => method.code === code) : methods;
      } else if (name === "appointments") {
        data = [
          {
            id: "00000000-0000-4000-8000-000000000053",
            patient_name: "Paciente Fictícia",
            scheduled_date: today(),
            scheduled_time: "09:00:00",
            status: "confirmado",
            custom_price: 100,
            service: { name: "Serviço fictício", price: 100 },
            professional: { name: "Profissional fictícia" },
            appointment_services: [],
            appointment_sessions: [],
          },
        ];
      } else if (name === "cash_sessions")
        data = await sql`select * from cash_sessions where status='open'`;
      else if (name === "accounts_receivable_with_status")
        data = await sql`select * from accounts_receivable_with_status`;
      else if (name === "financial_cash_report")
        data = await sql`select * from financial_cash_report`;
      else if (url.pathname.includes("/rpc/") && request.method() === "POST") {
        const body = request.postDataJSON();
        calls.push({ name, body });
        data = await runRoutine(name, body);
      }
    } catch (error) {
      status = 400;
      data = { message: error.message, code: error.code ?? "TEST_ERROR" };
    }
    await route.fulfill({
      status,
      json: data,
      headers: {
        "access-control-allow-origin": "*",
        "access-control-allow-methods": "GET,POST,OPTIONS",
        "access-control-allow-headers": "*",
      },
    });
  });
  const page = await context.newPage();
  page.setDefaultTimeout(12000);
  await page.goto(origin + "/admin/financeiro");
  await expect(page.getByRole("tab", { name: "Visão geral", exact: true })).toBeVisible({
    timeout: 20000,
  });
  return { context, page, calls };
}

for (const viewport of [
  { width: 1440, height: 1000 },
  { width: 390, height: 844 },
]) {
  test(`finance flows at ${viewport.width} × ${viewport.height}`, { timeout: 120000 }, async () => {
    const { context, page, calls } = await openFinance(viewport);
    try {
      const tab = (name) => page.getByRole("tab", { name, exact: true });
      const appt = page
        .locator("section")
        .filter({ has: page.getByRole("button", { name: /Registrar pagamento no financeiro/ }) })
        .first();
      await appt.locator("select").first().selectOption("00000000-0000-4000-8000-000000000053");
      await appt
        .locator("select")
        .filter({ has: page.locator("option[value=percent]") })
        .selectOption("percent");
      await appt.getByPlaceholder("600,00").fill("2,01");
      await appt.getByPlaceholder("10", { exact: true }).fill("50");
      await expect(appt.getByText(/Bruto \(após descontos\)/)).toContainText("1,00");
      await expect(appt.getByText(/Líquido antes de comissões/)).toContainText("0,97");
      const mixed = page.locator(".finance-mixed-payment");
      await mixed.getByPlaceholder("Valor", { exact: true }).nth(0).fill("60,00");
      await mixed.getByPlaceholder("Valor", { exact: true }).nth(1).fill("40,00");
      await expect(mixed.getByText(/Líquido antes de comissões/)).toHaveCount(2);

      await tab("Entradas").click();
      const manual = page.locator(".finance-manual-entry");
      await manual.getByPlaceholder("200,00").fill("1.500,00");
      await expect(manual.getByText(/Líquido antes de comissões/)).toContainText("1.447,65");
      assert.equal(await manual.locator('option[value="card_recurring"]').count(), 0);
      await manual
        .getByPlaceholder("Ex.: venda de produto")
        .fill(`Entrada fictícia ${viewport.width}`);
      await manual.getByRole("button", { name: "Adicionar entrada", exact: true }).click();
      await expect(page.getByText("Entrada manual registrada.")).toBeVisible();

      await tab("Configurações").click();
      const percent = page.getByPlaceholder("Taxa total %");
      await percent.fill("101");
      await page.getByRole("button", { name: "Salvar taxa", exact: true }).click();
      await expect(page.getByText("Taxas inválidas.")).toBeVisible();
      assert.equal(
        calls.some((call) => call.name === "set_payment_method_fee"),
        false,
      );

      await tab("Recorrências").click();
      const recurring = page.locator("#recorrencias");
      await recurring.getByRole("button", { name: "Nova recorrência" }).click();
      const dialog = page.getByRole("dialog");
      await dialog.getByLabel("Buscar paciente").fill("Paciente");
      await dialog
        .getByLabel("Paciente", { exact: true })
        .selectOption({ label: "Paciente Fictícia" });
      const description = `Recorrência teste ${viewport.width}`;
      await dialog.getByLabel("Descrição").fill(description);
      await dialog.getByLabel("Valor (R$)", { exact: true }).fill("100,00");
      await dialog.getByLabel("Quantidade de parcelas").fill("3");
      await expect(dialog.getByText(/3 parcelas ·/)).toBeVisible();
      await expect(dialog.getByText(/Bruto.*100,00/)).toContainText("96,52");
      await dialog.getByRole("button", { name: "Cadastrar recorrência" }).click();
      await expect(dialog).not.toBeVisible();
      await recurring.getByLabel("Buscar parcela").fill(description);
      const row = (part) =>
        recurring.getByRole("listitem").filter({ hasText: `${description} · ${part}/3` });
      await expect(row(1)).toBeVisible();
      await row(1).getByRole("button", { name: "Receber" }).click();
      const confirmation = dialog.getByRole("button", { name: "Confirmar recebimento" });
      await expect(confirmation).toBeDisabled();
      assert.equal(
        calls.some((call) => call.name === "act_recurring_card_installment"),
        false,
      );
      await dialog.getByRole("checkbox").check();
      await confirmation.click();
      await expect(row(1).getByText("Recebida", { exact: true })).toBeVisible();

      await row(2).getByRole("button", { name: "Recusar" }).click();
      await dialog.getByLabel("Motivo da recusa").fill("Recusa fictícia");
      await dialog.getByRole("button", { name: "Registrar recusa" }).click();
      await expect(row(2).getByText("Recusada", { exact: true })).toBeVisible();
      await recurring.getByLabel("Situação").selectOption("refused");
      await expect(recurring.getByRole("listitem")).toHaveCount(1);
      await row(2).getByRole("combobox").selectOption("retry");
      await dialog.getByRole("button", { name: "Reagendar" }).click();
      await expect(row(2)).not.toBeVisible();
      await recurring.getByLabel("Situação").selectOption("");
      await expect(row(2)).toBeVisible();
      await row(3).getByRole("combobox").selectOption("cancel");
      await dialog.getByRole("button", { name: "Cancelar parcela" }).click();
      await expect(row(3).getByText("Cancelada", { exact: true })).toBeVisible();
      await row(1).getByRole("button", { name: "Estornar" }).click();
      await dialog.getByRole("button", { name: "Estornar recebimento" }).click();
      await expect(row(1).getByText("Recebida", { exact: true })).not.toBeVisible();

      for (const label of [
        "Caixa",
        "Contas",
        "Comissões",
        "Relatórios",
        "Configurações",
        "Recorrências",
      ]) {
        await tab(label).click();
        await expect(tab(label)).toHaveAttribute("data-state", "active");
        assert(
          await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth + 1),
          `Overflow em ${label}`,
        );
      }
    } finally {
      await context.close();
    }
  });
}
