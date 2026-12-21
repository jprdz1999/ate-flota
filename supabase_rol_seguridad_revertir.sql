-- Deshace supabase_rol_seguridad.sql: deja las políticas EXACTAMENTE como estaban
-- el 2026-12-21 (copiadas de pg_policies antes del cambio). Solo usar si algo falla.
drop policy if exists operadores_select on public.operadores;
drop policy if exists operadores_insert on public.operadores;
drop policy if exists operadores_update on public.operadores;
drop policy if exists operadores_delete on public.operadores;
create policy operadores_all on public.operadores for all to authenticated using (true) with check (true);

drop policy if exists operador_alias_flota on public.operador_alias;
create policy operador_alias_all on public.operador_alias for all to authenticated using (true) with check (true);

drop policy if exists bases_select on public.bases;
create policy bases_select on public.bases for select to authenticated using (true);

drop policy if exists "chq flota read"   on storage.objects;
drop policy if exists "chq flota update" on storage.objects;
drop policy if exists "chq flota write"  on storage.objects;
create policy "chq authenticated read"   on storage.objects for select to authenticated using (bucket_id = 'chequeos');
create policy "chq authenticated update" on storage.objects for update to authenticated using (bucket_id = 'chequeos');
create policy "chq authenticated write"  on storage.objects for insert to authenticated with check (bucket_id = 'chequeos');
