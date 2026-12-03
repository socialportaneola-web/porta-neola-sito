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
