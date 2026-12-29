--To run the campaign triggers. Evaluate trigger conditions, run trigger actions and append briefing text
--Initiated by MAIN_NextMission.lua
------------------------------------------------------------------------------------------------------- 



-- ===== DOCUMENTATION LUE PAR DCE_Manager (lignes --@ au-dessus d'une function) =====
-- Règles : les lignes commencent par --@ (pas "-- --@"), collées juste au-dessus de la ligne function (sans ligne vide).
--@doc texte                      une phrase d'explication (plusieurs possibles)
--@param nom | source=... | texte un par argument ; nom = celui de la parenthèse de la fonction. Champs libres : source= type= min= max= unit=
--@returns type | texte          pour les Return. : ce que la condition renvoie
--@example Action.X("a", 1)      exemple prêt à copier (facultatif)
--@category nom                  thème de la fonction (ex. airUnit -> "Air units") ; un nom nouveau crée un thème
--@deprecated raison             fonction obsolète : marquée dans les listes de choix
--@hide                          fonction non proposée
-- source= : flags, targets, targetNames, bases, units, zones, groups, vehicleGroups, groundGroups, groundUnits, AirUnit,
--           restrictedNames, restrictedFiles, borderFiles, /Dossier/*.ext, ou liste fixe (true/false, blue/red, a, b, c)
-- type=percent (0-100 et "%") ; type=number avec min= max= unit= (ex. min=0 | max=1 | unit=m/s)

--@doc    Hides or shows a vehicle or ship group.
--@param  groupname   | source=groundGroups | Name of the group
--@param  hidden_bool | source=true/false | true = hidden
--@example Action.GroupHidden("SAM-1", true)
-- function Action.GroupHidden(groupname, hidden_bool)

local debugKT = false
if DbgBaseTrace then DbgBaseTrace("DC_CheckTriggers: DEBUT") end	-- DIAG

----- campaign flags -----
if camp.flag == nil then
	camp.flag = {}
end

if not camp.automaticReinforce then
	-- print("DcCT Set automaticReinforce à 0 ={}")
	-- os.execute 'pause'
	camp.automaticReinforce = {
		blue = 0,
		red = 0,
		neutral = 0,
	}
end

if type(camp.automaticReinforce) ~= "table" and type(camp.automaticReinforce) == "number" then

	local tempValue = DeepCopy(camp.automaticReinforce)

	camp.automaticReinforce = {
		blue = tempValue,
		red = tempValue,
		neutral = tempValue,
	}
	--ATTENTION, ne pas mettre le code plus bas, cela reinitialise tout et refais eternellement le reinforcement
-- else
-- 	camp.automaticReinforce = {
-- 		blue = 0,
-- 		red = 0,
-- 		neutral = 0,
-- 	}
end

local old_flag = DeepCopy(camp.flag)												--copy campaign flags, so that modifications of flags do not affect condition of subsequent campaign triggers in same mission

local function dateToInt(d)
	-- _affiche(d, "dateToInt d: ")
    return d.year * 10000 + d.month * 100 + d.day
end

local function normalizeExpires(trigger)
    if not trigger.expires then
        return
    end

    -- déjà une table correcte
    if type(trigger.expires) == "table" then
        return
    end

    -- version legacy : string "{ day=20, month=7, year=1965 }"
    if type(trigger.expires) == "string" then
        local f, err = loadstring("return " .. trigger.expires)
        if f then
            local t = f()
            if type(t) == "table" and t.day and t.month and t.year then
                trigger.expires = t
            else
                trigger.expires = nil -- invalide → on ignore
            end
        else
            trigger.expires = nil
        end
    end
end


----- functions to return campaign information to build trigger conditions -----
Return = {}

	--return the time of day in seconds
	--@doc    Time of day of the mission, in seconds since midnight.
	--@returns number | Seconds (for example 43200 = 12:00)
	--@example Return.Time() > 43200
	function Return.Time()
		return camp.time
	end

	--return day of month
	--@doc    Day of the month of the campaign date.
	--@returns number | 1 to 31
	--@example Return.Day() == 15
	function Return.Day()
		return camp.date.day
	end

	--return month as number
	--@doc    Month of the campaign date.
	--@returns number | 1 to 12
	--@example Return.Month() == 7
	function Return.Month()
		return camp.date.month
	end

	--return year
	--@doc    Year of the campaign date.
	--@returns number | For example 1965
	--@example Return.Year() >= 1966
	function Return.Year()
		return camp.date.year
	end

	-- Return.DatePassed(year, month, day)
	-- Returns true if campaign date is on or after the given date
	-- Safe with time jumps
	--@doc    True when the campaign date is on or after the given date.
	--@doc    Safe when the campaign jumps several days at once.
	--@param  y           | Year, for example 1965
	--@param  m           | Month, 1 to 12
	--@param  d           | Day of the month
	--@returns boolean | true from that date on
	--@example Return.DatePassed(1965, 7, 20)
	function Return.DatePassed(y, m, d)
		local function toInt(year, month, day)
			return year * 10000 + month * 100 + day
		end

		return toInt(camp.date.year, camp.date.month, camp.date.day)
			>= toInt(y, m, d)
	end

	--@doc    True while the campaign date is strictly before the given date.
	--@doc    The opposite of DatePassed: DateBefore(y, m, d) is true exactly when DatePassed(y, m, d) is false.
	--@param  y        | type=number | min=1900 | Year, for example 1972
	--@param  m        | type=number | min=1 | max=12 | Month, 1 to 12
	--@param  d        | type=number | min=1 | max=31 | Day of the month
	--@returns boolean | true until the day before that date
	--@example Return.DateBefore(1972, 7, 5)
	function Return.DateBefore(y, m, d)
		return dateToInt(camp.date) < dateToInt({ year = y, month = m, day = d })
	end
	
	--return mission number
	--@doc    Number of the current campaign mission.
	--@returns number | 1 for the first mission
	--@example Return.Mission() >= 5
	function Return.Mission()
		return camp.mission
	end

	--return campagn flag
	--@doc    Value of a campaign flag.
	--@doc    Flags changed by other triggers in the same mission are not seen yet: the value is the one from the start of the mission.
	--@param  arg         | source=flags | Flag: a number (802) or a name ("zoneA")
	--@returns number, boolean or text | The flag value (nil if it was never set)
	--@example Return.CampFlag(802) == 1
	function Return.CampFlag(arg)
		return old_flag[arg]													--return old_flag (unmodified by other campaign trigger in same mission)		
	end

	--return if air unit is active
	--@doc    Is this air unit (squadron) active?
	--@param  name        | source=units | Name of the air unit, as in oob_air
	--@returns boolean | true if active, false if deactivated
	--@example Return.AirUnitActive("28 GvIAP")
	function Return.AirUnitActive(name)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == name then										--unit found
					if unit.inactive == true then
						return false
					else
						return true
					end
				end
			end
		end
	end

	--return if target is active
	--@doc    Is this target active?
	--@param  targetName  | source=targets | Title of the target (titleName)
	--@returns boolean | true if the target is active, false if not
	--@example Return.targetIsActive("Tiyas Airbase")
	function Return.targetIsActive(targetName)
		if debugKT then print(" 	 Return.targetIsActive---> : ".." "..tostring(targetName)) end
		for sidename, targets in pairs(targetlist) do
			for targetN, target in pairs(targets) do
				if target.titleName and  target.titleName == targetName then
					if target.inactive == true then
						if debugKT then print(" 	 Return.targetIsActive---> : return false") end
						return false
					else
						if debugKT then print(" 	 Return.targetIsActive---> : return true") end
						return true
					end
				end
			end
		end
	end

	--return number of ready aircraft for an air unit
	--@doc    Number of ready aircraft in an air unit.
	--@param  name        | source=units | Name of the air unit
	--@returns number | Ready aircraft (0 if the unit is not found)
	--@example Return.AirUnitReady("28 GvIAP") >= 4
	function Return.AirUnitReady(name)
		local found
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == name then										--unit found
					if unit.roster.ready then
						found = true
						if debugKT then print(" 	 Return.AirUnitReady---> : "..name.." "..tostring(unit.roster.ready)) end
						return unit.roster.ready									--return number of ready aircraft
					end
				end
			end
		end
		if not found then
			return 0
		end
	end

	--return number of ready + damaged aircraft for an air unit
	--@doc    Number of aircraft still alive in an air unit: ready + damaged + reserve.
	--@param  name        | source=units | Name of the air unit
	--@returns number | Aircraft alive
	--@example Return.AirUnitAlive("28 GvIAP") < 6
	function Return.AirUnitAlive(name)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == name then										--unit found
					local Reserves = 0
					if unit.roster.reserve then
						Reserves = unit.roster.reserve
					end
					return unit.roster.ready + unit.roster.damaged + Reserves	--return number of ready and damaged aircraft
				end
			end
		end
	end

		--return number of ready + damaged + reserve aircraft by side
	--@doc    Total aircraft alive for one side: ready + damaged + reserve of all active air units.
	--@doc    Negative values in oob_air are counted as 0 (and reported in the log).
	--@doc    Returns 9999 when the side has no aircraft yet at mission 1 or before.
	--@param  sideTest    | source=blue/red | Side: "blue" or "red"
	--@returns number | Aircraft alive
	--@example Return.totalAirUnitAliveBySide("blue") < 20
	function Return.totalAirUnitAliveBySide(sideTest)
		local sum = 0

		for side_name, side in pairs(oob_air) do									--iterate through sides in oob_air
			if side_name == sideTest then
				for unit_n,unit in pairs(side) do									--iterate through units in side
					if not unit.inactive and unit.roster then
						local ready    = unit.roster.ready    or 0
						local reserve  = unit.roster.reserve  or 0
						local damaged  = unit.roster.damaged  or 0

						--valeur negative = incoherence dans oob_air : on la signale et on la compte pour 0
						if ready < 0 or reserve < 0 or damaged < 0 then
							AddLog("DcCT ATTENTION effectif negatif, unite "..tostring(unit.name)
								.." ("..tostring(side_name)..") ready="..tostring(ready)
								.." reserve="..tostring(reserve).." damaged="..tostring(damaged))
							print("DcCT ATTENTION effectif negatif, unite "..tostring(unit.name)
								.." ("..tostring(side_name)..") ready="..tostring(ready)
								.." reserve="..tostring(reserve).." damaged="..tostring(damaged))
						end

						sum = sum + math.max(0, ready) + math.max(0, reserve) + math.max(0, damaged)
					end
				end
			end
		end

		if sum == 0 and camp.mission <= 1 then
			sum = 9999
		end
		-- print("DcCT sideTest:B "..tostring(sideTest).." sum: "..tostring(sum).." nbMission "..tostring(camp.mission))
		return sum
	end

	--return air unit base
	--@doc    Name of the airbase where the air unit is based.
	--@param  name        | source=units | Name of the air unit
	--@returns text | Airbase name
	--@example Return.AirUnitBase("28 GvIAP") == "Tiyas"
	function Return.AirUnitBase(name)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == name then										--unit found
					return unit.base											--return base
				end
			end
		end
	end

	--return air unit player
	--@doc    Can players fly this air unit?
	--@param  name        | source=units | Name of the air unit
	--@returns boolean | true if playable
	--@example Return.AirUnitPlayer("28 GvIAP")
	function Return.AirUnitPlayer(name)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == name then										--unit found
					return unit.player											--return player
				end
			end
		end
	end

	--return alive percentage of target
	--@doc    Percentage of the target that is still alive.
	--@param  targetName  | source=targets | Title of the target (titleName)
	--@returns number | 0 to 100 (100 if nothing was destroyed)
	--@example Return.TargetAlive("Tiyas Airbase") < 50
	function Return.TargetAlive(targetName)
		local foundTarget = false
		for side_name, targets in pairs(targetlist) do								--iterate through sides in targetlist
			for targetN, target in pairs(targets) do							--iterate through targets in side
				if target.titleName and  target.titleName == targetName then								--target found
					foundTarget = true
					if target.alive then
						return target.alive											--return alive percentage of target
					else
						return 100
					end

				end
			end
		end
		if not foundTarget and Debug.debug  then
			AddLog("DcCT no found |"..tostring(targetName).."| in targetList, from campTriggers condition ")
		end
	end

	--Strategics bâtiments que j'ajoute parfois dans certaines campagnes (strategics : avec les noms des bâtiments)
	-- +
	--bâtiments de la carte (coordonnées) 

	--return alive percentage of target
	--@doc    Percentage of the structures of a base that are still alive.
	--@doc    Looks for a target with this title or an airbase with this name. Only elements with the attribute "Structure" are counted.
	--@param  basename    | source=bases | Airbase name or target title
	--@returns number | 0 to 100 (100 if there is nothing to count)
	--@example Return.BaseAlive("Tiyas") < 40
	function Return.BaseAlive(basename)
		local foundBase = false
		local nTotal = 0
		local nElementDead = 0
		local returnValue

		for side_name, targets in pairs(targetlist) do								--iterate through sides in targetlist
			for targetN, target in pairs(targets) do							--iterate through targets in side
				if target.titleName and target.titleName == basename or basename == target.db_airbaseName then

					local rightAttribute = false
					foundBase = true

					-- print("DcCT DEBUT Return.BaseAlive(basename) "..basename.." "..tostring(rightAttribute))

					if  target.attributes then
						if tostring(target.attributes) == "Structure" then
							rightAttribute = true
						elseif type(target.attributes) == "table" then
							for n , attribute in  pairs(target.attributes) do
								if attribute == "Structure" then
									rightAttribute = true
								end
							end
						end
					end

					if type(target.elements) == "table" then
						if rightAttribute then
							nTotal = nTotal + #target.elements
						end
						for element_n, element in pairs(target.elements) do
							if rightAttribute and element.dead then
								nElementDead = nElementDead + 1
								-- print("DcCT Return.BaseAlive nElementDead "..nElementDead.." element.name: "..tostring(element.name).." rightAttribute: "..tostring(rightAttribute))
							end
						end
					end
				end
			end
		end

		-- if foundBase then 
		if nTotal > 0 then
			returnValue = (1 - (nElementDead / nTotal)) * 100
			-- print("DcCT Return.BaseAlive() PASSE D ")
		else
			returnValue = 100
			-- print("DcCT Return.BaseAlive() PASSE E ")
		end


		db_airbases[basename].baseAlive = returnValue

		return returnValue
	end

	--return vehicle/ship units dead
	--@doc    Is this vehicle or ship unit dead?
	--@param  unitname    | Name of the unit (not the group), as in oob_ground
	--@returns boolean | true if dead
	--@example Return.UnitDead("SAM-1-1")
	function Return.UnitDead(unitname)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "vehicle" or typename == "ship" then			--for vehciles or ships
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							for unit_n,unit in pairs(group.units) do			--iterate through units
								if unit.name == unitname then					--unit found
									if unit.dead then							--unit is dead
										return true								--return true
									end
								end
							end
						end
					end
				end
			end
		end
		return false
	end

	--return vehicle/ship group hidden status
	--@doc    Is this vehicle or ship group hidden (not placed in the mission)?
	--@param  groupname   | Name of the group, as in oob_ground
	--@returns boolean | true if hidden
	--@example Return.GroupHidden("SAM-1")
	function Return.GroupHidden(groupname)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "vehicle" or typename == "ship" then			--for vehciles or ships
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							if group.name == groupname then						--group is found
								return group.hidden								--return group hiden status
							end
						end
					end
				end
			end
		end
	end

	--return vehicle/ship group probability status
	--@doc    Chance (0 to 1) that this vehicle or ship group appears in the mission.
	--@param  groupname   | Name of the group, as in oob_ground
	--@returns number | 0 to 1 (1 if the group has no probability)
	--@example Return.GroupProbability("SAM-1") < 1
	function Return.GroupProbability(groupname)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "vehicle" or typename == "ship" then			--for vehciles or ships
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							if group.name == groupname then						--group is found
								local prob = group.probability
								if prob == nil then								--if the value is nil
									prob = 1									--then probability of spawn is 1
								end
								return prob										--return group probability of spawn value
							end
						end
					end
				end
			end
		end
	end

	--return boolean whether ship group is in polygon
	--@doc    Is the ship group inside an area?
	--@doc    1 point: exactly on it. 2 points: on the line between them. 3 points or more: inside the polygon.
	--@param  GroupName   | source=groups | Name of the ship group
	--@param  PolyZonesTable | source=zones | Reference points (trigger zones of base_mission.miz) that make the area
	--@returns boolean | true if inside
	--@example Return.ShipGroupInPoly("TF-59", { "Zone1", "Zone2", "Zone3" })
	function Return.ShipGroupInPoly(GroupName, PolyZonesTable)
		for coal_name,coal in pairs(oob_ground) do												--go through sides(red/blue)	
			for country_n,country in ipairs(coal) do											--go through countries
				if country.ship then															--country has ships
					for group_n,group in ipairs(country.ship.group) do							--go through groups
						if group.name == GroupName then											--group found
							local point = {														--local table to store group position
								x = group.x,
								y = group.y
							}
							local campZone = CampZoneFromNames(PolyZonesTable)		--forme de camp_zones
							if campZone then
								return IsInCampZone(campZone, point.x, point.y)
							end
							if #PolyZonesTable == 1 then										--if polygon has just one point
								if point.x == Refpoint[PolyZonesTable[1]].x and point.y == Refpoint[PolyZonesTable[1]].y then		--group is exactly on point
									return true
								else
									return false
								end
							elseif #PolyZonesTable == 2 then									--if polygon has two points
								local p1 = Refpoint[PolyZonesTable[1]]
								local p2 = Refpoint[PolyZonesTable[2]]
								if (point.x >= p1.x and point.x <= p2.x) or (point.x >= p2.x and point.x <= p1.x) then		--point.x is between x-component of p1 and p2
									if (point.y >= p1.y and point.y <= p2.y) or (point.y >= p2.y and point.y <= p1.y) then	--point.y is between y-component of p1 and p2
										local dx = p2.x - p1.x
										local dy = p2.y - p1.y
										if math.floor(dx / (point.x - p1.x) * 1000) == math.floor(dy / (point.y - p1.y) * 1000) then		--point is on line defined by p1 and p2
											return true
										else
											return false
										end
									end
								end
							else																--if polygon has more than two points
								local poly = {}													--table to store x-y coordinates of all points of polygon
								for n = 1, #PolyZonesTable do
									poly[n] = Refpoint[PolyZonesTable[n]]
								end
								return CheckPointInPolygon(point, poly)							--checks if point is in polygon, returns true or false
							end
						end
					end
				end
			end
		end
	end



		--returns the logistics of a base in weight
	--@doc    Logistics stock of a base, in kg.
	--@param  placeName   | source=bases | Airbase name
	--@returns number | Weight in kg (0 if none)
	--@example Return.PlaceLogistic("Tiyas") > 5000
	function Return.PlaceLogistic(placeName)
		for db_baseName, base_ in pairs(db_airbases) do								--iterate through sides in oob_air		
			if db_baseName == placeName  then										--unit found
				if base_.logistic then
					return base_.logistic
				else
					return 0
				end
			end
		end
	end

	--return alive percentage of target
	--@doc    Logistics stock of a base as a percentage of an objective.
	--@param  placeName   | source=bases | Airbase name
	--@param  weightObjectif | Objective weight in kg
	--@returns number | Percentage (0 if no stock)
	--@example Return.LogisticObjectif("Tiyas", 10000) >= 100
	function Return.LogisticObjectif(placeName, weightObjectif)
		for db_baseName, base_ in pairs(db_airbases) do								--iterate through sides in oob_air		
			if db_baseName == placeName  then										--unit found
				if base_.logistic then
					local result = math.ceil(base_.logistic / weightObjectif * 100)
					return result
				else
					return 0
				end
			end
		end
	end
	
	
	--------------------------------------------------------------------------------
	-- Wargame (DCE_Manager) : etat des zones, lu dans Active/wargame_zones.lua
	-- Fichier reecrit par DCE_Manager juste avant la generation de la mission.
	--------------------------------------------------------------------------------
	local wargameCache = { loaded = false, zones = {} }

	local function getWargameZones()
		if not wargameCache.loaded then
			wargameCache.loaded = true
			local chunk = loadfile("Active/wargame_zones.lua")
			if chunk then
				local env = {}
				setfenv(chunk, env)
				local ok = pcall(chunk)
				if ok and type(env.wargame_zones_active) == "table" then
					wargameCache.zones = env.wargame_zones_active
				end
			end
		end
		return wargameCache.zones
	end

	--@doc    Side that holds a wargame zone.
	--@doc    Returns nothing (nil) if the zone does not exist or the wargame has not run yet.
	--@param  zone        | Name of the wargame zone, for example "CQ95"
	--@returns text | "blue" or "red"
	--@example Return.WargameZoneSide("CQ95") == "blue"
	--@category wargame
	function Return.WargameZoneSide(zone)
		local z = getWargameZones()[zone]
		if z then
			return z.control
		end
	end

	--@doc    Is this wargame zone held by the given side?
	--@param  zone        | Name of the wargame zone, for example "CQ95"
	--@param  side        | source=blue/red | Side: "blue" or "red"
	--@returns boolean | true if that side holds the zone
	--@example Return.WargameZoneHeldBy("CQ95", "blue")
	--@category wargame
	function Return.WargameZoneHeldBy(zone, side)
		return Return.WargameZoneSide(zone) == side
	end

	--@doc    Total force of one side inside a wargame zone (0 if nothing there).
	--@param  zone        | Name of the wargame zone, for example "CQ95"
	--@param  side        | source=blue/red | Side: "blue" or "red"
	--@returns number | Force power (for example 50)
	--@example Return.WargameZoneForce("CQ95", "red") < 20
	--@category wargame
	function Return.WargameZoneForce(zone, side)
		local total = 0
		local z = getWargameZones()[zone]
		if z and z.formations then
			for _, f in pairs(z.formations) do
				if f.side == side then
					total = total + (f.forcePower or 0)
				end
			end
		end
		return total
	end

	--@doc    Number of wargame zones held by one side.
	--@param  side        | source=blue/red | Side: "blue" or "red"
	--@returns number | Count of zones
	--@example Return.WargameSideZones("red") <= 5
	--@category wargame
	function Return.WargameSideZones(side)
		local n = 0
		for _, z in pairs(getWargameZones()) do
			if z.control == side then
				n = n + 1
			end
		end
		return n
	end

----- functions to buld trigger actions -----
Action = {}

	--void action
	--@hide
	function Action.None()
	end

	--@doc    Adds a paragraph to the briefing. The same text is never added twice.
	--@category Briefing 
	--@param  text  | Text added to the briefing
	--@param  clear | source=true/false | Not used: the engine does the same thing either way
	--@example Action.Text("Several SAM sites have been added to the list.", false)
	function Action.Text(text, clear)
		--n'ajoute pas le texte s'il existe deja

		if debugKT then
			print("DcCT PBriefing_text "..type(Briefing_text))
			print("DcCT arg "..type(text))

			_affiche(Briefing_text, "Briefing_text DcCT")
			_affiche(text, "text")
		end

		--pour ne pas reecrire la meme chose
		if string.find(Briefing_text, text) then
			-- print("DcCT PASSE B ")
			return
		end

		if clear then
			-- Briefing_status = ""												--clear briefing text from previous mission instances
			Briefing_text = Briefing_text .. text .. " \n \n"					--add trigger text to briefing text of this mission instance with double new line
			-- print("DcCT PASSE C "..Briefing_text)
		else
			Briefing_text = Briefing_text .. text .. " \n \n"					--add trigger text to briefing text of this mission instance with double new line
			-- print("DcCT PASSE D "..Briefing_text)
		end
	end

	--add briefing picture
	--@doc    Adds a picture to the briefing of one side or of both.
	--@category Briefing 
	--@param  filename    | source=/Images/*.* | Picture file, from the Images folder of the campaign
	--@param  side        | source=blue/red/all | Which side sees it. Empty = both
	--@example Action.AddImage("map1.jpg", "blue")
	function Action.AddImage(filename, side)
		if side == "blue"  then
			table.insert(BriefingImagesB, filename)									--add filename to briefing images table, will be added to mission file when this gets created
			-- print("DcCT Action.AddImage blue "..filename)
		elseif side == "red"  then
			table.insert(BriefingImagesR, filename)
		elseif side == "all" or side == "" or side == nil then
			-- print("DcCT Action.AddImage all "..filename)
			table.insert(BriefingImagesB, filename)
			table.insert(BriefingImagesR, filename)
		end
	end

	--set campagn flag to value
	--@category Flag
	--@doc    Gives a value to a campaign flag.
	--@param  n           | source=flags | Flag: a number (802) or a name ("zoneA")
	--@param  value       | Number, true/false or text
	--@example Action.SetCampFlag(802, 1)
	function Action.SetCampFlag(n, value)
		camp.flag[n] = value
	end

	--add or subtract to campaign flag
	--@category Flag
	--@doc    Adds a number to a campaign flag (a negative number subtracts).
	--@doc    The flag must already have a value, or the engine stops.
	--@param  n           | source=flags | Flag: a number (802) or a name ("zoneA")
	--@param  add         | Number to add
	--@example Action.AddCampFlag(802, 1)
	function Action.AddCampFlag(n, add)
		camp.flag[n] = camp.flag[n] + add
	end
	
	
	--send a reserve formation to a wargame zone
	--@category wargame
	--@doc    Sends a formation from the reserve to a wargame zone, at full strength.
	--@doc    It arrives on the next wargame turn if the zone is friendly and not full, otherwise it waits.
	--@doc    Use the exact formation name and zone name from the wargame editor, without accents.
	--@param  formation   | Name of the formation in the reserve, for example "Secteur-30"
	--@param  zone        | Name of the zone that receives it, for example "CQ95"
	--@example Action.WargameDeploy("Secteur-30", "CQ95")
	function Action.WargameDeploy(formation, zone)
		-- meme nettoyage que DCE_Manager : tout ce qui n'est pas lettre ou chiffre devient _
		local function cle(s)
			return (string.gsub(tostring(s or ""), "[^%w]", "_"))
		end
		camp.flag["wg_deploy__" .. cle(formation) .. "__" .. cle(zone)] = true
	end

	--land a wave plan on a wargame beach
	--@category wargame
	--@doc    Launches a landing plan (a LANDING box drawn in the wargame editor). ONE trigger starts the whole plan:
	--@doc    the waves land one after the other, in the order of their Wave numbers, with no other trigger.
	--@doc    A wave that attacks an enemy beach is judged like a fight: it arrives with a strength proportional to the force ratio.
	--@doc    If it fails it tries again next turn while it still has a chance, then it is abandoned and the next wave goes.
	--@doc    The beach is the one drawn on the plan, unless you give another zone (for example when the forces change).
	--@param  plan        | Name of the landing plan, for example "LANDING_1"
	--@param  zone        | Optional. Beach to attack instead of the one of the plan, for example "Secteur-26"
	--@param  gap         | Optional. Turns between two waves (default: the setting of wargame_balance.lua)
	--@example Action.WargameLand("LANDING_1")
	--@example Action.WargameLand("LANDING_1", "Secteur-26", 2)
	function Action.WargameLand(plan, zone, gap)
		-- meme nettoyage que DCE_Manager : tout ce qui n'est pas lettre ou chiffre devient _
		local function cle(s)
			return (string.gsub(tostring(s or ""), "[^%w]", "_"))
		end
		local name = "wg_land__" .. cle(plan)
		if zone ~= nil and zone ~= "" then
			name = name .. "__" .. cle(zone)
		elseif gap ~= nil then
			name = name .. "__default"
		end
		if gap ~= nil then
			name = name .. "__" .. math.floor(tonumber(gap) or 0)
		end
		camp.flag[name] = true
	end

	--end campaign
	--@doc    Ends the campaign with this result. The engine stops and asks to press a key.
	--@category Campaign , Briefing
	--@param  arg         | source=win/draw/loss | Result of the campaign
	--@example Action.CampaignEnd("win")
	function Action.CampaignEnd(arg)
		EndCampaign = arg
		camp.endCampaign = arg

		--quel trigger provoque la fin ? la boucle des triggers memorise sa cle dans DbgCurrentTrigger
		local trig = camp_triggers[DbgCurrentTrigger]
		local trigName = "inconnu (appel hors de la boucle des triggers)"
		local trigCond = "inconnue"
		if trig then
			trigName = tostring(trig.name or DbgCurrentTrigger)
			trigCond = tostring(trig.condition)
		end
		camp.endTrigger = trigName

		--les chiffres qui servent aux conditions de victoire/defaite, tels qu'ils sont a cet instant
		local lines = {}
		table.insert(lines, "FIN DE CAMPAGNE : "..tostring(arg))
		table.insert(lines, "Trigger a l origine de la fin : "..trigName)
		table.insert(lines, "Condition (vraie) : "..trigCond)
		table.insert(lines, "Date "..tostring(camp.date.day).."."..tostring(camp.date.month).."."..tostring(camp.date.year)..", mission "..tostring(camp.mission)..", passe de generation "..tostring(MissionInstance))

		for _, side in ipairs({"blue", "red"}) do
			local g = GroundTarget and GroundTarget[side]
			if g then
				table.insert(lines, "GroundTarget["..side.."] : "..tostring(g.percent).."% ("..tostring(g.alive).." cibles vivantes sur "..tostring(g.total)..")")
			end
		end

		if GroundZoneTarget then
			for side, zones in pairs(GroundZoneTarget) do
				for zoneName, z in pairs(zones) do
					table.insert(lines, "GroundZoneTarget["..side.."]["..tostring(zoneName).."] : "..tostring(z.percent).."% ("..tostring(z.alive).." / "..tostring(z.total)..")")
				end
			end
		end

		table.insert(lines, "Avions en vie : blue "..tostring(Return.totalAirUnitAliveBySide("blue")).." / red "..tostring(Return.totalAirUnitAliveBySide("red")))

		print()
		print("********************ATTENTION******************")
		for _, line in ipairs(lines) do
			print(" "..line)
			AddLog(line)
		end
		print("*************** Attention, take into account that the campaign is over, press to see the rest..****************")
		print("********************ATTENTION******************") os.execute 'pause'
	end

	--set target active/inactive
	local targetFound = false
	--@doc    Activates or deactivates a target.
	--@category Target
	--@param  targetName  | source=targets | Title of the target (titleName)
	--@param  state       | source=true/false | true = active, false = inactive
	--@example Action.TargetActive("Tiyas Airbase", true)
	function Action.TargetActive(targetName, state)
		for sidename, targets in pairs(targetlist) do
			for targetN, target in pairs(targets) do
				if target.titleName and  target.titleName == targetName then
					if state == true then										--state argument is true
						target.inactive = false									--make inactive false
						targetFound = true
					elseif state == false then									--state argument is false
						target.inactive = true									--make inactive true
						targetFound = true
					end
				end
			end
		end
		if not targetFound then
			print("DcCT not found "..targetName.." in targetlist file") os.execute 'pause'
		end
	end

	--set target priority
	--@doc    Changes the priority of a target.
	--@category Target
	--@param  targetName  | source=targets | Title of the target (titleName)
	--@param  priority    | New priority (a number)
	--@example Action.TargetPriority("Tiyas Airbase", 5)
	function Action.TargetPriority(targetName, priority)
		for sidename, targets in pairs(targetlist) do
			for targetN, target in pairs(targets) do
				if target.titleName and  target.titleName == targetName then
					target.priority = priority
					break
				end
			end
		end
	end


	--@doc    Changes the weather settings of the campaign (conf_mod weather).
	--@doc    Text with the values to change: "weather = { pHigh = 78, refTemp = 30 }". Settings not written keep their value.
	--@doc    Read by the engine: pHigh (becomes trend), refTemp, trend, variance, instability, windActivity, winDirection. pLow and weatherChangeRate are not read.
	--@category Weather
	--@param  new_Weather | Text "weather = { ... }" (the Weather editor writes it for you)
	--@example Action.SetWeather("weather = { pHigh = 78, refTemp = 30 }")
	function Action.SetWeather(new_Weather)
		local weather
		loadstring(new_Weather)()
		
		if weather.pHigh then Weather.trend = weather.pHigh end
		if weather.refTemp then Weather.refTemp = weather.refTemp end


		if weather.trend then Weather.trend = weather.trend end
		if weather.variance then Weather.variance = weather.variance end
		if weather.instability then Weather.instability = weather.instability end
		if weather.windActivity then Weather.windActivity = weather.windActivity end
		if weather.winDirection then Weather.winDirection = weather.winDirection end

		-- UpdateConfMod(mission_ini.weather, nil,  "DC_CheckTriggers "..debug.getinfo(1).currentline)
		UpdateConfMod(campMod.weather, nil,  "DC_CheckTriggers "..debug.getinfo(1).currentline)

		--TODO UpdateConfMod vraiment util?

	end



	--set unit active/inactive
	--@doc    Activates or deactivates an air unit (squadron).
	--@category AirUnit
	--@param  unitName    | source=units | Name of the air unit
	--@param  state       | source=true/false | true = active, false = inactive
	--@example Action.AirUnitActive("28 GvIAP", false)
	function Action.AirUnitActive(unitName, state)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == unitName then									--unit found
					if state == true then										--state argument is true
						unit.inactive = false									--make inactive false
					elseif state == false then									--state argument is false
						unit.inactive = true									--make inactive true
					end
				end
			end
		end
	end

	--set unit active/inactive
	--@doc    Kills a helicopter unit of oob_ground (a rescue helicopter for example).
	--@hide
	--@param  pedroName   | Name of the helicopter unit
	--@example Action.KillPedro("Pedro-1")
	function Action.KillPedro(pedroName)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "helicopter"  then							--for helicopter
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							for unit_n,unit in pairs(group.units) do			--iterate through units
								if unit.name == pedroName then					--unit found
									unit.dead = true
								end
							end
						end
					end
				end
			end
		end
	end


	--Miguel21 modification M40.g : Template Active GroundGroup moving front (f: sideBase)
	--set side base
	--@doc    Gives an airbase (and its target) to the other side.
	--@doc    Used for a moving front: the base changes side in db_airbases and in the target list.
	--@category AirBase
	--@param  newSide     | source=blue/red | New side of the base
	--@param  baseName    | source=bases | Airbase name
	--@example Action.SideBase("blue", "Tiyas")
	function Action.SideBase(newSide, baseName)

		if newSide == "blue" then
			OldSide = "red"
		else
			OldSide = "blue"
		end

		for db_baseName, base in pairs(db_airbases) do							--iterate through sides in db_airbases
			if db_baseName == baseName then										--unit found
				base.side = newSide												--set new airbase for unit
			end
		end

		--change de camp dans le target liste
		--attention, les camps sont inversé, c'est le camp du target, ou la targetlist d'un camp (trouc de ouf)
		for side_name, targets in pairs(targetlist) do													--Iterate through all side
			for targetN, target in pairs(targets) do												--Iterat through all targets
				if target.titleName and target.titleName == baseName and newSide  == side_name then
					targetlist[OldSide][baseName] = targetlist[side_name][baseName]			--integration de ce target dans le camp oppos�				
					targetlist[side_name][baseName] = nil										--suppression de ce target de l'ancien camp		
				end
			end
		end

		--change de camp dans le oob
		for country_n, country  in pairs(oob_ground[OldSide]) do													--Iterate through all side
			if country.static then															--country has ships
				for group_n, _group in ipairs(country.static.group) do							--go through groups
					if  string.find(_group.name, baseName) then
						table.insert(oob_ground[newSide][1].static.group, _group )
						table.remove(oob_ground[OldSide][country_n].static.group, group_n)
					end
				end
			end

			--Cef ne veut pas changer les vehicules de camp :( ^^
			-- if country.vehicle then															--country has ships
				-- for group_n, _group in ipairs(country.vehicle.group) do							--go through groups
					-- if  string.find(_group.name,baseName) then
						-- table.insert(oob_ground[NewSide][1].vehicle.group, _group )						
						-- table.remove(oob_ground[OldSide][country_n].vehicle.group, group_n)
					-- end
				-- end
			-- end
		end

	end

	--activates or deactivates a base and the units stationed on it 
	function ActivateBaseAndAssociatedTargets(baseName, active)
		local inactive
		if active then
			inactive = false
		else
			inactive = true
		end

		for db_baseName, base in pairs(db_airbases) do
			if db_baseName == baseName then
				base.inactive = inactive
				-- if debugKT then print(" 	ActivateBaseAndAssociatedTargets DcCT "..db_baseName.." "..tostring(active)) end
				break
			end
		end

		for sidename, targets in pairs(targetlist) do
			for targetN, target in pairs(targets) do
				if target.db_airbaseName == baseName then
					if target.alwaysActive == nil or target.alwaysActive == false  then
						if target.inactive ~= inactive then
							target.inactive = inactive
							-- if debugKT then print(" 	ActivateBaseAndAssociatedTargets DcCT "..tname.." "..tostring(active)) end
						end
					else
						if debugKT then print(" 	ActivateBaseAndAssociatedTargets DcCT alwaysActive=true impossible à désactiver "..baseName.." "..tostring(active)) end
					end
				end
			end
		end

	end

	--activates or deactivates a base and the units stationed on it 
	--@doc    Activates or deactivates a base and the air units stationed on it.
	--@category AirBase
	--@param  baseName    | source=bases | Airbase name
	--@param  activeBase  | source=true/false | true = active, false = inactive
	--@example Action.ActivateBaseAndItsUnits("Tiyas", false)
	function Action.ActivateBaseAndItsUnits(baseName, activeBase)
		local inactive
		local baseMutation

		if activeBase then
			inactive = false
		else
			inactive = true
		end

		if debugKT then print(" 	->START function Action.ActivateBaseAndItsUnits   "..baseName) end

		for db_baseName, base in pairs(db_airbases) do
			if db_baseName == baseName and base.inactive ~= inactive then
				base.inactive = inactive
				if debugKT then print(" 		         ->ActivateBaseAndItsUnits db_airbases  "..baseName.." base.inactive? "..tostring(base.inactive)) end
				break
			end
		end

		for side_name, side in pairs(oob_air) do
			for unit_n, unit in pairs(side) do

				--parse toutes les unités qui sont stationnées sur la base en question
				--et regarde s'il est possible de les transferer ailleurs
				--ou alors, ces unités sont désactivée dans moveToAnotherBaseOrDeactivate
				if unit.base == baseName then

					local transfertPossible = false
					if unit.baseAlternative then
						if debugKT then print("		 		->ActivateBaseAndItsUnits baseAlternative oob_air.inactive? "..tostring(unit.inactive).." : "..tostring(unit.name)) end

						transfertPossible = Action.moveToAnotherBaseOrDeactivate(unit.name, unit.baseAlternative )

					else

						if unit.inactive ~= inactive then
							if inactive == true then

								unit.inactive = inactive
								unit.disabledByDCE = true

								if debugKT then print("		 		->ActivateBaseAndItsUnits oob_air.inactive "..tostring(unit.inactive).." : "..tostring(unit.name)) end

							elseif inactive == false and unit.disabledByDCE then

								unit.inactive = inactive
								unit.disabledByDCE = nil

								if debugKT then print("		 		->ActivateBaseAndItsUnits oob_air.inactive "..tostring(unit.inactive).." : "..tostring(unit.name)) end

							end
						end
					end
				end
			end
		end

		--attention, ce script active automatiquement les targets des bases, ce qui nest pas toujours voulue (NAM)
		-- for sidename, targets in pairs(targetlist) do
		-- 	for targetN, target in pairs(targets) do
		-- 		if target.db_airbaseName == baseName then
		-- 			if target.inactive ~= inactive then
		-- 				target.inactive = inactive
		-- 				if debugKT then print("		 		->ActivateBaseAndItsUnits targetlist "..baseName.." target.inactive?: "..tostring(target.inactive)) end
		-- 			end
		-- 		end
		-- 	end
		-- end

		if debugKT then print(" 	->FIN function Action.ActivateBaseAndItsUnits   "..baseName) end

	end


	--set unit base
		-- Action.AirUnitBase()

		-- bouger un squad en indiquant seulement la base de destination
		-- 'Action.AirUnitBase("28 GvIAP", {"Tiyas","Damascus Airbase"})',

	--@doc    Moves an air unit to another base.
	--@doc    The destination is one base name, or a list with one name (a longer list is read by moveToAnotherBaseOrDeactivate).
	--@category AirUnit
	--@param  unitName    | source=units | Name of the air unit
	--@param  tab_baseName | source=bases | Destination airbase
	--@example Action.AirUnitBase("28 GvIAP", "Tiyas")
	function Action.AirUnitBase(unitName, tab_baseName)

		local function AirUnitBaseInternal(arg2_unitName, arg2_baseDestination)
			if type(arg2_baseDestination) ~= "string" then
				-- print("DcCT AirUnitBase ERROR unitName: "..tostring(arg2_unitName).." the destination database is a table")
				-- _affiche(arg2_baseDestination, "DcCT baseDestination") os.execute 'pause'
			end

			for side_name, air in pairs(oob_air) do
				for unit_n, unit in pairs(air) do
					if unit.name == arg2_unitName and unit.base ~= arg2_baseDestination then
						unit.base = arg2_baseDestination										--set new airbase for unit
						-- ActivateBaseAndAssociatedTargets(baseDestination, true)
						Action.Text(arg2_unitName.."  move to anotherBase: "..AliasBaseName(arg2_baseDestination))
					end
				end
			end
		end

		if type(tab_baseName) == "string" then
			AirUnitBaseInternal(unitName, tab_baseName )
		elseif type(tab_baseName) == "table" and #tab_baseName == 1 then
			AirUnitBaseInternal(unitName, tab_baseName[1] )
		elseif type(tab_baseName) == "table" and #tab_baseName > 1 then
			for n, baseName in ipairs(tab_baseName) do
				--TODO placeToBeFound n'est plus utiliser, pourquoi?
				-- placeToBeFound = AirUnitBaseInternal(unitName, baseName )
				break
			end
		end


	end



	--move a unit to another air base
		-- Action.moveToAnotherBaseOrDeactivate()

		-- bouger UN squad en indiquant seulement la base de destination
		-- 'Action.moveToAnotherBaseOrDeactivate("28 GvIAP", {"Tiyas","Damascus Airbase"})',


	--@doc    Tries the bases of the list in order and moves the air unit to the first one that can take it.
	--@doc    A base can take it if it is on the same side, at least 20% alive and (planes only) a runway at least 50% alive.
	--@doc    If no base can take it, the unit is deactivated and a text is added to the briefing.
	--@category AirUnit
	--@param  unitName    | source=units | Name of the air unit
	--@param  baseAlternative | source=bases | Bases to try, in order (one name or a list)
	--@returns boolean | true if the unit was moved
	--@example Action.moveToAnotherBaseOrDeactivate("28 GvIAP", { "Tiyas", "Damascus Airbase" })
	function Action.moveToAnotherBaseOrDeactivate(unitName, baseAlternative)
		if debugKT then print(" ->START function Action.moveToAnotherBaseOrDeactivate unitName  "..unitName) end
		local transfertOk = false

		local typeAeronef
		local sideUnite
		local inactive

		--recupere le type d aeronef pour savoir si c'est un helico ou pas
		for side, squads in pairs(oob_air) do
			for squadN, squad in ipairs(squads) do

				if unitName == squad.name then
					if debugKT then print("				DcCT check  unitName : "..tostring(unitName).." ==squad.name: "..tostring(squad.name)) end
					typeAeronef = squad.type
					sideUnite = side
					inactive = squad.inactive
					break
				end
			end
		end

		if typeAeronef == nil then
			print("				DcCT the typeAeronef i not specified in this unit  oob_air : "..tostring(unitName)) os.execute 'pause'
		end

		local function checkBaseCapacity(arg2_UnitName, arg2_CheckBase)

			if db_airbases[arg2_CheckBase] then
				if sideUnite == db_airbases[arg2_CheckBase].side then

					if not db_airbases[arg2_CheckBase].baseAlive then
						Return.BaseAlive(arg2_CheckBase)
					end

					if not db_airbases[arg2_CheckBase].runwayAlive then
						db_airbases[arg2_CheckBase].runwayAlive = 100
					end

					if IsHelicopter[typeAeronef] then
						if db_airbases[arg2_CheckBase].baseAlive >= 20  then  --and db_airbases[checkBase].runwayAlive > 20
							if debugKT then print(" 		-> moveToAnotherBaseOrDeactivate IsHelicopter baseAlive > 20 runwayAlive > 20 ") end
							return true
						else
							return false
						end

					else
						if db_airbases[arg2_CheckBase].baseAlive >= 20 and db_airbases[arg2_CheckBase].runwayAlive >= 50 then
							if debugKT then print(" 		-> moveToAnotherBaseOrDeactivate PLANE baseAlive > 20 runwayAlive > 50 ") end
							return true
						else
							return false
						end
					end
				else
					return false
				end
			else
				-- print("Error: Base '" .. tostring(arg2_CheckBase) .. "' does not exist in db_airbases.")
				AddLog("Error: Base '" .. tostring(arg2_CheckBase) .. "' from oob_air/baseAlternative, does not exist in db_airbases.")
			end
		end

		-- local placeToBeFound = false
		if type(baseAlternative) == "string" then
			if checkBaseCapacity(unitName, baseAlternative) then
				Action.AirUnitBase(unitName, baseAlternative)
				transfertOk = true
			end
		elseif type(baseAlternative) == "table" and #baseAlternative == 1 then
			if checkBaseCapacity(unitName, baseAlternative[1]) then
				Action.AirUnitBase(unitName, baseAlternative[1])
				transfertOk = true
			end
		elseif type(baseAlternative) == "table" and #baseAlternative > 1 then
			-- local placeToBeFound = false
			for n, baseName in ipairs(baseAlternative) do
				if debugKT then print(" 		-> moveToAnotherBaseOrDeactivate table test baseName "..baseName) end
				if checkBaseCapacity(unitName, baseName) then
					Action.AirUnitBase(unitName, baseName)
					if debugKT then print(" 		-> moveToAnotherBaseOrDeactivate table OK baseName "..baseName) end
					transfertOk = true
					break
				end
			end

		end

		if not transfertOk and not inactive then
			Action.AirUnitActive(unitName, false)
			Action.Text(unitName.."  this unit is deactivated.")
		end

		if debugKT then print(" ->FIN function Action.moveToAnotherBaseOrDeactivate transfertOk?  "..tostring(transfertOk).." "..unitName) end

		return transfertOk
	end


	--set unit playable
	--@doc    Makes an air unit playable or not.
	--@category AirUnit
	--@param  unitName    | source=units | Name of the air unit
	--@param  state       | source=true/false | true = players can fly it
	--@example Action.AirUnitPlayer("28 GvIAP", true)
	function Action.AirUnitPlayer(unitName, state)
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == unitName then									--unit found
					unit.player = state											--set new playable state for unit
				end
			end
		end
	end


	--send reinforcement aircraft from one unit to another
	--@doc    Sends reinforcement aircraft from one air unit to another (the destination must have room).
	--@category AirUnit
	--@deprecated use AirUnitRepair with variable "reserve" in oob_air_init table
	--@param  sourceName  | source=units | Air unit that gives the aircraft
	--@param  destName    | source=units | Air unit that receives them
	--@example Action.AirUnitReinforce("28 GvIAP", "31 GvIAP")
	function Action.AirUnitReinforce(sourceName, destName)						--(sourceName, destName, destNumber) destNumber => deprecated
		
		local sourceUnit
		local destUnit
		local destSide
		local sourceUnitRosterReserve
		local casA = false
		local casB = false
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == sourceName then									--source unit found
					sourceUnit = unit											--point source oob unit table to variable					
					-- if sourceUnit.roster.reserve then
					-- 	sourceUnitRosterReserve = sourceUnit.roster.reserve		--cas ou reserve est renseigné
					-- else
					-- 	sourceUnitRosterReserve = sourceUnit.roster.ready		--ancien cas ou il n'y a pas de reserve
					-- end
					sourceUnitRosterReserve = sourceUnit.roster.ready
					destSide = side_name
				end
			end
		end
		for side_name,side in pairs(oob_air) do									--iterate through sides in oob_air
			for unit_n,unit in pairs(side) do									--iterate through units in side
				if unit.name == destName then								--desitination unit found
					destUnit = unit												--point destination oob unit table to variable	
					destSide = side_name										--store side
				end
			end
		end
		--M53_a

		--si (sourceName, ..., ...)
		if destUnit == nil or destUnit == "" then

			if sourceUnit == nil then
				return
			end

			if  not sourceUnit.roster.trans then sourceUnit.roster.trans = 0 end
			destUnit = sourceUnit
			sourceUnitRosterReserve = sourceUnit.roster.reserve
			destName = sourceName
			sourceName = "Reserves"
			casA = true
		end
		--si (sourceName, destName, destNumber)
		-- si sourceName (et donc sourceUnit) n'est pas trouv�
		if sourceUnit == nil or sourceUnit == "" then
			if not destUnit.roster.trans then destUnit.roster.trans = 0 end
			sourceUnit = destUnit
			sourceUnitRosterReserve = sourceUnit.roster.reserve
			casB = true
		end

		if not sourceUnit.roster.trans then sourceUnit.roster.trans = 0 end
		if not destUnit.roster.trans then destUnit.roster.trans = 0 end


		if destUnit.roster.ready < destUnit.number then								--destination ready number is below nominal number
			if sourceUnitRosterReserve > 0 then									--source unit has ready aircraft
				local maxtrans = destUnit.number - destUnit.roster.ready				--maximal number of transferable aircraft
				local request = maxtrans
				-- if maxtrans > 4 then											--limit maxtrans to 4 aircraft
				-- 	maxtrans = 4
				-- end

				local minTrans = 0

				if maxtrans > 0 then											--limit maxtrans to 4 aircraft
					if maxtrans / sourceUnitRosterReserve < 0.5 then
						maxtrans = 8
						minTrans = 2
					elseif maxtrans / sourceUnitRosterReserve < 0.75 then
						maxtrans = 4
						minTrans = 1
					elseif maxtrans / sourceUnitRosterReserve <= 1 then
						maxtrans = 2
					else
						maxtrans = 2
					end
				end

				if maxtrans > request then
					maxtrans = request
				end

				if maxtrans > sourceUnitRosterReserve then
					maxtrans = sourceUnitRosterReserve
				end

				if minTrans > maxtrans then
					minTrans = maxtrans - 1
				end

				--reserve 20 demande 20 : possible faible 20/20 = 1
				--reserve 20 demande 1 : possible fort 20/1 = 20

				--demande 1 reserve 20 : 1/20 = 0.05
				--demande 15 reserve 20 : 15/20 = 0.75
				--demande 20 reserve 20 :  20/20 = 1




				maxtrans = math.ceil( maxtrans)
				-- local minTrans = math.ceil(maxtrans/4*3)


				local trans = math.random(minTrans, maxtrans)							--set random number of actual transferable aircraft
				destUnit.roster.ready = destUnit.roster.ready + trans			--transfer aircraft
				sourceUnitRosterReserve = sourceUnitRosterReserve - trans		--transfer aircraft

				if casA then
					-- print("DcCT passe 11 RosterReserve "..sourceUnitRosterReserve.." - "..trans)
					sourceUnit.roster.reserve = sourceUnitRosterReserve
					sourceUnit.roster.trans = sourceUnit.roster.trans +  trans
				elseif casB then
					-- print("DcCT passe 12 RosterReserve "..sourceUnitRosterReserve.." - "..trans)
					destUnit.roster.reserve = sourceUnitRosterReserve
					destUnit.roster.trans = destUnit.roster.trans +  trans
				else
					-- print("DcCT passe 13A RosterReserve "..sourceUnit.roster.ready.." - "..trans)
					sourceUnit.roster.ready = sourceUnit.roster.ready - trans
					sourceUnit.roster.trans = sourceUnit.roster.trans +  trans
					-- print("DcCT passe 13B RosterReserve "..sourceUnit.roster.ready)		
				end

				local text
				if trans == 1 then
					text = "" .. trans .. " replacement " .. AliasTypeName(destUnit.type) .. " has been transferred from " .. sourceName .. " to " .. destName .. ". \n \n"	--text to be added to briefing/oob
				elseif trans > 1 then
				-- else
					text = "" .. trans .. " replacement " .. AliasTypeName(destUnit.type) .. " have been transferred from " .. sourceName .. " to " .. destName .. ". \n \n"	--text to be added to briefing/oob
				end

				if text then
					if debugKT then print("DcCT "..tostring(text)) end
					
					if destSide == "blue" then										--side is blue
						Briefing_oob_text_blue = Briefing_oob_text_blue .. text		--add to blue briefing oob text
					elseif destSide == "red" then									--side is red
						Briefing_oob_text_red = Briefing_oob_text_red .. text		--add to red briefing oob text
					end
				end
			end
		else
			-- print("DcCT FULL_PLANE"..tostring(destUnit.roster.ready).." < "..tostring(destUnit.number).." "..destName	)
		end
	end

	--repair damaged aircraft in all air units
	--@doc    Repairs damaged aircraft: each damaged aircraft has a 10% chance to be repaired.
	--@category AirUnit
	--@param  arg         | source=blue/red/all | Side to repair. Empty = both sides
	--@example Action.AirUnitRepair("blue")
	function Action.AirUnitRepair(arg)
		local s = {}
		if arg == "blue" then														--repair only blue side
			s["blue"] = true
		elseif arg == "red" then													--repair only red side
			s["red"] = true
		else																		--repair both sides
			s["blue"] = true
			s["red"] = true
		end
		for side_name,side in pairs(oob_air) do										--iterate through sides in oob_air
			if s[side_name] then													--this side can repair aircraft
				for unit_n,unit in pairs(side) do									--iterate through units in side
					local repair = 0												--number of repaired aircraft un this round
					for n = 1, unit.roster.damaged do								--iterate through all damaged aircraft
						-- if math.random(1,20) == 1 then							--5% chance of repair
						if math.random(1,100) <= 10 then							--10% chance of repair
							repair = repair + 1
						end
					end
					if repair > 0 then												--if aircraft are repaird in this round
						unit.roster.damaged = unit.roster.damaged - repair

						if unit.roster.reserve and unit.roster.ready + repair >= unit.number then		-- les r�par�s ne doivent pas d�passer le stock initial
							 local returToReserve = unit.roster.ready + repair - unit.number
							unit.roster.reserve = unit.roster.reserve + returToReserve
							unit.roster.trans = unit.roster.trans - returToReserve
							unit.roster.ready = unit.number
						else
							unit.roster.ready = unit.roster.ready + repair
						end
						local text
						if repair == 1 then
							text = "" .. repair .. " damaged " .. AliasTypeName(unit.type) .. " from ".. unit.name .. " has been repaired and returned back to service. \n \n"	--text to be added to briefing/oob
						else
							text = "" .. repair .. " damaged " .. AliasTypeName(unit.type) .. " from ".. unit.name .. " have been repaired and returned back to service. \n \n"	--text to be added to briefing/oob
						end
						if side_name == "blue" then									--side is blue
							Briefing_oob_text_blue = Briefing_oob_text_blue .. text	--add to blue briefing oob text
						elseif side_name == "red" then								--side is red
							Briefing_oob_text_red = Briefing_oob_text_red .. text	--add to red briefing oob text
						end
					end
				end
			end
		end
	end


	--@doc    Sets the date of the mission.
	--@category Time
	--@param  arg      | type=day/month/year | Day, month and year to set 
	--@example Action.SetDate(day=15, month=7, year=1967)
	function Action.SetDate(arg_day, arg_month, arg_year)

		UpdateConfMod(nil, {day=arg_day, month=arg_month, year=arg_year})

	end

	if Debug.AfficheSol then
		print("DC CT GroundTarget BLUE: "..GroundTarget["blue"].percent)
		print("DC CT GroundTarget RED: "..GroundTarget["red"].percent)
	end


	--@doc    Brings back to life, or kills, the elements of a target.
	--@doc    true: revives up to the given percentage of its elements (only if the target is damaged). false: kills all its elements.
	--@category Target
	--@param  targettName | source=targetnames | Name of the target (the key in targetlist_init.lua, not the title)
	--@param  liveOrKill  | source=true/false | true = revive, false = kill
	--@param  liveValue   | type=percent |Percentage of the elements to revive (0 to 100). Only used with true
	--@example Action.UnitResuscitateOrKill("Tiyas", true, 50)
	function Action.UnitResuscitateOrKill(targettName, liveOrKill, liveValue)

		for side_name, targets in pairs(targetlist) do

			local foundTarget

			local groundside = "red"
			if side_name == "red" then
				groundside = "blue"
			end

			for targetN, target in pairs(targets) do

				if target.name == targettName then
					foundTarget = true
					local attribut

					--dans le cas d'un ressucitage :
					if liveOrKill == true then

						-- if attribut ~= "runway" and target.alive < 100  then
						if target.alive < 100  then

							if target.elements then

								local nbRessucitatMax = math.floor(#target.elements * liveValue/100)
								local nbLiving = 0

								--calcul le nb de mort à ressuciter
								for e = 1, #target.elements do
									if not target.elements[e].dead  then
										nbLiving = nbLiving + 1
									end
								end

								nbRessucitatMax = nbRessucitatMax - nbLiving

								for e = 1, #target.elements do

									local forcedReAlive = false

									if target.elements[e].dead then

										nbRessucitatMax = nbRessucitatMax - 1

										if nbRessucitatMax < 0 then
											break
										end

										forcedReAlive = true

										local text = "" .. target.elements[e].name .. " from ".. target.titleName .. " have been repaired and returned back to service. \n \n"

										if Debug.AfficheSol or debugKT then
											print("Dc_CT Debug Resurrection: "..target.titleName .. " "..target.elements[e].name)
											print("Dc_CT Debug "..text)
										end

										--attention, ici les camps sont inversé, c'est le camp du target, ou la targetlist d'un camp (trouc de ouf)
										if side_name == "red" then									--side is blue
											Briefing_oob_text_blue = Briefing_oob_text_blue .. text	--add to blue briefing oob text
										elseif side_name == "blue" then								--side is red
											Briefing_oob_text_red = Briefing_oob_text_red .. text	--add to red briefing oob text
										end


										target.elements[e].dead = nil
										target.elements[e].CheckDay = nil

										target.alive = math.floor(target.alive + (1/#target.elements *100))
										if target.alive > 100 then  target.alive = 100 end

										if Debug.AfficheSol or debugKT then
											print("Dc_CT Debug D² : "..target.titleName .. " alive: "..target.alive)
										end

										target.alive_last = math.floor(target.alive_last -  (1/#target.elements *100))
										if target.alive_last < 0 then  target.alive_last = 0 end


									end

									if forcedReAlive then
										-- print("DcCT UnitResuscitateOrKill M1 cherche "..tostring(target.elements[e].name ))
										local endfunction = false

										for c = 1, #oob_ground[groundside] do
											for category, groups in pairs(oob_ground[groundside][c]) do
												if type(groups) == "table" and groups["group"]  then	--and groups[1].units
													for groupN, group in pairs(groups["group"]) do
														for unitN, unit in pairs(group.units) do
															if  target.elements[e].name == unit.name then

																-- print("DcCT UnitResuscitateOrKill ? Found  oob_ground..unit.name "..tostring(unit.name ))

																unit['dead'] = nil
																unit['dead_last'] = nil
																unit.CheckDay = nil

																endfunction = true
															end
															if endfunction then  break end
														end
														if endfunction then  break end
													end
													if endfunction then  break end
												end
												if endfunction then break end
											end
											if endfunction then  break end
										end
									end
								end
							end
						end
					elseif liveOrKill == false then

						if target.elements then

							for e = 1, #target.elements do
								target.elements[e].dead = true
								target.elements[e].CheckDay = CampTotalTimeS

								local endfunction = false
								for c = 1, #oob_ground[groundside] do
									for category, groups in pairs(oob_ground[groundside][c]) do
										if type(groups) == "table" and groups["group"]  then	--and groups[1].units
											for groupN, group in pairs(groups["group"]) do
												for unitN, unit in pairs(group.units) do
													if  target.elements[e].name == unit.name then
														if not unit['dead'] then
															unit['dead'] = true
															unit['dead_last'] = true
															unit.CheckDay = CampTotalTimeS
														end

														endfunction = true
													end
													if endfunction then  break end
												end
												if endfunction then  break end
											end
											if endfunction then  break end
										end
										if endfunction then break end
									end
									if endfunction then  break end
								end


							end
						end

					end
				end
				if foundTarget then return end
			end
		end
	end


	-- Miguel21 modification M19.f : Repair Ground
	--@doc    Repairs All ground targets: some destroyed elements come back.
	--@category Ground
	function Action.GroundUnitRepair()

		for side_name, targets in pairs(targetlist) do
			local groundside = "red"
			if side_name == "red" then
				groundside = "blue"
			end

			for targetN, target in pairs(targets) do

				local attribut
				if target.attributes then
					for attributN, attributName in pairs(target.attributes) do
						attributName = string.lower(attributName)
						if Attribut2Target[attributName] then
							attribut = Attribut2Target[attributName]
							break
						end
					end
					if not attribut then
						for attributN, attributName in pairs(target.attributes) do
							attributName = string.lower(attributName)
							for key , correspondanceName in pairs(Attribut2Target) do
								if string.match(correspondanceName, attributName) then
									attribut = correspondanceName
									break
								end
							end

						end
					end
				end
				if not attribut then
					attribut = "generic"
				end

				local minimumRepairThreshold = campMod.RepairOption[DCS_ENI_Side[side_name]][attribut][1]

				local repairChance = campMod.RepairOption[DCS_ENI_Side[side_name]][attribut][4]

				if target.customRepairOption then
					minimumRepairThreshold = target.customRepairOption[1]
					repairChance = target.customRepairOption[4]
				end

				if target.alive and attribut ~= "runway"  then

					if target.elements then
						for e = 1, #target.elements do
							if target.elements[e] then
								
								
								local temp_dead = nil
								local temp_dead_last = nil
								local temp_CheckDay = nil
								local forcedReAlive = false

								if target.elements[e].dead then
									temp_dead = target.elements[e].dead
									temp_dead_last = target.elements[e].dead_last
									temp_CheckDay = target.elements[e].CheckDay
								end

								--TODO: 1. empecher que les réparations se fassent 2 fois entre chaque génération de misssion -tentative de génération
								-- TODO: 2. le % alive de l'ensemble d'un target n'est pas bon

								if target.alive < 100 and target.alive >= minimumRepairThreshold then
									if target.elements[e].dead then
										if target.elements[e].CheckDay then
											local repairInterval = campMod.RepairOption[DCS_ENI_Side[side_name]][attribut][3] * 3600
											local lastCheck = target.elements[e].CheckDay

											-- Boucle sur chaque intervalle de réparation entre CheckDay et maintenant
											--Compatible avec les sauts temporels
											while lastCheck + repairInterval <= CampTotalTimeS do

												lastCheck = lastCheck + repairInterval
												local test_prob = math.random(1,100)

												if test_prob <= repairChance then
													forcedReAlive = true
													temp_dead = nil
													temp_dead_last = false
													temp_CheckDay = nil

													local text = "" .. target.elements[e].name .. " from ".. target.titleName .. " have been repaired and returned back to service. \n \n"

													--attention, ici les camps sont inversé, c'est le camp du target, ou la targetlist d'un camp (trouc de ouf)
													if side_name == "red" then
														Briefing_oob_text_blue = Briefing_oob_text_blue .. text
													elseif side_name == "blue" then
														Briefing_oob_text_red = Briefing_oob_text_red .. text
													end

													target.elements[e].dead = nil
													target.elements[e].CheckDay = nil
													target.alive = math.floor(target.alive + (1/#target.elements *100))
													if target.alive > 100 then target.alive = 100 end

													target.alive_last = math.floor(target.alive_last -  (1/#target.elements *100))
													if target.alive_last < 0 then  target.alive_last = 0 end

													break -- On sort de la boucle si la réparation a réussi
												end
											end
											-- Si aucune réparation n'a eu lieu, on met à jour la date de check pour la prochaine fois
											if target.elements[e].dead then
												target.elements[e].CheckDay = lastCheck
											end
										end
									end
								end

								if forcedReAlive then
									local endfunction = false
									for c = 1, #oob_ground[groundside] do
										for class ,typetable in pairs(oob_ground[groundside][c]) do

											if class == "vehicle" or class == "ship" or class == "static" then
													for group_n,group in pairs(typetable.group) do
														for unit_n,unit in pairs(group.units) do
															if  target.elements[e].name == unit.name then

																if Debug.AfficheSol then
																	if temp_dead then print(" temp_dead "..tostring(temp_dead))  end
																	if temp_dead_last then print(" temp_dead_last "..tostring(temp_dead_last))  end
																	if temp_CheckDay then print(" temp_CheckDay "..tostring(temp_CheckDay))  end
																end

																group.units[unit_n]['dead'] = temp_dead
																group.units[unit_n]['dead_last'] = temp_dead_last
																group.units[unit_n].CheckDay = temp_CheckDay

																endfunction = true
															end
															if endfunction then  break end
														end
														if endfunction then  break end
													end
													if endfunction then  break end
												end
											end
										if endfunction then  break end
									end
								end
							end
						end


					-- elseif attibut == "RUNWAY" and target.alive  and  target.alive < 100 and target.alive > campMod.RepairBaseMinimumDestroyed and  target.CheckDay then
					elseif attribut == "runway" and target.alive and target.alive < 100 and target.alive > campMod.RepairOption[DCS_ENI_Side[side_name]]["airbase"][1] and target.CheckDay then
						local oldVAlive = target.alive
						if CampTotalTimeS >= target.CheckDay + 3600 then

							local repairRunwayPerDay = campMod.RepairOption[DCS_ENI_Side[side_name]]["runway"][5]

							if db_airbases[target.db_airbaseName] and db_airbases[target.db_airbaseName].customRepairRunwayPerDay then
								repairRunwayPerDay = db_airbases[target.db_airbaseName].customRepairRunwayPerDay
							end

							-- TODO, imbitable, a refaire, mais un saut temporel de plusieurs mois/jours est bien pris en comtpe
							target.alive = math.ceil(target.alive + repairRunwayPerDay * (((CampTotalTimeS - target.CheckDay )/ 3600)/24))
							target.CheckDay = CampTotalTimeS

							if target.alive > 100  then --or  target.alive >= 50
								target.alive = 100

							end

							Action.Text(target.name.." repair in progress, old value: "..oldVAlive.." new value "..target.alive)

							local nbRunwayPartDead = #target.elements -  (#target.elements * target.alive/100)

							if Debug.AfficheSol or debugKT then
								print("Dc_CT repair Runway "..target.name.." old value: "..oldVAlive.." new value "..target.alive )
								print("Dc_CT repairRunwayPerDay "..repairRunwayPerDay)
								print("Dc_CT RUNWAY repair: "..target.name.." new value: "..target.alive.." nbRunwayPartDead: "..nbRunwayPartDead )
							end


							--raz tout
							for i=1, #target.elements do
								target.elements[i].dead = nil
								target.elements[i].dead_last = nil
								target.elements[i].CheckDay = nil
							end

							for i=1, #target.elements do

								if i > nbRunwayPartDead then break end

								target.elements[i].dead = true
								target.elements[i].dead_last = true
								target.elements[i].CheckDay = CampTotalTimeS

							end

							--runway réparé
							if oldVAlive < 50 and target.alive >= 50 then
								if attribut ~= nil  and attribut == "runway" then
									if debugKT then print(" 	->RUNWAY Action.ActivateBaseAndItsUnits  active: TRUE "..target.name) end

									Action.ActivateBaseAndItsUnits(target.db_airbaseName,true)
									Action.Text(target.db_airbaseName.." runway is repaired and can be used again.")
								end
							end

						end
					end
				end
			end
		end
	end

	--add ground target intel updates to briefing
	--@doc    Adds to the briefing the state of the damaged ground targets of one side ("Intel Update"). Only in the first mission instance.
	--@category Briefing
	--@param  side        | source=blue/red | Side whose targets are described
	--@example Action.AddGroundTargetIntel("red")
	function Action.AddGroundTargetIntel(side)
		if MissionInstance == 1 then											--ground target intel updates are only added in first mission instance (to avoid duplication)
			for targetN, target in pairs(targetlist[side]) do				--iterate through targets in side

				if target.expand then											--target should be displayed with expanded elements
					if target.elements then										--target has elements
						for e = 1, #target.elements do							--iterate through elements
							local element_name = target.elements[e].name
							if camp.ShipDamagedLast and camp.ShipDamagedLast[element_name] then				--ship has taken damage during last mission
								if camp.ShipHealth[element_name] == 0 then									--ship is sunk
									Briefing_text = Briefing_text .. "Intel Update: " .. element_name .. " has been sunk. \n \n"
								elseif camp.ShipHealth[element_name] < 33 then								--ship has less than 33% health
									Briefing_text = Briefing_text .. "Intel Update: " .. element_name .. " has been heavily damaged. \n \n"
								elseif camp.ShipHealth[element_name] < 66 then								--ship has less than 66% health
									Briefing_text = Briefing_text .. "Intel Update: " .. element_name .. " has been moderately damaged. \n \n"
								elseif camp.ShipHealth[element_name] < 100 then								--ship has less than 100% health
									Briefing_text = Briefing_text .. "Intel Update: " .. element_name .. " has been lightly damaged. \n \n"
								end
							end
						end
					end
				end

				if target.alive and target.targetDead_last and not target.hidden then			--ground target was hit in last mission and should not be hidden
					if target.alive == 0 then									--target is dead
						Briefing_text = Briefing_text .. "Intel Update: " .. target.titleName .. " has been destroyed. \n \n"
					else														--target is still alive
						Briefing_text = Briefing_text .. "Intel Update: " .. target.titleName .. " has been reduced to " .. target.alive .. "%. \n \n"
					end
				end
			end
		end
	end

	--change vehicle/ship group hidden status
	--@doc    Hides or shows a vehicle or ship group.
	--@category Ground, Ships
	--@param  groupname   | source=groundGroups | Name of the group, as in oob_ground
	--@param  hidden_bool | source=true/false | true = hidden
	--@example Action.GroupHidden("SAM-1", true)
	function Action.GroupHidden(groupname, hidden_bool)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "vehicle" or typename == "ship" then			--for vehciles or ships
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							if group.name == groupname then						--group is found
								group.hidden = hidden_bool						--change group hidden status in ground OOB
								break
							end
						end
					end
				end
			end
		end
	end

	--change vehicle/ship group probability status
	--due to the way stats are reset for a new playrun upon completing a FirstMission, groups probability changed by trigger in first mission will not be carried over to second mission! Repeat trigger on second mission or use the trigger from mission 2 on only for flawless function.
	--@doc    Changes the chance that a vehicle or ship group appears in the mission.
	--@doc    Not carried over to the second mission when the first mission is completed.
	--@category Ground, Ships
	--@param  groupname   | source=groundGroups | Name of the group, as in oob_ground
	--@param  prob_val    | type=probability | min=0.0 | max=1.0 | Chance from 0 to 1
	--@example Action.GroupProbability("SAM-1", 0.5)
	function Action.GroupProbability(groupname, prob_val)
		for sidename,side in pairs(oob_ground) do								--iterate through sides in ground OOB
			for c = 1, #side do													--iterate through countries in side
				for typename,typetable in pairs(side[c]) do						--iterate through country table content
					if typename == "vehicle" or typename == "ship" then			--for vehciles or ships
						for group_n,group in pairs(typetable.group) do			--iterate through groups
							if group.name == groupname then						--group is found
								group.probability = prob_val					--change group probability status in ground OOB
								break
							end
						end
					end
				end
			end
		end
	end

	--move vehicle group to refpoint
	--due to the way stats are reset for a new playrun upon completing a FirstMission, groups moved by trigger in first mission will not be carried over to second mission! Repeat trigger on second mission or use the trigger from mission 2 on only for flawless function.
	--@deprecated Use the wargame theatre editor to move groups.
	--@category Ground
	--@doc    Moves a vehicle group (and all its units) to a reference point.
	--@doc    Not carried over to the second mission when the first mission is completed.
	--@param  groupName   | Name of the vehicle group
	--@param  ZoneName    | source=zones | Reference point (trigger zone of base_mission.miz)
	--@example Action.GroupMove("Silkworm C", "Silkworm C2")
	function Action.GroupMove(groupName, zoneName)
		for coal_name,coal in pairs(oob_ground) do								--go through sides(red/blue)	
			for country_n,country in ipairs(coal) do							--go through countries
				if country.vehicle then											--country has vehicles
					for group_n,group in ipairs(country.vehicle.group) do		--go through groups
						if groupName == group.name then							--ship group found
							local newPoint = Refpoint[zoneName]					--x-y coordinates of new group position
							local dx = group.x - newPoint.x						--delta x
							local dy = group.y - newPoint.y						--delta y
							group.x = newPoint.x								--new group position
							group.y = newPoint.y
							group.route.points[1].x = newPoint.x
							group.route.points[1].y = newPoint.y
							for u = 1, #group.units do
								group.units[u].x = group.units[u].x - dx		--new individual unit position
								group.units[u].y = group.units[u].y - dy
							end
						end
					end
				end
			end
		end
	end

	--move vehicle group relative to another group
	--due to the way stats are reset for a new playrun upon completing a FirstMission, groups moved by trigger in first mission will not be carried over to second mission! Repeat trigger on second mission or use the trigger from mission 2 on only for flawless function.
	--@deprecated Use the wargame theatre editor to move groups.
	--@category Ground
	--@doc    Places a vehicle group relative to another group (the master).
	--@doc    Not carried over to the second mission when the first mission is completed.
	--@param  groupName   | Name of the group to move
	--@param  master      | Name of the group it follows
	--@param  bearing     | Direction in degrees
	--@param  distance    | Distance in metres
	--@example Action.GroupSlave("Silkworm B - AA", "Silkworm B", 310, 310)
	function Action.GroupSlave(groupName, master, bearing, distance)
		for coal_name,coal in pairs(oob_ground) do								--go through sides(red/blue)	
			for country_n,country in ipairs(coal) do							--go through countries
				if country.vehicle then											--country has vehicles
					for group_n,group in ipairs(country.vehicle.group) do		--go through groups
						if groupName == group.name then							--ship group found

							--find master group and get master  x-y coordinates
							for m_coal_name,m_coal in pairs(oob_ground) do									--go through sides(red/blue)	
								for m_country_n,m_country in ipairs(m_coal) do								--go through countries
									if m_country.vehicle then												--country has vehicles
										for m_group_n,m_group in ipairs(m_country.vehicle.group) do			--go through groups
											if m_group.name == master then
												local newPoint = {}
												newPoint.x = m_group.x + math.cos(math.rad(bearing)) * distance		--update slave position relative to master position
												newPoint.y = m_group.y + math.sin(math.rad(bearing)) * distance		--update slave position relative to master position
												local dx = group.x - newPoint.x								--delta x
												local dy = group.y - newPoint.y								--delta y
												group.x = newPoint.x										--new group position
												group.y = newPoint.y
												group.route.points[1].x = newPoint.x
												group.route.points[1].y = newPoint.y
												for u = 1, #group.units do
													group.units[u].x = group.units[u].x - dx				--new individual unit position
													group.units[u].y = group.units[u].y - dy
												end
												break
											end
										end
									end
								end
							end
						end
					end
				end
			end
		end
	end

	--assign and run a movement mission to a ship group: move group along waypoints/polygons at cruise speed and optionally patrol at last polygon at patrol speed
	--GroupName is a string with the name of the ship group to get a mission
	--WPtable is a set of trigger zone names acting as waypoints for the ship to follow. WPtable is an array of multiple waypoints (example: {"ZoneName1", ZoneName2"} ).
	--Each individual waypoint can in turn consist of an array of two or more trigger zones, creating polygons where the waypont is placed within randomly (example: {{"Zone1-1", "Zone 1-2", "Zone1-3"}, {"Zone2-1", "Zone2-2", "Zone2-3"}} ).
	--The first waypoint in a WPtable can be nil to use the ship group's current position as first waypoint.
	--CruiseSpeed is the speed in m/s at which the ship group will follow the route.
	--PatrolSpeed is the speed in m/s at which the ship group will randomly patrol a polygon at the end of the route. Ships won't patrol at the end of the route if the PatrolSpeed is nil or zero or if the last waypoint is a single point only (no polygon).
	--StartTime is the campaign time in seconds (time since campaign start) at which the mission was assigned. It is used to control progress along the route across multiple missions of the campaign. If nil, then current campaign time us used automatically.
	
	
	--@doc    Gives a movement mission to a ship group. See the comments above this function for the details.
	--@doc    WPtable: a list of zones is one area. A list of lists gives alternatives: the engine picks one list at random. 1 point = fixed, 2 points = between them, 3 or more = random spots in the polygon.
	--@category Ships
	--@param  groupName   | source=groups | Name of the ship group (from base_mission.miz or oob_ground)
	--@param  wpTable     | source=zones | Reference points (trigger zones of base_mission.miz), as one list or a list of alternatives
	--@param  cruiseSpeed | Speed in m/s while moving. Empty = default (carriers use their own maximum)
	--@param  patrolSpeed | Speed in m/s while patrolling in the last area. Empty = no patrol
	--@param  startTime   | Ignored by the engine (the current campaign time is used)
	--@example Action.ShipMission("TF-59", { { "Zone1", "Zone2" } }, 10, 5)
	function Action.ShipMission(groupName, wpTable, cruiseSpeed, patrolSpeed, startTime)

		-- print("/r/n DcCT_ShipMission A  groupName "..groupName)
		-- _affiche(wpTable, "DcCT wpTable")

		for coal_name,coal in pairs(oob_ground) do								--go through sides(red/blue)	
			for country_n,country in ipairs(coal) do							--go through countries
				if country.ship then											--country has ships
					for group_n,group in ipairs(country.ship.group) do			--go through groups

						-- print("DcCT_ShipMission B groupName "..groupName.." ?= "..group.name)
						if groupName == group.name then							--ship group found		
							
							-- print("DcCT_ShipMission C found groupName "..groupName)

							local firstWPT = "test"
							if type(wpTable) == "table" then
								if wpTable[1] == ""  then
									table.remove(wpTable, 1)
									firstWPT = ""
								end

								local randomWPtable = wpTable[math.random(1, #wpTable)]

								if firstWPT == "" then
									table.insert(randomWPtable, 1, firstWPT)
								end
							end

							camp.ShipMissions[groupName] = {					--store ship mission in camp for subsequent executions during later missions
								WPtable = wpTable,
								CruiseSpeed = cruiseSpeed,
								PatrolSpeed = patrolSpeed,
								-- StartTime = StartTime
							}

							-- print("DcCT_ShipMission -> D groupName " .. groupName .. " ShipGroupMovement")

							ShipGroupMovement(groupName, wpTable, cruiseSpeed, patrolSpeed, CampTotalTimeS)	--exectue ship mission

							MajPosition()
						end
					end
				end
			end
		end
	end

	--@category AirUnit
	--@doc    only for players, prohibits certain items, targets the file name Restricted_loadouts/restricted_loadoutnamX.miz
	--@category AirUnit, Loadout
	--@param  file | source=/Restricted_loadouts/restricted_loadoutnamX.miz | restricted_loadoutnamX.miz comprend tous les loadouts interdits, formaté par DCS
	--@example Action.RestrictedLoadout("restricted_loadoutnamstart.miz")
	function Action.RestrictedLoadout(file)
		local payloadRestricted = {}
		local restrictedPath = "Restricted_loadouts/" .. file
		local testPath = io.open(restrictedPath, "r")

		if testPath == nil then
			restrictedPath = "Loadouts/" .. file
			testPath = io.open(restrictedPath, "r")
		end

		if testPath ~= nil then
			io.close(testPath)

			local zipFileResticted = minizip.unzOpen(restrictedPath, 'rb')

			zipFileResticted:unzLocateFile('mission')
			local misRestricted = zipFileResticted:unzReadAllCurrentFile()

			-- Création d'un environnement vide pour éviter d'écraser `mission`
			local env = {}
			local func = loadstring(misRestricted)
			if func then
				setfenv(func, env) -- Exécute dans un environnement isolé
				func()
			end

			-- La mission extraite est maintenant stockée dans env.mission
			if env.mission then
				for _side, side in pairs(env.mission.coalition) do
					for countryN, country in pairs(side.country) do
						for category, groups in pairs(country) do
							if type(groups) == "table" and groups["group"] then
								for Ngroup, group in pairs(groups["group"]) do
									for Nunit, unit in pairs(group.units) do
										if unit.payload and unit.payload.restricted then
											payloadRestricted[unit.type] = unit.payload.restricted
										end
									end
								end
							end
						end
					end
				end
			end

			-- La mission principale reste inchangée, inutile de la restaurer
			-- mission = missionFromBaseMission  <-- Plus besoin !

			-- Sérialisation des restrictions et sauvegarde dans un fichier
			local data_str = "PayloadRestricted = " .. TableSerialization(payloadRestricted, 0)
			local dataFile = io.open("Active/PayloadRestricted.lua", "w") or error("Failed to open debug file")
			dataFile:write(data_str)
			dataFile:close()

		end
	end


	--@doc    Autorise les loadouts dont la variable restrictedCondition vaut ce nom.
	--@doc    Sert surtout aux IA : sans cette action, ces loadouts peuvent etre interdits.
	--@doc    les fichiers db_loadouts...lua doivent avoir cette variable : restrictedCondition
	--@category AirUnit, Loadout
	--@example    restrictedCondition = "restricted_loadoutnam3",
	--@param  authName | source=restrictedName | Nom de la variable dans db_Loadout...lua
	--@example Action.AuthorizedLoadout("restricted_loadoutnam3")
	function Action.AuthorizedLoadout(authName)

		if not camp.AuthorizedLoadout then
			camp.AuthorizedLoadout = {}
		end
		table.insert(camp.AuthorizedLoadout, authName)
	end

	--TemplateActive
	--@doc    Activates a ground template (.stm) from the Templates folder: new ground groups, moving front.
	--@doc    With a list of files, one is picked at random.
	--@doc    A group already imported by a template is only updated (route, positions). Names and ids are keys for DCS: a new group or unit whose name is already used is renamed (suffix _T2, _T3...), base_mission keeps its names, and every new group and unit gets an id above the highest id in use.
	--@doc    In debug mode, a renamed name that is also referenced in db_airbases, a trigger or the targetlist is reported in the BugList.
	--@category Ground, Ship, Template
	--@param  tabFile     | source=/Templates/*.stm | Template file, or a list of files
	--@example Action.TemplateActive("front_1.stm")
	function Action.TemplateActive(tabFile)
		if debugKT then print("\t--> function Action.TemplateActive "..tostring( tabFile)) end

		local file
		local debugMode = (Debug and Debug.debug) and true or false

		----------------------------------------------------------------------
		-- Ce qui est deja pris dans toute la mission : mission de base, oob_ground,
		-- warehouses, db_airbases, compteurs de FUNC_Ids.
		-- maxId = plus grand id (groupe OU unite) : les nouveaux ids sont pris AU-DESSUS,
		-- jamais dans un trou en bas de plage (un id reutilise pourrait en recouper un autre).
		----------------------------------------------------------------------
		local used = { groupNames = {}, unitNames = {}, baseGroupNames = {} }
		local maxId = 0

		local function markId(v)
			v = tonumber(v)
			if v and v > maxId then maxId = v end
		end

		--meme structure side > country > categorie > group > units pour mission.coalition et oob_ground
		local function scanGroups(root, isMission)
			if type(root) ~= "table" then return end
			for _, side in pairs(root) do
				if type(side) == "table" then
					local countries = side.country or side
					for _, country in pairs(countries) do
						if type(country) == "table" then
							for _, class in pairs(country) do
								if type(class) == "table" and type(class.group) == "table" then
									for _, group in pairs(class.group) do
										if type(group) == "table" then
											markId(group.groupId)
											if group.name then
												used.groupNames[group.name] = true
												if isMission then used.baseGroupNames[group.name] = true end	--noms de la mission de base
											end
											for _, unit in pairs(group.units or {}) do
												markId(unit.unitId)
												if unit.name then used.unitNames[unit.name] = true end
											end
										end
									end
								end
							end
						end
					end
				end
			end
		end

		scanGroups(mission and mission.coalition, true)
		scanGroups(oob_ground, false)

		if type(warehouses) == "table" then
			for _, section in pairs({ warehouses.warehouses, warehouses.airports }) do
				if type(section) == "table" then
					for k in pairs(section) do markId(k) end
				end
			end
		end

		if type(db_airbases) == "table" then
			for _, b in pairs(db_airbases) do
				if type(b) == "table" then
					markId(b.airdromeId)
					markId(b.helipadId)
				end
			end
		end

		if type(AllIdGroup) == "table" then
			for k in pairs(AllIdGroup) do markId(k) end
		end
		if type(AllIdUnit) == "table" then
			for k in pairs(AllIdUnit) do markId(k) end
		end

		local nextId = maxId
		local firstNewId

		--nouvel id au-dessus du maximum global, declare aussi dans FUNC_Ids pour que GenerateIDxxx ne le redonne pas
		local function newGroupId(groupName)
			nextId = nextId + 1
			if not firstNewId then firstNewId = nextId end
			if type(AllIdGroup) == "table" then AllIdGroup[nextId] = groupName end
			return nextId
		end

		local function newUnitId(unitName, unitType)
			nextId = nextId + 1
			if not firstNewId then firstNewId = nextId end
			if type(AllIdUnit) == "table" then AllIdUnit[nextId] = { name = unitName, type = unitType } end
			if unitName and type(UnitByName) == "table" then UnitByName[unitName] = nextId end
			return nextId
		end

		--premier nom libre : nom, nom_T2, nom_T3...
		local function freeName(baseName, taken)
			if not taken[baseName] then return baseName end
			local n = 2
			while taken[baseName.."_T"..n] do
				n = n + 1
			end
			return baseName.."_T"..n
		end

		----------------------------------------------------------------------
		-- Rapport de bugs (mode debug uniquement) : ecrits dans BugList par AddLog
		----------------------------------------------------------------------
		--ou ce nom est-il reference (db_airbases, triggers de campagne, targetlist) ?
		local function findReferences(name)
			local refs = {}
			local function add(txt)
				if #refs < 6 then table.insert(refs, txt) end
			end

			if type(db_airbases) == "table" then
				for key, b in pairs(db_airbases) do
					if key == name then
						add("db_airbases[\""..tostring(key).."\"]")
					elseif type(b) == "table" and (b.unitname == name or b.name == name) then
						add("db_airbases[\""..tostring(key).."\"].unitname/name")
					end
				end
			end

			if type(camp_triggers) == "table" then
				local q1 = "\""..name.."\""
				local q2 = "'"..name.."'"
				for tKey, trig in pairs(camp_triggers) do
					if type(trig) == "table" then
						local texts = { trig.condition }
						if type(trig.action) == "table" then
							for _, a in pairs(trig.action) do table.insert(texts, a) end
						else
							table.insert(texts, trig.action)
						end
						for _, text in pairs(texts) do
							if type(text) == "string" and (string.find(text, q1, 1, true) or string.find(text, q2, 1, true)) then
								add("trigger "..tostring(trig.name or tKey))
								break
							end
						end
					end
				end
			end

			if type(targetlist) == "table" then
				for sideName, targets in pairs(targetlist) do
					if type(targets) == "table" then
						for _, target in pairs(targets) do
							if type(target) == "table" then
								if target.name == name or target.titleName == name then
									add("targetlist."..tostring(sideName).." |"..tostring(target.titleName or target.name).."|")
								end
								for _, element in pairs(target.elements or {}) do
									if type(element) == "table" and (element.name == name or element.fromGroupName == name or element.fromUnitName == name) then
										add("targetlist."..tostring(sideName).." |"..tostring(target.titleName or target.name).."| element")
										break
									end
								end
							end
						end
					end
				end
			end

			return refs
		end

		--nom renomme : bug a reporter s'il est reference ailleurs (la reference vise alors l'element de base_mission)
		local function reportRename(kind, oldName, newName)
			if not debugMode then return end
			local refs = findReferences(oldName)
			if #refs > 0 then
				AddLog("DcCT TemplateActive BUG "..tostring(file)..": nom de "..kind.." |"..tostring(oldName).."| deja utilise, renomme en |"..tostring(newName)
					.."| mais le nom est reference par : "..table.concat(refs, " ; ")
					.." -> la reference vise l'element de base_mission, verifier le contenu de la campagne")
			else
				print("DcCT TemplateActive "..tostring(file)..": nom de "..kind.." |"..tostring(oldName).."| deja utilise, renomme en |"..tostring(newName).."|")
			end
		end

		local function sameFirstUnitPlace(g, groupData)
			local a = g.units and g.units[1]
			local b = groupData.units and groupData.units[1]
			if a and b and a.x and a.y and b.x and b.y then
				return math.abs(a.x - b.x) < 1 and math.abs(a.y - b.y) < 1
			end
			return false
		end

		-- Cherche dans oob_ground le groupe que ce groupe du template doit mettre a jour (nil = nouveau groupe a importer).
		-- 1) un groupe deja importe par un template (templateSource) : retrouve par son nom, ou par son nom d'origine s'il a ete renomme
		-- 2) un groupe sans marque (ancien import, ou groupe de la mission de base) de meme nom :
		--    pour un static, seulement si ce nom n'existe pas dans la mission de base, ou s'il est deja au meme endroit.
		--    Sinon c'est un autre groupe qui porte le meme nom : le template sera importe sous un nom libre.
		--    Autres categories : meme nom = meme groupe (comportement d'avant).
		local function findGroup(groupName, sideName, countryId, category, groupData)
			local candidates = {}
			if type(oob_ground[sideName]) ~= "table" then return nil end

			for _, O_country in pairs(oob_ground[sideName]) do
				if type(O_country) == "table" and O_country.id == countryId and O_country[category] and O_country[category].group then
					for _, g in ipairs(O_country[category].group) do
						table.insert(candidates, g)
					end
				end
			end

			for _, g in ipairs(candidates) do
				if g.templateSource and (g.name == groupName or g.templateOrigName == groupName) then
					return g
				end
			end

			for _, g in ipairs(candidates) do
				if not g.templateSource and g.name == groupName then
					if category ~= "static" or not used.baseGroupNames[groupName] or sameFirstUnitPlace(g, groupData) then
						return g
					end
				end
			end

			return nil
		end

		--groupe deja dans oob_ground : on ne change que la route et la position des unites (ids et noms inchanges)
		local function mergeGroup(existing, groupData)
			if not existing.templateSource then
				existing.templateSource = file
			end

			if groupData.route then
				existing.route = groupData.route
			end

			for _, tUnit in ipairs(groupData.units or {}) do
				for u, eUnit in ipairs(existing.units or {}) do
					if eUnit.name == tUnit.name or eUnit.templateOrigName == tUnit.name then
						if not eUnit.dead then
							eUnit.x = tUnit.x
							eUnit.y = tUnit.y
							eUnit.heading = tUnit.heading

							if u == 1 then
								existing.heading = tUnit.heading
								existing.x = tUnit.x
								existing.y = tUnit.y
							end
						end
						break
					end
				end
			end
		end


		-- cree une table identifiant des noms de pays
		local countryNameToN = {
			red = {},
			blue = {},
			neutrals = {},
		}
		for sideName, side in pairs(oob_ground) do
			for countryN, country in pairs(side) do
				if country.name then
					if not countryNameToN[sideName] then countryNameToN[sideName] = {} end
					if countryNameToN[sideName][country.name] == nil then
						countryNameToN[sideName][country.name] = countryN
					end
				end
			end
		end

		if type(tabFile) == "table" then
			file =  tabFile[math.random(1, #tabFile)]
		else
			file = tabFile
		end

		dofile("Templates/"..file)

		--ajoute le tag ["taskSelected"] = true,

		for side_name, side in pairs(staticTemplate.coalition) do
			for country_n, country in pairs(side.country) do
				for category_n, category in pairs(country) do
					if type(category) == "table" and category.group then
						for group_n, group in pairs(category.group) do
							group.taskSelected = true
						end
					end
				end
			end
		end


		local tmp_ground = {}
		tmp_ground["blue"] = DeepCopy(staticTemplate.coalition.blue.country)											--copy mission data
		tmp_ground["red"] = DeepCopy(staticTemplate.coalition.red.country)												--copy mission data

		-- tmp_dictionary = Deepcopy(staticTemplate.localization.DEFAULT)

		local nNew, nMerged, nGroupRenamed, nUnitRenamed = 0, 0, 0, 0

		--store group and unit names in oob_ground instead of pointers to dict table
		for sideName, countries in pairs(tmp_ground) do
			for countryN, country in pairs(countries) do
				for category, class in pairs(country) do
					if type(class) == "table" and class.group then
						for goupN, groupData in pairs(class.group) do
							local groupname = groupData.name

							--TODO attention, un nom identique existe peut etre dans les autres SIDE
							local existing = findGroup(groupname, sideName, country.id, category, groupData)
							groupData.name = groupname

							if existing then
								--deja present : mise a jour de la route et des positions
								mergeGroup(existing, groupData)
								nMerged = nMerged + 1

							else
								--nouveau groupe : nom unique, ids au-dessus du maximum global
								local isHeliport = false
								for unitN, unit in ipairs(groupData.units) do
									if unit.category == "Heliports" then isHeliport = true end
								end

								--nom de groupe deja pris (mission de base, oob_ground, autre template) : le groupe importe est renomme
								local groupRenamed = false
								if used.groupNames[groupname] then
									local newName = freeName(groupname, used.groupNames)
									groupData.templateOrigName = groupname
									groupData.name = newName
									groupRenamed = true
									nGroupRenamed = nGroupRenamed + 1
									reportRename("groupe", groupname, newName)

									if isHeliport and debugMode then
										AddLog("DcCT TemplateActive GROS BUG "..tostring(file)..": le groupe heliport/FARP |"..tostring(groupname)
											.."| existe deja, renomme en |"..newName.."| : aucune entree db_airbases n'est creee ni modifiee pour lui, cette piste n'est pas utilisable (verifier le contenu de la campagne)")
									end
								end
								used.groupNames[groupData.name] = true

								local nUnitRenamedGroup = 0

								for unitN, unit in ipairs(groupData.units) do
									local unitname = unit.name

									--nom d'unite deja pris : l'unite importee est renommee
									if unitname and used.unitNames[unitname] then
										local newUnitName = freeName(unitname, used.unitNames)
										unit.templateOrigName = unitname
										unit.name = newUnitName
										reportRename("unite", unitname, newUnitName)
										unitname = newUnitName
										nUnitRenamed = nUnitRenamed + 1
										nUnitRenamedGroup = nUnitRenamedGroup + 1
									end
									if unitname then used.unitNames[unitname] = true end

									unit.unitId = newUnitId(unitname, unit.type)

									if unit.category == "Heliports" and not groupRenamed then
										--(groupe renomme : pas d'entree db_airbases, voir plus haut)

										local oldEntry = db_airbases[groupData.name]

										if type(oldEntry) == "table" and oldEntry.airdromeId and oldEntry.airdromeId ~= unit.unitId then
											--l'id du FARP est la reference de son warehouse : on ne touche ni l'entree ni le warehouse
											if debugMode then
												local whText = "pas de warehouse"
												if type(warehouses) == "table" and type(warehouses.warehouses) == "table" and warehouses.warehouses[oldEntry.airdromeId] then
													whText = "warehouse existant pour l'ancien id"
												end
												AddLog("DcCT TemplateActive GROS BUG "..tostring(file)..": FARP |"..tostring(groupData.name).."| db_airbases.airdromeId "..tostring(oldEntry.airdromeId)
													.." different de l'unitId de l'heliport importe "..tostring(unit.unitId).." ("..whText..") : le lien avec le warehouse est casse")
											end

										elseif type(oldEntry) == "table" and oldEntry.wargameFarp then
											--FARP pilote par le wargame (DCE_Manager) : on complete l'entree existante,
											--on n'efface pas wargameFarp / wargamePlan / wargameBeach / x / y / inactive / side
											oldEntry.airdromeId = unit.unitId
											oldEntry.helipadId = unit.unitId
											if oldEntry.name == nil then oldEntry.name = groupData.name end
											if oldEntry.LimitedParkNb == nil then oldEntry.LimitedParkNb = 4 end
											if oldEntry.divert == nil then oldEntry.divert = false end
											if oldEntry.baseAlive == nil then oldEntry.baseAlive = 100 end
											if oldEntry.runwayAlive == nil then oldEntry.runwayAlive = 100 end
											if oldEntry.elevation == nil then oldEntry.elevation = groupData.route.points[1].alt end
											if oldEntry.ATC_frequency == nil then oldEntry.ATC_frequency = unit.heliport_frequency end		--chaine, comme les autres entrees (WargameFarpSync la rend ensuite unique)
										else
											db_airbases[groupData.name] = {
												["airdromeId"] = unit.unitId,
												["side"] = sideName,
												["LimitedParkNb"] = 4,
												["x"] = unit.x,
												-- ["TACAN"] = "40X",
												["divert"] = false,
												["inactive"] = false,
												["elevation"] = groupData.route.points[1].alt,
												-- ["code"] =
												-- {
												-- 	["ICAO"] = "LOND",
												-- },
												["baseAlive"] = 100,
												["runwayAlive"] = 100,
												["ATC_frequency"] =
												{
													[1] = unit.heliport_frequency,
												},
												["y"] = unit.y,
												["name"] = groupData.name,

											}
										end
									end
								end

								if nUnitRenamedGroup > 0 and debugMode then
									print("DcCT TemplateActive "..tostring(file)..": groupe |"..tostring(groupData.name).."| "..nUnitRenamedGroup.." nom(s) d'unite renomme(s) avec _T<n>")
								end

								groupData.groupId = newGroupId(groupData.name)
								groupData.templateSource = file						--marque : groupe venu d'un template (retrouve a la mission suivante)

								local newCountryN = countryNameToN[sideName][country.name]

								if not countryNameToN[sideName][country.name] then

									-- countryNameToN[sideName][country.name] = #countryNameToN + 1
									local idMax = 1
									for key, value in pairs(countryNameToN[sideName]) do
										if idMax < value then
											idMax = value
										end
									end

									countryNameToN[sideName][country.name] = idMax + 1
									newCountryN = countryNameToN[sideName][country.name]

									oob_ground[sideName][newCountryN] = {
										["name"] = country.name,
										["id"] = country.id,
										[category] = {
											["group"] = {},
										}
									}

								else
									if not oob_ground[sideName][newCountryN][category] then
										oob_ground[sideName][newCountryN][category] = {
											["group"] = {},
										}
									end

								end

								table.insert(oob_ground[sideName][newCountryN][category]["group"], groupData)
								nNew = nNew + 1
								-- print("DcCT D category "..tostring(category).." g.name "..tostring(groupData.name))
							end
						end
					end
				end

			end
		end

		if debugMode then
			print("DcCT TemplateActive "..tostring(file)..": "..nNew.." groupe(s) importe(s), "..nMerged.." deja present(s) mis a jour, "
				..nGroupRenamed.." nom(s) de groupe et "..nUnitRenamed.." nom(s) d'unite renomme(s)"
				..(firstNewId and (", nouveaux ids a partir de "..firstNewId) or ""))
		end
	end




	--@doc    Deactivates the ground groups of a template (.stm) from the Templates folder.
	--@doc    With a list of files, one is picked at random.
	--@category Ground, Ship, Template
	--@param  tabFile     | source=/Templates/*.stm | Template file, or a list of files
	--@example Action.TemplateDeactivate("front_1.stm")
	function Action.TemplateDeactivate(tabFile)

		if debugKT then print("	--> function Action.TemplateDeactivate "..tostring( tabFile)) end

		-- local function findGroup(Group_name, category)
		-- 	for Oside_name, Oside in pairs(oob_ground) do																--iterate through sides
		-- 		for Ocountry_n, Ocountry in pairs(Oside) do															--iterate through countries
		-- 			if Ocountry[category] then																			--country has vehicles
		-- 				for g = 1, #Ocountry[category].group do							
		-- 					if Ocountry[category].group[g].name  == Group_name then
		-- 						return true
		-- 					end
		-- 				end
		-- 			end
		-- 		end
		-- 	end			
		-- end

		-- local countryNameToN = {}
		-- for side_name, side in pairs(oob_ground) do																--iterate through sides
		-- 	for country_n, country in pairs(side) do															--iterate through countries
		-- 		if country.name then
		-- 			if not countryNameToN[country.name] then countryNameToN[country.name] = country_n end

		-- 		end
		-- 	end
		-- end

		local file

		if type(tabFile) == "table" then
			file =  tabFile[math.random(1, #tabFile)]
		else
			file = tabFile
		end

		dofile("Templates/"..file)
		local tmp_ground = {}
		tmp_ground["blue"] = DeepCopy(staticTemplate.coalition.blue.country)											--copy mission data
		tmp_ground["red"] = DeepCopy(staticTemplate.coalition.red.country)												--copy mission data

		-- tmp_dictionary = Deepcopy(staticTemplate.localization.DEFAULT)

		--store group and unit names in oob_ground instead of pointers to dict table
		for sideName, countries in pairs(tmp_ground) do
			for countryN, country in pairs(countries) do
				for category, class in pairs(country) do
					if type(class) == "table" and class.group then
						for groupN, groupData in ipairs(class.group) do
							-- local groupnName = groupData.name		
							local tmpGroupName = groupData.name								--find groupname in dictionary table		

							for O_sideName, O_countries in pairs(oob_ground) do																--iterate through sides
								for O_countryN, O_country in pairs(O_countries) do															--iterate through countries
									if O_country[category] then																			--country has vehicles
										for o_g = #O_country[category].group, 1, -1  do
											if sideName == O_sideName and country.id == O_country.id and O_country[category].group[o_g].name  == tmpGroupName then
												-- idDecativate = o_g
												-- groupDeactivate = O_country[category].group

												table.remove(O_country[category].group, o_g)

											end
										end
									end
								end
							end
						end
					end
				end			
			end
		end
	end


	--@doc    Loads the border (front line) from a .miz file of the Files folder.
	--@category Boarder
	--@param  file        | source=/Files/*.miz | Mission file in the Files folder of the campaign
	--@example Action.LoadFileBorder("border_2.miz")
	function Action.LoadFileBorder(file)

		-- print("DcCT LoadFileBorder "..tostring(file))

		local minizip = require('minizip')
		local zipFile = minizip.unzOpen("Files/" .. file, 'rb')

		zipFile:unzLocateFile('mission')
		local misStr = zipFile:unzReadAllCurrentFile()

		zipFile:unzClose()

		local missionWork = LoadMissionFromMizIsolated(misStr)

		if missionWork then
			local result = GetBoundary(missionWork)
			if result then
				-- print("DcCT LoadFileBorder GetBoundary success")
				SetBoundaryFromCamp()
			else
				AddLog("Error: GetBoundary failed for file "..tostring(file))
			end
		else
			error("Mission non trouvée dans "..file)
		end
	end


	if not AirLiftObjectif then
		AirLiftObjectif = {}
	end

	--return alive percentage of target
	--@doc    Adds to the briefing the airlift objective of a base, as a percentage of a weight.
	--@category Logistic
	--@param  placeName   | source=bases | Airbase name
	--@param  weightObjectif | type=number | unit=Kg
	--@example Action.LogisticObjectif("Tiyas", 10000)
	function Action.LogisticObjectif(placeName, weightObjectif)
		for db_baseName, base_ in pairs(db_airbases) do								--iterate through sides in oob_air		
			if db_baseName == placeName  then										--unit found
				local liftText
				if base_.logistic then
					local result = math.ceil(base_.logistic / weightObjectif * 100)
					liftText = "The objective of the "..placeName.." airlift is "..result.."% of the "..weightObjectif.." Kg"
					AirLiftObjectif[placeName.."_"..weightObjectif] = liftText
				else
					liftText = "The objective of the "..placeName.." airlift is 0% of the "..weightObjectif.." Kg"
					AirLiftObjectif[placeName.."_"..weightObjectif] = liftText
				end
			end
		end
	end

	-- DIAG landing : enveloppe les fonctions qui peuvent passer une base a inactive (trace + pile d'appel)
	if DbgBaseTrace then
		local origActivateUnits = Action.ActivateBaseAndItsUnits
		Action.ActivateBaseAndItsUnits = function(baseName, activeBase)
			DbgBaseTrace("AVANT Action.ActivateBaseAndItsUnits("..tostring(baseName)..","..tostring(activeBase)..")", baseName, true)
			local result = origActivateUnits(baseName, activeBase)
			DbgBaseTrace("APRES Action.ActivateBaseAndItsUnits", baseName)
			return result
		end

		local origActivateTargets = ActivateBaseAndAssociatedTargets
		ActivateBaseAndAssociatedTargets = function(baseName, active)
			DbgBaseTrace("AVANT ActivateBaseAndAssociatedTargets("..tostring(baseName)..","..tostring(active)..")", baseName, true)
			local result = origActivateTargets(baseName, active)
			DbgBaseTrace("APRES ActivateBaseAndAssociatedTargets", baseName)
			return result
		end
	end
----- run campaign triggers -----

--define variables to persist across multiple mission generation attempts
if Briefing_status == nil then													--if briefing status string does not exist yet it must be created
	Briefing_status = ""														--text string to be added to briefing
	Briefing_oob_text_red = ""													--text string to be added to next briefing (red repair and reinforcements)
	Briefing_oob_text_blue = ""													--text string to be added to next briefing (blue repair and reinforcements)
end

if not BriefingImagesB then
	BriefingImagesB = { }															--global table to hold information about briefing images to be added to miz mission file
end

if not BriefingImagesR then
BriefingImagesR = { }                             --global table to hold information about briefing images to be added to miz mission file
end

----- WARGAME : pose / retrait automatique des FARP (DCE_Manager) -----
-- Source de verite : db_airbases["FARP-<plage>"] avec wargameFarp = true (ecrit par DCE_Manager).
--   inactive == false -> le FARP doit exister dans oob_ground (template "farp" du camp de l'entree)
--   inactive ~= false -> le FARP ne doit pas exister (groupes retires, airdromeId/helipadId vides)
-- Le camp (side) de l'entree ne change jamais. x, y = position du premier heliport du template.
-- Les groupes poses sont marques group.wargameFarp = "<cle db_airbases>" : c'est ce marqueur
-- qui permet de les retrouver, de les deplacer ou de les retirer (DC_UpdateWargame ne les touche pas).
-- Idempotent : peut etre appele plusieurs fois par mission sans effet de bord.
-- Le template est cherche dans le catalogue Init/Wargame/wargame_templates.lua (entree type = "farp"
-- du bon camp), puis charge depuis Init/Wargame/Templates_<camp>/<fichier>.

local function wfLog(msg)
	print(msg)
	AddLog(msg)
end

--lit le catalogue; retourne la liste des entrees farp {side=, key=, entry=}
--Le catalogue est ecrit par DCE_Manager dans Init/Wargame/DCE_Generated/ ; on essaie aussi Init/Wargame/ (ancien emplacement).
--Lecture "a la main" (io.open + loadstring) pour pouvoir dire POURQUOI le catalogue n'est pas lisible
--(fichier absent / BOM UTF-8 / erreur de syntaxe), et accepter un fichier commencant par un BOM.
local function wfFarpCatalog()
	local list = {}
	local paths = {
		"Init/Wargame/DCE_Generated/wargame_templates.lua",
		"Init/Wargame/wargame_templates.lua",
	}

	local path, text
	for _, p in ipairs(paths) do
		local file = io.open(p, "rb")
		if file then
			path = p
			text = file:read("*a")
			file:close()
			break
		end
	end

	if not path then
		wfLog("DcCT WargameFarp ERREUR: catalogue absent, cherche dans : "..table.concat(paths, " , "))
		return list
	end

	if string.sub(text, 1, 3) == "\239\187\191" then		--BOM UTF-8 : Lua 5.1 ne sait pas le sauter
		text = string.sub(text, 4)
	end

	local chunk, loadErr = loadstring(text, "@"..path)
	if not chunk then
		wfLog("DcCT WargameFarp ERREUR: catalogue illisible (syntaxe): "..tostring(loadErr))
		return list
	end

	local env = {}
	setfenv(chunk, env)
	local ok, err = pcall(chunk)
	if not ok then
		wfLog("DcCT WargameFarp ERREUR: catalogue en erreur: "..tostring(err))
		return list
	end

	--parcours recursif (profondeur limitee) : le nom exact de la table du catalogue n'a pas d'importance
	local function scan(tbl, key, depth)
		if type(tbl) ~= "table" or depth > 4 then return end

		if type(tbl.type) == "string" and string.lower(tbl.type) == "farp" and (tbl.side == "blue" or tbl.side == "red") then
			table.insert(list, { side = tbl.side, key = key, entry = tbl })
			return
		end

		for k, v in pairs(tbl) do
			scan(v, k, depth + 1)
		end
	end

	for k, v in pairs(env) do
		scan(v, k, 1)
	end

	return list
end


--nom(s) de fichier .stm possibles pour l'entree du catalogue (le nom exact est celui de l'entree)
local function wfTemplateCandidates(item)
	local e = item.entry
	local names = {}
	local function add(n)
		if type(n) == "string" and n ~= "" then
			table.insert(names, n)
			if not string.find(string.lower(n), "%.stm$") then
				table.insert(names, n..".stm")
			end
		end
	end
	add(e.file) add(e.fileName) add(e.stm) add(e.template) add(e.templateFile) add(e.name)
	if type(item.key) == "string" then add(item.key) end
	return names
end

--charge un .stm; retourne la table staticTemplate ou nil
--DIAG : logue pourquoi un chargement echoue (fichier absent / erreur de lecture / variable staticTemplate absente)
local function wfLoadTemplate(side, fileName)
	local path = "Init/Wargame/Templates_"..side.."/"..fileName
	local f = io.open(path, "rb")
	if not f then
		wfLog("DcCT WargameFarp DIAG fichier absent : "..path)
		return nil
	end
	f:close()

	staticTemplate = nil
	local ok, err = pcall(dofile, path)
	local loaded = staticTemplate
	staticTemplate = nil

	if not ok then
		wfLog("DcCT WargameFarp DIAG erreur a la lecture de "..path.." : "..tostring(err))
		return nil
	end
	if type(loaded) ~= "table" then
		wfLog("DcCT WargameFarp DIAG "..path.." lu sans erreur mais la variable staticTemplate est de type "..type(loaded))
		return nil
	end
	if type(loaded.coalition) ~= "table" or type(loaded.coalition[side]) ~= "table" or type(loaded.coalition[side].country) ~= "table" then
		wfLog("DcCT WargameFarp DIAG "..path.." : staticTemplate.coalition."..side..".country absent")
		return nil
	end
	return loaded
end


--parcourt tous les groupes de oob_ground portant le marqueur wargameFarp = key
--action(sideName, countryTable, category, groupList, index, group)
local function wfEachFarpGroup(key, action)
	for sideName, countries in pairs(oob_ground) do
		for _, country in pairs(countries) do
			if type(country) == "table" then
				for category, class in pairs(country) do
					if type(class) == "table" and class.group then
						for i = #class.group, 1, -1 do
							if class.group[i].wargameFarp == key then
								action(sideName, country, category, class.group, i, class.group[i])
							end
						end
					end
				end
			end
		end
	end
end

--decale un groupe (et ses unites, et sa route) de dx, dy
local function wfShiftGroup(group, dx, dy)
	if type(group.x) == "number" then group.x = group.x + dx end
	if type(group.y) == "number" then group.y = group.y + dy end
	for _, unit in ipairs(group.units or {}) do
		if type(unit.x) == "number" then unit.x = unit.x + dx end
		if type(unit.y) == "number" then unit.y = unit.y + dy end
	end
	if group.route and group.route.points then
		for _, point in pairs(group.route.points) do
			if type(point.x) == "number" then point.x = point.x + dx end
			if type(point.y) == "number" then point.y = point.y + dy end
		end
	end
end

--retrouve (ou cree) la liste de groupes oob_ground[side] pour un country de template et une categorie
local function wfGroupList(side, templateCountry, category)
	local countryN
	local maxN = 0
	for n, country in pairs(oob_ground[side]) do
		if type(n) == "number" and n > maxN then maxN = n end
		if type(country) == "table" and country.name == templateCountry.name then
			countryN = n
		end
	end

	if not countryN then
		countryN = maxN + 1
		oob_ground[side][countryN] = {
			["id"] = templateCountry.id,
			["name"] = templateCountry.name,
		}
	end

	if not oob_ground[side][countryN][category] then
		oob_ground[side][countryN][category] = { ["group"] = {} }
	end

	return oob_ground[side][countryN][category].group
end

--tous les unitId deja pris dans la mission (mission, oob_ground, warehouses, autres entrees db_airbases)
--exceptKey : l'entree db_airbases du FARP lui-meme n'est pas comptee
local function wfUsedUnitIds(exceptKey)
	local used = {}

	local function mark(v)
		v = tonumber(v)
		if v then used[v] = true end
	end

	--meme structure side > country > categorie > group > units pour mission.coalition et oob_ground
	local function scan(coal)
		if type(coal) ~= "table" then return end
		for _, side in pairs(coal) do
			if type(side) == "table" then
				local countries = side.country or side
				for _, country in pairs(countries) do
					if type(country) == "table" then
						for _, class in pairs(country) do
							if type(class) == "table" and class.group then
								for _, group in pairs(class.group) do
									for _, unit in pairs(group.units or {}) do
										mark(unit.unitId)
									end
								end
							end
						end
					end
				end
			end
		end
	end

	scan(mission and mission.coalition)
	scan(oob_ground)

	if type(warehouses) == "table" then
		for _, section in pairs({ warehouses.warehouses, warehouses.airports }) do
			if type(section) == "table" then
				for k in pairs(section) do mark(k) end
			end
		end
	end

	for name, b in pairs(db_airbases) do
		if name ~= exceptKey and type(b) == "table" then
			mark(b.airdromeId)
			mark(b.helipadId)
		end
	end

	--compteurs de FUNC_Ids (format inconnu : on reserve cles et valeurs numeriques, sans risque)
	if type(AllIdUnit) == "table" then
		for k, v in pairs(AllIdUnit) do
			mark(k)
			mark(v)
		end
	end

	return used
end

--choisit un unitId libre dans toute la mission (GenerateIDUnit tant que l'id est deja pris)
local function wfPickUnitId(used, name, unitType)
	for i = 1, 500 do
		local id = GenerateIDUnit(name, unitType)
		if type(id) == "number" and not used[id] then
			used[id] = true
			return id
		end
	end

	--secours : plus grand id connu + 1
	local maxId = 0
	for k in pairs(used) do
		if k > maxId then maxId = k end
	end
	used[maxId + 1] = true
	return maxId + 1
end

--frequence (nombre, "129.600", table, Hz...) -> entier en kHz (129600), ou nil
local function wfFreqKey(f)
	if type(f) == "table" then f = f[1] end
	local n = tonumber(f)
	if not n or n <= 0 then return nil end
	if n > 100000 then n = n / 1000000 end		--donnee en Hz
	return math.floor(n * 1000 + 0.5)
end

--frequences deja prises : autres entrees db_airbases et autres heliports de la mission/oob_ground
local function wfUsedFrequencies(exceptKey)
	local used = {}

	local function markAny(f)
		if type(f) == "table" then
			for _, v in pairs(f) do
				local k = wfFreqKey(v)
				if k then used[k] = true end
			end
		else
			local k = wfFreqKey(f)
			if k then used[k] = true end
		end
	end

	for name, b in pairs(db_airbases) do
		if name ~= exceptKey and type(b) == "table" then
			markAny(b.ATC_frequency)
		end
	end

	local function scan(coal)
		if type(coal) ~= "table" then return end
		for _, side in pairs(coal) do
			if type(side) == "table" then
				local countries = side.country or side
				for _, country in pairs(countries) do
					if type(country) == "table" then
						for _, class in pairs(country) do
							if type(class) == "table" and class.group then
								for _, group in pairs(class.group) do
									for _, unit in pairs(group.units or {}) do
										if unit.category == "Heliports" and unit.name ~= exceptKey then
											markAny(unit.heliport_frequency)
										end
									end
								end
							end
						end
					end
				end
			end
		end
	end

	scan(mission and mission.coalition)
	scan(oob_ground)

	return used
end

--garantit une frequence propre a ce FARP (differente de toutes les autres), ecrite a 2 endroits :
--  db_airbases.ATC_frequency (chaine "129.800", comme les autres entrees) et heliport_frequency de l'unite.
--Ordre de preference : la frequence deja portee par l'entree, puis celle du template, puis la premiere libre 128.000-131.900
local function wfEnsureFrequency(key, base, unit)
	local used = wfUsedFrequencies(key)
	local candidates = { base.ATC_frequency, unit and unit.heliport_frequency }
	local chosen

	for i = 1, 2 do
		local k = wfFreqKey(candidates[i])
		if k and not used[k] then
			chosen = k
			break
		end
	end

	if not chosen then
		for k = 128000, 131900, 100 do
			if not used[k] then
				chosen = k
				break
			end
		end
	end

	if not chosen then
		wfLog("DcCT WargameFarp ERREUR: plus de frequence libre pour "..tostring(key))
		return
	end

	local freqStr = string.format("%.3f", chosen / 1000)

	if type(base.ATC_frequency) == "string" and wfFreqKey(base.ATC_frequency) == chosen
		and (not unit or wfFreqKey(unit.heliport_frequency) == chosen) then
		return			--deja coherent, on ne touche a rien
	end

	wfLog("DcCT WargameFarp frequence "..tostring(key).." : "..tostring(wfFreqKey(base.ATC_frequency) and base.ATC_frequency or "-").." -> "..freqStr)
	base.ATC_frequency = freqStr
	if unit then unit.heliport_frequency = freqStr end
end

--complete l'entree db_airbases d'un FARP actif a partir de son heliport reel (oob_ground)
--airdromeId = helipadId = unitId de l'heliport = cle du warehouse
local function wfCompleteBase(key, base, heliUnit, heliGroup)
	base.airdromeId = heliUnit.unitId
	base.helipadId = heliUnit.unitId
	if base.name == nil then base.name = key end
	if base.LimitedParkNb == nil then base.LimitedParkNb = 4 end
	if base.divert == nil then base.divert = false end
	if base.baseAlive == nil then base.baseAlive = 100 end
	if base.runwayAlive == nil then base.runwayAlive = 100 end
	if base.elevation == nil and heliGroup and heliGroup.route and heliGroup.route.points and heliGroup.route.points[1] then
		base.elevation = heliGroup.route.points[1].alt
	end
	wfEnsureFrequency(key, base, heliUnit)
end

--pose le template farp de ce camp sur l'entree db_airbases[key]; retourne true, ou false + raison
local function wfInstallFarp(key, base)
	local side = base.side

	if type(base.x) ~= "number" or type(base.y) ~= "number" then
		return false, "x, y absents dans db_airbases"
	end

	--1) le template du camp, via le catalogue
	local loaded, fileUsed
	local found = false
	for _, item in ipairs(wfFarpCatalog()) do
		if item.side == side then
			found = true
			for _, fileName in ipairs(wfTemplateCandidates(item)) do
				loaded = wfLoadTemplate(side, fileName)
				if loaded and loaded.coalition and loaded.coalition[side] and loaded.coalition[side].country then
					fileUsed = fileName
					break
				end
				loaded = nil
			end
			if loaded then break end
		end
	end

	if not found then
		return false, "aucune entree type = farp pour le camp "..tostring(side).." dans le catalogue"
	end
	if not loaded then
		return false, "template farp illisible (Init/Wargame/Templates_"..tostring(side).."/)"
	end

	--2) copie de travail + premier heliport du template = point de reference
	local tmp = DeepCopy(loaded.coalition[side].country)
	local refUnit, refGroup

	for _, country in pairs(tmp) do
		if type(country) == "table" then
			for category, class in pairs(country) do
				if type(class) == "table" and class.group then
					for _, group in ipairs(class.group) do
						for _, unit in ipairs(group.units or {}) do
							if not refUnit and unit.category == "Heliports" then
								refUnit = unit
								refGroup = group
							end
						end
					end
				end
			end
		end
	end

	if not refUnit then
		return false, "le template "..tostring(fileUsed).." ne contient aucun heliport (category = Heliports)"
	end

	local dx = base.x - refUnit.x
	local dy = base.y - refUnit.y
	local usedIds = wfUsedUnitIds(key)							--ids deja pris dans toute la mission
	local suffix = string.gsub(tostring(base.wargameBeach or key), "[^%w]", "_")

	--3) noms uniques par FARP, decalage, ids, puis insertion dans oob_ground
	for _, country in pairs(tmp) do
		if type(country) == "table" then
			for category, class in pairs(country) do
				if type(class) == "table" and class.group then
					local groupList = wfGroupList(side, country, category)

					for _, group in ipairs(class.group) do
						if group == refGroup then
							group.name = key						--le groupe heliport porte le nom de l'entree db_airbases
						else
							group.name = group.name.."-"..suffix
						end

						wfShiftGroup(group, dx, dy)

						for _, unit in ipairs(group.units or {}) do
							if unit == refUnit then
								unit.name = key
							else
								unit.name = unit.name.."-"..suffix
							end
							unit.unitId = wfPickUnitId(usedIds, unit.name, unit.type)	--unique dans toute la mission (l'id de l'heliport = cle du warehouse)
						end

						group.groupId = GenerateIDGroup(group.name)
						group.taskSelected = true					--convention reprise de Action.TemplateActive
						group.wargameFarp = key
						table.insert(groupList, group)
					end
				end
			end
		end
	end

	--4) db_airbases : on complete l'entree du Manager (ids, valeurs manquantes, frequence propre), on n'ecrase rien
	wfCompleteBase(key, base, refUnit, refGroup)

	wfLog("DcCT WargameFarp pose "..key.." ("..tostring(side)..") template "..tostring(fileUsed).." airdromeId "..tostring(base.airdromeId))
	return true
end

local function WargameFarpSync()
	if type(db_airbases) ~= "table" or type(oob_ground) ~= "table" then
		return
	end

	--ordre alphabetique : attribution des frequences reproductible d'une mission a l'autre
	local keys = {}
	for key, base in pairs(db_airbases) do
		if type(base) == "table" and base.wargameFarp then table.insert(keys, key) end
	end
	table.sort(keys)

	for _, key in ipairs(keys) do
		local base = db_airbases[key]

		if base.side ~= "blue" and base.side ~= "red" then
			wfLog("DcCT WargameFarp ERREUR: "..tostring(key).." n'a pas de side blue/red, ignore")

		else
			--combien de groupes de ce FARP sont deja dans oob_ground, et ou est son heliport
			local nGroups = 0
			local heliUnit, heliGroup
			wfEachFarpGroup(key, function(sideName, country, category, groupList, i, group)
				nGroups = nGroups + 1
				for _, unit in ipairs(group.units or {}) do
					if unit.category == "Heliports" then
						heliUnit = unit
						heliGroup = group
					end
				end
			end)

			if base.inactive == false then
				--le FARP doit exister
				if nGroups == 0 then
					local ok, reason = wfInstallFarp(key, base)
					if not ok then
						--echec : on ne laisse jamais un FARP actif sans groupes (les helicos iraient s'y poser)
						base.inactive = true
						base.airdromeId = nil
						base.helipadId = nil
						wfLog("DcCT WargameFarp ERREUR: pose impossible de "..key.." : "..tostring(reason))
					end

				elseif heliUnit and (math.abs(heliUnit.x - base.x) > 1 or math.abs(heliUnit.y - base.y) > 1) then
					--le point a ete deplace dans le Manager : on decale le FARP, les ids (donc le warehouse) restent
					local dx = base.x - heliUnit.x
					local dy = base.y - heliUnit.y
					wfEachFarpGroup(key, function(sideName, country, category, groupList, i, group)
						wfShiftGroup(group, dx, dy)
					end)
					wfLog("DcCT WargameFarp deplace "..key.." de "..math.floor(dx)..", "..math.floor(dy))
				end

				--FARP deja pose : db_airbases suit toujours l'heliport reel (le Manager reecrit l'entree a chaque tour)
				if heliUnit then
					wfCompleteBase(key, base, heliUnit, heliGroup)
				end

			else
				--le FARP ne doit pas exister
				if nGroups > 0 then
					wfEachFarpGroup(key, function(sideName, country, category, groupList, i, group)
						table.remove(groupList, i)
					end)
					wfLog("DcCT WargameFarp retrait "..key.." ("..nGroups.." groupe(s))")
				end
				base.airdromeId = nil
				base.helipadId = nil
			end
		end
	end
end

--CONTROLE FINAL des ids (appele par MAIN_NextMission apres la renumerotation des doublons, avant l'ecriture de
--Active/db_airbases.lua) : pour chaque entree db_airbases dont une piste (Heliports) existe dans la mission,
--airdromeId (et helipadId s'il existe, toujours pour un FARP du wargame) = unitId reel de l'heliport.
--Verifie aussi que le warehouse de cet id existe. Ne renumerote JAMAIS rien : il corrige db_airbases, pas la mission.
function WargameFarpCheckIds()
	if type(db_airbases) ~= "table" or type(mission) ~= "table" or type(mission.coalition) ~= "table" then
		return
	end

	--heliports de la mission, trouves par nom de groupe ou nom d'unite
	local heli = {}
	for _, side in pairs(mission.coalition) do
		for _, country in pairs(side.country or {}) do
			if type(country) == "table" then
				for _, class in pairs(country) do
					if type(class) == "table" and class.group then
						for _, group in pairs(class.group) do
							for _, unit in pairs(group.units or {}) do
								if unit.category == "Heliports" and type(unit.unitId) == "number" then
									if heli[group.name] == nil then heli[group.name] = unit end
									if heli[unit.name] == nil then heli[unit.name] = unit end
								end
							end
						end
					end
				end
			end
		end
	end

	for key, base in pairs(db_airbases) do
		local unit = type(base) == "table" and heli[key]

		if unit then
			if base.airdromeId ~= unit.unitId then
				wfLog("DcCT WargameFarp CheckIds "..tostring(key).." airdromeId "..tostring(base.airdromeId).." -> "..tostring(unit.unitId))
				base.airdromeId = unit.unitId
			end

			if (base.helipadId ~= nil or base.wargameFarp) and base.helipadId ~= unit.unitId then
				wfLog("DcCT WargameFarp CheckIds "..tostring(key).." helipadId "..tostring(base.helipadId).." -> "..tostring(unit.unitId))
				base.helipadId = unit.unitId
			end

			--le warehouse de la piste est indexe par ce meme id
			if type(warehouses) == "table" and type(warehouses.warehouses) == "table" and warehouses.warehouses[unit.unitId] == nil then
				if type(Data_warehouses) == "table" then
					warehouses.warehouses[unit.unitId] = DeepCopy(Data_warehouses)
					wfLog("DcCT WargameFarp CheckIds warehouse cree pour "..tostring(key).." ("..tostring(unit.unitId)..")")
				else
					wfLog("DcCT WargameFarp CheckIds ATTENTION: pas de warehouse pour "..tostring(key).." ("..tostring(unit.unitId)..")")
				end
			end
		end
	end
end

WargameFarpSync()		--pose / retire les FARP du wargame AVANT les triggers de campagne

--go through campaign triggers
--go through campaign triggers
for triggerName, trigger in pairs(camp_triggers) do                             --iterate through triggers

	if debugKT then print("DcCT 00 trigger_name: "..tostring(triggerName).." trigger.name: "..tostring(trigger.name)) end

	DbgCurrentTrigger = triggerName	-- DIAG

	if trigger.active then                                                      --trigger is active

		if debugKT then print("DcCT 01 if trigger.active: trigger.condition: "..tostring(trigger.condition)) end

		local campDate = dateToInt(camp.date)

		if trigger.expires then
			normalizeExpires(trigger)
			if campDate > dateToInt(trigger.expires) then
				trigger.active = false
			end
		end

		local conditionStr = trigger.condition
		if type(conditionStr) ~= "string" then
			AddLog("DcCT ERREUR trigger |"..tostring(trigger.name or triggerName).."| : condition absente ou n'est pas un texte (trigger ignore)")
			conditionStr = "false"
		end

		-- Remplace campMod.RepairMinimumDestroyed par une valeur numérique (exemple : 20)
		if string.find(conditionStr, "campMod.RepairMinimumDestroyed", 1, true) then
			conditionStr = string.gsub(
				conditionStr,
				"campMod%.RepairMinimumDestroyed",
				tostring(campMod.RepairMinimumDestroyed or 20)
			)
		end

		local condition, condErr = loadstring("if " .. conditionStr .." then return true end")	--make a function from the string condition
		if not condition then
			AddLog("DcCT ERREUR syntaxe dans la CONDITION du trigger |"..tostring(trigger.name or triggerName).."| : "..tostring(condErr).." -> "..tostring(conditionStr))
		end

		if type(condition) == "function" and condition() then                   --if the trigger condition is true

			if debugKT then print(" -> :DcCT 02 passe  condition()trigger_name: "..tostring(trigger.name)) end

			-- lance une action ; si son texte est invalide, on le signale dans la BugList au lieu de planter le script
			local function runAction(actionStr)
				if type(actionStr) ~= "string" then
					AddLog("DcCT ERREUR trigger |"..tostring(trigger.name or triggerName).."| : une action n'est pas un texte ("..type(actionStr)..")")
					return
				end
				local f, actErr = loadstring(actionStr)
				if not f then
					AddLog("DcCT ERREUR syntaxe dans une ACTION du trigger |"..tostring(trigger.name or triggerName).."| : "..tostring(actErr).." -> "..actionStr)
					return
				end
				f()                                                             --run the trigger action
			end

			if type(trigger.action) == "table" then                             --multiple actions
				for i,action in ipairs(trigger.action) do
					if debugKT then print("     ---> : "..tostring(trigger.action[i])) end
					runAction(action)
				end
			else                                                                --single action
				if debugKT then print("     ---> : "..tostring(trigger.action)) end
				runAction(trigger.action)
			end

			if trigger.once then                                                --trigger should only fire once
				trigger.active = false                                          --set trigger inactive
				if debugKT then print(" -> :DcCT 03 passe  trigger.active = false: "..tostring(trigger.name)) end
			end

		end
	end
end

DbgCurrentTrigger = nil	-- DIAG
if DbgBaseTrace then DbgBaseTrace("DC_CheckTriggers: apres les triggers de campagne") end	-- DIAG

--Compatible avec les sauts temporels
for side_name, side in pairs(oob_air) do
    
    if side_name ~= "neutral" then
        -- local interval = campMod.RepairOption[side_name]["airUnit"][3] * 3600
		local interval = campMod.RepairOption[side_name]["airUnit"][3]


		--ATTENTION while est necessaire pour les sauts temporel, pour rattraper toutes les occurences de ravitaillement loupé
		if CampTotalTimeH and camp.automaticReinforce and camp.automaticReinforce[side_name] and interval then
			while CampTotalTimeH >= camp.automaticReinforce[side_name] + interval do
				for unit_n, unit in pairs(side) do
					if unit.roster.reserve and unit.roster.reserve > 0 then
						Action.AirUnitReinforce(unit.name, "")
						if debugKT then print("DcCT C automaticReinforce "..tostring(unit.name)) end
					end
				end
				camp.automaticReinforce[side_name] = camp.automaticReinforce[side_name] + interval
			end
		end
		-- _affiche( camp.automaticReinforce,"D automaticReinforce: ")
		-- os.execute 'pause'
    end
end

-- reajuste le roster pour ne pas repartir  a donf suite à un TimeJump ou saut temporel
if TimeJump and not TimeJump_RosterUpdated then
	-- régler ce pourcentage à 0.25 pour 25%, 0.30 pour 30%, etc.
	local rosterCalculPercent = 0.25

	-- accepte aussi une valeur en pourcentage (ex: 25) et la convertit en fraction
	if RosterJumpTempPercent > 1 and RosterJumpTempPercent <= 100 then
		rosterCalculPercent = RosterJumpTempPercent / 100
	end

	for sideName, oob in pairs(oob_air) do
		for unitN, unit in pairs(oob) do
			if unit.roster.ready and unit.roster.reserve then
				if unit.roster.ready >= unit.number then
					local part = math.floor(unit.roster.ready * rosterCalculPercent)
					unit.roster.ready = unit.roster.ready - part
					unit.roster.reserve = unit.roster.reserve + part
				end
			end
		end
	end
	TimeJump_RosterUpdated = true
end


-- --**********************************************************************************
-- --active/desactive une base et ses unites/target si le runway < 50% et si base <20% est detruit
-- --**********************************************************************************

--draft2
-- BaseAlive < 20 ou à "RepairBaseMinimumDestroyed" : base HS DEFINITIVEMENT (Base Inactive, Plane Off, Heli Off)
-- Runway < 20 ou à "RepairBaseMinimumDestroyed" : piste HS DEFINITIVEMENT, (Base Active, Plane Off, Heli On)
-- Runway >= 20 et <= 50 : la piste est HS pour les avions mais reste REPARABLE, (Base Active, Plane Off, Heli On)
-- Runway > 50 la piste est PRATICABLE, REPARATION en cours , (Base Active, Plane On, Heli On)


	-- Destruction d'une base : 
	-- BaseAlive < 20 ou à "minimumRepairThreshold" : base HS DEFINITIVEMENT (Base Inactive, Plane Off, Heli Off)
	-- XXXX airbase is destroyed and will not be able to support air units anymore.

	-- Destruction d'une piste : 
	-- Runway < 20 ou à "deathPoint" : piste HS DEFINITIVEMENT, (Base Active, Plane Off, Heli On)
	-- XXXX runway is completely destroyed and the base is not able to support planes  anymore ...

	-- Endommagement d'une piste :
	--  Runway >= 20 et <= 50 (ou runwayOk): la piste est HS pour les avions mais reste REPARABLE, (Base Active, Plane Off, Heli On)
	-- XXXX runway is badly damaged and it will require major repairs before it can be used again

	-- Réparation d'une piste :
	-- Runway > 50 (ou runwayOk)la piste est PRATICABLE, REPARATION en cours , (Base Active, Plane On, Heli On)
	-- XXXX runway is repaired and can be used again.


--recupere les valeurs dans targetlist, interressant les bases pour les coller à la table db_airbases
for side_name, targets in pairs(targetlist) do													--Iterate through all side
	for targetN, target in pairs(targets) do												--Iterat through all targets

		if target.db_airbaseName and db_airbases[target.db_airbaseName] then
			if target.task ~= "Runway Attack"  then

				--creation de db_airbases[target.db_airbaseName].baseAlive
				Return.BaseAlive(target.db_airbaseName)

			elseif target.task == "Runway Attack" and target.alive then
				db_airbases[target.db_airbaseName].runwayAlive = target.alive

			end
		end
	end
end

for baseName, base in pairs(db_airbases) do

	if not string.find(string.lower(baseName), "reserve")  then
		if not base.baseAlive then
			Return.BaseAlive(baseName)
		end

		if not base.runwayAlive and not base.BaseAirStart then
			base.runwayAlive = 100
		end
	end

	--base détruite

	if base.side and not base.wargameFarp then

		local baseDeathPoint = campMod.RepairOption[base.side]["airbase"][1]
		local runwayDeathPoint = campMod.RepairOption[base.side]["runway"][2]
		local runwayOk = campMod.RepairOption[base.side]["runway"][6]

		-- print("base.side: "..tostring(base.side))
		-- print("runwayOk: "..tostring(runwayOk))

		-- _affiche(campMod.RepairOption, "campMod.RepairOption")

		-- if base.baseAlive and base.baseAlive < campMod.RepairBaseMinimumDestroyed and not base.inactive   then
		if base.baseAlive and base.baseAlive < campMod.RepairOption[base.side]["airbase"][1] and not base.inactive then
			if debugKT then print(baseName.." 	airbase < 20 || airbase is destroyed and will not be able to support air units anymore. ") end

			Action.ActivateBaseAndItsUnits(baseName, false )
			Action.Text(AliasBaseName(baseName).." airbase is destroyed and will not be able to support air units anymore.")

		elseif base.runwayAlive then
			--runway gravement endommagé, irréparable
			if base.runwayAlive < runwayDeathPoint then
				if debugKT then print(baseName.." .runwayAlive < 20 || runway is completely destroyed and the base is not able to support planes  anymore.") end

				Action.ActivateBaseAndItsUnits(baseName, true )

				if base.runwayTxt == nil or base.runwayTxt ~= "<"..runwayDeathPoint then
					base.runwayTxt = "<"..runwayDeathPoint
					Action.Text(baseName.." runway is completely destroyed and the base is not able to support planes anymore.")
				end

				--runway endommagé mais base encore active (les avions ne peuvent plus décoller, les helico si)
			elseif  base.runwayAlive < runwayOk then
				if debugKT then print(baseName.." .runwayAlive < 50 || runway is badly damaged and it will require major repairs before it can be used again.") end

				Action.ActivateBaseAndItsUnits(baseName, true )

				if base.runwayTxt == nil or base.runwayTxt ~= "<50" then
					base.runwayTxt = "<50"
					Action.Text(baseName.." runway is badly damaged and it will require major repairs before it can be used again.")
				end

				--réparation du runway
			elseif  base.runwayAlive >= runwayOk then
				if debugKT then print(baseName.." .runwayAlive >= 50 || runway is repaired and can be used again..") end

				Action.ActivateBaseAndItsUnits(baseName, true )

				if  base.runwayTxt == "<50" or base.runwayTxt == "<"..runwayDeathPoint then
					base.runwayTxt = ">=50"
					Action.Text(baseName.." runway is repaired and can be used again.")
				end
			end
		end

		local testBaseAlive = Return.BaseAlive(baseName)
		if testBaseAlive then
			if testBaseAlive <= baseDeathPoint and not base.inactive then
				if debugKT then print(" 	airbase < RepairBaseMinimumDestroyed  active: FALSE "..baseName) end

				Action.ActivateBaseAndItsUnits(baseName, false)
				Action.Text(AliasBaseName(baseName).." airbase is destroyed and will not be able to support air units.")
			end
		end
	end
end


if debugKT then
	_affiche(camp.flag, "Marqueur ou  CampFlag")
end

if camp.endCampaign  then

	print()
	print("******************** ATTENTION ****************** "..tostring(camp.endCampaign))
	print("******************** ATTENTION ****************** "..tostring(camp.endCampaign))
	print()
	print("*************** Attention, take into account that the campaign is over, press to see the rest..****************")
	print(tostring(camp.endCampaign))
	print()
	print("******************** ATTENTION ****************** "..tostring(camp.endCampaign))
	print("******************** ATTENTION ****************** "..tostring(camp.endCampaign))
	print()

	local briefClean = Briefing_text:gsub("\n", "\n")
	print(" 	Briefing_text---> : ".."\n"..tostring(briefClean))
	print()
	print("******************** ATTENTION ******************")
	print("******************** ATTENTION ******************")

	print()

	local foundPlayer = false
	if not camp.playerSide then
		for side, units in pairs(oob_air)do
			for unitN, unit in pairs(units)do
				if unit.player then
					camp.playerSide = side
					break
				end
			end
			if foundPlayer then break end
		end
	end

	if camp.playerSide == "blue" then
		for imageN, image in pairs(BriefingImagesB) do
			os.execute('start "end_Campaign" "mspaint.exe" "Images\\' .. image .. '"')

			-- os.execute('start "end_Campaign" "ms-photos.exe" "Images\\' .. image .. '"')
		end
	elseif camp.playerSide == "red" then
		for imageN, image in pairs(BriefingImagesR) do
			os.execute('start "end_Campaign" "mspaint.exe" "Images\\' .. image .. '"')

			-- os.execute('start "end_Campaign" "ms-photos.exe" "Images\\' .. image .. '"')
		end
	end

end

if DbgBaseTrace then DbgBaseTrace("DC_CheckTriggers: FIN (apres boucle des bases)") end	-- DIAG

--pour que certaines fonctions ne s'active qu'une fois
CheckTriggersOnce = true


-- local trigStr = "camp_triggers = " .. TableSerialization(camp_triggers, 0)
-- local trigFile = io.open("Debug/camp_triggers.lua", "w")
-- trigFile:write(trigStr)
-- trigFile:close()
