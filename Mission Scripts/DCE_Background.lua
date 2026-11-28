-- DCE_Background
-- Sous-systèmes qui tournent en tâche de fond, auto-démarrés via timer.scheduleFunction
-- (aucun n'est appelé depuis un menu radio ni depuis un autre fichier Mission Scripts) :
-- évitement de zones SAM (hotSpotSAM/chooseBestHotspot/avoidArea/airRetreat), EWR vocal
-- (EWR_speaking/EWR_magic), monitoring joueur (MonitorPlayerAircraftActivity/EventHandler2),
-- surveillance du pont porte-avions (CarrierDeckMonitor) et dashboard de perf (showPerformance).
-- Doit être chargé après DCE_Util_Common.lua (dont ces fonctions dépendent) et après
-- AddCommandRadioF10.lua (dont il reprend la suite logique).
-------------------------------------------------------------------------------------------------------
-- Extrait de AddCommandRadioF10.lua le 19/09/2026 (Chantier B2 - réorganisation DCE InGame) :
-- code repris tel quel, aucune logique modifiée.
-------------------------------------------------------------------------------------------------------

local flightPlanTimer = {}

local function hotSpotSAM()
    if not campL.groundthreats then return end

    DCE_hotspotGrid = {}

    for sideName, antiAirCover in pairs(campL.groundthreats) do
        DCE_hotspotGrid[sideName] = {}

        for _, cover in ipairs(antiAirCover) do
            if cover.class == "SAM" then
                local cx = math.floor(cover.x / DCE_hotspotCellSize)
                local cy = math.floor(cover.y / DCE_hotspotCellSize)
                local key = cx .. ":" .. cy

                local cell = DCE_hotspotGrid[sideName][key]
                if not cell then
                    cell = { sumX = 0, sumY = 0, count = 0 }
                    DCE_hotspotGrid[sideName][key] = cell
                end

                cell.sumX = cell.sumX + cover.x
                cell.sumY = cell.sumY + cover.y
                cell.count = cell.count + 1
            end
        end
    end
end




local function chooseBestHotspot(pos, sideName)
    local grid = DCE_hotspotGrid[sideName]
    if not grid then return nil end

    local cx = math.floor(pos.x / DCE_hotspotCellSize)
    local cy = math.floor(pos.y / DCE_hotspotCellSize)

    local best = nil
    local bestDist = math.huge

    for dx = -1, 1 do
        for dy = -1, 1 do
            local key = (cx + dx) .. ":" .. (cy + dy)
            local cell = grid[key]

            if cell and cell.count > 0 then
                local hx = cell.sumX / cell.count
                local hy = cell.sumY / cell.count

                local d = calculateDistance(pos.x, pos.y, hx, hy)
                if d < bestDist then
                    bestDist = d
                    best = { x = hx, y = hy }
                end
            end
        end
    end

    return best
end


-- surveillance des avions bloqués sur porte-avions
-- pourquoi : éviter blocages deck crew ou taxi bug



CarrierDeckMonitor = {}

CarrierDeckMonitor.watch = {}

CarrierDeckMonitor.minRelSpeed = 0.5
CarrierDeckMonitor.slowSpeed = 0.3
CarrierDeckMonitor.maxIdleTime = 240
CarrierDeckMonitor.maxSlowTime = 240
CarrierDeckMonitor.checkInterval = 5

function getCarrierUnderUnit(unit)

    local p = unit:getPoint()

    for _,cv in ipairs(DCE_carriers) do

        local carrier = Unit.getByName(cv.name)

        if carrier and carrier:isExist() then

            local cp = carrier:getPoint()

            local dx = p.x - cp.x
            local dz = p.z - cp.z

            local dist = math.sqrt(dx*dx + dz*dz)

            if dist < 150 then
                return carrier
            end

        end

    end

    return nil
end

-- vitesse relative avion / carrier
function CarrierDeckMonitor.getRelativeSpeed(unit, carrier)

    local v1 = unit:getVelocity()
    local v2 = carrier:getVelocity()

    local dx = v1.x - v2.x
    local dy = v1.y - v2.y
    local dz = v1.z - v2.z

	local result = math.sqrt(dx*dx + dy*dy + dz*dz)

	env.info("DCE_CarrierDeckMonitor.getRelativeSpeed() "..unit:getName().." carrier="..carrier:getName().." relSpeed="..string.format("%.2f", result))

    return result

end


-- vérification
function CarrierDeckMonitor.check()

    for name,data in pairs(CarrierDeckMonitor.watch) do

        if data.unit:isExist() and data.carrier:isExist() then

            local relSpeed = CarrierDeckMonitor.getRelativeSpeed(data.unit, data.carrier)

			-- détection début roulage
			if not data.taxiStarted then

				if relSpeed > CarrierDeckMonitor.minRelSpeed then
					data.taxiStarted = true
					env.info("CarrierDeckMonitor taxi started "..name)
				end

				-- tant que l'avion ne roule pas, on ne surveille rien
				-- on passe simplement à l'unité suivante
			else

				env.info("DCE_CarrierDeckMonitor.check() A "..name.." relSpeed="..string.format("%.2f", relSpeed).." idle="..data.idle.." slow="..data.slow)

				if relSpeed < CarrierDeckMonitor.minRelSpeed then
					data.idle = data.idle + CarrierDeckMonitor.checkInterval
				else
					data.idle = 0
				end


				if relSpeed < CarrierDeckMonitor.slowSpeed then
					data.slow = data.slow + CarrierDeckMonitor.checkInterval
				else
					data.slow = 0
				end

				env.info("DCE_CarrierDeckMonitor.check() B "..name.." relSpeed="..string.format("%.2f", relSpeed).." idle="..data.idle.." slow="..data.slow)
				
				if data.idle > CarrierDeckMonitor.maxIdleTime or data.slow > CarrierDeckMonitor.maxSlowTime then
					env.info("DCE_CarrierDeckMonitor.check() C "..name.." relSpeed="..string.format("%.2f", relSpeed).." idle="..data.idle.." slow="..data.slow.." => BLOCKED")
					
					local unit = data.unit

					if unit and unit:isExist() then

						local uName = unit:getName()

						trigger.action.outText(
							"Carrier ops: aircraft "..uName.." removed (deck blockage)",
							10
						)

						env.info("CarrierDeckMonitor removed blocked aircraft "..uName)

						unit:destroy()

					end

					-- CarrierDeckMonitor.watch[name] = nil
					CarrierDeckMonitor.watch[data.unit:getName()] = nil

				end
			end

        else
            -- CarrierDeckMonitor.watch[name] = nil
			CarrierDeckMonitor.watch[data.unit:getName()] = nil
        end

    end


    timer.scheduleFunction(
        CarrierDeckMonitor.check,
        nil,
        timer.getTime() + CarrierDeckMonitor.checkInterval
    )

end



CarrierDeckMonitor.handler = {}

function CarrierDeckMonitor.handler:onEvent(event)

    if not event.initiator then return end

    local unit = event.initiator

	-- moteur démarré
	if event.id == world.event.S_EVENT_ENGINE_STARTUP then

		if not unit:getDesc() then return end

   		 if unit:getDesc().category ~= Unit.Category.AIRPLANE then return end

		local carrier = getCarrierUnderUnit(unit)

		if carrier then

			CarrierDeckMonitor.watch[unit:getName()] = {
				unit = unit,
				carrier = carrier,
				idle = 0,
				slow = 0,
				taxiStarted = false
			}

			env.info("CarrierDeckMonitor: watching "..unit:getName())

		end

	end


    -- décollage
    if event.id == world.event.S_EVENT_TAKEOFF then

        CarrierDeckMonitor.watch[unit:getName()] = nil

    end

end


world.addEventHandler(CarrierDeckMonitor.handler)

CarrierDeckMonitor.check()


local function getGroupReferencePoint(gp)
	local units = gp:getUnits()
	if not units then return nil end

	local sx, sy, count = 0, 0, 0

	for _, u in ipairs(units) do
		if u and u:isActive() and u:inAir() then
			local p = u:getPoint()
			sx = sx + p.x
			sy = sy + p.z
			count = count + 1
		end
	end

	if count == 0 then return nil end
	return { x = sx / count, y = sy / count }
end


-- interdit aux CAP et Intercepteur d'entrer dans une zone SAM connu
local function avoidArea()
	
	local debug_avoidArea = false

    if not campL.groundthreats then
		if not AnnonceOneOunce["avoidArea"] then
			env.info("ACRF10_avoidArea DCE_ERROR RETURN no camp.groundthreats")
			AnnonceOneOunce["avoidArea"] = true
		end
        return
	end

	local current_time = timer.getTime()

	for _, sideNum in ipairs({coalition.side.BLUE, coalition.side.RED}) do

		local groups = coalition.getGroups(sideNum, Group.Category.AIRPLANE)

		for _, gp in pairs(groups) do
			local gpName = Group.getName(gp)
			local gpGid = Group.getID(gp)
			local nowTime = timer.getTime()

			local passTimer = true
			if (flightPlanTimer[gpGid] and nowTime < flightPlanTimer[gpGid] + 30) then
				passTimer = false
				-- env.info("ACRF10_avoidArea A "..tostring(gpName).." "..tostring(passTimer))
			end

			if (string.find(gpName,"CAP") or string.find(gpName,"Intercept")) and passTimer then
				-- local wingman = gp:getUnits()
				-- for wingmanN, unitObj in ipairs(wingman) do
				-- 	if unitObj and unitObj:isActive() and unitObj:inAir() then

				-- 		local ctr
				-- 		if wingmanN == 1 then												--for leader
				-- 			ctr = gp:getController()							--get controller of group
				-- 		else														--for wingmen
				-- 			ctr = wingman[wingmanN]:getController()						--get controller of individual aircraft in flight
				-- 			ctr:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
				-- 		end

				-- 		local eni_side_name = DCS_ENI_Side[CoalitionIdToName[sideNum]]

				-- 		for threatN, threat in pairs(campL.groundthreats[eni_side_name]) do
				-- 			if threat and threat.class and threat.class == "SAM"  then

				-- 				local currentPointVec3 = unitObj:getPoint()
				-- 				local currentPointXY = {
				-- 					x = currentPointVec3.x,
				-- 					y = currentPointVec3.z,
				-- 					z = currentPointVec3.y,
				-- 						}
						
				-- 				local distance = math.sqrt(math.pow(threat.x - currentPointXY.x, 2) + math.pow(threat.y - currentPointXY.y, 2))

				-- 				-- if debug_avoidArea or (distance and distance <= threat.range) then
				-- 				if debug_avoidArea or (distance and distance <= ((2 / 3) * threat.range)) then

				local groupPoint = getGroupReferencePoint(gp)
				if groupPoint then

                    
					local currentPointXY = {
						x = groupPoint.x,
						y = groupPoint.y,
						z = 0,
							}
					
					local eni_side_name = DCS_ENI_Side[CoalitionIdToName[sideNum]]
                    local threatHit = nil
					-- local threat = nil

					for _, threatData in pairs(campL.groundthreats[eni_side_name]) do
						
						if threatData and threatData.class == "SAM" then
							local dx = threatData.x - groupPoint.x
							local dy = threatData.y - groupPoint.y
							local dist = math.sqrt(dx * dx + dy * dy)

							if dist <= ((2 / 3) * threatData.range) then
								threatHit = threatData
								-- threat = threatData
								break
							end
						end
					end

					if threatHit then
						--ajoute ici les variables vraiment utile
						-- local unitName = unitObj:getName()
						-- local callSign = unitObj:getCallsign()
						-- local description = unitObj:getDesc()
						local speedMax = 300
						local speedCruise = 300
						local altiCruise = 7600
                        local ctr = gp:getController() --get controller of group
						
						-- if description then
						-- 	if description.speedMax then
						-- 		speedMax = description.speedMax
						-- 	end
						-- 	if description.speedMax0 then
						-- 		speedCruise = description.speedMax0 / 2
						-- 	end
						-- 	if description.Hmax then
						-- 		altiCruise = description.Hmax / 3
						-- 	end
						-- end
						
						env.info( "ACRF10_avoidArea I4_______  ")

						local foundGroup = false
						local breaktab = false
						-- local cap_group = {
						-- 	name = "",
						-- 	from = 0,
						-- 	to = 0,
						-- 	task = {},
						-- 	base = {
						-- 		x = 0,
						-- 		y = 0 ,
						-- 	},
						-- 	orbitCAP = {
						-- 		x = 0,
						-- 		y = 0 ,
						-- 		altitude = 0,
						-- 		speed = 0,
						-- 	},
						-- 	sation1 = {},
						-- 	sation2 = {},
						-- }
						
						
						local cap_group = DCE_groupRouteCache[gpGid]
                        if not cap_group then
                            env.info("DCE_Bug avoidArea: no cache for " .. gpName)
                            break
                        end
						

                        if cap_group.to ~= 0 then
							local switchtask = {
									id = "SwitchWaypoint",
										params = {
											goToWaypointIndex = cap_group.to,
											fromWaypointIndex = cap_group.from
									}
								}

							ctr:resetTask()
							ctr:setCommand(switchtask)
						end

						local pointOfCoverage = chooseBestHotspot(currentPointXY, CoalitionIdToName[sideNum])
						local altCircle = altiCruise + (math.random(1,10) * 10)
						local timeCircle = current_time

						if cap_group.orbitCAP.altitude ~= 0 then
							altiCruise = cap_group.orbitCAP.altitude
						elseif altiCruise < currentPointXY.z then
							altiCruise = currentPointXY.z
						end

						if cap_group.orbitCAP.speed ~= 0 then
							speedCruise = cap_group.orbitCAP.speed
						end

                        if cap_group.orbitCAP.altitude ~= 0 then
                            altCircle = cap_group.orbitCAP.altitude
                            timeCircle = timeCircle + 150
                        else
                            --temps d orbit pour intercepteur
                            timeCircle = timeCircle + 900
                        end
						
						local threat = threatHit

						local flightPlan

						if pointOfCoverage then

							-- env.info( "ACRF10_avoidArea K1_______ currentPointXY.y: "..tostring(currentPointXY.y).." threat.y "..tostring(threat.y))

							local oppositePoint_x, oppositePoint_y = getOppositePointOnCircle(currentPointXY, threat)

							flightPlan = {
								id = 'Mission',
								params = {
									route = {
										points = {
											{
												x = currentPointXY.x,
												y = currentPointXY.y,
												speed = speedMax,
												speed_locked = true,
												ETA_locked = false,
												alt = altiCruise,
												action = "Turning Point",
												type = "Turning Point",
												name = "Found pointOfCoverage"
											},
											{
												x = oppositePoint_x,
												y = oppositePoint_y,
												speed = speedCruise,
												alt = altiCruise,
												speed_locked = true,
												ETA_locked = false,
												action = "Turning Point",
												type = "Turning Point"
											},
											--point à mi chemin entre le point 2 et 4
											{
												x = pointOfCoverage.x ,
												y = pointOfCoverage.y ,
												speed = speedCruise,
												alt = altiCruise,
												speed_locked = true,
												ETA_locked = false,
												action = "Turning Point",
												type = "Turning Point",
												['task'] = {
													['id'] = 'ComboTask',
													['params'] = {
														['tasks'] = {
															[1] =
															{
																["enabled"] = true,
																["name"] = "Interdiction combat AA",
																["id"] = "WrappedAction",
																["auto"] = false,
																["number"] = 1,
																["params"] =
																{
																	["action"] =
																	{
																		["id"] = "Option",
																		["params"] =
																		{
																			["name"] = 14,
																			["value"] = false,
																		}, -- end of ["params"]
																	}, -- end of ["action"]
																}, -- end of ["params"]
															}, -- end of [2]
															[2] =
															{
																["number"] = 2,
																["auto"] = false,
																["id"] = "WrappedAction",
																["name"] = "regleEngagement: feu a volonté",
																["enabled"] = true,
																["params"] =
																{
																	["action"] =
																	{
																		["id"] = "Option",
																		["params"] =
																		{
																			["value"] = 0,
																			["name"] = 0,
																		}, -- end of ["params"]
																	}, -- end of ["action"]
																}, -- end of ["params"]
															}, -- end of [1]
															[3] =
															{
																["enabled"] = true,
																["auto"] = false,
																["id"] = "WrappedAction",
																["name"] = "interdire la pc",
																["number"] = 3,
																["params"] =
																{
																	["action"] =
																	{
																		["id"] = "Option",
																		["params"] =
																		{
																			["value"] = false,
																			["name"] = 16,
																		}, -- end of ["params"]
																	}, -- end of ["action"]
																}, -- end of ["params"]
															}, -- end of [2]
															[4] = {
																['enabled'] = true,
																['auto'] = false,
																['id'] = 'ControlledTask',
																['number'] = 4,
																['params'] = {
																	['task'] = {
																		['id'] = 'EngageTargetsInZone',
																		['params'] = {
																			['targetTypes'] = {
																				[1] = 'Air',
																				[2] = 'Cruise missiles',
																			},
																			['value'] = 'Air;Cruise missiles;',
																			['priority'] = 0,
																			x = pointOfCoverage.x ,
																			y = pointOfCoverage.y ,
																			['zoneRadius'] = 50000,
																		},
																	},
																},
															},
															[5] = {
																['enabled'] = true,
																['auto'] = false,
																['id'] = 'ControlledTask',
																['number'] = 5,
																['params'] = {
																	['task'] = {
																		['id'] = 'Orbit',
																		['params'] = {
																			['altitude'] = altCircle,
																			['pattern'] = 'Race-Track',
																			['speed'] = speedCruise,
																		},
																	},
																	['stopCondition'] = {
																		['time'] = timeCircle,
																	},

																},
															},


														},
													},
												},

											},

											{
												x = cap_group.base.x,
												y = cap_group.base.y,
												speed = speedCruise,
												action = "Landing",
												type = "Land"
											}
										}
									}
								}
							}

							-- env.info( "ACRF10_avoidArea K2_______ #CAP_group.sation1: "..tostring(#CAP_group.sation1))
							if cap_group.sation1 ~= nil and cap_group.sation2 ~= nil and cap_group.orbitCAP.altitude ~= 0 then

								local numPoints = #flightPlan.params.route.points
								local indexForStation1 = numPoints
								local indexForStation2 = numPoints +1 -- Station2 viendra après Station1

								-- Insérer station1 et station2 à des indices fixes
								table.insert(flightPlan.params.route.points, indexForStation1, cap_group.sation1)
								table.insert(flightPlan.params.route.points, indexForStation2, cap_group.sation2)

							end

						else --if NOT pointOfCoverage then

							-- local position = unitObj:getPosition()
							
							env.info( "ACRF10_avoidArea L_______ currentPointXY.y: "..tostring(currentPointXY.y).." threat.y "..tostring(threat.y))

							local oppositePoint_x, oppositePoint_y = getOppositePointOnCircle(currentPointXY, threat)

							flightPlan = {
								id = 'Mission',
								params = {
									route = {
										points = {
											{
												x = currentPointXY.x,
												y = currentPointXY.y,
												speed = speedMax,
												speed_locked = true,
												alt = altiCruise,
												ETA_locked = false,
												action = "Turning Point",
												type = "Turning Point",
												name = "NOFound pointOfCoverage"
											},
											{
												x = oppositePoint_x,
												y = oppositePoint_y,
												speed = speedCruise,
												alt = altiCruise,
												speed_locked = true,
												ETA_locked = false,
												action = "Turning Point",
												type = "Turning Point"
											},
											--point à mi chemin entre le point 2 et 4
											{
												x = (oppositePoint_x + cap_group.base.x ) / 2,
												y = (oppositePoint_y + cap_group.base.y ) / 2,
												speed = speedCruise,
												alt = altiCruise,
												speed_locked = true,
												ETA_locked = false,
												action = "Turning Point",
												type = "Turning Point",
												-- cntrl:setOption(AI.Option.Air.id.PROHIBIT_AA, false)
											},
											{
												x = cap_group.base.x,
												y = cap_group.base.y,
												speed = speedCruise,
												action = "Landing",
												type = "Land"
											}
										}
									}
								}
							}

						end

                        if not foundGroup then
							-- env.info( "ACRF10_avoidArea Z        NO foundGroup "..tostring(unitName).." "..callSign )
							env.info( "DCE_Bug ACRF10_avoidArea Z        NO foundGroup ")
						end

						if flightPlan then
							ctr:resetTask()
							-- ctr:setOption(AI.Option.Air.id.REACTION_ON_THREAT, AI.Option.Air.val.EVADE_FIRE)
							ctr:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2)
							ctr:setOption(AI.Option.Air.id.PROHIBIT_AA, true) -- Désactiver l'engagement A/A
							ctr:setTask(flightPlan)
							flightPlanTimer[gpGid] = nowTime
							-- _affiche(flightPlanTimer, "ACRF10_avoidArea Z2 flightPlanTimer")
						end

                        if campL.debug then
							
							local timeSearchEngage = timer.getTime() + 5
							local logStr = "flightPlan = " .. TableSerialization(flightPlan, 0)
							local flightNameClean = gpName:gsub('[%p%c%s]', '_')
							local logFile = io.open(PathDCE.."Debug\\"..flightNameClean.."_"..timeSearchEngage.."_avoidArea.lua", "w")

                            env.info("DCE_avoidArea: NewFlightPlan to " .. tostring(flightNameClean))
							
							if logFile then
								logFile:write(logStr)
								logFile:close()
							else
								env.info("DCE_ERROR DCE_avoidArea: Failed to open log file for writing.")
							end

							-- env.info("DCE_avoidArea ZZZ " .. tostring(unitName))
						end

						break -- il est entre dans une zone interdite, on l evacue et on s arrete là
					end
				end
			end
		end
		-- 		end
		-- 	end
		-- end
	end


	local groups = coalition.getGroups(coalition.side.BLUE, Group.Category.AIRPLANE)


	return timer.getTime() + 5
end

--[[ ===================================================================================
ANCIENNE VERSION (avant extension AWACS→Tankers/Transports, deux camps, GCI, 27/09/2026)
conservée ici pour référence / retour en arrière si besoin, ne pas supprimer.

-- modification M32	E-2C automatic retreat
local function airRetreat()

	local current_time = timer.getTime()

	local groups = coalition.getGroups(coalition.side.BLUE, Group.Category.AIRPLANE)

	for i, gp in pairs(groups) do

		local gpName = Group.getName(gp)

		if string.find(gpName,"AWACS") then
			local units = gp:getUnits()
			local unit = units[1]

            if unit and unit:isActive() and unit:inAir() then
                local isAwacsCarrier = nil
				if unit:getTypeName() == "E-2C" then
					isAwacsCarrier = true
				end
				local awacsVec3 = unit:getPoint()
				local gpGid = Group.getID(gp)
				if not RetreatTimeGp then RetreatTimeGp = {} end
				if not RetreatTimeGp[gpGid] then RetreatTimeGp[gpGid] = {} end
				if not RetreatTimeGp[gpGid].rTime then RetreatTimeGp[gpGid].rTime = 0  end

				if unit and current_time > RetreatTimeGp[gpGid].rTime then
					local ctr = unit:getGroup():getController()
					local ctrGroup = gp:getController()
					local targets = ctr:getDetectedTargets()
					for t = 1, #targets do
						if targets[t].object and current_time > RetreatTimeGp[gpGid].rTime then
							local objCat = Object.getCategory(targets[t].object)
							if objCat == Object.Category.UNIT then
								local desc = targets[t].object:getDesc()
								local descAwacs = unit:getDesc()

								if desc.category == Unit.Category.AIRPLANE and (desc.attributes["Battle airplanes"] or desc.attributes.Fighters)  then
									local targetVec3 = targets[t].object:getPoint()
									local distance = math.sqrt(math.pow(awacsVec3.x - targetVec3.x, 2) + math.pow(awacsVec3.z - targetVec3.z, 2))

									if distance < 100000 then
										local callsign = unit:getCallsign()
										trigger.action.outText(callsign.." Retreat to the aircraft carrier",10)
										RetreatTimeGp[gpGid].rTime = current_time + 300
										-- (... logique porte-avions / repli / re-injection tâches AWACS+EPLRS ...)
									end
								end
							end
						end
					end
				end
            end
		end
	end
	
	return timer.getTime() + 31
end
=================================================================================== ]]

-- modification M32	E-2C automatic retreat -- étendu 27/09/2026 : AWACS/Tankers/Transports non armés,
-- deux camps, détection via Target_tracks (GCI) plutôt que le capteur propre de l'unité,
-- repli CV > zone SAM amie > direction base, annonce joueurs + reprise du poste d'origine pour les tankers

if not RetreatTimeGp then RetreatTimeGp = {} end
RetreatSavedPoint = RetreatSavedPoint or
{}                                          -- NOUVEAU : sauvegarde position+task du point de patrouille écrasé, pour restauration après repli
-- ré-injecte la position/task d'origine du point de patrouille, une fois le repli terminé
-- pourquoi : sans ça, l'appareil continue vers le waypoint suivant de sa route (souvent le retour base)
-- au lieu de reprendre son poste (orbite, TACAN, rôle Tanker/AWACS)
local function restoreRetreatPatrolPoint(arg)
	local gpGid, gpName = arg[1], arg[2]

	local savedPt = RetreatSavedPoint[gpGid]
	if not savedPt then return end

	local gp = Group.getByName(gpName)
	if not gp or not gp:isExist() then
		RetreatSavedPoint[gpGid] = nil
		return
	end

	local units = gp:getUnits()
	local unit = units[1]
	if not unit or not unit:isExist() then
		RetreatSavedPoint[gpGid] = nil
		return
	end

	local curVec3 = unit:getPoint()

	local resumeRoute = {
		{
			x = curVec3.x,
			y = curVec3.z,
			alt = curVec3.y,
			type = "Turning Point",
			action = "Turning Point",
			alt_type = "BARO",
			speed_locked = true,
			ETA_locked = true,
			speed = savedPt.speed or 200,
			formation_template = "",
		},
		{
			x = savedPt.x,
			y = savedPt.y,
			alt = savedPt.alt,
			alt_type = savedPt.alt_type or "BARO",
			type = "Turning Point",
			action = "Turning Point",
			speed_locked = true,
			ETA_locked = false,
			speed = savedPt.speed or 200,
			formation_template = "",
			task = savedPt.task,
		},
	}

	local ctr = gp:getController()
	Controller.setTask(ctr, { id = "Mission", params = { route = { points = resumeRoute } } })

	RetreatSavedPoint[gpGid] = nil
	env.info("ACRF10 DCE airRetreat: " .. gpName .. " reprise de son poste d'origine")
end

-- effectue réellement l'injection de la route de repli (appelée immédiatement ou après le délai joueur)
local function executeAirRetreat(arg)
	local gpGid, gpName, retreat_x, retreat_y, acVec3, isAwacsRole, rTime = arg[1], arg[2], arg[3], arg[4], arg[5],
		arg[6], arg[7]

	local gp = Group.getByName(gpName)
	if not gp or not gp:isExist() then return end
	local ctrGroup = gp:getController()

	local descAc = getCachedDesc(gp:getUnits()[1])

	if not MissGroupByName[gpName] or not MissGroupByName[gpName].route then return end
	local retreatRoute = MissGroupByName[gpName].route
	.points                                                -- même mécanisme qu'avant : on garde la suite de la route intacte

	-- sauvegarde du point de patrouille d'origine (position + task) avant de l'écraser, pour restauration plus tard
	if not RetreatSavedPoint[gpGid] and retreatRoute[1] then
		RetreatSavedPoint[gpGid] = Deepcopy({
			x = retreatRoute[1].x,
			y = retreatRoute[1].y,
			alt = retreatRoute[1].alt,
			alt_type = retreatRoute[1].alt_type,
			speed = retreatRoute[1].speed,
			task = retreatRoute[1].task,
		})
	end

	local firstWPT = {
		['alt'] = acVec3.y,
		['type'] = 'Turning Point',
		['action'] = 'Turning Point',
		['alt_type'] = 'BARO',
		['speed_locked'] = true,
		['y'] = acVec3.z,
		['x'] = acVec3.x,
		['formation_template'] = '',
		['speed'] = descAc.speedMax,
		['ETA_locked'] = true,
		['task'] = { ['id'] = 'ComboTask', ['params'] = { ['tasks'] = {} } },
		['ETA'] = 0,
	}

	table.insert(retreatRoute, 1, firstWPT)

	retreatRoute[2].x = retreat_x
	retreatRoute[2].y = retreat_y
	retreatRoute[2].alt = acVec3.y
	retreatRoute[2].speed_locked = true
	retreatRoute[2].ETA_locked = false
	retreatRoute[2].speed = descAc.speedMax
	retreatRoute[2].ETA = rTime

	local idTasks = #retreatRoute[2].task.params.tasks
	local orbitRetreat = {
		['enabled'] = true,
		['auto'] = false,
		['id'] = 'ControlledTask',
		['number'] = idTasks + 2,
		['params'] = {
			['task'] = {
				['id'] = 'Orbit',
				['params'] = { ['altitude'] = 7315.2, ['pattern'] = 'Circle', ['speed'] = 138.889 },
			},
			['stopCondition'] = { ['time'] = rTime },
		},
	}
	retreatRoute[2].task.params.tasks[idTasks + 1] = orbitRetreat

	-- ne garde une task de rôle active pendant la fuite QUE pour l'AWACS (le radar continue de tourner
	-- pendant le repli) ; un Tanker ne ravitaille pas en fuite, donc pas de réinsertion de sa task ici
	if isAwacsRole then
		local TaskAwacs = {
			['enabled'] = true,
			['auto'] = false,
			['id'] = 'ControlledTask',
			['number'] = 1,
			['params'] = { ['task'] = { ['id'] = 'AWACS', ['params'] = {} } },
		}
		table.insert(retreatRoute[2].task.params.tasks, 1, TaskAwacs)

		local TaskEPLRS = {
			['enabled'] = true,
			['auto'] = true,
			['id'] = 'WrappedAction',
			['number'] = 2,
			['params'] = { ['action'] = { ['id'] = 'EPLRS', ['params'] = { ['value'] = true, ['groupId'] = 1 } } },
		}
		table.insert(retreatRoute[2].task.params.tasks, 2, TaskEPLRS)
	end

	for j = 1, #retreatRoute[1].task.params.tasks do
		retreatRoute[1].task.params.tasks[j].number = j
	end

	local mission = { id = 'Mission', params = { route = { points = retreatRoute } } }
	Controller.setTask(ctrGroup, mission)

	-- programme la reprise du poste d'origine une fois l'orbite de repli terminée
	timer.scheduleFunction(restoreRetreatPatrolPoint, { gpGid, gpName }, rTime)
end

local function airRetreat()

	local current_time = timer.getTime()

	-- garde-fou fiabilité : sans GCI/Target_tracks, pas de détection fiable pour un appareil sans radar propre
	if not GCI or not GCI.EWR or not Target_tracks then
		if not AnnonceOneOunce["airRetreat"] then
			env.info("ACRF10_airRetreat DCE_ERROR RETURN no GCI/Target_tracks available")
			AnnonceOneOunce["airRetreat"] = true
		end
		return timer.getTime() + 31
	end

	for _, sideNum in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
		local sideName = CoalitionIdToName[sideNum]
		local eniSideName = DCS_ENI_Side[sideName]

		local groups = coalition.getGroups(sideNum, Group.Category.AIRPLANE)

		for i, gp in pairs(groups) do
			local units = gp:getUnits()
			local unit = units[1]

			if unit and unit:isActive() and unit:inAir() then
				-- sélection structurelle (liste blanche) : AWACS / Tankers / Transports, quel que soit le nom du groupe
				local desc = getCachedDesc(unit)
				local isUnarmedRole = desc and desc.attributes and
					(desc.attributes["AWACS"] or desc.attributes["Tankers"] or desc.attributes["Transports"])

				if isUnarmedRole then
					local gpName = Group.getName(gp)
					local gpGid = Group.getID(gp)
					local isAwacsRole = desc.attributes["AWACS"] or false
					local isTanker = desc.attributes["Tankers"] or false
					local isAwacsCarrier = (unit:getTypeName() == "E-2C")
					local acVec3 = unit:getPoint()

					if not RetreatTimeGp[gpGid] then RetreatTimeGp[gpGid] = {} end
					if not RetreatTimeGp[gpGid].rTime then RetreatTimeGp[gpGid].rTime = 0 end

					if current_time > RetreatTimeGp[gpGid].rTime then
						-- détection de la menace via Target_tracks (table GCI partagée), pas le capteur de l'unité :
						-- fiable même pour un appareil sans radar exploitable
						local threatFound, threatDist = nil, nil

						for target_name, target in pairs(Target_tracks[eniSideName]) do
							if target.number and target.number > 0 and target.time and target.time > current_time - 30 and target.pointVec3 then
								local dx = acVec3.x - target.pointVec3.x
								local dz = acVec3.z - target.pointVec3.z
								local dist = math.sqrt(dx * dx + dz * dz)
								if dist < 100000 and (not threatDist or dist < threatDist) then
									threatFound = target
									threatDist = dist
								end
							end
						end

						if threatFound then
							local callsign = unit:getCallsign()
							env.info("ACRF10 DCE airRetreat: " ..
								callsign .. " menace a " .. tostring(math.floor(threatDist or 0)) .. "m, repli")
							trigger.action.outText(callsign .. " Retreat", 10)

							RetreatTimeGp[gpGid].rTime = current_time + 300

							-- ===== calcul du point de repli : porte-avions ami > zone SAM amie > direction base =====
							local retreat_x, retreat_y = 0, 0
							local carrierDistance = 99999999

							if isAwacsCarrier and campL.Aircraft_Carriers then
								for sideCarrier, carriers in ipairs(campL.Aircraft_Carriers) do
									for group_n, carrier in ipairs(carriers) do
										local carrierGroup = Group.getByName(carrier.name)
										if carrierGroup then
											local carrierVec3 = carrier:getPoint()
											local carrierTestDist = math.sqrt(math.pow(carrierVec3.x - acVec3.x, 2) +
											math.pow(carrierVec3.z - acVec3.z, 2))
											if carrierTestDist < carrierDistance then
												retreat_x, retreat_y, carrierDistance = carrierVec3.x, carrierVec3.z,
													carrierTestDist
											end
										end
									end
								end
							elseif isAwacsCarrier then
								-- fallback scan direct, corrigé pour utiliser le camp réel de l'avion (plus "blue" en dur)
								for coalition_name, coal in pairs(env.mission.coalition) do
									if coalition_name == sideName then
										for country_n, ctry in ipairs(coal.country) do
											if ctry.ship then
												for group_n, group in ipairs(ctry.ship.group) do
													local groupCarrier = Group.getByName(group.name)
													if groupCarrier then
														local carrier = groupCarrier:getUnit(1)
														local Desc = carrier:getDesc()
														if Desc.attributes.AircraftCarrier or Desc.attributes["Aircraft Carriers"] then
															local carrierVec3 = carrier:getPoint()
															local carrierTestDist = math.sqrt(math.pow(
															carrierVec3.x - acVec3.x, 2) +
															math.pow(carrierVec3.z - acVec3.z, 2))
															if carrierTestDist < carrierDistance then
																retreat_x, retreat_y, carrierDistance = carrierVec3.x,
																	carrierVec3.z, carrierTestDist
															end
														end
													end
												end
											end
										end
									end
								end
							end

							if retreat_x == 0 then
								local hotspot = chooseBestHotspot({ x = acVec3.x, y = acVec3.z }, sideName)
								if hotspot then
									retreat_x, retreat_y = hotspot.x, hotspot.y
								end
							end

							if retreat_x == 0 and MissGroupByName[gpName] then
								local ownRoute = MissGroupByName[gpName].route.points
								local lastWpt = ownRoute[#ownRoute]
								local heading = GetHeading({ x = acVec3.x, z = acVec3.z },
									{ x = lastWpt.x, z = lastWpt.y })
								local offsetPt = GetOffsetPoint({ x = acVec3.x, y = acVec3.z }, heading, 70000)
								retreat_x, retreat_y = offsetPt.x, offsetPt.y
							end

							if retreat_x ~= 0 then
								-- ===== annonce joueurs (tankers uniquement) et délai avant la manœuvre =====
								local nearbyPlayer = false
								if isTanker then
									for _, coal in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
										local players = coalition.getPlayers(coal)
										for _, pUnit in ipairs(players) do
											if pUnit and pUnit:isExist() then
												local pVec3 = pUnit:getPoint()
												local dx = pVec3.x - acVec3.x
												local dz = pVec3.z - acVec3.z
												local pDist = math.sqrt(dx * dx + dz * dz)
												if pDist <= 100 then
													trigger.action.outTextForUnit(pUnit:getID(),
														"Ravitailleur menace : deconnectez-vous immediatement", 15)
													nearbyPlayer = true
												elseif pDist <= 5000 then
													trigger.action.outTextForUnit(pUnit:getID(),
														"Ravitailleur menace, repli imminent", 15)
													nearbyPlayer = true
												end
											end
										end
									end
								end

								local delay = nearbyPlayer and 10 or 0
								timer.scheduleFunction(executeAirRetreat,
									{ gpGid, gpName, retreat_x, retreat_y, acVec3, isAwacsRole, RetreatTimeGp[gpGid]
										.rTime },
									timer.getTime() + delay)
							end
						end
					end
				end
			end
		end
	end

	return timer.getTime() + 31
end


local function EWR_speaking(arg)
	local i = 6
	if arg[3] then
		i = arg[3]
	end
	local speakingTime = 30

	speakingTime = speakingTime - i*3

	trigger.action.outTextForUnit(arg[1], arg[2], speakingTime, false)

end


-- Fonction pour envoyer un texte transformé en audio via TTS
-- local function sendTTSMessage(freq, modulation, text)
-- local function sendTTSMessage(arg)

-- 	local freq, modulation, text = arg[1], arg[2],arg[3]

-- 	local duration = SRSAudio.transmitTTS( -- Utilise la fonction TTS de SRS
-- 		freq,        -- Fréquence en Hz
-- 		modulation,  -- "AM" ou "FM"
-- 		text         -- Texte à convertir en audio
-- 	)
-- 	if duration then
-- 		trigger.action.outText("DCE_sendTTSMessage : Message TTS diffusé sur " .. freq / 1000000 .. " MHz (durée: " .. duration .. " s)", 10)
-- 	else
-- 		trigger.action.outText("DCE_sendTTSMessage Erreur lors de la diffusion TTS. freq: "..tostring(freq), 10)
-- 		trigger.action.outText("DCE_sendTTSMessage Erreur lors de la diffusion TTS. modulation: "..tostring(modulation), 10)
-- 		trigger.action.outText("DCE_sendTTSMessage Erreur lors de la diffusion TTS. text: "..tostring(text), 10)
-- 	end
-- end


--////////////////////////////////////////////////////////////////////////////////////////////
-- EWR_magic - version AUDIT / TEST du 28/11/2026
-- Fusionne les détections de tous les capteurs d'un camp listés dans GCI.EWR (EWR, AWACS, navires, radars SAM)
-- et annonce à chaque joueur (ou IA de test) qui a activé l'EWR les menaces ennemies les plus proches.
--
-- Etape 2 (28/11/2026), changements visibles dans les annonces (repérés [ETAPE 2] dans le code) :
--   - aspect COLD réellement calculé (|angle| >= 135°) et ANNONCE ; DRAG = 110-135° ; plus d'angle NaN
--   - altitude arrondie au plus proche (avant : au millier inférieur en ft, supérieur en m), à 100 près si très bas
--   - regroupement : vrai écart de cap (tolérance 45°) ; les ailiers ne sont plus séparés selon l'ordre de lecture
--   - un auditeur ne lit que les pistes des capteurs de SON camp (mêmes ennemis annoncés, moins de calcul)
--   - radars d'un groupe reconnus par attributs DCS (SAM SR, SAM TR, EWR, AWACS) pour les logs SRC COMPO / VERITE
--   inchangé : limite de 3 annonces, cadence de 60 s, throttle de 15 s, textes des annonces
--
-- Etape 1 (28/11/2026) :
--   - fiabilité : gardes isExist / nil partout, xpcall autour du passage : la fonction est TOUJOURS relancée,
--     même après une erreur (avant : une seule erreur Lua arrêtait l'EWR pour toute la mission)
--   - un groupe radar listé sous plusieurs noms n'est interrogé qu'une fois par passage (même résultat, moins d'appels)
--   - code mort supprimé : branche "oldSoluce" et boucle des amis (bearingFriend), qui ne s'exécutaient jamais
--   - logs : toutes les lignes commencent par "DCE_EWRM" (filtrer le dcs.log sur ce mot)
--   - IA de test : une par camp, réglable ci-dessous, ses annonces vont UNIQUEMENT dans le log
--
-- Lecture des logs :
--   PASS        1 ligne par passage : sources, détections, pistes, groupes, auditeurs, annonces, durée
--   SRC         changement d'état d'une source (toujours) / état de chaque source à chaque passage (DEBUG)
--   SRC COMPO   composition du groupe source et état ON/OFF de chacun de ses radars (à chaque changement)
--   SRC NON-UNITE  objets détectés qui ne sont pas des unités (statiques, armes...) : catégorie, nombre, 3 types en exemple
--   PISTE       chaque piste retenue après détection (DEBUG)
--   GROUPE      chaque groupe après regroupement (DEBUG)
--   OPT         contenu de EWR_optionPlayer à chaque passage (DEBUG)
--   LST         1 ligne par auditeur servi (joueur ou IA) : contacts en portée, ennemis, annonces
--   ANN         chaque annonce (IA : toujours ; joueur : DEBUG), avec aspect, angle, distance, source
--   HORS        ennemis en portée mais non annoncés à cause de la limite de 3 (DEBUG)
--   AUDITEUR    apparition / disparition d'un auditeur entre deux passages (toujours)
--   IA TEST     changement d'état d'une IA de test : absente, inactive, au sol, en vol, morte (toujours)
--   ERROR       erreur Lua : étape en cours + message + traceback (toujours) ; la fonction est relancée
--   VERITE      comparaison avions ennemis réels / détectés / annoncés (section [VERITE], voir plus bas)
--////////////////////////////////////////////////////////////////////////////////////////////

-- ===================== REGLAGES DE TEST (à modifier ici) =====================
EWR_MAGIC_DEBUG = false -- true : log détaillé (source par source, piste par piste, annonce par annonce)
-- false : résumé par passage + changements d'état + erreurs + annonces des IA de test

EWR_MAGIC_TEST_AI = { -- une IA par camp qui "écoute" l'EWR comme un joueur ; ses annonces vont UNIQUEMENT dans le log
	blue = "", -- nom exact de l'UNITE (pas du groupe), ex : "Pack 6 - VF-101 - CAP 1-1"      (vide = désactivé)
	red  = "", -- nom exact de l'UNITE (pas du groupe), ex : "Pack 14 - 21 TFS - CAP 1-1"     (vide = désactivé)
}
-- =============================================================================

local EWRM_TAG = "DCE_EWRM "
local EWRM_CYCLE = 60          -- secondes entre deux passages (inchangé)
local EWRM_pass = 0            -- numéro du passage en cours
local EWRM_step = "chargement" -- étape en cours, écrite dans le log en cas d'erreur
local EWRM_srcState = {}       -- [nom source] = dernier état connu, pour ne logguer que les changements
local EWRM_aiState = {}        -- [nom IA test] = dernier état connu
local EWRM_listenerLast = {}   -- auditeurs servis au passage précédent : [nom] = camp
local EWRM_testAI = {}         -- [nom unité IA test] = camp configuré
local EWRM_compoState = {}     -- [nom source] = dernière composition/état radar loggé (log au changement)
local EWRM_notUnitState = {}   -- [nom source] = dernières catégories "non unité" loggées (log au changement)
local EWRM_radarByType = {}    -- cache : [typeName] = true/false, l'unité porte-t-elle un radar
EWRM_srcRadar = {}             -- [nom source] = { on, total, eye } : état radar du groupe au passage courant
-- (lu par la section [VERITE] ; inoffensif si elle est supprimée)

local function EWRM_log(txt)
	env.info(EWRM_TAG .. txt)
end

local function EWRM_dbg(txt)
	if EWR_MAGIC_DEBUG then
		env.info(EWRM_TAG .. txt)
	end
end

-- nombre -> texte arrondi, sans planter sur nil ni NaN
local function EWRM_fmt(n)
	if type(n) ~= "number" then return tostring(n) end
	if n ~= n then return "NaN" end
	return string.format("%.0f", n)
end

-- noms des catégories d'objets DCS, pour les logs
local EWRM_OBJ_CAT = { [1] = "unite", [2] = "arme", [3] = "statique", [4] = "base", [5] = "decor", [6] = "cargo" }

-- l'unité porte-t-elle un radar ? (décidé une seule fois par type d'unité pour toute la mission, loggué)
-- [ETAPE 2] hasSensors(RADAR) répondait "oui" pour tout un site SA-2 (lanceurs, camions...) : on se fie d'abord
-- aux attributs DCS ; getSensors() ne sert qu'en secours pour les avions et navires (jamais pour le matériel au sol)
local EWRM_RADAR_ATTR = { "SAM SR", "SAM TR", "EWR", "AWACS" }

local function EWRM_hasRadar(u)
	local typeName = u:getTypeName()
	if EWRM_radarByType[typeName] == nil then
		local has, why = false, "aucun attribut radar"
		local desc = (getCachedDesc and getCachedDesc(u)) or u:getDesc()
		local attr = desc and desc.attributes

		if attr then
			for _, a in ipairs(EWRM_RADAR_ATTR) do
				if attr[a] then
					has, why = true, "attribut " .. a
					break
				end
			end
		end

		if not has and desc and desc.category ~= Unit.Category.GROUND_UNIT and u.getSensors and Unit.SensorType then
			local sensors = u:getSensors()
			local radars = sensors and sensors[Unit.SensorType.RADAR]
			if radars and next(radars) then
				has, why = true, "getSensors (avion/navire)"
			end
		end

		EWRM_radarByType[typeName] = has
		EWRM_log("RADAR TYPE '" .. tostring(typeName) .. "' : " .. (has and "OUI" or "non") .. " (" .. why .. ")")
	end
	return EWRM_radarByType[typeName]
end

-- composition d'un groupe source : radars (avec ON/OFF) et autres unités
-- remplit EWRM_srcRadar[srcName] et renvoie le texte pour le log
local function EWRM_groupCompo(srcName, grp)
	local units = grp:getUnits() or {}
	local radars, others, otherOrder = {}, {}, {}
	local nOn, nRad = 0, 0
	local eye = nil

	for _, u in ipairs(units) do
		if u and u:isExist() then
			local typeName = tostring(u:getTypeName())
			if EWRM_hasRadar(u) then
				nRad = nRad + 1
				local on = false
				if u.getRadar then
					on = u:getRadar() and true or false
				end
				if on then nOn = nOn + 1 end
				table.insert(radars, typeName .. (on and " ON" or " OFF"))
				-- antenne de référence pour la ligne de vue : premier radar allumé, sinon premier radar
				if not eye or (on and not eye.on) then
					local p = u:getPoint()
					eye = { x = p.x, y = p.y, z = p.z, on = on }
				end
			else
				if not others[typeName] then
					others[typeName] = 0
					table.insert(otherOrder, typeName)
				end
				others[typeName] = others[typeName] + 1
			end
		end
	end

	EWRM_srcRadar[srcName] = { on = nOn, total = nRad, eye = eye }

	local othersTxt = ""
	for _, t in ipairs(otherOrder) do
		othersTxt = othersTxt .. t .. " x" .. others[t] .. ", "
	end
	local radarTxt = (#radars > 0) and table.concat(radars, ", ") or "AUCUN RADAR DANS LE GROUPE"

	return "groupe '" ..
		tostring(grp:getName()) .. "' " .. #units .. " unites | radars (" .. nOn .. "/" .. nRad .. " ON) : " ..
		radarTxt .. " | autres : " .. othersTxt
end

-- horloge CPU si os est disponible (DCE désanitise io, os probablement aussi), sinon nil
local function EWRM_clock()
	if os and os.clock then return os.clock() end
	return nil
end

-- message d'erreur + pile d'appels, pour retrouver la ligne fautive du premier coup
local function EWRM_errorHandler(err)
	if debug and debug.traceback then
		return debug.traceback(tostring(err), 2)
	end
	return tostring(err)
end

-- distance 3D entre deux points
local function EWRM_getDistance3D(point1, point2)
	local dx = point1.x - point2.x
	local dy = point1.y - point2.y
	local dz = point1.z - point2.z
	return math.sqrt(dx ^ 2 + dy ^ 2 + dz ^ 2)
end

-- arrondi au pas de 2 NM supérieur
local function EWRM_roundTo2NmUp(number)
	return math.ceil(number / 2) * 2
end

-- aspect de l'ennemi par rapport à moi ; renvoie aussi l'angle pour les logs
-- angle = 0 : l'ennemi pointe son nez sur moi ; 180 : il me tourne le dos
-- [ETAPE 2] COLD existe vraiment (avant : jamais atteint), et il est ANNONCE comme les autres
--           calcul protégé : plus de NaN (cible sur moi, ou arrondi qui sort acos de [-1, 1])
local EWRM_ASPECT_HOT   = 25  -- |angle| < 25           : HOT
local EWRM_ASPECT_FLANK = 70  -- 25  <= |angle| < 70    : FLANK
local EWRM_ASPECT_BEAM  = 110 -- 70  <= |angle| < 110   : BEAM
local EWRM_ASPECT_DRAG  = 135 -- 110 <= |angle| < 135   : DRAG
-- |angle| >= 135         : COLD

local function EWRM_calculateAspect(arg_myPosVec3, arg_Enemy)
	local enemyPos = arg_Enemy.position
	local forward = enemyPos.x -- vecteur avant de l'ennemi
	local targetPosVec3 = arg_Enemy.pointVec3

	-- vecteur ennemi -> moi
	local dx = arg_myPosVec3.x - targetPosVec3.x
	local dz = arg_myPosVec3.z - targetPosVec3.z

	local magnitude_forward = math.sqrt(forward.x ^ 2 + forward.z ^ 2)
	local magnitude_relative = math.sqrt(dx ^ 2 + dz ^ 2)
	if magnitude_forward < 0.0001 or magnitude_relative < 1 then
		return "UNKNOWN", nil -- cible sur moi ou vecteur avant nul : pas d'aspect calculable
	end

	local cosA = (forward.x * dx + forward.z * dz) / (magnitude_forward * magnitude_relative)
	if cosA > 1 then cosA = 1 elseif cosA < -1 then cosA = -1 end
	local angle = math.deg(math.acos(cosA))

	local cross_product = forward.x * dz - forward.z * dx
	if cross_product < 0 then
		angle = -angle
	end

	local a = math.abs(angle)
	local aspect
	if a < EWRM_ASPECT_HOT then
		aspect = "HOT"
	elseif a < EWRM_ASPECT_FLANK then
		aspect = "FLANK"
	elseif a < EWRM_ASPECT_BEAM then
		aspect = "BEAM"
	elseif a < EWRM_ASPECT_DRAG then
		aspect = "DRAG"
	else
		aspect = "COLD"
	end

	return aspect, angle
end

-- compteurs d'un camp pour le passage en cours
local function EWRM_newStats()
	return {
		srcTotal = 0,
		srcOk = 0,
		srcZero = 0,
		srcKo = 0,
		srcDup = 0,
		raw = 0,
		noObj = 0,
		notExist = 0,
		notUnit = 0,
		notAir = 0,
		notActive = 0,
		notInAir = 0,
		dupTrack = 0,
		sameSide = 0,
		tracks = 0,
		groups = 0,
		headingReject = 0,
	}
end

-- inscription des IA de test au chargement : elles passent par la clé "nom d'unité" déjà gérée par EWR_magic
EWR_optionPlayer = EWR_optionPlayer or {}
for side, name in pairs(EWR_MAGIC_TEST_AI) do
	if type(name) == "string" and name ~= "" then
		EWRM_testAI[name] = side
		EWR_optionPlayer[name] = { EWR_on = true, isTestAI = true }
		EWRM_log("CONFIG IA de test " .. tostring(side) .. " : '" .. name .. "' -> EWR_on force a true")
	end
end
EWRM_log("CONFIG chargement : DEBUG=" .. tostring(EWR_MAGIC_DEBUG) .. " distance=" .. tostring(EWR_Magic_DISTANCE_KM) ..
	"km cycle=" ..
	EWRM_CYCLE ..
	"s IA test blue='" .. tostring(EWR_MAGIC_TEST_AI.blue) .. "' red='" .. tostring(EWR_MAGIC_TEST_AI.red) .. "'")


-- vérifie à chaque passage que les IA de test sont toujours inscrites, et loggue leur état quand il change
local function EWRM_checkTestAI()
	for name, side in pairs(EWRM_testAI) do
		if not EWR_optionPlayer[name] or not EWR_optionPlayer[name].EWR_on then
			EWR_optionPlayer[name] = EWR_optionPlayer[name] or {}
			EWR_optionPlayer[name].EWR_on = true
			EWR_optionPlayer[name].isTestAI = true
			EWRM_log("IA TEST " .. side .. " '" .. name .. "' : option EWR absente ou OFF, reinjectee")
		end

		local state
		local u = Unit.getByName(name)
		if not u then
			state = "ABSENTE (pas encore apparue, despawn, ou nom faux)"
		elseif not u:isExist() then
			state = "MORTE"
		elseif not u:isActive() then
			state = "INACTIVE (late activation)"
		elseif not u:inAir() then
			state = "AU SOL"
		else
			state = "EN VOL"
		end

		if u and u:isExist() then
			local realSide = CoalitionIdToName[u:getCoalition()]
			if realSide ~= side then
				state = state .. " ATTENTION camp reel=" .. tostring(realSide) .. " (configure " .. side .. ")"
			end
			if u:getPlayerName() then
				state = state .. " ATTENTION un joueur est dans cette unite"
			end
		end

		if EWRM_aiState[name] ~= state then
			EWRM_log("IA TEST " ..
			side .. " '" .. name .. "' : " .. tostring(EWRM_aiState[name] or "?") .. " -> " .. state)
			EWRM_aiState[name] = state
		end
	end
end


--==================== [VERITE] DIAGNOSTIC VERITE TERRAIN - DEBUT ====================
-- Pour chaque auditeur, compare les avions ennemis REELLEMENT présents (lus directement dans la mission,
-- sans passer par les radars) à ce que les radars du camp ont détecté et à ce que l'EWR a annoncé.
-- But : savoir si un trou d'annonce vient des radars (relief, portée, radar coupé) ou de EWR_magic.
--
-- Pour DESACTIVER : EWR_MAGIC_TRUTH = false
-- Pour SUPPRIMER  : effacer tout ce qui est entre les lignes "[VERITE] ... DEBUT" et "[VERITE] FIN".
--                   La ligne d'appel dans EWR_magic_body (marquée [VERITE]) peut rester : sans cette section elle ne fait rien.
-- Une erreur dans cette section est loggée mais ne perturbe jamais le reste de l'EWR (appel protégé par pcall).
--
-- Logs :
--   VERITE ... -> ANNONCE #n               avion réel annoncé (tout va bien)
--   VERITE ... -> DETECTE NON ANNONCE      vu par un radar mais pas annoncé (limite 3) : cause dans EWR_magic
--   VERITE ... -> DETECTE MAIS ABSENT ...  vu par un radar, mais pas dans les contacts de l'auditeur : cause dans EWR_magic
--   VERITE ... -> NON DETECTE | sources    aucun radar ne le voit : cause côté radars ; pour les sources les plus
--                                          proches : distance, ligne de vue (relief), radar ON/OFF
--   VERITE RESUME ...                      1 ligne par auditeur (toujours, si EWR_MAGIC_TRUTH = true)
--   Les lignes de détail par avion ne sortent qu'avec EWR_MAGIC_DEBUG = true.

EWR_MAGIC_TRUTH = false

local EWRM_TRUTH_MAX_SRC = 4 -- nombre de sources (les plus proches) détaillées pour un avion non détecté
local EWRM_TRUTH_MAST = 15   -- hauteur d'antenne ajoutée aux radars au sol/navires pour le test de vue (m), approximation

local function EWRM_truthCheck(listener, listenerName, who, lisVec3, maxKm, target_tracks, eniList, nAnn)
	local lisSide = CoalitionIdToName[listener:getCoalition()]
	local eniSide = DCS_ENI_Side[lisSide]
	local eniSideId = coalition.side[string.upper(tostring(eniSide))]
	if not eniSideId then
		EWRM_log("VERITE '" ..
		tostring(listenerName) .. "' : camp ennemi introuvable (camp=" .. tostring(lisSide) .. "), diagnostic ignore")
		return
	end

	-- ce que l'EWR a fait de chaque avion détecté : [id unité] = texte
	local annState = {}
	for n, a in ipairs(eniList) do
		if a.group and a.group.ids then
			for _, id in ipairs(a.group.ids) do
				if n <= nAnn then
					annState[id] = "ANNONCE #" .. n .. " (groupe x" .. tostring(a.qte) .. ")"
				else
					annState[id] = "DETECTE NON ANNONCE (limite 3, rang " .. n .. ")"
				end
			end
		end
	end

	-- sources du camp de l'auditeur : position de l'antenne et état des radars DU GROUPE
	-- (lu dans EWRM_srcRadar, rempli pendant la détection ; l'unité nommée peut être un lanceur sans radar)
	local sources = {}
	local nSrcAlive, nSrcDead, nSrcOn = 0, 0, 0
	if GCI and GCI.EWR and GCI.EWR[lisSide] then
		for srcName, _ in pairs(GCI.EWR[lisSide]) do
			local u = Unit.getByName(srcName)
			if u and u:isExist() then
				nSrcAlive = nSrcAlive + 1
				local desc = (getCachedDesc and getCachedDesc(u)) or u:getDesc()
				local isAir = desc and
				(desc.category == Unit.Category.AIRPLANE or desc.category == Unit.Category.HELICOPTER)

				local rad = EWRM_srcRadar and EWRM_srcRadar[srcName]
				local eye
				local radarTxt
				if rad and rad.eye then
					eye = { x = rad.eye.x, y = rad.eye.y, z = rad.eye.z } -- position d'une unité radar du groupe
				else
					local p = u:getPoint()                 -- à défaut : unité nommée
					eye = { x = p.x, y = p.y, z = p.z }
				end
				if not isAir then
					eye.y = eye.y + EWRM_TRUTH_MAST
				end
				if rad then
					radarTxt = "radars ON " .. rad.on .. "/" .. rad.total
					if rad.on > 0 then nSrcOn = nSrcOn + 1 end
				else
					radarTxt = "radars ? (groupe non interroge ce passage : doublon ?)"
				end
				table.insert(sources, { name = srcName, eye = eye, radar = radarTxt })
			else
				nSrcDead = nSrcDead + 1
			end
		end
	end

	-- avions ennemis réels, en vol, dans la portée de l'auditeur
	local nReal, nOk, nDetNoAnn, nNotDet = 0, 0, 0, 0

	for _, cat in ipairs({ Group.Category.AIRPLANE, Group.Category.HELICOPTER }) do
		for _, gp in pairs(coalition.getGroups(eniSideId, cat) or {}) do
			for _, u in ipairs(gp:getUnits() or {}) do
				if u and u:isExist() and u:isActive() and u:inAir() then
					local p = u:getPoint()
					local dx = p.x - lisVec3.x
					local dz = p.z - lisVec3.z
					local dist = math.sqrt(dx * dx + dz * dz)

					if dist / 1000 <= maxKm then
						nReal = nReal + 1
						local id = u:getID()
						local agl = p.y - land.getHeight({ x = p.x, y = p.z })
						local base = "VERITE " ..
							tostring(lisSide) .. " '" .. tostring(listenerName) .. "' " .. who .. " : '" ..
							tostring(u:getName()) .. "' " .. tostring(u:getTypeName()) ..
							" dist=" ..
							EWRM_fmt(dist / 1000) .. "km alt=" .. EWRM_fmt(p.y) .. "m sol+" .. EWRM_fmt(agl) .. "m -> "

						-- vu par une source ? (tous camps : si un radar ennemi le voit, c'est que DCS renvoie aussi des amis)
						local seenBy
						for side, tracks in pairs(target_tracks) do
							if tracks[id] then
								seenBy = (seenBy and (seenBy .. ", ") or "") ..
								side .. ":'" .. tostring(tracks[id].src) .. "'"
							end
						end

						if annState[id] then
							if string.sub(annState[id], 1, 7) == "ANNONCE" then
								nOk = nOk + 1
							else
								nDetNoAnn = nDetNoAnn + 1
							end
							EWRM_dbg(base .. annState[id] .. " vu par " .. tostring(seenBy))
						elseif seenBy then
							nDetNoAnn = nDetNoAnn + 1
							EWRM_dbg(base ..
							"DETECTE MAIS ABSENT DES CONTACTS (regroupe avec un avion hors portee ?) vu par " .. seenBy)
						else
							nNotDet = nNotDet + 1
							if EWR_MAGIC_DEBUG then
								-- les sources les plus proches : distance, ligne de vue, radar
								local list = {}
								for _, s in ipairs(sources) do
									local sdx = p.x - s.eye.x
									local sdz = p.z - s.eye.z
									table.insert(list, { s = s, d = math.sqrt(sdx * sdx + sdz * sdz) })
								end
								table.sort(list, function(a, b) return a.d < b.d end)

								local txt = ""
								for k = 1, math.min(EWRM_TRUTH_MAX_SRC, #list) do
									local s = list[k].s
									local vis = land.isVisible(s.eye, p) and "a vue" or "MASQUE relief"
									txt = txt ..
									" | '" ..
									s.name .. "' " .. EWRM_fmt(list[k].d / 1000) .. "km " .. vis .. " " .. s.radar
								end
								if #list == 0 then
									txt = " | aucune source vivante dans le camp " .. tostring(lisSide)
								end
								EWRM_dbg(base .. "NON DETECTE" .. txt)
							end
						end
					end
				end
			end
		end
	end

	EWRM_log("VERITE RESUME " .. tostring(lisSide) .. " '" .. tostring(listenerName) .. "' " .. who ..
		" : ennemis reels en portee " .. nReal .. " | annonces " .. nOk .. " | detectes non annonces " .. nDetNoAnn ..
		" | NON DETECTES " ..
		nNotDet ..
		" || sources camp : vivantes " ..
		nSrcAlive .. " (dont avec au moins 1 radar ON : " .. nSrcOn .. ") mortes/absentes " .. nSrcDead)
end
--==================== [VERITE] FIN ====================


local function EWR_magic_body()
	local t0 = EWRM_clock()

	EWRM_step = "controle GCI"
	if not GCI or not GCI.EWR then
		EWRM_log("ERROR passage #" .. EWRM_pass .. " : GCI ou GCI.EWR absent (GCIdata.lua charge ?), rien a faire")
		return
	end
	if not EWR_optionPlayer then EWR_optionPlayer = {} end
	local maxKm = tonumber(EWR_Magic_DISTANCE_KM) or 150

	EWRM_step = "IA de test"
	EWRM_checkTestAI()

	if EWRM_pass == 1 then
		for side, tab in pairs(GCI.EWR) do
			local n, names = 0, ""
			for ewr_name, _ in pairs(tab) do
				n = n + 1
				names = names .. "'" .. tostring(ewr_name) .. "' "
			end
			EWRM_log("SOURCES GCI.EWR " .. tostring(side) .. " : " .. n .. " noms : " .. names)
		end
	end

	local stats = {}

	--##############################################################
	-- 1. DETECTION : on interroge chaque groupe radar listé dans GCI.EWR
	--##############################################################
	local target_tracks = {
		["blue"] = {},
		["red"] = {}
	}
	local groupsDone = {} -- [id groupe] = nom de la source qui l'a déjà fait interroger ce passage
	EWRM_srcRadar = {} -- état radar des groupes, rempli pendant la détection de ce passage

	for ewr_side, ewr_table in pairs(GCI.EWR) do
		if not stats[ewr_side] then stats[ewr_side] = EWRM_newStats() end
		local st = stats[ewr_side]
		target_tracks[ewr_side] = target_tracks[ewr_side] or {} -- tolère un camp autre que blue/red
		local ewrSideId = coalition.side[string.upper(tostring(ewr_side))]

		for ewr_name, _ in pairs(ewr_table) do
			EWRM_step = "detection source '" .. tostring(ewr_name) .. "'"
			st.srcTotal = st.srcTotal + 1

			local state
			local nDet, nKept = 0, 0
			local srcInfo = ""

			local unit = Unit.getByName(ewr_name)
			if not unit then
				state = "ABSENTE"
				st.srcKo = st.srcKo + 1
			elseif not unit:isExist() then
				state = "MORTE"
				st.srcKo = st.srcKo + 1
			else
				local grp = unit:getGroup()
				if not grp then
					state = "SANS GROUPE"
					st.srcKo = st.srcKo + 1
				else
					local gid = grp:getID()
					if groupsDone[gid] then
						state = "DOUBLON (groupe deja interroge via '" .. tostring(groupsDone[gid]) .. "')"
						st.srcDup = st.srcDup + 1
						EWRM_srcRadar[ewr_name] = EWRM_srcRadar[groupsDone[gid]] -- même groupe, même état radar
					else
						groupsDone[gid] = ewr_name

						-- composition du groupe et état de ses radars : log à chaque changement (radar qui s'allume/s'éteint, unité détruite)
						EWRM_step = "composition source '" .. tostring(ewr_name) .. "'"
						local compo = EWRM_groupCompo(ewr_name, grp)
						if EWRM_compoState[ewr_name] ~= compo then
							EWRM_log("SRC COMPO " .. tostring(ewr_side) .. " '" .. tostring(ewr_name) .. "' : " .. compo)
							EWRM_compoState[ewr_name] = compo
						end

						EWRM_step = "detection source '" .. tostring(ewr_name) .. "'"
						local notUnitCats = {} -- [catégorie] = { n = nombre, samples = "types vus" }
						local notUnitOrder = {}
						local ctr = grp:getController()
						local targets = ctr and ctr:getDetectedTargets()
						if not targets then
							state = "SANS CONTROLEUR"
							st.srcKo = st.srcKo + 1
						else
							nDet = #targets
							st.raw = st.raw + nDet

							for t = 1, nDet do
								local obj = targets[t].object
								if not obj then
									st.noObj = st.noObj + 1
								elseif not obj:isExist() then
									st.notExist = st.notExist + 1
								elseif Object.getCategory(obj) ~= Object.Category.UNIT then
									st.notUnit = st.notUnit + 1
									-- décompte par catégorie, avec 3 types en exemple (pour savoir ce que sont ces objets)
									local cat = Object.getCategory(obj)
									local c = notUnitCats[cat]
									if not c then
										c = { n = 0, samples = {}, seen = {} }
										notUnitCats[cat] = c
										table.insert(notUnitOrder, cat)
									end
									c.n = c.n + 1
									if #c.samples < 3 and obj.getTypeName then
										local tn = tostring(obj:getTypeName())
										if not c.seen[tn] then
											c.seen[tn] = true
											table.insert(c.samples, tn)
										end
									end
								else
									local desc = (getCachedDesc and getCachedDesc(obj)) or obj:getDesc()
									local unitCat = desc and desc.category

									if unitCat ~= Unit.Category.AIRPLANE and unitCat ~= Unit.Category.HELICOPTER then
										st.notAir = st.notAir + 1
									elseif not obj:isActive() then
										st.notActive = st.notActive + 1
									elseif not obj:inAir() then
										st.notInAir = st.notInAir + 1
									else
										local target_unitId = obj:getID()
										if target_tracks[ewr_side][target_unitId] then
											st.dupTrack = st.dupTrack + 1 -- déjà vue par une autre source du même camp
										else
											local targetVec3 = obj:getPoint()
											local target_pos = obj:getPosition()

											-- cap, arrondi à 5°
											local heading = math.deg(math.atan2(target_pos.x.z, target_pos.x.x))
											if heading < 0 then
												heading = heading + 360
											end
											heading = math.floor((heading + 2.5) / 5) * 5

											local targetCoalitionId = obj:getCoalition()
											if ewrSideId and targetCoalitionId == ewrSideId then
												st.sameSide = st.sameSide +
												1 -- ami vu par son propre radar (info : DCS renvoie-t-il des amis ?)
											end

											target_tracks[ewr_side][target_unitId] = {
												pointVec3 = targetVec3,
												category = unitCat,
												qte = 1,
												heading = heading,
												coalition = targetCoalitionId,
												typeName = Object.getTypeName(obj),
												position = target_pos,
												name = obj:getName(), -- pour les logs
												src = ewr_name, -- pour les logs : première source qui l'a vue
											}
											st.tracks = st.tracks + 1
											nKept = nKept + 1
										end
									end
								end
							end

							-- objets "non unité" : log quand la liste des catégories change (toujours), avec les nombres (DEBUG)
							if #notUnitOrder > 0 or EWRM_notUnitState[ewr_name] then
								local sig, detail = "", ""
								for _, cat in ipairs(notUnitOrder) do
									local c = notUnitCats[cat]
									local catName = "cat" ..
									tostring(cat) .. "(" .. tostring(EWRM_OBJ_CAT[cat] or "?") .. ")"
									sig = sig .. catName .. " "
									detail = detail ..
									catName .. " x" .. c.n .. " [" .. table.concat(c.samples, ", ") .. "] "
								end
								if sig == "" then
									sig = "aucun"; detail = "aucun"
								end
								if EWRM_notUnitState[ewr_name] ~= sig then
									EWRM_log("SRC NON-UNITE " ..
									tostring(ewr_side) .. " '" .. tostring(ewr_name) .. "' : " .. detail)
									EWRM_notUnitState[ewr_name] = sig
								end
								EWRM_dbg("SRC NON-UNITE " ..
								tostring(ewr_side) .. " '" .. tostring(ewr_name) .. "' : " .. detail)
							end

							if nDet == 0 then
								state = "ACTIVE MAIS 0 DETECTION"
								st.srcZero = st.srcZero + 1
							else
								state = "ACTIVE"
								st.srcOk = st.srcOk + 1
							end
						end
					end
				end

				-- précisions utiles pour une source aérienne (AWACS) ou au sol
				if unit:isExist() then
					local uDesc = (getCachedDesc and getCachedDesc(unit)) or unit:getDesc()
					if uDesc and (uDesc.category == Unit.Category.AIRPLANE or uDesc.category == Unit.Category.HELICOPTER) then
						srcInfo = unit:inAir() and " [avion en vol]" or " [avion AU SOL]"
					end
				end
			end

			-- log du changement d'état (toujours), puis de l'état courant (DEBUG)
			if EWRM_srcState[ewr_name] ~= state then
				EWRM_log("SRC " .. tostring(ewr_side) .. " '" .. tostring(ewr_name) .. "' : " ..
					tostring(EWRM_srcState[ewr_name] or "?") .. " -> " .. state .. srcInfo)
				EWRM_srcState[ewr_name] = state
			end
			EWRM_dbg("SRC " .. tostring(ewr_side) .. " '" .. tostring(ewr_name) .. "' " .. state .. srcInfo ..
				" det=" .. nDet .. " nouvelles_pistes=" .. nKept)
		end
	end


	--##############################################################
	-- 2. REGROUPEMENT des pistes (logique inchangée, compteurs ajoutés)
	--##############################################################
	EWRM_step = "regroupement"
	local groupedTracks = {}
	local groupingDistance = 4000 -- distance maximale en mètres
	local altitudeTolerance = 2000 -- tolérance d'altitude en mètres
	local orientationTolerance = 45 -- [ETAPE 2] écart de cap max en degrés (avant 180 avec un calcul faux : voir plus bas)

	for coalitionName, coalitionTracks in pairs(target_tracks) do
		groupedTracks[coalitionName] = {}
		if not stats[coalitionName] then stats[coalitionName] = EWRM_newStats() end
		local st = stats[coalitionName]

		for trackId, trackData in pairs(coalitionTracks) do
			EWRM_dbg("PISTE " ..
				coalitionName .. " id=" .. tostring(trackId) .. " '" .. tostring(trackData.name) .. "' " ..
				tostring(trackData.typeName) .. " coal=" .. tostring(trackData.coalition) ..
				" x=" .. EWRM_fmt(trackData.pointVec3.x) .. " z=" .. EWRM_fmt(trackData.pointVec3.z) ..
				" alt=" .. EWRM_fmt(trackData.pointVec3.y) .. "m cap=" .. tostring(trackData.heading) ..
				" src='" .. tostring(trackData.src) .. "'")

			local foundGroup = false

			for _, group in ipairs(groupedTracks[coalitionName]) do
				if EWRM_getDistance3D(group.pointVec3, trackData.pointVec3) <= groupingDistance
					and math.abs(group.pointVec3.y - trackData.pointVec3.y) <= altitudeTolerance
					and group.typeName == trackData.typeName then
					-- [ETAPE 2] vrai écart d'angle, symétrique (avant : (35-40)%360 = 355 => ailiers séparés selon l'ordre)
					local capDiff = math.abs(group.heading - trackData.heading) % 360
					if capDiff > 180 then capDiff = 360 - capDiff end

					if capDiff <= orientationTolerance then
						group.qte = group.qte + 1
						group.members = group.members .. ", " .. tostring(trackData.name)
						table.insert(group.ids, trackId)
						foundGroup = true
						break
					else
						st.headingReject = st.headingReject + 1 -- refus dû au seul test de cap (défaut B2)
					end
				end
			end

			if not foundGroup then
				table.insert(groupedTracks[coalitionName], {
					category = trackData.category,
					coalition = trackData.coalition,
					heading = trackData.heading,
					pointVec3 = trackData.pointVec3,
					qte = 1,
					typeName = trackData.typeName,
					position = trackData.position,
					members = tostring(trackData.name), -- pour les logs
					src = trackData.src, -- pour les logs
					ids = { trackId },   -- pour les logs : id des unités du groupe
				})
			end
		end

		st.groups = #groupedTracks[coalitionName]

		if EWR_MAGIC_DEBUG then
			for n, group in ipairs(groupedTracks[coalitionName]) do
				EWRM_dbg("GROUPE " ..
					coalitionName .. " #" .. n .. " x" .. group.qte .. " " .. tostring(group.typeName) ..
					" coal=" .. tostring(group.coalition) .. " alt=" .. EWRM_fmt(group.pointVec3.y) ..
					"m cap=" .. tostring(group.heading) .. " membres: " .. group.members)
			end
		end
	end


	--##############################################################
	-- 3. AUDITEURS : joueurs et IA qui ont l'EWR activé
	--##############################################################
	EWRM_step = "liste des options"
	if EWR_MAGIC_DEBUG then
		local nOpt = 0
		for optName, opt in pairs(EWR_optionPlayer) do
			nOpt = nOpt + 1
			EWRM_dbg("OPT '" .. tostring(optName) .. "' EWR_on=" .. tostring(opt.EWR_on) ..
				" lasTime=" .. EWRM_fmt(opt.lasTime) .. (opt.isTestAI and " (IA de test)" or ""))
		end
		if nOpt == 0 then
			EWRM_dbg("OPT EWR_optionPlayer vide : aucun joueur n'a de menu EWR, aucune IA de test")
		end
	end

	local coalitions = { coalition.side.BLUE, coalition.side.RED }
	local categories = { Group.Category.AIRPLANE, Group.Category.HELICOPTER }
	local locTimer = timer.getTime()

	local listenerNow = {}
	local nListeners, nPlayers, nAI, nAnnTotal, nThrottled = 0, 0, 0, 0, 0

	for _, sideNum in ipairs(coalitions) do
		for _, category in ipairs(categories) do
			EWRM_step = "auditeurs camp " .. tostring(sideNum) .. " categorie " .. tostring(category)
			local groups = coalition.getGroups(sideNum, category) or {}

			for _, gp in pairs(groups) do
				local wingman = gp:getUnits() or {}
				for _, _unit in ipairs(wingman) do
					if _unit and _unit:isExist() and _unit:isActive() then
						local playerName = _unit:getPlayerName()
						local unitName = _unit:getName()

						local trucName
						if playerName and EWR_optionPlayer[playerName] and EWR_optionPlayer[playerName].EWR_on then
							trucName = playerName
						end
						if unitName and EWR_optionPlayer[unitName] and EWR_optionPlayer[unitName].EWR_on then
							trucName = unitName
						end

						if trucName and EWR_optionPlayer[trucName] then
							EWRM_step = "auditeur '" .. tostring(trucName) .. "'"
							local opt = EWR_optionPlayer[trucName]
							local isAI = (playerName == nil)
							local who = isAI and "IA" or "JOUEUR"
							local sideTxt = tostring(CoalitionIdToName[sideNum])
							listenerNow[trucName] = sideTxt

							if opt.lasTime and opt.lasTime + 15 >= locTimer then
								nThrottled = nThrottled + 1
								EWRM_dbg("LST " ..
									sideTxt .. " '" .. trucName .. "' " .. who .. " ignore : derniere annonce il y a " ..
									EWRM_fmt(locTimer - opt.lasTime) .. "s (< 15s)")
							else
								nListeners = nListeners + 1
								if isAI then nAI = nAI + 1 else nPlayers = nPlayers + 1 end

								local playerId = Unit.getID(_unit)
								local playerVec3 = _unit:getPoint()
								local playerCoalitionId = _unit:getCoalition()
								local sidePlayerName = CoalitionIdToName[playerCoalitionId]
								local sideENI_Name = DCS_ENI_Side[sidePlayerName]

								-- contacts en portée : [ETAPE 2] uniquement ce que voient les capteurs DU CAMP de l'auditeur
								-- (avant : aussi les radars adverses, qui ne renvoient que ses amis : calcul inutile, rien annoncé)
								local targetTracks_km_thisPlayer = {}
								for _, target in pairs(groupedTracks[sidePlayerName] or {}) do
									do
										if target and type(target) == "table" and target.pointVec3 and target.pointVec3.x and target.pointVec3.y then
											local dx = target.pointVec3.x - playerVec3.x
											local dz = target.pointVec3.z - playerVec3.z
											local distance = math.sqrt(dx ^ 2 + dz ^ 2)

											if (distance / 1000) <= maxKm then
												table.insert(targetTracks_km_thisPlayer, {
													target = target, -- référence globale
													distance = distance -- donnée propre à ce joueur
												})
											end
										end
									end
								end

								table.sort(targetTracks_km_thisPlayer, function(a, b) return a.distance < b.distance end)

								local plotContactDetected = {
									red = {},
									blue = {},
								}
								local nInRange = #targetTracks_km_thisPlayer
								local nEniInRange, nOtherInRange = 0, 0

								for _, item in ipairs(targetTracks_km_thisPlayer) do
									local target = item.target
									local distance = item.distance

									local distanceKm = math.floor(distance / 1000)
									local displayDistance, displayAltitude, displayDistUnit, displayAltUnit

									if campL and campL.unitSystem and campL.unitSystem == "metric" then
										displayDistance = math.ceil(distance / 4000) * 4000                   -- en mètres, arrondi à 4 km
										displayAltitude = math.floor(target.pointVec3.y / 1000 + 0.5) *
										1000                                                                  -- [ETAPE 2] arrondi au plus proche (avant : supérieur)
										if displayAltitude == 0 then displayAltitude = math.floor(target.pointVec3.y /
											100 + 0.5) * 100 end                                              -- très bas : à 100 m près
										displayDistUnit = "m"
										displayAltUnit = "m"
									else
										displayDistance = EWRM_roundTo2NmUp(distance / 1852)                            -- en NM, arrondi à 2 NM
										displayAltitude = math.floor((target.pointVec3.y * 3.281) / 1000 + 0.5) *
										1000                                                                            -- [ETAPE 2] arrondi au plus proche (avant : inférieur)
										if displayAltitude == 0 then displayAltitude = math.floor((target.pointVec3.y * 3.281) /
											100 + 0.5) * 100 end                                                        -- très bas : à 100 ft près
										displayDistUnit = "NM"
										displayAltUnit = "ft"
									end

									-- relèvement
									local dx = target.pointVec3.x - playerVec3.x
									local dz = target.pointVec3.z - playerVec3.z
									local bearing = math.deg(math.atan2(dz, dx))
									if bearing < 0 then
										bearing = bearing + 360
									end
									bearing = math.floor((bearing + 2.5) / 5) * 5

									local aspect = ""
									local angle = nil
									local sideIFF = "Contact"
									local sideContact = ""
									if target.coalition and target.coalition ~= 0 and target.coalition ~= playerCoalitionId then
										sideIFF = "ENEMY"
										sideContact = sideENI_Name
										aspect, angle = EWRM_calculateAspect(playerVec3, target)
										nEniInRange = nEniInRange + 1
									else
										sideIFF = "Friend"
										sideContact = sidePlayerName
										nOtherInRange = nOtherInRange + 1
									end

									local catTarget = "aircraft"
									if target.category and target.category == Unit.Category.HELICOPTER then
										catTarget = "helicopter"
										aspect = ""
									end

									if (distanceKm > 2) or (distanceKm <= 2 and sideIFF == "ENEMY") then
										local speak = target.qte ..
											" " .. sideIFF .. " " .. catTarget .. " " .. tostring(aspect) ..
											" Bearing: " ..
											string.format("%.0f", bearing) ..
											"° |  Distance: " .. tostring(displayDistance) ..
											" " ..
											displayDistUnit ..
											" | Altitude: " .. tostring(displayAltitude) .. " " .. displayAltUnit

										if sideContact and plotContactDetected[sideContact] then
											table.insert(plotContactDetected[sideContact], {
												distanceKm = distanceKm,
												speak = speak,
												qte = target.qte,
												target_pointVec3 = target.pointVec3,
												playerPointVec3 = playerVec3,
												bearing = bearing,
												-- pour les logs
												aspect = aspect,
												angle = angle,
												typeName = target.typeName,
												members = target.members,
												src = target.src,
												group = target, -- pour le diagnostic vérité terrain
											})
										else
											EWRM_log("ERROR auditeur '" ..
												trucName .. "' : camp du contact inconnu (sideContact=" ..
												tostring(sideContact) .. "), contact ignore")
										end
									end
								end

								-- annonces : uniquement les ennemis, 3 maximum, les plus proches d'abord (inchangé)
								local eniList = (sideENI_Name and plotContactDetected[sideENI_Name]) or {}
								local i = 1
								local nAnn = 0

								for n, annonce in ipairs(eniList) do
									local detail = " [" ..
										tostring(annonce.typeName) .. " aspect=" .. tostring(annonce.aspect) ..
										" angle=" ..
										EWRM_fmt(annonce.angle) .. " dist=" .. tostring(annonce.distanceKm) .. "km" ..
										" alt=" ..
										EWRM_fmt(annonce.target_pointVec3.y) ..
										"m src='" .. tostring(annonce.src) .. "'" ..
										" membres: " .. tostring(annonce.members) .. "]"

									if isAI then
										-- IA de test : log uniquement (personne ne lit l'écran d'une IA)
										EWRM_log("ANN " ..
										sideTxt .. " '" .. trucName .. "' IA #" .. i .. " : " .. annonce.speak .. detail)
									else
										timer.scheduleFunction(EWR_speaking, { playerId, annonce.speak, i },
											timer.getTime() + (i * 3))
										EWRM_dbg("ANN " ..
											sideTxt ..
											" '" .. trucName .. "' JOUEUR #" .. i .. " (dans " .. (i * 3) .. "s) : " ..
											annonce.speak .. detail)
									end

									opt.lasTime = locTimer
									nAnn = nAnn + 1
									i = i + 1
									if i >= 4 then break end
								end

								-- ennemis en portée mais non annoncés (limite de 3) : utile pour régler le filtre plus tard
								if EWR_MAGIC_DEBUG and #eniList > nAnn then
									for n = nAnn + 1, #eniList do
										local a = eniList[n]
										EWRM_dbg("HORS " ..
											sideTxt .. " '" .. trucName .. "' non annonce (limite 3) : " .. a.speak ..
											" [" ..
											tostring(a.typeName) ..
											" aspect=" .. tostring(a.aspect) .. " angle=" .. EWRM_fmt(a.angle) ..
											" dist=" .. tostring(a.distanceKm) .. "km src='" .. tostring(a.src) .. "']")
									end
								end

								nAnnTotal = nAnnTotal + nAnn

								local resume = "LST " .. sideTxt .. " '" .. trucName .. "' " .. who ..
									" x=" ..
									EWRM_fmt(playerVec3.x) ..
									" z=" .. EWRM_fmt(playerVec3.z) .. " alt=" .. EWRM_fmt(playerVec3.y) .. "m" ..
									" | en portee (" ..
									maxKm ..
									"km): " ..
									nInRange .. " (eni " .. nEniInRange .. ", amis/neutres " .. nOtherInRange .. ")" ..
									" | annonces " .. nAnn .. " | non annonces (limite 3) " .. (#eniList - nAnn)
								if nAnn == 0 then
									resume = resume .. " | AUCUNE MENACE ANNONCEE (rien affiche)"
								end
								EWRM_log(resume)

								-- [VERITE] diagnostic vérité terrain : section à part, désactivable (EWR_MAGIC_TRUTH) et supprimable ;
								-- sans la section cette ligne ne fait rien ; pcall : un bug du diagnostic ne casse pas l'EWR
								if EWR_MAGIC_TRUTH and EWRM_truthCheck then
									local okT, errT = pcall(EWRM_truthCheck, _unit, trucName, who, playerVec3, maxKm,
										target_tracks, eniList, nAnn)
									if not okT then EWRM_log("ERROR VERITE auditeur '" ..
										tostring(trucName) .. "' : " .. tostring(errT)) end
								end
							end
						end
					end
				end
			end
		end
	end

	-- apparition / disparition des auditeurs entre deux passages
	EWRM_step = "suivi des auditeurs"
	for name, side in pairs(EWRM_listenerLast) do
		if not listenerNow[name] then
			local opt = EWR_optionPlayer[name]
			local why
			if not opt then
				why = "plus d'entree dans EWR_optionPlayer"
			elseif not opt.EWR_on then
				why = "EWR passe a OFF"
			else
				why = "EWR toujours ON mais unite introuvable ou inactive (mort, changement de slot, despawn ?)"
			end
			EWRM_log("AUDITEUR DISPARU " .. side .. " '" .. name .. "' : " .. why)
		end
	end
	for name, side in pairs(listenerNow) do
		if not EWRM_listenerLast[name] then
			EWRM_log("AUDITEUR NOUVEAU " .. side .. " '" .. name .. "'")
		end
	end
	EWRM_listenerLast = listenerNow


	--##############################################################
	-- 4. RESUME DU PASSAGE
	--##############################################################
	EWRM_step = "resume"
	local dur = ""
	local t1 = EWRM_clock()
	if t0 and t1 then
		dur = " duree=" .. string.format("%.1f", (t1 - t0) * 1000) .. "ms"
	end

	local txt = "PASS #" .. EWRM_pass .. " t=" .. EWRM_fmt(timer.getTime()) .. dur
	for side, st in pairs(stats) do
		txt = txt .. " || " .. side .. " src ok " .. st.srcOk .. "/" .. st.srcTotal ..
			" (0det " .. st.srcZero .. ", ko " .. st.srcKo .. ", doublon " .. st.srcDup .. ")" ..
			" det brut " .. st.raw .. " pistes " .. st.tracks .. " groupes " .. st.groups ..
			" rejets[noObj " ..
			st.noObj .. " mort " .. st.notExist .. " pasUnite " .. st.notUnit .. " pasAvion " .. st.notAir ..
			" inactif " .. st.notActive .. " auSol " .. st.notInAir .. " vuDeja " .. st.dupTrack .. "]" ..
			" amisVusParSonRadar " .. st.sameSide .. " refusCap " .. st.headingReject
	end
	txt = txt ..
		" || auditeurs " ..
		nListeners .. " (joueurs " .. nPlayers .. ", IA " .. nAI .. ", throttle " .. nThrottled .. ")" ..
		" annonces " .. nAnnTotal
	EWRM_log(txt)
end


local function EWR_magic()
	EWRM_pass = EWRM_pass + 1
	EWRM_step = "debut"

	local ok, err = xpcall(EWR_magic_body, EWRM_errorHandler)
	if not ok then
		EWRM_log("ERROR passage #" .. EWRM_pass .. " etape=" .. tostring(EWRM_step) .. " : " .. tostring(err))
	end

	-- relance TOUJOURS, même après une erreur
	return timer.getTime() + EWRM_CYCLE
end


function MonitorPlayerAircraftActivity(arg)

    local arg_inOut = arg[1]
	local arg_playerName = arg[2]
	local arg_aircraftName = arg[3]
	local arg_category = arg[4]
	local groupObject = arg[5]

	env.info("DCE_MonitorPlayerAircraftActivity A "..arg_inOut.." // "..tostring(arg_aircraftName))

	env.info("DCE_MonitorPlayerAircraftActivity B1 "..tostring(groupObject))
	local gid
	if groupObject then
		gid = groupObject:getID()
	end
	env.info("DCE_MonitorPlayerAircraftActivity B2 "..tostring(gid))
	
	if arg_inOut == "in" then
		env.info("DCE_MonitorPlayerAircraftActivity C IN: "..tostring(arg_playerName).." in "..tostring(arg_aircraftName) )
		PlayerInOutAircraft[arg_playerName] = {
			inOut = arg_inOut,
			aircraftName = arg_aircraftName,
			category = arg_category,
			groupObject = groupObject,
			gid = gid,
		}
	elseif arg_inOut == "out" then
		env.info("DCE_MonitorPlayerAircraftActivity D OUT: "..tostring(arg_playerName).." out of "..tostring(arg_aircraftName) )
		if PlayerInOutAircraft[arg_playerName] then
			PlayerInOutAircraft[arg_playerName] = nil
		end
    else
		env.info("DCE_MonitorPlayerAircraftActivity E ERROR: arg_inOut unknown " .. tostring(arg_playerName) .. " arg_inOut: " .. tostring(arg_inOut) .. " aircraft: " .. tostring(arg_aircraftName))
	end

end


local eventsSurvey2 = {
	[world.event.S_EVENT_BIRTH] = true,--
	[world.event.S_EVENT_PLAYER_LEAVE_UNIT] = true,--

	[world.event.S_EVENT_DEAD] = true,--
	[world.event.S_EVENT_LAND] = true,--
	[world.event.S_EVENT_CRASH] = true,--
	[world.event.S_EVENT_PILOT_DEAD] = true,--
	[world.event.S_EVENT_DETAILED_FAILURE] = true,--
	[world.event.S_EVENT_AI_ABORT_MISSION] = true,--
	[world.event.S_EVENT_EMERGENCY_LANDING] = true,--
	[world.event.S_EVENT_KILL] = true,--

}

EventHandler2 = {}
function EventHandler2:onEvent(event)
	if eventsSurvey2[event.id] then
		local idLabel = "inc"
		local current_time = timer.getTime()

		if event and event.id and Info_event and Info_event[tonumber(event.id)] then
			idLabel = tostring(Info_event[tonumber(event.id)])
		end

		if event.id == world.event.S_EVENT_BIRTH and event.initiator then
			local obj_Category = Object.getCategory(event.initiator)

			-- on ignore les statics
			if obj_Category ~= Object.Category.STATIC then
				if event.initiator.getID then
					local unitId = event.initiator:getID()

					if unitId then
						-- init cache
						if not Cache_UnitCategoryByGetID[unitId] then
							Cache_UnitCategoryByGetID[unitId] = {}
						end

						local desc = event.initiator:getDesc()
						if desc and desc.category ~= nil then
							Cache_UnitCategoryByGetID[unitId].category = desc.category
						end
					end
				end

				if event.initiator.getPlayerName and event.initiator.getGroup then
					local playerName = event.initiator:getPlayerName()
					local groupObject = event.initiator:getGroup()

					-- env.info("DCE_EventHandler2 B playerName." .. tostring(playerName))

					if groupObject and groupObject.getID then
						local gpGid = groupObject:getID()
						local flightName = event.initiator:getName()
						local groupName = groupObject:getName()

						if playerName then
							env.info("DCE_EventHandler2 C0. playerName " ..
							tostring(playerName) ..
							" gpGid." .. tostring(gpGid) .. " groupObject." .. tostring(groupObject))

							if gpGid and groupObject then
								env.info("DCE_EventHandler2 C1 playerName S_EVENT_BIRTH. MAKE addFuncs() ")
								AddFuncs(gpGid, groupObject, playerName)

								local desc = event.initiator:getDesc()
								env.info("DCE_EventHandler2 C2. desc" .. tostring(desc))
								if desc and desc.category == Unit.Category.HELICOPTER then
									timer.scheduleFunction(MonitorPlayerAircraftActivity,
										{ "in", playerName, flightName, desc.category, groupObject }, current_time + 1)
								end
							end
						else
							if gpGid and groupObject then
								if not SatusGroupAircraft[groupName] then
									SatusGroupAircraft[groupName] = {
										["spawn"] = false,
										["takeoff"] = false,
										["landing"] = false,
										["task"] = "",
										["waypoints"] = {}, -- suivi des waypoints
									}
								end

								local passEscort = false

								-- if string.find(string.lower(groupName), "escort") then
								-- 	passEscort = true


								-- 	--TODO a supprimer une fois les tests finitos
								-- 	if campL.debug then
								-- 		EWR_ON(flightName)
								-- 	end
								-- end

								if groupObject and passEscort then
									-- local route = DCE_GetRoute(flightName, sideName)
									-- local route = DCE_GetRoute(groupName)
									local route = DCE_GetRoute(groupName)

									
									if route and #route > 0 then
										SatusGroupAircraft[groupName]["waypoints"] = route
										SatusGroupAircraft[groupName]["task"] = "escort"
									end
								end
							end
						end
					end
				end



				if event.initiator then
					local unit = event.initiator
					if unit and unit.getPlayerName and unit:getPlayerName() then
						local name = unit:getPlayerName()
						local uName = unit:getName()
						env.info("DCE_EventHandler2 D Joueur détecté: " .. name .. " (unité: " .. uName .. ")")
						Players[uName] = name
					end
				end
			end

		elseif event.id == world.event.S_EVENT_PLAYER_LEAVE_UNIT then
			-- Quand un joueur quitte un slot
			if event.initiator and event.initiator.getPlayerName then
				local playerName = event.initiator:getPlayerName()

				if playerName and EWR_optionPlayer[playerName] then
					EWR_optionPlayer[playerName] = nil
				end
				-- requestEWRMenuRebuild(gid, groupObject)
			end

		elseif not event.place then
			if event.subPlace then
				if event.initiator and event.initiator.getPlayerName then
					local playerName = event.initiator:getPlayerName()
					local groupObject = event.initiator:getGroup()

					if groupObject and groupObject.getID then
						local gpGid = groupObject:getID() --1300: attempt to index a nil value
						if gpGid and groupObject and playerName then
							env.info("DCE_EventHandler2 E playerName event.subPlace MAKE addFuncs()")
							AddFuncs(gpGid, groupObject, playerName)
						end
					end
				end
			elseif event.id == world.event.S_EVENT_LAND or event.id == world.event.S_EVENT_CRASH or event.id == world.event.S_EVENT_DETAILED_FAILURE or event.id == world.event.S_EVENT_AI_ABORT_MISSION
				or event.id == world.event.S_EVENT_EMERGENCY_LANDING then
				if event.initiator and not event.initiator.getPlayerName then
					local eventVec3 = event.initiator:getPoint()
					local wreckVec3
					if eventVec3 and eventVec3.x then
						wreckVec3 = {
							x = eventVec3.x,
							y = land.getHeight({ x = eventVec3.x, y = eventVec3.z }),
							z = eventVec3.z,
						}
						env.info("DCE_GroundDamagedFlyingMachine F1 wreckVec3 alti " .. tostring(wreckVec3.y))
					end

					if wreckVec3.y <= 100 then
						env.info("DCE_GroundDamagedFlyingMachine G getPlayerName detected ? ")

						local name = event.initiator:getName()
						local life = event.initiator:getLife()
						local init_life = event.initiator:getLife0()
						local lifePourcent = 100
						-- local isPlayer = false
						if init_life then
							lifePourcent = life / init_life * 100
						end

						env.info("DCE_GroundDamagedFlyingMachine H2 init_life " ..
						tostring(init_life) .. " life: " .. tostring(life))
						env.info("DCE_GroundDamagedFlyingMachine H3 event.initiator.id_ " ..
						tostring(event.initiator.id_))



						if lifePourcent < 100 and lifePourcent >= 1 then
							env.info("DCE_GroundDamagedFlyingMachine I detected ? event.initiator.id_ " ..
							tostring(event.initiator.id_))

							local crashVec3 = event.initiator:getPoint()
							local typeLand = land.getSurfaceType({ x = crashVec3.x, y = crashVec3.z })

							--TODO ajouter une proximité Base & Farp pour ne pas le faire dessus
							if typeLand ~= land.SurfaceType.WATER and typeLand ~= land.SurfaceType.RUNWAY then
								local Group = event.initiator:getGroup()
								local gpGid = Group:getID()
								local categoryId = event.initiator:getDesc().category

								local countryId = event.initiator:getCountry()
								local countryName = string.lower(country.name[countryId])
								local coalitionId = event.initiator:getCoalition()
								local sideName = CoalitionIdToName[tonumber(coalitionId)]

								local eventData = {
									name = name,
									SurfaceType = typeLand,
									aircraftType = event.initiator:getTypeName(),
									lifePourcent = lifePourcent,
									crashPointVec3 = crashVec3,
									unit = event.initiator,
									gpGid = gpGid,
									idLabel = idLabel,
									categoryId = categoryId,
									coalitionId = coalitionId,
									initiatorMissionID = event.initiator:getID(),
									countryId = countryId,
									countryName = countryName,
									sideName = sideName,
									initiator_id_ = event.initiator.id_,
								}

								if not GroundDamagedFlyingMachine[event.initiator.id_] then GroundDamagedFlyingMachine[event.initiator.id_] = {} end
								table.insert(GroundDamagedFlyingMachine[event.initiator.id_], eventData)

								if campL.debug then
									local logStr = "DamagedFM = " .. TableSerialization(GroundDamagedFlyingMachine, 0)
									local grpnameClean = name:gsub('[%p%c%s]', '_')
									local logFile = io.open(
									PathDCE ..
									"Debug\\" ..
									event.initiator.id_ .. "_" .. grpnameClean ..
									"_" .. "DamagedFM_" .. current_time .. ".lua", "w")
									if logFile then
										logFile:write(logStr)
										logFile:close()
									else
										env.info("DCE_GroundDamagedFlyingMachine: Failed to open log file for writing.")
									end
								end
							end
						end
					end
				end
			end
		elseif event.id == world.event.S_EVENT_DEAD or event.id == world.event.S_EVENT_PILOT_DEAD or event.id == world.event.S_EVENT_KILL then
			local playerName = event.initiator:getPlayerName()
			if playerName then
				local desc = event.initiator:getDesc()
				if desc and desc.category == Unit.Category.HELICOPTER then
					local aircraftName = event.initiator:getName()
					timer.scheduleFunction(MonitorPlayerAircraftActivity,
						{ "out", playerName, aircraftName, desc.category }, current_time + 1)
				end
			end

			--TODO controler si c'est utile
			if event.initiator and event.initiator.id_ then
				for n, damageds in pairs(GroundDamagedFlyingMachine) do
					local toRemove = {} -- Table pour stocker les clés à supprimer

					for initiatorId, damaged in pairs(damageds) do
						env.info("DCE_GroundDamagedFlyingMachine S_EVENT_KILL n: " ..
						n .. " initiatorId: " .. tostring(initiatorId))

						if initiatorId == event.initiator.id_ then
							env.info("DCE_GroundDamagedFlyingMachine S_EVENT_KILL delete initiatorId: " ..
							tostring(initiatorId))
							table.insert(toRemove, initiatorId)
						end
					end

					-- Supprimer les entrées après avoir parcouru la table
					for _, initiatorId in ipairs(toRemove) do
						damageds[initiatorId] = nil
					end
				end
			end
		end
	end
end

world.addEventHandler(EventHandler2)


--/////////////////////////bootstrap (repris tel quel depuis AddCommandRadioF10.lua)
timer.scheduleFunction(hotSpotSAM, nil, timer.getTime() + 0.03) --creation de la table de couverture anti aérienne AMI

timer.scheduleFunction(airRetreat, nil, timer.getTime() + 6)

timer.scheduleFunction(avoidArea, nil, timer.getTime() + 7)

timer.scheduleFunction(EWR_magic, nil, timer.getTime() + 31)

env.info("DCE_Background END OF LOADING")
