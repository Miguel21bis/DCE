# relief_to_lua.py : convertit un fichier DCE_Relief_<map>_<cell>m.txt (scan global, blocs MIN/MAX)
# en fichier Lua DCE_ReliefData_<map>.lua pour le jeu (une seule table, hauteur MAX par cellule, 1 octet = 25 m, 2 car. hexa).
# Usage : python relief_to_lua.py entree.txt sortie.lua [zMaskKm]
#   zMaskKm : (optionnel) toute cellule dont z >= zMaskKm*1000 est marquee interdite (255) = donnees grossieres/inconnues
import sys, math
src, dst = sys.argv[1], sys.argv[2]
zmask = float(sys.argv[3]) * 1000 if len(sys.argv) > 3 else None
L = open(src).read().split('\n'); h = {}; i = 0
while L[i] != 'MIN':
    if '=' in L[i]:
        k, v = L[i].split('=', 1); h[k] = v
    i += 1
nx, nz, cell, x0, z0 = int(h['nx']), int(h['nz']), int(h['cell']), int(h['x0']), int(h['z0'])
j = i + 1 + nx
assert L[j] == 'MAX'
Q = 25
rows = []
for r in range(nx):
    vals = [int(v) for v in L[j + 1 + r].split()]
    assert len(vals) == nz
    out = []
    for c, v in enumerate(vals):
        if zmask is not None and z0 + c * cell >= zmask:
            q = 255
        else:
            q = min(254, max(0, math.ceil(v / Q)))
        out.append('%02x' % q)
    rows.append(''.join(out))
th = h['theatre']
with open(dst, 'w', newline='') as f:
    f.write('-- DCE_ReliefData_%s.lua  (genere par relief_to_lua.py, ne pas modifier a la main)\r\n' % th)
    f.write('-- Hauteur MAX par cellule de %d m, theatre %s. Une valeur = 2 car. hexa = altitude / %d m (arrondie vers le haut). ff = interdit / inconnu.\r\n' % (cell, th, Q))
    f.write('-- Ligne i = x (nord) : x0 + i*cell ; colonne j = z (est) : z0 + j*cell.\r\n')
    f.write('if not DCE_ReliefData then DCE_ReliefData = {} end\r\n')
    f.write('DCE_ReliefData["%s"] = {\r\n' % th)
    f.write('cell = %d, q = %d, x0 = %d, z0 = %d, nx = %d, nz = %d,\r\n' % (cell, Q, x0, z0, nx, nz))
    f.write('rows = {\r\n')
    for r, s in enumerate(rows):
        f.write('[%d] = "%s",\r\n' % (r, s))
    f.write('},\r\n}\r\n')
    f.write('env.info("DCE_ReliefData %s charge")\r\n' % th)
print(th, nx, nz, 'ok')
