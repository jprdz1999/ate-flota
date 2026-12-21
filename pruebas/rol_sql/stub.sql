-- Simula lo mínimo de Supabase + el esquema actual de ate-flota que toca el módulo
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth; create schema extensions; create schema storage;
create extension pgcrypto schema extensions;
create table auth.users (id uuid primary key, email text);
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true),''),'{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select nullif(auth.jwt()->>'sub','')::uuid $$;
grant usage on schema auth, extensions, storage, public to anon, authenticated, service_role;
grant execute on all functions in schema auth to anon, authenticated, service_role;
grant execute on all functions in schema extensions to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
create publication supabase_realtime;
create schema vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), name text unique, secret text, description text);
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(s text, n text, d text) returns uuid language sql as $$ insert into vault.secrets(name,secret,description) values (n,s,d) returning id $$;

create function public.jwt_cities() returns text language sql stable set search_path='' as $$ select nullif(auth.jwt() -> 'app_metadata' ->> 'cities', '') $$;
create function public.jwt_role() returns text language sql stable set search_path='' as $$ select nullif(auth.jwt() -> 'app_metadata' ->> 'role', '') $$;
create function public.city_allowed(target_city text) returns boolean language sql stable set search_path='' as $$
  select public.jwt_cities() = 'all' or target_city = any(string_to_array(public.jwt_cities(), ',')) $$;

create table public.bases (id text primary key, nombre text not null);
create table public.buses (id text primary key, name text, type text, client text, city text, km int default 0);
create table public.operadores (id text primary key, nombre_canonico text not null, created_at timestamptz not null default now());
create table public.operador_alias (id text primary key, operador_id text references public.operadores, alias text not null, created_at timestamptz default now());
alter table public.bases enable row level security; alter table public.buses enable row level security;
alter table public.operadores enable row level security; alter table public.operador_alias enable row level security;
create policy bases_select on public.bases for select to authenticated using (true);
create policy buses_select on public.buses for select to authenticated using (city_allowed(city));
create policy operadores_all on public.operadores for all to authenticated using (true) with check (true);
create policy operador_alias_all on public.operador_alias for all to authenticated using (true) with check (true);

create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant all on storage.objects to authenticated, anon;
create policy "chq authenticated read" on storage.objects for select to authenticated using (bucket_id='chequeos');
create policy "chq authenticated update" on storage.objects for update to authenticated using (bucket_id='chequeos');
create policy "chq authenticated write" on storage.objects for insert to authenticated with check (bucket_id='chequeos');

insert into public.bases values ('central_vieja_gdl','Central Vieja GDL'),('etzatlan','Etzatlán');
insert into public.buses values ('765','765','bus','Pasaje','gdl',0),('607','607','bus','Pasaje','gdl',0),('754','754','bus','Pasaje','gdl',0),
  ('27','27','bus','Bimbo Occidente','gdl',0),('VW 79','VW 79','bus','Sensata','tj',0);
insert into public.operadores values ('op1','Salvador Pérez');
insert into storage.objects (bucket_id,name) values ('chequeos','foto1.jpg');
