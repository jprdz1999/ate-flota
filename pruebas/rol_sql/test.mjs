// Pruebas del módulo Rol Etzatlán contra Postgres local en memoria (PGlite).
// Uso: node test.mjs <carpeta del repo>
import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const repo = process.argv[2];
const db = new PGlite({ extensions: { pgcrypto } });
const file = f => readFileSync(f, 'utf8');

await db.exec(file(new URL('./stub.sql', import.meta.url)));
for (const f of ['supabase_rol_etzatlan.sql', 'supabase_rol_datos.sql', 'supabase_rol_seguridad.sql', 'supabase_rol_fase3.sql', 'supabase_rol_fase4.sql', 'supabase_rol_fase5.sql']) {
  try { await db.exec(file(join(repo, f))); console.log('aplicado', f); }
  catch (e) { console.error('FALLÓ', f, e.message); process.exit(1); }
}

const U = {
  adminFlota: '00000000-0000-0000-0000-000000000001',
  gdlUser:    '00000000-0000-0000-0000-000000000002',
  tjAdmin:    '00000000-0000-0000-0000-000000000003',
  random:     '00000000-0000-0000-0000-000000000004',
  bolTala:    '00000000-0000-0000-0000-000000000005',
  bolEst:     '00000000-0000-0000-0000-000000000006',
  desp:       '00000000-0000-0000-0000-000000000007',
  inactivo:   '00000000-0000-0000-0000-000000000008',
};
const META = {
  adminFlota: { role: 'admin', cities: 'all' }, gdlUser: { role: 'user', cities: 'gdl' },
  tjAdmin: { role: 'admin', cities: 'tj,mex' }, random: {}, bolTala: { rama: 'pasaje' },
  bolEst: { rama: 'pasaje' }, desp: { rama: 'pasaje' }, inactivo: { rama: 'pasaje' },
};
for (const [k, id] of Object.entries(U)) await db.query('insert into auth.users values ($1,$2)', [id, k + '@x']);
await db.exec(`insert into rol_usuarios (user_id, usuario, nombre, rol, parada_id, activo) values
  ('${U.bolTala}','tala','Boletero Tala','boletero','ingenio_tala',true),
  ('${U.bolEst}','estancita','Boletera Estancita','boletero','la_estancita',true),
  ('${U.desp}','despacho1','Despacho Uno','despachador',null,true),
  ('${U.inactivo}','baja','Dado de baja','despachador',null,false);`);

// Corre SQL como un usuario (rol authenticated + claims). Devuelve filas o {error}.
async function as(who, sql, params = []) {
  const claims = who === 'anon' ? {} : { sub: U[who], email: who + '@x', role: 'authenticated', app_metadata: META[who] };
  const role = who === 'anon' ? 'anon' : who === 'service' ? 'service_role' : 'authenticated';
  try {
    return await db.transaction(async tx => {
      await tx.exec(`set local role ${role}`);
      await tx.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify(claims)]);
      return (await tx.query(sql, params)).rows;
    });
  } catch (e) { return { error: e.message }; }
}

let ok = 0, fail = 0;
function check(name, cond, detail) {
  if (cond) { ok++; console.log('  ok  ', name); }
  else { fail++; console.log('  FALLA', name, detail !== undefined ? JSON.stringify(detail) : ''); }
}
const isErr = r => r && r.error;
const n = r => (Array.isArray(r) ? r.length : -1);

console.log('\n— Quién es quién');
for (const [who, esperado] of [['adminFlota', 'admin'], ['gdlUser', 'despachador'], ['tjAdmin', null], ['random', null],
  ['bolTala', 'boletero'], ['desp', 'despachador'], ['inactivo', null]]) {
  const r = await as(who, 'select public.rol_mi_rol() r');
  check(`${who} → ${esperado}`, r[0]?.r === esperado, r);
}

console.log('\n— Rol del día');
const c1 = await as('gdlUser', `insert into rol_corridas (fecha, base_id, hora, destino_id, bus_id, operador_id)
  values (rol_hoy(), 'central_vieja_gdl', '05:20', 'etzatlan', '765', 'op1') returning id, sentido`);
check('despachador crea corrida GDL→Etzatlán con seguimiento', !isErr(c1) && c1[0].sentido === 'gdl_etz', c1);
const C = c1[0]?.id;
const c2 = await as('desp', `insert into rol_corridas (fecha, base_id, hora, destino_id, bus_id)
  values (rol_hoy(), 'central_vieja_gdl', '05:40', 'san_marcos', '754') returning sentido`);
check('corrida a San Marcos queda sin seguimiento', !isErr(c2) && c2[0].sentido === null, c2);
check('no se puede rolar unidad empresarial', isErr(await as('desp', `insert into rol_corridas (fecha, base_id, hora, destino_id, bus_id) values (rol_hoy(),'etzatlan','06:00','central_vieja','27')`)));
await as('bolTala', `insert into rol_unidad_estado (bus_id, estado) values ('607','taller')`);
const ct = await as('desp', `insert into rol_corridas (fecha, base_id, hora, destino_id, bus_id) values (rol_hoy(),'etzatlan','06:00','central_vieja','607')`);
check('taquilla marca 607 en taller y ya no se puede rolar', isErr(ct) && /taller/.test(ct.error), ct);
check('boletero no puede crear corridas', isErr(await as('bolTala', `insert into rol_corridas (fecha, base_id, hora, destino_id) values (rol_hoy(),'etzatlan','06:00','central_vieja')`)));
check('estado no se puede firmar con otro nombre', isErr(await as('bolTala', `insert into rol_unidad_estado (bus_id, estado, usuario_nombre) values ('754','local','Otro')`)));
check('despachador no borra corridas', n(await as('desp', `delete from rol_corridas where id='${C}' returning id`)) === 0);

console.log('\n— Taquilla: se salta Ingenio de Tala');
const pos = async () => (await as('desp', `select parada_id, reportes from rol_posicion where corrida_id='${C}'`))[0] || null;
check('sin reportes: no hay posición', (await pos()) === null);
const R = i => `10000000-0000-0000-0000-00000000000${i}`;
let r = await as('desp', `select * from rol_reportar('${R(1)}','${C}', now() - interval '60 min', null, 'central_vieja')`);
check('despachador marca la salida en Central Vieja', !isErr(r) && r[0].origen === 'despacho', r);
r = await as('bolEst', `select * from rol_reportar('${R(2)}','${C}', now() - interval '20 min', 12, 'central_vieja')`);
check('boletero reporta: la parada la pone el servidor (ignora la que mande)', !isErr(r) && r[0].parada_id === 'la_estancita', r);
check('posición = La Estancita aunque Tala no avisó', (await pos())?.parada_id === 'la_estancita', await pos());
const huecos = await as('desp', `select count(*)::int c from rol_reportes where corrida_id='${C}' and parada_id='ingenio_tala'`);
check('a Ingenio de Tala no se le inventa reporte', huecos[0].c === 0);

console.log('\n— Reporte atrasado, duplicado y reenvío');
r = await as('bolTala', `select * from rol_reportar('${R(3)}','${C}', now() - interval '30 min')`);
check('Tala reporta tarde (llega después)', !isErr(r) && r[0].parada_id === 'ingenio_tala', r);
check('el reporte atrasado no regresa la unidad', (await pos())?.parada_id === 'la_estancita');
r = await as('bolEst', `select * from rol_reportar('${R(2)}','${C}', now())`);
const cuenta = await as('desp', `select count(*)::int c from rol_reportes where id='${R(2)}'`);
check('reenvío del mismo reporte (cola sin señal) no duplica', !isErr(r) && cuenta[0].c === 1, r);
await as('bolEst', `select * from rol_reportar('${R(4)}','${C}', now() - interval '18 min')`);
check('dos reportes en la misma parada cuentan como uno', (await pos())?.reportes === 2 && (await pos())?.parada_id === 'la_estancita', await pos());
const fut = await as('bolEst', `select hora_evento <= now() ok from rol_reportar('${R(5)}','${C}', now() + interval '3 hours')`);
check('hora del futuro se recorta a ahora', fut[0]?.ok === true, fut);
const hora = await as('desp', `select to_char(hora_evento at time zone 'America/Mexico_City','HH24:MI') h, to_char((now() - interval '20 min') at time zone 'America/Mexico_City','HH24:MI') e from rol_reportes where id='${R(2)}'`);
check('se guarda la hora original del teléfono, no la de llegada', hora[0].h === hora[0].e, hora);

console.log('\n— Deshacer');
check('Tala no puede deshacer el de Estancita', isErr(await as('bolTala', `select * from rol_deshacer('${R(2)}')`)));
for (const id of [R(2), R(4), R(5)]) await as('bolEst', `select * from rol_deshacer('${id}')`);
check('deshacer regresa la posición al reporte anterior (Ingenio de Tala)', (await pos())?.parada_id === 'ingenio_tala', await pos());
const anul = await as('desp', `select anulado, anulado_por from rol_reportes where id='${R(2)}'`);
check('deshacer anula, no borra, y deja quién', anul[0]?.anulado === true && anul[0]?.anulado_por === 'Boletera Estancita', anul);
check('boletos opcionales después', !isErr(await as('bolTala', `select * from rol_boletos('${R(3)}', 7)`)));

console.log('\n— El boletero no ve nada fuera de lo suyo');
check('no lee buses', n(await as('bolTala', 'select * from buses')) === 0);
check('no lee operadores', n(await as('bolTala', 'select * from operadores')) === 0);
check('no crea operadores', isErr(await as('bolTala', `insert into operadores values ('x','Nuevo')`)));
check('no lee operador_alias', n(await as('bolTala', 'select * from operador_alias')) === 0);
check('no lee fotos de chequeos', n(await as('bolTala', 'select * from storage.objects')) === 0);
check('no lee horario maestro', n(await as('bolTala', 'select * from rol_horario')) === 0);
check('no lee incidencias', n(await as('bolTala', 'select * from rol_incidencias')) === 0);
check('solo ve su propio usuario', n(await as('bolTala', 'select * from rol_usuarios')) === 1);
check('no lee credenciales', isErr(await as('bolTala', 'select * from rol_credenciales')));
check('no se cambia el rol a sí mismo', n(await as('bolTala', `update rol_usuarios set rol='admin' returning 1`)) === 0);
check('no se cambia la parada a sí mismo', n(await as('bolTala', `update rol_usuarios set parada_id='etzatlan' returning 1`)) === 0);
check('no inserta reportes directo', isErr(await as('bolTala', `insert into rol_reportes (id,corrida_id,parada_id,hora_evento,usuario_id,usuario_nombre,origen) values (gen_random_uuid(),'${C}','etzatlan',now(),'${U.bolTala}','x','taquilla')`)));
check('no edita reportes directo', isErr(await as('bolTala', `update rol_reportes set parada_id='etzatlan'`)));
check('no puede usar funciones de PIN', isErr(await as('bolTala', `select rol_verificar_pin('tala','111111')`)));
check('no edita tiempos', n(await as('bolTala', `update rol_tiempos set minutos=1 returning 1`)) === 0);
const vis = await as('bolTala', 'select sentido from rol_corridas');
check('ve solo corridas de hoy con seguimiento (no la de San Marcos)', n(vis) === 1 && vis[0].sentido === 'gdl_etz', vis);
const un = await as('bolTala', 'select * from rol_unidades()');
check('lista de unidades: solo las de pasaje GDL', n(un) === 3 && !un.some(u => u.bus_id === '27'), un);

console.log('\n— Cuentas sin rol, otra ciudad y sin sesión');
for (const who of ['random', 'tjAdmin', 'inactivo', 'anon']) {
  const t = await as(who, 'select (select count(*) from rol_corridas)::int c, (select count(*) from rol_reportes)::int r, (select count(*) from rol_paradas)::int p');
  check(`${who}: no ve nada del rol`, isErr(t) || (t[0].c === 0 && t[0].r === 0 && t[0].p === 0), t);
}
check('cuenta registrada sola no lee fotos', n(await as('random', 'select * from storage.objects')) === 0);
check('cuenta registrada sola no toca operadores', isErr(await as('random', `insert into operadores values ('y','Z')`)));
check('anon no reporta', isErr(await as('anon', `select * from rol_reportar(gen_random_uuid(),'${C}')`)));

console.log('\n— La app actual sigue igual');
check('flota lee operadores', n(await as('gdlUser', 'select * from operadores')) === 1);
check('flota crea operador (chequeo.html)', !isErr(await as('gdlUser', `insert into operadores values ('op2','Mario López')`)));
check('flota lee fotos de chequeos', n(await as('gdlUser', 'select * from storage.objects')) === 1);
check('flota lee alias', !isErr(await as('gdlUser', 'select * from operador_alias')));
check('admin de Tijuana sigue leyendo fotos', n(await as('tjAdmin', 'select * from storage.objects')) === 1);

console.log('\n— PIN');
check('PIN fácil se rechaza', isErr(await as('service', `select rol_set_pin('${U.bolTala}','123456')`)));
check('PIN de 5 dígitos se rechaza', isErr(await as('service', `select rol_set_pin('${U.bolTala}','48213')`)));
check('servidor pone PIN', !isErr(await as('service', `select rol_set_pin('${U.bolTala}','480213')`)));
const v = async pin => (await as('service', `select rol_verificar_pin('Tala ', $1) v`, [pin]))[0].v;
check('PIN correcto entra (usuario sin importar mayúsculas)', (await v('480213')).ok === true);
check('usuario inexistente: mismo mensaje', (await as('service', `select rol_verificar_pin('nadie','480213') v`))[0].v.motivo === 'datos');
let last;
for (let i = 0; i < 5; i++) last = await v('000001');
check('5 PIN malos bloquean', last.motivo === 'bloqueado', last);
check('bloqueada, ni el PIN correcto entra', (await v('480213')).motivo === 'bloqueado');
const hash = await as('service', `select pin_hash from rol_credenciales where user_id='${U.bolTala}'`);
check('el PIN no se guarda en claro', hash[0].pin_hash.startsWith('$2') && !hash[0].pin_hash.includes('480213'));

const pw = await as('service', `select rol_password('${U.bolTala}') a, rol_password('${U.bolTala}') b, rol_password('${U.bolEst}') c`);
check('contraseña interna: estable, distinta por cuenta, sin + / =', pw[0].a === pw[0].b && pw[0].a !== pw[0].c && /^[A-Za-z0-9_-]{43}$/.test(pw[0].a), pw);
check('boletero no puede pedir contraseñas internas', isErr(await as('bolTala', `select rol_password('${U.bolTala}')`)));

console.log('\n— Fase 3: preparar y copiar el rol');
const tipoHoy = (await as('desp', `select rol_tipo_dia(rol_hoy()) t, (select count(*)::int from rol_horario where activo and tipo_dia = rol_tipo_dia(rol_hoy())) n`))[0];
let p1 = await as('desp', `select rol_preparar_dia(rol_hoy()) n`);
check(`preparar hoy crea las ${tipoHoy.n} salidas del horario ${tipoHoy.t}`, p1[0]?.n === tipoHoy.n, p1);
check('preparar otra vez no duplica', (await as('gdlUser', `select rol_preparar_dia(rol_hoy()) n`))[0]?.n === 0);
check('boletero puede preparar hoy (sin duplicar)', (await as('bolTala', `select rol_preparar_dia(rol_hoy()) n`))[0]?.n === 0);
check('boletero no prepara mañana', isErr(await as('bolTala', `select rol_preparar_dia(rol_hoy() + 1)`)));
check('cuenta sin rol no prepara', isErr(await as('random', `select rol_preparar_dia(rol_hoy())`)));
check('no se prepara un mes adelante', isErr(await as('desp', `select rol_preparar_dia(rol_hoy() + 30)`)));
const B = (await as('desp', `select min(d)::int k from generate_series(0,5) d where rol_tipo_dia(rol_hoy()+d) = rol_tipo_dia(rol_hoy()+d+1)`))[0].k;
const DB = `rol_hoy() + ${B}`, DC = `rol_hoy() + ${B + 1}`;
await as('desp', `select rol_preparar_dia(${DB})`); await as('desp', `select rol_preparar_dia(${DC})`);
const ay = await as('desp', `select id, base_id, hora, destino_id from rol_corridas where fecha = ${DB} and horario_id is not null order by base_id, hora limit 2`);
await as('desp', `update rol_corridas set bus_id='765', operador_id='op1' where id='${ay[0].id}'`);
await as('desp', `update rol_corridas set bus_id='754', operador_id='op2' where id='${ay[1].id}'`);
await as('desp', `insert into rol_unidad_estado (bus_id, estado) values ('754','taller')`);
const r0 = (await as('desp', `select rol_copiar_rol(${DC}) r`))[0]?.r;
const fila = async k => (await as('desp', `select bus_id, operador_id from rol_corridas where fecha = ${DC} and (base_id, hora, destino_id) = ('${ay[k].base_id}','${ay[k].hora}','${ay[k].destino_id}') and horario_id is not null`))[0];
check('copiar trae unidad y operador del último día con rol', r0?.copiadas === 2 && (await fila(0))?.bus_id === '765', r0);
const f1 = await fila(1);
check('la unidad en taller no se copia (sí su operador)', r0?.taller === 1 && f1?.bus_id === null && f1?.operador_id === 'op2', { r0, f1 });
check('copiar otra vez no pisa lo ya llenado', (await as('desp', `select rol_copiar_rol(${DC}) r`))[0].r.copiadas === 0);
check('boletero no copia', isErr(await as('bolTala', `select rol_copiar_rol(rol_hoy())`)));

console.log('\n— Fase 5: incidencias');
const inc = await as('desp', `insert into rol_incidencias (corrida_id, tipo, minutos) values ('${ay[0].id}', 'retraso', 15) returning *`);
check('despacho registra incidencia con su nombre', inc[0]?.usuario_nombre === 'Despacho Uno', inc);
check('no puede registrar a nombre de otro', isErr(await as('desp', `insert into rol_incidencias (corrida_id, tipo, usuario_nombre) values ('${ay[0].id}', 'falla', 'Otro')`)));
const res = await as('gdlUser', `update rol_incidencias set resuelta = true, resuelta_por = 'Inventado', usuario_nombre = 'Cambiado' where id = '${inc[0].id}' returning *`);
check('quién resolvió lo pone el servidor; el autor no cambia', res[0]?.resuelta_por !== 'Inventado' && res[0]?.resuelta_at && res[0]?.usuario_nombre === 'Despacho Uno', res);
const reab = await as('desp', `update rol_incidencias set resuelta = false where id = '${inc[0].id}' returning *`);
check('reabrir borra quién la resolvió', reab[0]?.resuelta_por === null && reab[0]?.resuelta_at === null, reab);
check('boletero no ve incidencias', n(await as('bolTala', 'select * from rol_incidencias')) === 0);
check('boletero no registra incidencias', isErr(await as('bolTala', `insert into rol_incidencias (corrida_id, tipo) values ('${ay[0].id}', 'falla')`)));

console.log(`\n${ok} bien, ${fail} mal`);
process.exit(fail ? 1 : 0);
