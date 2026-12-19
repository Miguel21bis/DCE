--=======================================================================================
-- BAT_TestMission.lua
-- Génère une MISSION DE TEST quasi vierge, à côté de la campagne, sans rien toucher à la campagne.
--
-- Lancement (depuis le dossier de la campagne, comme BAT_SkipMission.lua) :
--   - par DCE_Manager : variable d'environnement DCEM_TEST_MISSION = nom du test (ex. "Ailier")
--   - à la main       : argument 1 = nom du test, sinon un menu liste les tests disponibles
--
-- Un test = un fichier ScriptsMod\TestMissions\TEST_<nom>.lua qui remplit la table globale TestMission
-- (nom, scripts à charger, fonction Build). Build reçoit la boîte à outils TM (voir plus bas).
--
-- Ce que fait ce fichier :
--   1. lit Init/base_mission.miz (théâtre, propriétaires des bases, options)
--   2. vide la mission : tous les groupes (avions, hélicos, véhicules, navires, statiques) et TOUS les triggers
--   3. appelle TestMission.Build(TM) : le test ajoute ses groupes, ses activations par flag, etc.
--   4. réécrit les triggers d'un seul bloc, numérotés 1..N sans trou :
--        d'abord les scripts (DO SCRIPT FILE, au démarrage, dans l'ordre de TestMission.scripts),
--        puis les autres triggers dans l'ordre où le test les a demandés
--   5. vérifie les triggers, les ids, les noms ; écrit ../<camp.title>_TEST_<nom>.miz
--   6. écrit le rapport Debug/TestMission_<nom>_report.txt (pour l'agent InGame)
--
-- Ne modifie JAMAIS : Active/*, camp_status, _ongoing.miz, _first.miz.
--=======================================================================================

io.stdout:setvbuf("no")

DCEM_MachineMode = (os.getenv("DCEM_MACHINE_MODE") == "1")
VersionPackageICM = os.getenv('VersionPackageICM')

local TEST_FOLDER = "TestMissions/"			-- sous-dossier de ScriptsMod qui contient les TEST_<nom>.lua

local logLines = {}
local logFileName = "Debug/TestMission.log"	-- renommé en Debug/TestMission_<nom>.log dès que le test est connu


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- journal et arrêt
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local function writeLog()
	local f = io.open(logFileName, "w")
	if f then
		f:write(table.concat(logLines, "\n") .. "\n")
		f:close()
	end
end

local function tmLog(msg, console)
	logLines[#logLines + 1] = os.date("%H:%M:%S") .. " " .. tostring(msg)
	if console ~= false then print(msg) end
end

-- arrêt propre : message clair, journal écrit, code de sortie pour DCE_Manager
local function tmStop(msg)
	tmLog("TestMission ERROR: " .. tostring(msg))
	writeLog()
	if DCEM_MachineMode then
		print("##DCEM_OUTCOME##FAILED|" .. tostring(msg))
		os.exit(1)
	else
		os.execute 'pause'
		os.exit()
	end
end

local function fileExists(path)
	local f = io.open(path, "rb")
	if f then
		f:close()
		return true
	end
	return false
end

-- copie profonde locale (indépendante de UTIL_Functions)
local function deepCopy(orig)
	if type(orig) ~= "table" then return orig end
	local copy = {}
	for k, v in pairs(orig) do
		copy[deepCopy(k)] = deepCopy(v)
	end
	return copy
end

if not VersionPackageICM then
	tmStop("VersionPackageICM is not set (launch from DCE_Manager or from the campaign .bat)")
end

local scriptsModPath = "../../../ScriptsMod." .. VersionPackageICM .. "/"
local missionScriptsPath = scriptsModPath .. "Mission Scripts/"


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- chargement de l'environnement de la campagne (lecture seule)
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

dofile("Init/conf_mod.lua")
dofile("Active/camp_status.lua")
dofile(scriptsModPath .. "UTIL_Include.lua")
IncludeOnce("UTIL_Functions.lua")

if type(TableSerialization) ~= "function" then
	tmStop("TableSerialization not found (UTIL_Functions.lua / FUNC_Table.lua)")
end
if not camp or not camp.title then
	tmStop("camp.title not found in Active/camp_status.lua")
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- choix du test
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local function listTests()
	local names = {}
	local winPath = string.gsub(scriptsModPath .. TEST_FOLDER, "/", "\\")
	local p = io.popen('dir "' .. winPath .. 'TEST_*.lua" /b 2>nul')
	if p then
		for line in p:lines() do
			local n = string.match(line, "^TEST_(.+)%.lua$")
			if n then names[#names + 1] = n end
		end
		p:close()
	end
	table.sort(names)
	return names
end

local testName = os.getenv("DCEM_TEST_MISSION")
if (not testName or testName == "") and arg and arg[1] and arg[1] ~= "" then
	testName = arg[1]
end

if not testName or testName == "" then
	local names = listTests()
	if #names == 0 then
		tmStop("no test found in " .. scriptsModPath .. TEST_FOLDER)
	end
	if DCEM_MachineMode then
		-- DCE_Manager doit donner le nom : on liste ce qui existe pour l'aider
		for _, n in ipairs(names) do print("##DCEM_TESTMISSION##" .. n) end
		tmStop("DCEM_TEST_MISSION is not set")
	end
	print("Test missions available:")
	for i, n in ipairs(names) do print(" [" .. i .. "] " .. n) end
	repeat
		local choice = tonumber(io.stdin:read() or "")
		if choice and names[choice] then testName = names[choice] end
	until testName
end

logFileName = "Debug/TestMission_" .. testName .. ".log"

local testFile = scriptsModPath .. TEST_FOLDER .. "TEST_" .. testName .. ".lua"
if not fileExists(testFile) then
	tmStop("test file not found: " .. testFile)
end

TestMission = nil
dofile(testFile)
if type(TestMission) ~= "table" or type(TestMission.Build) ~= "function" then
	tmStop("the test file " .. testFile .. " must define TestMission with a Build function")
end

tmLog("TestMission: " .. testName .. " | campaign " .. tostring(camp.title) .. " | ScriptsMod " .. tostring(VersionPackageICM))


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- données de référence de la campagne (lecture seule)
--   last_Mission : la dernière mission générée (Active/last_Mission.lua), sert de MODÈLE pour les groupes
--   db_airbases  : bases (nom, airdromeId, camp)
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

last_Mission = nil
if fileExists("Active/last_Mission.lua") then
	dofile("Active/last_Mission.lua")
end
if not last_Mission then
	tmLog("TestMission warning: Active/last_Mission.lua not found, no group template available")
end

if fileExists("Active/db_airbases.lua") then
	dofile("Active/db_airbases.lua")
elseif fileExists("Init/db_airbases.lua") then
	dofile("Init/db_airbases.lua")
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- lecture de base_mission.miz
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local minizip = require('minizip')
local zipFile = minizip.unzOpen("Init/base_mission.miz", 'rb')
if not zipFile then
	tmStop("cannot open Init/base_mission.miz")
end

local function readInZip(name)
	if not zipFile:unzLocateFile(name) then
		tmStop("file '" .. name .. "' not found in Init/base_mission.miz")
	end
	local str = zipFile:unzReadAllCurrentFile()
	local fn, err = (loadstring or load)(str)
	if not fn then tmStop("cannot read '" .. name .. "' of base_mission.miz: " .. tostring(err)) end
	fn()
end

mission, options, warehouses, dictionary = nil, nil, nil, nil
readInZip("mission")
readInZip("options")
readInZip("warehouses")
readInZip("l10n/DEFAULT/dictionary")
zipFile:unzClose()

if TestMission.theatre and mission.theatre ~= TestMission.theatre then
	tmStop("this test needs the theatre " .. tostring(TestMission.theatre) .. ", the campaign is on " .. tostring(mission.theatre))
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- mission vierge
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local GROUP_CATEGORIES = { "plane", "helicopter", "vehicle", "ship", "static" }

-- copie des groupes de base_mission AVANT de les retirer : ils peuvent servir de modèles (TM.FindGroups)
local baseMissionCoalition = deepCopy(mission.coalition)

local nbRemoved = 0
for _, side in pairs(mission.coalition) do
	for _, country in pairs(side.country) do
		for _, cat in ipairs(GROUP_CATEGORIES) do
			if country[cat] and country[cat].group then
				nbRemoved = nbRemoved + #country[cat].group
			end
			country[cat] = nil
		end
	end
end
tmLog("TestMission: " .. nbRemoved .. " group(s) of base_mission removed")

-- triggers : tout repart de zéro (ils seront réécrits d'un seul bloc à la fin)
mission.trigrules = {}
mission.trig = {
	custom = {},
	customStartup = {},
	events = {},
	func = {},
	flag = {},
	conditions = {},
	actions = {},
	funcStartup = {},
}

-- ressources : plus aucun fichier de base_mission (scripts, sons, images de briefing)
mapResource = {}
mission.pictureFileNameR = {}
mission.pictureFileNameB = {}
mission.pictureFileNameN = {}
mission.pictureFileNameServer = {}

-- warehouses des statiques / navires supprimés : plus d'unité derrière, on les retire
if warehouses and warehouses.warehouses then
	warehouses.warehouses = {}
end

-- modules requis et date : ceux de la campagne en cours (last_Mission), sinon ceux de base_mission
if last_Mission then
	if last_Mission.requiredModules then mission.requiredModules = deepCopy(last_Mission.requiredModules) end
	if last_Mission.date then mission.date = deepCopy(last_Mission.date) end
end

-- heure : celle du test, sinon 10 h
mission.start_time = TestMission.startTime or 36000

-- météo claire, vent faible (le test peut fournir sa propre table TestMission.weather)
if TestMission.weather then
	mission.weather = deepCopy(TestMission.weather)
else
	local w = mission.weather or {}
	w.clouds = { density = 0, thickness = 200, base = 3000, iprecptns = 0 }
	w.wind = {
		atGround = { speed = 1, dir = 0 },
		at2000 = { speed = 2, dir = 0 },
		at8000 = { speed = 2, dir = 0 },
	}
	w.enable_fog = false
	w.fog = { thickness = 0, visibility = 0 }
	w.enable_dust = false
	w.dust_density = 0
	w.visibility = { distance = 80000 }
	w.groundTurbulence = 0
	w.type_weather = 0
	w.atmosphere_type = 0
	w.cyclones = {}
	w.name = "TestMission clear"
	mission.weather = w
end

-- texte de briefing
if type(mission.descriptionText) == "string" and dictionary then
	dictionary[mission.descriptionText] = "DCE TEST MISSION : " .. testName .. "\n" .. tostring(TestMission.description or "")
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- TM : boîte à outils donnée au test
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

TM = {}

local scriptList = {}		-- fichiers de Mission Scripts à charger (dans l'ordre)
local trigQueue = {}		-- triggers demandés par le test (dans l'ordre)
local reportGroups = {}		-- groupes à mettre dans le rapport
local usedGroupNames = {}
local usedUnitNames = {}
local nextGroupId = TestMission.firstGroupId or 1001
local nextUnitId = TestMission.firstUnitId or 2001

TM.Log = tmLog
TM.Stop = tmStop
TM.DeepCopy = deepCopy

TM.Summary = {}				-- lignes libres du test, écrites en tête du rapport (rubrique "Summary")

function TM.NewGroupId()
	local id = nextGroupId
	nextGroupId = nextGroupId + 1
	return id
end

function TM.NewUnitId()
	local id = nextUnitId
	nextUnitId = nextUnitId + 1
	return id
end

-- géométrie : x = nord, y = est, cap en degrés (0 = nord, sens horaire)
function TM.Offset(point, headingDeg, dist)
	local r = math.rad(headingDeg)
	return { x = point.x + dist * math.cos(r), y = point.y + dist * math.sin(r) }
end

function TM.Heading(from, to)
	local h = math.deg(math.atan2(to.y - from.y, to.x - from.x))
	if h < 0 then h = h + 360 end
	return h
end

function TM.Distance(a, b)
	return math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
end

-- groupes modèles qui passent le filtre : filtre(groupe, sideName, country, catName) -> true/false
-- cherchés dans la dernière mission de la campagne (Active/last_Mission.lua), puis dans base_mission.miz
-- chaque entrée : { group, side, countryId, countryName, category, source = "last_Mission" ou "base_mission" }
function TM.FindGroups(filtre)
	local list = {}
	local sources = {
		{ name = "last_Mission", coalition = last_Mission and last_Mission.coalition },
		{ name = "base_mission", coalition = baseMissionCoalition },
	}
	for rank, src in ipairs(sources) do
		if src.coalition then
			for sideName, side in pairs(src.coalition) do
				for _, country in pairs(side.country or {}) do
					for _, cat in ipairs(GROUP_CATEGORIES) do
						if country[cat] and country[cat].group then
							for _, g in ipairs(country[cat].group) do
								if filtre(g, sideName, country, cat) then
									list[#list + 1] = { group = g, side = sideName, countryId = country.id, countryName = country.name, category = cat, source = src.name, rank = rank }
								end
							end
						end
					end
				end
			end
		end
	end
	-- ordre fixe d'un lancement à l'autre : last_Mission d'abord, puis par groupId
	table.sort(list, function(a, b)
		if a.rank ~= b.rank then return a.rank < b.rank end
		return (a.group.groupId or 0) < (b.group.groupId or 0)
	end)
	return list
end

-- modèle d'avion : type (obligatoire), camp et task (nil = n'importe lequel), de préférence sur la base airdromeId
-- rend l'entrée de TM.FindGroups ou nil
function TM.FindTemplate(sideName, task, unitType, airdromeId)
	local list = TM.FindGroups(function(g, s)
		return (sideName == nil or s == sideName) and (task == nil or g.task == task)
			and g.units and g.units[1] and g.units[1].type == unitType
	end)
	if #list == 0 then return nil end
	if airdromeId then
		for _, e in ipairs(list) do
			local wp1 = e.group.route and e.group.route.points and e.group.route.points[1]
			if wp1 and wp1.airdromeId == airdromeId then return e end
		end
	end
	return list[1]
end

-- base par airdromeId : nom et camp dans db_airbases ; point de départ = celui d'un vol réel de last_Mission sur cette base
function TM.FindBase(airdromeId)
	local base = { airdromeId = airdromeId }
	if db_airbases then
		for name, b in pairs(db_airbases) do
			if b.airdromeId == airdromeId and not b.helipadId and not b.unitname then
				base.name = name
				base.side = b.side
				base.x = b.x
				base.y = b.y
				base.centerX = b.x			-- centre de l'aérodrome (base.x / base.y deviennent le parking plus bas)
				base.centerY = b.y
				base.elevation = b.elevation
				base.runways = b.runways
				break
			end
		end
	end

	-- point de départ réel (TakeOffParking sur cette base dans la dernière mission)
	local found = TM.FindGroups(function(g)
		local wp1 = g.route and g.route.points and g.route.points[1]
		return wp1 and wp1.airdromeId == airdromeId and (wp1.type == "TakeOffParking" or wp1.type == "TakeOffParkingHot")
	end)
	if found[1] then
		local wp1 = found[1].group.route.points[1]
		base.x = wp1.x
		base.y = wp1.y
	end

	if not base.x then return nil end
	return base
end

-- airdromeId d'un aérodrome à partir de son nom (casse, espaces, tirets et "Airbase" ignorés)
--   ordre : nom identique, puis nom qui commence par le texte, puis nom qui le contient
--   retour : airdromeId, nom exact dans db_airbases ; ou nil, message (introuvable ou ambigu)
--   FARP, porte-avions et bases inactives ne sont pas retenus
local function normName(s)
	s = string.lower(tostring(s))
	s = string.gsub(s, "airbase", "")
	s = string.gsub(s, "airfield", "")
	s = string.gsub(s, "[^%w]", "")
	return s
end

function TM.FindAirdromeByName(text)
	if not db_airbases then return nil, "db_airbases not loaded" end
	local q = normName(text)
	local exact, prefix, contains = {}, {}, {}
	for name, b in pairs(db_airbases) do
		if type(b) == "table" and type(b.airdromeId) == "number" and not b.helipadId and not b.unitname and not b.inactive then
			local k = normName(name)
			if k == q then
				exact[#exact + 1] = name
			elseif string.sub(k, 1, #q) == q then
				prefix[#prefix + 1] = name
			elseif string.find(k, q, 1, true) then
				contains[#contains + 1] = name
			end
		end
	end
	for _, list in ipairs({ exact, prefix, contains }) do
		if #list == 1 then return db_airbases[list[1]].airdromeId, list[1] end
		if #list > 1 then
			table.sort(list)
			return nil, "airbase name '" .. tostring(text) .. "' is ambiguous: " .. table.concat(list, ", ")
		end
	end
	return nil, "airbase name '" .. tostring(text) .. "' not found in db_airbases"
end

-- true si le point wpIndex du groupe porte l'option optName avec la valeur value
function TM.HasPointOption(group, wpIndex, optName, value)
	local wp = group.route and group.route.points and group.route.points[wpIndex]
	local tasks = wp and wp.task and wp.task.params and wp.task.params.tasks
	for _, t in ipairs(tasks or {}) do
		local a = t.params and t.params.action
		if t.enabled ~= false and a and a.id == "Option" and a.params and a.params.name == optName and a.params.value == value then
			return true
		end
	end
	return false
end

-- écart entre deux caps, de 0 à 180°
function TM.AngleDiff(a, b)
	local d = math.abs((a - b) % 360)
	if d > 180 then d = 360 - d end
	return d
end

-- piste en service sur une base (base = résultat de TM.FindBase)
--   le sens de la piste suit le vent au sol de la mission (décollage et atterrissage face au vent, comme l'IA de DCS)
--   sans vent : sens le plus proche de preferHeading (sinon le premier sens)
--   retour : { hdg = cap vrai de décollage/atterrissage, x, y = centre de la piste, name, length, source }
--   sans données de piste dans db_airbases : hdg = preferHeading (ou 0), centre de l'aérodrome, source = "no runway data"
function TM.ActiveRunway(base, preferHeading)
	local windFrom
	local wind = mission.weather and mission.weather.wind and mission.weather.wind.atGround
	if wind and wind.speed and wind.speed > 0 and wind.dir then
		windFrom = (wind.dir + 180) % 360		-- dans le fichier mission, dir = direction VERS laquelle souffle le vent
	end
	local variation = (camp and camp.variation) or 0

	local best, bestScore
	for _, rw in ipairs(base.runways or {}) do
		if rw.hdg then
			local hdg = rw.hdg
			if not rw.true_hdg then hdg = rw.hdg + variation end		-- même convention que DC_UpdateTargetlist
			for _, h in ipairs({ hdg % 360, (hdg + 180) % 360 }) do
				local score
				if windFrom then
					score = TM.AngleDiff(h, windFrom)
				elseif preferHeading then
					score = TM.AngleDiff(h, preferHeading)
				else
					score = 0
				end
				score = score - (rw.length or 0) / 100000		-- à égalité, la piste la plus longue
				if not bestScore or score < bestScore then
					bestScore = score
					local x, y = base.centerX or base.x, base.centerY or base.y
					if rw.x and rw.x ~= 0 and rw.y then x, y = rw.x, rw.y end
					best = { hdg = h, x = x, y = y, name = rw.name, length = rw.length }
				end
			end
		end
	end

	if best then
		if windFrom then
			best.source = "wind from " .. string.format("%.0f", windFrom)
		elseif preferHeading then
			best.source = "no wind, closest to " .. string.format("%.0f", preferHeading)
		else
			best.source = "no wind"
		end
		return best
	end

	tmLog("ActiveRunway: no runway data in db_airbases for " .. tostring(base.name) .. " (airdromeId " .. tostring(base.airdromeId) .. ")")
	return { hdg = preferHeading or 0, x = base.centerX or base.x, y = base.centerY or base.y, source = "no runway data" }
end

-- base ennemie (camp opposé) la plus proche, ou nil
function TM.NearestEnemyBase(point, sideName)
	if not db_airbases then return nil end
	local best, bestDist
	for name, b in pairs(db_airbases) do
		if b.side and b.side ~= sideName and b.side ~= "neutral" and not b.inactive and b.x and b.y and b.x < 9999999 then
			local d = TM.Distance(point, b)
			if not bestDist or d < bestDist then
				best = { name = name, x = b.x, y = b.y }
				bestDist = d
			end
		end
	end
	return best, bestDist
end

-- copie exacte d'un groupe modèle, avec un nouveau nom, de nouveaux ids et nbUnits avions (<nom>-1, <nom>-2...)
function TM.CopyGroup(template, newName, nbUnits)
	if usedGroupNames[newName] then tmStop("group name used twice: " .. newName) end
	usedGroupNames[newName] = true

	local g = deepCopy(template)
	g.name = newName
	g.groupId = TM.NewGroupId()

	local units = {}
	for i = 1, (nbUnits or #template.units) do
		local u = deepCopy(template.units[i] or template.units[#template.units])
		u.name = newName .. "-" .. i
		u.unitId = TM.NewUnitId()
		if usedUnitNames[u.name] then tmStop("unit name used twice: " .. u.name) end
		usedUnitNames[u.name] = true
		units[i] = u
	end
	g.units = units
	return g
end

-- départ au parking de la base : point 1 (et le point 2 garde son écart avec le point 1, comme dans le modèle)
function TM.SetTakeOffBase(group, base)
	local pts = group.route.points
	local dx, dy = 0, 0
	if pts[2] then
		dx = pts[2].x - pts[1].x
		dy = pts[2].y - pts[1].y
	end
	pts[1].airdromeId = base.airdromeId
	pts[1].x = base.x
	pts[1].y = base.y
	pts[1].linkUnit = nil
	pts[1].helipadId = nil
	if pts[2] then
		pts[2].x = base.x + dx
		pts[2].y = base.y + dy
	end
	group.x = base.x
	group.y = base.y
	for _, u in ipairs(group.units) do
		u.x = base.x
		u.y = base.y
		u.parking = nil
		u.parking_id = nil
	end
end

-- nouveau point de route (champs d'un point DCE ordinaire)
-- p = { x, y, alt, alt_type, speed, type, action, name, airdromeId, ETA, ETA_locked, speed_locked }
function TM.MakePoint(p)
	return {
		["name"] = p.name,
		["type"] = p.type or "Turning Point",
		["action"] = p.action or "Turning Point",
		["x"] = p.x,
		["y"] = p.y,
		["alt"] = p.alt,
		["alt_type"] = p.alt_type or "BARO",
		["speed"] = p.speed,
		["speed_locked"] = (p.speed_locked ~= false),
		["ETA"] = p.ETA or 0,
		["ETA_locked"] = p.ETA_locked or false,
		["airdromeId"] = p.airdromeId,
		["formation_template"] = "",
		["task"] = { ["id"] = "ComboTask", ["params"] = { ["tasks"] = {} } },
	}
end

-- ajoute un point en fin de route, ETA calculée depuis le point précédent
function TM.AddPoint(group, p)
	local pts = group.route.points
	local wp = TM.MakePoint(p)
	local prev = pts[#pts]
	if prev and p.ETA == nil and wp.speed and wp.speed > 0 then
		wp.ETA = (prev.ETA or 0) + TM.Distance(prev, wp) / wp.speed
	end
	pts[#pts + 1] = wp
	return wp
end

-- range le groupe dans la mission (pays créé dans la coalition s'il manque)
function TM.AddGroup(sideName, countryId, countryName, category, group, info)
	local side = mission.coalition[sideName]
	if not side then tmStop("coalition " .. tostring(sideName) .. " not found in base_mission") end

	local country
	for _, c in pairs(side.country) do
		if c.id == countryId then country = c break end
	end

	if not country then
		country = { id = countryId, name = countryName }
		side.country[#side.country + 1] = country
		tmLog("TestMission: country " .. tostring(countryName) .. " (" .. tostring(countryId) .. ") added to coalition " .. sideName)

		-- même logique que ATO_FP_60_Loop : le pays passe dans la liste de cette coalition, et sort des autres
		if mission.coalitions then
			for otherSide, list in pairs(mission.coalitions) do
				if type(list) == "table" then
					for k = #list, 1, -1 do
						if list[k] == countryId then table.remove(list, k) end
					end
				end
			end
			if type(mission.coalitions[sideName]) == "table" then
				table.insert(mission.coalitions[sideName], countryId)
			end
		end
	end

	country[category] = country[category] or { group = {} }
	table.insert(country[category].group, group)

	reportGroups[#reportGroups + 1] = { group = group, side = sideName, info = info or {} }
	return group
end

-- activation du groupe par flag, exactement comme les intercepteurs DCE (triggerOnce, c_flag_is_true, a_activate_group)
function TM.AddFlagActivation(group, flag)
	group.lateActivation = true
	trigQueue[#trigQueue + 1] = { kind = "flagActivate", flag = flag, groupId = group.groupId, groupName = group.name }
end

-- option IA (tâche "Option" de DCS) sur le point wpIndex du groupe :
--   l'option optName déjà présente sur ce point est retirée, puis remise avec value (value = nil : seulement retirée)
--   les tâches du point sont renumérotées 1..N
function TM.SetPointOption(group, wpIndex, optName, value, label)
	local wp = group.route and group.route.points and group.route.points[wpIndex]
	if not wp then tmStop("SetPointOption: no waypoint " .. tostring(wpIndex) .. " in " .. tostring(group.name)) end
	wp.task = wp.task or { ["id"] = "ComboTask", ["params"] = { ["tasks"] = {} } }
	wp.task.params = wp.task.params or { ["tasks"] = {} }
	wp.task.params.tasks = wp.task.params.tasks or {}
	local tasks = wp.task.params.tasks

	for i = #tasks, 1, -1 do
		local a = tasks[i].params and tasks[i].params.action
		if a and a.id == "Option" and a.params and a.params.name == optName then
			table.remove(tasks, i)
		end
	end

	if value ~= nil then
		tasks[#tasks + 1] = {
			["number"] = #tasks + 1,
			["auto"] = false,
			["id"] = "WrappedAction",
			["enabled"] = true,
			["name"] = label,
			["params"] =
			{
				["action"] =
				{
					["id"] = "Option",
					["params"] =
					{
						["value"] = value,
						["name"] = optName,
					},
				},
			},
		}
	end

	for i = 1, #tasks do tasks[i].number = i end
end

-- fin de mission quand le flag passe à vrai (triggerOnce, c_flag_is_true, a_end_mission sans vainqueur ni délai)
function TM.AddFlagEndMission(flag)
	trigQueue[#trigQueue + 1] = { kind = "flagEndMission", flag = flag }
end

-- camp d'un aérodrome forcé dans warehouses (au cas où base_mission ne le donnerait pas à ce camp)
function TM.ForceAirportSide(airdromeId, sideName)
	if not (warehouses and warehouses.airports and warehouses.airports[airdromeId]) then
		tmLog("TestMission warning: airport " .. tostring(airdromeId) .. " not found in warehouses")
		return
	end
	local wanted = string.upper(sideName)
	local a = warehouses.airports[airdromeId]
	if a.coalition ~= wanted then
		tmLog("TestMission: airport " .. tostring(airdromeId) .. " coalition " .. tostring(a.coalition) .. " -> " .. wanted)
		a.coalition = wanted
	end
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- scripts à charger
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

for _, fileName in ipairs(TestMission.scripts or {}) do
	if not fileExists(missionScriptsPath .. fileName) then
		tmStop("script not found: " .. missionScriptsPath .. fileName)
	end
	scriptList[#scriptList + 1] = fileName
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- construction par le test
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local okBuild, errBuild = pcall(TestMission.Build, TM)
if not okBuild then
	tmStop("TestMission.Build: " .. tostring(errBuild))
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- écriture des triggers : un seul bloc, numéros 1..N sans trou
--   scripts d'abord (triggerStart -> funcStartup), puis les triggers du test (triggerOnce -> func)
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local trig = mission.trig
local n = 0

-- sonde (TestMission.probe) : petit code Lua exécuté au démarrage avant le premier script, entre chaque
-- script et après le dernier ; la variable TM_PROBE_LABEL dit où on en est (pour dcs.log)
local function addProbe(label)
	n = n + 1
	mission.maxDictId = (mission.maxDictId or 0) + 1
	local dictKey = "DictKey_ActionText_" .. mission.maxDictId
	dictionary[dictKey] = "local TM_PROBE_LABEL = \"" .. label .. "\"\n" .. TestMission.probe
	trig.flag[n] = true
	trig.conditions[n] = "return(true)"
	trig.actions[n] = "a_do_script(getValueDictByKey(\"" .. dictKey .. "\"));"
	trig.funcStartup[n] = "if mission.trig.conditions[" .. n .. "]() then mission.trig.actions[" .. n .. "]() end"
	mission.trigrules[n] = {
		["rules"] = {},
		["eventlist"] = "",
		["predicate"] = "triggerStart",
		["comment"] = "Probe " .. label,
		["actions"] = {
			[1] = {
				["text"] = dictKey,
				["predicate"] = "a_do_script",
				["ai_task"] = { [1] = "", [2] = "" },
			},
		},
	}
end

for iScript, fileName in ipairs(scriptList) do
	if TestMission.probe then addProbe("before " .. fileName) end
	n = n + 1
	mission.maxDictId = (mission.maxDictId or 0) + 1
	local resKey = "ResKey_Action_" .. mission.maxDictId
	mapResource[resKey] = fileName

	trig.flag[n] = true
	trig.conditions[n] = "return(true)"
	trig.actions[n] = "a_do_script_file(getValueResourceByKey(\"" .. resKey .. "\"));"
	trig.funcStartup[n] = "if mission.trig.conditions[" .. n .. "]() then mission.trig.actions[" .. n .. "]() end"
	mission.trigrules[n] = {
		["rules"] = {},
		["eventlist"] = "",
		["predicate"] = "triggerStart",
		["comment"] = "Script " .. fileName,
		["actions"] = {
			[1] = {
				["file"] = resKey,
				["predicate"] = "a_do_script_file",
				["ai_task"] = { [1] = "", [2] = "" },
			},
		},
	}
end
if TestMission.probe then addProbe("after all scripts") end

for _, t in ipairs(trigQueue) do
	n = n + 1
	if t.kind == "flagActivate" then
		trig.flag[n] = true
		trig.conditions[n] = "return(c_flag_is_true(" .. t.flag .. ") )"
		trig.actions[n] = "a_activate_group(" .. t.groupId .. "); mission.trig.func[" .. n .. "]=nil;"
		trig.func[n] = "if mission.trig.conditions[" .. n .. "]() then mission.trig.actions[" .. n .. "]() end"
		mission.trigrules[n] = {
			["rules"] = {
				[1] = {
					["flag"] = t.flag,
					["predicate"] = "c_flag_is_true",
					["zone"] = "",
				},
			},
			["eventlist"] = "",
			["actions"] = {
				[1] = {
					["group"] = t.groupId,
					["predicate"] = "a_activate_group",
				},
			},
			["predicate"] = "triggerOnce",
			["comment"] = "Trigger " .. n .. " " .. tostring(t.groupName),
		}
		t.trigN = n
	elseif t.kind == "flagEndMission" then
		trig.flag[n] = true
		trig.conditions[n] = "return(c_flag_is_true(" .. t.flag .. ") )"
		trig.actions[n] = "a_end_mission(\"\", getValueDictByKey(\"\"), 0); mission.trig.func[" .. n .. "]=nil;"
		trig.func[n] = "if mission.trig.conditions[" .. n .. "]() then mission.trig.actions[" .. n .. "]() end"
		mission.trigrules[n] = {
			["rules"] = {
				[1] = {
					["flag"] = t.flag,
					["predicate"] = "c_flag_is_true",
					["zone"] = "",
				},
			},
			["eventlist"] = "",
			["actions"] = {
				[1] = {
					["predicate"] = "a_end_mission",
					["winner"] = "",
					["text"] = "",
					["start_delay"] = 0,
				},
			},
			["predicate"] = "triggerOnce",
			["comment"] = "Trigger " .. n .. " end mission (flag " .. t.flag .. ")",
		}
		t.trigN = n
	else
		tmStop("unknown trigger kind: " .. tostring(t.kind))
	end
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- vérifications
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local function checkTriggers()
	local total = #mission.trigrules
	local count = 0
	for k in pairs(mission.trigrules) do
		count = count + 1
		if type(k) ~= "number" or k < 1 or k > total or k ~= math.floor(k) then
			return "trigrules: bad index " .. tostring(k)
		end
	end
	if count ~= total then return "trigrules: hole in numbering (" .. count .. " entries, last index " .. total .. ")" end

	for _, sub in ipairs({ "flag", "conditions", "actions" }) do
		local c = 0
		for k in pairs(trig[sub]) do
			c = c + 1
			if type(k) ~= "number" or k < 1 or k > total then return "trig." .. sub .. ": bad index " .. tostring(k) end
		end
		if c ~= total then return "trig." .. sub .. ": " .. c .. " entries for " .. total .. " triggers" end
	end

	for i = 1, total do
		local start = trig.funcStartup[i] ~= nil
		local func = trig.func[i] ~= nil
		if start == func then return "trigger " .. i .. ": must be in func OR in funcStartup" end
		if start and mission.trigrules[i].predicate ~= "triggerStart" then return "trigger " .. i .. ": funcStartup but not triggerStart" end
		if func and mission.trigrules[i].predicate == "triggerStart" then return "trigger " .. i .. ": func but triggerStart" end
	end
	for k in pairs(trig.func) do if type(k) ~= "number" or k > total then return "trig.func: bad index " .. tostring(k) end end
	for k in pairs(trig.funcStartup) do if type(k) ~= "number" or k > total then return "trig.funcStartup: bad index " .. tostring(k) end end
	return nil
end

local errTrig = checkTriggers()
if errTrig then tmStop("trigger check: " .. errTrig) end

-- ids et noms uniques, groupes activés par un seul trigger
do
	local gIds, uIds, gNames, uNames = {}, {}, {}, {}
	for _, side in pairs(mission.coalition) do
		for _, country in pairs(side.country) do
			for _, cat in ipairs(GROUP_CATEGORIES) do
				if country[cat] and country[cat].group then
					for _, g in ipairs(country[cat].group) do
						if gIds[g.groupId] then tmStop("groupId used twice: " .. tostring(g.groupId)) end
						if gNames[g.name] then tmStop("group name used twice: " .. tostring(g.name)) end
						gIds[g.groupId] = true
						gNames[g.name] = true
						for _, u in ipairs(g.units) do
							if uIds[u.unitId] then tmStop("unitId used twice: " .. tostring(u.unitId)) end
							if uNames[u.name] then tmStop("unit name used twice: " .. tostring(u.name)) end
							uIds[u.unitId] = true
							uNames[u.name] = true
						end
					end
				end
			end
		end
	end
	local flags = {}
	for _, t in ipairs(trigQueue) do
		if t.kind == "flagActivate" then
			if not gIds[t.groupId] then tmStop("trigger for a group not in the mission: " .. tostring(t.groupName)) end
			if flags[t.flag] then tmStop("flag used twice: " .. tostring(t.flag)) end
			flags[t.flag] = true
		elseif t.kind == "flagEndMission" then
			if flags[t.flag] then tmStop("flag used twice: " .. tostring(t.flag)) end
			flags[t.flag] = true
		end
	end
end


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- écriture du .miz
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local function writeTemp(fileName, text)
	-- contrôle : le texte doit se relire (sinon DCS refuserait la mission)
	local fn, err = (loadstring or load)(text)
	if not fn then tmStop("serialization of " .. fileName .. " is not valid Lua: " .. tostring(err)) end
	local f = io.open(fileName, "w") or tmStop("cannot write " .. fileName)
	f:write(text)
	f:close()
end

writeTemp("tm_misFile.lua", "mission = " .. TableSerialization(mission, 0))

-- contrôle du test (TestMission.Check) sur la mission RELUE depuis le fichier écrit : c'est elle qui part dans le .miz
--   Check(missionRelue, TM) retourne nil si tout va bien, sinon un message d'erreur (la génération s'arrête)
if TestMission.Check then
	local fMis = io.open("tm_misFile.lua", "r") or tmStop("cannot reread tm_misFile.lua")
	local txt = fMis:read("*a")
	fMis:close()
	local env = {}
	local fn = (loadstring or load)(txt)
	setfenv(fn, env)
	fn()
	local okCheck, errCheck = pcall(TestMission.Check, env.mission, TM)
	if not okCheck then tmStop("TestMission.Check: " .. tostring(errCheck)) end
	if errCheck then tmStop("check failed: " .. tostring(errCheck)) end
	tmLog("TestMission.Check: OK (mission reread from file)")
end
writeTemp("tm_optFile.lua", "options = " .. TableSerialization(options, 0))
writeTemp("tm_warFile.lua", "warehouses = " .. TableSerialization(warehouses, 0))
writeTemp("tm_dicFile.lua", "dictionary = " .. TableSerialization(dictionary, 0))
writeTemp("tm_resFile.lua", "mapResource = " .. TableSerialization(mapResource, 0))

local mizName = camp.title .. "_TEST_" .. testName .. ".miz"
local mizPath = "../" .. mizName
os.remove(mizPath)

local miz = minizip.zipCreate(mizPath)
if not miz then tmStop("cannot create " .. mizPath) end
miz:zipAddFile("mission", "tm_misFile.lua")
miz:zipAddFile("options", "tm_optFile.lua")
miz:zipAddFile("warehouses", "tm_warFile.lua")
miz:zipAddFile("l10n/DEFAULT/dictionary", "tm_dicFile.lua")
miz:zipAddFile("l10n/DEFAULT/mapResource", "tm_resFile.lua")
for _, fileName in ipairs(scriptList) do
	miz:zipAddFile("l10n/DEFAULT/" .. fileName, missionScriptsPath .. fileName)
end
miz:zipClose()

os.remove("tm_misFile.lua")
os.remove("tm_optFile.lua")
os.remove("tm_warFile.lua")
os.remove("tm_dicFile.lua")
os.remove("tm_resFile.lua")


--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =
-- rapport
--= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =

local flagByGroup, trigByGroup = {}, {}
for _, t in ipairs(trigQueue) do
	if t.kind == "flagActivate" then
		flagByGroup[t.groupId] = t.flag
		trigByGroup[t.groupId] = t.trigN
	end
end

local r = {}
r[#r + 1] = "DCE TEST MISSION : " .. testName
r[#r + 1] = "File      : " .. mizName
r[#r + 1] = "Campaign  : " .. tostring(camp.title) .. "   ScriptsMod " .. tostring(VersionPackageICM) .. "   " .. os.date("%Y-%m-%d %H:%M")
r[#r + 1] = "Theatre   : " .. tostring(mission.theatre) .. "   start " .. string.format("%02d:%02d", math.floor(mission.start_time / 3600), math.floor(mission.start_time % 3600 / 60))
if #TM.Summary > 0 then
	r[#r + 1] = ""
	r[#r + 1] = "Summary :"
	for _, line in ipairs(TM.Summary) do r[#r + 1] = "  " .. line end
end
r[#r + 1] = ""
r[#r + 1] = "Triggers (" .. #mission.trigrules .. ") :"
for i, tr in ipairs(mission.trigrules) do
	r[#r + 1] = string.format("  %2d  %-12s %s", i, tr.predicate, tostring(tr.comment))
end
r[#r + 1] = ""
r[#r + 1] = "Groups (" .. #reportGroups .. ") :"
for _, e in ipairs(reportGroups) do
	local g = e.group
	local unitTxt = {}
	for _, u in ipairs(g.units) do
		unitTxt[#unitTxt + 1] = u.name .. " (unitId " .. tostring(u.unitId) .. ", " .. tostring(u.skill) .. ")"
	end
	r[#r + 1] = ""
	r[#r + 1] = g.name .. "   groupId " .. tostring(g.groupId) .. "   flag " .. tostring(flagByGroup[g.groupId] or "-")
		.. "   trigger " .. tostring(trigByGroup[g.groupId] or "-")
	r[#r + 1] = "   type " .. tostring(g.units[1] and g.units[1].type) .. "   task " .. tostring(g.task)
		.. "   lateActivation " .. tostring(g.lateActivation) .. "   hidden " .. tostring(g.hidden)
	if e.info.airdromeId then
		r[#r + 1] = "   base " .. tostring(e.info.baseName) .. "   airdromeId " .. tostring(e.info.airdromeId)
	end
	if e.info.note then r[#r + 1] = "   " .. e.info.note end
	r[#r + 1] = "   units : " .. table.concat(unitTxt, " / ")
	for w, p in ipairs(g.route.points) do
		r[#r + 1] = string.format("   WP%d  %-16s %-20s alt %6.0f %-5s speed %5.1f  speed_locked %-5s ETA %7.0f ETA_locked %-5s%s",
			w, tostring(p.type), tostring(p.action), p.alt or 0, tostring(p.alt_type), p.speed or 0,
			tostring(p.speed_locked), p.ETA or 0, tostring(p.ETA_locked),
			p.airdromeId and ("  airdromeId " .. p.airdromeId) or "")
	end
end

local reportPath = "Debug/TestMission_" .. testName .. "_report.txt"
local rf = io.open(reportPath, "w")
if rf then
	rf:write(table.concat(r, "\n") .. "\n")
	rf:close()
else
	tmLog("TestMission warning: cannot write " .. reportPath)
end

if not DCEM_MachineMode then
	print(table.concat(r, "\n"))
end

tmLog("TestMission: " .. mizName .. " written (" .. #reportGroups .. " groups, " .. #mission.trigrules .. " triggers). Report: " .. reportPath)
writeLog()

if DCEM_MachineMode then
	print("##DCEM_OUTCOME##SUCCESS|" .. mizPath)
	os.exit(0)
else
	os.execute 'pause'
	os.exit()
end
