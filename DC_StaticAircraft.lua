--To add unused ready aircraft as uncontrolled static aircraft to mission
--Initiated by Main_NextMission.lua
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["DC_StaticAircraft.lua"] = "1.4.0"
-------------------------------------------------------------------------------------------------------
if Debug.debug then
	print("START DC_StaticAircraft.lua "..versionDCE["DC_StaticAircraft.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

-- Places de parking laissées volontairement vides sur chaque base (évite les pbs de comptage, de petit parking, etc.)
local STATIC_PARK_MARGIN = 2

--Count all aircraft assigned in ATO
local count = {}

for side_name, side in pairs(ATO) do										--Iterate through sides in ATO
	for pack_n, pack in pairs(side) do										--Iterate through packages
		for role_name, role in pairs(pack) do								--Iterate throug roles
			for flight_n, flight in pairs(role) do							--Iterate through flights
			-- print("DcSA "..side_name.." "..pack_n.." "..role_name.." "..flight_n)
			if count[flight.name] then									--Unit already has a count entry
					count[flight.name] = count[flight.name] + flight.number	--Sum number
				else														--Unit has no count entry
					count[flight.name] = flight.number						--Create count entry
				end
			end
		end
	end
end


--Function to add a number of uncontrolled aircraft per unit to mission
local function AddUncontrolledAircraft(side, unit, number, parkingId, base)

	-- print("DcSA Passe base "..tostring(base).." : ")
	for u = 1, number do													--Repeat for each unasisgned aircraft

		local DCE_FreqPackage = GetFrequencyNG(side, "static", nil, unit.type, nil, "FreqPackage", nil)

		local group = {														--Define group to spawn
			['frequency'] = DCE_FreqPackage,
			['taskSelected'] = true,
			['modulation'] = 0,
			['groupId'] = GenerateIDGroup(),
			['tasks'] = {},
			['route'] = {
				['points'] = {
					[1] = {
						["name"] = "Static",
						["alt"] = 0,		--1490
						["type"] = "TakeOffParking",
						["action"] = "From Parking Area",
						["airdromeId"] = db_airbases[unit.base].airdromeId,
						["alt_type"] = "BARO",
						["formation_template"] = "",
						["properties"] =
						{
							["vnav"] = 1,
							["scale"] = 0,
							["angle"] = 0,
							["vangle"] = 0,
							["steer"] = 2,
						},
						["ETA"] = 0,
						["y"] = db_airbases[unit.base].y,
						["x"] = db_airbases[unit.base].x,
						["speed"] = 0,										--138.88888888889,
						["ETA_locked"] = true,
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] = {}
							},
						},
						["speed_locked"] = true,
					},
				},
			},
			['hidden'] = true,
			['units'] = {
				[1] = {
					["alt"] = 0,											--1490
					["heading"] = 0,
					["callsign"] = "123",
					["psi"] = 0,
					["livery_id"] = unit.livery,
					["type"] = unit.type,
					["y"] = db_airbases[unit.base].y,
					["x"] = db_airbases[unit.base].x,
					["name"] = "Static " .. unit.name .. " " .. u .. "-1",
					["payload"] = {
						["pylons"] = {},
						["fuel"] = 0,
						["flare"] = 0,
						["chaff"] = 0,
						["gun"] = 0,
					},
					["AddPropAircraft"] =
						{
					},
					["speed"] = 0,											--138.88888888889
					["unitId"] = GenerateIDUnit("DcSA ".."Static " .. unit.name .. " " .. u .. "-1", unit.type),
					["alt_type"] = "BARO",
					["skill"] = unit.skill,
					["hardpoint_racks"] = true,
					--["parking"] = 1,

				},
			},
			['radioSet'] = false,
			['name'] = "Static " .. unit.name .. " " .. u,
			['communication'] = true,
			['x'] = db_airbases[unit.base].x,
			['y'] = db_airbases[unit.base].y,
			['start_time'] = 1,												--0
			['task'] = "Nothing",											--intercept
			['uncontrolled'] = true,
		}

		if parkingId then
			local findParkId = GetParkingId( parkingId, base)
			if findParkId then
				-- print("DcSA Passe "..unit.type.." base: "..tostring(base).." parking_id: "..tostring(findParkId).." type: "..unit.type)
				group.units[1]["parking_id"] = findParkId
			else
				-- print("DcSA Passe NO PARKING A return "..unit.type)
				return
			end
		else

		end

		--TAIL_UNIQUE : meme fonction que pour les vols (ATO_FP_30_Identity.lua), en lui passant l'escadron complet (avant : son nom seul, donc plage ignoree)
		--plage de l'escadron si elle existe, sinon numero au hasard ; dans les deux cas jamais le numero d'un autre avion de l'escadron (vols compris)
		--nUnit = 2 : pas de regle "numero rond pour le leader", ni de numero reserve au joueur
		group.units[1]["onboard_num"] = GetSidenumber(unit, 2)

		--multiple skins for aircraft
		if type(group.units[1]["livery_id"]) == "table" then														--if skin is a table
			if  #group.units[1]["livery_id"] ~= 0 then
				group.units[1]["livery_id"] = group.units[1]["livery_id"][math.random(1, #group.units[1]["livery_id"])]		--chose a random skin from table
			else
				group.units[1]["livery_id"] = ""
			end
		end

		--add group to mission
		for c = 1, #mission.coalition[side].country do
			if mission.coalition[side].country[c].name == unit.country then
				if unit.helicopter ~= true then
					if mission.coalition[side].country[c].plane == nil then
						mission.coalition[side].country[c].plane = {
							group = {}
						}
					end
					table.insert(mission.coalition[side].country[c].plane.group, group)
				else
					if mission.coalition[side].country[c].helicopter == nil then
						mission.coalition[side].country[c].helicopter = {
							group = {}
						}
					end
					table.insert(mission.coalition[side].country[c].helicopter.group, group)
				end
			end
		end
	end
end


-- Places de parking libres d'une base pour les statics :
--   LimitedParkNb (db_airbases) - pic d'avions présents en même temps (TabLPark[base].NbPlaneTot, calculé par ATO_FlightPlan) - marge
-- Retourne le nombre de statics que l'on peut ajouter sur cette base (jamais négatif) ; 0 si la base n'a pas de LimitedParkNb
local function StaticBudget(baseName)
	local base = db_airbases[baseName]
	local limit = tonumber(base.LimitedParkNb)
	if not limit then
		return 0																	--pas de LimitedParkNb dans db_airbases : aucun static sur cette base
	end

	local pic = 0
	if TabLPark and TabLPark[baseName] and TabLPark[baseName].NbPlaneTot then
		pic = TabLPark[baseName].NbPlaneTot											--aucun vol sur cette base : pic = 0
	end

	local budget = limit - pic - STATIC_PARK_MARGIN
	if budget < 0 then budget = 0 end
	return budget
end


--Count unassigned aircraft and add them to mission as idle at airbase
-- étape 1 : pour chaque base, la liste des escadrilles et leur nombre d'avions non utilisés
local staticByBase = {}															--[baseName] = { squads = { {side=, unit=, wanted=, given=}, ... } }
local baseOrder = {}															--ordre stable des bases (même mission pour une même graine)

for side,unit in pairs(oob_air) do												--Iterate through sides in oob_air
	for n = 1, #unit do															--iterate through units
		if unit[n].inactive ~= true then										--unit is active
			if db_airbases[unit[n].base] and db_airbases[unit[n].base].airdromeId then		--check if airbase exists and has an id (aircraft at "virtual" airfields, such as reserves, are not placed in mission as static aircraft)
				if db_airbases[unit[n].base].unitname == nil then				--airbases with unitnames (carriers) do not get static aircraft
					local unassigned											--number of unassigned aircraft
					for unit_name, assigned in pairs(count) do					--Iterate through count table
						if unit[n].name == unit_name then						--Unit found
							unassigned = unit[n].roster.ready - assigned		--Number of unassigned aircaft is ready aircraft - assigned aircraft
							break												--End count iteration
						end
					end

					if unassigned == nil then									--If unassigned is still nil (unit has no aircraft in ATO)
						unassigned = unit[n].roster.ready						--All ready aircraft are unassigned
					end

					if unassigned > 0 then
						local baseName = unit[n].base
						if not staticByBase[baseName] then
							staticByBase[baseName] = { squads = {} }
							baseOrder[#baseOrder + 1] = baseName
						end
						table.insert(staticByBase[baseName].squads, { side = side, unit = unit[n], wanted = unassigned, given = 0 })
					end
				end
			end
		end
	end
end

-- étape 2 : pour chaque base, répartition des places libres entre les escadrilles (un avion par escadrille à chaque tour),
-- puis ajout des statics dans la mission
for _, baseName in ipairs(baseOrder) do
	local squads = staticByBase[baseName].squads
	local budget = StaticBudget(baseName)

	local progress = true
	while budget > 0 and progress do											--s'arrête quand il n'y a plus de place ou plus d'avion à placer
		progress = false
		for _, squad in ipairs(squads) do
			if budget > 0 and squad.given < squad.wanted then
				squad.given = squad.given + 1
				budget = budget - 1
				progress = true
			end
		end
	end

	for _, squad in ipairs(squads) do
		if squad.given > 0 then
			AddUncontrolledAircraft(squad.side, squad.unit, squad.given, squad.unit.parking_id, baseName)		--Add uncontrolled aircraft for this unit
		end
	end
end


-- --remove static aircraft that are linked to a carrier that is dead/not in mission
-- for side_name,side in pairs(mission.coalition) do											--side table(red/blue)
-- 	for country_n,country in pairs(side.country) do											--country table (number array)
-- 		if country.static then																--if country has static objects
-- 			for n = #country.static.group, 1, -1 do											--iterate through static groups backwards
-- 				local linkUnit = country.static.group[n].route.points[1].linkUnit			--ID of unit to which static is linked
-- 				if linkUnit then														--if static is linked to a unit
-- 					for _c,c in pairs(side.country) do										--country table (number array)
-- 						if c.ship then														--country has ships
-- 							for _g,g in pairs(c.ship.group) do								--groups table (number array)
-- 								for _u,u in pairs(g.units) do								--units table (number array)
-- 									if u.unitId == linkUnit then							--ship that static is linked to is found
-- 										if (g.probability and g.probability < 1) or u.dead then		--ship is dead or not in mission
-- 											table.remove(country.static.group, group_n)		--remove group of static unit from mission
-- 										end
-- 										break
-- 									end
-- 								end
-- 							end
-- 						end
-- 					end
-- 				end
-- 			end
-- 		end
-- 	end
-- end

-- Index ships by unitId for fast lookup
local shipIndex = {}
for _, side in pairs(mission.coalition) do
	for _, country in pairs(side.country) do
		if country.ship then
			for _, g in pairs(country.ship.group) do
				for _, u in pairs(g.units) do
					shipIndex[u.unitId] = { group = g, unit = u }
				end
			end
		end
	end
end

-- Remove static aircraft linked to dead/missing carriers
for _, side in pairs(mission.coalition) do
	for _, country in pairs(side.country) do
		if country.static then
			for n = #country.static.group, 1, -1 do
				local staticGroup = country.static.group[n]
				local linkUnit = staticGroup.route and staticGroup.route.points[1].linkUnit

				if linkUnit and shipIndex[linkUnit] then
					local linkedShip = shipIndex[linkUnit]
					if (linkedShip.group.probability and linkedShip.group.probability < 1) or linkedShip.unit.dead then
						table.remove(country.static.group, n)
					end
				end
			end
		end
	end
end
