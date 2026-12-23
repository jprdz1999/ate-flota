-- ═════════════════════════════════════════════════════════════════════════════
-- ROL ETZATLÁN — Fase 4 (Taquilla). APLICADO a producción 2026-12-23 (rol_etzatlan_fase4).
--   * rol_preparar_dia(fecha): además de admin y despachador, cualquier cuenta
--     del rol (boletero) puede crear las salidas de HOY desde el horario maestro,
--     por si nadie ha abierto el rol del día. Solo hoy, nunca duplica, y no
--     asigna unidades ni operadores. Mañana y otros días siguen siendo solo de
--     admin y despachador.
-- No toca nada fuera del módulo.
-- ═════════════════════════════════════════════════════════════════════════════

create or replace function public.rol_preparar_dia(p_fecha date) returns int
language plpgsql security definer set search_path = '' as $$
declare n int; r text := coalesce(public.rol_mi_rol(), '');
begin
  if r not in ('admin','despachador') and not (r <> '' and p_fecha = public.rol_hoy()) then
    raise exception 'Sin permiso.' using errcode = 'insufficient_privilege';
  end if;
  if p_fecha < public.rol_hoy() - 1 or p_fecha > public.rol_hoy() + 7 then
    raise exception 'Solo se prepara el rol de ayer a una semana.' using errcode = 'check_violation';
  end if;
  insert into public.rol_corridas (fecha, horario_id, base_id, hora, destino_id)
  select p_fecha, h.id, h.base_id, h.hora, h.destino_id
    from public.rol_horario h
   where h.activo and h.tipo_dia = public.rol_tipo_dia(p_fecha)
  on conflict (fecha, horario_id) where horario_id is not null do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
