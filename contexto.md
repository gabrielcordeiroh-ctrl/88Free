# Contexto do projeto 88Free para o Claude Code

Este arquivo resume o projeto, as decisões já tomadas e as convenções de trabalho. Leia antes de qualquer tarefa neste repositório. A referência completa do banco está em `Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md`. O histórico da revisão de dezembro está em `Documentação_88_free/ALTERACOES_2026-12-02.md`, e o do alinhamento com o documento oficial do MVP em `Documentação_88_free/ALTERACOES_2026-12-10.md`.

## Projeto

A 88Free liga trabalhadores autônomos a estabelecimentos para diárias de trabalho (Serviços Gerais, Garçom, Operador de Caixa e Repositor). Este repositório é só o backend: Supabase com PostgreSQL 17. O app é Flutter e não está aqui. Toda regra de negócio fica no banco, em triggers, políticas RLS e funções RPC.

Papéis no app:

- Trabalhador: linha em `profiles`, mesmo id do `auth.users`.
- Contratante (ADM): dono de uma linha em `estabelecimentos` (`dono_id`).
- Sistema: service_role, SQL Editor e funções `SECURITY DEFINER`.

## Estado atual

Atualizado em 10 de dezembro de 2026.

- Branch `feat/36-alinhamento-documento` (Issue #36, ainda sem commit) alinha o banco ao documento oficial do MVP: taxa de intermediação de 15% retida do valor-base, taxa de urgência repassada ao trabalhador, seguro de acidentes por turno, estado online do trabalhador (Issue #25) e match com broadcast da vaga nova para os candidatos online (decisão da Issue #29). Migrations `20261210000000` a `20261210000300` e teste `teste_07_taxa_seguro_match.sql`.
- O documento oficial de alinhamento do MVP (`88free - Resumo para Gabriel e Cauã.pdf`) e a planilha de acompanhamento enviada aos sócios (`88free - Acompanhamento - Gabriel.xlsx`) ficam na raiz do repositório. O PDF é a fonte das regras de taxa, match e seguro. O repositório é público, então esses arquivos também são.

- As correções da revisão e as funcionalidades novas entraram na `main` em 2 de dezembro de 2026 (merge da branch `correcoes-e-novas-regras`).
- O PR #14 entrou na `main` em 2 de dezembro de 2026 e fechou as Issues #3 (índice em `vagas.funcao_id`) e #13 (GRANTs de tabela explícitos).
- 128 verificações passam nos 6 testes de `supabase/snippets/`, depois de `supabase db reset` com a CLI 2.106.0 e a imagem `supabase/postgres` 17.6.1.134.
- Nenhuma migration de dezembro (`20261202000000` a `20261202000600`) foi aplicada no projeto remoto do Supabase. Isso é a Issue #5. Antes do `supabase db push`, rodar `supabase migration list` e conferir a migration `20260910010530`, que apareceu no histórico de um banco local e não existe no repositório. Se ela estiver no remoto, o push pode ser recusado.
- O PR #2 entrou na `main` em 5 de dezembro de 2026 e fechou a Issue #1 (fluxo de Issues e PRs para agentes). As regras dele estão na seção "Git, Issues e PRs".
- O PR #15 entrou na `main` em 5 de dezembro de 2026 com esta seção atualizada e os arquivos da Issue #12.
- Nenhum PR aberto.
- Issues abertas: #4 (app Flutter), #5 (migrations no remoto), #6 a #10 (clima, gateway de pagamento, PIX de saque, uniforme e push, que esperam a escolha de provedor pelo usuário), #11 (premissas dos parâmetros) e #12 (`ENDPOINTS_PLAN.md` e SQL solto).
- Os arquivos da Issue #12 (`Documentação_88_free/ENDPOINTS_PLAN.md`, `supabase/politicas_rls.sql` e `supabase/regras_negocio.sql`) estão no Git só para revisão. Eles não seguem as convenções deste arquivo (sem `SET search_path = ''`, status e nomes que não existem no schema atual) e ficam fora de `supabase/migrations/`, então não são aplicados. Não aplicar antes da revisão da Issue #12.
- Pendente no app Flutter: adaptar o app às mudanças listadas em "Impacto no app" de `ALTERACOES_2026-12-02.md`.
- Pendente fora do banco: job da API de clima, gateway de pagamento, PIX de saque, logística de uniforme e envio de push.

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
- CPF e CNPJ ausentes viram NULL. UNIQUE com NULLs distintos, de propósito.
- Views usam `security_invoker = true`.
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

Todo texto (documentação, mensagens de commit, comentários longos, respostas ao usuário) segue o guia de redação do usuário, em português do Brasil, tom neutro e enciclopédico:

- Sem travessão (—) e evitar ponto e vírgula. Dois pontos só antes de listas.
- Negrito só no termo definido na primeira frase. Sem emoji.
- Títulos em sentence case e sem artigo no início ("Servidor TR-069", e não "O Servidor TR-069").
- Palavras proibidas: crucial, essencial, fundamental, robusto, inovador, significativo, abrangente, eficiente, poderoso, valioso, cenário e panorama no sentido figurado, destacar, ressaltar, potencializar, contribuir para, além disso, adicionalmente, portanto, contudo, notavelmente, garantir, insight, sinergia.
- Sem "não apenas X, mas também Y", sem trios de adjetivos, sem gerúndio no fim da frase, sem "é importante notar", sem atribuições vagas.
- Frases curtas, números concretos e o mesmo termo repetido em vez de sinônimos.
- Usar "é", "são", "tem" em vez de "serve como", "atua como", "representa um marco", "possui", "destaca-se como".
- Sem saudação ou despedida de carta. Prosa em vez de lista quando a lista tiver poucos itens.

## Git, Issues e PRs

- Repositório: https://github.com/gabrielcordeiroh-ctrl/88Free
- Toda tarefa (correção, melhoria ou nova função) tem uma Issue no GitHub antes do início do trabalho. A Issue leva o rótulo `bug` (correção), `enhancement` (melhoria), `nova-funcao` ou `documentation` e descreve o problema, a regra de negócio envolvida e o critério de aceite.
- Cada Issue tem uma branch própria a partir da `main`, com o nome `tipo/N-descricao-curta` (ex.: `fix/12-saldo-negativo`, `feat/15-pix-saque`, `docs/18-fluxo-prs`). Nunca trabalhar direto na `main`.
- A entrega vai por Pull Request para a `main`. A descrição do PR menciona a Issue com `Closes #N`, resume a mudança e lista os testes rodados. O deploy (aplicar migrations no Supabase remoto) só ocorre depois do merge do PR.
- Mensagens de commit citam a Issue (`#N`).
- Commit, push, abertura de PR e merge só quando o usuário pedir.
- Sem a CLI `gh` disponível, o agente escreve o texto da Issue e do PR para o usuário criar no site.

## App Flutter (front)

O app não está neste repositório, mas as regras valem para qualquer agente que trabalhe nele:

- Seguir os princípios de movimento da skill `design-principles` (github.com/kyzelantos/design-principles).
- Toda tela e todo componente que carrega dados tem skeleton durante o carregamento, carregamento sob demanda (lazy loading) de listas e imagens e animação de entrada, saída e progresso.

## Qualidade e observabilidade

Quando o código pedir, o projeto adota:

- Observabilidade: Sentry para erros e OpenTelemetry para traces. Datadog ou New Relic só com decisão do usuário, por custo.
- Lint e análise estática: Biome e Knip em código TypeScript (Edge Functions), `flutter analyze` com regras estritas no app e checagem de contrato de arquitetura (arch-contract) entre camadas.
- Testes: testes SQL de `supabase/snippets/` no banco, testes unitários e de integração no app, Playwright para fluxos end-to-end em interface web, Stryker para teste de mutação e Codecov para cobertura no CI.

Ferramenta nova entra por Issue e PR próprios, como qualquer tarefa.
