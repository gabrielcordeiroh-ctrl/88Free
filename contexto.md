# Contexto do projeto 88Free para agentes de IA

Este arquivo resume o projeto, as decisões já tomadas e as convenções de trabalho. Vale para qualquer agente e qualquer modelo (Claude Code, Codex, Cursor, Copilot e outros). Leia antes de cada tarefa neste repositório e siga as seções "Fluxo de trabalho", "Front-end", "Qualidade e observabilidade" e "Redação" antes de cada ação. A referência completa do banco está em `Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md` e o histórico da revisão de dezembro em `Documentação_88_free/ALTERACOES_2026-12-02.md`.

## Projeto

A 88Free liga trabalhadores autônomos a estabelecimentos para diárias de trabalho (Serviços Gerais, Garçom, Operador de Caixa e Repositor). Este repositório é só o backend: Supabase com PostgreSQL 17. O app é Flutter e não está aqui. Toda regra de negócio fica no banco, em triggers, políticas RLS e funções RPC.

Papéis no app:

- Trabalhador: linha em `profiles`, mesmo id do `auth.users`.
- Contratante (ADM): dono de uma linha em `estabelecimentos` (`dono_id`).
- Sistema: service_role, SQL Editor e funções `SECURITY DEFINER`.

## Estado atual

- As correções da revisão e as funcionalidades novas entraram na `main` em 2 de dezembro de 2026 (merge da branch `correcoes-e-novas-regras`). As migrations novas ainda não foram aplicadas no projeto remoto do Supabase.
- 122 verificações passam nos 6 testes de `supabase/snippets/`.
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
- Ordem de execução no INSERT: triggers BEFORE (em ordem alfabética do nome), depois o WITH CHECK do RLS, depois as UNIQUE. Por isso uma checagem de "aceitar em nome próprio" fica também na trigger `validar_nova_alocacao`, para o erro certo aparecer primeiro.
- `valor_pagamento` é só o valor do trabalhador. Taxa de urgência, adicional de clima e hora extra ficam em colunas próprias. Receita da 88Free vai para `receitas_plataforma`.
- Saldo = `entrada_diaria` + `adicional_clima` + `hora_extra` + `estorno` − `saque` − `taxa` (`interno.saldo_trabalhador`). Débitos são serializados com `pg_advisory_xact_lock` por trabalhador.
- Saque só por `solicitar_saque`. INSERT direto em `transacoes_financeiras` pelo app é bloqueado.
- Anti-CLT: diferença mínima de 2 dias entre diárias no mesmo estabelecimento e no máximo 14 em qualquer período de 30 dias. A regra de 3 dias foi descartada porque tornava o limite de 14 inalcançável.
- Diária: `confirmado` → `em_andamento` (só pelo ponto) → `pago` (com jornada encerrada). `cancelado` e `pago` são finais. `cancelado_por` é preenchido pelo banco.
- Uma alocação ativa por vaga (índice parcial `uq_diarias_uma_ativa_por_vaga`).
- CPF e CNPJ ausentes viram NULL. UNIQUE com NULLs distintos, de propósito.
- Views usam `security_invoker = true`.
- Integrações externas (clima, gateways, push) não rodam no banco. A extensão `http` foi removida. Funções para jobs externos só aceitam a service_role.

## Testes

Cada arquivo roda entre `BEGIN` e `ROLLBACK` e define funções em `pg_temp`:

- `pg_temp.como(uuid)` simula o usuário logado (papel `authenticated` e JWT). `pg_temp.como(NULL)` volta ao papel do sistema.
- `pg_temp.confere(condicao, descricao)` falha com `FALHOU` se a condição for falsa.
- `pg_temp.espera_erro(sql, trecho_da_mensagem, descricao)` exige que o SQL falhe com a mensagem esperada.

Ids passam entre comandos com `set_config('t.nome', valor, true)` e `current_setting('t.nome')`. Ids fixos da seed: `11111111-...` João (trabalhador), `33333333-...` Maria (trabalhadora), `22222222-...` dono da Padaria Central.

Regra nova pede teste novo ou verificação nova num arquivo existente. Rode todos os testes antes de propor commit.

## Redação

Todo texto (documentação, mensagens de commit, comentários longos, respostas ao usuário) segue o guia de redação do usuário, em português do Brasil, tom neutro e enciclopédico:

- Sem travessão (—) e evitar ponto e vírgula. Dois pontos só antes de listas.
- Negrito só no termo definido na primeira frase. Sem emoji.
- Títulos em sentence case e sem artigo no início ("Servidor TR-069", e não "O Servidor TR-069").
- Palavras proibidas: crucial, essencial, fundamental, robusto, inovador, significativo, abrangente, eficiente, poderoso, valioso, cenário e panorama no sentido figurado, destacar, ressaltar, potencializar, contribuir para, além disso, adicionalmente, portanto, contudo, notavelmente, garantir, insight, sinergia.
- Sem "não apenas X, mas também Y", sem trios de adjetivos, sem gerúndio no fim da frase, sem "é importante notar", sem atribuições vagas.
- Frases curtas, números concretos e o mesmo termo repetido em vez de sinônimos.

## Fluxo de trabalho

Repositório: https://github.com/gabrielcordeiroh-ctrl/88Free. Toda tarefa passa por issue e pull request. O merge na `main` é o que libera o deploy.

1. Antes de começar, crie uma issue no GitHub para a tarefa, com um dos rótulos `correção`, `melhoria` ou `nova função`. A issue descreve o problema ou o objetivo, os critérios de aceite e os arquivos afetados. Uma issue por tarefa.
2. Crie uma branch a partir da `main` atualizada com o nome `tipo/numero-descricao`, por exemplo `correcao/12-saldo-negativo`, `melhoria/15-indice-vagas` ou `funcao/18-chat`.
3. Faça os commits na branch. Nunca faça commit direto na `main`.
4. Abra um pull request para a `main`. A descrição menciona a issue com `Closes #numero`, resume a mudança, lista os testes rodados e aponta o impacto no app e no deploy (migration nova, variável de ambiente, passo manual).
5. O merge só acontece depois de testes e verificações passando e com aprovação do usuário.
6. Mudança no banco remoto (`supabase db push`) só depois do merge e com confirmação do usuário.

Com o GitHub CLI (`gh`) os comandos são `gh issue create --label "<rótulo>"` e `gh pr create --base main --body "Closes #<numero> ..."`. Sem o `gh` autenticado, peça ao usuário para rodar `gh auth login`. Se não for possível usar issue e PR, diga isso ao usuário antes de seguir por outro caminho.

## Front-end

Estas regras valem para o app e para qualquer interface do sistema.

- Siga os princípios de movimento do repositório https://github.com/kyzelantos/design-principles (skill "motion principles"). Leia o repositório antes de criar ou alterar uma tela.
- Toda tela e todo componente que carrega dados tem skeleton enquanto espera.
- Listas, imagens e telas fora da primeira dobra usam carregamento sob demanda (lazy loading).
- Todo elemento tem animação de entrada, de saída, de carregamento e de progresso, suave e coerente com os princípios de movimento.
- Respeite a preferência de movimento reduzido do sistema operacional.

## Qualidade e observabilidade

Adote o que a tarefa pedir, e registre na issue o que foi incluído:

- Observabilidade: Sentry, Datadog, New Relic ou OpenTelemetry para erros, logs, métricas e traces.
- Lint e arquitetura: arch-contract para regras de dependência entre camadas, Biome para lint e formatação, commitlint para mensagens de commit, Knip para código e dependências sem uso, Stryker para teste de mutação.
- Testes: unitários e de integração em toda regra nova, end-to-end com Playwright nos fluxos principais, cobertura publicada no Codecov.
- No banco, os testes ficam em `supabase/snippets/` (ver "Testes").
