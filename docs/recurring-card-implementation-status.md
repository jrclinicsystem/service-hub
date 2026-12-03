# Cartão recorrente — implementação parcial

Não publicado. Nenhuma transação de paciente foi realizada. Nenhuma migração foi aplicada.

## Arquitetura inspecionada

- O cliente da aplicação aponta para o banco externo do JR Clinic; as ferramentas de migração apontam para outro banco. A estrutura do banco externo foi consultada em modo somente leitura.
- Taxas já existem em `payment_method_fees`, calculadas por `calculate_payment_fee`. Valores brutos, taxas e líquidos já existem em `financial_entries` e nos detalhes de pagamentos mistos.
- O recebimento e estorno genéricos identificam lançamentos por agendamento/sala ou correspondência aproximada. Isso não identifica com segurança parcelas recorrentes; o SQL proposto usa vínculos explícitos.
- Caixa fechado, comissões pagas e comissões em fechamento devem continuar bloqueando alterações. O SQL proposto mantém essas restrições, sem integração com operadora e sem armazenamento de cartão.

## Código adicionado

- `src/lib/recurring-card.ts`: valores em centavos, cálculo de taxas, divisão do total, datas com dia âncora e estados derivados.
- `src/lib/recurring-card.test.ts`: testes unitários dos valores e datas solicitados.
- `src/components/payment-fee-preview.tsx`: prévia consultando o calculador existente; ainda não conectada aos formulários.
- `docs/production-migrations/20261203220000_recurring_card_finance.sql`: proposta aditiva com modalidade, snapshots, contratos, parcelas, permissões financeiras e ações transacionais. **Ainda não validada em PostgreSQL; não aplicar antes dessa validação.**
- Dependência de desenvolvimento `@electric-sql/pglite` preparada para testes isolados; testes PostgreSQL ainda não escritos.

## Pendências antes de disponibilizar

1. Revisar e testar o SQL em PostgreSQL isolado, incluindo concorrência/idempotência, recusa sem receita, snapshots sem retroatividade, comissões e caixa fechado.
2. Confirmar as definições completas dos calculadores e políticas do banco real; a estrutura exposta não inclui os corpos dessas funções.
3. Conectar prévias aos fluxos de atendimento, misto, entrada manual e contas a receber; incluir modalidade no seletor de taxas e validação de 0 a 100.
4. Implementar a seção de recorrências: cadastro, busca, filtros, totais, próximas cobranças, confirmação, recusa, reagendamento, edição futura, cancelamento e estorno.
5. Validar telas desktop/mobile e o fluxo autenticado com dados exclusivos de teste, sem transações reais.
6. Aplicar a migração somente através da ferramenta conectada ao banco correto, validar compilação completa e publicar apenas após validação.

O trabalho foi interrompido por falta de créditos antes dessas etapas; a funcionalidade ainda não está disponível à clínica.