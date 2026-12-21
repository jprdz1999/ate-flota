-- ═════════════════════════════════════════════════════════════════════════════
-- SEGURIDAD — cierra lo que hoy basta con "tener sesión" para usar.
-- APLICADO a producción 2026-12-21 (migración rol_etzatlan_seguridad). Revertir: supabase_rol_seguridad_revertir.sql
--
-- Para la app actual no cambia nada: toda cuenta de ate-flota tiene
-- app_metadata.role (admin|user) y cities, y es_flota() las deja pasar igual que antes.
-- Lo que cambia: una cuenta SIN rol de flota (boletero, o alguien que se haya
-- registrado solo) ya no puede leer las fotos de chequeos ni tocar operadores.
--
-- ADEMÁS (no es SQL): Supabase → Authentication → Sign In / Providers →
-- desactivar "Allow new users to sign up". Las cuentas solo las crea el servidor.
-- ═════════════════════════════════════════════════════════════════════════════

create or replace function public.es_flota() returns boolean
language sql stable set search_path = '' as $$
  select coalesce(public.jwt_role() in ('admin','user') and public.jwt_cities() is not null, false)
$$;
revoke execute on function public.es_flota() from public, anon;
grant execute on function public.es_flota() to authenticated;

-- Operadores: flota (como hoy, lo usa chequeo.html) + despacho del rol.
drop policy if exists operadores_all on public.operadores;
create policy operadores_select on public.operadores for select to authenticated
  using (public.es_flota() or public.rol_mi_rol() in ('admin','despachador'));
create policy operadores_insert on public.operadores for insert to authenticated
  with check (public.es_flota() or public.rol_mi_rol() in ('admin','despachador'));
create policy operadores_update on public.operadores for update to authenticated
  using (public.es_flota() or public.rol_mi_rol() in ('admin','despachador'))
  with check (public.es_flota() or public.rol_mi_rol() in ('admin','despachador'));
create policy operadores_delete on public.operadores for delete to authenticated
  using (public.jwt_role() = 'admin' or public.rol_mi_rol() = 'admin');

drop policy if exists operador_alias_all on public.operador_alias;
create policy operador_alias_flota on public.operador_alias for all to authenticated
  using (public.es_flota()) with check (public.es_flota());

-- Bases: flota o cualquiera del módulo.
drop policy if exists bases_select on public.bases;
create policy bases_select on public.bases for select to authenticated
  using (public.es_flota() or public.rol_mi_rol() is not null);

-- Fotos de chequeos (bucket privado): solo flota.
drop policy if exists "chq authenticated read"   on storage.objects;
drop policy if exists "chq authenticated update" on storage.objects;
drop policy if exists "chq authenticated write"  on storage.objects;
create policy "chq flota read"   on storage.objects for select to authenticated
  using (bucket_id = 'chequeos' and public.es_flota());
create policy "chq flota update" on storage.objects for update to authenticated
  using (bucket_id = 'chequeos' and public.es_flota())
  with check (bucket_id = 'chequeos' and public.es_flota());
create policy "chq flota write"  on storage.objects for insert to authenticated
  with check (bucket_id = 'chequeos' and public.es_flota());
