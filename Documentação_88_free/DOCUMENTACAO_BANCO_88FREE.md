# Banco de dados 88Free

A **88Free** é uma plataforma que liga trabalhadores autônomos a estabelecimentos para diárias de trabalho. As funções cadastradas são Serviços Gerais, Garçom, Operador de Caixa e Repositor. O backend é um projeto Supabase com PostgreSQL 17. O app (Flutter) fala com o banco pela API do Supabase e por funções RPC.

Este documento descreve o estado do banco depois da revisão de 2 de dezembro de 2026. O código-fonte de cada regra está nas migrations citadas em cada seção.

## Migrations

As migrations ficam em `supabase/migrations/` e rodam nesta ordem.

| Arquivo | Conteúdo |
|---|---|
| `20260910004207_schema_corrigido.sql` | Schema-base de setembro: tabelas, RLS inicial, triggers e funções padrão |
| `20261202000000_tipos.sql` | Valores novos do enum `tipo_transacao` e enums novos |
| `20261202000100_estrutura.sql` | Colunas, restrições, tabelas novas, funções auxiliares, políticas RLS e permissões por coluna |
| `20261202000200_regras_cadastro_vagas_diarias.sql` | Cadastro, vagas, diárias, regras anti-vínculo, notificações e avaliações |
| `20261202000300_ponto_hora_extra_clima.sql` | Ponto digital, hora extra e clima |
| `20261202000400_financeiro_saque_uniforme.sql` | Saldo, saque, uniforme, fechamento da diária e perfis públicos |

Os valores novos de enum ficam num arquivo separado porque o PostgreSQL não aceita usar um valor de enum na mesma transação em que ele foi criado.

A seed de desenvolvimento fica em `supabase/seed.sql`. Ela roda só em `supabase db reset` e não vai para produção em `supabase db push`.

### Ambiente local com histórico antigo

O volume Docker local `supabase_db_88Free` guarda um histórico de 10 migrations de junho e julho de 2026 que não existem mais no repositório. Para usar as migrations atuais nesse ambiente é preciso recriar o banco local com `supabase db reset`, o que apaga os dados de teste guardados nele.

Se a migration `20260910010530_seed_testes.sql` já tiver sido aplicada num projeto remoto, o histórico remoto precisa ser ajustado antes do próximo `db push`:

```bash
supabase migration repair --status reverted 20260910010530
```

Os usuários e vagas criados por essa seed no projeto remoto precisam ser apagados à mão.

## Modelo de dados

| Tabela | Conteúdo | Escrita pelo app |
|---|---|---|
| `funcoes` | Funções de trabalho | Não |
| `profiles` | Trabalhadores (um por usuário do Auth) | Nome, CPF, telefone e localização do próprio perfil |
| `estabelecimentos` | Contratantes. `dono_id` é o ADM no app | Dados cadastrais do próprio estabelecimento |
| `vagas` | Vagas de diária | Criação e algumas colunas (ver "Vagas") |
| `diarias_realizadas` | Alocação de um trabalhador numa vaga | Aceite e mudança de status |
| `notificacoes` | Avisos para trabalhador ou estabelecimento | Só `mensagem_lida` |
| `avaliacoes` | Notas de 1 a 5 entre as partes de uma diária paga | Criação |
| `transacoes_financeiras` | Extrato do trabalhador | Não (saque por RPC) |
| `receitas_plataforma` | Receitas da 88Free | Não, e o app não lê |
| `parametros_plataforma` | Percentuais, taxas e limites (linha única) | Não |
| `janelas_saque` | Dias e horários de saque sem taxa | Não |
| `historico_clima_vaga` | Leituras de clima de cada vaga | Não |
| `jornadas` | Ponto digital de cada diária | Não (RPC) |
| `jornada_pausas` | Pausas da jornada | Não (RPC) |
| `horas_extras` | Pedidos de hora extra | Não (RPC) |
| `produtos_uniforme` | Catálogo de uniformes | Não |
| `pedidos_uniforme` | Pedidos de uniforme | Criação e cancelamento do pedido pendente |

Relações principais:

```
auth.users ─┬─ profiles (trabalhador)
            └─ estabelecimentos.dono_id (ADM)

estabelecimentos ── vagas ── diarias_realizadas ── jornadas ─┬─ jornada_pausas
       │              │              │                      └─ horas_extras
       │              │              └─ transacoes_financeiras (via vaga_id)
       │              ├─ historico_clima_vaga
       │              └─ avaliacoes
       └─ notificacoes (estabelecimento_id)
profiles ─┬─ notificacoes (trabalhador_id)
          └─ pedidos_uniforme ── produtos_uniforme
```

## Permissões

O app usa o papel `authenticated`. Cada tabela tem RLS ligado. A escrita do app é limitada por GRANT de coluna, e tudo que o banco calcula (taxas, valores, status internos) é escrito por triggers e funções `SECURITY DEFINER`.

A função `interno.eh_cliente()` diz se o comando veio direto do app. Ela compara `current_user` com `anon` e `authenticated`. Dentro de funções `SECURITY DEFINER` o `current_user` é o dono da função, então ações do próprio banco (triggers, RPCs, service_role e SQL Editor) contam como sistema. As triggers usam essa distinção para aplicar regras mais rígidas ao app.

As funções auxiliares das políticas ficam no schema `interno`, que não é exposto pela API. Elas são `SECURITY DEFINER` para ler tabelas sem recursão de RLS.

| Tabela | SELECT | INSERT | UPDATE | DELETE |
|---|---|---|---|---|
| `profiles` | Próprio perfil. Contratante vê trabalhador com diária ativa com ele ou paga nos últimos 30 dias | Trigger de cadastro | Próprio perfil, colunas `full_name`, `cpf`, `phone`, `localizacao` | Não |
| `estabelecimentos` | Todos os autenticados | Dono | Dono, colunas `razao_social`, `cnpj`, `endereco`, `localizacao` | Não |
| `vagas` | Todos os autenticados | Dono do estabelecimento | Dono, colunas `funcao_id`, `data_diaria`, `valor_pagamento`, `duracao_prevista_minutos`, `status` | Não |
| `diarias_realizadas` | Trabalhador e dono da vaga | Trabalhador em nome próprio, colunas `vaga_id`, `trabalhador_id` | Trabalhador e dono, coluna `status_alocacao` | Não |
| `notificacoes` | Destinatário | Não | Destinatário, coluna `mensagem_lida` | Não |
| `avaliacoes` | Todos os autenticados | Participante de diária paga | Não | Não |
| `transacoes_financeiras` | Próprio extrato | Não | Não | Não |
| `jornadas`, `jornada_pausas`, `horas_extras` | Participantes da diária | Não | Não | Não |
| `historico_clima_vaga` | Dono da vaga e trabalhador alocado | Não | Não | Não |
| `pedidos_uniforme` | Próprios pedidos | Próprio pedido | Próprio pedido, coluna `status` | Não |
| `parametros_plataforma`, `janelas_saque`, `produtos_uniforme` | Todos os autenticados | Não | Não | Não |
| `receitas_plataforma` | Não | Não | Não | Não |

As views `vw_saldos_trabalhadores`, `vw_jornadas` e `vw_fechamento_diarias` usam `security_invoker`, então respeitam o RLS das tabelas de origem.

## Cadastro

A trigger `on_auth_user_created` roda depois de cada cadastro no Supabase Auth e chama `public.handle_new_user()`. O campo `tipo_usuario` de `raw_user_meta_data` decide o destino.

- `contratante` cria uma linha em `estabelecimentos` com `razao_social`, `cnpj`, `endereco` e `dono_id`.
- Qualquer outro valor cria uma linha em `profiles` com `full_name`, `cpf`, `phone` e `email`.

CPF, CNPJ e telefone são normalizados para só dígitos. Valor ausente, com tamanho errado ou com todos os dígitos iguais vira `NULL`. A versão anterior gravava `00000000000` e `00000000000000`, e o segundo cadastro sem CPF falharia com a UNIQUE.

`cpf` e `cnpj` têm UNIQUE com a semântica padrão do PostgreSQL (NULLs distintos). Vários cadastros incompletos podem ter `NULL` ao mesmo tempo, e um CPF preenchido só existe uma vez. `NULLS NOT DISTINCT` não foi usado porque permitiria só um cadastro sem CPF em toda a base. Um CPF repetido faz o cadastro falhar, e o app deve conferir isso antes do `signUp`.

O trabalhador só aceita vagas com CPF preenchido. O estabelecimento só publica vagas com CNPJ preenchido.

Qualquer usuário logado consulta o perfil público de trabalhadores por `obter_perfis_publicos(ids)`, que devolve primeiro nome, média de notas, total de avaliações e o selo de uniformizado. CPF, telefone, e-mail e localização ficam de fora.

## Vagas

Colunas de valor da vaga:

| Coluna | Significado | Destino |
|---|---|---|
| `valor_pagamento` | Valor-base da diária, informado pelo estabelecimento | Trabalhador |
| `taxa_urgencia` | 20% de `valor_pagamento` quando a diária começa em menos de 48 h | 88Free |
| `adicional_clima` | 15% de `valor_pagamento` quando o clima é ruim | Trabalhador ou 88Free (ver "Clima") |
| `duracao_prevista_minutos` | Duração prevista, padrão 480 | Base do valor da hora extra |

A trigger `trg_calcular_valores_vaga` (`calcular_valores_vaga`) roda em INSERT e UPDATE.

- A taxa de urgência é calculada na criação e de novo em toda mudança de valor ou data. Depois de cobrada ela não diminui. Adiar a data ou baixar o valor não remove a taxa.
- Pelo app, valor, data, duração e função só mudam com a vaga `aberta`. Com trabalhador alocado é preciso cancelar a vaga e publicar outra.
- Pelo app, o status só muda para `cancelada`. Vaga cancelada ou concluída não muda mais.
- Vaga não é apagada pelo app. A política antiga `FOR ALL` permitia DELETE, que apagava diárias pagas em cascata.

Ao cancelar uma vaga, a trigger `trg_cancelar_alocacao_da_vaga` cancela a alocação ativa com as regras de quem cancelou. Pelo app isso só funciona antes do início da jornada.

Status da vaga:

```
aberta ──aceite──> preenchida ──pagamento──> concluida
  ^                    │
  └──cancelamento──────┘   (se a data ainda não passou)
aberta | preenchida ──estabelecimento cancela──> cancelada
```

## Diárias

`diarias_realizadas.status_alocacao` aceita `confirmado`, `em_andamento`, `cancelado` e `pago`. O índice parcial `uq_diarias_uma_ativa_por_vaga` permite no máximo uma alocação não cancelada por vaga. Alocações canceladas ficam no histórico e a vaga pode ser aceita de novo.

O aceite é um INSERT feito pelo trabalhador com `vaga_id` e `trabalhador_id`. A trigger `trg_validar_nova_alocacao` trava a vaga com `FOR UPDATE` e confere estes pontos.

- O trabalhador aceita só em nome próprio.
- A vaga está `aberta` e ainda não começou.
- O perfil tem CPF.

Transições de status, validadas pela trigger `trg_validar_transicao_alocacao`:

| De | Para | Quem |
|---|---|---|
| `confirmado` | `cancelado` | Trabalhador, estabelecimento ou plataforma |
| `confirmado` | `em_andamento` | Só o ponto digital (`confirmar_inicio_jornada`) |
| `em_andamento` | `pago` | Estabelecimento ou plataforma, com a jornada encerrada |
| `em_andamento` | `cancelado` | Só a plataforma (suporte) |

`pago` e `cancelado` são finais. Vaga e trabalhador de uma alocação não mudam. No cancelamento o banco grava `cancelado_em` e `cancelado_por` (`trabalhador`, `estabelecimento` ou `plataforma`) a partir de quem fez o comando.

## Regras anti-vínculo

Duas regras evitam que diárias repetidas no mesmo estabelecimento configurem vínculo empregatício. As duas valem no aceite e comparam datas no horário de Brasília.

O intervalo mínimo exige pelo menos 2 dias de diferença entre as datas de duas diárias do mesmo trabalhador no mesmo estabelecimento. Mesmo dia e dias consecutivos são bloqueados, e o padrão permitido é dia sim, dia não.

O limite de diárias permite no máximo 14 diárias do mesmo trabalhador no mesmo estabelecimento em qualquer período de 30 dias. A trigger testa as 30 janelas de 30 dias que contêm a nova diária.

Decisão da revisão (item 7). A regra antiga de intervalo usava `<= 2` e exigia 3 dias de diferença. Com ela o máximo possível era 10 diárias em 30 dias, e o limite de 14 nunca era atingido. A mensagem de erro antiga já dizia "intervalo menor que 2 dias", então o código passou a seguir a mensagem. Com dia sim, dia não, cabem 15 diárias em 30 dias, e o limite de 14 volta a ter efeito. A contagem antiga também partia de `NOW()` e não olhava a data da nova diária. Os dois números ficam em `parametros_plataforma` (`intervalo_minimo_dias` e `limite_diarias_30_dias`).

Contam para as duas regras as alocações `confirmado`, `em_andamento` e `pago`.

## Ponto digital e hora extra

Cada diária tem no máximo uma jornada (`jornadas.diaria_id` é único). O app usa estas funções RPC.

```
Trabalhador                          ADM do estabelecimento
-----------                          ----------------------
registrar_chegada(diaria, lat, lng, uniformizado)
  jornada: aguardando_confirmacao
  notificação "chegou" ─────────────> confirmar_inicio_jornada(jornada, uniforme_confirmado)
                                        jornada: em_andamento
                                        diária: em_andamento
pausar_jornada / retomar_jornada <──> pausar_jornada / retomar_jornada
                                      solicitar_hora_extra(jornada, minutos, motivo)
responder_hora_extra(pedido, aceitar) <── notificação
  valor calculado no aceite
encerrar_jornada <──────────────────> encerrar_jornada
  jornada: encerrada, minutos gravados
                                      UPDATE status_alocacao = 'pago'
                                        crédito no extrato
```

Regras do ponto:

- A chegada é aceita a partir de 120 minutos antes do horário da vaga e até o fim do horário previsto.
- Se o estabelecimento tem `localizacao`, o app precisa enviar latitude e longitude, e o aparelho precisa estar a até 300 m do local (PostGIS `ST_DWithin`).
- O início da jornada é o momento da confirmação do ADM.
- Pausar, retomar e encerrar podem ser feitos por qualquer uma das partes.
- Os minutos trabalhados vão do início confirmado até o encerramento, descontadas as pausas.
- A view `vw_jornadas` mostra o contador para as duas partes: minutos previstos, minutos trabalhados (atualizados enquanto a jornada está aberta), minutos de hora extra aceitos e valor das horas extras.

Regras da hora extra:

- Só o ADM pede, com a jornada em andamento ou pausada, entre 15 e 240 minutos, e só um pedido pendente por vez.
- Só o trabalhador responde.
- O valor é calculado no aceite: `valor_pagamento / horas previstas x horas extras x 1,5`. Exemplo: diária de R$ 160 por 8 h, 1 h extra, dá R$ 30.
- Pedidos sem resposta expiram quando a jornada é encerrada.
- O valor das horas extras aceitas é cobrado do estabelecimento e creditado ao trabalhador no pagamento.

## Clima

A vaga guarda o clima para a locomoção do trabalhador (`bom` ou `ruim`) em quatro colunas.

| Coluna | Conteúdo |
|---|---|
| `clima_na_solicitacao` | Informado pelo estabelecimento ao publicar |
| `clima_atual` | Última leitura |
| `clima_no_dia` | Última leitura feita no dia da diária (data de Brasília) |
| `adicional_clima_origem` | `estabelecimento` ou `api_clima` |

Cada leitura fica em `historico_clima_vaga`, incluindo a informada na criação.

A API de clima roda fora do banco. Um job (Edge Function agendada, por exemplo) chama `vagas_para_monitorar_clima(dias)` para listar as vagas abertas ou preenchidas e as coordenadas do estabelecimento, consulta a API e grava o resultado com `registrar_clima_vaga(vaga, clima, dados, registrado_em)`. As duas funções só aceitam a service_role.

| Caso | O que acontece |
|---|---|
| A. Vaga publicada com clima ruim | O adicional (15% do valor) entra na vaga na criação e é pago pelo estabelecimento |
| B. Vaga publicada com clima bom e a API informa ruim depois | O adicional entra na vaga com origem `api_clima`. Estabelecimento e trabalhador alocado recebem aviso. Leituras ruins seguintes não somam outro adicional |
| C. Vaga com adicional e clima bom no dia da diária | O estabelecimento paga o adicional, o trabalhador não recebe, e o valor vai para a 88Free como `retencao_clima` |

No fechamento, o clima considerado é `clima_no_dia`. Sem leitura no dia vale `clima_atual`. Com clima ruim o adicional vai para o trabalhador (`adicional_clima` no extrato). Com clima bom fica com a 88Free. A regra C vale também para adicionais criados pela API no caso B. Vaga cancelada ou concluída não recebe leitura nova.

## Financeiro

### Fechamento da diária

`interno.calcular_fechamento(diaria)` e a view `vw_fechamento_diarias` mostram os valores de cada diária.

| Campo | Fórmula |
|---|---|
| `total_estabelecimento` | valor-base + taxa de urgência + adicional de clima + horas extras |
| `total_trabalhador` | valor-base + adicional de clima (se ruim no dia) + horas extras |
| `receita_plataforma` | taxa de urgência + adicional de clima (se bom no dia) |

Quando a diária passa para `pago`, a trigger `trg_credito_diaria` lança no extrato `entrada_diaria` (valor-base), `adicional_clima` e `hora_extra` em linhas separadas, e lança em `receitas_plataforma` a taxa de urgência e a retenção de clima. A versão anterior somava os 20% de urgência em `valor_pagamento` e creditava tudo ao trabalhador.

### Extrato e saldo

| Tipo | Efeito no saldo | Quem lança |
|---|---|---|
| `entrada_diaria` | Crédito | Trigger de pagamento |
| `adicional_clima` | Crédito | Trigger de pagamento |
| `hora_extra` | Crédito | Trigger de pagamento |
| `estorno` | Crédito | service_role (ex.: PIX de saque recusado) |
| `saque` | Débito | `solicitar_saque` |
| `taxa` | Débito | `solicitar_saque` |

Saldo = créditos menos débitos (`interno.saldo_trabalhador`). O app consulta com `obter_meu_saldo()` ou pela view `vw_saldos_trabalhadores`. A view antiga somava só `entrada_diaria` e `saque` e rodava com privilégios do dono, então qualquer usuário logado lia o saldo de todos.

A trigger `tg_validar_saldo_antes_de_sacar` recusa qualquer débito maior que o saldo, venha do app ou do sistema. Um advisory lock por trabalhador serializa débitos simultâneos. A versão anterior usava `FOR UPDATE` nas transações existentes, o que não bloqueava nada com o extrato vazio.

### Saque e janelas

O saque pelo app é feito só por `solicitar_saque(valor)`. A inserção direta em `transacoes_financeiras` foi bloqueada para que a taxa não seja contornada. `simular_saque(valor)` mostra a taxa antes da confirmação.

- Dentro de uma janela de `janelas_saque` o saque não tem taxa. A configuração inicial libera terças e sextas o dia inteiro, no horário de Brasília.
- Fora da janela a taxa é R$ 5,00 (`taxa_saque_fora_janela`), lançada como `taxa` no extrato e como `taxa_saque` em `receitas_plataforma`.
- O saldo precisa cobrir saque mais taxa.
- O envio do PIX é feito pelo gateway, fora do banco.

### Uniforme

O catálogo fica em `produtos_uniforme`. O trabalhador cria o pedido com produto, tamanho e quantidade. O banco confere o tamanho e calcula o valor pelo catálogo.

```
pendente ──> pago ──> enviado ──> entregue
    └──> cancelado (único passo permitido pelo app)
```

Pagamento, envio e entrega são atualizados pela service_role. Pedido pago vira receita `venda_uniforme`. Pedido entregue gera aviso ao trabalhador.

O benefício do uniformizado é ativado quando o trabalhador tem um pedido entregue e a jornada mais recente com início confirmado nos últimos 30 dias tem `uniforme_confirmado = true`. Esse campo é marcado pelo ADM em `confirmar_inicio_jornada`. A declaração do trabalhador em `registrar_chegada` fica gravada, mas não conta sozinha.

Com o benefício ativo, as taxas cobradas do trabalhador têm 50% de desconto (`desconto_uniformizado_percentual`). Hoje isso vale para a taxa de saque fora da janela (R$ 2,50 em vez de R$ 5,00). Taxas futuras cobradas do trabalhador devem passar por `interno.aplicar_beneficio_uniforme`. O app mostra o estado com `meu_status_uniforme()`, e o selo aparece em `obter_perfis_publicos`.

## Notificações

Cada notificação vai para um trabalhador (`trabalhador_id`) ou para um estabelecimento (`estabelecimento_id`), nunca os dois. O dono do estabelecimento lê as notificações dele. A coluna `tipo` identifica o evento.

| Tipo | Destinatário | Evento |
|---|---|---|
| `vaga_confirmada` | Trabalhador | Aceite da vaga |
| `vaga_aceita` | Estabelecimento | Aceite da vaga |
| `cancelamento_trabalhador` | Estabelecimento | Trabalhador cancelou |
| `cancelamento_estabelecimento` | Trabalhador | Estabelecimento cancelou |
| `cancelamento_plataforma` | Os dois | 88Free cancelou |
| `chegada_trabalhador` | Estabelecimento | Chegada registrada, aguardando confirmação |
| `inicio_confirmado` | Trabalhador | ADM confirmou o início |
| `hora_extra_solicitada` | Trabalhador | Pedido de hora extra |
| `hora_extra_aceita`, `hora_extra_recusada` | Estabelecimento | Resposta ao pedido |
| `jornada_encerrada` | A outra parte | Encerramento da jornada |
| `clima_ruim` | Os dois | API informou clima ruim (caso B) |
| `pagamento_creditado` | Trabalhador | Diária paga |
| `uniforme_entregue` | Trabalhador | Pedido de uniforme entregue |

O banco só grava a notificação. O envio de push depende do app escutar a tabela pelo Realtime ou de uma Edge Function ligada a um webhook de banco.

## Avaliações

Só participantes de uma diária paga avaliam. O trabalhador avalia o estabelecimento da vaga, e o estabelecimento avalia o trabalhador da vaga. A política de INSERT confere que o avaliador é o usuário logado e participou da diária. A trigger `tg_validar_status_diaria_avaliacao` confere que a diária está paga e que o avaliado é a outra parte, o que também impede autoavaliação.

A restrição `avaliacao_unica_por_vaga_e_avaliador` usa `UNIQUE NULLS NOT DISTINCT`. Uma das duas colunas de avaliador é sempre NULL, e com a UNIQUE comum o PostgreSQL tratava esses NULLs como diferentes e aceitava avaliações repetidas.

A média de notas sai de `obter_reputacao_trabalhador(id)` e `obter_reputacao_estabelecimento(id)`.

## Funções RPC

| Função | Quem chama | O que faz |
|---|---|---|
| `registrar_chegada(diaria, lat, lng, uniformizado)` | Trabalhador | Abre a jornada e avisa o ADM |
| `confirmar_inicio_jornada(jornada, uniforme_confirmado)` | ADM | Inicia a jornada e a diária |
| `pausar_jornada(jornada)`, `retomar_jornada(jornada)` | Participantes | Pausa e retomada |
| `encerrar_jornada(jornada)` | Participantes | Encerra e devolve os minutos trabalhados |
| `solicitar_hora_extra(jornada, minutos, motivo)` | ADM | Pede hora extra |
| `responder_hora_extra(pedido, aceitar)` | Trabalhador | Aceita ou recusa e devolve o valor |
| `obter_meu_saldo()` | Trabalhador | Saldo atual |
| `simular_saque(valor)` | Trabalhador | Prévia de taxa e saldo |
| `solicitar_saque(valor)` | Trabalhador | Saque com taxa fora da janela |
| `meu_status_uniforme()` | Trabalhador | Uniforme entregue e benefício ativo |
| `obter_perfis_publicos(ids)` | Autenticados | Dados públicos de trabalhadores |
| `obter_reputacao_trabalhador(id)`, `obter_reputacao_estabelecimento(id)` | Autenticados | Média e total de avaliações |
| `registrar_clima_vaga(vaga, clima, dados, registrado_em)` | service_role | Grava leitura da API de clima |
| `vagas_para_monitorar_clima(dias)` | service_role | Lista vagas para o job de clima |

## Parâmetros

`parametros_plataforma` tem uma linha só. Os valores abaixo são os padrões da migration e podem ser alterados pela equipe com a service_role.

| Parâmetro | Padrão |
|---|---|
| `antecedencia_minima_horas` | 48 |
| `taxa_urgencia_percentual` | 0,20 |
| `adicional_clima_percentual` | 0,15 |
| `adicional_hora_extra_percentual` | 0,50 |
| `taxa_saque_fora_janela` | R$ 5,00 |
| `desconto_uniformizado_percentual` | 0,50 |
| `validade_uso_uniforme_dias` | 30 |
| `antecedencia_chegada_minutos` | 120 |
| `raio_chegada_metros` | 300 |
| `limite_diarias_30_dias` | 14 |
| `intervalo_minimo_dias` | 2 |

## Integrações externas e premissas

Dependem de código fora do banco:

- API de clima. Job agendado que chama `vagas_para_monitorar_clima`, consulta a API e chama `registrar_clima_vaga`. O critério de "clima ruim para locomoção" (volume de chuva, alerta da Defesa Civil etc.) é definido nesse job.
- Gateway de pagamento do estabelecimento. Hoje o ADM marca a diária como `pago` pelo app depois de encerrar a jornada. Com um gateway, a marcação deve ser feita pelo webhook do gateway com a service_role, e a permissão do app pode ser retirada.
- Gateway de PIX dos saques. O banco lança o débito. Falha no PIX deve gerar um `estorno` pela service_role.
- Gateway e logística do uniforme. Atualizam `pedidos_uniforme.status` com a service_role.
- Push de notificações. Realtime ou Edge Function sobre `notificacoes`.

Premissas de negócio adotadas, que precisam de validação:

- Percentuais, taxa de saque, desconto, raio e antecedência da tabela de parâmetros.
- Janelas de saque às terças e sextas.
- No caso B, o adicional criado pela API é cobrado do estabelecimento, e com clima bom no dia fica com a 88Free, igual ao caso C.
- O clima do dia é a última leitura feita na data da diária.
- A hora extra paga é a aceita, e não a medida pelo ponto.
- O contratante vê CPF, telefone e e-mail do trabalhador durante a diária e até 30 dias depois de paga.
- Vagas criadas antes desta revisão com urgência têm os 20% somados em `valor_pagamento`. Não há como separar esses valores automaticamente.

## Correções da revisão de 2 de dezembro de 2026

| Item | Problema | Correção | Arquivo |
|---|---|---|---|
| 1 | Seed em `migrations` iria para produção | Movida para `supabase/seed.sql` | `seed.sql` |
| 2 | Qualquer autenticado lia CPF, telefone e e-mail | Leitura do próprio perfil e de trabalhadores com vínculo. `obter_perfis_publicos` para o resto | 100, 400 |
| 3 | Sem INSERT e UPDATE em `diarias_realizadas` | Políticas por papel, GRANT de coluna e matriz de transições | 100, 200 |
| 4 | Duas alocações na mesma vaga e `SELECT INTO` ambíguo | Índice único parcial e busca pela diária paga | 100, 200 |
| 5 | UNIQUE de avaliação não bloqueava | `UNIQUE NULLS NOT DISTINCT` | 100 |
| 6 | Qualquer um avaliava vaga paga | Política por participação e checagem do avaliado | 100, 200 |
| 7 | Intervalo anti-CLT tornava o limite de 14 inalcançável | Dia sim, dia não e janela móvel de 30 dias | 200 |
| 8 | Urgência creditada ao trabalhador, `taxa` e `estorno` ignorados | Colunas separadas, receitas da 88Free, saldo com todos os tipos | 100, 400 |
| 9 | Dono alterava `valor_pagamento` livremente | Taxa recalculada em UPDATE sem redução, campos travados após o aceite, GRANT de coluna | 100, 200 |
| 10 | Vaga não ia para `concluida` | Trigger de status no pagamento | 200 |
| 11 | Aviso de cancelamento sempre culpava o estabelecimento | `cancelado_por` e aviso para a outra parte | 100, 200 |
| 12 | CPF e CNPJ de zeros, sem UNIQUE | NULL quando ausente, formato validado, UNIQUE | 100, 200 |
| 13 | Seed com "Cozinheiro", extensão `http` sem uso, datas em UTC, documentação antiga | Seed com Operador de Caixa, extensão removida, `interno.data_local` em Brasília, este documento | 100, 200, `seed.sql` |

Dois problemas encontrados durante a revisão também foram corrigidos: a view de saldos expunha o saldo de todos, e a trava de saque não funcionava com o extrato vazio.

## Testes

Os testes ficam em `supabase/snippets/`. Cada arquivo roda numa transação desfeita no final (ROLLBACK), simula usuários logados com o papel `authenticated` e para no primeiro resultado diferente do esperado.

| Arquivo | Cobertura |
|---|---|
| `teste_01_cadastro_e_lgpd.sql` | CPF e CNPJ, visibilidade de perfis e saldos |
| `teste_02_vagas_urgencia_cancelamento.sql` | Taxa de urgência, campos protegidos, cancelamento de vaga |
| `teste_03_alocacao_anti_clt.sql` | Aceite, alocação única, intervalo, limite de 14, fuso, cancelamentos |
| `teste_04_ponto_hora_extra_pagamento.sql` | Ponto digital, hora extra, pagamento, fechamento, avaliações |
| `teste_05_clima.sql` | Casos A, B e C do clima, com pagamento completo |
| `teste_06_saque_uniforme.sql` | Janelas, taxa de saque, estorno, pedido de uniforme e benefício |

Para rodar, depois de `supabase db reset`:

```bash
for f in supabase/snippets/teste_*.sql; do
  docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < "$f"
done
```

Cada verificação aprovada aparece como `NOTICE: OK`. Uma falha interrompe o arquivo com `FALHOU`.
