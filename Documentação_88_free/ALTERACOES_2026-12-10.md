# Alterações de 10 de dezembro de 2026

Alinhamento do banco ao documento oficial do MVP (Issue #36). O documento define a taxa de intermediação de 15%, o match pelos critérios de disponibilidade, localização, avaliação e perfil técnico e o seguro de acidentes pessoais durante o turno. A decisão sobre a taxa de urgência veio dos sócios na mesma data.

## Resumo

| Tema | Antes | Depois |
|---|---|---|
| Taxa de intermediação | Não existia | 15% do valor-base, retidos do trabalhador, receita `taxa_intermediacao` |
| Taxa de urgência | Paga pelo estabelecimento, receita da 88Free | Paga pelo estabelecimento, repassada ao trabalhador (`adicional_urgencia`) |
| Seguro de acidentes | Não existia | Registro por diária em `seguros_turno`, cobertura do início ao fim da jornada |
| Match | Trabalhador procurava vagas sozinho | Broadcast da vaga para os candidatos online, lista por pontuação, convite e vagas compatíveis |
| Estado online (Issue #25) | Não existia | `profiles.online` gravado pelo trabalhador, horários gravados pelo banco |
| Regras anti-CLT | Lógica dentro das triggers | Funções auxiliares usadas pelo aceite e pelo match, mesmas mensagens |

## Valores de uma diária

Exemplo com diária urgente de R$ 100,00:

| Parte | Cálculo | Valor |
|---|---|---|
| Estabelecimento paga | 100 + 20 de urgência | R$ 120,00 |
| Trabalhador recebe | 100 − 15 de taxa + 20 de urgência | R$ 105,00 |
| 88Free fica com | 15% de 100 | R$ 15,00 |

A taxa de intermediação incide só sobre o valor-base. Urgência, adicional de clima e hora extra vão inteiros para o trabalhador. O percentual fica gravado na vaga na publicação. O desconto do uniformizado não vale para essa taxa. Vagas concluídas antes da mudança ficaram com percentual 0, porque foram pagas sem retenção.

## Impacto no app

- Telas de vaga e de aceite: mostrar o valor líquido do trabalhador com `previa_valores_vaga(vaga)`. O valor de `valor_pagamento` deixou de ser o que o trabalhador recebe.
- Extrato: novo tipo `adicional_urgencia`. `entrada_diaria` passou a ser o valor líquido, e a descrição traz o valor-base e a retenção.
- `vw_fechamento_diarias`: nova coluna `taxa_intermediacao`. `total_trabalhador` e `receita_plataforma` mudaram de fórmula.
- Cadastro do trabalhador: tela para escolher as funções (`trabalhador_funcoes`). Sem função declarada, sem `profiles.localizacao` e sem estar online, o trabalhador não recebe vagas.
- Home do trabalhador: o botão online grava `profiles.online`, e o app atualiza `profiles.localizacao` enquanto ele está online.
- Cadastro do estabelecimento: `localizacao` passa a ser necessária para o match.
- Painel do estabelecimento: lista `sugerir_trabalhadores(vaga)` e botão de convite `convidar_trabalhador(vaga, trabalhador)`.
- Painel do trabalhador: lista `vagas_compativeis()`.
- Diária: mostrar o estado do seguro do turno (`seguros_turno`).
- Notificações novas: `vaga_disponivel` (pop-up da vaga nova), `vaga_preenchida` (fecha o pop-up), `convite_vaga` e `seguro_emitido`.
- A Issue #29 diz que o trabalhador vê `valor_pagamento` sem a urgência. Com a regra nova, o valor a mostrar é `liquido_trabalhador` de `previa_valores_vaga`.

## Pendências

- Escolha da seguradora e do job que emite as apólices. Até lá, `exigir_apolice_para_inicio` fica desligado.
- Decisão sobre quem paga o prêmio do seguro. Hoje `valor_premio` só é registrado.
- Validação dos pesos, do raio de 20 km e da nota inicial do match (Issue #11).
- Trabalhador que fecha o app sem desligar o botão continua online. O app deve desligar o estado ao sair, ou um job pode desligar quem não atualiza a localização há um tempo.
- Integração de IA do roadmap de 10 semanas, que pode substituir o cálculo de `interno.candidatos_match`.

## Testes

O arquivo `supabase/snippets/teste_07_taxa_seguro_match.sql` tem 53 verificações. `teste_04` e `teste_05` foram atualizados para os valores novos de fechamento, saldo e receita.
