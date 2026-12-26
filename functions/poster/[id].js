// Locandina di un evento come immagine vera (per Google e per le anteprime dei link).
// Legge l'evento dai contenuti pubblici del sito: /poster/<id evento>
const SB_URL = 'https://exumwpbdamnlakgjzlhv.supabase.co';
const SB_KEY = 'sb_publishable_WyuctP1-Vq4AXVbwU0U0zw_Um54c2Je'; // chiave pubblica (la stessa del sito)

export async function onRequestGet({ params }) {
  const id = String(params.id || '').replace(/\.(jpe?g|png|webp)$/i, '');
  const r = await fetch(SB_URL + '/rest/v1/content?key=eq.events&select=data', { headers: { apikey: SB_KEY, Authorization: 'Bearer ' + SB_KEY } });
  if (!r.ok) return new Response('Non disponibile', { status: 502 });
  const rows = await r.json();
  const ev = ((rows[0] && rows[0].data) || []).find(e => e.id === id);
  const m = ev && /^data:(image\/[a-z+]+);base64,(.+)$/.exec(ev.poster || '');
  if (!m) return new Response('Locandina non trovata', { status: 404 });
  const bin = Uint8Array.from(atob(m[2]), c => c.charCodeAt(0));
  return new Response(bin, { headers: { 'Content-Type': m[1], 'Cache-Control': 'public, max-age=3600' } });
}
