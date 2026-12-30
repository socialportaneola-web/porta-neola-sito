"""Genera index.html e staff.html dal file del prototipo (publish.html).
Uso: python3 build.py /percorso/publish.html"""
import sys
src = open(sys.argv[1], encoding='utf-8').read()
assert src.count('<head>') == 1
def page(manifest, theme, apple, title):
    robots = '<meta name="robots" content="noindex, nofollow">\n' if manifest.startswith('staff') else ''
    if manifest.startswith('staff'):
        robots += '<script>if(!location.hash||location.hash==="#"||location.hash==="#top")history.replaceState(null,"",location.pathname+location.search+"#staff")</script>\n'
    tags = ('<head>\n' + robots +
            f'<link rel="manifest" href="/{manifest}">\n<meta name="theme-color" content="{theme}">\n'
            f'<link rel="icon" type="image/png" sizes="32x32" href="/icons/favicon-32.png">\n'
            f'<link rel="apple-touch-icon" href="/icons/{apple}.png">\n'
            '<meta name="mobile-web-app-capable" content="yes">\n<meta name="apple-mobile-web-app-capable" content="yes">\n'
            f'<meta name="apple-mobile-web-app-title" content="{title}">\n<meta name="apple-mobile-web-app-status-bar-style" content="default">\n'
            "<script>if('serviceWorker' in navigator)addEventListener('load',function(){navigator.serviceWorker.register('/sw.js').catch(function(){})})</script>")
    out = src.replace('<head>', tags, 1)
    snip = open('install.snippet.html', encoding='utf-8').read().replace('__STAFF__', 'true' if manifest.startswith('staff') else 'false')
    i = out.rindex('</body>')
    return out[:i] + snip + out[i:]
open('index.html', 'w', encoding='utf-8').write(page('manifest.webmanifest', '#ffffff', 'apple-touch-icon', 'Porta Neola'))
open('staff.html', 'w', encoding='utf-8').write(page('staff.webmanifest', '#0B1628', 'staff-apple-touch-icon', 'PN Staff'))
import routes
print(len(routes.build(sys.argv[1])), 'indirizzi')
print('ok')
