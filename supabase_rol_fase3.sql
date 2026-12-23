-- ═════════════════════════════════════════════════════════════════════════════
-- ROL ETZATLÁN — Fase 3 (Rol del día). APLICADO a producción 2026-12-23 (rol_etzatlan_fase3).
-- Si el día origen tiene dos salidas iguales (base, hora, destino), manda la del
-- horario maestro sobre una agregada a mano.
--   * rol_preparar_dia(fecha): crea las salidas del día desde el horario maestro
--     (L–J o V–S–D). Se puede llamar varias veces: nunca duplica.
--   * rol_copiar_rol(fecha): llena las salidas VACÍAS con la unidad y el operador
--     del último día que tenga rol. No copia unidades que hoy estén en taller.
-- Solo admin y despachador. No toca nada fuera del módulo.
-- ═════════════════════════════════════════════════════════════════════════════

-- Una salida del horario maestro aparece una sola vez por día.
create unique index if not exists rol_corridas_dia_horario
  on public.rol_corridas (fecha, horario_id) where horario_id is not null;

create or replace function public.rol_tipo_dia(p_fecha date) returns text
language sql immutable set search_path = '' as $$
  select case when extract(isodow from p_fecha) between 1 and 4 then 'LJ' else 'VSD' end
$$;

create or replace function public.rol_preparar_dia(p_fecha date) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if coalesce(public.rol_mi_rol(), '') not in ('admin','despachador') then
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

create or replace function public.rol_copiar_rol(p_fecha date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare origen date; n int; t int;
begin
  if coalesce(public.rol_mi_rol(), '') not in ('admin','despachador') then
    raise exception 'Sin permiso.' using errcode = 'insufficient_privilege';
  end if;
  select max(fecha) into origen from public.rol_corridas
   where fecha < p_fecha and estado <> 'cancelada' and (bus_id is not null or operador_id is not null);
  if origen is null then
    return jsonb_build_object('origen', null, 'copiadas', 0, 'taller', 0);
  end if;

  with s as (
    select distinct on (base_id, hora, destino_id) base_id, hora, destino_id, bus_id, operador_id,
           bus_id is not null and public.rol_estado_actual(bus_id) = 'taller' as en_taller
      from public.rol_corridas
     where fecha = origen and estado <> 'cancelada' and (bus_id is not null or operador_id is not null)
     order by base_id, hora, destino_id, (horario_id is null), creado_at)
  select count(*) into t from public.rol_corridas c join s using (base_id, hora, destino_id)
   where c.fecha = p_fecha and c.estado <> 'cancelada' and c.bus_id is null and c.operador_id is null and s.en_taller;

  with s as (
    select distinct on (base_id, hora, destino_id) base_id, hora, destino_id, bus_id, operador_id,
           bus_id is not null and public.rol_estado_actual(bus_id) = 'taller' as en_taller
      from public.rol_corridas
     where fecha = origen and estado <> 'cancelada' and (bus_id is not null or operador_id is not null)
     order by base_id, hora, destino_id, (horario_id is null), creado_at)
  update public.rol_corridas c
     set bus_id = case when s.en_taller then null else s.bus_id end,
         operador_id = s.operador_id
    from s
   where c.fecha = p_fecha and c.estado <> 'cancelada'
     and c.bus_id is null and c.operador_id is null
     and not (s.en_taller and s.operador_id is null)   -- no habría nada que copiar
     and (c.base_id, c.hora, c.destino_id) = (s.base_id, s.hora, s.destino_id);
  get diagnostics n = row_count;
  return jsonb_build_object('origen', origen, 'copiadas', n, 'taller', t);
end $$;

revoke execute on function public.rol_tipo_dia(date), public.rol_preparar_dia(date), public.rol_copiar_rol(date)
  from public, anon;
grant execute on function public.rol_tipo_dia(date), public.rol_preparar_dia(date), public.rol_copiar_rol(date)
  to authenticated;
