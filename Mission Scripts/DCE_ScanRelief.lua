-- DCE_ScanRelief.lua  (version 5)
-- OUTIL DE CREATION DE LA GRILLE DE RELIEF : fabrique DCE_ReliefData_<theatre>_AAAAMMJJ_HHMMSS.lua.
-- Le fichier lu par DCE_Altitude (en jeu) et par ScriptsMod (generation des missions) reste
-- DCE_ReliefData_<theatre>.lua : ce scanner NE LE TOUCHE JAMAIS. Pour adopter un scan, copie (ou renomme)
-- le fichier date en DCE_ReliefData_<theatre>.lua.
--
-- Deux facons de le lancer :
--   - par ScriptsMod : MAIN_NextMission l'injecte et le declenche au MISSION START quand SCAN_RELIEF est vrai
--     (variable d'environnement DCEM_SCAN_RELIEF=1 posee par DCE_Manager, ou SCAN_RELIEF = true a la main) ;
--   - a la main, dans une mission de l'editeur (ci-dessous).
--
-- UTILISATION A LA MAIN (aucun hook, rien a installer dans Saved Games) :
--   1) Dans l'editeur de mission DCS, ouvre une mission de la map voulue (n'importe laquelle, meme vide,
--      avec un avion jouable).
--   2) Declencheurs : nouvelle regle "MISSION START", action "DO SCRIPT" avec cette ligne
--        dofile(lfs.writedir() .. [[Scripts\DCE_ScanRelief.lua]])
--      (ce fichier est alors copie dans Saved Games\DCS\Scripts\ et la mission reste legere)
--      ou bien action "DO SCRIPT FILE" qui pointe directement sur ce fichier (il sera alors copie dans le .miz :
--      ne diffuse pas cette mission).
--   3) Lance la mission (ne la mets pas en pause) et attends le message "TERMINE" (aussi dans dcs.log, "DCE_Scan").
--   4) Le fichier date est ecrit dans  Saved Games\DCS\Mods\tech\DCE\ScriptsMod.NG\DATA\
--      (ou, si ce dossier est inaccessible, dans Saved Games\DCS\Logs\). Aucun fichier existant n'est ecrase.
--      Retire ensuite le declencheur.
--   Il faut que DCS soit "desanitize" (io, lfs, os disponibles), comme pour le reste de DCE.
--
-- CONTENU DU FICHIER PRODUIT (format commun, ne rien modifier a la main) :
--   rows    : hauteur MAX de chaque cellule, arrondie vers le haut
--   rowsMin : hauteur MIN de chaque cellule, arrondie vers le bas (fond de vallee), valeurs negatives ramenees a 0
--   Une valeur = 2 caracteres hexa = altitude / q, avec q calcule automatiquement (le plus petit q pour que
--   le point le plus haut du theatre tienne dans 254). 255 (ff) est reserve a "cellule non renseignee" : ce
--   scanner n'en ecrit jamais, les lecteurs considerent aussi "hors de la grille" comme inconnu.
--   rowsWater : UN caractere "0".."9" par cellule = nombre de sondages (sur les 9) en eau
--   (WATER ou SHALLOW_WATER), plafonne a 9.
--   Ligne i = x (nord) : x0 + i*cell ; colonne j = z (est) : z0 + j*cell.
--
-- Zone scannee : rectangle de tous les terrains de la map + MARGIN (ou CFG.BOX si tu le renseignes).
-- Le calcul est etale dans le temps (BUDGET) pour ne pas figer la simulation.
-- Coordonnees : x = nord, z = est (comme land.getHeight({ x = x, y = z })).
-------------------------------------------------------------------------------------------------------

local CFG = {
	CELL        = 1000,     -- taille d'une cellule en metres
	SUB         = 3,        -- sondages par cote et par cellule (3 => 9 points par cellule : hauteur + surface)
	MARGIN      = 60000,    -- marge autour des terrains quand BOX n'est pas donnee (m)
	BOX         = nil,      -- zone manuelle : { xMin = ..., xMax = ..., zMin = ..., zMax = ... }
	OUT_DIR     = nil,      -- nil => Saved Games\DCS\Mods\tech\DCE\ScriptsMod.NG\DATA\
	BUDGET      = 0.04,     -- secondes de calcul maximum par tranche
	MAX_SAMPLES = 30000000, -- garde-fou : refuse de partir si la zone demande plus de points que ca
}

-------------------------------------------------------------------------------------------------------

local function say(txt)
	env.info("DCE_Scan " .. txt)
	trigger.action.outText("DCE_Scan : " .. txt, 20)
end

if DCE_SCANRELIEF_RUNNING then
	say("deja lance, deuxieme lancement ignore")
	return
end

if not (io and lfs and os) then
	say("ERREUR : io/lfs/os indisponibles. DCS n'est pas desanitize (MissionScripting.lua).")
	return
end

local theatre = "map"
if env.mission and env.mission.theatre then
	theatre = tostring(env.mission.theatre):gsub("[^%w]", "_")
end

-------------------------------------------------------------------------------------------------------
-- 1) la zone : rectangle des terrains + marge, calee sur la grille
-------------------------------------------------------------------------------------------------------

local xMin, xMax, zMin, zMax
if CFG.BOX then
	xMin, xMax, zMin, zMax = CFG.BOX.xMin, CFG.BOX.xMax, CFG.BOX.zMin, CFG.BOX.zMax
else
	xMin, xMax, zMin, zMax = 1e12, -1e12, 1e12, -1e12
	local n = 0
	for _, ab in pairs(world.getAirbases()) do
		local desc = ab:getDesc()
		if not (desc and desc.category == Airbase.Category.SHIP) then
			local p = ab:getPoint()
			if p.x < xMin then xMin = p.x end
			if p.x > xMax then xMax = p.x end
			if p.z < zMin then zMin = p.z end
			if p.z > zMax then zMax = p.z end
			n = n + 1
		end
	end
	if n == 0 then
		say("ERREUR : aucun terrain trouve, renseigne CFG.BOX.")
		return
	end
	xMin = xMin - CFG.MARGIN
	xMax = xMax + CFG.MARGIN
	zMin = zMin - CFG.MARGIN
	zMax = zMax + CFG.MARGIN
end

local cell, sub = CFG.CELL, CFG.SUB
local sp = cell / sub
local x0 = math.floor(xMin / cell) * cell
local z0 = math.floor(zMin / cell) * cell
local nx = math.ceil((xMax - x0) / cell)
local nz = math.ceil((zMax - z0) / cell)
local total = nx * nz
local samples = total * sub * sub

say(string.format("zone : x %d..%d  z %d..%d  cellule %d m  => %d x %d = %d cellules, %d sondages",
	x0, x0 + nx * cell, z0, z0 + nz * cell, cell, nx, nz, total, samples))
if samples > CFG.MAX_SAMPLES then
	say("ERREUR : trop de sondages (" .. samples .. " > " .. CFG.MAX_SAMPLES .. ").")
	return
end

-------------------------------------------------------------------------------------------------------
-- 2) fichier de sortie : dossier DATA (cree si besoin), sinon Logs
-------------------------------------------------------------------------------------------------------

-- nom date (heure locale) : un nouveau fichier a chaque scan, rien n'est ecrase.
-- Le fichier de travail DCE_ReliefData_<theatre>.lua n'est jamais ecrit ici (promotion a la main).
local stamp = os.date("%Y%m%d_%H%M%S")
local fileName = "DCE_ReliefData_" .. theatre .. "_" .. stamp .. ".lua"

local function openOutput()
	local dir = CFG.OUT_DIR
	if not dir then
		dir = lfs.writedir() .. "Mods\\tech\\DCE\\ScriptsMod.NG\\DATA\\"
		-- cree les dossiers un par un (sans effet s'ils existent deja)
		local path = lfs.writedir()
		for part in string.gmatch("Mods\\tech\\DCE\\ScriptsMod.NG\\DATA", "[^\\]+") do
			path = path .. part .. "\\"
			lfs.mkdir(path)
		end
	end
	local f = io.open(dir .. fileName, "w")
	if f then return f, dir .. fileName end

	local fallback = lfs.writedir() .. "Logs\\" .. fileName
	say("ATTENTION : impossible d'ecrire dans " .. dir .. ", essai dans Logs.")
	f = io.open(fallback, "w")
	if f then return f, fallback end
	return nil, nil
end

-------------------------------------------------------------------------------------------------------
-- 3) scan par tranches, puis ecriture par tranches
-------------------------------------------------------------------------------------------------------

DCE_SCANRELIEF_RUNNING = true

local HEX = {}
for n = 0, 255 do HEX[n] = string.format("%02x", n) end

local surfWater, surfShallow = land.SurfaceType.WATER, land.SurfaceType.SHALLOW_WATER

local minT, maxT = {}, {}         -- valeurs entieres par ligne : minT[i][k], maxT[i][k] (k = 1..nz)
local waterT = {}                 -- eau : table des chiffres pendant la ligne, puis une chaine par ligne
local ci, cj, done = 0, 0, 0
local gMin, gMax = 1e9, -1e9
local lastPct = 0
local estimated = false
local tStart = os.clock()

local q = 1                       -- pas de quantification (calcule a la fin du scan)
local wr = nil                    -- etat de l'ecriture : { f, path, phase, i }
local clampedMin, clampedMax = 0, 0

-- convertit une ligne de valeurs en 2 caracteres hexa par cellule ; up = true : arrondi vers le haut
local function encodeRow(vals, up)
	local t = {}
	for k = 1, nz do
		local n
		if up then n = math.ceil(vals[k] / q) else n = math.floor(vals[k] / q) end
		if n < 0 then
			n = 0
			clampedMin = clampedMin + 1
		elseif n > 254 then
			n = 254
			clampedMax = clampedMax + 1
		end
		t[k] = HEX[n]
	end
	return table.concat(t)
end

local function startWrite()
	q = math.max(1, math.ceil(gMax / 254))
	local f, path = openOutput()
	if not f then
		say("ERREUR : impossible d'ecrire le fichier de sortie.")
		DCE_SCANRELIEF_RUNNING = nil
		return false
	end
	f:write("-- " .. fileName .. "  (genere par DCE_ScanRelief.lua, ne pas modifier a la main)\n")
	f:write(string.format("-- Theatre %s, cellule %d m. Une valeur = 2 car. hexa = altitude / q (m).\n", theatre, cell))
	f:write("-- rows = hauteur MAX par cellule (arrondie vers le haut) ; rowsMin = hauteur MIN (arrondie vers le bas, negatifs ramenes a 0).\n")
	f:write("-- rowsWater = 1 car. \"0\"..\"9\" par cellule = nombre de sondages (sur les 9) en eau.\n")
	f:write("-- ff = cellule non renseignee. Ligne i = x (nord) : x0 + i*cell ; colonne j = z (est) : z0 + j*cell.\n")
	f:write("if not DCE_ReliefData then DCE_ReliefData = {} end\n")
	f:write(string.format("DCE_ReliefData[\"%s\"] = {\n", theatre))
	f:write(string.format("cell = %d, q = %d, x0 = %d, z0 = %d, nx = %d, nz = %d,\n", cell, q, x0, z0, nx, nz))
	f:write("rows = {\n")
	wr = { f = f, path = path, phase = "rows", i = 0 }
	return true
end

local function step(_, t)
	local c0 = os.clock()

	-- ----- phase 1 : le scan -----
	while ci < nx do
		if not minT[ci] then
			minT[ci] = {}
			maxT[ci] = {}
			waterT[ci] = {}
		end
		local rowMin, rowMax, rowWater = minT[ci], maxT[ci], waterT[ci]
		local bx = x0 + ci * cell

		while cj < nz do
			local bz = z0 + cj * cell
			local mn, mx = 1e9, -1e9
			local nWater = 0

			for a = 0, sub - 1 do
				local px = bx + (a + 0.5) * sp
				for b = 0, sub - 1 do
					local pt = { x = px, y = bz + (b + 0.5) * sp }   -- y = z (est)
					local h = land.getHeight(pt)
					if h < mn then mn = h end
					if h > mx then mx = h end
					local surf = land.getSurfaceType(pt)
					if surf == surfWater or surf == surfShallow then nWater = nWater + 1 end
				end
			end

			local vMin, vMax = math.floor(mn), math.ceil(mx)
			rowMin[cj + 1] = vMin
			rowMax[cj + 1] = vMax
			if nWater > 9 then nWater = 9 end
			rowWater[cj + 1] = nWater
			if vMin < gMin then gMin = vMin end
			if vMax > gMax then gMax = vMax end
			cj = cj + 1
			done = done + 1

			if os.clock() - c0 > CFG.BUDGET then
				-- estimation de duree d'apres le rythme reellement mesure (une seule fois, a 2 %)
				if not estimated and done >= total * 0.02 then
					estimated = true
					local el = os.clock() - tStart
					say(string.format("rythme mesure %.0f us par sondage, duree estimee %.0f s",
						el / (done * sub * sub) * 1e6, el / done * total))
				end
				local pct = math.floor(done / total * 10) * 10
				if pct > lastPct then
					lastPct = pct
					say("avancement " .. pct .. " %")
				end
				return t + 0.01
			end
		end

		waterT[ci] = table.concat(rowWater)   -- une chaine prend bien moins de memoire qu'une table
		cj = 0
		ci = ci + 1
	end

	-- ----- phase 2 : l'ecriture (aussi par tranches) -----
	if not wr then
		say(string.format("scan fini en %.0f s (altitudes %d..%d m), ecriture du fichier...", os.clock() - tStart, gMin, gMax))
		if not startWrite() then return nil end
	end

	while wr.phase ~= "fin" do
		if wr.i >= nx then
			if wr.phase == "rows" then
				wr.f:write("},\nrowsMin = {\n")
				wr.phase = "rowsMin"
				wr.i = 0
			elseif wr.phase == "rowsMin" then
				wr.f:write("},\nrowsWater = {\n")
				wr.phase = "rowsWater"
				wr.i = 0
			else
				wr.f:write("},\n}\n")
				wr.f:close()
				wr.phase = "fin"
			end
		else
			local txt
			if wr.phase == "rows" then
				txt = encodeRow(maxT[wr.i], true)
				maxT[wr.i] = nil   -- libere la memoire
			elseif wr.phase == "rowsMin" then
				txt = encodeRow(minT[wr.i], false)
				minT[wr.i] = nil
			else
				txt = waterT[wr.i]
				waterT[wr.i] = nil
			end
			wr.f:write(string.format("[%d] = \"%s\",\n", wr.i, txt))
			wr.i = wr.i + 1
			if os.clock() - c0 > CFG.BUDGET then
				return t + 0.01
			end
		end
	end

	say(string.format("TERMINE : %s  (q = %d m, altitudes %d..%d m, %.0f s). Pour l'adopter : le copier en DCE_ReliefData_%s.lua. Tu peux retirer ce declencheur de la mission.",
		wr.path, q, gMin, gMax, os.clock() - tStart, theatre))
	if clampedMin > 0 then
		env.info("DCE_Scan " .. clampedMin .. " valeurs MIN negatives ramenees a 0")
	end
	if clampedMax > 0 then
		env.info("DCE_Scan ATTENTION " .. clampedMax .. " valeurs MAX depassent 254 x q")
	end
	DCE_SCANRELIEF_RUNNING = nil
	return nil
end

timer.scheduleFunction(step, nil, timer.getTime() + 1)
