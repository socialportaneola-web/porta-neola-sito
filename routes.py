"""Pagine con indirizzo vero (aspnroma.com/corsi ...): una copia di index.html per ognuna,
con titolo, descrizione e indirizzo canonico propri. Le richiama build.py."""
import json, os, re, subprocess, html

SITE = 'https://www.aspnroma.com'
# slug, id della sottopagina, titolo per Google, descrizione
PAGES = [
  ('corsi', 'pg-corsi', 'Corsi di tiro a Roma: pistola, carabina e tiro dinamico | Porta Neola',
   'Corsi di tiro al poligono Porta Neola di Roma Est con istruttori federali: basico e avanzato pistola, carabina tattica, Livello Bronzo FITDS. Da €70, iscrizione online.'),
  ('il-campo', 'il-campo', 'Il campo: 35 linee di tiro a Roma Est | Poligono Porta Neola',
   '35 linee di tiro immerse negli ulivi a San Vittorino, Roma Est: pistola a 25 e 30 m, carabina da 50 a 200 m, piazzole per il tiro dinamico e area per aria compressa.'),
  ('eventi', 'pg-eventi', 'Eventi e gare IDPA a Roma | Poligono Porta Neola',
   'Gare IDPA, eventi e giornate aperte al poligono Porta Neola di Roma Est. Calendario aggiornato e iscrizioni.'),
  ('allenamenti', 'pg-allenamenti', 'Allenamenti IPSC e IDPA a Roma | Poligono Porta Neola',
   'Allenamenti di tiro dinamico IPSC e IDPA al poligono Porta Neola di Roma Est: turni, orari e prenotazione online.'),
  ('club', 'pg-club', 'Il club A.S.D. Porta Neola | Poligono di tiro a Roma Est',
   'A.S.D. Porta Neola, poligono di tiro a Roma Est affiliato FITDS: la storia del club, lo staff e gli istruttori federali.'),
  ('diventa-socio', 'pg-soci', 'Diventa socio | Poligono di tiro Porta Neola, Roma',
   'Come diventare socio del poligono Porta Neola a Roma Est: quote, documenti da portare e vantaggi per i soci.'),
  ('prima-volta', 'pg-primavolta', 'Prima volta al poligono: cosa sapere | Porta Neola',
   'Prima volta al poligono di tiro? Cosa portare, come funziona l’ingresso, le regole di sicurezza e i corsi per iniziare al Porta Neola di Roma Est.'),
  ('orari-e-contatti', 'pg-contatti', 'Orari e come arrivare | Poligono Porta Neola, Roma Est',
   'Orari del poligono Porta Neola a San Vittorino, Roma Est, a 5 minuti dall’uscita Tivoli della A24. Indicazioni, telefono 351 856 3614 e WhatsApp.'),
  ('faq', 'faq', 'Domande frequenti sul poligono di tiro | Porta Neola',
   'Risposte alle domande più frequenti sul poligono Porta Neola: porto d’armi, corsi, noleggio armi, ingresso ospiti, gare e iscrizione al club.'),
  ('zero-alibi', 'zero-alibi', 'Zero Alibi · Accademia di tiro a Roma | Porta Neola',
   'Zero Alibi è l’accademia di tiro del poligono Porta Neola: un percorso di formazione dal corso basico alle gare, con istruttori federali.'),
  ('buono-regalo', 'regala', 'Buono regalo corso di tiro | Porta Neola',
   'Regala un corso di tiro o l’iscrizione al poligono Porta Neola di Roma Est: buono regalo valido 12 mesi.'),
  ('porto-d-armi', 'porto-armi', 'Porto d’armi uso sportivo: come ottenerlo | Porta Neola',
   'Come ottenere il porto d’armi per uso sportivo: documenti, certificati medici, maneggio armi, costi e tempi, passo dopo passo.'),
  ('armi-e-norme', 'armi-norme', 'Armi e norme: detenzione, trasporto e regole del poligono | Porta Neola',
   'Detenzione e trasporto delle armi, regolamento del poligono e norme di legge spiegate in modo semplice dal poligono Porta Neola.'),
  ('note-legali', 'note-legali', 'Note legali, privacy e cookie | Porta Neola',
   'Note legali, informativa privacy e cookie del sito di A.S.D. Porta Neola.'),
]

def courses(src):
    """Legge i corsi di esempio dal file del sito (stessi id usati dal database)."""
    js = r"""const s=require('fs').readFileSync(process.argv[1],'utf8');const i=s.indexOf('var C={');let j=i+6,d=0;
for(;j<s.length;j++){const c=s[j];if(c=='{')d++;else if(c=='}'){d--;if(d==0)break}}
const C=eval('('+s.slice(i+6,j+1)+')');console.log(JSON.stringify(Object.keys(C).map(k=>({id:k,name:C[k].name,desc:C[k].desc,price:C[k].price,visible:C[k].visible}))))"""
    out = subprocess.run(['node', '-e', js, src], capture_output=True, text=True, check=True).stdout
    return json.loads(out)

def attr(t): return html.escape(t, quote=True)

def head(doc, title, desc, url):
    doc = re.sub(r'<title>.*?</title>', '<title>' + html.escape(title) + '</title>', doc, count=1)
    doc = re.sub(r'<meta name="description" content="[^"]*">', '<meta name="description" content="' + attr(desc) + '">', doc, count=1)
    doc = re.sub(r'<link rel="canonical" href="[^"]*">', '<link rel="canonical" href="' + url + '">\n<meta property="og:url" content="' + url + '">', doc, count=1)
    doc = re.sub(r'<meta property="og:title" content="[^"]*">', '<meta property="og:title" content="' + attr(title) + '">', doc, count=1)
    doc = re.sub(r'<meta property="og:description" content="[^"]*">', '<meta property="og:description" content="' + attr(desc) + '">', doc, count=1)
    return doc

def build(src, index_path='index.html'):
    base = open(index_path, encoding='utf-8').read()
    if 'og:url' not in base:
        base = base.replace('<link rel="canonical" href="https://www.aspnroma.com/">', '<link rel="canonical" href="https://www.aspnroma.com/">\n<meta property="og:url" content="https://www.aspnroma.com/">', 1)
    for slug, pid, title, desc in PAGES:  # titolo per Google anche quando si naviga dentro il sito
        base, n = re.subn(r'(<div id="' + re.escape(pid) + r'" class="[^"]*\bsubpage\b[^"]*")', r'\1 data-seo="' + attr(title) + '"', base, count=1)
        assert n == 1, pid
    open(index_path, 'w', encoding='utf-8').write(base)
    urls = [SITE + '/']
    os.makedirs('corsi', exist_ok=True)
    for slug, pid, title, desc in PAGES:
        doc = head(base, title, desc, SITE + '/' + slug)
        # la pagina giusta è già visibile prima che parta lo script
        doc = doc.replace('<main id="top">', '<main id="top" hidden>', 1)
        doc, n = re.subn(r'(<div id="' + re.escape(pid) + r'" class="[^"]*\bsubpage\b[^"]*"[^>]*?) hidden>', r'\1>', doc, count=1)
        assert n == 1, pid
        open(slug + '.html', 'w', encoding='utf-8').write(doc)
        if slug != 'note-legali': urls.append(SITE + '/' + slug)
    for c in courses(src):
        if not c['visible']: continue
        title = c['name'] + ' a Roma | Porta Neola'
        d = (c['desc'] or '').strip()
        if len(d) < 60: d = c['name'] + ' al poligono Porta Neola di Roma Est con istruttori federali.'
        if len(d) > 150: d = d[:147].rsplit(' ', 1)[0] + '…'
        if c['price']: d += ' Da €' + str(c['price']) + ', iscrizione online.'
        open(os.path.join('corsi', c['id'] + '.html'), 'w', encoding='utf-8').write(head(base, title, d, SITE + '/corsi/' + c['id']))
        urls.append(SITE + '/corsi/' + c['id'])
    sm = ['<?xml version="1.0" encoding="UTF-8"?>', '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">']
    sm += ['  <url><loc>' + u + '</loc></url>' for u in urls]
    sm.append('</urlset>')
    open('sitemap.xml', 'w', encoding='utf-8').write('\n'.join(sm) + '\n')
    return urls
