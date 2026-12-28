#!/usr/bin/env python3
"""Downloads real terrain for Parapslop from IGN's open data (Licence Ouverte 2.0) into Maps/.
Usage: python3 tools/maps.py [--detail | --roads] [map id ...]     --detail only adds the sharp heights to maps that are already there, --roads only the roads and the backdrop photo. Needs curl and ImageMagick. Uses no account or key."""
import array, json, math, os, subprocess, sys, zlib
from concurrent.futures import ThreadPoolExecutor
HALF, FAR = 4800, 16000             # playable square and backdrop, metres from the centre
STEP, FSTEP, PHOTO = 4, 50, 8192
WMS = "https://data.geopf.fr/wms-r/wms?SERVICE=WMS&VERSION=1.3.0&REQUEST=GetMap&CRS=EPSG:2154&STYLES="

def l93(lon, lat):
    e, n, c, xs, ys = 0.0818191910428158, 0.7256077650532670, 11754255.4260960, 700000.0, 12655612.0498760
    p = math.radians(lat)
    iso = math.atanh(math.sin(p)) - e * math.atanh(e * math.sin(p))
    r, g = c * math.exp(-n * iso), n * math.radians(lon - 3)
    return xs + r * math.sin(g), ys - r * math.cos(g)

# centre and launch in Lambert 93, launch heading in degrees, field: rough position of the landing (the flattest open spot nearby is used)
MAPS = {
 "midi":    dict(name="Aiguille du Midi", place="Chamonix", centre=(1000700, 6541000), launch=(1001500, 6538482), look=70, field=l93(6.8765, 45.9310), reach=1000, day=2.2, cloud=4350),
 "surcou":  dict(name="Sur Cou", place="La Roche-sur-Foron", centre=(957200, 6553600), launch=(958794, 6552162), look=300, field=l93(6.3150, 46.0600), reach=2200, day=1.3, cloud=2350),
 "forclaz": dict(name="Col de la Forclaz", place="Lac d'Annecy", centre=(949900, 6529300), launch=(952026, 6528950), look=265, field=l93(6.2222, 45.7815), reach=500, day=1.2, cloud=2250),
 "plaine":  dict(name="Plaine Joux", place="Passy, Mont Blanc", centre=(988300, 6543600), launch=(989580, 6545717), look=175, field=l93(6.7000, 45.9235), reach=800, day=1.3, cloud=2900),
 # Two take-offs, as marked by the FFVL: Sud beside the tourist office, Nord ("la moquette") below the funicular
 "hilaire": dict(name="Saint-Hilaire", place="Chartreuse, Lumbin", centre=tuple(round(v / 100) * 100 for v in l93(5.8900, 45.3075)), launch=l93(5.89069, 45.31025), look=160, field=l93(5.90634, 45.30217), reach=150, day=1.2, cloud=2350,
                 starts=[("Sud", l93(5.89069, 45.31025), 160), ("Nord", l93(5.88780, 45.30680), 70)]),
}

def curl(url, out):
    if os.path.exists(out) and os.path.getsize(out) > 500: return       # kept from an earlier run
    for k in range(4):
        r = subprocess.run(["curl", "-sS", "-f", "-m", "150", "-o", out + ".part", url], capture_output=True, text=True)
        if r.returncode == 0 and os.path.getsize(out + ".part") > 500: os.replace(out + ".part", out); return
    sys.exit(f"download failed: {r.stderr} {url}")

def grid(layer, c, half, step, tmp, tag, cut=1):
    """Heights at (2*half/step+1)^2 points, row 0 in the north."""
    n = int(2 * half / step) + 1
    edges = [round(i * n / cut) for i in range(cut + 1)]
    out = array.array('f', bytes(4 * n * n))
    def part(ij):
        i, j = ij
        x0, x1, y0, y1 = edges[i], edges[i + 1], edges[j], edges[j + 1]
        w, h, f = x1 - x0, y1 - y0, f"{tmp}/{tag}{i}{j}.bil"
        X, Y = c[0] - half - step / 2, c[1] + half + step / 2
        curl(f"{WMS}&LAYERS={layer}&FORMAT=image/x-bil;bits=32&WIDTH={w}&HEIGHT={h}&BBOX={X + x0 * step},{Y - y1 * step},{X + x1 * step},{Y - y0 * step}", f)
        if os.path.getsize(f) != w * h * 4: sys.exit(f"incomplete download, delete it and run again: {f}")
        a = array.array('f'); a.frombytes(open(f, 'rb').read())
        for r in range(h): out[(y0 + r) * n + x0:(y0 + r) * n + x1] = a[r * w:(r + 1) * w]
    with ThreadPoolExecutor(3) as ex: list(ex.map(part, [(i, j) for i in range(cut) for j in range(cut)]))
    return out, n

def photo(c, half, px, cut, tmp, tag, out, q):
    s = px // cut; m = 2 * half / cut; names = []
    def part(ij):
        i, j = ij; f = f"{tmp}/{tag}_{j}_{i}.jpg"
        curl(f"{WMS}&LAYERS=ORTHOIMAGERY.ORTHOPHOTOS&FORMAT=image/jpeg&WIDTH={s}&HEIGHT={s}&BBOX={c[0] - half + i * m},{c[1] + half - (j + 1) * m},{c[0] - half + (i + 1) * m},{c[1] + half - j * m}", f)
        return f
    with ThreadPoolExecutor(3) as ex: names = list(ex.map(part, [(i, j) for j in range(cut) for i in range(cut)]))
    subprocess.run(["magick", "montage", *names, "-tile", f"{cut}x{cut}", "-geometry", "+0+0", "-quality", str(q), out], check=True)

def wfs(layer, c, half, tmp, extra="", cap=20000):
    got = []
    while len(got) < cap:
        q = f"BBOX(geometrie,{c[0]-half},{c[1]-half},{c[0]+half},{c[1]+half},'EPSG:2154'){extra}"
        f = f"{tmp}/{layer}{len(got)}.json"
        url = "https://data.geopf.fr/wfs/ows"
        for k in range(4):
            if os.path.exists(f) and os.path.getsize(f) > 50: break
            r = subprocess.run(["curl", "-sS", "-f", "-m", "120", "-G", url, "-o", f + ".part"] + sum((["--data-urlencode", x] for x in [
                "SERVICE=WFS", "VERSION=2.0.0", "REQUEST=GetFeature", "OUTPUTFORMAT=application/json", "SRSNAME=EPSG:2154",
                f"TYPENAMES=BDTOPO_V3:{layer}", "SORTBY=cleabs", f"CQL_FILTER={q}", "COUNT=5000", f"STARTINDEX={len(got)}"]), []))
            if r.returncode == 0: os.replace(f + ".part", f); break
        else: sys.exit(f"no {layer}")
        d = json.load(open(f))["features"]; got += d
        if len(d) < 5000: break
    return got

def smooth(a, n):
    out = array.array('f', a)
    for j in range(n):
        q = a[j*n:(j+1)*n]
        out[j*n+2:(j+1)*n-2] = array.array('f', [(p + t + 4 * (o + u) + 6 * m) / 16 for p, o, m, u, t in zip(q, q[1:], q[2:], q[3:], q[4:])])
    res = array.array('f', out)
    for j in range(2, n - 2):
        p, o, m, u, t = (out[(j+k)*n:(j+k+1)*n] for k in (-2, -1, 0, 1, 2))
        res[j*n:(j+1)*n] = array.array('f', [(P + T + 4 * (O + U) + 6 * M) / 16 for P, O, M, U, T in zip(p, o, m, u, t)])
    return res

def rings(g):
    return [g["coordinates"][0]] if g["type"] == "Polygon" else [p[0] for p in g["coordinates"]] if g["type"] == "MultiPolygon" else []
def lines(g):
    return [g["coordinates"]] if g["type"] == "LineString" else g["coordinates"] if g["type"] == "MultiLineString" else []

def simplify(p, eps):
    if len(p) < 3: return p
    a, b = p[0], p[-1]; dx, dy = b[0] - a[0], b[1] - a[1]; L = math.hypot(dx, dy); best, k = 0, 0
    for i in range(1, len(p) - 1):
        d = abs((p[i][0] - a[0]) * dy - (p[i][1] - a[1]) * dx) / L if L > 1e-6 else math.dist(p[i][:2], a[:2])
        if d > best: best, k = d, i
    return simplify(p[:k + 1], eps)[:-1] + simplify(p[k:], eps) if best > eps else [a, b]

def build(id):
    m = MAPS[id]; c = m["centre"]; out = f"Maps/{id}"; tmp = f"{os.environ.get('TMPDIR', '/tmp').rstrip('/')}/parapslop-{id}"
    os.makedirs(out, exist_ok=True); os.makedirs(tmp, exist_ok=True)
    HR, LIDAR = "ELEVATION.ELEVATIONGRIDCOVERAGE.HIGHRES", "IGNF_LIDAR-HD_%s_ELEVATION.ELEVATIONGRIDCOVERAGE.LAMB93"
    with ThreadPoolExecutor(4) as ex:
        jobs = dict(h=ex.submit(grid, HR, c, HALF, STEP, tmp, "h", 2), l=ex.submit(grid, LIDAR % "MNT", c, HALF, STEP, tmp, "l", 2), t=ex.submit(grid, LIDAR % "MNH", c, HALF, STEP, tmp, "t", 2),
                    f=ex.submit(grid, HR, c, FAR, FSTEP, tmp, "f"), g=ex.submit(grid, "ELEVATION.ELEVATIONGRIDCOVERAGE.SRTM3", c, FAR, FSTEP, tmp, "g"),
                    p=ex.submit(photo, c, HALF, PHOTO, 2, tmp, "p", f"{out}/photo.jpg", 84), 
                    b=ex.submit(wfs, "batiment", c, HALF, tmp), w=ex.submit(wfs, "surface_hydrographique", c, HALF, tmp),
                    k=ex.submit(wfs, "transport_par_cable", c, HALF, tmp), o=ex.submit(wfs, "detail_orographique", c, FAR, tmp, " AND toponyme IS NOT NULL AND nature IN ('Pic','Sommet','Col')"))
        r = {k: v.result() for k, v in jobs.items()}
    (h, n), (lid, _), (tall, _), (fh, fn), (gh, _) = r["h"], r["l"], r["t"], r["f"], r["g"]
    bad = lambda v: not (-50 < v < 5000)
    foreign = bytearray(fn * fn)
    for i, v in enumerate(fh):
        if bad(v): foreign[i] = 255; fh[i] = gh[i] if not bad(gh[i]) else 1000.0
    holes = 0
    for i, v in enumerate(h):
        if bad(v):                      # just over the border: take the coarse model
            holes += 1; x = (i % n) * STEP - HALF; y = (i // n) * STEP - HALF
            u, w = (x + FAR) / FSTEP, (y + FAR) / FSTEP; a, b = int(u), int(w); p, q = u - a, w - b
            h[i] = (fh[b*fn+a]*(1-p) + fh[b*fn+a+1]*p)*(1-q) + (fh[(b+1)*fn+a]*(1-p) + fh[(b+1)*fn+a+1]*p)*q
    can = bytearray(min(250, round(t * 5)) if 2 < t < 60 and a < 2150 else 0 for a, t in zip(h, tall))
    # The server repeats or skips rows of its own grid, which would show as steps on every slope.
    if any(map(bad, lid)): h = smooth(smooth(h, n), n)
    # LiDAR is far sharper: use it wherever it was flown.
    gaps = sum(map(bad, lid))
    h = array.array('f', (a if bad(b) else b for a, b in zip(h, lid)))
    # Lakes: only a big one becomes water (small ones are in the photo). Its level is height zero.
    lake = None
    for x in r["w"]:
        for ring in rings(x["geometry"]):
            A = abs(sum(a[0]*b[1] - b[0]*a[1] for a, b in zip(ring, ring[1:]))) / 2
            if A > 1.5e6 and "lac" in (x["properties"].get("nature") or "").lower().split() and (not lake or A > lake[0]): lake = (A, ring)
    base = min(h) - 6
    lakes = []
    if lake:
        zs = sorted(p[2] for p in lake[1] if len(p) > 2 and p[2] > 0); base = zs[len(zs)//2] if zs else base
        ring = [(p[0] - c[0] + HALF, c[1] + HALF - p[1]) for p in lake[1]]
        for j in range(n):
            y = j * STEP + 0.01; xs = []
            for a, b in zip(ring, ring[1:]):
                if (a[1] <= y) != (b[1] <= y): xs.append(a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]))
            xs.sort()
            for a, b in zip(xs[::2], xs[1::2]):
                for i in range(max(0, math.ceil(a / STEP)), min(n - 1, int(b / STEP)) + 1):
                    x = i * STEP; h[j*n+i] = base - 1 - min(22, min(x - a, b - x) * 0.16); can[j*n+i] = 0
        print(id, "lake at", base)
    fmt = lambda a: zlib.compress(array.array('H', (max(0, min(65535, round((v - base + 100) * 10))) for v in a)).tobytes(), 6)
    open(f"{out}/ground.z", "wb").write(fmt(h)); open(f"{out}/far.z", "wb").write(fmt(fh)); open(f"{out}/foreign.z", "wb").write(zlib.compress(bytes(foreign)))
    W = lambda x, y: (round(x - c[0], 1), round(c[1] - y, 1))
    # Buildings: footprint, height; and no trees where a building stands
    B = []
    taken = bytearray(n * n)
    for x in r["b"]:
        H = x["properties"].get("hauteur") or 6
        for ring in rings(x["geometry"]):
            q = [W(*p[:2]) for p in ring]; q = simplify(q[:len(q)//2 + 1], 0.8)[:-1] + simplify(q[len(q)//2:], 0.8)
            if len(q) > 1 and q[0] == q[-1]: q = q[:-1]
            xs, ys = [p[0] for p in q], [p[1] for p in q]
            if len(q) < 3 or max(map(abs, xs + ys)) > HALF - 20: continue
            A = abs(sum(a[0]*b[1] - b[0]*a[1] for a, b in zip(q, q[1:] + q[:1]))) / 2
            if A < 22: continue
            for j in range(int((min(ys) + HALF) / STEP) - 1, int((max(ys) + HALF) / STEP) + 3):
                for i in range(int((min(xs) + HALF) / STEP) - 1, int((max(xs) + HALF) / STEP) + 3):
                    if 0 <= i < n and 0 <= j < n: can[j*n+i] = 0; taken[j*n+i] = 1
            B.append([round(H, 1)] + [v for p in q[:14] for v in p])
    open(f"{out}/trees.z", "wb").write(zlib.compress(bytes(can), 6))
    # Landing: the flattest open field near the real one
    f = W(*m["field"]); best = None
    for j in range(-int(m["reach"]), int(m["reach"]) + 1, 12):
        for i in range(-int(m["reach"]), int(m["reach"]) + 1, 12):
            x, y = f[0] + i, f[1] + j; a, b = round((x + HALF) / STEP), round((y + HALF) / STEP)
            if not (100 < a < n - 100 and 100 < b < n - 100): continue
            z = h[b*n+a]; score = math.hypot(i, j) / m["reach"] * 3
            for R, w in ((4, 1), (8, 1), (13, 1), (18, .8), (24, .6), (30, .5)):
                for t in range(12):
                    k = (b + round(R * math.sin(t * .5236))) * n + a + round(R * math.cos(t * .5236))
                    score += w * (abs(h[k] - z) * .5 + (1.2 if can[k] > 8 else 0) + (5 if taken[k] else 0) + (9 if h[k] < base else 0))
            if best is None or score < best[0]: best = (score, x, y, z)
    cables = []
    for x in r["k"]:
        nat = x["properties"].get("nature") or ""
        if "Téléski" in nat: continue
        for l in lines(x["geometry"]):
            q = [W(*p[:2]) for p in l]
            if max(max(map(abs, p)) for p in q) < HALF - 30: cables.append(dict(name=x["properties"].get("toponyme") or "", kind=nat, pts=[v for p in q for v in p]))
    peaks = []
    for x in r["o"]:
        g = x["geometry"]; p = g["coordinates"] if g["type"] == "Point" else g["coordinates"][0]
        q = W(p[0], p[1])
        if max(map(abs, q)) > FAR - 200: continue
        a, b = round((q[0] + FAR) / FSTEP), round((q[1] + FAR) / FSTEP)
        z = max(fh[jj*fn+ii] for jj in range(max(0, b-2), min(fn, b+3)) for ii in range(max(0, a-2), min(fn, a+3)))
        # The backdrop is too coarse for an honest altitude: those peaks get a name only.
        name, known = x["properties"]["toponyme"], {"Mont Blanc": 4806, "Aiguille du Midi": 3842}
        a, b = round((q[0] + HALF) / STEP), round((q[1] + HALF) / STEP)
        alt = known.get(name) or (round(max(h[jj*n+ii] for jj in range(b-8, b+9) for ii in range(a-8, a+9))) if 8 < a < n - 9 and 8 < b < n - 9 else 0)
        peaks.append([name[:1].upper() + name[1:], q[0], q[1], alt, z])
    peaks.sort(key=lambda p: -p[4]); keep = []
    for p in peaks:                     # the highest in each neighbourhood
        if all(math.dist(p[1:3], q[1:3]) > (900 if max(map(abs, p[1:3])) < HALF else 2200) for q in keep): keep.append(p)
    L = W(*m["launch"])
    # Launch and landing, where the ground is known every metre, and a mask of rivers and lakes
    S = [(name, W(*at), look) for name, at, look in m.get("starts", [("", m["launch"], m["look"])])]
    spots = [(L[0] + 180 * math.sin(math.radians(m["look"])), L[1] - 180 * math.cos(math.radians(m["look"]))), (best[1], best[2])]
    if len(S) > 1: spots[0] = tuple(sum(q[k] + 100 * (math.sin(math.radians(a)), -math.cos(math.radians(a)))[k] for _, q, a in S) / len(S) for k in (0, 1))     # one sharp square for all take-offs
    wet = bytearray(n * n)
    for x in r["w"]:
        if "glacier" in (x["properties"].get("nature") or "").lower(): continue
        for ring in rings(x["geometry"]):
            q = [((p[0] - c[0] + HALF) / STEP, (c[1] + HALF - p[1]) / STEP) for p in ring]
            for j in range(max(0, int(min(p[1] for p in q))), min(n - 1, int(max(p[1] for p in q)) + 1) + 1):
                y = j + 0.01; xs = sorted(a[0] + (y - a[1]) / (b[1] - a[1]) * (b[0] - a[0]) for a, b in zip(q, q[1:]) if (a[1] <= y) != (b[1] <= y))
                for a, b in zip(xs[::2], xs[1::2]):
                    for i in range(max(0, round(a)), min(n - 1, round(b)) + 1): wet[j*n+i] = 255
    open(f"{out}/water.z", "wb").write(zlib.compress(bytes(wet), 6))
    json.dump(dict(name=m["name"], place=m["place"], spots=[[round(v, 1) for v in q] for q in spots], base=round(base, 1), lake=bool(lake), launch=L, look=m["look"], **(dict(starts=[dict(name=n_, pos=q, look=a) for n_, q, a in S]) if len(S) > 1 else {}), field=[round(best[1], 1), round(best[2], 1)], day=m["day"], cloud=m["cloud"],
                   buildings=B, cables=cables, peaks=[p[:4] for p in keep[:70]]), open(f"{out}/map.json", "w"), ensure_ascii=False, separators=(",", ":"))
    a, b = round((L[0] + HALF) / STEP), round((L[1] + HALF) / STEP)
    json.dump(dict(name=m["name"], place=m["place"], launch=round(h[b*n+a]), landing=round(best[3])), open(f"{out}/card.json", "w"), ensure_ascii=False)
    print(f"{id}: heights {min(h):.0f}..{max(h):.0f} m, launch {h[b*n+a]:.0f} m, landing {best[3]:.0f} m (roughness {best[0]:.1f}, {math.dist(L, best[1:3])/1000:.1f} km away), "
          f"{len(B)} buildings, {len(cables)} lifts, {len(keep)} peaks, {holes} border points, {gaps/len(h):.1%} without LiDAR, trees on {sum(v > 20 for v in can)/len(can):.0%}", flush=True)

def unpack(f):
    a = array.array('H'); a.frombytes(zlib.decompress(open(f, "rb").read())); return a

def store(f, data):
    """Written whole or not at all, so a failed run never damages a map."""
    open(f + ".new", "wb").write(zlib.compress(data.tobytes(), 9)); os.replace(f + ".new", f)

def detail(id):
    """Heights every metre around launch and landing (fine0.z, fine1.z), and a backdrop twice as sharp (far25.z)."""
    c = MAPS[id]["centre"]; out = f"Maps/{id}"; tmp = f"{os.environ.get('TMPDIR', '/tmp').rstrip('/')}/parapslop-{id}"
    os.makedirs(tmp, exist_ok=True)
    info = json.load(open(f"{out}/map.json")); base = info["base"]
    bad = lambda v: not (-50 < v < 5000)
    def sampler(name, half, step):
        a = unpack(f"{out}/{name}"); n = int(2 * half / step) + 1
        def at(x, z):
            u, v = min(max((x + half) / step, 0), n - 1.001), min(max((z + half) / step, 0), n - 1.001); i, j = int(u), int(v); p, q = u - i, v - j; k = j * n + i
            return ((a[k] * (1 - p) + a[k + 1] * p) * (1 - q) + (a[k + n] * (1 - p) + a[k + n + 1] * p) * q) / 10 - 100
        return at
    ground, far = sampler("ground.z", HALF, STEP), sampler("far.z", FAR, FSTEP)
    LIDAR, R, origins = "IGNF_LIDAR-HD_MNT_ELEVATION.ELEVATIONGRIDCOVERAGE.LAMB93", 600, []
    for k, s in enumerate(info["spots"]):
        g, n = grid(LIDAR, (c[0] + s[0], c[1] - s[1]), R, 1, tmp, f"fine{k}", 2)
        holes = 0
        for j in range(n):
            for i in range(n):
                old = ground(s[0] - R + i, s[1] - R + j); v = g[j * n + i]
                # Water keeps its bed from the coarse map; so do holes and anything that disagrees wildly
                if bad(v) or old < -0.3 or abs(v - base - old) > 40: g[j * n + i] = old; holes += 1
                else: g[j * n + i] = v - base
        lo = min(g); origins.append(round(lo, 2))
        if max(g) - lo > 1300: sys.exit(f"{id}: patch {k} is too tall to store")
        store(f"{out}/fine{k}.z", array.array('H', (round((v - round(lo, 2)) * 50) for v in g)))
        print(f"{id}: patch {k} {n} x {n}, {lo:.0f}..{max(g):.0f} m, {holes / len(g):.1%} from the coarse map", flush=True)
    g, n = grid("ELEVATION.ELEVATIONGRIDCOVERAGE.HIGHRES", c, FAR, 25, tmp, "far25", 2)
    for j in range(n):
        for i in range(n):
            v = g[j * n + i]
            if bad(v): v = far(i * 25 - FAR, j * 25 - FAR) + base
            g[j * n + i] = v
    store(f"{out}/far25.z", array.array('H', (max(0, min(65535, round((v - base + 100) * 10))) for v in g)))
    json.dump(dict(step=0.02, origins=origins), open(f"{out}/detail.json", "w"))
    print(f"{id}: backdrop {n} x {n}, folder {sum(os.path.getsize(os.path.join(out, x)) for x in os.listdir(out)) / 1e6:.0f} MB", flush=True)

def roads(id):
    """Roads and tracks as lines with their width (roads.json), and the photo of the backdrop (far.jpg)."""
    c = MAPS[id]["centre"]; out = f"Maps/{id}"; tmp = f"{os.environ.get('TMPDIR', '/tmp').rstrip('/')}/parapslop-{id}"
    os.makedirs(tmp, exist_ok=True)
    with ThreadPoolExecutor(2) as ex:
        far = ex.submit(photo, c, FAR, 4096, 2, tmp, "far4k", f"{tmp}/far4k.jpg", 84); got = ex.submit(wfs, "troncon_de_route", c, HALF, tmp).result(); far.result()
    R = []
    for x in got:
        p = x["properties"]; nat = p.get("nature") or ""
        try: level = int(p.get("position_par_rapport_au_sol") or 0)
        except ValueError: level = 0
        if level < 0 or p.get("fictif") or nat == "Escalier": continue       # tunnels, and lines that only join others up
        path, paved = nat == "Sentier", nat not in ("Sentier", "Chemin", "Route empierrée")
        wide = 1.5 if path else max(2.6, float(p.get("largeur_de_chaussee") or (3.5 if paved else 2.6))) + (0.6 if paved else 0)
        for l in lines(x["geometry"]):
            q = simplify([(a[0] - c[0], c[1] - a[1]) for a in l], 0.25)
            R.append([round(wide, 1), int(paved)] + [round(v, 1) for a in q for v in a])
    json.dump(R, open(f"{out}/roads.json.new", "w"), separators=(",", ":")); os.replace(f"{out}/roads.json.new", f"{out}/roads.json")
    os.replace(f"{tmp}/far4k.jpg", f"{out}/far.jpg")
    print(f"{id}: {len(R)} roads, {os.path.getsize(f'{out}/roads.json') / 1e3:.0f} kB, backdrop photo {os.path.getsize(f'{out}/far.jpg') / 1e6:.1f} MB", flush=True)

if __name__ == "__main__":
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ids = [a for a in sys.argv[1:] if not a.startswith("--")] or list(MAPS)
    for id in ids:
        if "--detail" not in sys.argv and "--roads" not in sys.argv: build(id)
        if "--roads" not in sys.argv: detail(id)
        if "--detail" not in sys.argv: roads(id)
