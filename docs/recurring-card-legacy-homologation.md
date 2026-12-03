# PR #6 — correções após homologação

A proposta não foi aplicada em produção. Marcador privado limitado à transação, usuário e atendimento, com lista explícita de campos. Testes isolados reproduzem os gatilhos legados, com identidades simuladas.

- Histórico reportado: 141 registros remotos, 87 arquivos executáveis, versões e hashes divergentes. Não executar db push, migration repair ou reaplicar migrações antigas com base apenas em nomes.
- Conferir definições atuais, proprietários das RPCs (postgres), privilégios e dependências em instância equivalente antes de aplicar a proposta transacional.
- Confirmar ponto de recuperação, totais e permissões com JWTs reais antes da publicação. Não criar ambiente pago nem alterar produção sem autorização.
