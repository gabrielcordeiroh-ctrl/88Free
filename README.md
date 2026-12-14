# 88Free

A **88Free** é uma plataforma que liga trabalhadores autônomos a estabelecimentos que precisam de mão de obra por diária. O estabelecimento publica a vaga, o trabalhador aceita, registra o ponto no dia pelo app e recebe o valor no extrato da plataforma.

Este repositório contém o backend: um projeto Supabase com PostgreSQL 17, regras de negócio em triggers e funções RPC, e a documentação do banco. O app é feito em Flutter e fala com o banco pela API do Supabase.

## Funcionalidades

- Cadastro de trabalhadores (CPF) e estabelecimentos (CNPJ) pelo Supabase Auth.
- Vagas de diária para Serviços Gerais, Garçom, Operador de Caixa e Repositor.
- Taxa de urgência para vagas publicadas com menos de 48 h de antecedência.
- Regras anti-vínculo empregatício: intervalo mínimo entre diárias e limite de 14 diárias em 30 dias no mesmo estabelecimento.
- Ponto digital com geolocalização, confirmação do ADM, pausas e encerramento.
- Hora extra pedida pelo estabelecimento e aceita pelo trabalhador, com adicional.
- Adicional de clima para a locomoção do trabalhador, com integração a uma API de clima.
- Extrato e saldo do trabalhador, com saque sem taxa nas janelas definidas.
- Venda de uniforme, com desconto nas taxas para o trabalhador uniformizado.
- Notificações e avaliações entre as partes de cada diária.

## Estrutura

```
.
├── README.md
├── Documentação_88_free/
│   ├── DOCUMENTACAO_BANCO_88FREE.md   referência do banco
│   ├── ENDPOINTS_PLAN.md              chamadas do app ao Supabase
│   └── ALTERACOES_2026-12-02.md       mudanças da revisão de dezembro
└── supabase/
    ├── config.toml                    configuração do Supabase local
    ├── migrations/                    schema, regras e permissões
    ├── seed.sql                       dados de desenvolvimento
    └── snippets/                      testes automatizados em SQL
```

## Requisitos

- [Supabase CLI](https://supabase.com/docs/guides/local-development/cli/getting-started) 2.x
- Docker Desktop

## Ambiente local

```bash
git clone https://github.com/gabrielcordeiroh-ctrl/88Free.git
cd 88Free
supabase start
supabase db reset
```

O `db reset` aplica as migrations e o `seed.sql`. O Supabase Studio fica em http://localhost:54323.

Usuários da seed, todos com a senha `senha123`:

| E-mail | Perfil |
|---|---|
| `trabalhador@88free.com` | João da Silva, trabalhador |
| `trabalhadora@88free.com` | Maria Souza, trabalhadora |
| `contratante@88free.com` | Padaria Central, contratante |

A seed só roda no ambiente local. Ela não vai para o projeto remoto no `supabase db push`.

## Testes

Os testes ficam em `supabase/snippets/`. Cada arquivo roda numa transação desfeita no final, simula usuários logados e para no primeiro resultado diferente do esperado.

```bash
for f in supabase/snippets/teste_*.sql; do
  docker exec -i supabase_db_88Free psql -U postgres -v ON_ERROR_STOP=1 < "$f"
done
```

Cada verificação aprovada aparece como `NOTICE: OK`. Uma falha interrompe o arquivo com `FALHOU`.

| Arquivo | Cobertura |
|---|---|
| `teste_01_cadastro_e_lgpd.sql` | CPF e CNPJ, visibilidade de perfis e saldos |
| `teste_02_vagas_urgencia_cancelamento.sql` | Taxa de urgência, campos protegidos, cancelamento |
| `teste_03_alocacao_anti_clt.sql` | Aceite, alocação única, regras anti-vínculo |
| `teste_04_ponto_hora_extra_pagamento.sql` | Ponto digital, hora extra, pagamento, avaliações |
| `teste_05_clima.sql` | Adicional de clima |
| `teste_06_saque_uniforme.sql` | Saque, janelas, uniforme e benefício |
| `teste_07_taxa_seguro_match.sql` | Taxa de intermediação, repasse da urgência, seguro do turno e match |
| `teste_08_documento_disponivel.sql` | Conferência do próprio CPF ou CNPJ e limite de consultas |
| `teste_09_contratos.sql` | Contratos e bucket de contratos |

A CI (`.github/workflows/ci.yml`) roda todos esses arquivos em cada PR e em cada push na `main`, com a Supabase CLI 2.106.0. Um `FALHOU` reprova o PR.

## Deploy

```bash
supabase link --project-ref <id-do-projeto>
supabase db push
```

Antes do primeiro push depois da revisão de dezembro, leia a seção "Aplicação" de [ALTERACOES_2026-12-02.md](Documentação_88_free/ALTERACOES_2026-12-02.md).

## Integrações externas

Algumas partes dependem de serviços fora do banco:

- Job agendado de clima, que chama `vagas_para_monitorar_clima` e `registrar_clima_vaga`.
- Gateway de pagamento da diária e de PIX para os saques.
- Gateway e logística dos pedidos de uniforme.
- Envio de push a partir da tabela `notificacoes`.

Os detalhes estão em [DOCUMENTACAO_BANCO_88FREE.md](Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md#integrações-externas-e-premissas).

## Documentação

| Documento | Conteúdo |
|---|---|
| [DOCUMENTACAO_BANCO_88FREE.md](Documentação_88_free/DOCUMENTACAO_BANCO_88FREE.md) | Modelo de dados, permissões, regras, funções RPC e parâmetros |
| [ENDPOINTS_PLAN.md](Documentação_88_free/ENDPOINTS_PLAN.md) | Chamadas do app Flutter ao Supabase, com exemplos em Dart |
| [ALTERACOES_2026-12-02.md](Documentação_88_free/ALTERACOES_2026-12-02.md) | Correções e funcionalidades da revisão de dezembro de 2026 e impacto no app |
