# Cartão recorrente

O Financeiro permite cadastrar contratos e controlar as parcelas a partir da aba Recorrências. A recepção tem acesso ao painel na sua área financeira. As parcelas são contas a receber até a confirmação explícita do pagamento. O sistema registra essa confirmação e o estorno, sem iniciar cobranças na operadora ou armazenar dados de cartão.

- Cada contrato guarda a versão da taxa vigente para 1x no momento do cadastro. A taxa e o valor líquido de uma parcela também ficam registrados no recebimento e no detalhe do pagamento.
- A criação usa uma chave idempotente. As ações nas parcelas verificam a revisão e serializam mudanças concorrentes. Um recebimento usa o caixa aberto da data efetiva. O bruto aparece na conciliação, o líquido no resultado financeiro e a comissão segue a regra vigente na data efetiva.
- O admin, o financeiro e a recepção gerenciam contratos e parcelas. A configuração de taxas continua reservada ao admin e ao financeiro. O acesso de profissionais aos detalhes de pagamentos fica limitado às próprias entradas.

## Testes locais

A fixture contém definições públicas necessárias à suíte e registros fictícios. Use duas bases vazias e descartáveis em PostgreSQL local, com nomes iniciados por `jr_recurring_`. A suíte de navegador roda no Chromium e intercepta as chamadas externas. Os fluxos de recorrência usam as RPCs da base local pela interceptação. A sessão do Supabase Auth é simulada.

```bash
bun install --frozen-lockfile
bunx playwright install chromium
bunx vitest run src
bun test tests
bun run build
bunx tsc --noEmit
JR_TEST_DATABASE_URL=postgres://USER:PASSWORD@127.0.0.1/jr_recurring_sql node --test tests/recurring-card.integration.mjs
JR_TEST_DATABASE_URL=postgres://USER:PASSWORD@127.0.0.1/jr_recurring_browser node --test tests/recurring-card.browser.mjs
```

A migração permanece em `docs/production-migrations/20261203220000_recurring_card_finance.sql`. Antes de aplicá-la, compare o esquema e o histórico com o projeto usado pela aplicação e valide a publicação em uma instância de homologação Supabase com contas de teste. A suíte local cobre PostgreSQL e RLS, com uma fixture reduzida dos serviços externos.
