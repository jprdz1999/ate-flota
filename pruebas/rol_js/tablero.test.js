// Prueba del tablero: pendientes, huecos y sugerencias. Uso: node pruebas/rol_js/tablero.test.js rol.html
const fs = require('fs');
const h = fs.readFileSync(process.argv[2], 'utf8');
const js = h.split('<script>')[1].split('</script>')[0];
const take = (a, b) => js.slice(js.indexOf(a), js.indexOf(b));
var TZ = 'America/Mexico_City';
var BASES = [['etzatlan', 'Etzatlán'], ['central_vieja_gdl', 'Guadalajara']], BASE_NOMBRE = Object.fromEntries(BASES);
var ESTADO_NOMBRE = { disponible: 'Disponible', local: 'Local', taller: 'Taller', descanso: 'Descanso' };
eval((take('// ─── Utilidades', '// ─── Sesión') + take('// ─── Cálculos del rol', '// ─── Render')
  + take('// ─── Taquilla: cálculo', 'function vistaTaquilla') + take('// ─── Tablero en vivo', 'function vistaTablero'))
  .replace(/^const /gm, 'var '));

var ST = { config: { descanso_min: 20 }, incidencias: {}, paradas: {}, tiempos: [], reportes: {}, corridas: {}, operadores: [], destinos: {
  etzatlan: { id: 'etzatlan', nombre: 'Etzatlán', sentido: 'gdl_etz', duracion_min: 135 },
  central_vieja: { id: 'central_vieja', nombre: 'Central Vieja', sentido: 'etz_gdl', duracion_min: 135 } } };
const orden = ['central_vieja', 'colon', 'base_aerea', 'la_venta', 'ruisenores', 'ingenio_tala', 'refugio', 'la_estancita', 'teuchitlan', 'ahualulco', 'etzatlan'];
orden.forEach((id, i) => ST.paradas[id] = { id, nombre: id, orden: i + 1, base_id: id === 'central_vieja' ? 'central_vieja_gdl' : id === 'etzatlan' ? 'etzatlan' : null });
const minG = [25, 15, 10, 10, 8, 22, 8, 7, 15, 15];
orden.slice(0, -1).forEach((id, i) => ST.tiempos.push({ sentido: 'gdl_etz', desde: id, minutos: minG[i] }));
const inv = [...orden].reverse(), minE = [...minG].reverse();
inv.slice(0, -1).forEach((id, i) => ST.tiempos.push({ sentido: 'etz_gdl', desde: id, minutos: minE[i] }));
ST.unidades = ['60', '76', '96', '324', '342', '345', '602', '603'].map(n => ({ bus_id: n, nombre: n, estado: n === '324' ? 'taller' : 'disponible' }));

const F = new Intl.DateTimeFormat('en-CA', { timeZone: TZ, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date());
const T = hh => Date.parse(`${F}T${hh}:00-06:00`), iso = hh => new Date(T(hh)).toISOString();
let n = 0;
const cor = (hora, base, bus, extra = {}) => ({ id: 'c' + (++n), fecha: F, hora: hora + ':00', base_id: base, bus_id: bus,
  destino_id: base === 'etzatlan' ? 'central_vieja' : 'etzatlan', sentido: base === 'etzatlan' ? 'etz_gdl' : 'gdl_etz', estado: 'programada', ...extra });
const A = cor('08:50', 'central_vieja_gdl', '60');      // llega a Etzatlán 11:05 → lista 11:25
const C = cor('09:20', 'central_vieja_gdl', '342');     // va 22 min tarde
const D = cor('07:00', 'central_vieja_gdl', '602');     // ya en Etzatlán, pero tiene la de 12:00
const N = cor('10:45', 'central_vieja_gdl', '603');     // no reportó salida
const E1 = cor('11:20', 'etzatlan', '345'), S = cor('11:40', 'etzatlan', null), E3 = cor('12:00', 'etzatlan', '602');
ST.corridas[F] = [A, C, D, N, E1, S, E3];
const rep = (id, c, par, hh) => ST.reportes[id] = { id, corrida_id: c.id, parada_id: par, hora_evento: iso(hh), anulado: false };
rep('a1', A, 'teuchitlan', '10:35');
rep('c1', C, 'ingenio_tala', '10:50');

let ok = 0, bad = 0;
const chk = (nom, c, d) => { c ? ok++ : bad++; console.log((c ? '  ok  ' : '  MAL ') + nom + (c ? '' : ' ' + JSON.stringify(d))); };
const t = calcTablero(T('11:00'));
const tipos = t.alertas.map(a => a.tipo + ':' + (a.p ? hm(a.p.c.hora) : a.min));
chk('sin unidad: la 11:40 de Etzatlán', tipos.includes('sinunidad:11:40'), tipos);
chk('sin reporte de salida: la 10:45 de Guadalajara', tipos.includes('nosalio:10:45'), tipos);
chk('retraso: la 342 va 22 min tarde', t.alertas.some(a => a.tipo === 'retraso' && a.p.c.bus_id === '342' && a.p.retraso === 22), tipos);
chk('hueco de 40 min en Etzatlán (11:20 a 12:00)', t.alertas.some(a => a.tipo === 'hueco' && a.base === 'etzatlan' && a.min === 40 && hm(a.a.c.hora) === '11:20'), tipos);
chk('en ruta: la 60 llega 11:05 por su reporte en Teuchitlán', t.enRuta.some(p => p.c.bus_id === '60' && horaMX(new Date(p.llegada)) === '11:05'), t.enRuta.map(p => p.c.bus_id));
chk('la 603 aparece por salir (sin reporte)', t.porSalir.some(p => p.c.bus_id === '603'));

const fake = Date.now; Date.now = () => T('11:00');
const cand = candidatos(S); Date.now = fake;
const lista = cand.map(x => `${x.u.nombre}:${x.rank}`);
chk('primera sugerencia: la 60, llega a Etzatlán con su descanso y libre', cand[0]?.u.bus_id === '60' && cand[0].rank === 0 && horaMX(new Date(cand[0].lista)) === '11:25', lista);
chk('la 602 se sugiere después, avisando que tiene la de 12:00', cand[1]?.u.bus_id === '602' && cand[1].choca && hm(cand[1].next.c.hora) === '12:00', lista);
chk('no sugiere la de taller (324)', !cand.some(x => x.u.bus_id === '324'), lista);
chk('no sugiere la 342: llega tarde (lista 12:17)', !cand.some(x => x.u.bus_id === '342'), lista);
chk('no sugiere la 345: va hacia Guadalajara', !cand.some(x => x.u.bus_id === '345'), lista);
chk('las que no tienen salidas hoy van al final, para confirmar dónde están', cand.filter(x => x.rank === 3).map(x => x.u.bus_id).join() === '76,96', lista);
console.log(`${ok} bien, ${bad} mal`); process.exit(bad ? 1 : 0);
