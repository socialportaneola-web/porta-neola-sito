// Notifiche push (Web Push, RFC 8291 + VAPID RFC 8292) con le sole API WebCrypto di Cloudflare.
// Chiavi su Cloudflare → Settings → Variables and Secrets:
//   VAPID_PUBLIC_KEY   chiave pubblica (testo)
//   VAPID_PRIVATE_KEY  chiave privata (segreta)
const te = s => new TextEncoder().encode(s);
export const b64u = {
  enc: buf => { const a = new Uint8Array(buf); let s = ''; for (let i = 0; i < a.length; i++) s += String.fromCharCode(a[i]); return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, ''); },
  dec: str => { str = String(str).replace(/-/g, '+').replace(/_/g, '/'); while (str.length % 4) str += '='; const b = atob(str); const a = new Uint8Array(b.length); for (let i = 0; i < b.length; i++) a[i] = b.charCodeAt(i); return a; }
};
const concat = (...xs) => { const n = xs.reduce((s, x) => s + x.length, 0), o = new Uint8Array(n); let i = 0; for (const x of xs) { o.set(x, i); i += x.length; } return o; };

async function hkdf(salt, ikm, info, len) {
  const k = await crypto.subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info }, k, len * 8));
}

export async function vapidJwt(endpoint, pub, priv, subject) {
  const P = b64u.dec(pub);
  const jwk = { kty: 'EC', crv: 'P-256', x: b64u.enc(P.slice(1, 33)), y: b64u.enc(P.slice(33, 65)), d: priv, ext: true };
  const key = await crypto.subtle.importKey('jwk', jwk, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const h = b64u.enc(te('{"typ":"JWT","alg":"ES256"}'));
  const p = b64u.enc(te(JSON.stringify({ aud: new URL(endpoint).origin, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: subject })));
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, te(h + '.' + p));
  return h + '.' + p + '.' + b64u.enc(sig);
}

export async function encrypt(sub, text) {
  const uaPub = b64u.dec(sub.p256dh), authSecret = b64u.dec(sub.auth);
  const as = await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
  const asPub = new Uint8Array(await crypto.subtle.exportKey('raw', as.publicKey));
  const uaKey = await crypto.subtle.importKey('raw', uaPub, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey }, as.privateKey, 256));
  const ikm = await hkdf(authSecret, shared, concat(te('WebPush: info\0'), uaPub, asPub), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, te('Content-Encoding: aes128gcm\0'), 16);
  const nonce = await hkdf(salt, ikm, te('Content-Encoding: nonce\0'), 12);
  const k = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, k, concat(te(text), new Uint8Array([2]))));
  return concat(salt, new Uint8Array([0, 0, 16, 0]), new Uint8Array([65]), asPub, ct);
}

// Invia una notifica. Restituisce lo stato HTTP: 201 ok, 404/410 = iscrizione scaduta da cancellare.
export async function sendPush(env, sub, data) {
  const body = await encrypt(sub, JSON.stringify(data).slice(0, 3000));
  const jwt = await vapidJwt(sub.endpoint, env.VAPID_PUBLIC_KEY, env.VAPID_PRIVATE_KEY, 'mailto:socialportaneola@gmail.com');
  const r = await fetch(sub.endpoint, { method: 'POST', body, headers: {
    'Content-Encoding': 'aes128gcm', 'Content-Type': 'application/octet-stream', TTL: '86400', Urgency: 'normal',
    Authorization: `vapid t=${jwt}, k=${env.VAPID_PUBLIC_KEY}` } });
  return r.status;
}

// Manda a tutti i destinatari di un gruppo: 'staff', 'news' (clienti) o 'code' (chi ha quell'iscrizione)
export async function pushTo(env, kind, code, data, opts = {}) {
  if (!env.VAPID_PUBLIC_KEY || !env.VAPID_PRIVATE_KEY || !env.MAIL_CRON_SECRET) return { sent: 0, skipped: 'non configurate' };
  const SB_URL = 'https://exumwpbdamnlakgjzlhv.supabase.co', SB_KEY = 'sb_publishable_WyuctP1-Vq4AXVbwU0U0zw_Um54c2Je';
  const call = (fn, args) => fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: { apikey: SB_KEY, 'content-type': 'application/json' }, body: JSON.stringify(args) });
  const r = await call('push_targets', { p_secret: env.MAIL_CRON_SECRET, p_kind: kind, p_code: code || null });
  if (!r.ok) return { sent: 0, error: 'push_targets ' + r.status };
  let subs = await r.json();
  if (opts.email) subs = subs.filter(s => s.staff_email === opts.email);
  let sent = 0, gone = 0, failed = 0;
  await Promise.all(subs.slice(0, 500).map(async s => {
    try {
      const st = await sendPush(env, s, data);
      if (st >= 200 && st < 300) sent++;
      else if (st === 404 || st === 410) { gone++; await call('push_gone', { p_secret: env.MAIL_CRON_SECRET, p_endpoint: s.endpoint }); }
      else failed++;
    } catch (e) { failed++; }
  }));
  return { sent, gone, failed, total: subs.length };
}
