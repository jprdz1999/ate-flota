// Prueba de la taquilla: posición y hora estimada. Uso: node pruebas/rol_js/taquilla.test.js rol.html
const fs=require('fs');const h=fs.readFileSync(process.argv[2],'utf8');
const js=h.split('<script>')[1].split('</script>')[0];
const take=(a,b)=>js.slice(js.indexOf(a),js.indexOf(b));
var TZ='America/Mexico_City';
eval((take('// ─── Utilidades','// ─── Sesión')+take('// ─── Taquilla: cálculo','function vistaTaquilla')).replace(/^const /gm,'var '));
var ST={parada:'ingenio_tala',uid:'yo',paradas:{},tiempos:[],reportes:{},corridas:{}};
const orden=['central_vieja','colon','base_aerea','la_venta','ruisenores','ingenio_tala','refugio','la_estancita','teuchitlan','ahualulco','etzatlan'];
orden.forEach((id,i)=>ST.paradas[id]={id,nombre:id,orden:i+1});
const minG=[25,15,10,10,8,22,8,7,15,15]; // gdl_etz
orden.slice(0,-1).forEach((id,i)=>ST.tiempos.push({sentido:'gdl_etz',desde:id,hasta:orden[i+1],minutos:minG[i]}));
const inv=[...orden].reverse(), minE=[...minG].reverse();
inv.slice(0,-1).forEach((id,i)=>ST.tiempos.push({sentido:'etz_gdl',desde:id,hasta:inv[i+1],minutos:minE[i]}));
const F='2026-12-23', T=hh=>Date.parse(`${F}T${hh}:00-06:00`), iso=hh=>new Date(T(hh)).toISOString();
const cG={id:'g',fecha:F,hora:'09:00:00',sentido:'gdl_etz',estado:'programada',bus_id:'60',destino_id:'etzatlan',base_id:'central_vieja_gdl'};
const cE={id:'e',fecha:F,hora:'09:00:00',sentido:'etz_gdl',estado:'programada',bus_id:'76',destino_id:'central_vieja',base_id:'etzatlan'};
ST.corridas[F]=[cG,cE];
let ok=0,bad=0;const chk=(n,c,d)=>{c?ok++:bad++;console.log((c?'  ok  ':'  MAL ')+n+(c?'':' '+JSON.stringify(d)))};
const rep=(id,c,par,hh,extra={})=>ST.reportes[id]={id,corrida_id:c,parada_id:par,hora_evento:iso(hh),usuario_id:'otro',anulado:false,...extra};
const get=(id,now)=>{const t=calcTaquilla(T(now));for(const k in t){const e=t[k].find(x=>x.c.id===id);if(e)return{grupo:k,e};}return null};
// GDL→Etz: a Tala son 25+15+10+10+8 = 68 min → 10:08
let g=get('g','09:50'); chk('sin reportes: hora estimada por la salida (10:08)', g.grupo==='proximas'&&horaMX(new Date(g.e.eta))==='10:08'&&!g.e.ult, horaMX(new Date(g.e.eta)));
rep('r1','g','central_vieja','09:10'); g=get('g','09:50');
chk('salida reportada 10 min tarde: recalcula a 10:18 y marca retraso', horaMX(new Date(g.e.eta))==='10:18'&&g.e.retraso===10, [horaMX(new Date(g.e.eta)),g.e.retraso]);
rep('r2','g','base_aerea','09:40'); g=get('g','09:50');
chk('reporte en Base Aérea recalcula desde ahí (10:08)', horaMX(new Date(g.e.eta))==='10:08', horaMX(new Date(g.e.eta)));
rep('r3','g','colon','09:55'); g=get('g','09:56');
chk('reporte atrasado en Colón no regresa la unidad', g.e.ult.r.parada_id==='base_aerea', g.e.ult.r.parada_id);
// Etz→GDL: Tala viene después de La Estancita? orden etz_gdl: etzatlan, ahualulco, teuchitlan, la_estancita, refugio, ingenio_tala
// Caso de la especificación con GDL→Etz: saltan Ingenio de Tala y reportan La Estancita
rep('r4','g','la_estancita','10:30'); g=get('g','10:35');
chk('saltan Tala y reportan La Estancita: cuenta como pasada, sin inventar reporte aquí', g.grupo==='pasaron'&&g.e.aqui===null&&g.e.ult.r.parada_id==='la_estancita', g);
ST.reportes.r4.anulado=true; g=get('g','10:35');
chk('deshacer el de La Estancita regresa a Base Aérea', g.grupo!=='pasaron'&&g.e.ult.r.parada_id==='base_aerea', g.grupo);
rep('r5','g','ingenio_tala','10:12',{usuario_id:'yo'}); rep('r6','g','ingenio_tala','10:14');
g=get('g','10:20');
chk('dos reportes en Tala cuentan como uno (el más temprano) y el mío se puede deshacer', g.grupo==='pasaron'&&horaMX(new Date(g.e.aqui.t))==='10:12'&&g.e.mio?.id==='r5', [g.grupo,g.e.aqui&&horaMX(new Date(g.e.aqui.t))]);
// Etz→GDL sin reportes: a Tala = 15+15+7+8+22 = 67 → 10:07; después de 45 min de atraso pasa a "sin confirmar"
let e=get('e','11:00'); chk('Etz→GDL sin reportes, 53 min tarde: "ya debieron pasar"', e.grupo==='sinConfirmar'&&horaMX(new Date(e.e.eta))==='10:07', [e.grupo,horaMX(new Date(e.e.eta))]);
e=get('e','07:00'); chk('salida lejana va a "más tarde"', e.grupo==='masTarde', e.grupo);
cE.estado='cancelada'; chk('salida cancelada no aparece', get('e','10:00')===null);
console.log(`${ok} bien, ${bad} mal`);process.exit(bad?1:0);
