# Planejamento de endpoints (Flutter -> Supabase)

Este documento lista as chamadas que o app Flutter faz ao Supabase, com o pacote `supabase_flutter`. As regras por trás de cada chamada estão em [DOCUMENTACAO_BANCO_88FREE.md](DOCUMENTACAO_BANCO_88FREE.md). Ele segue as migrations até `20261214000200_realtime_notificacoes.sql`.

O app escreve só nas colunas com GRANT para `authenticated`. Valores, taxas e status internos são calculados pelo banco, e qualquer outra coluna enviada pelo app é recusada com `permission denied`. Erros de regra de negócio chegam como `PostgrestException` com a mensagem em português, que o app pode mostrar ao usuário.

Dúvida sobre uma regra ou resultado diferente do esperado vira Issue neste repositório, com o modelo "Dúvida sobre regra do banco" (`.github/ISSUE_TEMPLATE/duvida-regra-banco.yml`), que aplica o rótulo `question`.

Coordenadas vão como texto EWKT, com longitude antes da latitude: `'SRID=4326;POINT(-46.7656 -1.0536)'`.

## Cadastro e login

O tipo de conta vai nos metadados do `signUp`. A trigger `handle_new_user` cria a linha em `profiles` (trabalhador) ou em `estabelecimentos` (contratante).

```dart
// Trabalhador
await supabase.auth.signUp(email: email, password: senha, data: {
  'tipo_usuario': 'trabalhador',
  'full_name': nome,
  'cpf': cpf,
  'phone': telefone,
});

// Contratante
await supabase.auth.signUp(email: email, password: senha, data: {
  'tipo_usuario': 'contratante',
  'razao_social': razaoSocial,
  'cnpj': cnpj,
  'endereco': endereco,
});

await supabase.auth.signInWithPassword(email: email, password: senha);

// Depois do login: 'invalido', 'cadastrado' (em outra conta) ou 'disponivel'.
// Só o documento da própria conta, até 5 consultas por hora.
final estado = await supabase.rpc('documento_disponivel', params: {'p_documento': cpfOuCnpj});
```

CPF e CNPJ podem ir com pontuação. Um documento que já existe em outra conta não derruba o `signUp`. A conta é criada com o documento vazio. Depois do login, o app chama `documento_disponivel` com o documento informado no cadastro. Com `cadastrado`, mostra que o documento já tem conta e pede outro. A correção vai em `auth.updateUser(UserAttributes(data: {'cpf': novo}))` e depois em `profiles.cpf` (ou `estabelecimentos.cnpj`). A função recusa documento de outra pessoa e a sexta consulta na hora, com mensagens em português que o app pode mostrar. Trocar CPF ou CNPJ no perfil conta no mesmo limite.

## Perfil do trabalhador

```dart
// Colunas liberadas: full_name, cpf, phone, localizacao, online
await supabase.from('profiles').update({'phone': telefone}).eq('id', uid);

// Funções que o trabalhador exerce (perfil técnico do match)
await supabase.from('funcoes').select();
await supabase.from('trabalhador_funcoes').insert({'trabalhador_id': uid, 'funcao_id': funcaoId});
await supabase.from('trabalhador_funcoes').delete().match({'trabalhador_id': uid, 'funcao_id': funcaoId});

// Botão online da Home. Enquanto online, o app atualiza a localização.
await supabase.from('profiles').update({
  'online': true,
  'localizacao': 'SRID=4326;POINT($lng $lat)',
}).eq('id', uid);
```

Ao sair do app ou desligar o botão, o app grava `online: false`. Só trabalhador online recebe `vaga_disponivel`.

## Estabelecimento

```dart
final estab = await supabase.from('estabelecimentos').select().eq('dono_id', uid).single();

// Colunas liberadas: razao_social, cnpj, endereco, localizacao
await supabase.from('estabelecimentos').update({
  'localizacao': 'SRID=4326;POINT($lng $lat)',
}).eq('id', estab['id']);
```

Sem `localizacao`, a vaga não tem match e o ponto digital não confere a distância.

## Vagas (estabelecimento)

```dart
// Colunas liberadas no INSERT: estabelecimento_id, funcao_id, data_diaria,
// valor_pagamento, duracao_prevista_minutos, clima_na_solicitacao
final vaga = await supabase.from('vagas').insert({
  'estabelecimento_id': estabId,
  'funcao_id': funcaoId,
  'data_diaria': inicio.toUtc().toIso8601String(),
  'valor_pagamento': 100.00,
  'duracao_prevista_minutos': 480,
  'clima_na_solicitacao': 'bom',
}).select().single();

// Valores para a tela de confirmação
final valores = await supabase.rpc('previa_valores_vaga', params: {'p_vaga_id': vaga['id']});

// Edição só com a vaga aberta. Depois do aceite, só cancelar.
await supabase.from('vagas').update({'valor_pagamento': 120.00}).eq('id', vagaId);
await supabase.from('vagas').update({'status': 'cancelada'}).eq('id', vagaId);

// Candidatos do match, por pontuação, e convite
await supabase.rpc('sugerir_trabalhadores', params: {'p_vaga_id': vagaId, 'p_limite': 10});
await supabase.rpc('convidar_trabalhador', params: {'p_vaga_id': vagaId, 'p_trabalhador_id': trabalhadorId});
```

Vaga não é apagada pelo app. A taxa de urgência (vaga com menos de 48 h) e o adicional de clima são calculados pelo banco. `previa_valores_vaga` devolve `total_estabelecimento` para o contratante e `liquido_trabalhador` para o trabalhador.

## Vagas e aceite (trabalhador)

```dart
// Vagas abertas que passam nos critérios do match
await supabase.rpc('vagas_compativeis', params: {'p_limite': 20});

// Valor que o trabalhador recebe
await supabase.rpc('previa_valores_vaga', params: {'p_vaga_id': vagaId});

// Aceite: o primeiro que aceita leva
await supabase.from('diarias_realizadas').insert({'vaga_id': vagaId, 'trabalhador_id': uid});

// Minhas diárias
await supabase.from('diarias_realizadas')
    .select('*, vagas(*, estabelecimentos(razao_social, endereco))')
    .eq('trabalhador_id', uid);

// Cancelamento antes do início da jornada
await supabase.from('diarias_realizadas').update({'status_alocacao': 'cancelado'}).eq('id', diariaId);
```

O aceite exige CPF no perfil e passa pelas regras anti-vínculo. O status `concluído` não existe. A diária segue `confirmado`, `em_andamento` (só pelo ponto) e `pago`.

## Ponto digital e hora extra

```dart
// Trabalhador no local (até 300 m do estabelecimento, a partir de 120 min antes)
final jornadaId = await supabase.rpc('registrar_chegada', params: {
  'p_diaria_id': diariaId, 'p_latitude': lat, 'p_longitude': lng, 'p_uniformizado': true,
});

// ADM confirma o início. A diária passa para em_andamento.
await supabase.rpc('confirmar_inicio_jornada', params: {'p_jornada_id': jornadaId, 'p_uniforme_confirmado': true});

await supabase.rpc('pausar_jornada', params: {'p_jornada_id': jornadaId});
await supabase.rpc('retomar_jornada', params: {'p_jornada_id': jornadaId});

// Hora extra: o ADM pede (15 a 240 min) e o trabalhador responde
final pedidoId = await supabase.rpc('solicitar_hora_extra', params: {'p_jornada_id': jornadaId, 'p_minutos': 60, 'p_motivo': 'Fechamento'});
await supabase.rpc('responder_hora_extra', params: {'p_hora_extra_id': pedidoId, 'p_aceitar': true});

// Encerramento por qualquer das partes. Devolve os minutos trabalhados.
await supabase.rpc('encerrar_jornada', params: {'p_jornada_id': jornadaId});

// Contador para as duas partes
await supabase.from('vw_jornadas').select().eq('diaria_id', diariaId).single();

// Pagamento pelo ADM, com a jornada encerrada
await supabase.from('diarias_realizadas').update({'status_alocacao': 'pago'}).eq('id', diariaId);
```

O pagamento pelo app sai quando o gateway de pagamento estiver integrado (Issue #7).

## Avaliações

```dart
// Só em diária paga, uma por avaliador e vaga
await supabase.from('avaliacoes').insert({
  'vaga_id': vagaId,
  'avaliador_perfil_id': uid,                   // trabalhador avalia
  'avaliado_estabelecimento_id': estabId,
  'nota': 5,
  'comentario': 'Equipe organizada',
});

await supabase.rpc('obter_reputacao_trabalhador', params: {'p_trabalhador_id': id});
await supabase.rpc('obter_reputacao_estabelecimento', params: {'p_estab_id': id});
await supabase.rpc('obter_perfis_publicos', params: {'p_ids': [id1, id2]});
```

O estabelecimento avalia com `avaliador_estabelecimento_id` e `avaliado_perfil_id`.

## Carteira e saque

```dart
await supabase.rpc('obter_meu_saldo');
await supabase.from('transacoes_financeiras').select().order('created_at', ascending: false);

// Prévia com a taxa fora da janela (terça e sexta sem taxa)
await supabase.rpc('simular_saque', params: {'p_valor': 50.00});
await supabase.rpc('solicitar_saque', params: {'p_valor': 50.00});
```

INSERT direto em `transacoes_financeiras` é bloqueado. O envio do PIX depende da Issue #8.

## Uniforme

```dart
await supabase.from('produtos_uniforme').select();
await supabase.from('pedidos_uniforme').insert({
  'trabalhador_id': uid, 'produto_id': produtoId, 'tamanho': 'M', 'quantidade': 1,
});
// O app só cancela pedido pendente
await supabase.from('pedidos_uniforme').update({'status': 'cancelado'}).eq('id', pedidoId);
await supabase.rpc('meu_status_uniforme');
```

## Seguro do turno e contratos

```dart
// Apólice do turno, para o aviso no aceite e no check-in
await supabase.from('seguros_turno').select().eq('diaria_id', diariaId).maybeSingle();

// Contrato assinado no gov.br: upload na pasta do trabalhador
await supabase.storage.from('contratos').upload('$uid/$nomeArquivo.pdf', arquivo);
await supabase.from('contratos').select().eq('trabalhador_id', uid);
```

A linha em `contratos` é gravada pela Edge Function `validar-contrato` (Issue #23). O app só lê o status.

## Notificações

```dart
await supabase.from('notificacoes').select().order('created_at', ascending: false);
await supabase.from('notificacoes').update({'mensagem_lida': true}).eq('id', notificacaoId);

// Tempo real: pop-up de vaga nova (vaga_disponivel) e fechamento (vaga_preenchida)
supabase.channel('notificacoes')
  .onPostgresChanges(
    event: PostgresChangeEvent.insert,
    schema: 'public',
    table: 'notificacoes',
    callback: (payload) => tratar(payload.newRecord),
  )
  .subscribe();
```

A tabela `notificacoes` está na publicação `supabase_realtime`, e o Realtime aplica o RLS, então cada usuário recebe só as próprias notificações. Com o app fechado, o aviso depende do push (Issue #10). O contratante filtra por `estabelecimento_id` e o trabalhador por `trabalhador_id`. A coluna `tipo` identifica o evento. A lista de tipos está na seção "Notificações" da documentação do banco.

## Funções só do sistema

Estas funções aceitam só a service_role e são chamadas por jobs e Edge Functions, nunca pelo app: `registrar_clima_vaga`, `vagas_para_monitorar_clima`, `seguros_para_emitir` e `registrar_apolice_seguro`.
