"""Regenera los archivos de nombres de aves de la carpeta datos/ a partir de la taxonomía pública de eBird.

El juego no llama a eBird: usa estos archivos. Conviene correr este script una vez al año,
cuando eBird publica su taxonomía nueva (normalmente en octubre).

Uso, desde la carpeta revela-el-ave:
    python herramientas/generar-nombres.py

Las variantes por país de eBird solo tienen nombre propio para algunas aves y, para el resto,
eBird devuelve el nombre en inglés. En esos casos el juego usa el nombre de «Español».
"""
import csv, io, json, os, urllib.request

LOCALES = ['es_AR', 'es_BO', 'es_CL', 'es_CR', 'es_CU', 'es_DO', 'es_EC', 'es_HN', 'es_MX',
           'es_PA', 'es_PE', 'es_PR', 'es_PY', 'es_UY', 'es_VE']
URL = 'https://api.ebird.org/v2/ref/taxonomy/ebird?fmt=csv&cat=species&locale='
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'datos')
HDR = '/* Taxonomía de eBird (Clements), generada desde api.ebird.org/v2/ref/taxonomy/ebird. No editar a mano. */\n'


def load(loc):
    with urllib.request.urlopen(URL + loc, timeout=120) as r:
        return list(csv.DictReader(io.StringIO(r.read().decode('utf-8'))))


def write(name, text):
    with open(os.path.join(OUT, name), 'w', encoding='utf-8') as f:
        f.write(HDR + text)


def main():
    os.makedirs(OUT, exist_ok=True)
    base = [r for r in load('es') if r.get('EXTINCT', '').strip().lower() not in ('true', '1')]
    sci = [r['SCIENTIFIC_NAME'] for r in base]
    fams = sorted({r['FAMILY_SCI_NAME'] for r in base})
    ords = sorted({r['ORDER'] for r in base})
    fi = {f: i for i, f in enumerate(fams)}
    oi = {o: i for i, o in enumerate(ords)}
    sp = ';'.join(f"{r['SCIENTIFIC_NAME']},{fi[r['FAMILY_SCI_NAME']]},{oi[r['ORDER']]}" for r in base)
    write('taxonomia.js', 'window.AVES_TAX=' + json.dumps({'fam': fams, 'ord': ords, 'sp': sp}, ensure_ascii=False, separators=(',', ':')) + ';\n')
    es = {r['SCIENTIFIC_NAME']: r['COMMON_NAME'] for r in base}
    write('nombres-es.js', 'window.AVES_NOMBRES=window.AVES_NOMBRES||{};AVES_NOMBRES.es=' + json.dumps('|'.join(es[s] for s in sci), ensure_ascii=False) + ';\n')
    en = {r['SCIENTIFIC_NAME']: r['COMMON_NAME'] for r in load('en')}
    for loc in LOCALES:
        m = {r['SCIENTIFIC_NAME']: r['COMMON_NAME'] for r in load(loc)}
        diff = {i: m[s] for i, s in enumerate(sci) if m.get(s) and m[s] != es[s] and m[s] != en.get(s)}
        write(f'nombres-{loc}.js', f'window.AVES_NOMBRES=window.AVES_NOMBRES||{{}};AVES_NOMBRES.{loc}=' + json.dumps(diff, ensure_ascii=False, separators=(',', ':')) + ';\n')
        print(loc, len(diff), 'nombres propios')
    print(len(sci), 'especies,', len(fams), 'familias')
    embed()


def embed():
    """Copia la taxonomía y los nombres en «Español» dentro de index.html, para que el juego
    funcione aunque se suba o se comparta solo ese archivo."""
    page = os.path.join(OUT, '..', 'index.html')
    start = '<script id="datos-aves">/* INICIO DATOS: generado por herramientas/generar-nombres.py */\n'
    end = '\n/* FIN DATOS */</script>\n'
    data = ''.join(open(os.path.join(OUT, f), encoding='utf-8').read() for f in ('taxonomia.js', 'nombres-es.js'))
    if '</' in data:
        raise SystemExit('Los datos contienen "</" y romperían la página; revisar.')
    h = open(page, encoding='utf-8').read()
    a = h.index(start)
    b = h.index(end, a) + len(end)
    with open(page, 'w', encoding='utf-8') as f:
        f.write(h[:a] + start + data + end + h[b:])
    print('Datos actualizados dentro de index.html')


if __name__ == '__main__':
    main()
