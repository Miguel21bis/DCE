-- DC_EjectedPilotWalk.lua
-- Marche des pilotes ejectes entre deux missions : la position des pilotes est reellement deplacee.
-- Deplace : camp_ZoneSAR (pilot.pos) et la cible correspondante de targetlist. Le soldat de oob_ground
-- est recree a la nouvelle position par DC_UpdateSAR.lua.
-- Met aussi a jour lat / lon (d'apres Active/LL_Positions.lua) et la grille MGRS (grid, MGRS_Chute_1km,
-- MGRS_Chute_10KM, testMGRS). MGRS_Chute ne change pas : c'est l'identifiant de zone utilise en jeu.
-- Position annoncee (etape 1 : calculee et journalisee, pas encore affichee en jeu) : pilot.posAnnonce,
-- decalee de 0 a 2 km de la position reelle, nouveau tirage une fois par jour d'absence.
-- Un deplacement par jour ecoule (pilot.walkDay), jamais sur un debriefing pas encore accepte.
-- S'il manque quelque chose (relief, listes...) : personne ne bouge, message dans le log et AddLog.
-- Journaux, dans Debriefing/Mission_NN/ :
--   EjectedPilotWalk.log          : detail de chaque passage (complete a la suite)
--   EjectedPilotWalk_History.lua  : un point par jour et par pilote (conserve d'une mission a l'autre)
--   EjectedPilotWalk_Map_<camp>.svg : carte (ouvrir avec un navigateur)
-- journalWalk = false coupe ces journaux, pas la marche.
-- Charge par DC_UpdateSAR.lua, avant le calcul des statuts.
-- Coordonnees .miz : x = nord, y = est.
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["DC_EjectedPilotWalk.lua"] = "0.6.1"
-------------------------------------------------------------------------------------------------------

local journalWalk = true		-- ecriture des journaux (la marche a lieu dans les deux cas)

-- reglages
local CELL = 1000				-- taille d'une case (m)
local RAYON = 80				-- demi-largeur de la grille (cases) : 80 km autour du pilote
local KM_PAR_JOUR = 24			-- 3 km/h pendant 8 h
local KM_ZONE_ENNEMIE = 12		-- par jour en zone ennemie (deplacement prudent)
local DIST_BASE = 5000			-- a moins de 5 km d'une base amie : pilote recupere
local LOG_NAME = "EjectedPilotWalk.log"
local HISTORY_NAME = "EjectedPilotWalk_History.lua"
local HISTORY_VERSION = "0.4.0"	-- a changer seulement si le format ou le calcul rend l'ancien historique faux
local MAP_NAME = "EjectedPilotWalk_Map_"
local ECART_ANNONCE_MAX = 2000	-- m : ecart maximum entre position annoncee et position reelle
local JOURS_RATTRAPAGE = 10		-- maximum de jours recalcules d'un coup

-- menaces : interdit = rayon infranchissable (m) ; rayon et poids = couronne de repulsion
-- franchissable = peut etre force (au plus faible) quand le pilote est encercle
local THREAT_VEHICLE = { interdit = 2000, rayon = 4000, poids = 6, franchissable = true }
local THREAT_STATIC = { interdit = 1000, rayon = 1500, poids = 2, franchissable = true }
local THREAT_TARGET = { interdit = 2000, rayon = 4000, poids = 4, franchissable = true }
local THREAT_BASE = { interdit = 10000, rayon = 10000, poids = 0 }
local THREAT_FARP = { interdit = 5000, rayon = 5000, poids = 0 }
local VILLE_COURONNE = 10000	-- m autour de la surface d'une ville qui capture
local VILLE_POIDS = 8

local logLines = {}

local function walkLog(txt)
	logLines[#logLines + 1] = txt
end

-- chemin d'ecriture : dossier Debriefing de la mission jouee (debrief) ou en preparation (generation)
local function outputPath(fileName)
	local folderMission = DebriefLogMission or tonumber(camp.mission)
	if DebriefFilePath and folderMission then
		return DebriefFilePath(folderMission, fileName)
	end
	return "Debug/" .. fileName
end

-- probleme : dans le log de la marche et dans la BugList
local function problem(txt)
	walkLog("PROBLEME : " .. txt)
	if AddLog then AddLog("EjectedPilotWalk : " .. txt) end
end

local function saveLog()
	if not journalWalk then return end
	local path = outputPath(LOG_NAME)
	local f = io.open(path, "a")
	if f then
		f:write(table.concat(logLines, "\n") .. "\n")
		f:close()
		logLines = {}			-- un 2e appel (controle avant generation) n'ecrit que les nouvelles lignes
	else
		print("EjectedPilotWalk : impossible d'ecrire " .. path)
	end
end

-------------------------------------------------------------------------------------------------------
-- geometrie
-------------------------------------------------------------------------------------------------------
local function dist2d(x1, y1, x2, y2)
	return math.sqrt((x1 - x2) ^ 2 + (y1 - y2) ^ 2)
end

-- le polygone est ferme ici (dernier point -> premier point)
local function inPolygon(x, y, poly)
	local inside = false
	local j = #poly
	for i = 1, #poly do
		local a, b = poly[i], poly[j]
		if (a.y > y) ~= (b.y > y) then
			if x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then
				inside = not inside
			end
		end
		j = i
	end
	return inside
end

local function distPolygon(x, y, poly)
	local best = math.huge
	local j = #poly
	for i = 1, #poly do
		local a, b = poly[i], poly[j]
		local dx, dy = b.x - a.x, b.y - a.y
		local len = dx * dx + dy * dy
		local t = 0
		if len > 0 then
			t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / len))
		end
		local d = dist2d(x, y, a.x + t * dx, a.y + t * dy)
		if d < best then best = d end
		j = i
	end
	return best
end

local function getBorder(sideName)
	local poly = camp.boundary and camp.boundary[sideName]
	if poly and #poly >= 3 then return poly end
	return nil
end

-------------------------------------------------------------------------------------------------------
-- menaces et amis
-------------------------------------------------------------------------------------------------------
local function groupAlive(group)
	for _, unit in pairs(group.units or {}) do
		if not unit.dead then return true end
	end
	return false
end

local function addPoint(list, x, y, kind, units)
	if x and y then
		list[#list + 1] = { x = x, y = y, interdit = kind.interdit, rayon = kind.rayon, poids = kind.poids,
			franchissable = kind.franchissable, units = units or 1 }
	end
end

local function aliveCount(units)
	local n = 0
	for _, unit in pairs(units or {}) do
		if not unit.dead then n = n + 1 end
	end
	return n
end

-- groupes au sol d'un camp (les soldats "pilote ejecte" ne comptent pas)
local function addGroundGroups(list, sideName)
	for _, country in pairs(oob_ground[sideName] or {}) do
		for _, cat in ipairs({ "vehicle", "static" }) do
			local kind = (cat == "vehicle") and THREAT_VEHICLE or THREAT_STATIC
			for _, group in pairs(country[cat] and country[cat].group or {}) do
				if not string.find(tostring(group.name), "_Pilot_", 1, true) and groupAlive(group) then
					addPoint(list, group.x, group.y, kind, aliveCount(group.units))
				end
			end
		end
	end
end

local function distSegment(x, y, a, b)
	local dx, dy = b.x - a.x, b.y - a.y
	local len = dx * dx + dy * dy
	local t = 0
	if len > 0 then t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / len)) end
	return dist2d(x, y, a.x + t * dx, a.y + t * dy)
end

-- distance a la surface d'une zone city de camp_zones (0 = dedans)
local function zoneDistance(zone, x, y)
	if IsInCampZone(zone, x, y) then return 0 end
	local shape = zone.shape
	local d
	if shape == "circle" then
		d = dist2d(x, y, zone.x, zone.y) - zone.radius
	elseif shape == "oval" then
		d = dist2d(x, y, zone.x, zone.y) - math.max(zone.radius, zone.radius2)		-- approche
	elseif shape == "polygon" or shape == "line" then
		d = math.huge
		local first = (shape == "polygon") and 1 or 2
		for i = first, #zone.points do
			d = math.min(d, distSegment(x, y, zone.points[i == 1 and #zone.points or i - 1], zone.points[i]))
		end
	elseif shape == "pattern" then
		local s1, s2 = CampZoneStations(zone)
		d = distSegment(x, y, s1, s2)
	else
		d = dist2d(x, y, zone.x, zone.y)
	end
	return math.max(1, d)
end

-- villes qui capturent ce camp : celles de camp_zones, sinon la table NAM de DC_UpdateSAR
-- { name, x, y, reach = rayon du cercle qui l'englobe, distance(x, y) }
local function buildCities(sideName)
	local cities = {}
	if HasCityZones and HasCityZones() then
		for name, zone in pairs(CampZones) do
			if zone.type == "city" and zone.side ~= sideName then
				local reach = 100
				if zone.shape == "circle" then
					reach = zone.radius
				elseif zone.shape == "oval" then
					reach = math.max(zone.radius, zone.radius2)
				elseif zone.shape == "pattern" then
					reach = zone.length / 2 + 100
				elseif zone.shape == "polygon" or zone.shape == "line" then
					for _, p in ipairs(zone.points) do reach = math.max(reach, dist2d(p.x, p.y, zone.x, zone.y)) end
				end
				cities[#cities + 1] = { name = name, x = zone.x, y = zone.y, reach = reach,
					distance = function(x, y) return zoneDistance(zone, x, y) end }
			end
		end
	elseif sideName == "blue" and camp.code_loadout == "NAM" then
		for name, town in pairs(EjectedPilotTowns or {}) do
			cities[#cities + 1] = { name = name, x = town.x, y = town.y, reach = town.distInfluence,
				distance = function(x, y)
					local d = dist2d(x, y, town.x, town.y)
					if d < town.distInfluence then return 0 end
					return math.max(1, d - town.distInfluence)
				end }
		end
	end
	return cities
end

local function cityAt(cities, x, y)
	for n = 1, #cities do
		if cities[n].distance(x, y) == 0 then return cities[n].name end
	end
	return nil
end

local function buildLists(sideName)
	local enemy = DCS_ENI_Side[sideName]
	local threats, friendBases, friendUnits = {}, {}, {}

	addGroundGroups(threats, enemy)
	addGroundGroups(friendUnits, sideName)

	for _, base in pairs(db_airbases) do
		local kind = (base.helipadId or base.unitname) and THREAT_FARP or THREAT_BASE
		if base.x and base.side == enemy and not base.inactive then
			addPoint(threats, base.x, base.y, kind)
		elseif base.x and base.side == sideName then
			addPoint(friendBases, base.x, base.y, kind)
		end
	end

	-- targetlist[camp] = cibles attaquees par ce camp, donc chez l'ennemi
	for _, target in pairs(targetlist and targetlist[sideName] or {}) do
		if type(target) == "table" and target.task == "Strike" and not target.inactive then
			addPoint(threats, target.x, target.y, THREAT_TARGET, math.max(1, aliveCount(target.elements)))
		end
	end

	return threats, friendBases, friendUnits, buildCities(sideName)
end

-- menace en un point (meme calcul que la grille)
local function threatAt(list, x, y)
	local total = 0
	for n = 1, #list do
		local t = list[n]
		local d = dist2d(x, y, t.x, t.y)
		if d < t.rayon then total = total + t.poids * (1 - d / t.rayon) end
	end
	return math.min(30, total)
end

local function nearest(list, x, y)
	local best = math.huge
	for n = 1, #list do
		local d = dist2d(x, y, list[n].x, list[n].y)
		if d < best then best = d end
	end
	return best
end

-------------------------------------------------------------------------------------------------------
-- plafond stationnaire : l'helico SAR/CSAR le plus faible du camp
-------------------------------------------------------------------------------------------------------
local function squadCeiling(unit)
	local best = nil
	for _, task in ipairs({ "SAR", "CSAR" }) do
		local list = LoadoutsList and LoadoutsList[unit.type] and LoadoutsList[unit.type][task]
		for _, loadout in pairs(list or {}) do
			if type(loadout) == "table" and loadout.hHover and (not best or loadout.hHover > best) then
				best = loadout.hHover
			end
		end
	end
	if not best and Data_divers and Data_divers[unit.type] then
		best = Data_divers[unit.type].hHover
	end
	return best
end

local function sideCeiling(sideName)
	local lowest, lowestName = nil, nil
	for _, unit in pairs(oob_air and oob_air[sideName] or {}) do
		if unit.tasks and (unit.tasks.SAR or unit.tasks.CSAR) and not unit.inactive
			and IsHelicopter and IsHelicopter[unit.type] then
			local r = unit.roster or {}
			if (r.ready or 0) + (r.damaged or 0) + (r.reserve or 0) >= 1 then
				local h = squadCeiling(unit)
				if not h then
					walkLog("  plafond inconnu pour " .. tostring(unit.name) .. " (" .. tostring(unit.type) .. ") : ignore")
				elseif not lowest or h < lowest then
					lowest, lowestName = h, unit.name
				end
			end
		end
	end
	return lowest, lowestName
end

-------------------------------------------------------------------------------------------------------
-- terrain
-------------------------------------------------------------------------------------------------------
-- rowsWater (futur scan) : 1 chiffre par case, 0..9 = nombre de sondages dans l'eau sur 9
local function findWaterData()
	if not DCE_ReliefData or not camp.theatre then return nil end
	local low = string.lower(camp.theatre)
	for key, data in pairs(DCE_ReliefData) do
		if string.lower(key) == low and data.rowsWater then return data end
	end
	return nil
end

local function waterAt(data, x, y)
	local i = math.floor((x - data.x0) / data.cell)
	local j = math.floor((y - data.z0) / data.cell)
	local row = data.rowsWater[i]
	if not row or j < 0 or j >= data.nz then return 0 end
	return tonumber(string.sub(row, j + 1, j + 1)) or 0
end

-- altitude (point le plus haut de la case, pour ne jamais passer sous le relief), eau 0..9, infranchissable
local function terrainAt(water, x, y)
	local alt, wet, blocked = nil, 0, false
	alt = ReliefAround(camp.theatre, x, y, 0, false)
	if not alt then return nil, 0, true end			-- hors grille ou non scanne : on n'y va pas
	if water then
		wet = waterAt(water, x, y)
		blocked = wet >= 7
	else
		blocked = alt == 0			-- sans scan de l'eau : hauteur max nulle = mer
	end
	return alt, wet, blocked
end

-------------------------------------------------------------------------------------------------------
-- file de priorite (tas binaire) pour la recherche du chemin
-------------------------------------------------------------------------------------------------------
local function heapPush(heap, cost, idx)
	local n = #heap + 1
	heap[n] = { cost, idx }
	while n > 1 do
		local p = math.floor(n / 2)
		if heap[p][1] <= heap[n][1] then break end
		heap[p], heap[n] = heap[n], heap[p]
		n = p
	end
end

local function heapPop(heap)
	local top = heap[1]
	local last = table.remove(heap)
	if #heap > 0 then
		heap[1] = last
		local n = 1
		while true do
			local c = n * 2
			if c > #heap then break end
			if c < #heap and heap[c + 1][1] < heap[c][1] then c = c + 1 end
			if heap[n][1] <= heap[c][1] then break end
			heap[n], heap[c] = heap[c], heap[n]
			n = c
		end
	end
	return top[1], top[2]
end

-------------------------------------------------------------------------------------------------------
-- calcul du trajet d'un pilote
-------------------------------------------------------------------------------------------------------
local function computeWalk(pilot, lists, ceiling, water, kmMax)
	local width = 2 * RAYON + 1
	local px, py = pilot.pos.x, pilot.pos.y

	-- appelle fn(idx, x, y) pour chaque case de la grille a moins de "reach" du point
	local function around(x, y, reach, fn)
		local ci = math.floor((x - px) / CELL + 0.5)
		local cj = math.floor((y - py) / CELL + 0.5)
		local r = math.ceil(reach / CELL)
		for i = math.max(-RAYON, ci - r), math.min(RAYON, ci + r) do
			for j = math.max(-RAYON, cj - r), math.min(RAYON, cj + r) do
				fn((i + RAYON) * width + j + RAYON + 1, px + i * CELL, py + j * CELL)
			end
		end
	end

	-- 1) menaces : cout de repulsion (threat), coeurs interdits (core), surface des villes (town)
	local threat, core, town = {}, {}, {}
	for n = 1, #lists.threats do
		local t = lists.threats[n]
		around(t.x, t.y, t.rayon, function(idx, x, y)
			local d = dist2d(x, y, t.x, t.y)
			if t.poids > 0 and d < t.rayon then
				threat[idx] = math.min(30, (threat[idx] or 0) + t.poids * (1 - d / t.rayon))
			end
			if d < t.interdit then
				local list = core[idx]
				if not list then list = {}; core[idx] = list end
				list[#list + 1] = t
			end
		end)
	end
	for n = 1, #lists.cities do
		local c = lists.cities[n]
		around(c.x, c.y, c.reach + VILLE_COURONNE, function(idx, x, y)
			local d = c.distance(x, y)
			if d == 0 then
				town[idx] = true
			elseif d < VILLE_COURONNE then
				threat[idx] = math.min(30, (threat[idx] or 0) + VILLE_POIDS * (1 - d / VILLE_COURONNE))
			end
		end)
	end

	-- 2) terrain, lu seulement pour les cases visitees
	local altCache, wetCache, blockCache, seen = {}, {}, {}, {}
	local function readCell(idx, i, j)
		if not seen[idx] then
			seen[idx] = true
			altCache[idx], wetCache[idx], blockCache[idx] = terrainAt(water, px + i * CELL, py + j * CELL)
		end
		return altCache[idx], wetCache[idx], blockCache[idx]
	end

	-- cout du passage d'une case a sa voisine, nil si interdit
	-- dans un coeur ou l'on est deja, on peut seulement s'eloigner de son centre
	local function passage(i, j, ni, nj, nidx, force)
		if town[nidx] then return nil end
		local list = core[nidx]
		if not list then return 0 end
		local x, y, nx, ny = px + i * CELL, py + j * CELL, px + ni * CELL, py + nj * CELL
		local extra = 0
		for n = 1, #list do
			local t = list[n]
			local d, nd = dist2d(x, y, t.x, t.y), dist2d(nx, ny, t.x, t.y)
			if d >= t.interdit then
				if not (force and t.franchissable) then return nil end
				extra = extra + 100000 * t.units		-- le moins d'unites possible passe avant la distance
			elseif nd <= d then
				if not (force and t.franchissable) then return nil end
				extra = extra + 10
			end
		end
		return extra
	end

	-- 3) chemin le moins couteux depuis la position du pilote (Dijkstra)
	local start = RAYON * width + RAYON + 1
	local function search(force)
		local cost, from, done, visited, refused = { [start] = 0 }, {}, {}, {}, false
		local heap = {}
		heapPush(heap, 0, start)

		while #heap > 0 do
			local c, idx = heapPop(heap)
			if not done[idx] then
				done[idx] = true
				visited[#visited + 1] = idx
				local i = math.floor((idx - 1) / width) - RAYON
				local j = (idx - 1) % width - RAYON
				local alt = readCell(idx, i, j)

				for di = -1, 1 do
					for dj = -1, 1 do
						local ni, nj = i + di, j + dj
						if (di ~= 0 or dj ~= 0) and math.abs(ni) <= RAYON and math.abs(nj) <= RAYON then
							local nidx = (ni + RAYON) * width + nj + RAYON + 1
							if not done[nidx] then
								local nalt, wet, blocked = readCell(nidx, ni, nj)
								local extra = nil
								if not blocked then
									extra = passage(i, j, ni, nj, nidx, force)
									if not extra then refused = true end
								end
								if extra then
									local len = (di ~= 0 and dj ~= 0) and 1.414 or 1
									local move = len * (1 + ((threat[idx] or 0) + (threat[nidx] or 0)) / 2 + wet * 1.5) + extra
									if alt and nalt then
										if nalt > alt then
											move = move + (nalt - alt) / 100		-- monter coute cher
										else
											move = move + (alt - nalt) / 300
										end
									end
									local nc = c + move
									if not cost[nidx] or nc < cost[nidx] then
										cost[nidx] = nc
										from[nidx] = idx
										heapPush(heap, nc, nidx)
									end
								end
							end
						end
					end
				end
			end
		end
		return cost, from, visited, refused
	end

	local function cellXY(idx)
		return px + (math.floor((idx - 1) / width) - RAYON) * CELL, py + ((idx - 1) % width - RAYON) * CELL
	end

	-- sorties : bord de la grille ou abord d'une base amie
	local function exits(visited)
		local list = {}
		for n = 1, #visited do
			local idx = visited[n]
			local i = math.floor((idx - 1) / width) - RAYON
			local j = (idx - 1) % width - RAYON
			local x, y = cellXY(idx)
			if math.abs(i) == RAYON or math.abs(j) == RAYON or nearest(lists.friendBases, x, y) < DIST_BASE then
				list[#list + 1] = idx
			end
		end
		return list
	end

	local cost, from, visited, refused = search(false)
	local candidates, forced, trapped = visited, false, false
	if refused and #exits(visited) == 0 then
		-- encercle : passage force par le plus faible, sinon on reste sur place
		local fCost, fFrom, fVisited = search(true)
		local out = exits(fVisited)
		if #out > 0 then
			cost, from, candidates, forced = fCost, fFrom, out, true
		else
			candidates, trapped = { start }, true
		end
	end

	-- 4) choix de la destination
	local friendBorder = getBorder(pilot.sideName)
	local friends = (#lists.friendBases > 0) and lists.friendBases or lists.friendUnits
	readCell(start, 0, 0)
	local startAlt = altCache[start]
	local tooHigh = ceiling and startAlt and startAlt >= ceiling

	local bestScore, bestIdx = math.huge, start
	for n = 1, #candidates do
		local idx = candidates[n]
		local x, y = cellXY(idx)

		-- distance a la base (ou a l'element) ami, plus la distance a la frontiere tant qu'on est dehors.
		-- La valeur doit rester continue au passage de la frontiere, sinon le pilote s'arrete juste avant.
		local goal = 0
		if #friends > 0 then
			goal = math.min(200000, nearest(friends, x, y))
		end
		if friendBorder and not inPolygon(x, y, friendBorder) then
			goal = goal + distPolygon(x, y, friendBorder)
		end

		local score = cost[idx] + 3 * goal / 1000 + 3 * (threat[idx] or 0)
		if ceiling and altCache[idx] and altCache[idx] >= ceiling then
			score = score + 50 + (altCache[idx] - ceiling) / 20		-- descendre d'abord
		end

		if score < bestScore then
			bestScore, bestIdx = score, idx
		end
	end

	-- 5) remonte le chemin, puis avance dans la limite de la distance possible
	local path = { bestIdx }
	while from[path[1]] do
		table.insert(path, 1, from[path[1]])
	end

	local points, km, reached = {}, 0, 1
	local prevX, prevY = px, py
	for n = 1, #path do
		local idx = path[n]
		local x, y = cellXY(idx)
		local step = dist2d(prevX, prevY, x, y) / 1000
		if km + step > kmMax then break end
		km = km + step
		prevX, prevY = x, y
		reached = n
		points[#points + 1] = { x = x, y = y, alt = altCache[idx], threat = threat[idx] or 0 }
		if nearest(lists.friendBases, x, y) < DIST_BASE then break end
	end

	-- passage force : la journee ne se termine pas au milieu d'un coeur interdit
	if forced and core[path[reached]] then
		local last = reached
		while last > 1 and core[path[last]] do last = last - 1 end
		if last > 1 then
			while reached > last do
				local p = table.remove(points)
				local q = points[#points]
				km = km - dist2d(p.x, p.y, q.x, q.y) / 1000
				reached = reached - 1
			end
		else
			while reached < #path and core[path[reached]] do		-- on finit la traversee
				reached = reached + 1
				local x, y = cellXY(path[reached])
				km = km + dist2d(prevX, prevY, x, y) / 1000
				prevX, prevY = x, y
				points[#points + 1] = { x = x, y = y, alt = altCache[path[reached]], threat = threat[path[reached]] or 0 }
			end
		end
	end

	return {
		points = points,
		km = km,
		complete = reached == #path,
		tooHigh = tooHigh,
		destAlt = altCache[bestIdx],
		nbCells = #visited,
		forced = forced,
		trapped = trapped,
		unitsCrossed = forced and math.floor(cost[bestIdx] / 100000) or 0,
	}
end

-------------------------------------------------------------------------------------------------------
-- historique (debug)
-------------------------------------------------------------------------------------------------------
-- l'historique le plus recent : dossier courant, sinon les precedents (sans creer leurs dossiers)
local function loadHistory()
	local chunk, err = nil, nil
	for n = DebriefLogMission or tonumber(camp.mission) or 0, 1, -1 do
		local path = string.format("Debriefing/Mission_%02d/%s", n, HISTORY_NAME)
		local f = io.open(path, "r")
		if f then
			f:close()
			chunk, err = loadfile(path)
			break
		end
	end
	if err then walkLog("historique illisible : " .. tostring(err)) end
	if not chunk then return {} end
	local ok, data = pcall(chunk)
	if ok and type(data) == "table" then return data end
	walkLog("historique illisible : il repart de zero")
	return {}
end

local function saveHistory(history)
	local path = outputPath(HISTORY_NAME)
	local f = io.open(path, "w")
	if not f then
		walkLog("impossible d'ecrire " .. path)
		return
	end
	f:write("return {\n")
	for key, h in pairs(history) do
		f:write(string.format("\t[%q] = { version = %q, eject = %q, arrived = %s, points = {\n",
			key, h.version or "?", h.eject, tostring(h.arrived == true)))
		for _, p in ipairs(h.points) do
			local trace = {}
			for n, v in ipairs(p.trace or {}) do trace[n] = string.format("%.0f", v) end
			f:write(string.format("\t\t{ day = %d, mission = %d, x = %.0f, y = %.0f, alt = %s, menace = %.1f, trace = {%s} },\n",
				p.day, p.mission or 0, p.x, p.y, p.alt and string.format("%.0f", p.alt) or "nil", p.menace or 0,
				table.concat(trace, ",")))
		end
		f:write("\t} },\n")
	end
	f:write("}\n")
	f:close()
end

local function dateText(d)
	if type(d) ~= "table" then return "?" end
	return tostring(d.day) .. "/" .. tostring(d.month) .. "/" .. tostring(d.year)
end

local function pointText(label, p, extra)
	return string.format("  %-6s x=%.0f y=%.0f alt=%s menace=%.1f%s", label, p.x, p.y,
		p.alt and string.format("%.0f", p.alt) or "?", p.menace or 0, extra or "")
end

-- avance d'une journee depuis (x, y)
local function walkOneDay(sideName, x, y, lists, ceiling, water)
	local ghost = { sideName = sideName, pos = { x = x, y = y } }
	local enemyBorder = getBorder(DCS_ENI_Side[sideName])		-- zone jugee au depart de la journee
	local kmMax = KM_PAR_JOUR
	if enemyBorder and inPolygon(x, y, enemyBorder) then kmMax = KM_ZONE_ENNEMIE end
	local res = computeWalk(ghost, lists, ceiling, water, kmMax)
	local last = res.points[#res.points] or { x = x, y = y, threat = 0 }
	local trace = {}					-- chemin reellement suivi (x, y, x, y...), pour la carte
	for n = 1, #res.points do
		trace[#trace + 1] = res.points[n].x
		trace[#trace + 1] = res.points[n].y
	end
	local point = { x = last.x, y = last.y, alt = last.alt, menace = last.threat, trace = trace }
	local arrived = nearest(lists.friendBases, last.x, last.y) < DIST_BASE
	if res.forced then
		walkLog("  encercle : passage force au plus faible (" .. res.unitsCrossed .. " unite(s) sur le trajet)")
	elseif res.trapped then
		walkLog("  encercle : aucun passage, reste sur place")
	end
	return point, res.km, arrived
end

-------------------------------------------------------------------------------------------------------
-- carte SVG : nord en haut, 1 unite = 100 m
-------------------------------------------------------------------------------------------------------
local function saveMap(sideName, tracks, lists)
	local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
	for _, track in ipairs(tracks) do
		for _, p in ipairs(track.history) do
			minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
			minY, maxY = math.min(minY, p.y), math.max(maxY, p.y)
		end
	end
	if minX == math.huge then return end
	minX, maxX, minY, maxY = minX - 20000, maxX + 20000, minY - 20000, maxY + 20000

	local w, h = (maxY - minY) / 100, (maxX - minX) / 100
	local unit = math.max(w, h) / 500			-- epaisseur proportionnelle a la carte

	local function sx(p) return (p.y - minY) / 100 end
	local function sy(p) return (maxX - p.x) / 100 end

	local out = {}
	local function add(...) out[#out + 1] = string.format(...) end

	add('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %.0f %.0f" width="1200">', w, h)
	add('<rect width="%.0f" height="%.0f" fill="#f4f1e8"/>', w, h)

	for _, side in ipairs({ "blue", "red" }) do
		local poly = getBorder(side)
		if poly then
			local pts = {}
			for _, p in ipairs(poly) do pts[#pts + 1] = string.format("%.0f,%.0f", sx(p), sy(p)) end
			add('<polygon points="%s" fill="%s" fill-opacity="0.07" stroke="%s" stroke-width="%.1f"/>',
				table.concat(pts, " "), side, side, unit)
		end
	end

	for _, c in ipairs(lists.cities) do
		add('<circle cx="%.0f" cy="%.0f" r="%.0f" fill="purple" fill-opacity="0.25"/>', sx(c), sy(c), c.reach / 100)
		add('<circle cx="%.0f" cy="%.0f" r="%.0f" fill="purple" fill-opacity="0.08"/>', sx(c), sy(c), (c.reach + VILLE_COURONNE) / 100)
	end
	for _, t in ipairs(lists.threats) do
		add('<circle cx="%.0f" cy="%.0f" r="%.0f" fill="red" fill-opacity="0.12"/>', sx(t), sy(t), t.rayon / 100)
		add('<circle cx="%.0f" cy="%.0f" r="%.0f" fill="red" fill-opacity="0.2"/>', sx(t), sy(t), t.interdit / 100)
	end
	for _, b in ipairs(lists.friendBases) do
		add('<rect x="%.0f" y="%.0f" width="%.1f" height="%.1f" fill="blue"/>', sx(b) - 2 * unit, sy(b) - 2 * unit, 4 * unit, 4 * unit)
	end

	for _, track in ipairs(tracks) do
		local pts = {}
		for _, p in ipairs(track.history) do
			for k = 1, #(p.trace or {}), 2 do
				local q = { x = p.trace[k], y = p.trace[k + 1] }
				pts[#pts + 1] = string.format("%.0f,%.0f", sx(q), sy(q))
			end
			pts[#pts + 1] = string.format("%.0f,%.0f", sx(p), sy(p))
		end
		add('<polyline points="%s" fill="none" stroke="black" stroke-width="%.1f"/>', table.concat(pts, " "), unit)
		for _, p in ipairs(track.history) do
			add('<circle cx="%.0f" cy="%.0f" r="%.1f" fill="black"><title>J%d alt=%s</title></circle>',
				sx(p), sy(p), 1.5 * unit, p.day, tostring(p.alt))
			add('<text x="%.0f" y="%.0f" font-size="%.1f">J%d</text>', sx(p) + 2 * unit, sy(p), 6 * unit, p.day)
		end
		local name = tostring(track.name):gsub("&", "&amp;"):gsub("<", "&lt;")
		local first = track.history[1]
		add('<text x="%.0f" y="%.0f" font-size="%.1f" font-weight="bold">%s</text>', sx(first) + 2 * unit, sy(first) + 7 * unit, 6 * unit, name)
	end
	add('</svg>')

	local f = io.open(outputPath(MAP_NAME .. sideName .. ".svg"), "w")
	if f then
		f:write(table.concat(out, "\n"))
		f:close()
	end
end

-------------------------------------------------------------------------------------------------------
-- ecriture des positions
-------------------------------------------------------------------------------------------------------
-- met a jour une position existante, avec les doublons Vec3 lus par d'autres scripts
local function setPos(pos, x, y, alt)
	pos.x, pos.y, pos.z = x, y, alt or pos.z
	if pos.vec3x then pos.vec3x, pos.vec3y, pos.vec3z = x, pos.z, y end
	if pos.Vec3x then pos.Vec3x, pos.Vec3y, pos.Vec3z = x, pos.z, y end
	if pos.altiLand then pos.altiLand = pos.z end
	pos.surfaceType = 1				-- la marche ne finit jamais dans l'eau
end

-- champs a la racine (pilote deja copie dans targetlist pendant ce lancement, ou cible)
local function setRoot(t, x, y, alt)
	if t.x then t.x, t.y, t.z = x, y, alt or t.z end
	t.lat, t.lon, t.elevation, t.elevMax = nil, nil, nil, nil		-- recalcules par DC_UpdateTargetlist
end

-- la cible CSAR de targetlist garde sa propre position : on la recale sur le pilote
local function syncTarget(pilot)
	local p = pilot.pos
	for _, targets in pairs(targetlist or {}) do
		for _, target in pairs(targets) do
			if type(target) == "table" and target ~= pilot and target.name == pilot.name
				and target.x and dist2d(target.x, target.y, p.x, p.y) > 1 then
				walkLog(string.format("  cible targetlist recalee : x=%.0f y=%.0f -> x=%.0f y=%.0f", target.x, target.y, p.x, p.y))
				setRoot(target, p.x, p.y, p.z)
				if target.pos and target.pos ~= p then setPos(target.pos, p.x, p.y, p.z) end
			end
		end
	end
end

-------------------------------------------------------------------------------------------------------
-- lat / lon et MGRS de la nouvelle position
-------------------------------------------------------------------------------------------------------
local LL_FILE = "Active/LL_Positions.lua"
local LL_VOISINS = 12			-- points connus utilises autour du pilote
local LL_DIST_MAX = 150000		-- au-dela du point connu le plus proche, on n'estime pas (m)
local MGRS_TEST = "36W WB 000 543"	-- LatLonToMGRS(69, 33, 100) correct

-- tous les couples (x, y) <-> (lat, lon) deja donnes par DCS ; lu sans toucher a la globale LL_Positions
local function loadLL()
	local chunk = loadfile(LL_FILE)
	if not chunk then return nil end
	local env = {}
	setfenv(chunk, env)
	if not pcall(chunk) or type(env.LL_Positions) ~= "table" then return nil end
	local points = {}
	for _, list in pairs(env.LL_Positions) do
		for _, p in pairs(list) do
			if p.x and p.y and p.lat and p.lon then points[#points + 1] = p end
		end
	end
	return points
end

local function det3(a, b, c, d, e, f, g, h, i)
	return a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
end

-- plan ajuste sur les points voisins (les plus proches pesent le plus) : precision de l'ordre de la centaine de metres
local function estimateLL(points, x, y)
	local near = {}
	for n = 1, #points do
		local p = points[n]
		local d = dist2d(x, y, p.x, p.y)
		if d < 2 then return p.lat, p.lon, 0 end			-- position deja connue de DCS
		if #near < LL_VOISINS or d < near[#near].d then
			local k = #near + 1
			while k > 1 and near[k - 1].d > d do k = k - 1 end
			table.insert(near, k, { d = d, p = p })
			near[LL_VOISINS + 1] = nil
		end
	end
	if #near < 3 or near[1].d > LL_DIST_MAX then return nil end

	local w, u, v, uu, uv, vv = 0, 0, 0, 0, 0, 0
	local la, lau, lav, lo, lou, lov = 0, 0, 0, 0, 0, 0
	for _, e in ipairs(near) do
		local du, dv = (e.p.x - x) / 1000, (e.p.y - y) / 1000
		local k = 1 / (1 + (e.d / 1000) ^ 2 / 100)
		w, u, v = w + k, u + k * du, v + k * dv
		uu, uv, vv = uu + k * du * du, uv + k * du * dv, vv + k * dv * dv
		la, lau, lav = la + k * e.p.lat, lau + k * du * e.p.lat, lav + k * dv * e.p.lat
		lo, lou, lov = lo + k * e.p.lon, lou + k * du * e.p.lon, lov + k * dv * e.p.lon
	end
	local d = det3(w, u, v, u, uu, uv, v, uv, vv)
	if math.abs(d) < 1e-6 then return nil end			-- points alignes
	-- valeur du plan au pilote (du = dv = 0)
	return det3(la, u, v, lau, uu, uv, lav, uv, vv) / d,
		det3(lo, u, v, lou, uu, uv, lov, uv, vv) / d,
		near[1].d
end

-- "36W WB 000 543" -> meme forme que la grille donnee par DCS
local function gridFromLL(lat, lon)
	local zone, square, e, n = string.match(LatLonToMGRS(lat, lon, 100), "^(%d+%a) (%a%a) (%d+) (%d+)$")
	if not zone then return nil end
	return { UTMZone = zone, MGRSDigraph = square, Easting = tonumber(e) * 100, Northing = tonumber(n) * 100 }
end

local function setCoords(t, lat, lon, grid)
	t.lat, t.lon = lat, lon
	if grid then
		t.grid = { UTMZone = grid.UTMZone, MGRSDigraph = grid.MGRSDigraph, Easting = grid.Easting, Northing = grid.Northing }
		t.MGRS_Chute_1km = GetFuzzyMGRS(grid, 1000)
		t.MGRS_Chute_10KM = GetFuzzyMGRS(grid, 10000)
		t.testMGRS = LatLonToMGRS(lat, lon, 100)
	end
end

-- pour un pilote qui a marche : pilote et cible CSAR
local function initCoords(ctx)
	if ctx.points == nil then
		ctx.points = loadLL() or false
		if not ctx.points then
			problem("Active/LL_Positions.lua absent ou illisible : lat/lon et MGRS non mis a jour")
		end
		local ok, text = pcall(LatLonToMGRS, 69, 33, 100)
		ctx.mgrs = ok and text == MGRS_TEST and GetFuzzyMGRS ~= nil
		if not ctx.mgrs then
			problem("FUNC_Coordinates.lua pas a jour (LatLonToMGRS) : MGRS non mis a jour")
		end
	end
	return ctx.points
end

local function updateCoords(ctx, pilot)
	if not initCoords(ctx) then return end

	local lat, lon, ecart = estimateLL(ctx.points, pilot.pos.x, pilot.pos.y)
	if not lat then
		problem("pas assez de points LL autour de " .. tostring(pilot.name) .. " : lat/lon et MGRS non mis a jour")
		return
	end
	local grid = ctx.mgrs and gridFromLL(lat, lon) or nil
	setCoords(pilot, lat, lon, grid)
	for _, targets in pairs(targetlist or {}) do
		for _, target in pairs(targets) do
			if type(target) == "table" and target ~= pilot and target.name == pilot.name then
				setCoords(target, lat, lon, grid)
			end
		end
	end
	walkLog(string.format("  lat=%.5f lon=%.5f MGRS=%s (point connu le plus proche : %.1f km)",
		lat, lon, grid and pilot.MGRS_Chute_1km or "inchange", ecart / 1000))
end

-------------------------------------------------------------------------------------------------------
-- un pilote
-------------------------------------------------------------------------------------------------------
local function sideData(ctx, sideName)
	local side = ctx.sides[sideName]
	if side then return side end
	local threats, friendBases, friendUnits, cities = buildLists(sideName)
	side = { lists = { threats = threats, friendBases = friendBases, friendUnits = friendUnits, cities = cities }, tracks = {} }
	side.ceiling, side.ceilingName = sideCeiling(sideName)
	ctx.sides[sideName] = side
	walkLog("Camp " .. sideName .. " : " .. #threats .. " menaces, " .. #friendBases .. " bases amies, " .. #cities .. " ville(s) interdite(s), plafond vise "
		.. tostring(side.ceiling) .. " m (" .. tostring(side.ceilingName) .. ")")
	if not getBorder(sideName) then problem("pas de frontiere camp.boundary pour le camp " .. sideName) end
	if not side.ceiling then walkLog("  pas d'helico SAR/CSAR dans le camp " .. sideName .. " : pas de limite d'altitude") end
	return side
end

local function walkPilot(ctx, sideName, zoneName, pilot)
	local name = tostring(pilot.name)
	local surface = pilot.pos and pilot.pos.surfaceType
	local reason = nil
	if pilot.status ~= "EVAC_possible" and pilot.status ~= "MIA" then
		reason = "statut " .. tostring(pilot.status)
	elseif pilot.embarked then
		reason = "embarque"
	elseif not (pilot.pos and pilot.pos.x and pilot.pos.y) then
		reason = "pas de position"
	elseif surface == 2 or surface == 3 then
		reason = "dans l'eau"
	end
	if reason then
		walkLog("ignore : " .. name .. " (" .. reason .. ")")
		return
	end

	local ok, seconds = pcall(SecondsBetween, camp.date, pilot.date)
	if not ok or type(seconds) ~= "number" then
		problem("date d'ejection illisible, pilote immobile : " .. name)
		return
	end
	local days = math.floor(seconds / 86400)
	-- premier passage : au plus un jour de retard (pas de grand bond pour les pilotes deja anciens)
	local walkDay = pilot.walkDay or math.max(0, days - 1)

	local x, y = pilot.pos.x, pilot.pos.y
	local startAlt, _, inWater = terrainAt(ctx.water, x, y)
	if not startAlt then
		problem("pilote hors de la grille de relief, immobile : " .. name)
		return
	end
	if inWater then
		walkLog("ignore : " .. name .. " (case d'eau)")
		return
	end

	local side = sideData(ctx, sideName)
	local eject = dateText(pilot.date)
	local key = sideName .. "/" .. name

	-- historique : on retire ce qui depasse le dernier jour applique (partie rejouee)
	local h = ctx.history[key]
	if h then
		while #h.points > 0 and h.points[#h.points].day > walkDay do
			table.remove(h.points)
			h.arrived = false
		end
	end
	local last = h and h.points[#h.points]
	if not last or h.version ~= HISTORY_VERSION or h.eject ~= eject or dist2d(last.x, last.y, x, y) > 100 then
		h = { version = HISTORY_VERSION, eject = eject, arrived = false, points = {
			{ day = walkDay, mission = camp.mission, x = x, y = y, alt = pilot.pos.z or startAlt,
				menace = threatAt(side.lists.threats, x, y) } } }
		ctx.history[key] = h
	end

	walkLog("")
	walkLog(string.format("%s [%s] %s | ejecte le %s (J+%d) | applique jusqu'a J+%d | x=%.0f y=%.0f",
		name, tostring(zoneName), pilot.status, eject, days, walkDay, x, y))

	local todo = math.min(JOURS_RATTRAPAGE, days - walkDay)
	local city = cityAt(side.lists.cities, x, y)
	if todo <= 0 then
		walkLog("  aucun jour nouveau : pas de deplacement")
	elseif city then
		walkLog("  dans la ville " .. city .. " : ne marche pas")
	else
		local points, km = {}, 0
		local cx, cy = x, y
		for n = 1, todo do
			if nearest(side.lists.friendBases, cx, cy) < DIST_BASE then break end
			local point, dayKm = walkOneDay(sideName, cx, cy, side.lists, side.ceiling, ctx.water)
			point.day = days - todo + n
			point.mission = camp.mission
			points[#points + 1] = point
			cx, cy, km = point.x, point.y, km + dayKm
			walkLog(pointText("J" .. point.day, point, string.format("  (%.1f km)", dayKm)))
		end

		-- tout est calcule : on applique
		for _, point in ipairs(points) do h.points[#h.points + 1] = point end
		pilot.walkDay = days
		if km > 0 then
			local final = points[#points]
			setPos(pilot.pos, final.x, final.y, final.alt)
			setRoot(pilot, final.x, final.y, final.alt)
			pilot.walked = true
			local text = string.format("MARCHE : %s J+%d -> J+%d, %.1f km, x=%.0f y=%.0f -> x=%.0f y=%.0f alt=%s",
				name, walkDay, days, km, x, y, final.x, final.y, tostring(final.alt))
			walkLog("  " .. text)
			if EjectedPilotJournal then EjectedPilotJournal("  " .. text) end
			ctx.moved = ctx.moved + 1
		else
			walkLog("  -> reste sur place (rien de mieux autour, ou deja pres d'une base amie)")
		end
		h.arrived = nearest(side.lists.friendBases, pilot.pos.x, pilot.pos.y) < DIST_BASE
		if h.arrived then walkLog("  -> arrive pres d'une base amie") end
	end

	if pilot.walked then
		syncTarget(pilot)
		updateCoords(ctx, pilot)
	end
	side.tracks[#side.tracks + 1] = { name = pilot.name, history = h.points }
end

-------------------------------------------------------------------------------------------------------
-- programme principal
-------------------------------------------------------------------------------------------------------
-- rend le nom de ce qui manque, ou nil
local function missingData()
	if not camp then return "camp" end
	if not camp.date then return "camp.date" end
	if not camp.theatre then return "camp.theatre" end
	if not SecondsBetween then return "SecondsBetween" end
	if not DCS_ENI_Side then return "DCS_ENI_Side" end
	if not oob_ground then return "oob_ground" end
	if not db_airbases then return "db_airbases" end
	return nil
end

local function walkAllPilots()
	walkLog("=== Mission " .. tostring(camp and camp.mission) .. " | " .. dateText(camp and camp.date)
		.. " | ecrit le " .. os.date("%Y-%m-%d %H:%M:%S") .. " ===")

	if AcceptedMission == false then
		walkLog("debriefing pas encore accepte : aucun deplacement")
		return
	end
	if not camp_ZoneSAR then
		walkLog("camp_ZoneSAR absent : aucun pilote")
		return
	end
	local missing = missingData()
	if missing then
		problem("donnee manquante (" .. missing .. ") : les pilotes ne marchent pas")
		return
	end
	if ReliefAround == nil then Include("UTIL_Relief.lua") end
	if not LoadRelief(camp.theatre) then
		problem("relief absent pour " .. tostring(camp.theatre) .. " (DATA/DCE_ReliefData_" .. tostring(camp.theatre)
			.. ".lua) : les pilotes ne marchent pas")
		return
	end
	local water = findWaterData()
	walkLog("theatre " .. tostring(camp.theatre) .. " | eau : " .. (water and "scan" or "mer seulement"))
	if not water then
		problem("grille de relief sans donnees d'eau : les lacs ne sont pas detectes")
	end

	local ctx = { water = water, history = loadHistory(), sides = {}, moved = 0 }
	local nbPilots = 0
	local t0 = os.clock()

	for _, sideName in ipairs({ "blue", "red" }) do
		for zoneName, zone in pairs(camp_ZoneSAR[sideName] or {}) do
			for _, pilot in ipairs(zone) do
				nbPilots = nbPilots + 1
				local ok, err = pcall(walkPilot, ctx, sideName, zoneName, pilot)
				if not ok then problem("erreur sur " .. tostring(pilot.name) .. " : " .. tostring(err)) end
			end
		end
	end

	if journalWalk then
		saveHistory(ctx.history)
		for sideName, side in pairs(ctx.sides) do
			local ok, err = pcall(saveMap, sideName, side.tracks, side.lists)
			if not ok then problem("carte " .. sideName .. " : " .. tostring(err)) end
		end
	end
	walkLog("")
	walkLog(string.format("%d pilote(s) examine(s), %d deplace(s), %.2f s", nbPilots, ctx.moved, os.clock() - t0))
	print("EjectedPilotWalk : " .. ctx.moved .. " pilote(s) deplace(s) sur " .. nbPilots)
end

-------------------------------------------------------------------------------------------------------
-- position annoncee : ce que l'etat-major croit savoir
-------------------------------------------------------------------------------------------------------
local function announcePilot(ctx, pilot)
	if pilot.status ~= "EVAC_possible" and pilot.status ~= "MIA" then return false end
	if pilot.embarked or not (pilot.pos and pilot.pos.x and pilot.pos.y) then return false end

	local ok, seconds = pcall(SecondsBetween, camp.date, pilot.date)
	if not ok or type(seconds) ~= "number" then
		problem("date d'ejection illisible, pas de position annoncee : " .. tostring(pilot.name))
		return false
	end
	local days = math.floor(seconds / 86400)

	-- le tirage est memorise : il ne change pas quand le script repasse le meme jour
	local a = pilot.posAnnonce
	if not (a and a.day == days and a.dx and a.dy) then
		local dist, angle = math.random(0, ECART_ANNONCE_MAX), math.random() * 2 * math.pi
		a = { day = days, dx = dist * math.cos(angle), dy = dist * math.sin(angle) }
	end
	-- recalculee a chaque passage : suit le pilote s'il a marche depuis
	a.x, a.y = pilot.pos.x + a.dx, pilot.pos.y + a.dy

	a.lat, a.lon, a.MGRS_Chute_1km, a.MGRS_Chute_10KM = nil, nil, nil, nil
	if initCoords(ctx) then
		a.lat, a.lon = estimateLL(ctx.points, a.x, a.y)
		local grid = a.lat and ctx.mgrs and gridFromLL(a.lat, a.lon) or nil
		if grid then
			a.MGRS_Chute_1km = GetFuzzyMGRS(grid, 1000)
			a.MGRS_Chute_10KM = GetFuzzyMGRS(grid, 10000)
		end
	end
	pilot.posAnnonce = a

	walkLog(string.format("annonce J+%d : %s | ecart %.0f m | reel x=%.0f y=%.0f | annonce x=%.0f y=%.0f MGRS=%s",
		days, tostring(pilot.name), math.sqrt(a.dx ^ 2 + a.dy ^ 2), pilot.pos.x, pilot.pos.y, a.x, a.y,
		tostring(a.MGRS_Chute_1km or "?")))
	return true
end

local function announcePositions()
	if AcceptedMission == false or not camp_ZoneSAR then return end
	if not (camp and camp.date and SecondsBetween) then return end		-- deja signale par la marche

	local ctx, nb = {}, 0
	walkLog("")
	for _, sideName in ipairs({ "blue", "red" }) do
		for _, zone in pairs(camp_ZoneSAR[sideName] or {}) do
			for _, pilot in ipairs(zone) do
				local ok, done = pcall(announcePilot, ctx, pilot)
				if not ok then
					problem("position annoncee, " .. tostring(pilot.name) .. " : " .. tostring(done))
				elseif done then
					nb = nb + 1
				end
			end
		end
	end
	walkLog(nb .. " position(s) annoncee(s)")
end

-------------------------------------------------------------------------------------------------------
-- controle des cibles juste avant la generation (appele par ATO_Generator.lua)
-- une cible "Ejected Pilot" doit etre a la position du pilote de camp_ZoneSAR ; on corrige et on trace
-------------------------------------------------------------------------------------------------------
function EjectedPilotSyncTargets(source)
	if type(camp_ZoneSAR) ~= "table" or type(targetlist) ~= "table" then return end

	local pilots = {}
	for sideName, zones in pairs(camp_ZoneSAR) do
		pilots[sideName] = {}
		for _, zone in pairs(zones) do
			for _, pilot in pairs(zone) do
				if type(pilot) == "table" and pilot.name then pilots[sideName][pilot.name] = pilot end
			end
		end
	end

	walkLog("--- controle des cibles avant generation (" .. tostring(source) .. ") ---")
	local nbStale, nbOut = 0, 0
	for sideName, targets in pairs(targetlist) do
		local seen = {}
		for i = #targets, 1, -1 do
			local target = targets[i]
			if type(target) == "table" and target.type == "Ejected Pilot" then
				local name = tostring(target.name)
				local pilot = pilots[sideName] and pilots[sideName][target.name]
				if seen[name] then walkLog("  DOUBLON de cible : " .. name) end
				seen[name] = true

				if not pilot then
					walkLog("  cible sans pilote dans camp_ZoneSAR (laissee) : " .. name)
				elseif pilot.status == "rescued" or pilot.status == "POW" or pilot.status == "dead" or pilot.status == "error" then
					walkLog("  cible retiree, pilote " .. pilot.status .. " : " .. name)
					table.remove(targets, i)
					nbOut = nbOut + 1
				elseif pilot.pos and pilot.pos.x and pilot.pos.y then
					local p = pilot.pos
					local posX = target.pos and target.pos.x
					local posY = target.pos and target.pos.y
					if not (target.x and target.y)
						or dist2d(target.x, target.y, p.x, p.y) > 1
						or (posX and posY and dist2d(posX, posY, p.x, p.y) > 1) then
						walkLog(string.format("  PERIMEE, corrigee : %s | cible x=%.0f y=%.0f | pos x=%.0f y=%.0f | pilote x=%.0f y=%.0f",
							name, target.x or 0, target.y or 0, posX or 0, posY or 0, p.x, p.y))
						if target ~= pilot then
							setRoot(target, p.x, p.y, p.z)
							if target.pos and target.pos ~= p then setPos(target.pos, p.x, p.y, p.z) end
							target.lat, target.lon = pilot.lat, pilot.lon
						end
						nbStale = nbStale + 1
					else
						walkLog(string.format("  ok : %s x=%.0f y=%.0f", name, p.x, p.y))
					end
				end
			end
		end
	end

	if (nbStale > 0 or nbOut > 0) and AddLog then
		AddLog("Marche des pilotes : avant generation, " .. nbStale .. " cible(s) perimee(s) corrigee(s), " .. nbOut .. " retiree(s)")
	end
	saveLog()
end

local ok, err = pcall(walkAllPilots)
if not ok then problem("ERREUR : " .. tostring(err)) end
ok, err = pcall(announcePositions)
if not ok then problem("ERREUR position annoncee : " .. tostring(err)) end
pcall(saveLog)
