# Contexto do projeto 88Free para o Claude Code

Este arquivo resume o projeto, as decisões já tomadas e as convenções de trabalho. Leia antes de qualquer tarefa neste repositório. A referência completa do banco está em `Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md`. O histórico da revisão de dezembro está em `Documentação_88_free/ALTERACOES_2026-12-02.md`, e o do alinhamento com o documento oficial do MVP em `Documentação_88_free/ALTERACOES_2026-12-10.md`.

## Projeto

A 88Free liga trabalhadores autônomos a estabelecimentos para diárias de trabalho (Serviços Gerais, Garçom, Operador de Caixa e Repositor). Este repositório é só o backend: Supabase com PostgreSQL 17. O app é Flutter e não está aqui. Toda regra de negócio fica no banco, em triggers, políticas RLS e funções RPC.

Papéis no app:

- Trabalhador: linha em `profiles`, mesmo id do `auth.users`.
- Contratante (ADM): dono de uma linha em `estabelecimentos` (`dono_id`).
- Sistema: service_role, SQL Editor e funções `SECURITY DEFINER`.

## Estado atual

Atualizado em 14 de dezembro de 2026.

- A `main` tem as correções de 2 de dezembro de 2026 (migrations `20261202000000` a `20261202000600`), o fluxo de Issues e PRs (PR #2) e os arquivos da Issue #12 só para revisão (PR #15).
- PRs abertos, em ordem de merge. Cada branch sai da anterior, então o merge nessa ordem não tem conflito:
  1. #37 (Issues #36 e #25): taxa de intermediação de 15%, repasse da urgência, seguro do turno, estado online e match com broadcast. Migrations `20261210000000` a `20261210000300` e `teste_07`.
  2. #40 (Issue #38): CI com os testes SQL.
  3. #41 (Issue #39): `AGENTS.md` novo, `CLAUDE.md` carregando `AGENTS.md` e `contexto.md`.
  4. Issue #18: `documento_disponivel` e `teste_08`. A seed passou a usar CPF e CNPJ com dígito verificador certo (João 123.456.789-09, Padaria 12.345.678/0001-95).
  5. Issue #22: tabela `contratos`, bucket `contratos` e `teste_09`.
  6. Issue #12: `ENDPOINTS_PLAN.md` reescrito a partir das funções e GRANTs atuais. `supabase/politicas_rls.sql` e `supabase/regras_negocio.sql` saíram do repositório.
  7. Issue #45: `notificacoes` na publicação `supabase_realtime`, para o pop-up de vaga nova.
  8. Issue #19: modelo de Issue "Dúvida sobre regra do banco", com o rótulo `question`.
- Com a CLI 2.106.0 e a imagem `supabase/postgres` 17.6.1.134, os 7 testes de `supabase/snippets/` passam com 184 verificações na branch do #37.
- Nenhuma migration de dezembro foi aplicada no projeto remoto do Supabase (Issue #5). Antes do `supabase db push`, rodar `supabase migration list` e conferir a migration `20260910010530`, que apareceu no histórico de um banco local e não existe no repositório. Se ela estiver no remoto, o push pode ser recusado.
- O documento oficial de alinhamento do MVP (`88free - Resumo para Gabriel e Cauã.pdf`) e a planilha de acompanhamento (`88free - Acompanhamento - Gabriel.xlsx`) ficam na raiz do repositório a partir do #37. O PDF é a fonte das regras de taxa, match e seguro. O repositório é público, então esses arquivos também são.
- Issues que esperam decisão do usuário: #6 a #10 (provedor de clima, gateway de pagamento, PIX, uniforme e push), #11 (premissas dos parâmetros) e #21 (PDF assinado no gov.br).
- Issues do app Flutter (#4, #26 a #35) e do validador (#20, #23, #24) dependem da branch `feat/validador-contratos`, que não está no GitHub (Issue #20).

## Estrutura

| Caminho | Conteúdo |
|---|---|
| `supabase/migrations/20260910004207_schema_corrigido.sql` | Schema-base de setembro. Não editar |
| `supabase/migrations/20261202000000_tipos.sql` | Enums novos e valores de enum |
| `supabase/migrations/20261202000100_estrutura.sql` | Colunas, tabelas, schema `interno`, RLS e GRANT de coluna |
| `supabase/migrations/20261202000200_regras_cadastro_vagas_diarias.sql` | Cadastro, vagas, diárias, anti-CLT, notificações, avaliações |
| `supabase/migrations/20261202000300_ponto_hora_extra_clima.sql` | Ponto digital, hora extra e clima |
| `supabase/migrations/20261202000400_financeiro_saque_uniforme.sql` | Saldo, saque, uniforme, fechamento da diária |
| `supabase/migrations/20261202000500_indice_vagas_funcao.sql` | Índice em `vagas.funcao_id` |
| `supabase/migrations/20261202000600_grants_tabelas.sql` | GRANTs de tabela explícitos no schema `public` |
| `supabase/migrations/20261210000000_tipos_alinhamento.sql` | Valores de enum do alinhamento (Issue #36) |
| `supabase/migrations/20261210000100_taxa_intermediacao.sql` | Taxa de intermediação de 15% e repasse da urgência |
| `supabase/migrations/20261210000200_seguro_turno.sql` | Seguro de acidentes pessoais por turno |
| `supabase/migrations/20261210000300_match.sql` | Perfil técnico, disponibilidade e match |
| `supabase/migrations/20261214000000_documento_disponivel.sql` | `documento_disponivel` para o app conferir CPF ou CNPJ antes do `signUp` |
| `supabase/migrations/20261214000100_contratos.sql` | Tabela `contratos` e bucket privado `contratos` |
| `supabase/migrations/20261214000200_realtime_notificacoes.sql` | `notificacoes` na publicação `supabase_realtime` |
| `Documentação_88_free/ENDPOINTS_PLAN.md` | Chamadas do app ao Supabase, com exemplos em Dart |
| `supabase/seed.sql` | Seed local (usuários com senha `senha123`) |
| `supabase/snippets/teste_0N_*.sql` | Testes em SQL |

## Comandos

```bash
supabase start
supabase db reset          # aplica migrations e seed, apaga dados locais
for f in supabase/snippets/teste_*.sql; do
  docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < "$f"
done
```

O container do banco se chama `supabase_db_<project_id>`, e o `project_id` em `supabase/config.toml` é `88Free`. Numa máquina com dados locais que não podem ser perdidos, teste numa cópia do repositório com outro `project_id` e rode `supabase stop --no-backup` só nessa cópia.

Não rodar `supabase db reset` nem `supabase db push` sem pedir confirmação ao usuário.

## Convenções do SQL

- Mudança nova vai em migration nova (`AAAAMMDDHHMMSS_nome.sql`). Não editar migrations já aplicadas.
- Migrations idempotentes: `IF NOT EXISTS`, `CREATE OR REPLACE`, `DROP ... IF EXISTS` antes de recriar trigger e política.
- `ALTER TYPE ... ADD VALUE` fica numa migration separada, porque o valor novo não pode ser usado na mesma transação.
- Toda função tem `SET search_path = ''` e nomes qualificados (`public.vagas`, `extensions.ST_DWithin`, `auth.uid()`).
- Funções auxiliares ficam no schema `interno`, que a API não expõe. As de política são `SECURITY DEFINER` para evitar recursão de RLS.
- Comentários e mensagens de erro em português.
- Valores de negócio (percentuais, taxas, limites, raio) ficam na tabela de linha única `parametros_plataforma` e são lidos por `interno.parametros()`. Não fixar números no código.
- Datas de negócio são comparadas no horário de Brasília com `interno.data_local()`.
- Função RPC nova ou GRANT de coluna novo para o app entra também em `Documentação_88_free/ENDPOINTS_PLAN.md`, com o exemplo da chamada em Dart.

## Decisões de arquitetura

- `interno.eh_cliente()` compara `current_user` com `anon` e `authenticated` para separar comando do app de comando do sistema. Ela não pode ser `SECURITY DEFINER`, senão sempre devolve falso. Triggers que usam essa distinção também não podem ser `SECURITY DEFINER` (ex.: `calcular_valores_vaga`, `cancelar_alocacao_da_vaga`).
- A escrita do app é limitada por GRANT de coluna, além do RLS. Ao criar coluna que o app escreve, conceda o GRANT dela.
- Tabela ou view nova em `public` precisa de GRANT explícito (`SELECT` para `anon` e `authenticated`, `ALL` para `service_role`). A partir da imagem `supabase/postgres` 17.6.1.134, o privilégio padrão não dá mais `SELECT` nem escrita a esses papéis. Ver `20261202000600_grants_tabelas.sql`.
- Ordem de execução no INSERT: triggers BEFORE (em ordem alfabética do nome), depois o WITH CHECK do RLS, depois as UNIQUE. Por isso uma checagem de "aceitar em nome próprio" fica também na trigger `validar_nova_alocacao`, para o erro certo aparecer primeiro.
- Taxa de intermediação: 15% (`taxa_intermediacao_percentual`) retidos do valor-base de toda diária. É a única receita da 88Free por diária, além da retenção de clima. O percentual fica gravado na vaga na publicação e não tem desconto de uniformizado. Fonte: documento oficial de alinhamento do MVP.
- `valor_pagamento` é o valor-base. O trabalhador recebe valor-base − 15% + taxa de urgência + adicional de clima (se ruim no dia) + horas extras. A taxa de urgência (20% em vaga com menos de 48 h) é paga pelo estabelecimento e repassada ao trabalhador como `adicional_urgencia`. Exemplo: diária urgente de R$ 100 dá R$ 105 ao trabalhador, R$ 120 ao estabelecimento e R$ 15 à 88Free.
- Saldo = `entrada_diaria` + `adicional_clima` + `adicional_urgencia` + `hora_extra` + `estorno` − `saque` − `taxa` (`interno.saldo_trabalhador`). `entrada_diaria` já é o valor líquido. Débitos são serializados com `pg_advisory_xact_lock` por trabalhador.
- Saque só por `solicitar_saque`. INSERT direto em `transacoes_financeiras` pelo app é bloqueado.
- Anti-CLT: diferença mínima de 2 dias entre diárias no mesmo estabelecimento e no máximo 14 em qualquer período de 30 dias. A regra de 3 dias foi descartada porque tornava o limite de 14 inalcançável.
- Diária: `confirmado` → `em_andamento` (só pelo ponto) → `pago` (com jornada encerrada). `cancelado` e `pago` são finais. `cancelado_por` é preenchido pelo banco.
- Uma alocação ativa por vaga (índice parcial `uq_diarias_uma_ativa_por_vaga`).
- CPF e CNPJ ausentes viram NULL. UNIQUE com NULLs distintos, de propósito. O dígito verificador só é conferido em `documento_disponivel`, que o app chama antes do `signUp`.
- Views usam `security_invoker = true`.
- Tabela que o app escuta em tempo real entra na publicação `supabase_realtime` por migration. Hoje só `notificacoes`.
- Contratos: só a service_role escreve em `contratos`. O app sobe o PDF no bucket `contratos`, na pasta `<trabalhador_id>/`. Políticas do bucket ficam em `storage.objects` na mesma migration. Colunas de `storage.buckets` criadas pelo serviço de Storage (`allowed_mime_types`, `file_size_limit`) não existem no `supabase db start` sem o Storage, então a migration testa a coluna antes de usar.
- Seguro do turno: um registro em `seguros_turno` por diária, criado no aceite. A cobertura começa na confirmação do início e termina no encerramento da jornada. A apólice vem de um job externo da service_role.
- Match: candidato é quem declarou a função, está online, está no raio, não tem outra diária no horário e passa no anti-CLT. A vaga nova vai em broadcast para todos os candidatos, e o primeiro que aceita leva. A pontuação só ordena listas. Pesos em `parametros_plataforma`, cálculo em `interno.candidatos_match`. As regras anti-CLT ficam em `interno.conflito_intervalo_anti_clt` e `interno.maximo_diarias_janela_30_dias`, usadas pelo aceite e pelo match. A alocação continua sendo o aceite do trabalhador.
- Integrações externas (clima, gateways, push) não rodam no banco. A extensão `http` foi removida. Funções para jobs externos só aceitam a service_role.

## Testes

Cada arquivo roda entre `BEGIN` e `ROLLBACK` e define funções em `pg_temp`:

- `pg_temp.como(uuid)` simula o usuário logado (papel `authenticated` e JWT). `pg_temp.como(NULL)` volta ao papel do sistema.
- `pg_temp.confere(condicao, descricao)` falha com `FALHOU` se a condição for falsa.
- `pg_temp.espera_erro(sql, trecho_da_mensagem, descricao)` exige que o SQL falhe com a mensagem esperada.

Ids passam entre comandos com `set_config('t.nome', valor, true)` e `current_setting('t.nome')`. Ids fixos da seed: `11111111-...` João (trabalhador), `33333333-...` Maria (trabalhadora), `22222222-...` dono da Padaria Central.

Regra nova pede teste novo ou verificação nova num arquivo existente. Rode todos os testes antes de propor commit.

A CI do GitHub Actions (`.github/workflows/ci.yml`) sobe o banco com `supabase db start` (CLI 2.106.0) e roda todos os `teste_*.sql` em cada PR. PR com CI vermelha não entra na `main`.

## Redação

Todo texto (documentação, Issues, PRs, commits, comentários longos, mensagens de interface e respostas ao usuário) segue a seção "Estilo de escrita" do `AGENTS.md`, em português do Brasil.

## Git, Issues e PRs

- Repositório: https://github.com/gabrielcordeiroh-ctrl/88Free
- O fluxo de Issue, branch, PR e merge está no `AGENTS.md`, seção "Fluxo de trabalho com GitHub".
- A descrição do PR resume a mudança e lista os testes rodados. O deploy (aplicar migrations no Supabase remoto) só ocorre depois do merge do PR.
