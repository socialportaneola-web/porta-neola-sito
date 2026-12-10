# Sito A.S.D. Porta Neola

Sito del Campo di Tiro Porta Neola e dell'accademia Zero Alibi.

- `index.html`: il sito (versione di prova, non indicizzata dai motori di ricerca).
- `robots.txt`: blocca l'indicizzazione durante il mese di prova.

Fase di prova: pubblicato su Cloudflare Pages a un indirizzo `*.pages.dev`, in parallelo al sito attuale su Jimdo.

## Database (Supabase, progetto `porta-neola`, Francoforte)

- `supabase/schema.sql`: tabelle, regole di sicurezza (RLS) e funzioni pubbliche. Si incolla nel SQL Editor; si può rieseguire.
- Il sito usa solo la chiave **publishable** (pubblica). La chiave secret/service_role non va mai nel codice.
- Il database si attiva solo su `*.pages.dev` e `aspnroma.com`; nell'anteprima su claude.ai il sito resta in modalità dimostrativa.
- `.github/workflows/keepalive.yml`: un ping al giorno perché il piano gratuito non metta in pausa il progetto.

## Web app (PWA)

- `build.py`: genera `index.html` (sito) e `staff.html` (app staff) dal prototipo, con i tag per l'installazione.
- `manifest.webmanifest` / `staff.webmanifest`: nome, colori e icone delle due app ("Porta Neola" e "PN Staff").
- `sw.js`: rende il sito installabile; le pagine si scaricano sempre fresche, la copia salvata serve solo senza rete.
- `icons/`: icone generate dal logo del club.

## Email (Resend)

- `functions/api/mail.js`: funzione Cloudflare che invia le email con Resend. Variabili su Cloudflare: `RESEND_API_KEY` (segreta), `MAIL_FROM`, `MAIL_TEST_TO` (durante la prova tutte le email vanno solo lì).
- Le notifiche allo staff partono solo per iscrizioni/prenotazioni/richieste appena create (funzione `mail_claim` nel database), una volta sola e agli indirizzi salvati in Area staff → Contenuti → Notifiche.

### Invio dalla Gmail del club (soluzione ponte fino al lancio)
Finché aspnroma.com è su Jimdo non si possono aggiungere i record DNS che servono a Resend. Nel frattempo, se su Cloudflare ci sono `GMAIL_USER` e `GMAIL_APP_PASSWORD` (password per le app di Google), le email partono via SMTP da quella Gmail. Al lancio: dominio su Cloudflare, verifica su Resend, si tolgono le due variabili.

## Notifiche sul telefono (push)
- SQL: `supabase/push.sql` (tabella `push_subs` + funzioni). Contatore installazioni: `supabase/stats.sql`.
- Chiavi: area staff → Contenuti → App → “Crea le chiavi”, poi su Cloudflare `VAPID_PUBLIC_KEY` (Text) e `VAPID_PRIVATE_KEY` (Secret) e nuovo deploy.
- Invio: `lib/webpush.js` (WebCrypto, aes128gcm + VAPID). `functions/api/push.js` per prova e notifiche ai clienti; `functions/api/mail.js` aggiunge la notifica allo staff per ogni nuova iscrizione e il promemoria del giorno prima al cliente.
