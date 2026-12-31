// Invio email del sito tramite Resend (Cloudflare Pages Function: POST /api/mail)
//
// Variabili su Cloudflare → porta-neola-sito → Settings → Variables and Secrets:
//   RESEND_API_KEY     (segreta) chiave "re_…" di resend.com
//   MAIL_FROM          mittente, es. "Porta Neola <info@aspnroma.com>" (senza dominio verificato: "Porta Neola <onboarding@resend.dev>")
//   MAIL_TEST_TO       durante la prova tutte le email vanno solo qui. Toglierla per il sito ufficiale.
//   GMAIL_USER / GMAIL_APP_PASSWORD (segreta): se presenti le email partono dalla Gmail del club (SMTP) invece che da Resend
//   MAIL_FROM_NAME     nome del mittente (predefinito "Campo di Tiro Porta Neola")
//   MAIL_CRON_SECRET   (segreta) uguale al valore 'cron_secret' della tabella app_config: autorizza i promemoria automatici
//   VAPID_PUBLIC_KEY / VAPID_PRIVATE_KEY (segreta): se presenti partono anche le notifiche sul telefono (vedi lib/webpush.js)
//
// Richieste accettate:
//  {id, subject, html}  avviso allo staff per un record appena creato (destinatari decisi dal database)
//  {confirm: id}        conferma d'iscrizione al cliente (testo costruito qui, mai dal browser)
//  {cancelled: id}      dopo una disdetta online: email a segreteria, cliente e lista d'attesa
//  {gift: id}           buono regalo richiesto: email a chi lo compra con IBAN e causale
//  {cron, items}        promemoria del giorno prima, inviati dal database alle 9:00
//  {staff:true, to, subject, text, attachments?}  messaggio della segreteria, con eventuale PDF (serve l'accesso staff)
//  {test:true}          email di prova (serve l'accesso staff)
//  {cron, summary}      riepilogo con copia dei dati (backup), chiesto dal database alle 23 o il lunedì alle 7
//  {summaryNow:true}    lo stesso riepilogo subito (serve l'accesso staff)

import { connect } from 'cloudflare:sockets';
import { pushTo } from '../../lib/webpush.js';

const SB_URL = 'https://exumwpbdamnlakgjzlhv.supabase.co';
const SB_KEY = 'sb_publishable_WyuctP1-Vq4AXVbwU0U0zw_Um54c2Je';
const SITE = 'https://www.aspnroma.com';
const IBAN = 'IT57 X030 1503 2000 0000 0340 7540';
const MAPS = 'https://www.google.com/maps/search/?api=1&query=Campo+di+Tiro+Porta+Neola+San+Vittorino+Roma';
const LOC = 'Campo di Tiro Porta Neola, Via di San Vittorino, 00132 Roma';

const json = (o, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'content-type': 'application/json' } });
const esc = t => String(t == null ? '' : t).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const eur = n => '€' + (+n || 0);
const pad2 = n => String(n).padStart(2, '0');
const GG = ['domenica', 'lunedì', 'martedì', 'mercoledì', 'giovedì', 'venerdì', 'sabato'];
const MM = ['gennaio', 'febbraio', 'marzo', 'aprile', 'maggio', 'giugno', 'luglio', 'agosto', 'settembre', 'ottobre', 'novembre', 'dicembre'];
const dLong = iso => { const d = new Date(iso + 'T12:00:00Z'); return GG[d.getUTCDay()] + ' ' + d.getUTCDate() + ' ' + MM[d.getUTCMonth()]; };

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

async function send(env, to, subject, html, replyTo, attachments) {
  const list = String(to).split(',').map(s => s.trim()).filter(Boolean);
  let rcpt = list, subj = String(subject || 'Porta Neola').slice(0, 200);
  if (env.MAIL_TEST_TO) { subj = `[PROVA → ${list.join(', ')}] ${subj}`; rcpt = [env.MAIL_TEST_TO]; }
  if (env.GMAIL_USER && env.GMAIL_APP_PASSWORD) {
    return smtpSend({ user: env.GMAIL_USER, pass: env.GMAIL_APP_PASSWORD, name: env.MAIL_FROM_NAME || 'Campo di Tiro Porta Neola',
      to: rcpt, replyTo: replyTo || env.MAIL_REPLY_TO || env.GMAIL_USER, subject: subj, html: clean(html), attachments: attachments || [] });
  }
  const body = { from: env.MAIL_FROM || 'Porta Neola <onboarding@resend.dev>', to: rcpt, subject: subj, html: clean(html) };
  body.reply_to = replyTo || env.MAIL_REPLY_TO || 'info@aspnroma.com';
  if (attachments && attachments.length) body.attachments = attachments;
  const r = await fetch('https://api.resend.com/emails', {
    method: 'POST', headers: { authorization: 'Bearer ' + env.RESEND_API_KEY, 'content-type': 'application/json' }, body: JSON.stringify(body),
  });
  const out = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error('Resend: ' + (out.message || r.status));
  return out.id;
}

// ---------- invio tramite Gmail (SMTP su porta 465, TLS) ----------
const enc = new TextEncoder(), dec = new TextDecoder();
function b64(str) { const b = typeof str === 'string' ? enc.encode(str) : str; let s = ''; for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000)); return btoa(s); }
const wrap76 = s => s.replace(/.{1,76}/g, '$&\r\n');
const hdr = t => /^[\x20-\x7e]*$/.test(t) ? t : '=?UTF-8?B?' + b64(t) + '?=';
function mime({ user, name, to, replyTo, subject, html, attachments }) {
  const id = Date.now().toString(36) + Math.random().toString(36).slice(2), B1 = 'pn-mix-' + id, dom = user.split('@')[1] || 'localhost';
  const head = ['From: ' + hdr(name) + ' <' + user + '>', 'To: ' + to.join(', '), 'Reply-To: ' + replyTo, 'Subject: ' + hdr(subject),
    'Date: ' + new Date().toUTCString().replace('GMT', '+0000'), 'Message-ID: <' + id + '@' + dom + '>', 'MIME-Version: 1.0'];
  const htmlPart = 'Content-Type: text/html; charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n' + wrap76(b64(html));
  if (!attachments.length) return head.join('\r\n') + '\r\n' + htmlPart;
  let out = head.join('\r\n') + '\r\nContent-Type: multipart/mixed; boundary="' + B1 + '"\r\n\r\n--' + B1 + '\r\n' + htmlPart;
  for (const a of attachments) out += '\r\n--' + B1 + '\r\nContent-Type: ' + (a.type || 'application/pdf') + '; name="' + a.filename + '"\r\nContent-Disposition: attachment; filename="' + a.filename + '"\r\nContent-Transfer-Encoding: base64\r\n\r\n' + wrap76(a.content.replace(/\s+/g, ''));
  return out + '\r\n--' + B1 + '--\r\n';
}
async function smtpSend(m, opts = {}) {
  const sock = (opts.connect || connect)({ hostname: opts.host || 'smtp.gmail.com', port: opts.port || 465 }, { secureTransport: opts.tls === false ? 'off' : 'on' });
  const w = sock.writable.getWriter(), r = sock.readable.getReader();
  let buf = '';
  async function resp() {
    for (;;) {
      const lines = buf.split('\r\n');
      if (lines.length > 1) { const done = lines.slice(0, -1), last = done[done.length - 1]; if (/^\d{3} /.test(last)) { buf = lines[lines.length - 1]; return { code: +last.slice(0, 3), text: done.join(' ') }; } }
      const { value, done } = await r.read(); if (done) throw new Error('SMTP: connessione chiusa');
      buf += dec.decode(value, { stream: true });
    }
  }
  async function cmd(line, ok) { if (line != null) await w.write(enc.encode(line + '\r\n')); const x = await resp(); if (!ok.includes(x.code)) throw new Error('Gmail ' + x.code + ': ' + x.text.slice(0, 160)); return x; }
  try {
    await cmd(null, [220]);
    await cmd('EHLO www.aspnroma.com', [250]);
    try { await cmd('AUTH PLAIN ' + b64('\0' + m.user + '\0' + m.pass.replace(/\s+/g, '')), [235]); } catch (e) { throw new Error('Gmail non accetta l’accesso: controlla GMAIL_USER e la password per le app (' + e.message + ')'); }
    await cmd('MAIL FROM:<' + m.user + '>', [250]);
    for (const t of m.to) await cmd('RCPT TO:<' + t + '>', [250, 251]);
    await cmd('DATA', [354]);
    const body = mime(m).replace(/\r\n\./g, '\r\n..');
    await w.write(enc.encode(body + '\r\n.\r\n'));
    await cmd(null, [250]);
    try { await cmd('QUIT', [221]); } catch (e) { /* ok */ }
    return 'gmail';
  } finally { try { sock.close(); } catch (e) { /* ok */ } }
}

// ---------- modelli delle email ai clienti (stessa grafica del sito) ----------
function wrap(title, intro, body, why) {
  return '<!doctype html><html><body style="margin:0;background:#EEF2F7;font-family:Arial,Helvetica,sans-serif;color:#0F1F3A">' +
    '<div style="max-width:620px;margin:0 auto;padding:24px 14px"><div style="background:#0F1F3A;color:#fff;border-radius:16px 16px 0 0;padding:18px 22px;border-bottom:4px solid #D21E1E"><div style="font-size:11px;letter-spacing:2px;color:#9FC0EE;font-weight:bold">CAMPO DI TIRO PORTA NEOLA · ROMA EST</div><div style="font-size:20px;font-weight:bold;margin-top:6px">' + title + '</div></div>' +
    '<div style="background:#fff;border-radius:0 0 16px 16px;padding:22px">' + (intro ? '<p style="margin:0 0 16px;font-size:15px;line-height:1.5">' + intro + '</p>' : '') + body +
    '<p style="margin:22px 0 0;font-size:12px;color:#55627A">A.S.D. Porta Neola · San Vittorino, Roma Est · 351 856 3614 · aspnroma.com<br>' + (why || 'Hai ricevuto questa email perché ti sei iscritto a un corso. Per disdire o cambiare data rispondi a questa email o chiamaci.') + '</p></div></div></body></html>';
}
const box = rows => '<table style="width:100%;border-collapse:collapse;background:#F7F9FC;border-radius:12px;font-size:14px;margin-bottom:18px">' + rows.map(r => '<tr><td style="padding:8px 12px;color:#55627A;width:38%">' + r[0] + '</td><td style="padding:8px 12px;font-weight:bold">' + r[1] + '</td></tr>').join('') + '</table>';
const btn = (href, label, red) => '<a href="' + href + '" style="display:inline-block;margin:0 8px 8px 0;padding:11px 16px;border-radius:999px;text-decoration:none;font-weight:bold;font-size:13px;' + (red ? 'background:#D21E1E;color:#fff' : 'background:#EEF2F7;color:#0F1F3A') + '">' + label + '</a>';

function times(c, x) {
  const m = String(x[1] || c.hours || '').match(/(\d{1,2})[:.](\d{2})\D+(\d{1,2})[:.](\d{2})/) || String(c.hours || '').match(/(\d{1,2})[:.](\d{2})\D+(\d{1,2})[:.](\d{2})/);
  const a = m ? [pad2(m[1]), m[2]] : ['09', '00'], b = m ? [pad2(m[3]), m[4]] : ['13', '00'];
  let days = /(\d)\s*giorn/.exec(c.hours || ''); days = days ? +days[1] : 1;
  const out = [];
  for (let k = 0; k < days; k++) {
    const d = new Date(x[0] + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() + k);
    const iso = d.getUTCFullYear() + '-' + pad2(d.getUTCMonth() + 1) + '-' + pad2(d.getUTCDate());
    out.push({ iso, day: iso.replace(/-/g, ''), s: a[0] + a[1] + '00', e: b[0] + b[1] + '00', sh: a[0] + ':' + a[1], eh: b[0] + ':' + b[1] });
  }
  return out;
}
function when(c, x) { const t = times(c, x); return t.map(z => dLong(z.iso)).join(' e ') + ' · ' + t[0].sh + '–' + t[0].eh; }
function calLink(b, c, x) {
  const t = times(c, x), f = t[0];
  return 'https://calendar.google.com/calendar/render?action=TEMPLATE&text=' + encodeURIComponent(c.name + ' · Porta Neola') + '&dates=' + f.day + 'T' + f.s + '/' + f.day + 'T' + f.e +
    '&ctz=Europe/Rome&location=' + encodeURIComponent(LOC) + '&details=' + encodeURIComponent('Codice prenotazione: ' + b.code + '\nArriva 15 minuti prima.\nRicorda il porto d’armi.\nInfo: 351 856 3614');
}
function kit(c) {
  const k = (c.kitList || []).map(x => '<li>' + esc(x) + '</li>').join('') || '<li>Quanto indicato all’iscrizione</li>';
  return '<div style="font-weight:bold;margin:0 0 8px">Cosa portare</div><ul style="margin:0 0 18px;padding-left:18px;font-size:14px;line-height:1.6">' + k + '<li><b>Porto d’armi valido</b></li></ul>';
}
const howTo = '<div style="font-weight:bold;margin:0 0 8px">Come arrivare</div><p style="margin:0 0 12px;font-size:14px;line-height:1.5">A24 uscita Tivoli, poi via Prenestina Polense e bivio per San Vittorino, sotto la Porta di Neola. C’è un grande parcheggio.</p>';
const balance = (b, c) => { const r = b.rent ? +b.rent.price || 0 : 0; return b.pay === 'gift' || b.full ? r : (c.price || 0) - (c.dep || 0) + r; };

const rcptUrl = (id, tok) => SITE + '/#contabile=' + encodeURIComponent(id) + '.' + encodeURIComponent(tok);
const cancelUrl = (id, tok) => SITE + '/#disdici=' + encodeURIComponent(id) + '.' + encodeURIComponent(tok);
const cancelP = (id, tok) => id && tok ? '<p style="margin:16px 0 0;font-size:13px;line-height:1.5;color:#55627A">Non puoi più venire? <a href="' + cancelUrl(id, tok) + '" style="color:#D21E1E;font-weight:bold">Disdici o cambia data</a>. Fino a 7 giorni prima del corso l’acconto ti viene rimborsato; dopo puoi usarlo per un’altra data dello stesso corso.</p>' : '';

export function confirmMail(b, c, id, tok) {
  const x = c.s[b.i], nome = esc(b.nome), bal = balance(b, c);
  const rentRow = b.rent ? [['Noleggio arma', esc(b.rent.name) + ' · ' + eur(b.rent.price) + ' (si paga al campo)']] : [];
  if (b.status === 'req') {
    return { subject: 'Richiesta ricevuta · ' + c.name, html: wrap('Richiesta ricevuta',
      'Ciao <b>' + nome + '</b>, abbiamo ricevuto la tua richiesta per il <b>' + esc(c.name) + '</b>. Il posto è bloccato per te per <b>48 ore</b>.',
      box([['Quando', when(c, x)], ['Codice', esc(b.code)]].concat(rentRow)) +
      '<p style="margin:0 0 12px;font-size:14px;line-height:1.5">La segreteria controlla il tuo corso basico e ti risponde via email. Se la richiesta è approvata ti mandiamo IBAN e causale per l’acconto di <b>' + eur(c.dep) + '</b>.</p>' + cancelP(id, tok)) };
  }
  if (b.status === 'ok') {
    return { subject: 'Posto confermato · ' + c.name + ' · ' + dLong(x[0]), html: wrap('Posto confermato',
      'Ciao <b>' + nome + '</b>, il tuo posto al <b>' + esc(c.name) + '</b> è confermato' + (b.pay === 'gift' ? ': il buono regalo copre la quota del corso.' : '.'),
      box([['Quando', when(c, x)], ['Codice', esc(b.code)], ['Da pagare al campo', bal ? eur(bal) + (b.rent ? ' (noleggio arma)' : '') : 'niente']]) +
      kit(c) + howTo + btn(MAPS, 'Apri in Google Maps', true) + btn(calLink(b, c, x), 'Aggiungi al calendario') +
      '<p style="margin:14px 0 0;font-size:14px">Ti aspettiamo <b>15 minuti prima</b> per l’accoglienza. Il giorno prima ti mandiamo un promemoria.</p>' + cancelP(id, tok)) };
  }
  return { subject: 'Posto prenotato · ' + c.name + ' · ' + dLong(x[0]), html: wrap('Posto prenotato',
    'Ciao <b>' + nome + '</b>, abbiamo bloccato il tuo posto al <b>' + esc(c.name) + '</b> per <b>48 ore</b>. Per confermarlo fai il bonifico dell’acconto:',
    box([['Importo', eur(c.dep)], ['IBAN', IBAN], ['Intestato a', 'A.S.D. Porta Neola'], ['Causale', 'Acconto ' + esc(b.code)]]) +
    box([['Quando', when(c, x)], ['Codice', esc(b.code)], ['Saldo al campo', bal ? eur(bal) + (b.rent ? ' (noleggio arma compreso)' : '') : 'niente, è tutto pagato']]) +
    '<p style="margin:0 0 12px;font-size:14px;line-height:1.5"><b>Fai il bonifico istantaneo</b>: arriva in pochi secondi, anche nel weekend, e costa come quello normale.</p>' +
    (id && tok ? '<div style="margin:0 0 14px;padding:14px 16px;border-radius:14px;background:#FFF8E8;border:1px solid #F0DDAE"><p style="margin:0 0 6px;font-size:15px;line-height:1.4"><b>Hai fatto il bonifico? Mandaci la contabile da qui</b></p><p style="margin:0 0 10px;font-size:14px;line-height:1.5">Premi il tasto rosso e carica lo screenshot o il PDF della banca: così confermiamo il posto prima. <b>Conserva questa email:</b> il tasto funziona quando vuoi, anche tra qualche giorno e dal telefono.</p>' + btn(rcptUrl(id, tok), 'Carica la contabile', true) + '</div>' : '') +
    '<p style="margin:8px 0 16px;font-size:14px;line-height:1.5">Appena verifichiamo il pagamento ti confermiamo il posto via email. Se il bonifico non arriva entro 48 ore il posto torna libero.</p>' +
    kit(c) + btn(calLink(b, c, x), 'Aggiungi al calendario') + cancelP(id, tok)) };
}

function reminderMail(b, c, id, tok) {
  const x = c.s[b.i], bal = balance(b, c);
  const lunch = (c.chips || []).some(z => /pranzo incluso/i.test(z)) ? 'Il pranzo è incluso nel corso.' : 'Il pranzo è a parte: al campo c’è un furgoncino per colazione, pranzo e snack.';
  return { subject: 'Domani il tuo ' + c.name + ' · Porta Neola', html: wrap('Ci vediamo domani!',
    'Ciao <b>' + esc(b.nome) + '</b>, ti ricordiamo il <b>' + esc(c.name) + '</b>. Ti aspettiamo <b>15 minuti prima</b> per l’accoglienza.',
    box([['Quando', when(c, x)], ['Codice', esc(b.code)], ['Da pagare al campo', bal ? eur(bal) + (b.rent ? ' (noleggio ' + esc(b.rent.name) + ' compreso)' : '') : 'niente, è tutto pagato']]) +
    kit(c) + howTo + btn(MAPS, 'Apri in Google Maps', true) + btn(calLink(b, c, x), 'Aggiungi al calendario') + '<p style="margin:14px 0 0;font-size:14px">' + lunch + '</p>' + cancelP(id, tok)) };
}

export function cancelMails(r) {
  const b = r.b, c = r.c || {}, date = b.date ? dLong(b.date) : '', paid = b.status === 'ok' && b.pay !== 'gift' && b.pay !== 'cash';
  const refund = b.full && b.status === 'ok' ? 'Quota intera già pagata (' + (b.pay === 'cash' ? 'contanti' : 'bonifico') + '): da valutare il rimborso' + (b.early ? '.' : ' (meno di 7 giorni al corso: l’acconto non si rimborsa).') : b.early ? (b.pay === 'gift' ? 'Il buono regalo torna valido.' : paid ? 'Rimborso dell’acconto di ' + eur(c.dep) + ' da fare.' : b.status === 'ok' ? 'Acconto pagato in contanti: da restituire.' : 'Nessun acconto ancora versato.') : 'Meno di 7 giorni al corso: l’acconto non si rimborsa (si può usare per un’altra data dello stesso corso).';
  const out = [];
  out.push({ to: r.staff, subject: 'Disdetta · ' + (c.short || b.courseName || '') + ' · ' + date, html: wrap('Disdetta online',
    '<b>' + esc((b.nome || '') + ' ' + (b.cognome || '')) + '</b> ha disdetto da solo la sua iscrizione. Il posto è di nuovo libero sul sito.',
    box([['Corso', esc(b.courseName || c.name || '')], ['Data', date], ['Codice', esc(b.code)], ['Telefono', esc(b.tel || '')], ['Email', esc(b.email || '—')], ['Giorni al corso', String(b.days)], ['Acconto', refund]]) +
    (r.waitlist && r.waitlist.length ? '<p style="font-size:14px">' + (r.waitlist.length === 1 ? 'Abbiamo avvisato via email <b>1</b> persona in lista d’attesa' : 'Abbiamo avvisato via email le <b>' + r.waitlist.length + '</b> persone in lista d’attesa') + ' per questa data.</p>' : ''),
    'Email automatica per lo staff dal sito Porta Neola.') });
  if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(b.email || '')) out.push({ to: b.email, subject: 'Disdetta confermata · ' + (b.courseName || c.name || ''), html: wrap('Disdetta confermata',
    'Ciao <b>' + esc(b.nome) + '</b>, abbiamo cancellato la tua iscrizione al <b>' + esc(b.courseName || c.name || '') + '</b> di ' + date + '.',
    '<p style="margin:0 0 12px;font-size:14px;line-height:1.5">' + (b.full && b.status === 'ok' ? 'Avevi già pagato la quota intera: la segreteria ti contatta nei prossimi giorni per il rimborso.' : b.early ? (b.pay === 'gift' ? 'Il tuo buono regalo è di nuovo valido: puoi usarlo per un’altra data.' : b.status === 'ok' ? 'Ti rimborsiamo l’acconto di <b>' + eur(c.dep) + '</b> nei prossimi giorni.' : 'Non avevi ancora versato l’acconto: non devi fare nulla.')
      : 'Mancavano meno di 7 giorni al corso, quindi l’acconto non si rimborsa: puoi usarlo per un’altra data dello stesso corso. Scrivici o chiamaci per sceglierla.') + '</p>' +
    btn(SITE + '/corsi/' + encodeURIComponent(b.c), 'Vedi le altre date', true)) });
  for (const w of (r.waitlist || []).slice(0, 30)) out.push(waitMail(w, b.courseName || c.name || '', date, b.c));
  return out;
}
function waitMail(w, courseName, date, cid) {
  return { to: w.email, subject: 'Si è liberato un posto · ' + courseName + ' · ' + date, html: wrap('Si è liberato un posto!',
    'Ciao <b>' + esc(w.nome) + '</b>, si è liberato un posto al <b>' + esc(courseName) + '</b> di <b>' + date + '</b>, la data per cui eri in lista d’attesa.',
    '<p style="margin:0 0 14px;font-size:14px;line-height:1.5">Abbiamo avvisato tutte le persone in lista: il posto va a chi si iscrive per primo dal sito.</p>' + btn(SITE + '/corsi/' + encodeURIComponent(cid), 'Prenota il posto', true),
    'Ricevi questa email perché ti eri messo in lista d’attesa sul sito del Porta Neola.') };
}

export function giftMail(r) {
  const g = r.g;
  return { subject: 'Buono regalo · come completare l’acquisto', html: wrap('Grazie per il tuo regalo!',
    'Ciao <b>' + esc(g.nome) + '</b>, abbiamo ricevuto la tua richiesta di buono regalo per <b>' + esc((g.dest || '') + ' ' + (g.destCog || '')) + '</b>. Per completare l’acquisto fai il bonifico:',
    box([['Importo', eur(r.price)], ['IBAN', IBAN], ['Intestato a', 'A.S.D. Porta Neola'], ['Causale', 'Buono ' + esc(g.code)]]) +
    box([['Regalo', esc(r.name)], ['Codice del buono', esc(g.code)]]) +
    '<p style="margin:0;font-size:14px;line-height:1.5">Appena arriva l’accredito ti mandiamo il buono in PDF' + (g.to === 'dest' && g.destMail ? ', e lo inviamo anche a ' + esc(g.destMail) : '') + '. Se preferisci pagare in contanti, passa in segreteria negli orari di apertura.</p>',
    'Ricevi questa email perché hai chiesto un buono regalo sul sito del Porta Neola. Per qualsiasi cosa rispondi a questa email o chiamaci.') };
}

function staffTextMail(text) {
  const body = '<div style="font-size:15px;line-height:1.6">' + esc(text).replace(/\n/g, '<br>') + '</div>';
  return wrap('Campo di Tiro Porta Neola', '', body, 'Messaggio inviato dalla segreteria. Per qualsiasi cosa rispondi a questa email o chiamaci.');
}

// ---------- riepilogo con copia dei dati (backup) ----------
const romeDate = (d = new Date()) => d.toLocaleDateString('sv-SE', { timeZone: 'Europe/Rome' });
const GS = ['dom', 'lun', 'mar', 'mer', 'gio', 'ven', 'sab'], MS = ['gen', 'feb', 'mar', 'apr', 'mag', 'giu', 'lug', 'ago', 'set', 'ott', 'nov', 'dic'];
const dShort = iso => { const d = new Date(iso + 'T12:00:00Z'); return GS[d.getUTCDay()] + ' ' + d.getUTCDate() + ' ' + MS[d.getUTCMonth()]; };
const STATO = { ok: 'Confermato', req: 'Da approvare', wait: 'Attesa bonifico' }, ESITO = { ok: 'Superato', ko: 'Non superato', abs: 'Assente' };
function table(head, rows) {
  return '<table style="width:100%;border-collapse:collapse;font-size:13px;margin-bottom:18px"><tr>' + head.map(h => '<th style="text-align:left;padding:8px;border-bottom:2px solid #DCE3EE;color:#55627A;font-size:11px;text-transform:uppercase;letter-spacing:1px">' + h + '</th>').join('') + '</tr>' +
    rows.map(r => '<tr>' + r.map(c => '<td style="padding:8px;border-bottom:1px solid #EEF2F7">' + c + '</td>').join('') + '</tr>').join('') + '</table>';
}
export function summaryMail(d, kind) {
  const C = d.courses || {}, TS = Array.isArray(d.trainings) ? d.trainings : [], recs = d.records || [];
  const by = k => recs.filter(r => r.kind === k);
  const B = by('booking'), TB = by('trbooking'), W = by('waitlist'), H = by('history'), V = by('voucher');
  const today = romeDate(), weekly = kind === 'weekly', since = Date.now() - (weekly ? 7 : 1) * 864e5;
  const fresh = [...B, ...TB, ...V].filter(r => Date.parse(r.created_at) >= since);
  const wait = B.filter(r => r.data.status === 'wait'), dep = wait.reduce((a, r) => a + ((C[r.data.c] || {}).dep || 0), 0);
  const up = [];
  for (const id of Object.keys(C)) (C[id].s || []).forEach((x, i) => { if (x[0] >= today) up.push([x[0], dShort(x[0]), esc(C[id].short || C[id].name), B.filter(r => r.data.c === id && r.data.i === i).length + '/' + x[2]]); });
  TS.filter(x => x.date >= today).forEach(x => up.push([x.date, dShort(x.date), 'Allenamento ' + esc(x.disc), TB.filter(r => r.data.slot === x.id).length + '/' + x.cap]));
  up.sort((a, b) => a[0].localeCompare(b[0]));
  const freshRows = fresh.map(r => { const b = r.data, c = C[b.c] || {};
    if (r.kind === 'booking') { const x = (c.s || [])[b.i] || []; return [esc((b.nome || '') + ' ' + (b.cognome || '')), esc(c.short || c.name || ''), x[0] ? dShort(x[0]) : '', STATO[b.status] || '']; }
    if (r.kind === 'trbooking') { const x = TS.find(z => z.id === b.slot) || {}; return [esc((b.nome || '') + ' ' + (b.cognome || '')), 'Allenamento ' + esc(x.disc || b.disc || ''), x.date ? dShort(x.date) : '', 'Prenotato']; }
    return [esc((b.dest || '') + ' ' + (b.destCog || '')), 'Buono regalo · ' + esc(c.short || ({ 'soc-ord': 'socio ordinario', 'soc-freq': 'socio frequentatore', 'soc-donna': 'socio ordinario donne' })[b.c] || (b.c || '').replace('soc-', 'socio ')), '', b.status === 'ok' ? 'Emesso' : 'Da emettere']; });
  // file per Excel (separatore ;) senza codici fiscali
  const q = v => { v = String(v == null ? '' : v); return /[;"\n\r]/.test(v) ? '"' + v.replace(/"/g, '""') + '"' : v; };
  const rows = [['Tipo', 'Codice', 'Corso o turno', 'Data', 'Orario', 'Nome', 'Cognome', 'Telefono', 'Email', 'Stato', 'Pagamento', 'Noleggio arma', 'Tessera', 'Disciplina', 'Creato il']];
  const when = r => r.created_at ? new Date(r.created_at).toLocaleString('it-IT', { timeZone: 'Europe/Rome' }) : '';
  B.forEach(r => { const b = r.data, c = C[b.c]; if (!c || !(c.s || [])[b.i]) return; const x = c.s[b.i];
    rows.push(['Corso', b.code, c.name, x[0], x[1], b.nome, b.cognome, b.tel, b.email || '', STATO[b.status] || b.status || '', b.pay === 'cash' ? 'Contanti' : b.pay === 'gift' ? 'Buono regalo' : 'Bonifico', b.rent ? b.rent.name + ' (' + eur(b.rent.price) + ')' : '', '', '', when(r)]); });
  TB.forEach(r => { const b = r.data, x = TS.find(z => z.id === b.slot); if (!x) return; rows.push(['Allenamento', b.code, 'Allenamento ' + (x.disc || ''), x.date, x.time, b.nome, b.cognome, b.tel, b.email || '', 'Prenotato', '', '', b.card || '', b.disc || '', when(r)]); });
  W.forEach(r => { const w = r.data, c = C[w.c]; if (!c || !(c.s || [])[w.i]) return; const x = c.s[w.i]; rows.push(['Lista d’attesa', '', c.name, x[0], x[1], w.nome, w.cognome, w.tel, w.email || '', 'In lista d’attesa', '', '', '', '', when(r)]); });
  V.forEach(r => { const g = r.data, c = C[g.c]; rows.push(['Buono regalo', g.code, c ? c.name : (g.c || ''), g.exp ? new Date(g.exp).toISOString().slice(0, 10) : '', '', g.dest || '', g.destCog || '', g.tel || '', g.email || '', g.used ? 'Usato' : g.status === 'ok' ? 'Emesso' : 'Da emettere', g.pay === 'cash' ? 'Contanti' : g.pay || '', '', '', '', when(r)]); });
  H.forEach(r => { const h = r.data, c = C[h.course]; rows.push(['Storico allievi', '', c ? c.name : (h.course || ''), h.date || '', '', h.nome, h.cognome, '', '', ESITO[h.esito] || h.esito || '', h.src === 'manuale' ? 'Inserito a mano' : h.src === 'approvata' ? 'Approvato dalla segreteria' : '', '', '', '', when(r)]); });
  const csv = '﻿' + rows.map(l => l.map(q).join(';')).join('\r\n');
  const name = 'porta-neola-backup-' + today + '.csv';
  const html = wrap(weekly ? 'Riepilogo della settimana' : 'Riepilogo di oggi',
    'In allegato trovi <b>' + name + '</b>: la copia di iscrizioni, prenotazioni, liste d’attesa, buoni regalo e storico allievi, senza codici fiscali. Si apre con Excel: conservala come backup.',
    box([[weekly ? 'Nuove negli ultimi 7 giorni' : 'Nuove nelle ultime 24 ore', String(fresh.length)], ['Acconti in attesa', wait.length + (wait.length ? ' · ' + eur(dep) : '')], ['Iscritti ai corsi in totale', String(B.length)], ['Prenotazioni allenamenti', String(TB.length)], ['Allievi nello storico', String(H.length)]]) +
    (freshRows.length ? '<div style="font-weight:bold;margin:0 0 8px">' + (weekly ? 'Novità della settimana' : 'Novità di oggi') + '</div>' + table(['Nome', 'Cosa', 'Data', 'Stato'], freshRows.slice(0, 40)) : '') +
    '<div style="font-weight:bold;margin:0 0 8px">Prossime date</div>' + (up.length ? table(['Data', 'Corso o turno', 'Posti'], up.slice(0, 14).map(r => r.slice(1))) : '<p style="font-size:14px;color:#55627A">Nessuna data in programma.</p>'),
    'Email automatica per lo staff dal sito Porta Neola. Per cambiarla: Area staff → Contenuti → Notifiche email.');
  return { subject: (weekly ? 'Riepilogo settimanale' : 'Riepilogo giornaliero') + ' · ' + dShort(today), html, attachments: [{ filename: name, content: b64(csv), type: 'text/csv; charset=UTF-8' }] };
}
async function sendSummary(env, kind) {
  const d = await rpc('cron_dump', { p_secret: env.MAIL_CRON_SECRET });
  const to = d && d.ns && d.ns.to;
  if (!to) return { skipped: 'nessun destinatario' };
  const m = summaryMail(d, kind || (d.ns.sum === 'weekly' ? 'weekly' : 'daily'));
  return { id: await send(env, to, m.subject, m.html, null, m.attachments), to };
}

async function staffMe(request) {
  const token = (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
  return token ? rpc('whoami', {}, token) : null;
}

export async function onRequestPost({ request, env }) {
  if (!env.RESEND_API_KEY) return json({ error: 'Email non ancora configurate (manca RESEND_API_KEY)' }, 503);
  let b;
  try { b = await request.json(); } catch { return json({ error: 'Richiesta non valida' }, 400); }
  try {
    if (b.cron) {
      if (!env.MAIL_CRON_SECRET || b.cron !== env.MAIL_CRON_SECRET) return json({ error: 'Non autorizzato' }, 401);
      if (b.summary) return json({ ok: true, ...(await sendSummary(env, b.summary === 'weekly' ? 'weekly' : 'daily')) });
      let sent = 0;
      for (const it of (b.items || []).slice(0, 90)) {
        if (!it.b || !it.c || !it.c.s || !it.c.s[it.b.i]) continue;
        const m = reminderMail(it.b, it.c, it.id, it.tok);
        try { await send(env, it.b.email, m.subject, m.html); sent++; } catch (e) { /* continua con gli altri */ }
        try { const t0 = times(it.c, it.c.s[it.b.i])[0]; await pushTo(env, 'code', it.b.code, { title: 'Domani hai il corso', body: (it.c.short || it.c.name || 'Corso') + ' alle ' + t0.sh + ' al Porta Neola. Ricordati il porto d’armi!', url: '/', tag: 'rem-' + it.b.code }); } catch (e) { /* facoltativo */ }
      }
      return json({ ok: true, sent });
    }
    if (b.cancelled) {
      const r = await rpc('cancel_claim', { p_id: String(b.cancelled) });
      if (!r || !r.b) return json({ ok: true, skipped: true });
      let sent = 0;
      for (const m of cancelMails(r)) { if (!m.to) continue; try { await send(env, m.to, m.subject, m.html); sent++; } catch (e) { /* continua */ } }
      try { await pushTo(env, 'staff', null, { title: 'Disdetta · ' + (r.b.courseName || ''), body: (r.b.nome || '') + ' ' + (r.b.cognome || '') + ' ha liberato il posto' + (r.b.date ? ' del ' + dLong(r.b.date) : ''), url: '/staff.html#staff', tag: 'canc-' + b.cancelled, icon: '/icons/staff-192.png' }); } catch (e) { /* facoltativo */ }
      return json({ ok: true, sent });
    }
    if (b.gift) {
      const r = await rpc('gift_customer', { p_id: String(b.gift) });
      if (!r || !r.g) return json({ ok: true, skipped: true });
      const m = giftMail(r);
      return json({ ok: true, id: await send(env, r.g.email, m.subject, m.html) });
    }
    if (b.confirm) {
      const r = await rpc('mail_customer', { p_id: String(b.confirm) });
      if (!r || !r.c || !r.c.s || !r.c.s[r.b.i]) return json({ ok: true, skipped: true });
      const m = confirmMail(r.b, r.c, r.id, r.tok);
      return json({ ok: true, id: await send(env, r.b.email, m.subject, m.html) });
    }
    if (b.staff || b.test || b.summaryNow || b.waitNotify) {
      const me = await staffMe(request);
      if (!me) return json({ error: 'Serve l’accesso allo staff' }, 401);
      if (b.summaryNow) return json({ ok: true, ...(await sendSummary(env)) });
      if (b.waitNotify) {
        const token = (request.headers.get('authorization') || '').replace(/^Bearer\s+/i, '');
        const cid = String(b.waitNotify.c || ''), i = parseInt(b.waitNotify.i, 10);
        if (!/^[\w-]{1,60}$/.test(cid) || !(i >= 0)) return json({ error: 'Richiesta non valida' }, 400);
        const h = { apikey: SB_KEY, authorization: 'Bearer ' + token };
        const [wr, cr] = await Promise.all([
          fetch(`${SB_URL}/rest/v1/records?select=data&kind=eq.waitlist&data->>c=eq.${encodeURIComponent(cid)}&data->>i=eq.${i}&order=created_at`, { headers: h }),
          fetch(`${SB_URL}/rest/v1/content?select=data&key=eq.courses`, { headers: h })]);
        if (!wr.ok || !cr.ok) return json({ error: 'Lettura non riuscita' }, 502);
        const ws = (await wr.json()).map(x => x.data).filter(w => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(w.email || ''));
        const c = (((await cr.json())[0] || {}).data || {})[cid];
        if (!c || !c.s || !c.s[i]) return json({ error: 'Data non trovata' }, 404);
        let sent = 0;
        for (const w of ws.slice(0, 30)) { const m = waitMail(w, c.name, dLong(c.s[i][0]), cid); try { await send(env, m.to, m.subject, m.html); sent++; } catch (e) { /* continua */ } }
        return json({ ok: true, sent, total: ws.length });
      }
      if (b.test) {
        const id = await send(env, me.email, 'Email di prova dal sito', staffTextMail('Ciao ' + me.name + ',\nse leggi questa email, l’invio dal sito Porta Neola funziona. ✅'));
        return json({ ok: true, id });
      }
      const to = String(b.to || '').trim();
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(to)) return json({ error: 'Indirizzo email non valido' }, 400);
      const att = (Array.isArray(b.attachments) ? b.attachments : []).slice(0, 3)
        .filter(a => a && typeof a.content === 'string' && a.content.length < 6000000 && /^[\w.\- ]{1,80}\.pdf$/i.test(String(a.filename || '')))
        .map(a => ({ filename: String(a.filename), content: a.content }));
      return json({ ok: true, id: await send(env, to, b.subject, staffTextMail(String(b.text || '').slice(0, 8000)), null, att) });
    }
    if (!b.id || typeof b.id !== 'string') return json({ error: 'Manca il riferimento' }, 400);
    const to = await rpc('mail_claim', { p_id: b.id });
    if (!to) return json({ ok: true, skipped: true });
    try { await pushTo(env, 'staff', null, { title: String(b.subject || 'Novità dal sito').slice(0, 80), body: 'Apri l’area staff per i dettagli', url: '/staff.html#staff', tag: 'st-' + b.id, icon: '/icons/staff-192.png' }); } catch (e) { /* facoltativo */ }
    return json({ ok: true, id: await send(env, to, b.subject, b.html) });
  } catch (e) {
    return json({ error: String(e.message || e) }, 502);
  }
}
