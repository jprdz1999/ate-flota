-- Módulo Cargas (combustible) — Fase 1. Este repo no tiene migrations tooling;
-- se documenta aquí para historial. Aplicada vía el MCP de Supabase el 2026-10-06
-- (solo agrega: tabla nueva, columna nullable, trigger — no toca datos existentes).
--
-- Decisiones:
--   * El odómetro vivo sigue siendo buses.km (no se renombra a km_actual: lo
--     leen index.html, chequeo.html y su cola offline).
--   * Alcance por ciudad, igual que el resto de la app (city_allowed). No hay
--     supervisor por unidad todavía; supervisor_id es quién capturó la carga.
--   * Sin precios: solo litros.

-- ── Capacidad del tanque (litros) para la advertencia "exceso_litros" ─────────
alter table buses add column if not exists capacidad_tanque numeric
  check (capacidad_tanque is null or capacidad_tanque > 0);

-- ── Cargas ───────────────────────────────────────────────────────────────────
create table cargas (
  id             uuid primary key default gen_random_uuid(),
  bus_id         text not null references buses(id),
  supervisor_id  uuid not null default auth.uid(),   -- usuario que capturó
  usuario_email  text default (auth.jwt() ->> 'email'),
  fecha          date not null,
  litros         numeric(8,2) not null check (litros > 0),
  odometro       integer not null check (odometro >= 0),  -- lectura en ese momento
  tanque_lleno   boolean not null default true,
  foto_ticket    text,                                -- Fase 3 (storage path)
  flags          text[] not null default '{}',        -- km_menor | salto_km | exceso_litros | rendimiento_anomalo
  notas          text,
  created_at     timestamptz not null default now()
);
create index cargas_bus_fecha_idx on cargas (bus_id, fecha desc, odometro desc);
create index cargas_fecha_idx on cargas (fecha desc);

-- RLS: mismo patrón city-scoped que danos/chequeos_rapidos (vía bus_id -> buses.city).
-- Al insertar, supervisor_id tiene que ser el propio usuario.
alter table cargas enable row level security;
create policy cargas_select on cargas for select to authenticated using (
  exists (select 1 from buses b where b.id = cargas.bus_id and city_allowed(b.city)));
create policy cargas_insert on cargas for insert to authenticated with check (
  supervisor_id = auth.uid()
  and exists (select 1 from buses b where b.id = cargas.bus_id and city_allowed(b.city)));
create policy cargas_update on cargas for update to authenticated using (
  jwt_role()='admin' and exists (select 1 from buses b where b.id = cargas.bus_id and city_allowed(b.city))
) with check (
  jwt_role()='admin' and exists (select 1 from buses b where b.id = cargas.bus_id and city_allowed(b.city)));
create policy cargas_delete on cargas for delete to authenticated using (
  jwt_role()='admin' and exists (select 1 from buses b where b.id = cargas.bus_id and city_allowed(b.city)));

-- ── Odómetro: la carga lo avanza en la MISMA transacción ─────────────────────
-- Solo sube (una lectura vieja o una captura atrasada no lo baja). Corre como el
-- usuario que inserta: buses_update ya le permite su ciudad. Como el lote de
-- "Guardar todo" es un solo INSERT, o entran todas las cargas + odómetros o nada.
create or replace function cargas_bump_bus_km() returns trigger
language plpgsql set search_path = '' as $$
begin
  update public.buses set km = new.odometro
   where id = new.bus_id and (km is null or km < new.odometro);
  return new;
end $$;
create trigger cargas_bump_bus_km after insert on cargas
  for each row execute function cargas_bump_bus_km();


-- ═════════════════════════════════════════════════════════════════════════════
-- FASE 2 — consumo, rendimiento y revisión de flags. Aplicada vía el MCP de
-- Supabase el 2026-10-06 (migración cargas_fase2).
-- ═════════════════════════════════════════════════════════════════════════════

-- Revisión de cargas con advertencia (solo admin: cargas_update ya es admin-only).
alter table cargas add column if not exists revisada_por text,
                   add column if not exists revisada_at timestamptz;
create index if not exists cargas_flags_pend_idx on cargas (fecha desc)
  where flags <> '{}' and revisada_at is null;

-- Rendimiento (km/L), método tanque lleno a tanque lleno. Un segmento va de una
-- carga llena a la siguiente carga llena: km = diferencia de odómetros; litros =
-- TODO lo que entró después de la primera llena hasta la segunda inclusive (las
-- cargas parciales intermedias sí suman litros — si se descartaran, el km/L
-- saldría inflado). Las parciales no abren ni cierran segmento. El segmento se
-- fecha con la carga llena que lo cierra.
-- security_invoker: la vista respeta el RLS de cargas/buses (alcance por ciudad).
-- (La app hace este mismo cálculo en JS — rendimientoSegs() en index.html.)
create view cargas_rendimiento with (security_invoker = true) as
with llenas as (
  select id, bus_id, fecha, odometro,
         lag(odometro) over (partition by bus_id order by odometro, created_at) as odo_ini
  from cargas where tanque_lleno
)
select l.id as carga_id, l.bus_id, l.fecha,
       l.odometro - l.odo_ini as km,
       s.litros,
       round((l.odometro - l.odo_ini) / nullif(s.litros, 0), 2) as km_l
from llenas l
cross join lateral (
  select sum(c.litros) as litros from cargas c
  where c.bus_id = l.bus_id and c.odometro > l.odo_ini and c.odometro <= l.odometro
) s
where l.odo_ini is not null and l.odometro > l.odo_ini;

-- Consumo por unidad y mes (sin precios: litros). km/km_l salen de los segmentos
-- que CIERRAN en ese mes; una unidad con cargas pero sin dos llenas tiene km nulo.
create view cargas_mensual with (security_invoker = true) as
with base as (
  select date_trunc('month', c.fecha)::date as mes, c.bus_id,
         sum(c.litros) as litros, count(*) as cargas,
         count(*) filter (where c.flags <> '{}') as con_flags
  from cargas c group by 1, 2
), rend as (
  select date_trunc('month', fecha)::date as mes, bus_id,
         sum(km) as km, sum(litros) as litros_seg
  from cargas_rendimiento group by 1, 2
)
select b.mes, b.bus_id, bu.city, b.litros, b.cargas, b.con_flags,
       r.km, r.litros_seg, round(r.km / nullif(r.litros_seg, 0), 2) as km_l
from base b
join buses bu on bu.id = b.bus_id
left join rend r on r.mes = b.mes and r.bus_id = b.bus_id;

-- ═════════════════════════════════════════════════════════════════════════════
-- Carga liviana (2026-10-06, migración cargas_recientes). La app ya no baja una
-- ventana de 60 días de TODAS las cargas: baja las últimas 20 por unidad (tope
-- unidades × 20 filas sin importar cuánto historial haya) y los litros del mes
-- por unidad desde cargas_mensual.
-- ═════════════════════════════════════════════════════════════════════════════
create view cargas_recientes with (security_invoker = true) as
select * from (
  select c.*, row_number() over (partition by c.bus_id order by c.fecha desc, c.odometro desc, c.created_at desc) as rn
  from cargas c
) x
where rn <= 20;


-- ═════════════════════════════════════════════════════════════════════════════
-- Captura atrasada: el odómetro NO puede pasar el de una carga con fecha
-- posterior de la misma unidad (decisión del usuario 2026-12-11; antes era el
-- flag km_mayor, que se dejaba guardar). Aplicada vía el MCP de Supabase
-- (migración cargas_no_mayor_posterior). Solo INSERT: las cargas viejas con
-- km_mayor se quedan como están. La app valida lo mismo, pero solo ve las
-- últimas 20 cargas por unidad; esta es la validación que manda.
-- ═════════════════════════════════════════════════════════════════════════════
create or replace function cargas_no_mayor_posterior() returns trigger
language plpgsql set search_path = '' as $$
declare sig record;
begin
  select c.fecha, c.odometro into sig
    from public.cargas c
   where c.bus_id = new.bus_id and c.fecha > new.fecha and c.odometro < new.odometro
   order by c.fecha, c.odometro limit 1;
  if found then
    raise exception 'El odómetro de la unidad % (% km) es mayor que el de su carga del % (% km).',
      new.bus_id, new.odometro, to_char(sig.fecha, 'DD/MM/YYYY'), sig.odometro
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger cargas_no_mayor_posterior before insert on cargas
  for each row execute function cargas_no_mayor_posterior();

-- Corrección de odómetros desde la captura (2026-12-11). Cuando una captura
-- atrasada choca con una carga posterior, la app muestra las últimas cargas de
-- la unidad para corregir la que esté mal. El RLS de cargas_update es solo
-- admin, así que la corrección pasa por esta función (security definer) que:
--   * solo toca el odómetro, y solo de unidades de las ciudades del usuario;
--   * marca la carga con el flag odo_corregido, la regresa a "Por revisar" y
--     anota en notas el valor anterior, quién y cuándo;
--   * valida al final que cada carga corregida quede en orden con las demás de
--     su unidad (todas las correcciones de la llamada entran o ninguna);
--   * sube buses.km si la corrección lo pasa (nunca lo baja).
create or replace function public.corregir_odometros_cargas(cambios jsonb)
returns setof public.cargas
language plpgsql security definer set search_path = '' as $$
declare
  ch jsonb; c public.cargas; nuevo int; mal record; ids uuid[] := '{}';
  quien text := coalesce(auth.jwt()->>'email', '?');
begin
  if auth.uid() is null then raise exception 'Sin sesión.'; end if;
  for ch in select * from jsonb_array_elements(cambios) loop
    nuevo := (ch->>'odometro')::int;
    if nuevo is null or nuevo <= 0 then
      raise exception 'Odómetro inválido.' using errcode = 'check_violation';
    end if;
    select * into c from public.cargas where id = (ch->>'id')::uuid for update;
    if not found or not exists (select 1 from public.buses b
                                 where b.id = c.bus_id and public.city_allowed(b.city)) then
      raise exception 'No tienes permiso para corregir esa carga.' using errcode = 'insufficient_privilege';
    end if;
    continue when c.odometro = nuevo;
    update public.cargas set
      odometro = nuevo,
      flags = case when 'odo_corregido' = any(flags) then flags else flags || 'odo_corregido'::text end,
      revisada_at = null, revisada_por = null,
      notas = concat_ws(E'\n', nullif(notas, ''), format('Odómetro corregido %s → %s por %s (%s)',
                c.odometro, nuevo, quien, to_char(now() at time zone 'America/Mexico_City', 'DD/MM/YYYY HH24:MI')))
    where id = c.id;
    ids := ids || c.id;
  end loop;
  for c in select * from public.cargas where id = any(ids) loop
    select y.fecha, y.odometro into mal from public.cargas y
     where y.bus_id = c.bus_id and y.id <> c.id
       and ((y.fecha > c.fecha and y.odometro < c.odometro) or (y.fecha < c.fecha and y.odometro > c.odometro))
     order by abs(y.fecha - c.fecha) limit 1;
    if found then
      raise exception 'La carga del % (% km) queda fuera de orden con la del % (% km).',
        to_char(c.fecha, 'DD/MM/YYYY'), c.odometro, to_char(mal.fecha, 'DD/MM/YYYY'), mal.odometro
        using errcode = 'check_violation';
    end if;
  end loop;
  update public.buses b set km = m.mx
    from (select bus_id, max(odometro) mx from public.cargas where id = any(ids) group by bus_id) m
   where b.id = m.bus_id and (b.km is null or b.km < m.mx);
  return query select * from public.cargas where id = any(ids);
end $$;
revoke execute on function public.corregir_odometros_cargas(jsonb) from public, anon;
grant execute on function public.corregir_odometros_cargas(jsonb) to authenticated;


-- ═════════════════════════════════════════════════════════════════════════════
-- Descartar el km de una carga, conservando sus litros (2026-12-16). Aplicada
-- vía el MCP de Supabase (migración cargas_km_descartado).
-- Cuando el odómetro de una carga está mal y no se sabe el bueno, en vez de
-- borrarla (se perdían los litros) se marca km_descartado:
--   * sus litros siguen contando en el consumo (cargas_mensual no cambia);
--   * su odómetro no abre ni cierra tramos de km/L, y no es referencia para
--     validar otras capturas (trigger y RPC de corrección lo ignoran);
--   * para el km/L, sus litros se suman al tramo lleno-a-lleno en cuyo rango de
--     FECHA cae (no se puede ubicar por odómetro), igual que una parcial. Si se
--     dejaran fuera, el tramo que la contiene saldría con km/L inflado.
-- ═════════════════════════════════════════════════════════════════════════════
alter table cargas add column if not exists km_descartado boolean not null default false;

create or replace view cargas_rendimiento with (security_invoker = true) as
with validas as (
  select * from cargas where not km_descartado
), llenas as (
  select id, bus_id, fecha, odometro, created_at,
         lag(odometro)   over w as odo_ini,
         lag(fecha)      over w as fecha_ini,
         lag(created_at) over w as creada_ini
    from validas where tanque_lleno
  window w as (partition by bus_id order by odometro, created_at)
)
select l.id as carga_id, l.bus_id, l.fecha,
       l.odometro - l.odo_ini as km,
       s.litros + coalesce(d.litros, 0) as litros,
       round((l.odometro - l.odo_ini)::numeric / nullif(s.litros + coalesce(d.litros, 0), 0), 2) as km_l
  from llenas l
  cross join lateral (select sum(c.litros) as litros from validas c
                       where c.bus_id = l.bus_id and c.odometro > l.odo_ini and c.odometro <= l.odometro) s
  cross join lateral (select sum(c.litros) as litros from cargas c
                       where c.bus_id = l.bus_id and c.km_descartado
                         and (c.fecha, c.created_at) >  (l.fecha_ini, l.creada_ini)
                         and (c.fecha, c.created_at) <= (l.fecha, l.created_at)) d
 where l.odo_ini is not null and l.odometro > l.odo_ini;

create or replace view cargas_recientes with (security_invoker = true) as
select id, bus_id, supervisor_id, usuario_email, fecha, litros, odometro, tanque_lleno,
       foto_ticket, flags, notas, created_at, revisada_por, revisada_at, rn, km_descartado
  from (select c.*, row_number() over (partition by c.bus_id order by c.fecha desc, c.odometro desc, c.created_at desc) as rn
          from cargas c) x
 where rn <= 20;

create or replace function public.cargas_no_mayor_posterior() returns trigger
language plpgsql set search_path = '' as $$
declare sig record;
begin
  if new.km_descartado then return new; end if;
  select c.fecha, c.odometro into sig
    from public.cargas c
   where c.bus_id = new.bus_id and not c.km_descartado
     and c.fecha > new.fecha and c.odometro < new.odometro
   order by c.fecha, c.odometro limit 1;
  if found then
    raise exception 'El odómetro de la unidad % (% km) es mayor que el de su carga del % (% km).',
      new.bus_id, new.odometro, to_char(sig.fecha, 'DD/MM/YYYY'), sig.odometro
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
-- corregir_odometros_cargas se reescribió en la misma migración: idéntica a la
-- de arriba, con 'and not y.km_descartado' en la validación de orden.
