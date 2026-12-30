--For easy reference to x-y coordinates, create Refpoints from Init/camp_zones.lua and trigger zones in base_mission
--Initiated by MAIN_NextMission.lua
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["DC_Refpoints.lua"] = "1.4.0"
-------------------------------------------------------------------------------------------------------
--Priorite : Init/camp_zones.lua (ecrit par DCE_Manager), puis base_mission en dernier recours.
--camp_zones.lua est seulement LU, jamais reecrit.
--Globales creees :
--  Refpoint[nom]     = { x, y }                  comme avant
--  CampZones[nom]    = zone de camp_zones        (table vide si pas de fichier)
--  RefpointZone[nom] = zone de camp_zones        (aussi par les anciens noms de origin)
--Journal : Debug/CampZones.log
-------------------------------------------------------------------------------------------------------
if Debug.debug then
	print("START DC_Refpoints.lua "..versionDCE["DC_Refpoints.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

local zonesPath = "Init/camp_zones.lua"
local logPath = "Debug/CampZones.log"
local lineTolerance = 100		--m : distance maxi pour etre "sur" un point, une ligne ou un pattern
local logLines = {}

local function zoneLog(msg)
	logLines[#logLines + 1] = tostring(msg)
end

local function writeLog()
	local f = io.open(logPath, "w")
	if f then
		f:write(table.concat(logLines, "\n").."\n")
		f:close()
	end
end

--cles triees : meme resultat a chaque generation
local function sortedNames(t)
	local names = {}
	for name in pairs(t) do names[#names + 1] = name end
	table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
	return names
end

local function isNumber(v)
	return type(v) == "number"
end

local function validPoints(points, minimum)
	if type(points) ~= "table" or #points < minimum then return false end
	for i = 1, #points do
		if type(points[i]) ~= "table" or not isNumber(points[i].x) or not isNumber(points[i].y) then
			return false
		end
	end
	return true
end

--la forme a-t-elle tous ses champs ?
local function validShape(zone)
	local shape = zone.shape
	if shape == "point" then return true end
	if shape == "line" then return validPoints(zone.points, 2) end
	if shape == "polygon" then return validPoints(zone.points, 3) end
	if shape == "circle" then return isNumber(zone.radius) and zone.radius > 0 end
	if shape == "oval" then
		return isNumber(zone.radius) and zone.radius > 0 and isNumber(zone.radius2) and zone.radius2 > 0
	end
	if shape == "pattern" then
		return isNumber(zone.axis) and isNumber(zone.length) and zone.length > 0
	end
	return false
end

--lecture seule du fichier, dans un environnement a part
local function readCampZones()
	local f = io.open(zonesPath, "rb")
	if not f then
		zoneLog("Pas de "..zonesPath.." : seules les zones de base_mission sont utilisees")
		return {}
	end
	local text = f:read("*a")
	f:close()

	if string.sub(text, 1, 3) == "\239\187\191" then text = string.sub(text, 4) end	--BOM UTF-8

	local chunk, err = loadstring(text, "@"..zonesPath)
	local env = {}
	if chunk then
		setfenv(chunk, env)
		local ok, runErr = pcall(chunk)
		if not ok then chunk, err = nil, runErr end
	end

	if not chunk or type(env.camp_zones) ~= "table" then
		local msg = "DC_Refpoints : "..zonesPath.." illisible, zones de base_mission utilisees : "..tostring(err or "table camp_zones absente")
		zoneLog(msg)
		AddLog(msg)
		return {}
	end

	local zones = {}
	for _, name in ipairs(sortedNames(env.camp_zones)) do
		local zone = env.camp_zones[name]
		if type(zone) ~= "table" or not isNumber(zone.x) or not isNumber(zone.y) then
			zoneLog("IGNOREE |"..tostring(name).."| : x ou y absent")
			AddLog("DC_Refpoints : zone |"..tostring(name).."| sans x/y dans camp_zones.lua, ignoree")
		else
			if not validShape(zone) then
				zoneLog("ATTENTION |"..name.."| : forme |"..tostring(zone.shape).."| incomplete ou inconnue, traitee comme un point")
				AddLog("DC_Refpoints : zone |"..name.."| forme incomplete dans camp_zones.lua, traitee comme un point")
				zone.shape = "point"
			end
			zone.name = name		--en memoire seulement
			zones[name] = zone
		end
	end
	return zones
end


-------------------------------------------------------------------------------------------------------
-- Geometrie (x = nord, y = est, caps en degres, 0 = nord, 90 = est)
-------------------------------------------------------------------------------------------------------

local function distanceToSegment(x, y, a, b)
	local dx, dy = b.x - a.x, b.y - a.y
	local len2 = dx * dx + dy * dy
	local t = 0
	if len2 > 0 then
		t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / len2))
	end
	local ex, ey = x - (a.x + t * dx), y - (a.y + t * dy)
	return math.sqrt(ex * ex + ey * ey)
end

local function isInPolygon(x, y, points)
	local inside = false
	local j = #points
	for i = 1, #points do
		local a, b = points[i], points[j]
		if (a.y > y) ~= (b.y > y) and x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then
			inside = not inside
		end
		j = i
	end
	return inside
end

--les 2 stations d'un pattern : la 1 est dans l'axe (depuis le centre), la 2 a l'oppose
function CampZoneStations(zone)
	local a = math.rad(zone.axis)
	local half = zone.length / 2
	local dx, dy = math.cos(a) * half, math.sin(a) * half
	return { x = zone.x + dx, y = zone.y + dy }, { x = zone.x - dx, y = zone.y - dy }
end

--le point est-il dans la zone ?
--oval : radius est suivant l'axe "angle", radius2 est perpendiculaire
function IsInCampZone(zone, x, y)
	local shape = zone.shape

	if shape == "circle" then
		local dx, dy = x - zone.x, y - zone.y
		return dx * dx + dy * dy <= zone.radius * zone.radius

	elseif shape == "oval" then
		local a = math.rad(zone.angle or 0)
		local dx, dy = x - zone.x, y - zone.y
		local u = dx * math.cos(a) + dy * math.sin(a)
		local v = -dx * math.sin(a) + dy * math.cos(a)
		return (u / zone.radius) ^ 2 + (v / zone.radius2) ^ 2 <= 1

	elseif shape == "polygon" then
		return isInPolygon(x, y, zone.points)

	elseif shape == "line" then
		for i = 1, #zone.points - 1 do
			if distanceToSegment(x, y, zone.points[i], zone.points[i + 1]) <= lineTolerance then return true end
		end
		return false

	elseif shape == "pattern" then
		local s1, s2 = CampZoneStations(zone)
		return distanceToSegment(x, y, s1, s2) <= lineTolerance
	end

	local dx, dy = x - zone.x, y - zone.y
	return dx * dx + dy * dy <= lineTolerance * lineTolerance
end

local function pointBetween(a, b, t)
	return { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }
end

--un point au hasard dans la zone
function RandomPointInCampZone(zone)
	local shape = zone.shape

	if shape == "circle" or shape == "oval" then
		--sqrt : repartition uniforme sur la surface
		local r = math.sqrt(math.random())
		local t = math.random() * 2 * math.pi
		local u = r * math.cos(t) * zone.radius
		local v = r * math.sin(t) * (shape == "oval" and zone.radius2 or zone.radius)
		local a = math.rad(shape == "oval" and zone.angle or 0)
		return { x = zone.x + u * math.cos(a) - v * math.sin(a), y = zone.y + u * math.sin(a) + v * math.cos(a) }

	elseif shape == "polygon" then
		local points = zone.points
		local minX, maxX, minY, maxY = points[1].x, points[1].x, points[1].y, points[1].y
		for i = 2, #points do
			minX = math.min(minX, points[i].x)
			maxX = math.max(maxX, points[i].x)
			minY = math.min(minY, points[i].y)
			maxY = math.max(maxY, points[i].y)
		end
		for _ = 1, 200 do
			local x = minX + math.random() * (maxX - minX)
			local y = minY + math.random() * (maxY - minY)
			if isInPolygon(x, y, points) then return { x = x, y = y } end
		end
		AddLog("DC_Refpoints : pas de point trouve dans le polygone |"..tostring(zone.name).."|, centre utilise")

	elseif shape == "line" then
		--tirage proportionnel a la longueur de chaque troncon
		local lengths, total = {}, 0
		for i = 1, #zone.points - 1 do
			local dx = zone.points[i + 1].x - zone.points[i].x
			local dy = zone.points[i + 1].y - zone.points[i].y
			lengths[i] = math.sqrt(dx * dx + dy * dy)
			total = total + lengths[i]
		end
		local d = math.random() * total
		for i = 1, #lengths do
			if d <= lengths[i] and lengths[i] > 0 then
				return pointBetween(zone.points[i], zone.points[i + 1], d / lengths[i])
			end
			d = d - lengths[i]
		end

	elseif shape == "pattern" then
		local s1, s2 = CampZoneStations(zone)
		return pointBetween(s1, s2, math.random())
	end

	return { x = zone.x, y = zone.y }
end


-------------------------------------------------------------------------------------------------------
-- Formes transformees en liste de points
-------------------------------------------------------------------------------------------------------

local function copyPoints(points)
	local list = {}
	for i = 1, #points do list[i] = { x = points[i].x, y = points[i].y } end
	return list
end

--cercle ou ovale -> polygone (36 cotes par defaut)
local function ringPoints(zone, count)
	count = count or 36
	local r2 = (zone.shape == "oval") and zone.radius2 or zone.radius
	local a = math.rad((zone.shape == "oval") and zone.angle or 0)
	local list = {}
	for i = 0, count - 1 do
		local t = math.rad(i * 360 / count)
		local u, v = math.cos(t) * zone.radius, math.sin(t) * r2
		list[#list + 1] = { x = zone.x + u * math.cos(a) - v * math.sin(a), y = zone.y + u * math.sin(a) + v * math.cos(a) }
	end
	return list
end


-------------------------------------------------------------------------------------------------------
-- Zones designees par leurs noms (nom de zone ou anciens noms de trigger zones)
-------------------------------------------------------------------------------------------------------

--la zone camp_zones designee par la liste de noms, ou nil
--plusieurs noms : ils doivent couvrir TOUS les anciens noms d'une meme zone (sinon on garde les points)
function CampZoneFromNames(names)
	if type(names) ~= "table" then names = { names } end
	local zone, count, seen = nil, 0, {}
	for _, name in ipairs(names) do
		if name ~= "" then
			local z = RefpointZone[name]
			if not z or (zone and z ~= zone) then return nil end
			zone = z
			if not seen[name] then
				seen[name] = true
				count = count + 1
			end
		end
	end
	if not zone or (count == 1 and #names == 1) then return zone end

	local oldCount, oldSeen = 0, {}
	for _, o in ipairs(zone.origin or {}) do
		if o.name and not oldSeen[o.name] then
			oldSeen[o.name] = true
			oldCount = oldCount + 1
		end
	end
	if count >= oldCount then return zone end
	return nil
end

--points de navigation des navires (utilise par DC_NavalEnvironment)
function CampZonePoly(names)
	local zone = CampZoneFromNames(names)
	if zone then
		if zone.shape == "polygon" then return copyPoints(zone.points) end		--ordre des sommets conserve
		if zone.shape == "circle" or zone.shape == "oval" then return ringPoints(zone, 8) end		--8 points suffisent aux navires
		if zone.shape == "line" then return copyPoints({ zone.points[1], zone.points[#zone.points] }) end
		if zone.shape == "pattern" then
			local s1, s2 = CampZoneStations(zone)
			return { s1, s2 }
		end
		return { { x = zone.x, y = zone.y } }
	end

	--ancien fonctionnement : une liste de points
	local poly = {}
	for _, name in ipairs(names) do
		if Refpoint[name] then poly[#poly + 1] = Refpoint[name] end
	end

	if #poly >= 3 then
		--tri par angle autour du centre : les cotes du polygone ne se croisent pas
		local cx, cy = 0, 0
		for i = 1, #poly do
			cx = cx + poly[i].x
			cy = cy + poly[i].y
		end
		cx, cy = cx / #poly, cy / #poly
		table.sort(poly, function(a, b)
			local angleA = math.atan2(a.y - cy, a.x - cx)
			local angleB = math.atan2(b.y - cy, b.x - cx)
			if angleA ~= angleB then return angleA < angleB end
			return (a.x - cx)^2 + (a.y - cy)^2 < (b.x - cx)^2 + (b.y - cy)^2
		end)
	elseif #poly == 2 and math.random(1, 2) == 2 then
		poly[1], poly[2] = poly[2], poly[1]		--point de depart au hasard
	end
	return poly
end


-------------------------------------------------------------------------------------------------------
-- Zones d'exclusion (AvoidanceZone)
--   cercle   -> groundthreats, comme avant
--   polygone -> AvoidPolygons, pris en compte par le calcul de route uniquement
-------------------------------------------------------------------------------------------------------

AvoidPolygons = { blue = {}, red = {} }

--forbidden : camp qui doit eviter la zone ("blue", "red", sinon les deux)
local function addExclusion(name, forbidden, x, y, radius, points)
	local minAlt, maxAlt = 0, 30000
	if string.find(name, "Low") then maxAlt = 3000
	elseif string.find(name, "High") then minAlt = 3000 end

	local sides = { "red", "blue" }								--menaces du camp oppose a celui qui evite
	if forbidden == "blue" then sides = { "red" }
	elseif forbidden == "red" then sides = { "blue" } end

	local range = radius
	if points then
		range = 0												--cercle qui englobe tout le polygone
		for i = 1, #points do
			local dx, dy = points[i].x - x, points[i].y - y
			range = math.max(range, math.sqrt(dx * dx + dy * dy))
		end
	end

	local entry = {
		type = "TriggerZone", class = "AvoidanceZone", name = name,
		level = 1000, SEAD_offset = 0, x = x, y = y, range = range,
		night = true, elevation = 20000, min_alt = minAlt, max_alt = maxAlt,
		poly = points,
	}
	for _, side in ipairs(sides) do
		table.insert(points and AvoidPolygons[side] or groundthreats[side], entry)
	end
end

--appele par ATO_ThreatEvaluation
function AddExclusionZones()
	AvoidPolygons = { blue = {}, red = {} }

	for _, name in ipairs(sortedNames(CampZones)) do
		local zone = CampZones[name]
		if zone.type == "exclusion" then
			if zone.shape == "circle" then
				addExclusion(name, zone.side, zone.x, zone.y, zone.radius)
			elseif zone.shape == "polygon" then
				addExclusion(name, zone.side, zone.x, zone.y, nil, zone.points)
			elseif zone.shape == "oval" then
				addExclusion(name, zone.side, zone.x, zone.y, nil, ringPoints(zone))
			else
				AddLog("DC_Refpoints : zone d'exclusion |"..name.."| de forme "..zone.shape..", ignoree")
			end
		end
	end

	--base_mission : seulement les zones absentes de camp_zones
	for _, zone in pairs(mission.triggers.zones) do
		if string.find(zone.name, "AvoidanceZone") and not CampZones[zone.name] and not RefpointZone[zone.name] then
			local forbidden = "common"
			if string.find(zone.name, "Blue") then forbidden = "blue"
			elseif string.find(zone.name, "Red") then forbidden = "red" end

			if type(zone.verticies) == "table" and #zone.verticies >= 3 then
				addExclusion(zone.name, forbidden, zone.x, zone.y, nil, zone.verticies)
			else
				addExclusion(zone.name, forbidden, zone.x, zone.y, zone.radius)
			end
		end
	end
end

--appele par ATO_RG_10_Threats : ajoute les polygones au contexte de menaces d'une route
function AddAvoidPolygonsTo(ctx, enemySide)
	local alts = { ctx.hCruise }
	if ctx.hAttack ~= ctx.hCruise then alts[2] = ctx.hAttack end

	for _, zone in ipairs(AvoidPolygons[enemySide] or {}) do
		for _, alt in ipairs(alts) do
			if zone.min_alt <= alt and zone.max_alt >= alt then
				table.insert(ctx.ground[alt], {
					class = zone.class, type = zone.type, x = zone.x, y = zone.y, range = zone.range,
					level = zone.level, SEAD_offset = zone.SEAD_offset, max_alt = zone.max_alt, poly = zone.poly,
				})
			end
		end
	end
end

local function segmentsCross(a, b, c, d)
	local function side(p, q, r)
		return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
	end
	return side(a, b, c) * side(a, b, d) < 0 and side(c, d, a) * side(c, d, b) < 0
end

--appele par GetTangentDistance : 0 si le segment touche le polygone, sinon "hors de portee"
function PolygonThreatDistance(p1, p2, threat)
	local points = threat.poly
	if isInPolygon(p1.x, p1.y, points) or isInPolygon(p2.x, p2.y, points) then return 0 end
	local j = #points
	for i = 1, #points do
		if segmentsCross(p1, p2, points[j], points[i]) then return 0 end
		j = i
	end
	return threat.range
end

function IsInThreatPolygon(point, threat)
	return isInPolygon(point.x, point.y, threat.poly)
end

--distance depuis A au cap "heading" avant d'entrer dans le polygone (0 = deja dedans)
function PolygonDistanceAlong(A, heading, threat)
	local points = threat.poly
	if isInPolygon(A.x, A.y, points) then return 0 end
	local dx, dy = math.cos(math.rad(heading)), math.sin(math.rad(heading))
	local best = 100000000
	local j = #points
	for i = 1, #points do
		local a, b = points[j], points[i]
		local ex, ey = b.x - a.x, b.y - a.y
		local det = ex * dy - ey * dx
		if det ~= 0 then
			local t = (ex * (a.y - A.y) - ey * (a.x - A.x)) / det		--distance le long du cap
			local u = (dx * (a.y - A.y) - dy * (a.x - A.x)) / det		--position sur le cote
			if t >= 0 and u >= 0 and u <= 1 and t < best then best = t end
		end
		j = i
	end
	return best
end

--point de contournement (s = 1 droite, -1 gauche) : place a cote du polygone, assez loin pour que
--les deux troncons from -> point -> to passent a l'exterieur de tous les sommets
function PolygonDetourPoint(threat, from, to, s)
	local len = math.max(1, math.sqrt((to.x - from.x)^2 + (to.y - from.y)^2))
	local ux, uy = (to.x - from.x) / len, (to.y - from.y) / len			--le long du trajet
	local px, py = -uy * s, ux * s										--sur le cote demande

	local center = (threat.x - from.x) * ux + (threat.y - from.y) * uy
	center = math.max(0.1 * len, math.min(0.9 * len, center))

	local offset = 0
	for _, v in ipairs(threat.poly) do
		local along = (v.x - from.x) * ux + (v.y - from.y) * uy
		local side = (v.x - from.x) * px + (v.y - from.y) * py
		if side > 0 then
			local needed = side
			if along > 0 and along < center then
				needed = side * center / along
			elseif along >= center and along < len then
				needed = side * (len - center) / (len - along)
			end
			offset = math.max(offset, math.min(needed, side * 4))		--sommet tout pres d'une extremite : on limite
		end
	end
	offset = offset * 1.05 + 10000

	return { x = from.x + ux * center + px * offset, y = from.y + uy * center + py * offset }
end


-------------------------------------------------------------------------------------------------------
-- Villes (type city) : capture des pilotes ejectes, utilise par DC_UpdateSAR
-------------------------------------------------------------------------------------------------------

function HasCityZones()
	for _, zone in pairs(CampZones) do
		if zone.type == "city" then return true end
	end
	return false
end

--ville qui capture un pilote du camp "sideName" a la position pos, ou nil
--une ville "red" capture les pilotes bleus, et inversement ; "common" capture les deux
function CapturingCity(sideName, pos)
	if sideName ~= "blue" and sideName ~= "red" then return nil end
	for _, name in ipairs(sortedNames(CampZones)) do
		local zone = CampZones[name]
		if zone.type == "city" and zone.side ~= sideName and IsInCampZone(zone, pos.x, pos.y) then
			return name, zone
		end
	end
	return nil
end


-------------------------------------------------------------------------------------------------------
-- Zones AAA : donnees pour AAA_barrage.lua (campL.AAA_Zones, rempli par MAIN_NextMission)
-------------------------------------------------------------------------------------------------------

function AaaZonesForMission()
	local result = { zones = {}, replaced = {} }

	for _, name in ipairs(sortedNames(CampZones)) do
		local zone = CampZones[name]
		if zone.type == "aaa" then
			--les trigger zones de base_mission correspondantes ne doivent pas tirer en double
			result.replaced[name] = true
			for _, o in ipairs(zone.origin or {}) do
				if o.name then result.replaced[o.name] = true end
			end

			local radius, points
			if zone.shape == "circle" then radius = zone.radius
			elseif zone.shape == "polygon" then points = copyPoints(zone.points)
			elseif zone.shape == "oval" then points = ringPoints(zone) end

			if radius or points then
				local owners = { "BLUE", "RED" }
				if zone.side == "blue" then owners = { "BLUE" }
				elseif zone.side == "red" then owners = { "RED" } end
				for _, owner in ipairs(owners) do
					table.insert(result.zones, { name = name, owner = owner, x = zone.x, y = zone.y, radius = radius, points = points })
				end
			else
				AddLog("DC_Refpoints : zone aaa |"..name.."| de forme "..zone.shape..", ignoree (cercle, ovale ou polygone)")
			end
		end
	end
	return result
end


-------------------------------------------------------------------------------------------------------
-- Construction de Refpoint
-------------------------------------------------------------------------------------------------------

--1) base_mission (dernier recours)
Refpoint = {}														--table to store x-y coordinates of trigger zones as reference points
for zone_n,zone in ipairs(mission.triggers.zones) do				--iterate throug trigger zones in mission
	Refpoint[zone.name] = {											--store x-y coordinates in Refpoint array
		x = zone.x,
		y = zone.y
	}
end

--2) camp_zones : prioritaire
CampZones = readCampZones()
RefpointZone = {}

local campNames = sortedNames(CampZones)

for _, name in ipairs(campNames) do
	local zone = CampZones[name]
	Refpoint[name] = { x = zone.x, y = zone.y }
	RefpointZone[name] = zone
end

--3) anciens noms de trigger zones (origin)
for _, name in ipairs(campNames) do
	local zone = CampZones[name]
	if type(zone.origin) == "table" then

		--combien de noms differents ? (un quad repete 4 fois le meme nom)
		local oldNames, seen = {}, {}
		for _, o in ipairs(zone.origin) do
			if type(o) == "table" and type(o.name) == "string" and not seen[o.name] then
				seen[o.name] = true
				oldNames[#oldNames + 1] = o
			end
		end

		for _, o in ipairs(oldNames) do
			if not CampZones[o.name] then							--un nom de zone camp_zones reste prioritaire
				if RefpointZone[o.name] then
					zoneLog("ATTENTION ancien nom |"..o.name.."| present dans |"..RefpointZone[o.name].name.."| et |"..name.."| : le premier est garde")
				else
					RefpointZone[o.name] = zone
					if #oldNames == 1 then
						--une seule trigger zone d'origine : elle suit la zone (deplacee ou non)
						Refpoint[o.name] = { x = zone.x, y = zone.y }
					elseif isNumber(o.x) and isNumber(o.y) then
						--plusieurs (ex. TF-59-1 a 4) : chaque ancien nom garde son point d'origine
						Refpoint[o.name] = { x = o.x, y = o.y }
					end
					zoneLog("ancien nom |"..o.name.."| -> |"..name.."|")
				end
			end
		end
	end
end

--resume dans le journal
for _, name in ipairs(campNames) do
	local zone = CampZones[name]
	zoneLog("zone |"..name.."| type="..tostring(zone.type).." shape="..zone.shape.." side="..tostring(zone.side))
end
zoneLog(#campNames.." zone(s) lue(s) dans camp_zones.lua")
writeLog()

if Debug.debug then
	print("DC_Refpoints : "..#campNames.." zone(s) de camp_zones.lua (detail : "..logPath..")")
end
