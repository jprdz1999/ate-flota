// Alta y mantenimiento de cuentas de pasaje. Solo admin del módulo.
// POST { accion: 'crear', usuario, nombre, rol, parada_id?, pin }
// POST { accion: 'pin', user_id, pin }
// POST { accion: 'activo', user_id, activo }
// Editar nombre/rol/parada se hace directo en rol_usuarios (RLS: solo admin).
import { admin, passwordDe, json, cors, URL, ANON, SERVICE, EMAIL_DOMAIN } from '../_shared/rol.ts';
import { createClient } from 'jsr:@supabase/supabase-js@2';

async function quienLlama(req: Request): Promise<string | null> {
  const auth = req.headers.get('Authorization') ?? '';
  // Arranque: crear las primeras cuentas desde la terminal con la llave de servicio.
  if (auth === `Bearer ${SERVICE}`) return 'servidor';
  const c = createClient(URL, ANON, { global: { headers: { Authorization: auth } }, auth: { persistSession: false } });
  const { data } = await c.rpc('rol_mi_rol');
  if (data !== 'admin') return null;
  const { data: u } = await c.auth.getUser();
  return u.user?.email ?? 'admin';
}

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(req) });
  if (req.method !== 'POST') return json(req, 405, { error: 'Método no permitido.' });
  const quien = await quienLlama(req);
  if (!quien) return json(req, 403, { error: 'Solo el administrador puede manejar cuentas.' });
  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json(req, 400, { error: 'Solicitud inválida.' }); }
  const db = admin();

  if (b.accion === 'crear') {
    const usuario = String(b.usuario ?? '').trim().toLowerCase();
    const nombre = String(b.nombre ?? '').trim();
    const rol = String(b.rol ?? '');
    const parada_id = b.parada_id ? String(b.parada_id) : null;
    const pin = String(b.pin ?? '');
    if (!/^[a-z0-9][a-z0-9._-]{2,19}$/.test(usuario)) return json(req, 400, { error: 'Usuario: de 3 a 20 letras o números, sin espacios.' });
    if (!['admin', 'despachador', 'boletero'].includes(rol)) return json(req, 400, { error: 'Rol inválido.' });
    if (rol === 'boletero' && !parada_id) return json(req, 400, { error: 'El boletero necesita su parada.' });
    const { data: ya } = await db.from('rol_usuarios').select('user_id').eq('usuario', usuario).maybeSingle();
    if (ya) return json(req, 409, { error: 'Ese usuario ya existe.' });

    // Sin role ni cities en app_metadata: así la app de flota no le da acceso a nada.
    const { data: cu, error: ec } = await db.auth.admin.createUser({
      email: `${usuario}@${EMAIL_DOMAIN}`, password: crypto.randomUUID() + crypto.randomUUID(),
      email_confirm: true, app_metadata: { rama: 'pasaje' },
    });
    if (ec || !cu.user) return json(req, 500, { error: 'No se pudo crear la cuenta.' });
    const id = cu.user.id;
    const deshacer = async (msg: string) => { await db.auth.admin.deleteUser(id); return json(req, 400, { error: msg }); };
    const { error: ep } = await db.auth.admin.updateUserById(id, { password: await passwordDe(id) });
    if (ep) return deshacer('No se pudo crear la cuenta.');
    const { error: ei } = await db.from('rol_usuarios').insert({ user_id: id, usuario, nombre, rol, parada_id, creado_por: quien });
    if (ei) return deshacer('Datos inválidos: ' + ei.message);
    const { error: epin } = await db.rpc('rol_set_pin', { p_user: id, p_pin: pin });
    if (epin) return deshacer(epin.message);
    return json(req, 200, { user_id: id, usuario });
  }

  // Las demás acciones solo aplican a cuentas de pasaje (no a cuentas de flota).
  const user_id = String(b.user_id ?? '');
  const { data: ru } = await db.from('rol_usuarios').select('user_id').eq('user_id', user_id).maybeSingle();
  if (!ru) return json(req, 404, { error: 'Esa cuenta no es del módulo.' });

  if (b.accion === 'pin') {
    const { error } = await db.rpc('rol_set_pin', { p_user: user_id, p_pin: String(b.pin ?? '') });
    if (error) return json(req, 400, { error: error.message });
    return json(req, 200, { ok: true });
  }
  if (b.accion === 'activo') {
    const activo = b.activo === true;
    await db.from('rol_usuarios').update({ activo }).eq('user_id', user_id);
    // Baja: además de quitarle permisos (rol_mi_rol → null), se bloquea en Auth.
    await db.auth.admin.updateUserById(user_id, { ban_duration: activo ? 'none' : '876000h' });
    return json(req, 200, { ok: true });
  }
  return json(req, 400, { error: 'Acción desconocida.' });
});
