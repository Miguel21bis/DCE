--ATO_Gen_25_RoutePackage.lua
--Sous-module de ATO_Gen_Main.lua : Route Packages lus dans Init/camp_zones.lua
--ETAPE 1 : lecture et compte rendu dans Debug/RoutePackages.log, AUCUN effet sur la generation
-------------------------------------------------------------------------------------------------------

local zonesPath = "Init/camp_zones.lua"
local logPath = "Debug/RoutePackages.log"

--missions soumises aux Route Packages
local rpTasks = {
	["Strike"] = true,
	["Runway Attack"] = true,
	["Anti-ship Strike"] = true,
}

local rpList = {}		--zones retenues, triees par nom
local rpErrors = {}

local function addError(text)
	rpErrors[#rpErrors + 1] = text
	AddLog("RoutePackage : " .. text)
end

--polygone ou cercle utilisable ?
local function isValidShape(zone)
	if zone.shape == "circle" then
		return type(zone.x) == "number" and type(zone.y) == "number" and type(zone.radius) == "number"
	end

	if type(zone.points) ~= "table" or #zone.points < 3 then return false end

	for i = 1, #zone.points do
		local p = zone.points[i]
		if type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" then return false end
	end
	return true
end

---@type table|nil
RoutePackages = RoutePackages	--definie dans Init/various_table.lua

--armee d'une zone : champ service de camp_zones, sinon table RoutePackages de various_table (nil = aucune)
function RoutePackageService(name, zone)
	return (zone and zone.service) or (RoutePackages and RoutePackages[name])
end

local function loadVariousTable()
	if RoutePackages then return end
	local f = io.open("Init/various_table.lua", "r")
	if not f then return end
	f:close()
	local ok, err = pcall(dofile, "Init/various_table.lua")
	if not ok then addError("Init/various_table.lua en erreur : " .. tostring(err)) end
end

local function loadRoutePackages()

	rpList = {}
	rpErrors = {}

	--le fichier est facultatif
	local f = io.open(zonesPath, "r")
	if not f then return end
	f:close()

	loadVariousTable()

	local chunk, loadErr = loadfile(zonesPath)
	if not chunk then
		addError(zonesPath .. " illisible : " .. tostring(loadErr))
		return
	end

	--execution dans une table a part : aucune variable globale n'est modifiee
	local env = {}
	setfenv(chunk, env)
	local ok, runErr = pcall(chunk)
	if not ok then
		addError(zonesPath .. " en erreur : " .. tostring(runErr))
		return
	end

	if type(env.camp_zones) ~= "table" then
		addError(zonesPath .. " ne definit pas la table camp_zones")
		return
	end

	for name, zone in pairs(env.camp_zones) do
		if type(zone) == "table" and zone.type == "routePackage"
			and (zone.shape == "polygon" or zone.shape == "circle") then

			if isValidShape(zone) then
				rpList[#rpList + 1] = { name = tostring(name), zone = zone }
			else
				addError("zone " .. tostring(name) .. " ignoree : points ou radius manquants")
			end
		end
	end

	table.sort(rpList, function(a, b) return a.name < b.name end)
end

--point dans le polygone (lancer de rayon), coordonnees absolues
local function isInPolygon(x, y, points)
	local inside = false
	local j = #points

	for i = 1, #points do
		local a = points[i]
		local b = points[j]
		if (a.y > y) ~= (b.y > y) then
			if x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x then
				inside = not inside
			end
		end
		j = i
	end

	return inside
end

local function isInZone(x, y, zone)
	if zone.shape == "circle" then
		local dx = x - zone.x
		local dy = y - zone.y
		return dx * dx + dy * dy <= zone.radius * zone.radius
	end
	return isInPolygon(x, y, zone.points)
end

--Route Package d'un point pour un camp
--retourne : nom de la zone, zone, liste des noms qui se chevauchent ; nil si hors zone
function RoutePackageOf(sideName, x, y)

	local foundName, foundZone
	local names = {}

	for i = 1, #rpList do
		local zone = rpList[i].zone
		local side = zone.side or "common"

		if (side == sideName or side == "common") and isInZone(x, y, zone) then
			names[#names + 1] = rpList[i].name
			if not foundName then
				foundName = rpList[i].name
				foundZone = zone
			end
		end
	end

	return foundName, foundZone, names
end

--compte rendu : zones lues, RP de chaque cible offensive, armee de chaque squad offensif
local function writeReport()

	--campagne sans Route Package et sans erreur : pas de fichier
	if #rpList == 0 and #rpErrors == 0 then return end

	local lines = { "=== Route Packages (etape 1 : information seulement) ===" }

	for i = 1, #rpErrors do
		lines[#lines + 1] = "ERREUR : " .. rpErrors[i]
	end

	for i = 1, #rpList do
		local zone = rpList[i].zone
		lines[#lines + 1] = "zone " .. rpList[i].name .. " | " .. zone.shape
			.. " | camp " .. tostring(zone.side or "common")
			.. " | armee " .. tostring(RoutePackageService(rpList[i].name, zone) or "aucune")
	end

	for _, sideName in ipairs({ "blue", "red" }) do

		lines[#lines + 1] = ""
		lines[#lines + 1] = "--- cibles " .. sideName .. " ---"

		local targetLines = {}
		for _, target in pairs((tgtList_Gen and tgtList_Gen[sideName]) or {}) do
			if type(target) == "table" and rpTasks[target.task] then

				local text = tostring(target.titleName or target.name) .. " | " .. target.task .. " | "

				if type(target.x) ~= "number" or type(target.y) ~= "number" then
					text = text .. "sans position"
				else
					local name, zone, names = RoutePackageOf(sideName, target.x, target.y)
					if not name then
						text = text .. "hors zone"
					else
						text = text .. name .. " | armee " .. tostring(RoutePackageService(name, zone) or "aucune")
						if #names > 1 then
							text = text .. " | CHEVAUCHEMENT : " .. table.concat(names, ", ")
						end
					end
				end

				targetLines[#targetLines + 1] = text
			end
		end

		table.sort(targetLines)
		for i = 1, #targetLines do lines[#lines + 1] = targetLines[i] end

		lines[#lines + 1] = "--- squads " .. sideName .. " (porte-avions = navy, sinon airForce) ---"

		for _, unit in pairs((oob_air and oob_air[sideName]) or {}) do
			local offensive = false
			for taskName in pairs(rpTasks) do
				if unit.tasks and unit.tasks[taskName] then offensive = true end
			end

			if offensive and not unit.inactive then
				local base = db_airbases and db_airbases[unit.base]
				local service = (base and base.unitname) and "navy" or "airForce"
				lines[#lines + 1] = tostring(unit.name) .. " | " .. tostring(unit.base) .. " | " .. service
			end
		end
	end

	local file = io.open(logPath, "w")
	if not file then
		AddLog("RoutePackage : impossible d'ecrire " .. logPath)
		return
	end
	file:write(table.concat(lines, "\n") .. "\n")
	file:close()
end

loadRoutePackages()
writeReport()
