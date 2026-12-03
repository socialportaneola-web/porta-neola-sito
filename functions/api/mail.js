// Invio email del sito tramite Resend (Cloudflare Pages Function: POST /api/mail)
//
// Variabili da impostare su Cloudflare → porta-neola-sito → Settings → Variables and Secrets:
//   RESEND_API_KEY  (segreta)  chiave "re_…" creata su resend.com
//   MAIL_FROM                  mittente, es. "Porta Neola <info@aspnroma.com>" (finché il dominio non è verificato: "Porta Neola <onboarding@resend.dev>")
//   MAIL_TEST_TO               durante la prova: tutte le email vanno solo qui (es. socialportaneola@gmail.com). Toglila per il sito ufficiale.
//
// Due usi:
//  1) notifica allo staff di una nuova iscrizione/prenotazione/richiesta: {id, subject, html}
//     Il destinatario NON lo sceglie chi chiama: lo decide il database (impostazioni notifiche),
//     e ogni record può far partire una sola email nei primi 15 minuti.
//  2) email di prova dall'area staff: {test:true} con il token di accesso dello staff.

const SB_URL = 'https://exumwpbdamnlakgjzlhv.supabase.co';
const SB_KEY = 'sb_publishable_WyuctP1-Vq4AXVbwU0U0zw_Um54c2Je';

const json = (o, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'content-type': 'application/json' } });

async function rpc(fn, args, token) {
  const h = { apikey: SB_KEY, 'content-type': 'application/json' };
  if (token) h.authorization = 'Bearer ' + token;
  const r = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: h, body: JSON.stringify(args || {}) });
  if (!r.ok) throw new Error(`${fn}: ${r.status}`);
  return r.json();
}

function clean(html) {
  return String(html || '').slice(0, 200000)
    .replace(/<script[\s\S]*?<\/script>/gi, '')
    .replace(/\son\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)/gi, '')
    .replace(/javascript:/gi, '');
}

async function send(env, to, subject, html) {
  const list = String(to).split(',').map(s => s.trim()).filter(Boolean);
  let rcpt = list, subj = String(subject || 'Porta Neola').slice(0, 200);
  if (env.MAIL_TEST_TO) { subj = `[PROVA → ${list.join(', ')}] ${subj}`; rcpt = [env.MAIL_TEST_TO]; }
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { authorization: 'Bearer ' + env.RESEND_API_KEY, 'content-type': 'application/json' },
    body: JSON.stringify({ from: env.MAIL_FROM || 'Porta Neola <onboarding@resend.dev>', to: rcpt, subject: subj, html: clean(html) }),
  });
  const out = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error('Resend: ' + (out.message || r.status));
  return out.id;
}

export async function onRequestPost({ request, env }) {
  if (!env.RESEND_API_KEY) return json({ error: 'Email non ancora configurate (manca RESEND_API_KEY)' }, 503);
  let b;
  try { b = await request.json(); } catch { return json({ error: 'Richiesta non valida' }, 400); }
  try {
    if (b.test) {
      const token = (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
      const me = token ? await rpc('whoami', {}, token) : null;
      if (!me) return json({ error: 'Solo lo staff può inviare email di prova' }, 401);
      const id = await send(env, me.email, 'Email di prova dal sito',
        `<div style="font-family:Arial,sans-serif;font-size:15px;color:#0F1F3A"><p>Ciao ${String(me.name).replace(/[<>&]/g, '')},</p><p>se leggi questa email, l’invio dal sito Porta Neola funziona. ✅</p><p style="color:#55627A;font-size:12px">Inviata dall’area staff.</p></div>`);
      return json({ ok: true, id });
    }
    if (!b.id || typeof b.id !== 'string') return json({ error: 'Manca il riferimento' }, 400);
    const to = await rpc('mail_claim', { p_id: b.id });
    if (!to) return json({ ok: true, skipped: true });
    const id = await send(env, to, b.subject, b.html);
    return json({ ok: true, id });
  } catch (e) {
    return json({ error: String(e.message || e) }, 502);
  }
}
