import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test, before, after } from "node:test";
import postgres from "postgres";

const database = new URL(
  process.env.JR_TEST_DATABASE_URL ?? "postgres://localhost/jr_recurring_test",
);
if (
  !["localhost", "127.0.0.1", "[::1]"].includes(database.hostname) ||
  !database.pathname.startsWith("/jr_recurring_")
) {
  throw new Error("Use a new local PostgreSQL database named jr_recurring_*.");
}
const sql = postgres(database.toString(), { max: 10, onnotice: () => {} });
const read = (path) => readFile(new URL(path, import.meta.url), "utf8");
let historical;
before(async () => {
  const [check] = await sql`select to_regclass('public.financial_entries') as entries`;
  assert.equal(check.entries, null, "Use an empty disposable database.");
  await sql.unsafe(await read("./fixtures/recurring-card-schema.sql"));
  await sql.unsafe(await read("./fixtures/recurring-card-seed.sql"));
  historical = await manual(11, "Histórico fictício", 100);
  await sql.begin(async (transaction) => {
    await transaction.unsafe(
      await read("../docs/production-migrations/20261203220000_recurring_card_finance.sql"),
    );
  });
  await sql`insert into payment_method_fees(id,payment_method_id,fee_percent,installments_min,installments_max,effective_from)
    select ${uid(16)},id,3.49,1,1,'2000-01-01' from payment_methods where code='card_recurring'`;
});
after(() => sql.end());
const uid = (n) => "00000000-0000-4000-8000-" + String(n).padStart(12, "0");
const run = (n, fn, role = "authenticated") =>
  sql.begin(async (t) => {
    await t`select set_config('request.jwt.claim.sub',${n ? uid(n) : ""},true)`;
    await t.unsafe("set local role " + role);
    return fn(t);
  });
const quote = (t, amount) =>
  t`select recurring_card_fee_quote(${amount},(now() at time zone 'America/Fortaleza')::date) as quote`.then(
    (r) => r[0].quote,
  );
async function create(
  t,
  key,
  professional = null,
  version = null,
  amount = 100,
  firstDue = "2028-01-31",
) {
  const expected = version ?? (await quote(t, 33.34)).fee_version;
  const [row] =
    await t`select create_recurring_card_contract(${uid(10)},'Contrato fictício',${amount},3,${firstDue},'total',1,'',
    ${professional},null,${uid(key)},${expected}) as id`;
  return row.id;
}
const action = (
  who,
  id,
  op,
  rev,
  at = null,
  due = null,
  amount = null,
  reason = null,
  confirmed = op === "receive",
) =>
  run(
    who,
    (t) =>
      t`select * from act_recurring_card_installment(${id},${op},${rev},${at},${due},${amount},${reason},null,${confirmed})`,
  ).then((r) => r[0]);
const manual = (who, desc, amount) =>
  run(
    who,
    (t) =>
      t`select * from register_manual_financial_entry(${desc},${amount},'credit',1,now(),NULL)`,
  ).then((r) => r[0]);
const today = () => new Date().toLocaleDateString("sv-SE", { timeZone: "America/Fortaleza" });
test("quote: 1500, 3.49%, 52.35, 1447.65; valid for 3 finance roles", async () => {
  for (const n of [11, 12, 13]) {
    const q = await run(n, (t) => quote(t, 1500));
    assert.deepEqual([q.gross, q.fee, q.net], [1500, 52.35, 1447.65]);
  }
});
test("month end and leap-year in PostgreSQL", async () => {
  const [x] =
    await sql`select recurring_card_due_date('2028-01-31',1)::text as feb,recurring_card_due_date('2028-01-31',2)::text as mar`;
  assert.deepEqual(x, { feb: "2028-02-29", mar: "2028-03-31" });
});
test("SQL fee percent bounds and half-up via real calculator", async () => {
  const update = (t, p) => t`update payment_method_fees set fee_percent=${p} where id=${uid(16)}`;
  for (const p of [-1, 101, "NaN"])
    await assert.rejects(
      sql.begin((t) => update(t, p)),
      /taxa deve ficar/,
    );
  await sql.begin(async (t) => {
    for (const [p, amount, expected] of [
      [0, 100, 0],
      [100, 100, 100],
      [0.5, 1, 0.01],
    ]) {
      await update(t, p);
      const [r] =
        await t`select calculate_payment_fee(payment_method_id,${amount},1,current_date)::float as f from payment_method_fees where id=${uid(16)}`;
      assert.equal(r.f, expected);
    }
    await update(t, 3.49);
  });
});
test("creation produces expectations: three linked receivables preserving cents", async () => {
  const id = await run(11, (t) => create(t, 70));
  const rows =
    await sql`select i.installment_number as n,i.gross_amount::float as gross,i.due_date::text as due,ar.original_amount::float as receivable from recurring_card_installments i join accounts_receivable ar on ar.id=i.receivable_id and ar.recurring_card_installment_id=i.id where i.contract_id=${id} order by i.installment_number`;
  assert.deepEqual(
    rows.map((r) => [r.n, r.gross, r.due, r.receivable]),
    [
      [1, 33.34, "2028-01-31", 33.34],
      [2, 33.33, "2028-02-29", 33.33],
      [3, 33.33, "2028-03-31", 33.33],
    ],
  );
});
test("legacy manual receipt persists gross, net, split and cash movement", async () => {
  const e = await manual(11, "Manual fictício da suíte", 100);
  assert.deepEqual(
    [e.charged_amount, e.card_fee_amount, e.net_amount],
    ["100.00", "3.49", "96.51"],
  );
  const [r] =
    await sql`select (select count(*)::int from cash_movements where financial_entry_id=${e.id}) as cash,(select count(*)::int from financial_entry_payments where financial_entry_id=${e.id}) as part`;
  assert.deepEqual(r, { cash: 1, part: 1 });
});
test("RPC denies anon, professional and authenticated with no financial role", async () => {
  await assert.rejects(
    run(0, (t) => quote(t, 100), "anon"),
    (e) => e.code === "42501",
  );
  for (const n of [14, 99])
    await assert.rejects(
      run(n, (t) => quote(t, 100)),
      /Acesso financeiro insuficiente/,
    );
});
test("concurrent creation with the same key returns one contract and three receivables", async () => {
  const ids = await Promise.all(Array.from({ length: 5 }, () => run(11, (t) => create(t, 71))));
  assert.equal(new Set(ids).size, 1);
  await assert.rejects(
    run(11, (t) => create(t, 71, null, null, 200)),
    /outros dados/,
  );
  const [r] =
    await sql`select count(*)::int as count from recurring_card_installments where contract_id=${ids[0]}`;
  assert.equal(r.count, 3);
});
test("editing a rate in place invalidates quotes for the previous version", async () => {
  const snap = await run(11, (t) => quote(t, 100));
  assert.equal(snap.fee, 3.49);
  try {
    await sql`update payment_method_fees set fee_percent=10 where id=${uid(16)}`;
    await assert.rejects(
      run(11, (t) => create(t, 72, null, snap.fee_version)),
      /taxa mudou/i,
    );
  } finally {
    await sql`update payment_method_fees set fee_percent=3.49 where id=${uid(16)}`;
  }
});
test("read policy on recurring schedule for admin/finance/reception; denials for professional and anon", async () => {
  for (const n of [11, 12, 13, 14, 99]) {
    const [r] = await run(n, (t) => t`select count(*)::int as n from recurring_card_schedule`);
    assert.equal(r.n > 0, [11, 12, 13].includes(n));
  }
  await assert.rejects(
    run(0, (t) => t`select * from recurring_card_schedule`, "anon"),
    (e) => e.code === "42501",
  );
});
test("refusal, overdue, retry, future edit and cancellation", async () => {
  const id = await run(11, (t) => create(t, 73, null, null, 100, "2020-01-31"));
  const [p] =
    await sql`select id,receivable_id from recurring_card_installments where contract_id=${id} and installment_number=1`;
  const [d] =
    await sql`select display_status, original_due_date::text from recurring_card_schedule where id=${p.id}`;
  assert.equal(d.display_status, "overdue");
  assert.equal(d.original_due_date, "2020-01-31");
  await assert.rejects(action(13, p.id, "refuse", 0), /motivo da recusa/);
  const refusal = await action(13, p.id, "refuse", 0, null, null, null, "Recusa fictícia");
  assert.equal(refusal.state, "refused");
  const [r] =
    await sql`select status,amount_received,(select count(*)::int from financial_entries where recurring_card_installment_id=${p.id}) as entry from accounts_receivable where id=${p.receivable_id}`;
  assert.deepEqual(r, { status: "pending", amount_received: "0.00", entry: 0 });
  await assert.rejects(action(13, p.id, "retry", 1, null, "2020-02-29"), /Nova tentativa/);
  const retry = await action(13, p.id, "retry", 1, null, today());
  assert.equal(retry.state, "pending");
  assert.equal(retry.gross_amount, "33.34");
  await assert.rejects(action(13, p.id, "edit", 2, null, "2020-01-31", 50), /hoje ou futura/);
  const edited = await action(13, p.id, "edit", 2, null, today(), 50);
  assert.equal(edited.gross_amount, "50.00");
  const cancelled = await action(13, p.id, "cancel", 3);
  assert.equal(cancelled.state, "cancelled");
  const [a] = await sql`select status from accounts_receivable where id=${p.receivable_id}`;
  assert.equal(a.status, "cancelled");
  const futureContract = await run(11, (t) => create(t, 75));
  const [future] = await run(
    11,
    (t) => t`select cancel_recurring_card_future(${futureContract},'Teste') as n`,
  );
  assert.equal(future.n, 3);
});
test("concurrent receipt uses the historical fee; balances reconcile; allows reversal only in open cash", async () => {
  const prof = uid(80);
  await sql`insert into professionals(id,name) values(${prof},'Profissional fictícia recorrente')`;
  await sql`insert into professional_commission_rules(professional_id,is_active,effective_from,commission_type,calculation_base,percentage,fixed_amount) values(${prof},true,'2000-01-01','percentage','net_after_fees',10,0)`;
  const id = await run(11, (t) => create(t, 74, prof));
  const [p] =
    await sql`select * from recurring_card_installments where contract_id=${id} and installment_number=1`;
  const at = new Date(Date.now() - 1000);
  try {
    await sql`update payment_method_fees set fee_percent=10 where id=${uid(16)}`;
    await assert.rejects(action(11, p.id, "receive", 0, at, null, null, null, false), /Confirme/);
    await assert.rejects(
      action(11, p.id, "receive", 0, new Date(Date.now() + 60000)),
      /data efetiva/,
    );
    const rows = await Promise.all(
      Array.from({ length: 5 }, () => action(11, p.id, "receive", 0, at)),
    );
    assert.equal(new Set(rows.map((r) => r.financial_entry_id)).size, 1);
    const e = rows[0].financial_entry_id;
    const [r] =
      await sql`select (select count(*)::int from financial_entries where recurring_card_installment_id=${p.id} and status='received') as entries,
      fe.charged_amount,fe.card_fee_amount,fe.net_amount,fp.amount as part,fp.fee_amount as part_fee,fp.net_amount as part_net,cm.amount as cash,pc.commission_amount as commission,pc.clinic_amount as clinic,ar.amount_received,
      fe.payment_fee_snapshot->'configuration'->>'fee_percent' as historical_pct,fp.payment_fee_snapshot->'configuration'->>'fee_percent' as split_config_pct,
      cm.cash_session_id as cash_id,pc.id as commission_id
      from financial_entries fe join financial_entry_payments fp on fp.financial_entry_id=fe.id join cash_movements cm on cm.financial_entry_id=fe.id join professional_commissions pc on pc.financial_entry_id=fe.id join accounts_receivable ar on ar.id=${p.receivable_id} where fe.id=${e}`;
    console.log("RECONCILIATION", JSON.stringify(r));
    assert.deepEqual(
      [
        r.entries,
        r.charged_amount,
        r.card_fee_amount,
        r.net_amount,
        r.part,
        r.part_fee,
        r.part_net,
        r.cash,
        r.commission,
        r.clinic,
        r.amount_received,
        r.historical_pct,
        r.split_config_pct,
      ],
      [
        1,
        "33.34",
        "1.16",
        "32.18",
        "33.34",
        "1.16",
        "32.18",
        "33.34",
        "3.22",
        "28.96",
        "33.34",
        "3.4900",
        "3.4900",
      ],
    );
    await sql`update professional_commissions set paid_amount=1 where id=${r.commission_id}`;
    await assert.rejects(action(11, p.id, "reverse", 1), /Reverta pagamentos/);
    await sql`update professional_commissions set paid_amount=0 where id=${r.commission_id}`;
    await sql`insert into professional_settlements(id) values(${uid(91)})`;
    await sql`insert into professional_settlement_items(settlement_id,commission_id) values(${uid(91)},${r.commission_id})`;
    await assert.rejects(action(11, p.id, "reverse", 1), /remova o fechamento/);
    await sql`delete from professional_settlement_items where settlement_id=${uid(91)}`;
    const [cashTotals] = await run(
      11,
      (t) =>
        t`select total_card,total_recurring_card,total_received from financial_cash_report where cash_session_id=${r.cash_id}`,
    );
    assert.equal(cashTotals.total_recurring_card, "33.34");
    assert(Number(cashTotals.total_card) >= 33.34);
    await run(11, (t) => t`select close_cash_session(${r.cash_id},0,'Fechamento fictício')`);
    const [closed] =
      await sql`select total_recurring_card,expected_cash,status from cash_sessions where id=${r.cash_id}`;
    assert.deepEqual(closed, {
      total_recurring_card: "33.34",
      expected_cash: "0.00",
      status: "closed",
    });
    await assert.rejects(action(11, p.id, "reverse", 1), /caixa fechado/);
    const [cash] =
      await sql`insert into cash_sessions(business_date,opened_by) values(${today()},${uid(11)}) returning id`;
    const [p2] =
      await sql`select id from recurring_card_installments where contract_id=${id} and installment_number=2`;
    await action(11, p2.id, "receive", 0, at);
    const reversed = await action(11, p2.id, "reverse", 1);
    assert.equal(reversed.state, "pending");
    assert.equal(reversed.financial_entry_id, null);
    await assert.rejects(action(11, p2.id, "reverse", 1), /parcela foi alterada/);
    const receivedAgain = await action(11, p2.id, "receive", 2, at);
    assert.equal(receivedAgain.state, "received");
    const [r2] =
      await sql`select count(*) filter(where status='received')::int as received,count(*) filter(where status='refunded')::int as refunded from financial_entries where recurring_card_installment_id=${p2.id}`;
    assert.deepEqual(r2, { received: 1, refunded: 1 });
    assert.ok(cash.id);
  } finally {
    await sql`update payment_method_fees set fee_percent=3.49 where id=${uid(16)}`;
  }
});
test("fee snapshot on receipt detail must match frozen applicable rate", async () => {
  const [r] =
    await sql`select fp.payment_fee_snapshot->'configuration'->>'fee_percent' as pct from financial_entry_payments fp join financial_entries fe on fe.id=fp.financial_entry_id where fe.recurring_card_installment_id is not null order by fe.created_at desc limit 1`;
  assert.equal(Number(r.pct), 3.49);
});

test("legacy single and mixed receipts succeed, and generic routes reject the reserved mode", async () => {
  const parts = [
    { method_code: "credit", amount: 60 },
    { method_code: "pix", amount: 40 },
  ];
  await run(
    11,
    (t) => t`select complete_appointment_financially(${uid(53)},2.01,true,'credit',1,'percent',50)`,
  );
  await run(
    11,
    (t) => t`select complete_appointment_financially_mixed(${uid(54)},${t.json(parts)},100)`,
  );
  await assert.rejects(
    run(
      11,
      (t) => t`select complete_appointment_financially(${uid(55)},100,true,'card_recurring',1)`,
    ),
    /parcela vinculada/,
  );
  const [single, split] = await sql`select appointment_id,charged_amount,card_fee_amount,net_amount
    from financial_entries where appointment_id in (${uid(53)},${uid(54)}) order by appointment_id`;
  assert.deepEqual(
    [single.charged_amount, single.card_fee_amount, single.net_amount],
    ["1.00", "0.03", "0.97"],
  );
  assert.deepEqual(
    [split.charged_amount, split.card_fee_amount, split.net_amount],
    ["100.00", "2.09", "97.91"],
  );
  const details =
    await sql`select fp.* from financial_entry_payments fp join financial_entries fe on fe.id=fp.financial_entry_id
    where fe.appointment_id=${uid(54)} order by fp.amount desc`;
  assert.deepEqual(
    details.map((d) => [d.amount, d.fee_amount, d.payment_fee_snapshot.fee]),
    [
      ["60.00", "2.09", 2.09],
      ["40.00", "0.00", 0],
    ],
  );
  await run(
    11,
    (t) =>
      t`select complete_appointment_financially(${uid(55)},100,false,null,1,null,0,'2028-01-31')`,
  );
  const [receivable] =
    await sql`select id from accounts_receivable where appointment_id=${uid(55)}`;
  await run(13, (t) => t`select receive_account_receivable(${receivable.id},'credit',now())`);
  await run(13, (t) => t`select reverse_account_receivable_payment(${receivable.id})`);
  const [ar] =
    await sql`select status, amount_received from accounts_receivable where id=${receivable.id}`;
  assert.deepEqual(ar, { status: "pending", amount_received: "0.00" });
});

test("fee changes preserve historical money and new receipt details; dashboard includes realized installments exactly once", async () => {
  await run(11, (t) => t`select set_payment_method_fee('credit',6.25,0,1,12,${today()})`);
  const [current] =
    await sql`select charged_amount,card_fee_amount,net_amount,payment_fee_snapshot from financial_entries where id=${historical.id}`;
  assert.deepEqual(current, {
    charged_amount: "100.00",
    card_fee_amount: "3.49",
    net_amount: "96.51",
    payment_fee_snapshot: null,
  });
  const received = await manual(11, "Nova entrada fictícia", 100);
  assert.equal(received.net_amount, "93.75");
  const [snapshot] =
    await sql`select payment_fee_snapshot from financial_entries where id=${received.id}`;
  assert.equal(snapshot.payment_fee_snapshot.configuration.fee_percent, 6.25);
  const daily = await run(
    11,
    (t) => t`select * from get_financial_dashboard(${today()},${today()})`,
  );
  const metrics = Object.fromEntries(daily.map(({ metric, value }) => [metric, value]));
  const [report] = await run(
    11,
    (t) => t`select sum(charged_amount) as gross,sum(net_amount) as net
    from financial_report_entries where status='received' and business_date=${today()}`,
  );
  assert.equal(metrics.received, report.gross);
  assert.equal(metrics.net_revenue, report.net);
  const [recurring] = await run(
    11,
    (t) => t`select count(*)::int as received,sum(net_amount) as net from financial_report_entries
    where payment_method_code='card_recurring' and status='received'`,
  );
  assert.deepEqual(recurring, { received: 2, net: "64.35" });
  const [byMethod] = await run(
    11,
    (t) => t`select quantity::int, gross_amount, fee_amount, net_amount, commission_amount
    from get_financial_report_breakdowns(${today()},${today()},_payment_method_id => (select id from payment_methods where code='card_recurring'))
    where section='payment_method'`,
  );
  assert.deepEqual(byMethod, {
    quantity: 2,
    gross_amount: "66.67",
    fee_amount: "2.32",
    net_amount: "64.35",
    commission_amount: "6.44",
  });
});

test("RLS scopes financial details to the professional's own entries; operators can read the schedule but not directly mutate it", async () => {
  await sql`update financial_access set professional_id=${uid(80)} where user_id=${uid(14)}`;
  await sql`insert into financial_access(user_id,role,professional_id) values(${uid(95)},'professional',${uid(51)})`;
  for (const [id, expected] of [
    [14, 3],
    [95, 2],
    [99, 0],
  ]) {
    const [row] = await run(
      id,
      (t) => t`select count(*)::int as count from financial_entry_payments`,
    );
    assert.equal(row.count, expected);
  }
  for (const id of [11, 12, 13]) {
    const [row] = await run(id, (t) => t`select get_recurring_card_overview() as schedule`);
    assert.ok(row.schedule.count > 0);
    await assert.rejects(
      run(id, (t) => t`update recurring_card_installments set gross_amount=0`),
      { code: "42501" },
    );
  }
  const [outsider] = await run(99, (t) => t`select get_recurring_card_overview() as schedule`);
  assert.deepEqual(outsider.schedule.rows, []);
  await assert.rejects(
    run(14, (t) => t`select recurring_card_lookups('Paciente')`),
    { code: "42501" },
  );
});

test("legacy contact link handles UUID, normalization, no match and ambiguity", async () => {
  for (const [id, name, phone, active] of [
    [201, "Teste Unico", "(85) 99999-0001", true],
    [202, "Teste Duplicado", "85999990002", true],
    [203, "Teste Duplicado", "85999990002", true],
    [204, "Teste Inativo", "85999990003", false],
  ]) {
    await sql.unsafe(
      "insert into clients(id,name,whatsapp,birth_date,is_active) values($1,$2,$3,'2000-01-01',$4)",
      [uid(id), name, phone, active],
    );
  }
  for (const [id, name, phone, client, expected] of [
    [211, "Outro Nome", "+85 (99999) 0001", null, uid(201)],
    [212, " teste unico ", "", null, uid(201)],
    [213, "Sem correspondencia", "85999990099", null, null],
    [214, "Teste Duplicado", "85999990002", null, null],
    [215, "Teste Inativo", "85999990003", null, null],
    [216, "Teste Duplicado", "", uid(201), uid(201)],
    [217, "Teste Duplicado", "", null, null],
    [218, "Sem correspondencia", "85999990002", null, null],
    [219, "Teste Unico", "85999990099", null, uid(201)],
  ]) {
    const [row] = await sql.unsafe(
      "insert into appointments(id,patient_name,patient_phone,client_id) values($1,$2,$3,$4) returning client_id",
      [uid(id), name, phone, client],
    );
    assert.equal(row.client_id, expected, "contact case " + id);
  }
});

test("finance and reception complete receipts through RPCs, but cannot edit agenda directly", async () => {
  const parts = [
    { method_code: "credit", amount: 60 },
    { method_code: "pix", amount: 40 },
  ];
  for (const [who, offset] of [
    [12, 230],
    [13, 240],
  ]) {
    for (const id of [offset, offset + 1, offset + 2, offset + 3]) {
      await sql.unsafe(
        "insert into appointments(id,client_id,professional_id,service_id,patient_name,status,user_id) values($1,$2,$3,$4,'Paciente ficticia','confirmado',$5)",
        [uid(id), uid(10), uid(51), uid(52), uid(99)],
      );
    }
    for (const assignment of [
      "status='atendido'",
      "custom_price=1",
      "scheduled_date=current_date+1",
    ]) {
      await assert.rejects(
        run(who, (t) =>
          t.unsafe("update appointments set " + assignment + " where id=$1", [uid(offset + 2)]),
        ),
        /não pode alterar/,
      );
    }
    await assert.rejects(
      run(who, (t) =>
        t.unsafe(
          "insert into private.finance_appointment_completion_context values(txid_current(),$1,$2)",
          [uid(offset + 2), uid(who)],
        ),
      ),
      { code: "42501" },
    );
    await run(who, (t) =>
      t.unsafe("select complete_appointment_financially($1,100,true,'credit',1)", [uid(offset)]),
    );
    await run(who, (t) =>
      t.unsafe("select complete_appointment_financially_mixed($1,$2::jsonb,100)", [
        uid(offset + 1),
        t.json(parts),
      ]),
    );
    await run(who, (t) =>
      t.unsafe("select complete_appointment_financially($1,100,false,null,1,null,0,'2028-01-31')", [
        uid(offset + 3),
      ]),
    );
    const entries = await sql.unsafe(
      "select status,charged_amount from financial_entries where appointment_id in ($1,$2,$3) order by appointment_id",
      [uid(offset), uid(offset + 1), uid(offset + 3)],
    );
    assert.deepEqual(
      entries.map((e) => [e.status, e.charged_amount]),
      [
        ["received", "100.00"],
        ["received", "100.00"],
        ["pending", "100.00"],
      ],
    );
    const [unmodified] = await sql.unsafe(
      "select status,custom_price from appointments where id=$1",
      [uid(offset + 2)],
    );
    assert.deepEqual(unmodified, { status: "confirmado", custom_price: null });
    const [ctx] = await sql.unsafe(
      "select count(*)::int as count from private.finance_appointment_completion_context",
    );
    assert.equal(ctx.count, 0);
    for (const outsider of [14, 99]) {
      await assert.rejects(
        run(outsider, (t) =>
          t.unsafe("select complete_appointment_financially($1,100,true,'credit',1)", [
            uid(offset + 2),
          ]),
        ),
        /Acesso insuficiente/,
      );
      await assert.rejects(
        run(outsider, (t) =>
          t.unsafe("select complete_appointment_financially_mixed($1,$2::jsonb,100)", [
            uid(offset + 2),
            t.json(parts),
          ]),
        ),
        /Acesso insuficiente/,
      );
    }
  }
});
