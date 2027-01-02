// Notifiche push (Cloudflare Pages Function: /api/push)
//  GET                         chiave pubblica per attivare le notifiche
//  POST {test:true}            notifica di prova sui dispositivi di chi la chiede (serve l'accesso staff)
//  POST {broadcast:{title,body,url}}  notifica a tutti i clienti che l'hanno attivata (serve l'accesso staff)
import { pushTo } from '../../lib/webpush.js';

const SB_URL = 'https://exumwpbdamnlakgjzlhv.supabase.co';
const SB_KEY = 'sb_publishable_WyuctP1-Vq4AXVbwU0U0zw_Um54c2Je';
const json = (o, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' } });

async function whoami(request) {
  const token = (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
  if (!token) return null;
  const r = await fetch(`${SB_URL}/rest/v1/rpc/whoami`, { method: 'POST', headers: { apikey: SB_KEY, authorization: 'Bearer ' + token, 'content-type': 'application/json' }, body: '{}' });
  return r.ok ? r.json() : null;
}

export async function onRequestGet({ env }) {
  return json({ key: env.VAPID_PUBLIC_KEY || null, ready: !!(env.VAPID_PUBLIC_KEY && env.VAPID_PRIVATE_KEY && env.MAIL_CRON_SECRET) });
}

export async function onRequestPost({ request, env }) {
  let b;
  try { b = await request.json(); } catch { return json({ error: 'Richiesta non valida' }, 400); }
  try {
    const me = await whoami(request);
    if (!me) return json({ error: 'Serve l’accesso allo staff' }, 401);
    if (!env.VAPID_PUBLIC_KEY || !env.VAPID_PRIVATE_KEY) return json({ error: 'Notifiche non ancora configurate su Cloudflare' }, 503);
    if (b.test) {
      const r = await pushTo(env, 'staff', null, { title: 'Notifica di prova', body: 'Se la vedi, le notifiche sul telefono funzionano ✅', url: '/staff.html#staff', tag: 'test', icon: '/icons/staff-192.png' }, { email: String(me.email || '').toLowerCase() });
      return json({ ok: true, ...r });
    }
    if (b.broadcast) {
      const title = String(b.broadcast.title || '').trim().slice(0, 60), body = String(b.broadcast.body || '').trim().slice(0, 180);
      const url = /^\/([\w-]{1,40})?(#[\w-]*)?$/.test(String(b.broadcast.url || '')) ? b.broadcast.url : '/';
      if (!title || !body) return json({ error: 'Scrivi titolo e testo' }, 400);
      const r = await pushTo(env, 'news', null, { title, body, url, tag: 'news-' + Date.now() });
      return json({ ok: true, ...r });
    }
    return json({ error: 'Richiesta non valida' }, 400);
  } catch (e) {
    return json({ error: String(e.message || e) }, 502);
  }
}
