-- DCE_AFAC.lua
-- Designation AFAC.
-- Extrait de DCE_CustomTasksScript.lua (code deplace tel quel).
-------------------------------------------------------------------------------------------------------

-----************** CustomDesignationAFAC ************-----
-----************** CustomDesignationAFAC ************-----
------************** CustomDesignationAFAC ************-----
---	-- Contient toutes les unités sol par coalition
-- AFAC_groundCache = {
-- 	[1] = {}, -- RED
-- 	[2] = {}, -- BLUE
-- }

AFAC_lastCacheUpdate = 0
AFAC_CACHE_PERIOD = 600 -- secondes entre 2 reconstructions
AFAC_MaxRange = 10000 -- portée max de détection des cibles par l'AFAC

-- Empêche les AFAC de relancer une désignation trop souvent
AFAC_lastRun = {}   -- [afacName] = time
AFAC_isRunning = {} -- [afacName] = true/false
AFAC_COOLDOWN = 120 -- secondes entre 2 désignations (120)

AFAC_RouteCache = {} -- [afacName] = stationRoutePart

-- Taille d’une cellule en mètres
AFAC_GRID_SIZE = 10000 -- 10 km

-- Cache spatial
AFAC_groundGrid = {}
AFAC_groundGridStamp = -math.huge

AFAC_DEBUG_FORCE_KILL = false -- true pour activer
AFAC_DEBUG_KILL_PERIOD = 35   -- secondes
AFAC_DEBUG_lastKill = {}



local function afacGetCell(x)
    return math.floor(x / AFAC_GRID_SIZE)
end

-- AFAC_UpdateGroundCache()
-- Sert à reconstruire périodiquement la liste des unités sol et statics pour AFAC
-- Pourquoi : remplacer coalition.getGroups() + getStaticObjects() dans CustomDesignationAFAC()
function AFAC_UpdateGroundCache()

	local now = timer.getTime()
	if now - AFAC_groundGridStamp < AFAC_CACHE_PERIOD then
		return
	end
	AFAC_groundGridStamp = now

	AFAC_groundGrid = {}

	for side = 1, 2 do
		local groups = coalition.getGroups(side, Group.Category.GROUND)
		for _, group in ipairs(groups) do
			local units = group:getUnits()
			for _, unit in ipairs(units) do
				if unit:isExist() then
					local p = unit:getPoint()
					local cx = afacGetCell(p.x)
					local cy = afacGetCell(p.z)

					AFAC_groundGrid[cx] = AFAC_groundGrid[cx] or {}
					AFAC_groundGrid[cx][cy] = AFAC_groundGrid[cx][cy] or {}

					AFAC_groundGrid[cx][cy][#AFAC_groundGrid[cx][cy] + 1] = {
						unit = unit,
						x = p.x,
						y = p.z,
                        alt = p.y,
						side = side
					}
				end
			end
		end
	end

	if campL.debug then
		local logStr = "AFAC_groundGrid = " .. TableSerialization(AFAC_groundGrid, 0)
		local logFile = io.open(PathDCE .. "Debug\\AFAC_groundGrid.lua", "w")
		if logFile then
			logFile:write(logStr)
			logFile:close()
		else
			env.info("DCE_AFAC : Failed to open log AFAC_groundGrid file for writing.")
		end
	end


end



function AFAC_DebugTick(afacName, flagName)
    if not AFAC_DEBUG_FORCE_KILL then return end

    local t = timer.getTime()
    local last = AFAC_DEBUG_lastKill[afacName] or 0

    if t - last > AFAC_DEBUG_KILL_PERIOD then
        AFAC_DEBUG_lastKill[afacName] = t
        trigger.action.setUserFlag(flagName, 1)
        env.info("DCE_AFAC DEBUG : fake target destroyed for " .. afacName)
    end
end

local function extractStationPart(route)
	for i = 1, #route do
		if route[i].briefing_name == "Station" then
			local t = {}
			for j = i, #route do
				t[#t + 1] = route[j]
			end
			return t
		end
	end
	return nil
end


local function distanceVisibilite(altitude_avion, altitude_terrain)
	-- Vérifie que l'altitude de l'avion est au-dessus du terrain
	if altitude_avion <= altitude_terrain then
		return 0  -- Si l'avion est au sol ou en dessous du terrain, il ne voit rien
	end

	local hauteur_effective = altitude_avion - altitude_terrain
	local k = 60000 / math.sqrt(7620)  -- Conversion en mètres (60 km -> 60000 m)

	return k * math.sqrt(hauteur_effective)
end

function CustomDesignationAFAC(afac_Name, refX, refY, laserCode)

	local now = timer.getTime()

	-- Si l'AFAC est déjà en train de gérer un target, on bloque
	if AFAC_isRunning[afac_Name] then
		return
	end

	-- Cooldown temporel
	if AFAC_lastRun[afac_Name] and (now - AFAC_lastRun[afac_Name]) < AFAC_COOLDOWN then
		return
	end

	-- On verrouille cet AFAC (SEULEMENT après avoir passé le cooldown)
	AFAC_isRunning[afac_Name] = true
	AFAC_lastRun[afac_Name] = now


	-- Met à jour le cache AFAC si nécessaire
	-- Pourquoi : éviter de rescanner la carte à chaque appel AFAC
	AFAC_UpdateGroundCache()
	

	local laser														--variable to hold the laser spot
	local flightGroup = Group.getByName(afac_Name)
	local coalitionId = flightGroup:getCoalition()
	local unitsAFAC = flightGroup:getUnits()
	local unitAFAC = unitsAFAC[1]

	if unitAFAC and unitAFAC:isExist() then

		coalitionId = unitAFAC:getCoalition()

		AFAC_available[afac_Name] = {
				["unitAFAC"] = unitAFAC,
				["sideNum"] = coalitionId,
			}

	else
		AFAC_available[afac_Name] = nil
		AFAC_isRunning[afac_Name] = false
		return
	end

	local afacPosVec3 = unitAFAC:getPoint()
	local afacAlt = afacPosVec3.y
	-- local terrainAlt = land.getHeight({x = afacPosVec3.x, y = afacPosVec3.z})
	-- local distVisibility = distanceVisibilite(afacAlt, terrainAlt)

	-- local unitGroundSelected_A = {}
	local unitGroundSelected_B = {}

	local ax = afacPosVec3.x
	local ay = afacPosVec3.z
	local range = AFAC_MaxRange
	local cellRadius = math.ceil(range / AFAC_GRID_SIZE)

	local cx = afacGetCell(ax)
	local cy = afacGetCell(ay)

	local range2 = range * range
	local best = {}
	local bestCount = 0
	local MAX_PRESELECT = 50   -- ne jamais dépasser


	for gx = cx - cellRadius, cx + cellRadius do
		local col = AFAC_groundGrid[gx]
		if col then
			for gy = cy - cellRadius, cy + cellRadius do
				local cell = col[gy]
				if cell then
					for ic = 1, #cell do
						local u = cell[ic]

						if u.side ~= coalitionId then

							local dx = u.x - ax
							local dy = u.y - ay
							local dist2 = dx*dx + dy*dy

							if dist2 < range2 then
								bestCount = bestCount + 1
								best[bestCount] = { u = u, d2 = dist2 }

								if bestCount > MAX_PRESELECT then
									-- on jette le plus loin
									local worst = 1
									for k = 2, bestCount do
										if best[k].d2 > best[worst].d2 then
											worst = k
										end
									end
									best[worst] = best[bestCount]
									bestCount = bestCount - 1
								end
							end
						end
					end
				end
			end
		end
	end

	for i = 1, bestCount do
		local u = best[i].u
		local obj = u.unit

		local unitPosVec3 = { x = u.x, y = u.alt, z = u.y }

		if land.isVisible(afacPosVec3, unitPosVec3) then
			local desc = obj:getDesc()
			if desc then
				local typeName = desc.typeName or ""
				if not string.find(typeName:lower(), "sandbag") then
					unitGroundSelected_B[#unitGroundSelected_B+1] = {
						unitGround = obj,
						unitTypeName = typeName,
						unitPosVec3 = unitPosVec3,
						desc = desc,
						distance = math.sqrt(best[i].d2),
						life = desc.life or 0,
						UnitId = obj:getID(),
						isStatic = (Object.getCategory(obj) == Object.Category.STATIC),
					}
				end
			end
		end
	end

	-- env.info("DCE_AFAC() DCE_INFO #unitGroundSelected_B " .. tostring(#unitGroundSelected_B))

	--**** choisi THE target ^^ ****
	local target = next(unitGroundSelected_B) and unitGroundSelected_B[next(unitGroundSelected_B)] or nil

	if not target then
		-- Libère le verrou si aucune cible trouvée
		AFAC_isRunning[afac_Name] = false
		return
	end

	-- set la partie FLAG du target pour suivre son etat et déclencher l'arret de l orbit et le passage au target suivant
	trigger.action.setUserFlag("targetDestroyed_Flag_"..target.UnitId, 0)
	AFAC_targetStatus[target.UnitId] = target

	local gpGid
	if AFAC_available[afac_Name] and AFAC_available[afac_Name]["gpGid"] then
		gpGid = AFAC_available[afac_Name]["gpGid"]
	end

	local targetPosVec3 = target.unitPosVec3

	if laserCode and laserCode ~= "nil" and laser == nil then
		-- env.info("DCE_AFAC () : J createLaser laserCode: "..tostring(arg_LaserCode))
		laser = Spot.createLaser(unitAFAC, nil, targetPosVec3, laserCode)	--start laser spot
	else
		trigger.action.smoke(targetPosVec3, SmokeColor_TargetDesignation)
		-- env.info("DCE_AFAC () K create smokeColor.Red ")

		AFAC_available[afac_Name]["smokeData"] = {
			time = timer.getTime(),
			targetPosVec3 = targetPosVec3,
			sideNum = coalitionId,
		}

	end

	local LLposNstring, LLposEstring = LLtool.LLstrings(targetPosVec3)
	local LLpos = ' N ' .. LLposNstring .. '   E ' .. LLposEstring
	target["LLpos"] = LLpos

	if gpGid then
		if laserCode and laserCode ~= "nil"  then
			trigger.action.outTextForGroup(gpGid,"AFAC createLaser laserCode: "..tostring(laserCode), 30, false)
		end

		if target.LLpos then
			trigger.action.outTextForGroup(gpGid,"AFAC Target Position: "..tostring(target.LLpos), 30, false)
		end
	end


	--************///////////////////////////////////////////////////////////////////////////////////////////////////////////////
	local ctr = flightGroup:getController() -- Récupère le contrôleur du GROUPE (sinon, l injectrion de task sur l unit leader fait planter DCS)
	local descAfac = unitAFAC:getDesc()


	if not AFAC_RouteCache[afac_Name] then
		local group = MissGroupByName[afac_Name]
		if group then
			AFAC_RouteCache[afac_Name] = extractStationPart(group.route.points) or {}
		end
	end

	local modFPlan = Deepcopy(AFAC_RouteCache[afac_Name])

    if not modFPlan then
		AFAC_isRunning[afac_Name] = false
		return
	end

	local targetDestroyed_Flag = "targetDestroyed_Flag_"..target.UnitId
	local current_time = timer.getTime()

	local new_way = {
		[1] = {
			['y'] = afacPosVec3.z,
			['x'] = afacPosVec3.x,
			['speed'] = descAfac.speedMax * 2/3,
			['action'] = 'Turning Point',
			['alt'] = afacPosVec3.y,

			['type'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['formation_template'] = '',
			['ETA_locked'] = true,
			["name"] = "AFAC_WPT1",
			['ETA'] = current_time + 1,
			['task'] = {
				['id'] = 'ComboTask',
				['params'] = {
					['tasks'] = {
						[1] =
						{
							["auto"] = true,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["name"] = "INTERDIRE emergency jettison: TRUE (Departure/Spawn)",
							["number"] = 1,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Option",
									["params"] =
									{
										["name"] = 15,
										["value"] = true,
									},
								},
							},
						},
						[2] =
						{
							["auto"] = true,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["name"] = "reaction to threats  avoidance of fire (Departure/Spawn)",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Option",
									["params"] =
									{
										["name"] = 1,
										["value"] = 2,
									},
								},
							},
						},
						-- [3] = 
						-- {
						-- 	["auto"] = true,
						-- 	["enabled"] = false,
						-- 	["id"] = "FAC",
						-- 	["number"] = 3,
						-- 	["params"] = 
						-- 	{
						-- 		["callname"] = 1,
						-- 		["datalink"] = true,
						-- 		-- ["designation"] = "Auto",
						-- 		["frequency"] = 267000000,
						-- 		["modulation"] = 0,
						-- 		["number"] = 4,
						-- 	},
						-- },
					},
				},
			},
		},
		[2] = {
			['alt'] = afacPosVec3.y,
			['type'] = 'Turning Point',
			['action'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['y'] = targetPosVec3.z ,
			['x'] = targetPosVec3.x ,
			['formation_template'] = '',
			['speed'] = descAfac.speedMax * 2/3,
			['ETA_locked'] = false,
			["name"] = "AFAC_WPT2",
			["task"] =
			{
				["id"] = "ComboTask",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "env.info(\"DCE_AFAC_Mission WPT2 C \")",
										["command"] = string.format("AFAC_DebugTick(%q, %q)", tostring(afac_Name), tostring(targetDestroyed_Flag)), -- %q : nom protege

									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
						[2] =
						{
							["number"] = 2,
							["auto"] = false,
							["id"] = "ControlledTask",
							["name"] = "orbit Ancre marqueur 222 est on",
							["enabled"] = true,
							["params"] =
							{
								-- ["task"] =
								-- {
								-- 	["id"] = "Orbit",
								-- 	["params"] =
								-- 	{
								-- 		["altitude"] = afacPos.y,
								-- 		["pattern"] = "Circle",
								-- 		["speed"] = descAfac.speedMax * 2/3,
								-- 		["speedEdited"] = true,
								-- 	}, -- end of ["params"]
								-- }, -- end of ["task"]
								-- ["stopCondition"] =
								-- {
								-- 	["duration"] = 300,
								-- }, -- end of ["stopCondition"]

								["task"] =
								{
									["id"] = "Orbit",
									["params"] =
									{
										["altitude"] = afacPosVec3.y,
										["pattern"] = "Anchored",
										["hotLegDir"] = 2.6354471705114,
										["speed"] = descAfac.speedMax * 2/3,
										["legLength"] = 5550,
										["clockWise"] = true,
										["width"] = 1850,
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["userFlag"] = targetDestroyed_Flag,
									["userFlagValue"] = true,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[3] =
						{
							["number"] = 3,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT2 D \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
					},
				},
			},

			['ETA'] = current_time + 60,
		},
		[3] = {
			['alt'] = afacPosVec3.y,
			['type'] = 'Turning Point',
			['action'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['y'] = tonumber(refY) ,
			['x'] = tonumber(refX) ,
			['formation_template'] = '',
			['speed'] = descAfac.speedMax * 2/3,
			['ETA_locked'] = false,
			['ETA'] = current_time + 300,
			["name"] = "AFAC_WPT3",
			["task"] =
			{
				["id"] = "ComboTask",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Ea getUserFlag \"..trigger.misc.getUserFlag( "..targetDestroyed_Flag.. ")\")",
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Ea getUserFlag \" .. trigger.misc.getUserFlag(\""..targetDestroyed_Flag.. "\"))",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]




						[2] =
						{
							["number"] = 2,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Eb \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
						[3] =
						{
							["auto"] = false,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										--afacFlightName, refX, refY
										["command"] = string.format("CustomDesignationAFAC(%q, %q, %q, 'nil')", tostring(afac_Name), tostring(refX), tostring(refY)), -- %q : nom protege
									},
								},
							},
						},
						[4] =
						{
							["number"] = 4,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 F \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
					},
				},
			},

		},

	}

	local newRoute = {} -- Nouvelle table

	-- Ajouter les éléments de new_way en premier
	for j = 1, #new_way do
		newRoute[j] = new_way[j]
	end

	-- ajoute les anciens wpt aux nouveau
	local startIndex = #new_way +1
	for _, v in ipairs(modFPlan) do
		newRoute[startIndex] = v
		startIndex = startIndex + 1
	end


	-- recalcul les ETA
	local i = 1
	while newRoute[i] do

		if i >= 5 then  -- Arrêter la boucle après le 3ème enregistrement
			break
		end

		if i >= 2 then
			local deltaTime = newRoute[i]["ETA"] - newRoute[i-1]["ETA"]
			local deltaDist = GetDistance(
				{x = newRoute[i].x, y = newRoute[i].y },
				{x = newRoute[i-1].x, y = newRoute[i-1].y }
			)

			local eta_Minimum
			if deltaDist and descAfac.speedMax then
				eta_Minimum = deltaDist / (descAfac.speedMax * 2/3)
			else
				-- Sortir uniquement de la boucle, mais pas de la fonction
				env.info("DCE_AFAC () passe O6 DCE_ERROR BREAK ")
				break
			end

			if eta_Minimum and deltaTime < eta_Minimum then
				newRoute[i]["ETA"] = newRoute[i-1]["ETA"] + eta_Minimum + 300
			end
		end

		i = i + 1
	end


	local newMission = {
			id = 'Mission',
			params = {
				airborne = true,
				route = {
					points = newRoute
				},
			}
		}

	-- if campL.debug then
	-- 	local logStr = "afac = " .. TableSerialization(newMission, 0)
	-- 	local flightNameClean = afac_Name:gsub('[%p%c%s]', '_')
	-- 	local logFile = io.open(PathDCE.."Debug\\"..flightNameClean.."_AFAC_"..current_time..".lua", "w")
	-- 	if logFile then
	-- 		logFile:write(logStr)
	-- 		logFile:close()
	-- 	else
	-- 		env.info("DCE_AFAC : Failed to open log file for writing.")
	-- 	end
	-- end

	ctr:resetTask() 			-- Efface les tâches existantes
	ctr:setTask(newMission)

	-- LastInjectAFAC[afac_Name] = timer.getTime() 	--update last injection time

	-- Libère l'AFAC pour la prochaine désignation
	AFAC_isRunning[afac_Name] = false

end
