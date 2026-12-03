# Planejamento de Endpoints (Flutter -> Supabase)

Este documento mapeia as interações principais do aplicativo com o backend.

## 1. Módulo de Autenticação (Auth)
*   **Sign Up**: `supabase.auth.signUp()` (com `metadata` contendo `tipo_usuario`, `razao_social`, `cnpj`, etc).
*   **Sign In**: `supabase.auth.signInWithPassword()`.

## 2. Módulo de Vagas (Estabelecimento)
*   **Criar Vaga**: `supabase.from('vagas').insert(...)`
*   **Listar Vagas**: `supabase.from('vagas').select('*, estabelecimentos(*)')`
*   **Cancelar Vaga**: `supabase.from('vagas').update({'status': 'cancelada'}).eq('id', ...)`

## 3. Módulo de Candidatura (Trabalhador)
*   **Candidatar-se**: `supabase.from('diarias_realizadas').insert(...)` (Inicia o processo de match).
*   **Minhas Diárias**: `supabase.from('diarias_realizadas').select('*, vagas(*, estabelecimentos(*))').eq('trabalhador_id', ...)`

## 4. Módulo de Gestão de Diárias
*   **Confirmar/Finalizar Diária**: `supabase.from('diarias_realizadas').update({'status_alocacao': 'concluído'}).eq('id', ...)`
*   **Avaliar**: `supabase.from('avaliacoes').insert(...)`
*   **Obter Reputação**: `supabase.rpc('obter_reputacao_trabalhador', {'p_trabalhador_id': ...})`
