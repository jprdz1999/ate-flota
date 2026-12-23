-- ═════════════════════════════════════════════════════════════════════════════
-- ROL ETZATLÁN — Fase 5 (Tablero e incidencias). APLICADO a producción 2026-12-23 (rol_etzatlan_fase5).
--   * Al editar una incidencia, quién la registró y cuándo no se puede cambiar,
--     y quién la resolvió lo pone el servidor (no el teléfono).
-- No toca nada fuera del módulo.
-- ═════════════════════════════════════════════════════════════════════════════

create or replace function public.rol_incidencias_guardar() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.id := old.id; new.fecha := old.fecha; new.creado_at := old.creado_at;
  new.usuario_id := old.usuario_id; new.usuario_nombre := old.usuario_nombre;
  if new.resuelta and not old.resuelta then
    new.resuelta_at := now(); new.resuelta_por := public.rol_mi_nombre();
  elsif not new.resuelta then
    new.resuelta_at := null; new.resuelta_por := null;
  else
    new.resuelta_at := old.resuelta_at; new.resuelta_por := old.resuelta_por;
  end if;
  return new;
end $$;

drop trigger if exists rol_incidencias_guardar on public.rol_incidencias;
create trigger rol_incidencias_guardar before update on public.rol_incidencias
  for each row execute function public.rol_incidencias_guardar();
