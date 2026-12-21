-- ═════════════════════════════════════════════════════════════════════════════
-- MÓDULO ROL ETZATLÁN (rama de pasaje) — esquema, permisos y lógica de servidor
-- Rama feature/rol-etzatlan. APLICADA a producción 2026-12-21 (migración rol_etzatlan_esquema).
-- Orden de aplicación:
--   1. supabase_rol_etzatlan.sql   (este archivo)
--   2. supabase_rol_datos.sql      (paradas, tiempos provisionales, destinos, config)
--   3. supabase_rol_seguridad.sql  (cierra huecos de permisos de la app actual)
--
-- Principios:
--   * No duplica catálogos: las unidades son public.buses (solo client='Pasaje'
--     y city='gdl'), los operadores son public.operadores y las bases public.bases.
--   * El rol de cada persona se decide en el SERVIDOR: tabla rol_usuarios (cuentas
--     de pasaje) o, para las cuentas actuales de ate-flota, su app_metadata
--     (admin → admin; user con Guadalajara → despachador). Nunca user_metadata.
--   * Las cuentas de pasaje NO llevan app_metadata.cities: así todas las
--     políticas actuales (city_allowed) les niegan el resto de ate-flota.
--   * El boletero no escribe tablas directo: solo por las funciones
--     rol_reportar / rol_deshacer / rol_boletos, que toman su parada del servidor.
--   * Toda tabla nueva nace con RLS y sin permisos para anon.
-- Zona horaria: America/Mexico_City.
-- ═════════════════════════════════════════════════════════════════════════════

-- ─── Catálogos y configuración ───────────────────────────────────────────────

create table public.rol_paradas (
  id             text primary key,
  nombre         text not null,
  orden          int  not null unique,          -- 1 = Central Vieja … 11 = Etzatlán
  base_id        text references public.bases(id),  -- solo las dos bases
  tiene_boletero boolean not null default false, -- por definir: lo edita el admin
  activa         boolean not null default true
);

-- Minutos ESTIMADOS entre paradas consecutivas, por sentido. Nada fijo en código.
create table public.rol_tiempos (
  sentido        text not null check (sentido in ('gdl_etz','etz_gdl')),
  desde          text not null references public.rol_paradas(id),
  hasta          text not null references public.rol_paradas(id),
  minutos        int  not null check (minutos between 1 and 240),
  confirmado     boolean not null default false,  -- false = provisional
  actualizado_por text,
  actualizado_at timestamptz not null default now(),
  primary key (sentido, desde),
  check (desde <> hasta)
);

create table public.rol_config (
  clave       text primary key,
  valor       jsonb not null,
  descripcion text
);

-- Destinos del rol. Solo los de la línea principal tienen seguimiento por parada.
create table public.rol_destinos (
  id              text primary key,
  nombre          text not null,
  sentido         text check (sentido in ('gdl_etz','etz_gdl')),  -- null = fuera de línea
  base_origen     text references public.bases(id),               -- de dónde sale para tener seguimiento
  con_seguimiento boolean not null default false,
  duracion_min    int check (duracion_min between 1 and 600),       -- estimado, para saber cuándo llega
  activo          boolean not null default true,
  orden           int not null default 100,
  check (not con_seguimiento or (sentido is not null and base_origen is not null))
);

-- Horario maestro: L–J y V–S–D.
create table public.rol_horario (
  id         bigint generated always as identity primary key,
  tipo_dia   text not null check (tipo_dia in ('LJ','VSD')),
  base_id    text not null references public.bases(id),
  hora       time not null,
  destino_id text not null references public.rol_destinos(id),
  activo     boolean not null default true,
  unique (tipo_dia, base_id, hora, destino_id)
);

-- ─── Cuentas de pasaje ───────────────────────────────────────────────────────

create table public.rol_usuarios (
  user_id   uuid primary key references auth.users(id) on delete cascade,
  usuario   text not null unique check (usuario ~ '^[a-z0-9][a-z0-9._-]{2,19}$'),
  nombre    text not null check (length(trim(nombre)) between 2 and 60),
  rol       text not null check (rol in ('admin','despachador','boletero')),
  parada_id text references public.rol_paradas(id),
  activo    boolean not null default true,
  creado_at timestamptz not null default now(),
  creado_por text,
  check (rol <> 'boletero' or parada_id is not null)
);

-- PIN (hash bcrypt) e intentos. Nadie la lee desde el navegador: sin políticas.
create table public.rol_credenciales (
  user_id         uuid primary key references public.rol_usuarios(user_id) on delete cascade,
  pin_hash        text not null,
  intentos        int  not null default 0,
  bloqueado_hasta timestamptz,
  pin_cambiado_at timestamptz not null default now()
);

-- ─── Funciones de identidad (security definer, leen rol_usuarios) ────────────

create or replace function public.rol_hoy() returns date
language sql stable set search_path = '' as $$
  select (now() at time zone 'America/Mexico_City')::date
$$;

-- admin | despachador | boletero | null
create or replace function public.rol_mi_rol() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select u.rol from public.rol_usuarios u where u.user_id = auth.uid() and u.activo),
    case
      when not exists (select 1 from public.rol_usuarios u where u.user_id = auth.uid())
       and public.city_allowed('gdl') then
        case public.jwt_role() when 'admin' then 'admin'
                               when 'user'  then 'despachador' end
    end)
$$;

create or replace function public.rol_mi_parada() returns text
language sql stable security definer set search_path = '' as $$
  select u.parada_id from public.rol_usuarios u
   where u.user_id = auth.uid() and u.activo and u.rol = 'boletero'
$$;

-- Nombre para dejar en cada registro "quién lo hizo".
create or replace function public.rol_mi_nombre() returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select u.nombre from public.rol_usuarios u where u.user_id = auth.uid()),
    auth.jwt() ->> 'email', '?')
$$;

-- Unidad que se puede rolar: solo pasaje de Guadalajara (por ahora).
create or replace function public.rol_es_unidad(p_bus text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.buses b
                  where b.id = p_bus and b.client = 'Pasaje' and b.city = 'gdl')
$$;

-- ─── Estado de cada unidad (taller, local, descanso…) ────────────────────────
-- Bitácora: nunca se edita ni se borra; el estado actual es el último registro.
create table public.rol_unidad_estado (
  id         uuid primary key default gen_random_uuid(),
  bus_id     text not null references public.buses(id),
  estado     text not null check (estado in ('disponible','local','taller','descanso')),
  usuario_id uuid not null default auth.uid(),
  usuario_nombre text not null default public.rol_mi_nombre(),
  at         timestamptz not null default now()
);
create index rol_unidad_estado_bus_at on public.rol_unidad_estado (bus_id, at desc);

create or replace function public.rol_estado_actual(p_bus text) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select e.estado from public.rol_unidad_estado e
                    where e.bus_id = p_bus order by e.at desc limit 1), 'disponible')
$$;

-- Lista de unidades para cualquier usuario del módulo (el boletero no puede leer
-- public.buses: aquí solo ve número y estado).
create or replace function public.rol_unidades()
returns table (bus_id text, nombre text, tipo text, estado text, estado_at timestamptz, estado_por text)
language sql stable security definer set search_path = '' as $$
  select b.id, b.name, b.type, coalesce(e.estado, 'disponible'), e.at, e.usuario_nombre
    from public.buses b
    left join lateral (select x.estado, x.at, x.usuario_nombre from public.rol_unidad_estado x
                        where x.bus_id = b.id order by x.at desc limit 1) e on true
   where public.rol_mi_rol() is not null
     and b.client = 'Pasaje' and b.city = 'gdl'
$$;

-- ─── Corridas del día ────────────────────────────────────────────────────────

create table public.rol_corridas (
  id          uuid primary key default gen_random_uuid(),
  fecha       date not null,
  horario_id  bigint references public.rol_horario(id) on delete set null,
  base_id     text not null references public.bases(id),
  hora        time not null,
  destino_id  text not null references public.rol_destinos(id),
  sentido     text check (sentido in ('gdl_etz','etz_gdl')),  -- lo pone el trigger; null = sin seguimiento
  bus_id      text references public.buses(id),
  operador_id text references public.operadores(id),
  estado      text not null default 'programada' check (estado in ('programada','cancelada')),
  actualizado_por text,
  actualizado_at  timestamptz not null default now(),
  creado_at   timestamptz not null default now()
);
create index rol_corridas_fecha on public.rol_corridas (fecha, hora);
create index rol_corridas_bus   on public.rol_corridas (bus_id, fecha);

create or replace function public.rol_corridas_validar() returns trigger
language plpgsql security definer set search_path = '' as $$
declare d public.rol_destinos;
begin
  select * into d from public.rol_destinos where id = new.destino_id;
  new.sentido := case when d.con_seguimiento and new.base_id = d.base_origen then d.sentido end;
  if new.bus_id is not null
     and (tg_op = 'INSERT' or new.bus_id is distinct from old.bus_id) then
    if not public.rol_es_unidad(new.bus_id) then
      raise exception 'La unidad % no es de pasaje Guadalajara.', new.bus_id using errcode = 'check_violation';
    end if;
    if public.rol_estado_actual(new.bus_id) = 'taller' then
      raise exception 'La unidad % está en taller.', new.bus_id using errcode = 'check_violation';
    end if;
  end if;
  new.actualizado_por := public.rol_mi_nombre();
  new.actualizado_at  := now();
  return new;
end $$;
create trigger rol_corridas_validar before insert or update on public.rol_corridas
  for each row execute function public.rol_corridas_validar();

-- ─── Reportes de paso ("YA PASÓ") ────────────────────────────────────────────
-- id lo genera el teléfono: si el envío se repite al volver la señal, no se duplica.
create table public.rol_reportes (
  id             uuid primary key,
  corrida_id     uuid not null references public.rol_corridas(id) on delete cascade,
  parada_id      text not null references public.rol_paradas(id),
  hora_evento    timestamptz not null,               -- hora del teléfono al tocar
  recibido_at    timestamptz not null default now(), -- hora en que llegó al servidor
  usuario_id     uuid not null,
  usuario_nombre text not null,
  origen         text not null check (origen in ('taquilla','despacho')),
  boletos        int check (boletos between 0 and 200),
  anulado        boolean not null default false,
  anulado_at     timestamptz,
  anulado_por    text
);
create index rol_reportes_corrida on public.rol_reportes (corrida_id) where not anulado;

-- Posición de cada corrida: el reporte vigente MÁS AVANZADO en la ruta.
-- Paradas saltadas no generan reporte; un reporte atrasado no regresa la unidad;
-- dos reportes en la misma parada cuentan como uno (el más temprano).
create view public.rol_posicion with (security_invoker = true) as
with pr as (
  select r.corrida_id, r.parada_id, min(r.hora_evento) as hora, count(*) as reportes,
         case c.sentido when 'gdl_etz' then p.orden else -p.orden end as avance
    from public.rol_reportes r
    join public.rol_corridas c on c.id = r.corrida_id
    join public.rol_paradas  p on p.id = r.parada_id
   where not r.anulado and c.sentido is not null
   group by r.corrida_id, r.parada_id, c.sentido, p.orden
)
select distinct on (corrida_id) corrida_id, parada_id, hora, reportes
  from pr order by corrida_id, avance desc;

create or replace function public.rol_reportar(
  p_id uuid, p_corrida uuid, p_hora timestamptz default null,
  p_boletos int default null, p_parada text default null)
returns public.rol_reportes
language plpgsql security definer set search_path = '' as $$
declare
  r   text := public.rol_mi_rol();
  c   public.rol_corridas;
  par text;
  h   timestamptz;
  res public.rol_reportes;
begin
  if r is null then raise exception 'Sin permiso.' using errcode = 'insufficient_privilege'; end if;
  -- Reenvío del mismo reporte (cola sin señal): se regresa el que ya existe.
  select * into res from public.rol_reportes where id = p_id;
  if found then
    if res.usuario_id <> auth.uid() then raise exception 'Sin permiso.' using errcode = 'insufficient_privilege'; end if;
    return res;
  end if;
  select * into c from public.rol_corridas where id = p_corrida;
  if not found or c.sentido is null then
    raise exception 'Esa corrida no tiene seguimiento por parada.' using errcode = 'check_violation';
  end if;
  if c.estado = 'cancelada' then raise exception 'La corrida está cancelada.' using errcode = 'check_violation'; end if;
  if r = 'boletero' then
    par := public.rol_mi_parada();
    if par is null then raise exception 'Tu cuenta no tiene parada asignada.' using errcode = 'insufficient_privilege'; end if;
    if c.fecha not between public.rol_hoy() - 1 and public.rol_hoy() then
      raise exception 'Solo se reportan corridas de hoy.' using errcode = 'check_violation';
    end if;
  else
    par := p_parada;
  end if;
  if par is null or not exists (select 1 from public.rol_paradas where id = par and activa) then
    raise exception 'Parada inválida.' using errcode = 'check_violation';
  end if;
  -- Hora original del teléfono; nunca en el futuro ni antes del día de la corrida.
  h := least(coalesce(p_hora, now()), now());
  if h < (c.fecha::timestamp at time zone 'America/Mexico_City') - interval '6 hours' then
    raise exception 'La hora del reporte no corresponde a la corrida.' using errcode = 'check_violation';
  end if;
  insert into public.rol_reportes (id, corrida_id, parada_id, hora_evento, usuario_id, usuario_nombre, origen, boletos)
  values (p_id, c.id, par, h, auth.uid(), public.rol_mi_nombre(),
          case when r = 'boletero' then 'taquilla' else 'despacho' end, p_boletos)
  on conflict (id) do nothing
  returning * into res;
  if res.id is null then select * into res from public.rol_reportes where id = p_id; end if;
  return res;
end $$;

-- "Me equivoqué, deshacer": anula (no borra). El boletero solo los suyos.
create or replace function public.rol_deshacer(p_id uuid)
returns public.rol_reportes
language plpgsql security definer set search_path = '' as $$
declare r text := public.rol_mi_rol(); res public.rol_reportes;
begin
  select * into res from public.rol_reportes where id = p_id for update;
  if not found or r is null or (r = 'boletero' and res.usuario_id <> auth.uid()) then
    raise exception 'Sin permiso.' using errcode = 'insufficient_privilege';
  end if;
  if not res.anulado then
    update public.rol_reportes
       set anulado = true, anulado_at = now(), anulado_por = public.rol_mi_nombre()
     where id = p_id returning * into res;
  end if;
  return res;
end $$;

-- Boletos vendidos: opcional, se puede agregar después del "YA PASÓ".
create or replace function public.rol_boletos(p_id uuid, p_boletos int)
returns public.rol_reportes
language plpgsql security definer set search_path = '' as $$
declare r text := public.rol_mi_rol(); res public.rol_reportes;
begin
  select * into res from public.rol_reportes where id = p_id for update;
  if not found or r is null or (r = 'boletero' and res.usuario_id <> auth.uid()) then
    raise exception 'Sin permiso.' using errcode = 'insufficient_privilege';
  end if;
  update public.rol_reportes set boletos = p_boletos where id = p_id returning * into res;
  return res;
end $$;

-- ─── Incidencias ─────────────────────────────────────────────────────────────
create table public.rol_incidencias (
  id            uuid primary key default gen_random_uuid(),
  fecha         date not null default public.rol_hoy(),
  corrida_id    uuid references public.rol_corridas(id) on delete cascade,
  bus_id        text references public.buses(id),
  tipo          text not null check (tipo in ('retraso','falla','no_se_presento','cambio_unidad')),
  minutos       int check (minutos between 1 and 600),
  bus_reemplazo text references public.buses(id),
  resuelta      boolean not null default false,
  usuario_id    uuid not null default auth.uid(),
  usuario_nombre text not null default public.rol_mi_nombre(),
  creado_at     timestamptz not null default now(),
  resuelta_at   timestamptz,
  resuelta_por  text,
  check (corrida_id is not null or bus_id is not null)
);
create index rol_incidencias_fecha on public.rol_incidencias (fecha);

-- ─── Permisos ────────────────────────────────────────────────────────────────

alter table public.rol_paradas       enable row level security;
alter table public.rol_tiempos       enable row level security;
alter table public.rol_config        enable row level security;
alter table public.rol_destinos      enable row level security;
alter table public.rol_horario       enable row level security;
alter table public.rol_usuarios      enable row level security;
alter table public.rol_credenciales  enable row level security;
alter table public.rol_unidad_estado enable row level security;
alter table public.rol_corridas      enable row level security;
alter table public.rol_reportes      enable row level security;
alter table public.rol_incidencias   enable row level security;

-- Nada para anon. Supabase da todos los permisos por omisión: se quitan.
revoke all on public.rol_paradas, public.rol_tiempos, public.rol_config, public.rol_destinos,
              public.rol_horario, public.rol_usuarios, public.rol_credenciales,
              public.rol_unidad_estado, public.rol_corridas, public.rol_reportes,
              public.rol_incidencias, public.rol_posicion
  from anon, authenticated;

grant select on public.rol_paradas, public.rol_tiempos, public.rol_config, public.rol_destinos,
                public.rol_horario, public.rol_usuarios, public.rol_unidad_estado,
                public.rol_corridas, public.rol_reportes, public.rol_incidencias,
                public.rol_posicion
  to authenticated;
grant insert, update, delete on public.rol_paradas, public.rol_tiempos, public.rol_config,
                                public.rol_destinos, public.rol_horario, public.rol_corridas
  to authenticated;
grant insert on public.rol_unidad_estado to authenticated;
grant insert, update on public.rol_incidencias to authenticated;
-- rol_usuarios: el admin cambia nombre/rol/parada/activo; altas y PIN solo por la Edge Function.
grant update (nombre, rol, parada_id, activo) on public.rol_usuarios to authenticated;
-- rol_reportes: sin insert/update directo; solo por las funciones.
-- rol_credenciales: nada.

-- Catálogos: los lee cualquiera del módulo; los edita el admin.
create policy rol_paradas_select  on public.rol_paradas  for select to authenticated using (public.rol_mi_rol() is not null);
create policy rol_paradas_admin   on public.rol_paradas  for all    to authenticated using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');
create policy rol_tiempos_select  on public.rol_tiempos  for select to authenticated using (public.rol_mi_rol() is not null);
create policy rol_tiempos_admin   on public.rol_tiempos  for all    to authenticated using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');
create policy rol_config_select   on public.rol_config   for select to authenticated using (public.rol_mi_rol() is not null);
create policy rol_config_admin    on public.rol_config   for all    to authenticated using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');
create policy rol_destinos_select on public.rol_destinos for select to authenticated using (public.rol_mi_rol() is not null);
create policy rol_destinos_admin  on public.rol_destinos for all    to authenticated using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');
create policy rol_horario_select  on public.rol_horario  for select to authenticated using (public.rol_mi_rol() in ('admin','despachador'));
create policy rol_horario_admin   on public.rol_horario  for all    to authenticated using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');

-- Usuarios: cada quien ve su renglón; el admin ve y edita todos.
create policy rol_usuarios_select on public.rol_usuarios for select to authenticated
  using (user_id = auth.uid() or public.rol_mi_rol() = 'admin');
create policy rol_usuarios_update on public.rol_usuarios for update to authenticated
  using (public.rol_mi_rol() = 'admin') with check (public.rol_mi_rol() = 'admin');

-- Estado de unidades: todos los del módulo lo ven y lo marcan (taquilla incluida).
create policy rol_unidad_estado_select on public.rol_unidad_estado for select to authenticated
  using (public.rol_mi_rol() is not null);
create policy rol_unidad_estado_insert on public.rol_unidad_estado for insert to authenticated
  with check (public.rol_mi_rol() is not null and usuario_id = auth.uid()
              and usuario_nombre = public.rol_mi_nombre() and public.rol_es_unidad(bus_id));

-- Corridas: despacho todo; el boletero solo las de hoy/ayer con seguimiento.
create policy rol_corridas_select on public.rol_corridas for select to authenticated
  using (public.rol_mi_rol() in ('admin','despachador')
         or (public.rol_mi_rol() = 'boletero' and sentido is not null and estado <> 'cancelada'
             and fecha between public.rol_hoy() - 1 and public.rol_hoy()));
create policy rol_corridas_insert on public.rol_corridas for insert to authenticated
  with check (public.rol_mi_rol() in ('admin','despachador'));
create policy rol_corridas_update on public.rol_corridas for update to authenticated
  using (public.rol_mi_rol() in ('admin','despachador'))
  with check (public.rol_mi_rol() in ('admin','despachador'));
-- Borrar (se lleva sus reportes) solo el admin; el despachador cancela.
create policy rol_corridas_delete on public.rol_corridas for delete to authenticated
  using (public.rol_mi_rol() = 'admin');

-- Reportes: se ven si se ve la corrida (RLS de rol_corridas aplica en el exists).
create policy rol_reportes_select on public.rol_reportes for select to authenticated
  using (public.rol_mi_rol() is not null
         and exists (select 1 from public.rol_corridas c where c.id = corrida_id));

-- Incidencias: despacho.
create policy rol_incidencias_select on public.rol_incidencias for select to authenticated
  using (public.rol_mi_rol() in ('admin','despachador'));
create policy rol_incidencias_insert on public.rol_incidencias for insert to authenticated
  with check (public.rol_mi_rol() in ('admin','despachador') and usuario_id = auth.uid()
              and usuario_nombre = public.rol_mi_nombre());
create policy rol_incidencias_update on public.rol_incidencias for update to authenticated
  using (public.rol_mi_rol() in ('admin','despachador'))
  with check (public.rol_mi_rol() in ('admin','despachador'));

-- Funciones: nadie sin sesión; las de PIN solo el servidor (más abajo).
revoke execute on function public.rol_mi_rol(), public.rol_mi_parada(), public.rol_mi_nombre(),
  public.rol_es_unidad(text), public.rol_estado_actual(text), public.rol_unidades(),
  public.rol_reportar(uuid, uuid, timestamptz, int, text), public.rol_deshacer(uuid),
  public.rol_boletos(uuid, int), public.rol_hoy(), public.rol_corridas_validar()
  from public, anon;
grant execute on function public.rol_mi_rol(), public.rol_mi_parada(), public.rol_mi_nombre(),
  public.rol_es_unidad(text), public.rol_estado_actual(text), public.rol_unidades(),
  public.rol_reportar(uuid, uuid, timestamptz, int, text), public.rol_deshacer(uuid),
  public.rol_boletos(uuid, int), public.rol_hoy()
  to authenticated;

-- ─── PIN: solo lo usan las Edge Functions con la llave de servicio ───────────

create or replace function public.rol_set_pin(p_user uuid, p_pin text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_pin !~ '^[0-9]{6}$' then raise exception 'El PIN debe ser de 6 dígitos.' using errcode = 'check_violation'; end if;
  if p_pin ~ '^(.)\1{5}$' or p_pin in ('123456','654321','012345','543210','123123','121212') then
    raise exception 'Ese PIN es muy fácil de adivinar.' using errcode = 'check_violation';
  end if;
  insert into public.rol_credenciales (user_id, pin_hash)
  values (p_user, extensions.crypt(p_pin, extensions.gen_salt('bf', 8)))
  on conflict (user_id) do update
    set pin_hash = excluded.pin_hash, intentos = 0, bloqueado_hasta = null, pin_cambiado_at = now();
end $$;

-- Verifica usuario + PIN con límite de intentos por cuenta. Respuesta:
--   {ok:true, user_id}  |  {ok:false, motivo:'datos'|'bloqueado', minutos?, restantes?}
create or replace function public.rol_verificar_pin(p_usuario text, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  u   public.rol_usuarios;
  cr  public.rol_credenciales;
  max_int int := coalesce((select (valor)::int from public.rol_config where clave = 'pin_intentos'), 5);
  blq_min int := coalesce((select (valor)::int from public.rol_config where clave = 'pin_bloqueo_min'), 15);
begin
  select * into u from public.rol_usuarios where usuario = lower(trim(p_usuario)) and activo;
  if found then select * into cr from public.rol_credenciales where user_id = u.user_id for update; end if;
  if u.user_id is null or cr.user_id is null then
    perform extensions.crypt(coalesce(p_pin, ''), extensions.gen_salt('bf', 8));  -- mismo tiempo de respuesta
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  if cr.bloqueado_hasta > now() then
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado',
      'minutos', ceil(extract(epoch from cr.bloqueado_hasta - now()) / 60));
  end if;
  if extensions.crypt(coalesce(p_pin, ''), cr.pin_hash) = cr.pin_hash then
    update public.rol_credenciales set intentos = 0, bloqueado_hasta = null where user_id = u.user_id;
    return jsonb_build_object('ok', true, 'user_id', u.user_id);
  end if;
  if cr.intentos + 1 >= max_int then
    update public.rol_credenciales set intentos = 0, bloqueado_hasta = now() + make_interval(mins => blq_min)
     where user_id = u.user_id;
    return jsonb_build_object('ok', false, 'motivo', 'bloqueado', 'minutos', blq_min);
  end if;
  update public.rol_credenciales set intentos = intentos + 1 where user_id = u.user_id;
  return jsonb_build_object('ok', false, 'motivo', 'datos', 'restantes', max_int - cr.intentos - 1);
end $$;

-- Contraseña REAL de la cuenta en Supabase Auth: HMAC del user_id con un secreto
-- que vive en Vault (se genera aquí, nadie lo ve). No es el PIN: así nadie puede
-- probar PINs llamando directo a Supabase Auth; el único camino es rol-login.
select vault.create_secret(encode(extensions.gen_random_bytes(32), 'base64'), 'rol_password_secret',
  'Secreto del módulo Rol Etzatlán. NO cambiar: las cuentas de pasaje dejarían de entrar.')
 where not exists (select 1 from vault.secrets where name = 'rol_password_secret');

create or replace function public.rol_password(p_user uuid) returns text
language sql stable security definer set search_path = '' as $$
  select translate(rtrim(encode(extensions.hmac('rol:' || p_user::text,
           (select decrypted_secret from vault.decrypted_secrets where name = 'rol_password_secret'),
           'sha256'), 'base64'), '='), '+/', '-_')
$$;

revoke execute on function public.rol_set_pin(uuid, text), public.rol_verificar_pin(text, text),
  public.rol_password(uuid)
  from public, anon, authenticated;
grant execute on function public.rol_set_pin(uuid, text), public.rol_verificar_pin(text, text),
  public.rol_password(uuid)
  to service_role;

-- ─── Operadores: columnas para el catálogo de pasaje (compatibles con chequeo.html) ─
alter table public.operadores add column if not exists activo boolean not null default true;
alter table public.operadores add column if not exists creado_por text;

-- ─── Tiempo real ─────────────────────────────────────────────────────────────
alter publication supabase_realtime add table
  public.rol_corridas, public.rol_reportes, public.rol_incidencias, public.rol_unidad_estado;
