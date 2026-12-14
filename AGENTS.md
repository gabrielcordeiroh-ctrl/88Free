# Instruções para agentes

Este arquivo vale para qualquer agente de IA, de qualquer modelo ou fornecedor, que trabalhe neste repositório. Leia e aplique estas regras antes de cada ação.

As regras específicas do projeto (estado atual, convenções do SQL, decisões de arquitetura, comandos e testes) estão em `contexto.md`. Leia esse arquivo inteiro antes de qualquer tarefa.

## Fluxo de trabalho com GitHub

1. Toda tarefa tem uma Issue no GitHub antes de começar. Classifique a Issue com um destes rótulos: `bug` (correção), `enhancement` (melhoria), `nova-funcao` ou `documentation`. A Issue descreve o problema, a regra de negócio envolvida e o critério de aceite.
2. Trabalhe em branch própria, nunca direto na branch padrão. Nome: `tipo/numero-da-issue-descricao-curta`, com `fix`, `feat`, `docs` ou `ci` como tipo (ex.: `fix/42-timeout-login`).
3. Toda entrega vai por Pull Request. O PR é o ponto de controle do deploy.
4. A descrição do PR menciona a Issue com palavra de fechamento (`Closes #42`, `Fixes #42` ou `Resolves #42`).
5. Um PR resolve uma Issue. Se surgir trabalho fora do escopo, abra outra Issue.
6. Não faça merge sem CI verde (lint, testes unitários, testes e2e). Neste repositório a CI roda os testes SQL de `supabase/snippets/`.
7. Mensagens de commit citam a Issue (`#42`).
8. Commit, push, abertura de PR e merge só quando o usuário pedir.
9. Sem a CLI `gh` disponível, escreva o texto da Issue e do PR para o usuário criar no site.

## Frontend: movimento e carregamento

Siga a skill de princípios de movimento em https://github.com/kylezantos/design-motion-principles.

Toda a interface precisa ter:

- skeleton enquanto o conteúdo carrega, com as mesmas dimensões do conteúdo final para não deslocar o layout
- lazy loading de rotas, componentes pesados e imagens
- animação de entrada e de saída em elementos que aparecem ou somem (modais, listas, toasts, menus, páginas)
- indicador de carregamento em ações assíncronas e indicador de progresso em operações longas ou com etapas
- respeito a `prefers-reduced-motion`, com animações reduzidas ou desligadas quando o usuário pedir

Animações usam `transform` e `opacity` sempre que possível. Durações curtas (150 ms a 300 ms para microinterações).

## Qualidade, testes e observabilidade

Quando o projeto precisar, adote estas ferramentas:

- Observabilidade: OpenTelemetry como padrão de instrumentação, com envio para Sentry, Datadog ou New Relic conforme o ambiente
- Lint e formatação: Biome
- Contratos de arquitetura entre camadas e módulos: arch-contract (ou equivalente, como dependency-cruiser)
- Código morto e dependências sem uso: Knip
- Mensagens de commit: commitlint (Conventional Commits)
- Testes de mutação: Stryker
- Testes unitários e de integração com relatório de cobertura no Codecov
- Testes end-to-end: Playwright

Todo PR novo traz testes para o código que altera. A CI roda lint, testes e cobertura em cada PR.

## Estilo de escrita

Vale para todo texto em português brasileiro produzido por agentes: documentação, Issues, PRs, commits, mensagens de interface e respostas. O objetivo é texto objetivo, factual e neutro, sem padrões típicos de escrita de IA.

### Pontuação e formatação

- Travessão (—) proibido. Use vírgula, parênteses ou reescreva.
- Evite ponto e vírgula. Use frases separadas.
- Dois pontos só em listas formais ou citações diretas.
- Negrito só no termo definido na primeira frase de um texto. Nada de listas no formato "**Item:** descrição".
- Títulos em sentence case (só a primeira palavra e nomes próprios com maiúscula).
- Títulos sem artigo no início. Errado: "O servidor TR-069", "A fila de tarefas", "Os menus do admin". Certo: "Servidor TR-069", "Fila de tarefas", "Menus do admin".
- Sem emoji. Sem tabelas onde prosa basta. Prefira prosa a listas.
- Sem formato de carta (saudação, despedida, linha de assunto).

### Vocabulário proibido

Adjetivos: abrangente, adepto, animado, crucial, dinâmico, disruptivo, eficaz, eficiente, emocionante, envolvente, essencial, estratégico, exemplar, fascinante, fundamental, imperativo, inestimável, inovador, inspirador, instigante, louvável, meticuloso, minucioso, multifacetado, poderoso, renomado, revolucionário, robusto, significativo, sinérgico, transformador, único, valioso, vibrante, vital, rico (figurado), profundo (metafórico), impressionante, extraordinário.

Verbos: destacar, ressaltar, enfatizar, evidenciar, exemplificar, incorporar, fomentar, cultivar (figurado), aprimorar e melhorar (genéricos), alinhar-se com, contribuir para, moldar, refletir e simbolizar (análise superficial), mergulhar (metafórico), promover, sublinhar, navegar pelo cenário, embarcar em, transcender, potencializar, revolucionar, sacramentar, perpetuar, garantir.

Substantivos: cenário, panorama, paisagem, tapeçaria, mosaico (todos metafóricos), marco, ponto focal, legado duradouro, testemunho de, comprometimento com, interação (abstrato), intricâncias, potencial, experiência, aliado, chave (como adjetivo), insight, sinergia, âmbito.

Conectivos: além disso, adicionalmente, notavelmente, certamente, portanto, assim, contudo, na verdade, frequentemente, consequentemente, sem dúvida, de forma fluida, importante considerar, lembre-se de que, no fim das contas, pode-se argumentar que, pode-se dizer, vale destacar que, vamos mergulhar, em última instância.

Expressões: insights valiosos, prova de, experiência imersiva, design elegante, jornada de, mudança de jogo, estado da arte (genérico), pensar fora da caixa.

Termos técnicos necessários (médicos, matemáticos, de engenharia) são exceção.

### Estruturas proibidas

- Trocar "é", "foi", "são", "tem" por "serve como", "atua como", "representa um marco", "destaca-se como", "possui", "apresenta", "oferece".
- Paralelismo negativo: "não apenas X, mas também Y", "não se trata de X, trata-se de Y", "não é sobre X, é sobre Y".
- Listas mecânicas de três itens ou três adjetivos seguidos.
- "De X a Y" sem escala real ("do problema à solução"). Escalas reais são permitidas ("de 1990 a 2000").
- Frases feitas: "é um testemunho de", "desempenha um papel vital", "reflete tendências mais amplas", "ponto de virada", "panorama em evolução", "marca indelével", "profundamente enraizado", "no coração de", "Desafios e perspectivas futuras" como título.
- Gerúndio conclusivo no fim da frase ("...garantindo que", "...destacando sua importância", "...contribuindo para").
- Variação de sinônimos só para variar. Use o termo preciso e repita.
- Parágrafo iniciado por conectivo.

### Editorialização e atribuição

- Sem "é importante notar", "vale mencionar", "neste artigo", "na era digital".
- Sem exagerar impacto ou importância sem dado concreto.
- Sem atribuição vaga ("especialistas dizem", "fontes indicam", "relatórios sugerem"). Cite a fonte ou não atribua.
- Sem listar cobertura de mídia ou notoriedade.

### Como escrever

- Fatos específicos e verificáveis. Números no lugar de adjetivos ("aumento de 23%", não "aumento significativo").
- Verbos diretos ("fez", "ocorreu", "resultou em").
- Frases curtas e declarativas, com comprimento variado de forma natural.
- Tom seco e enciclopédico.
- Teste: se a frase serve para qualquer outro tema trocando só o sujeito, ou se poderia estar num folder comercial ou num post de LinkedIn, reescreva com fatos concretos.
