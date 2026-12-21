// POST { usuario, pin } → { access_token, refresh_token, expires_at }
// Se despliega con --no-verify-jwt (quien llama todavía no tiene sesión).
import { admin, publico, passwordDe, json, cors } from '../_shared/rol.ts';

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors(req) });
  if (req.method !== 'POST') return json(req, 405, { error: 'Método no permitido.' });
  let body: { usuario?: string; pin?: string };
  try { body = await req.json(); } catch { return json(req, 400, { error: 'Solicitud inválida.' }); }
  const usuario = String(body.usuario ?? '').trim().toLowerCase();
  const pin = String(body.pin ?? '').trim();
  if (!usuario || !/^\d{6}$/.test(pin)) return json(req, 400, { error: 'Escribe tu usuario y tu PIN de 6 números.' });

  const db = admin();
  const { data: v, error } = await db.rpc('rol_verificar_pin', { p_usuario: usuario, p_pin: pin });
  if (error) return json(req, 500, { error: 'No se pudo entrar. Intenta otra vez.' });
  if (!v?.ok) {
    if (v?.motivo === 'bloqueado')
      return json(req, 429, { error: `Demasiados intentos. Espera ${v.minutos} min o pide a tu administrador que cambie tu PIN.` });
    const resto = typeof v?.restantes === 'number' && v.restantes <= 2 ? ` Te quedan ${v.restantes} intentos.` : '';
    return json(req, 401, { error: 'Usuario o PIN incorrecto.' + resto });
  }

  const { data: u, error: eu } = await db.auth.admin.getUserById(v.user_id);
  if (eu || !u?.user?.email) return json(req, 500, { error: 'Cuenta incompleta. Avisa a tu administrador.' });
  const { data: s, error: es } = await publico().auth.signInWithPassword({
    email: u.user.email, password: await passwordDe(v.user_id),
  });
  if (es || !s.session) return json(req, 500, { error: 'No se pudo entrar. Avisa a tu administrador.' });
  const { access_token, refresh_token, expires_at } = s.session;
  return json(req, 200, { access_token, refresh_token, expires_at });
});
