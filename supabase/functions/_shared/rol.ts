// Utilidades compartidas de las Edge Functions del módulo Rol Etzatlán.
import { createClient } from 'jsr:@supabase/supabase-js@2';

export const URL = Deno.env.get('SUPABASE_URL')!;
export const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;
export const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
// Dominio de los correos internos (no reciben correo; nadie los teclea).
export const EMAIL_DOMAIN = Deno.env.get('ROL_EMAIL_DOMAIN') ?? 'pasaje.autobusesate.com';
// Orígenes permitidos, separados por coma.
const ORIGINS = (Deno.env.get('ROL_ORIGINS') ?? 'https://ate-flota.vercel.app').split(',').map(s => s.trim());

export const admin = () => createClient(URL, SERVICE, { auth: { persistSession: false, autoRefreshToken: false } });
export const publico = () => createClient(URL, ANON, { auth: { persistSession: false, autoRefreshToken: false } });

// La contraseña de Supabase NO es el PIN: es una cadena larga que se calcula en
// la base (rol_password, secreto en Vault). Así nadie puede probar PINs llamando
// directo a Supabase Auth; el único camino es rol-login, que cuenta intentos.
export async function passwordDe(userId: string): Promise<string> {
  const { data, error } = await admin().rpc('rol_password', { p_user: userId });
  if (error || !data) throw new Error('rol_password');
  return data as string;
}

function origenOk(req: Request) {
  const o = req.headers.get('Origin') ?? '';
  return ORIGINS.includes(o) || /^https:\/\/ate-flota-[a-z0-9-]+\.vercel\.app$/.test(o) || /^http:\/\/localhost(:\d+)?$/.test(o);
}
export function cors(req: Request): Record<string, string> {
  return {
    'Access-Control-Allow-Origin': origenOk(req) ? req.headers.get('Origin')! : ORIGINS[0],
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin',
  };
}
export const json = (req: Request, status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors(req), 'Content-Type': 'application/json' } });
