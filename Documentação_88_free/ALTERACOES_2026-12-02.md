# Alterações de 2 de dezembro de 2026

Este documento descreve o que mudou no backend da 88Free no commit `6534878` (branch `correcoes-e-novas-regras`). A referência completa do banco, com todas as regras em vigor, está em [DOCUMENTACAO_BANCO_88FREE.md](DOCUMENTACAO_BANCO_88FREE.md).

O commit tem duas partes. A primeira corrige 13 problemas encontrados na revisão do schema de setembro. A segunda acrescenta o adicional de clima, a taxa de saque fora da janela, a venda de uniforme, o ponto digital e a hora extra.

## Resumo

| Área | Antes | Depois |
|---|---|---|
| Seed de teste | Migration que iria para produção no `db push` | `supabase/seed.sql`, usado só no `db reset` local |
| Dados pessoais | Qualquer usuário logado lia CPF, telefone e e-mail de todos | Cada um lê o próprio perfil. O contratante lê o trabalhador com quem tem diária ativa ou paga nos últimos 30 dias |
| Valor da vaga | `valor_pagamento` somava os 20% de urgência, e tudo ia para o trabalhador | `valor_pagamento` é só o valor do trabalhador. Urgência, clima e hora extra ficam em colunas próprias |
| Saldo | Somava só `entrada_diaria` e `saque`, visível para todos | Considera todos os tipos de lançamento e só o dono vê |
| Anti-CLT | Intervalo de 3 dias tornava o limite de 14 diárias inalcançável | Intervalo de 2 dias (dia sim, dia não) e limite de 14 em qualquer período de 30 dias |
| Diária | Sem políticas de INSERT e UPDATE, duas alocações possíveis na mesma vaga | Uma alocação ativa por vaga, transições de status validadas |
| Fluxo do dia | Não existia | Ponto digital com chegada, confirmação do ADM, pausas, encerramento e hora extra |
| Receita da 88Free | Não registrada | Tabela `receitas_plataforma` com urgência, retenção de clima, taxa de saque e venda de uniforme |

## Arquivos

Criados:

| Arquivo | Conteúdo |
|---|---|
| `supabase/migrations/20261202000000_tipos.sql` | Valores `adicional_clima` e `hora_extra` em `tipo_transacao` e 7 enums novos |
| `supabase/migrations/20261202000100_estrutura.sql` | Colunas, restrições, tabelas novas, funções auxiliares do schema `interno`, políticas RLS e permissões por coluna |
| `supabase/migrations/20261202000200_regras_cadastro_vagas_diarias.sql` | Triggers de cadastro, vagas, diárias, regras anti-vínculo, notificações e avaliações |
| `supabase/migrations/20261202000300_ponto_hora_extra_clima.sql` | Funções do ponto digital, da hora extra e da integração de clima |
| `supabase/migrations/20261202000400_financeiro_saque_uniforme.sql` | Saldo, saque com janela, uniforme, fechamento da diária e perfis públicos |
| `supabase/seed.sql` | Dados de desenvolvimento: 2 trabalhadores, 1 contratante, 3 vagas e o catálogo de uniformes |
| `supabase/snippets/teste_01` a `teste_06` | Testes automatizados, 122 verificações |
| `Documentação_88_free/ALTERACOES_2026-12-02.md` | Este documento |
| `README.md` | Apresentação do repositório |

Alterado:

| Arquivo | Mudança |
|---|---|
| `Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md` | Reescrito do zero para o estado atual do banco |

Removidos:

| Arquivo | Motivo |
|---|---|
| `supabase/migrations/20260910010530_seed_testes.sql` | Seed dentro de `migrations` seria aplicada em produção. Substituída por `seed.sql` |
| `supabase/snippets/Untitled query *.sql` (6 arquivos) | Consultas soltas que dependiam das regras antigas. Substituídas pelos testes novos |
| `Documentação_88_free/schema_88free_corrigido.md` | Cópia literal da migration de setembro, que já ficava desatualizada a cada mudança |

A migration-base `20260910004207_schema_corrigido.sql` não foi editada. As mudanças vêm por migrations novas, que podem ser aplicadas por cima de um banco que já rodou a de setembro.

## Correções da revisão

### Item 1. Seed fora das migrations

A seed estava em `supabase/migrations/` e seria aplicada no projeto remoto no próximo `supabase db push`, criando usuários de teste com senha conhecida em produção. Ela foi movida para `supabase/seed.sql`, que o `config.toml` já apontava em `[db.seed]`. As senhas da seed passaram a ser hashes reais (`senha123`), e o login local funciona.

### Item 2. Restrição de dados pessoais (LGPD)

A política antiga de `profiles` liberava SELECT para qualquer autenticado. A nova política libera o próprio perfil e, para o contratante, o perfil de trabalhadores com diária ativa com ele ou paga nos últimos 30 dias (`interno.contratante_tem_vinculo`). Para mostrar trabalhadores a quem não tem vínculo, a função `obter_perfis_publicos(ids)` devolve primeiro nome, média de notas, total de avaliações e o selo de uniformizado.

A escrita em `profiles` ficou limitada às colunas `full_name`, `cpf`, `phone` e `localizacao` por GRANT de coluna.

### Item 3. Políticas de `diarias_realizadas`

A tabela tinha RLS ligado e nenhuma política de INSERT ou UPDATE, então o app não conseguia aceitar vagas. Foram criadas as políticas:

- INSERT pelo trabalhador, em nome próprio, só nas colunas `vaga_id` e `trabalhador_id`.
- UPDATE pelo trabalhador e pelo dono da vaga, só na coluna `status_alocacao`.

A trigger `trg_validar_transicao_alocacao` define quem pode mudar cada status. `pago` e `cancelado` passaram a ser finais.

### Item 4. Uma alocação por vaga

Nada impedia duas alocações ativas na mesma vaga. O índice parcial `uq_diarias_uma_ativa_por_vaga` aceita no máximo uma alocação não cancelada por vaga, e o aceite trava a vaga com `FOR UPDATE` para dois aceites simultâneos não passarem juntos.

A trigger de avaliação fazia `SELECT INTO` sem filtro de status, e com mais de uma alocação na vaga o resultado era arbitrário. A busca agora pega a alocação paga.

### Item 5. Avaliação única

A UNIQUE `(vaga_id, avaliador_perfil_id, avaliador_estabelecimento_id)` não bloqueava repetição, porque uma das colunas de avaliador é sempre NULL e o PostgreSQL trata NULLs como diferentes. A restrição passou a ser `UNIQUE NULLS NOT DISTINCT`.

### Item 6. Avaliação por participação

Qualquer usuário logado avaliava qualquer vaga paga. A política de INSERT exige que o avaliador seja o usuário logado e que tenha participado da diária (`interno.pode_avaliar`). A trigger confere que o avaliado é a outra parte da diária, o que impede autoavaliação.

### Item 7. Intervalo anti-CLT e limite de 14 diárias

A regra de intervalo usava `<= 2` e exigia 3 dias de diferença entre diárias no mesmo estabelecimento. Com ela o máximo possível era 10 diárias em 30 dias, e o limite de 14 nunca era atingido. A mensagem de erro já dizia "intervalo menor que 2 dias".

Decisão adotada: o código passou a seguir a mensagem. A diferença mínima é de 2 dias, e o padrão permitido é dia sim, dia não. Com esse intervalo cabem 15 diárias em 30 dias, e o limite de 14 volta a ter efeito.

A contagem do limite também mudou. A versão antiga contava as diárias dos 30 dias a partir de `NOW()`, sem olhar a data da nova diária. A versão nova testa todos os períodos de 30 dias que contêm a nova diária. As duas regras comparam datas no horário de Brasília. Os valores ficam em `parametros_plataforma` (`intervalo_minimo_dias` e `limite_diarias_30_dias`).

### Item 8. Valores separados e saldo correto

A trigger de urgência somava 20% em `valor_pagamento`, e o crédito da diária repassava esse valor ao trabalhador. A taxa de urgência é receita da 88Free.

- `valor_pagamento` guarda só o valor do trabalhador.
- `vagas.taxa_urgencia` guarda a taxa, lançada em `receitas_plataforma` no pagamento.
- O extrato recebe `entrada_diaria`, `adicional_clima` e `hora_extra` em linhas separadas.
- O saldo (`interno.saldo_trabalhador`) soma `entrada_diaria`, `adicional_clima`, `hora_extra` e `estorno` e subtrai `saque` e `taxa`. A versão antiga ignorava `taxa` e `estorno`.

### Item 9. Valor protegido após a criação

O dono alterava `valor_pagamento` a qualquer momento, inclusive depois do aceite, e a taxa de urgência só era calculada no INSERT. Agora:

- A taxa é recalculada em toda mudança de valor ou data e nunca diminui.
- Pelo app, valor, data, duração e função só mudam com a vaga `aberta`.
- Pelo app, o status da vaga só muda para `cancelada`.
- O DELETE de vagas pelo app foi retirado. A política antiga `FOR ALL` permitia apagar a vaga, o que apagava diárias pagas em cascata.

### Item 10. Vaga concluída

A vaga ficava `preenchida` para sempre. A trigger `sincronizar_status_vaga_apos_match` passa a vaga para `concluida` quando a diária é paga e para `aberta` de novo quando o trabalhador cancela antes da data.

### Item 11. Aviso de cancelamento

A notificação de cancelamento dizia sempre que o estabelecimento cancelou e só ia para o trabalhador. A diária ganhou `cancelado_por` (`trabalhador`, `estabelecimento` ou `plataforma`) e `cancelado_em`, preenchidos pelo banco a partir de quem fez o comando. O aviso vai para a outra parte, ou para as duas quando a 88Free cancela.

Para o estabelecimento receber avisos, `notificacoes` ganhou `estabelecimento_id`, `vaga_id` e `tipo`. `trabalhador_id` passou a aceitar NULL, e cada notificação tem exatamente um destinatário.

### Item 12. CPF e CNPJ

O cadastro gravava `00000000000` e `00000000000000` quando o documento faltava, sem UNIQUE. Agora:

- Documento ausente, com tamanho errado ou com todos os dígitos iguais vira NULL.
- `cpf` e `cnpj` têm UNIQUE e CHECK de formato.
- A UNIQUE usa a regra padrão (NULLs distintos). `NULLS NOT DISTINCT` permitiria um único cadastro sem CPF em toda a base.
- O trabalhador só aceita vaga com CPF preenchido, e o estabelecimento só publica vaga com CNPJ preenchido.

### Item 13. Ajustes gerais

- A seed criava a função "Cozinheiro", que não está entre as funções da plataforma. Passou a usar "Operador de Caixa".
- A extensão `http` estava instalada e sem uso. Foi removida. A chamada à API de clima fica fora do banco (ver "Integrações externas").
- As comparações de data usavam UTC, e uma diária às 22 h em Brasília caía no dia seguinte. A função `interno.data_local` converte para `America/Sao_Paulo`.
- A documentação foi reescrita.

### Problemas encontrados fora da lista

- A view `vw_saldos_trabalhadores` rodava com os privilégios do dono e mostrava o saldo de todos os trabalhadores para qualquer usuário logado. Passou a usar `security_invoker`.
- A trava de saque usava `FOR UPDATE` sobre as transações existentes, que não bloqueia nada com o extrato vazio. Dois saques simultâneos podiam passar. A trava passou a ser um advisory lock por trabalhador.

## Funcionalidades novas

### Adicional de clima

A vaga guarda o clima para a locomoção do trabalhador (`bom` ou `ruim`). Clima ruim gera um adicional de 15% do valor da vaga.

| Caso | Regra |
|---|---|
| A. Vaga publicada com clima ruim | O estabelecimento informa o clima na criação e paga o adicional |
| B. Vaga publicada com clima bom e a API informa ruim depois | O adicional entra na vaga com origem `api_clima`, e as duas partes recebem aviso |
| C. Vaga com adicional e clima bom no dia | O estabelecimento paga, o trabalhador não recebe, e o valor fica com a 88Free como `retencao_clima` |

Cada leitura fica em `historico_clima_vaga`. O job externo usa `vagas_para_monitorar_clima` e `registrar_clima_vaga`, que só aceitam a service_role.

### Taxa de saque fora da janela

O saque passou a ser feito só pela função `solicitar_saque(valor)`. A inserção direta em `transacoes_financeiras` pelo app foi bloqueada, porque permitiria sacar sem taxa. Dentro das janelas de `janelas_saque` (terças e sextas na configuração inicial) o saque não tem taxa. Fora delas a taxa é de R$ 5,00. `simular_saque(valor)` mostra a taxa antes da confirmação.

### Venda de uniforme

O catálogo fica em `produtos_uniforme` e os pedidos em `pedidos_uniforme`. O banco calcula o valor pelo catálogo. Pedido pago vira receita `venda_uniforme`.

O trabalhador uniformizado tem 50% de desconto nas taxas cobradas dele, hoje a taxa de saque (R$ 2,50 em vez de R$ 5,00). O benefício exige um pedido entregue e a confirmação do ADM, na jornada mais recente dos últimos 30 dias, de que o trabalhador chegou de uniforme. A declaração do próprio trabalhador não basta.

### Ponto digital

Tabelas `jornadas` e `jornada_pausas` e as funções:

1. `registrar_chegada`: o trabalhador marca a chegada a até 300 m do estabelecimento, a partir de 2 h antes do horário. O ADM recebe aviso.
2. `confirmar_inicio_jornada`: o ADM confirma, a jornada começa e a diária passa para `em_andamento`.
3. `pausar_jornada` e `retomar_jornada`: qualquer parte pausa e retoma.
4. `encerrar_jornada`: qualquer parte encerra, e o banco grava os minutos trabalhados sem as pausas.

A view `vw_jornadas` mostra o contador para as duas partes.

### Hora extra

O ADM pede com `solicitar_hora_extra` (de 15 a 240 minutos, um pedido pendente por vez). O trabalhador responde com `responder_hora_extra`. No aceite o banco calcula o valor pelo valor-hora da vaga com 50% de adicional. Pedidos sem resposta expiram no encerramento da jornada. O valor é cobrado do estabelecimento e creditado ao trabalhador no pagamento.

## Impacto no app

Estas mudanças exigem ajuste no app Flutter:

| Mudança | O que o app precisa fazer |
|---|---|
| Diária não passa de `confirmado` para `pago` | Usar o ponto digital. O pagamento só é aceito com a diária `em_andamento` e a jornada encerrada |
| Saque por INSERT bloqueado | Chamar `solicitar_saque` e, antes, `simular_saque` |
| `profiles` com leitura restrita | Usar `obter_perfis_publicos` para listar trabalhadores sem vínculo |
| `notificacoes` com dois tipos de destinatário | Filtrar por `estabelecimento_id` na tela do contratante e usar a coluna `tipo` |
| `valor_pagamento` sem a urgência | Mostrar ao contratante o total com `taxa_urgencia` e `adicional_clima`. Ao trabalhador mostrar `valor_pagamento` |
| Vaga sem DELETE e edição só com status `aberta` | Trocar "excluir vaga" por "cancelar vaga" e bloquear edição depois do aceite |
| Avaliação só após pagamento e entre as partes | Mostrar a opção de avaliar só nas diárias pagas |
| Cadastro com CPF ou CNPJ repetido falha | Conferir o documento antes do `signUp` e tratar o erro |

## Aplicação

### Ambiente local

O volume local `supabase_db_88Free` tem um histórico antigo de migrations. É preciso recriar o banco, o que apaga os dados de teste locais:

```bash
supabase db reset
```

### Projeto remoto

Se a seed antiga (`20260910010530_seed_testes.sql`) já tiver sido aplicada no projeto remoto, marque-a como revertida antes do push e apague à mão os usuários e vagas de teste:

```bash
supabase migration repair --status reverted 20260910010530
supabase db push
```

Vagas criadas antes deste commit com taxa de urgência têm os 20% somados em `valor_pagamento`. Não há como separar esses valores automaticamente, e elas precisam de revisão manual.

## Testes

Os testes ficam em `supabase/snippets/teste_01` a `teste_06`. Cada um roda numa transação desfeita no final e simula usuários logados. Depois de `supabase db reset` as 122 verificações passaram, e a reaplicação das migrations sobre o banco já migrado não gerou erro.

## Integrações externas

| Integração | Responsabilidade fora do banco |
|---|---|
| API de clima | Job agendado que lista vagas, consulta a API, decide o que é clima ruim e grava a leitura |
| Gateway de pagamento | Webhook que marca a diária como paga com a service_role. Hoje o ADM marca pelo app |
| PIX de saque | Envio do PIX e lançamento de `estorno` em caso de falha |
| Gateway e logística do uniforme | Atualização do status do pedido (pago, enviado, entregue) |
| Push | Envio das notificações gravadas em `notificacoes`, por Realtime ou Edge Function |

## Premissas para validar

Os valores ficam em `parametros_plataforma` e mudam sem migration nova.

| Premissa | Valor adotado |
|---|---|
| Taxa de urgência | 20% para vagas com menos de 48 h de antecedência |
| Adicional de clima | 15% do valor da vaga |
| Adicional de hora extra | 50% sobre o valor-hora |
| Taxa de saque fora da janela | R$ 5,00 |
| Janelas de saque | Terças e sextas, dia inteiro |
| Desconto do uniformizado | 50% |
| Ponto digital | Raio de 300 m, chegada a partir de 120 min antes |
| Caso B do clima | Adicional cobrado do estabelecimento e retido pela 88Free se o dia ficar bom |
| Hora extra paga | A aceita no app, e não a medida pelo ponto |
| Acesso do contratante a dados pessoais | Durante a diária e até 30 dias após o pagamento |
