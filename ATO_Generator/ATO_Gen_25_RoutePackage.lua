--ATO_Gen_25_RoutePackage.lua
--Sous-module de ATO_Gen_Main.lua : Route Packages lus dans Init/camp_zones.lua
--Zones et formes fournies par DC_Refpoints.lua. Compte rendu dans Debug/RoutePackages.log
-------------------------------------------------------------------------------------------------------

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

---@type table|nil
RoutePackages = RoutePackages	--definie dans Init/various_table.lua

--armee d'une zone : table RoutePackages de various_table, sinon champ service de camp_zones (nil = aucune)
function RoutePackageService(name, zone)
	return (RoutePackages and RoutePackages[name]) or (zone and zone.service)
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

	for name, zone in pairs(CampZones or {}) do
		if zone.type == "routePackage" then
			if zone.shape == "polygon" or zone.shape == "circle" or zone.shape == "oval" then
				rpList[#rpList + 1] = { name = tostring(name), zone = zone }
			else
				addError("zone " .. tostring(name) .. " ignoree : forme " .. tostring(zone.shape) .. " sans surface ou incomplete")
			end
		end
	end

	if #rpList > 0 then loadVariousTable() end

	table.sort(rpList, function(a, b) return a.name < b.name end)
end

--Route Package d'un point pour un camp
--retourne : nom de la zone, zone, liste des noms qui se chevauchent ; nil si hors zone
function RoutePackageOf(sideName, x, y)

	local foundName, foundZone
	local names = {}

	for i = 1, #rpList do
		local zone = rpList[i].zone
		local side = zone.side or "common"

		if (side == sideName or side == "common") and IsInCampZone(zone, x, y) then
			names[#names + 1] = rpList[i].name
			if not foundName then
				foundName = rpList[i].name
				foundZone = zone
			end
		end
	end

	return foundName, foundZone, names
end

-------------------------------------------------------------------------------------------------------
-- Exclusion des cibles par armee : OPTION, desactivee par defaut
-- conf_mod, table campMod : routePackageExclusion = true
-------------------------------------------------------------------------------------------------------

local function squadService(unit)
	local base = db_airbases and db_airbases[unit.base]
	return (base and base.unitname) and "navy" or "airForce"
end

--y a-t-il au moins un squad actif de cette armee pour cette tache ?
local function serviceHasTask(sideName, service, task)
	for _, unit in pairs((oob_air and oob_air[sideName]) or {}) do
		if not unit.inactive and unit.tasks and unit.tasks[task] and squadService(unit) == service then
			return true
		end
	end
	return false
end

--armee a qui la cible est reservee, ou nil (ouverte a tous)
local function reservedService(sideName, task, target)
	if not rpTasks[task] or type(target.x) ~= "number" or type(target.y) ~= "number" then return nil end
	local name, zone = RoutePackageOf(sideName, target.x, target.y)
	if not name then return nil end
	local service = RoutePackageService(name, zone)
	if service and serviceHasTask(sideName, service, task) then return service end
	return nil			--pas d'armee, ou aucun squad de cette armee : on ne laisse pas la cible sans personne
end

--appele par ATO_Gen_Main : ce squad peut-il prendre cette cible ?
function RoutePackageAllows(unit, task, target, sideName)
	if not (campMod and campMod.routePackageExclusion == true) then return true end
	local service = reservedService(sideName, task, target)
	return not service or service == squadService(unit)
end

--compte rendu : zones lues, RP de chaque cible offensive, armee de chaque squad offensif
local function writeReport()

	--campagne sans Route Package et sans erreur : pas de fichier
	if #rpList == 0 and #rpErrors == 0 then return end

	local active = campMod and campMod.routePackageExclusion == true
	local lines = { "=== Route Packages ===",
		"exclusion des cibles par armee : " .. (active and "ACTIVE" or "desactivee (campMod.routePackageExclusion)") }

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
		for _, target in pairs((targetlist and targetlist[sideName]) or {}) do		--tgtList_Gen est local a ATO_Gen_Main
			if type(target) == "table" and rpTasks[target.task] and not target.inactive then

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
					if active then
						local service = reservedService(sideName, target.task, target)
						text = text .. (service and (" | reservee " .. service) or " | ouverte a tous")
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
				lines[#lines + 1] = tostring(unit.name) .. " | " .. tostring(unit.base) .. " | " .. squadService(unit)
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
