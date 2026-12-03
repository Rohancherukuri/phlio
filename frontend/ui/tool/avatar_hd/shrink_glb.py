"""Recompresses the images inside Phlio avatar GLBs (in place).

    python tool/avatar_hd/shrink_glb.py assets/avatar_hd

* opaque greyscale sheets (clothes, shoes, hats): 1024 px greyscale JPEG
* the skin sheet: 2048 px colour JPEG
* cut-outs (hair, brows, lashes, eyes): palette PNG with alpha, hair 768 px

Only Pillow is needed. Geometry and everything else is copied unchanged.
"""
import io, json, os, struct, sys

from PIL import Image


def read_glb(path):
    data = open(path, 'rb').read()
    magic, version, length = struct.unpack_from('<III', data, 0)
    assert magic == 0x46546C67, path
    off, js, binc = 12, None, b''
    while off < length:
        clen, ctype = struct.unpack_from('<II', data, off)
        chunk = data[off + 8: off + 8 + clen]
        if ctype == 0x4E4F534A:
            js = json.loads(chunk.decode('utf-8'))
        elif ctype == 0x004E4942:
            binc = chunk
        off += 8 + clen
    return js, binc


def write_glb(path, js, binc):
    j = json.dumps(js, separators=(',', ':')).encode('utf-8')
    j += b' ' * (-len(j) % 4)
    binc += b'\0' * (-len(binc) % 4)
    total = 12 + 8 + len(j) + 8 + len(binc)
    with open(path, 'wb') as f:
        f.write(struct.pack('<III', 0x46546C67, 2, total))
        f.write(struct.pack('<II', len(j), 0x4E4F534A) + j)
        f.write(struct.pack('<II', len(binc), 0x004E4942) + binc)


def recode(raw, name, kind):
    im = Image.open(io.BytesIO(raw))
    im.load()
    if kind == 'skin':
        im = im.convert('RGB')
        if max(im.size) > 2048:
            im = im.resize((2048, 2048), Image.LANCZOS)
        out = io.BytesIO()
        im.save(out, 'JPEG', quality=84, optimize=True, progressive=False)
        return out.getvalue(), 'image/jpeg'
    has_alpha = im.mode in ('RGBA', 'LA', 'P') and 'A' in im.convert('RGBA').getbands()
    rgba = im.convert('RGBA')
    alpha_used = has_alpha and rgba.getchannel('A').getextrema()[0] < 250
    if not alpha_used:
        g = im.convert('L') if kind == 'grey' else im.convert('RGB')
        if max(g.size) > 1024:
            g = g.resize((1024, 1024), Image.LANCZOS)
        out = io.BytesIO()
        g.save(out, 'JPEG', quality=80, optimize=True)
        return out.getvalue(), 'image/jpeg'
    size = 768 if kind == 'hair' else min(512, max(rgba.size))
    if max(rgba.size) > size:
        rgba = rgba.resize((size, size), Image.LANCZOS)
    q = rgba.quantize(colors=96 if kind != 'eye' else 192, method=Image.FASTOCTREE)
    out = io.BytesIO()
    q.save(out, 'PNG', optimize=True)
    return out.getvalue(), 'image/png'


def kind_of(fname, material):
    if material == 'skin':
        return 'skin'
    if fname.startswith('hair_'):
        return 'hair'
    if fname.startswith('eyes_'):
        return 'eye'
    if material in ('cloth', 'pants', 'shoe', 'hat'):
        return 'grey'
    return 'other'


def shrink(path):
    js, binc = read_glb(path)
    if not js.get('images'):
        return 0, 0
    fname = os.path.basename(path)
    img_mat = {}
    for m in js.get('materials', []):
        t = m.get('pbrMetallicRoughness', {}).get('baseColorTexture')
        if t is not None:
            img_mat[js['textures'][t['index']]['source']] = m.get('name', '').split('.')[0]
    views = js['bufferViews']
    blobs = []
    for i, v in enumerate(views):
        blobs.append(binc[v.get('byteOffset', 0): v.get('byteOffset', 0) + v['byteLength']])
    for i, im in enumerate(js['images']):
        if 'bufferView' not in im:
            continue
        raw, mime = recode(blobs[im['bufferView']], fname, kind_of(fname, img_mat.get(i, '')))
        blobs[im['bufferView']] = raw
        im['mimeType'] = mime
    out = b''
    for v, b in zip(views, blobs):
        out += b'\0' * (-len(out) % 4)
        v['byteOffset'] = len(out)
        v['byteLength'] = len(b)
        out += b
    js['buffers'][0]['byteLength'] = len(out) + (-len(out) % 4)
    before = os.path.getsize(path)
    write_glb(path, js, out)
    return before, os.path.getsize(path)


if __name__ == '__main__':
    # Folders or single .glb files. Run once per fresh export (images
    # already shrunk would only be recompressed again).
    tb = ta = 0
    paths = []
    for root in sys.argv[1:]:
        if root.endswith('.glb'):
            paths.append(root)
        for d, _, files in os.walk(root):
            paths += [os.path.join(d, f) for f in sorted(files) if f.endswith('.glb')]
    for p in paths:
        b, a = shrink(p)
        tb += b
        ta += a
    print(f'{tb / 1e6:.1f} MB -> {ta / 1e6:.1f} MB')
