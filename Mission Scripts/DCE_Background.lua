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

	local result = math.sqrt(dx * dx + dy * dy + dz * dz)

	-- trace seulement en debug (1 ligne toutes les 5 s par avion sur le pont)
	if campL and campL.debug then
		env.info("DCE_CarrierDeckMonitor.getRelativeSpeed() " ..
		unit:getName() .. " carrier=" .. carrier:getName() .. " relSpeed=" .. string.format("%.2f", result))
	end

	return result
end

-- vérification
function CarrierDeckMonitor.check()
	local dbg = campL and campL.debug

	for name, data in pairs(CarrierDeckMonitor.watch) do
		if data.unit:isExist() and data.carrier:isExist() then
			local relSpeed = CarrierDeckMonitor.getRelativeSpeed(data.unit, data.carrier)

			-- détection début roulage
			if not data.taxiStarted then
				if relSpeed > CarrierDeckMonitor.minRelSpeed then
					data.taxiStarted = true
					env.info("CarrierDeckMonitor taxi started " .. name)
				end

				-- tant que l'avion ne roule pas, on ne surveille rien
				-- on passe simplement à l'unité suivante
			else
				if dbg then
					env.info("DCE_CarrierDeckMonitor.check() A " ..
					name .. " relSpeed=" .. string.format("%.2f", relSpeed) .. " idle=" .. data.idle ..
					" slow=" .. data.slow)
				end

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

				if dbg then
					env.info("DCE_CarrierDeckMonitor.check() B " ..
					name .. " relSpeed=" .. string.format("%.2f", relSpeed) .. " idle=" .. data.idle ..
					" slow=" .. data.slow)
				end

				if data.idle > CarrierDeckMonitor.maxIdleTime or data.slow > CarrierDeckMonitor.maxSlowTime then
					env.info("DCE_CarrierDeckMonitor.check() C " ..
					name ..
					" relSpeed=" ..
					string.format("%.2f", relSpeed) .. " idle=" .. data.idle .. " slow=" .. data.slow .. " => BLOCKED")

					local unit = data.unit

					if unit and unit:isExist() then
						local uName = unit:getName()

						trigger.action.outText(
							"Carrier ops: aircraft " .. uName .. " removed (deck blockage)",
							10
						)

						env.info("CarrierDeckMonitor removed blocked aircraft " .. uName)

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


--/AIR RETREAT************************************************************************************************************AIR RETREAT

--////////////////////////////////////////////////////////////////////////////////////////////
-- AIR RETREAT - repli automatique des ravitailleurs (Tankers) et des AWACS
-- Réécrit le 04/12/2026 après audit. Remplace la version du 27/09/2026, qui :
--   - lisait les pistes radar du camp ADVERSE (Target_tracks[eniSideName]) : le tanker se détectait
--     lui-même dès qu'un radar ennemi le voyait => retraites annoncées sans aucun avion ennemi
--   - construisait la route de repli en modifiant le modèle de mission (MissGroupByName) à partir du WP1
--     (point de décollage ou de spawn) => le tanker coupait le ravitaillement mais ne tournait pas
-- L'ancien code est disponible sur GitHub (les deux anciennes versions ont été retirées du fichier).
--
-- QUI : uniquement les avions ayant l'attribut DCS "Tankers" ou "AWACS", dans les deux camps.
--
-- QUAND (menace avérée, toutes les conditions) :
--   - chasseur ennemi (attribut "Fighters", "Multirole fighters" ou "Interceptors"), en vol
--   - vu par les radars de NOTRE camp : Target_tracks[notre camp], rempli par DCE_GCIscript.lua
--   - à moins de retreatThreatDist du tanker/AWACS
--   - HOT : son vecteur vitesse pointe vers le tanker/AWACS à moins de retreatHotAngle
--   - pendant retreatHotPasses passages de suite (un passage toutes les retreatCycle s)
--
-- FONCTION AWACS / RAVITAILLEUR (essentielle, garantie à chaque route injectée) :
--   Un nouveau plan de vol (setTask Mission) efface les tâches en cours de l'IA. Avant chaque injection, on relit
--   donc TOUTE la route d'origine (tous les WP, pas seulement le poste) pour en extraire :
--     - la tâche de rôle : Tanker ou AWACS (posée directement ou dans un ControlledTask) ;
--       absente de la route d'origine => elle est AJOUTEE quand même (le type DCS est Tanker/AWACS)
--     - les commandes : balise TACAN/ICLS/Link4/ACLS, EPLRS, fréquence radio, indicatif, options
--       (balises recalées sur l'unité leader actuelle, EPLRS sur le groupe actuel)
--       AWACS sans EPLRS dans la route d'origine => EPLRS AJOUTE
--   puis on les remet dans la route injectée (ligne ROLE du log) :
--     repli  WP0 : commandes + AWACS (l'AWACS garde son radar pendant toute la fuite) ; Tanker coupé pendant la fuite
--     repli  WP2 : Tanker remis en service au refuge (orbite au-dessus de la zone amie)
--     retour WP0 : commandes + tâche de rôle, dès le début du retour, puis la route d'origine à partir du poste
--
-- PLAN DE VOL DE REPLI (construit à neuf, le modèle de mission n'est jamais modifié) :
--   WP0 : position actuelle
--   WP1 : à l'opposé de la menace, à vitesse max, pendant retreatLeg1Time secondes
--   WP2 : refuge ami le plus proche du WP1 parmi zone SAM/AAA, grosse base (piste >= retreatMinRunway),
--         porte-avions ; un refuge situé du côté de la menace (à moins de 90° de son relèvement) est exclu ;
--         sans refuge : l'axe opposé à la menace est prolongé de retreatNoRefugeDist
--   orbite en cercle sur le WP2, sans limite de temps
--   => il y a TOUJOURS un plan de repli : au minimum, s'éloigner de l'ennemi
--
-- RETOUR AU POSTE : quand il n'y a plus de chasseur ennemi à moins de retreatThreatDist de l'avion
--   ET de son poste, ou qu'ils sont tous COLD (|angle| >= retreatColdAngle), pendant retreatClearPasses
--   passages de suite, et pas avant la fin du WP1.
--   Poste, dans la route d'origine, par priorité : 1) le premier de deux WP consécutifs nommés "Station"
--   (hippodrome du poste) ; 2) sinon le premier WP portant une tâche Tanker ou AWACS ; 3) sinon une tâche Orbit ;
--   4) sinon le WP le plus proche de l'endroit où le repli a commencé (hors décollage / atterrissage).
--   La route d'origine est recopiée à partir de ce WP (atterrissage conservé).
--
-- CONVENTION DE NOMMAGE : variables/fonctions globales => Majuscule au début ; locales => minuscule au début.
--
-- ATTENTION : la commande radio joueur "Urgent_Refueling" (ReFueling, DCE_RadioF10.lua) pose elle aussi un plan
--   de vol sur le tanker ; un repli écrase ce plan, et un appel joueur pendant un repli écrase le repli.
--
-- ANNONCE : uniquement aux joueurs/clients du même camp à moins de retreatAnnounceDist du tanker/AWACS,
--   quand la manoeuvre est vraiment lancée (et au retour au poste / retour à la base).
--   PREAVIS : un joueur à moins de retreatPlayerDist (ravitaillement possible) reçoit "dans 10 s" puis "dans 5 s",
--   et la manoeuvre est retardée de retreatPlayerDelay secondes.
--
-- INTERRUPTEUR DCE_AIR_RETREAT (modifiable en cours de mission par un "do script") :
--   "OFF" : ne fait rien
--   "LOG" : tout est calculé et tracé (y compris la route de repli), mais AUCUNE annonce ni manoeuvre
--   "ON"  : actif
--
-- LOGS : chercher "DCE_RETREAT" dans dcs.log
--   toujours : CONFIG, MODE, CAND (nouveau tanker/AWACS suivi, avec sa fonction lue dans la route d'origine),
--              TYPE (type classé chasseur ou non), HOT, TRIGGER, POINT, ROUTE (résumé de chaque WP injecté, tâches
--              imbriquées détaillées, ex. ControlledTask>Orbit, WrappedAction>ActivateBeacon), ROLE (fonction
--              AWACS/Tanker et commandes remises, et sur quel WP), POSTE, SIMUL, ANNONCE, CHECK (position, cap,
--              et hasTask : l'IA a-t-elle une tâche), RESTORE, END, ERROR, REFUGES
--   si DCE_AIR_RETREAT_DEBUG = true : PASS (résumé de chaque passage), TRK (piste ignorée ou retenue,
--              avec la raison, loggué au changement), CLEAR (attente avant retour au poste),
--              DUMP : plans de vol COMPLETS écrits dans <campagne>\Debug\ :
--                DCE_RETREAT_<groupe>_<temps>_origin.lua  (route d'origine du modèle de mission)
--                DCE_RETREAT_<groupe>_<temps>_retreat.lua (plan de repli injecté)
--                DCE_RETREAT_<groupe>_<temps>_return.lua  (plan de retour au poste injecté)
--              (en mode LOG, les plans sont construits et écrits aussi, sans être injectés)
--////////////////////////////////////////////////////////////////////////////////////////////

-- ===================== REGLAGES (à modifier ici) =====================
DCE_AIR_RETREAT = "ON"              -- "OFF" / "LOG" / "ON"
DCE_AIR_RETREAT_DEBUG = false       -- true : logs détaillés (PASS, TRK, CLEAR) + écriture des plans de vol complets (DUMP)

local retreatCycle = 10             -- secondes entre deux passages
local retreatThreatDist = 60000     -- m : distance max d'une menace
local retreatHotAngle = 30          -- degrés : la menace est HOT en dessous
local retreatColdAngle = 135        -- degrés : la menace est COLD au dessus
local retreatHotPasses = 3          -- passages HOT de suite avant de déclencher
local retreatClearPasses = 3        -- passages sans menace (ou menaces COLD) de suite avant le retour au poste
local retreatTrackAge = 30          -- s : âge max d'une piste radar
local retreatLeg1Time = 180         -- s : durée de la fuite à l'opposé de la menace
local retreatNoRefugeDist = 50000   -- m : prolongement de l'axe de fuite si aucun refuge
local retreatMaxRefugeDist = 150000 -- m : un refuge plus loin que ça (du WP1 de fuite) est ignoré
local retreatMinRunway = 2400       -- m : longueur de piste mini pour une "grosse base"
local retreatAnnounceDist = 50000   -- m : joueur/client du même camp à moins de cette distance => reçoit les annonces
local retreatPlayerDist = 5000      -- m : joueur très proche du tanker => préavis 10 s puis 5 s, manoeuvre retardée
local retreatPlayerDelay = 10       -- s : retard de la manoeuvre si un joueur est proche
local retreatInjectSpacing = 2      -- s : écart minimal entre deux injections de plan de vol (tous tankers/AWACS confondus)
local retreatInjectMaxWait = 30     -- s : attente maximale dans la file d'injection
local retreatOrbitSpeed = 160       -- m/s : vitesse de l'orbite au refuge (bornée par la vitesse max du type)
local retreatFighterAttr = { "Fighters", "Multirole fighters", "Interceptors" }
local retreatTestMenu = false       -- true : menu F10 "DCE test retreat" (repli simulé pour tous les tankers/AWACS du camp)
local retreatTestDuration = 600     -- s : durée d'un repli simulé (10 min)
local retreatReliefMargin = 300     -- s : fin de service passée ou à moins de 5 min => l'avion rentre à sa base
-- ======================================================================

local retTag = "DCE_RETREAT "
local retPass = 0
local retLastMode = nil
local retState = {}         -- [gid] = état du repli en cours (nil = pas de repli)
local retHot = {}           -- [gid] = { [nom unité menace] = nombre de passages HOT de suite }
local retKnown = {}         -- [gid] = true : candidat déjà annoncé dans le log
local retTrkState = {}      -- [camp|piste] = dernière raison logguée (log au changement)
local retFighterByType = {} -- [typeName] = true/false
local retRoleByType = {}    -- [typeName] = "TANKER" / "AWACS" / false
local retRefugeLogged = {}  -- [camp] = true : liste des refuges déjà logguée une fois
local retNextInject = 0     -- temps du prochain créneau libre pour injecter un plan de vol (file d'attente)

local function retLog(txt)
	env.info(retTag .. txt)
end

local function retDbg(txt)
	if DCE_AIR_RETREAT_DEBUG then
		env.info(retTag .. txt)
	end
end

-- nombre -> texte arrondi, sans planter sur nil ni NaN
local function retFmt(n)
	if type(n) ~= "number" then return tostring(n) end
	if n ~= n then return "NaN" end
	return string.format("%.0f", n)
end

local function retErrorHandler(err)
	if debug and debug.traceback then
		return debug.traceback(tostring(err), 2)
	end
	return tostring(err)
end

-- copie complète d'une table (le modèle de mission ne doit jamais être modifié)
local function retCopy(t)
	if type(t) ~= "table" then return t end
	local c = {}
	for k, v in pairs(t) do c[k] = retCopy(v) end
	return c
end

local function retDist(ax, ay, bx, by)
	local dx = ax - bx
	local dy = ay - by
	return math.sqrt(dx * dx + dy * dy)
end

-- angle en degrés (0 à 180) entre deux vecteurs 2D ; nil si l'un des deux est nul
local function retAngle(ax, ay, bx, by)
	local ma = math.sqrt(ax * ax + ay * ay)
	local mb = math.sqrt(bx * bx + by * by)
	if ma < 0.0001 or mb < 1 then return nil end
	local c = (ax * bx + ay * by) / (ma * mb)
	if c > 1 then c = 1 elseif c < -1 then c = -1 end
	return math.deg(math.acos(c))
end

-- cap (degrés, 0 = nord, sens horaire) d'un vecteur 2D (x = nord, y = est)
local function retCap(vx, vy)
	local h = math.deg(math.atan2(vy, vx))
	if h < 0 then h = h + 360 end
	return h
end

-- aspect de la menace vis-à-vis d'un point : 0° = elle pointe droit dessus, 180° = elle lui tourne le dos
-- on prend son vecteur vitesse ; s'il est trop faible, l'orientation de son nez
local function retAspect(th, px, py)
	local hx, hy = th.vx, th.vy
	if math.sqrt(hx * hx + hy * hy) < 30 then
		hx, hy = th.nx, th.ny
	end
	return retAngle(hx, hy, px - th.x, py - th.y)
end

-- rôle de l'avion : "TANKER", "AWACS" ou nil (décidé une fois par type)
local function retRole(unit)
	local typeName = unit:getTypeName()
	if retRoleByType[typeName] == nil then
		local role = false
		local desc = getCachedDesc(unit)
		local attr = desc and desc.attributes
		if attr then
			if attr["AWACS"] then
				role = "AWACS"
			elseif attr["Tankers"] then
				role = "TANKER"
			end
		end
		retRoleByType[typeName] = role
	end
	return retRoleByType[typeName] or nil
end

-- l'unité est-elle un chasseur ? (décidé une fois par type, loggué)
local function retIsFighter(unit)
	local typeName = unit:getTypeName()
	if retFighterByType[typeName] == nil then
		local ok, why = false, "aucun attribut chasseur"
		local desc = getCachedDesc(unit)
		local attr = desc and desc.attributes
		if not desc or desc.category ~= Unit.Category.AIRPLANE then
			why = "pas un avion"
		elseif attr then
			for _, a in ipairs(retreatFighterAttr) do
				if attr[a] then
					ok, why = true, "attribut " .. a
					break
				end
			end
		end
		retFighterByType[typeName] = ok
		retLog("TYPE '" .. tostring(typeName) .. "' chasseur : " .. (ok and "OUI" or "non") .. " (" .. why .. ")")
	end
	return retFighterByType[typeName]
end

-- un joueur est-il dans ce groupe ? (on ne réécrit jamais le plan de vol d'un joueur)
local function retHasPlayer(gp)
	for _, u in ipairs(gp:getUnits() or {}) do
		if u and u:isExist() and u.getPlayerName and u:getPlayerName() then return true end
	end
	return false
end

-- premier avion vivant du groupe
local function retLeader(gp)
	local units = gp:getUnits() or {}
	for _, u in ipairs(units) do
		if u and u:isExist() then return u end
	end
	return nil
end

-- nom lisible d'une tâche, imbrication comprise : ControlledTask>Orbit, WrappedAction>ActivateBeacon, ...
local function retTaskTxt(t)
	if type(t) ~= "table" then return "?" end
	local txt = tostring(t.id)
	local prm = t.params
	if t.id == "ControlledTask" and prm and prm.task then
		txt = txt .. ">" .. tostring(prm.task.id)
	elseif t.id == "WrappedAction" and prm and prm.action then
		txt = txt .. ">" .. tostring(prm.action.id)
		if prm.action.id == "Option" and prm.action.params then
			txt = txt .. "(" .. tostring(prm.action.params.name) .. "=" .. tostring(prm.action.params.value) .. ")"
		end
	end
	if t.enabled == false then txt = txt .. "(DESACTIVEE)" end
	return txt
end

-- résumé d'une route pour le log : n°, nom, type, x, y, alt, vitesse, tâches
local function retRouteTxt(points)
	local txt = ""
	for i, p in ipairs(points) do
		local ids = ""
		local tasks = p.task and p.task.params and p.task.params.tasks
		for _, t in ipairs(tasks or {}) do
			ids = ids .. retTaskTxt(t) .. " "
		end
		txt = txt .. " | WP" .. (i - 1) .. " '" .. tostring(p.name) .. "' " .. tostring(p.type) ..
			" x=" .. retFmt(p.x) .. " y=" .. retFmt(p.y) .. " alt=" .. retFmt(p.alt) ..
			" v=" .. retFmt(p.speed) .. " taches[" .. ids .. "]"
	end
	return txt
end

-- waypoint "Turning Point" simple
local function retWpt(x, y, alt, speed, tasks, name)
	return {
		x = x,
		y = y,
		alt = alt,
		alt_type = "BARO",
		type = "Turning Point",
		action = "Turning Point",
		speed = speed,
		speed_locked = true,
		ETA_locked = false,
		formation_template = "",
		name = name,
		task = { id = "ComboTask", params = { tasks = tasks or {} } },
	}
end


local retDebugDirDone = false -- dossier Debug créé (ou tenté) une fois

-- écrit un plan de vol COMPLET dans <campagne>\Debug\ (DEBUG uniquement) ; une erreur ici ne bloque jamais le repli
local function retDump(gpName, kind, tbl)
	if not DCE_AIR_RETREAT_DEBUG then return end
	if not (io and PathDCE and TableSerialization) then
		retLog("DUMP impossible (io, PathDCE ou TableSerialization absent)")
		return
	end
	local ok, err = pcall(function()
		if not retDebugDirDone then
			retDebugDirDone = true
			if lfs and lfs.mkdir then
				pcall(lfs.mkdir, PathDCE .. "Debug")
			end
		end
		local clean = (string.gsub(tostring(gpName), "[%p%c%s]", "_"))
		local fileName = PathDCE ..
		"Debug\\DCE_RETREAT_" .. clean .. "_" .. retFmt(timer.getTime()) .. "_" .. kind .. ".lua"
		local f = io.open(fileName, "w")
		if not f then
			retLog("ERROR DUMP : ouverture impossible " .. fileName)
			return
		end
		f:write(kind .. " = " .. TableSerialization(tbl, 0))
		f:close()
		retLog("DUMP '" .. tostring(gpName) .. "' " .. kind .. " -> " .. fileName)
	end)
	if not ok then retLog("ERROR DUMP : " .. tostring(err)) end
end


--==================== FONCTION AWACS / RAVITAILLEUR ====================

-- commandes à remettre après chaque nouveau plan de vol (WrappedAction > action.id)
local retCmdActions = {
	ActivateBeacon = true,
	ActivateICLS = true,
	ActivateLink4 = true,
	ActivateACLS = true,
	EPLRS = true,
	SetFrequency = true,
	SetFrequencyForUnit = true,
	SetCallsign = true,
	SetInvisible = true,
	SetImmortal = true,
	Option = true,
}
local retBeaconActions = { ActivateBeacon = true, ActivateICLS = true, ActivateLink4 = true, ActivateACLS = true }

-- relit TOUTE la route d'origine et en extrait la fonction de l'avion
-- retourne { roleId = "Tanker"/"AWACS", roleTask, roleFrom, cmds = {[clé] = tâche}, cmdFrom = {[clé] = WP}, cmdOrder }
local function retCollectFunction(gp, unit, role)
	local gpName = gp:getName()
	local fn = {
		roleId = (role == "AWACS") and "AWACS" or "Tanker",
		roleTask = nil,
		roleFrom = nil,
		cmds = {},
		cmdFrom = {},
		cmdOrder = {},
	}

	local tpl = MissGroupByName and MissGroupByName[gpName]
	local pts = tpl and tpl.route and tpl.route.points
	if type(pts) ~= "table" then pts = {} end

	for wpN, p in ipairs(pts) do
		local tasks = p.task and p.task.params and p.task.params.tasks
		if type(tasks) == "table" then
			for _, t in ipairs(tasks) do
				if type(t) == "table" and t.enabled ~= false then
					local prm = t.params
					local inner = (t.id == "ControlledTask" and prm and prm.task) or nil
					if t.id == fn.roleId or (inner and inner.id == fn.roleId) then
						-- tâche de rôle : reprise SANS condition d'arrêt (une heure de fin déjà passée l'annulerait)
						if not fn.roleTask then
							local src = inner or t
							fn.roleTask = { enabled = true, auto = false, id = fn.roleId, params = retCopy(src.params or
							{}) }
							fn.roleFrom = "WP" .. wpN
						end
					elseif t.id == "WrappedAction" and prm and prm.action and retCmdActions[prm.action.id] then
						local a = prm.action
						local key = a.id
						if a.id == "Option" and a.params then key = "Option_" .. tostring(a.params.name) end
						if not fn.cmds[key] then table.insert(fn.cmdOrder, key) end
						fn.cmds[key] = retCopy(t) -- la dernière valeur rencontrée sur la route l'emporte
						fn.cmdFrom[key] = "WP" .. wpN
					end
				end
			end
		end
	end

	-- garanties : la fonction du type est toujours présente, même si la route d'origine ne la porte pas
	if not fn.roleTask then
		fn.roleTask = { enabled = true, auto = false, id = fn.roleId, params = {} }
		fn.roleFrom = "AJOUTEE (absente de la route d'origine)"
	end
	if fn.roleId == "AWACS" and not fn.cmds["EPLRS"] then
		fn.cmds["EPLRS"] = {
			enabled = true,
			auto = false,
			id = "WrappedAction",
			params = { action = { id = "EPLRS", params = { value = true, groupId = gp:getID() } } },
		}
		fn.cmdFrom["EPLRS"] = "AJOUTEE"
		table.insert(fn.cmdOrder, "EPLRS")
	end

	-- balises recalées sur le leader actuel (le n°1 d'origine a pu être abattu), EPLRS sur le groupe actuel
	for _, key in ipairs(fn.cmdOrder) do
		local a = fn.cmds[key].params.action
		if retBeaconActions[a.id] and type(a.params) == "table" and a.params.unitId then
			a.params.unitId = tonumber(unit:getID()) or unit:getID() -- DCS attend un nombre (getID peut rendre un texte)
		elseif a.id == "EPLRS" and type(a.params) == "table" then
			a.params.groupId = gp:getID()
		end
	end

	return fn
end

-- texte de la fonction lue, pour les logs
local function retFunctionTxt(fn)
	local txt = fn.roleId .. " (" .. tostring(fn.roleFrom) .. ") | commandes :"
	if #fn.cmdOrder == 0 then txt = txt .. " aucune" end
	for _, key in ipairs(fn.cmdOrder) do
		txt = txt .. " " .. retTaskTxt(fn.cmds[key]) .. "(" .. tostring(fn.cmdFrom[key]) .. ")"
	end
	return txt
end

-- liste de tâches d'un WP : commandes (si withCmds), tâche de rôle (si withRole), puis tâches en plus
-- beaconOff = true : aucune balise remise, et une commande DeactivateBeacon ajoutée (avion qui rentre à sa base)
local function retMakeTasks(fn, withCmds, withRole, extra, beaconOff)
	local list = {}
	if withCmds then
		for _, key in ipairs(fn.cmdOrder) do
			local a = fn.cmds[key].params.action
			if not (beaconOff and retBeaconActions[a.id]) then
				list[#list + 1] = retCopy(fn.cmds[key])
			end
		end
	end
	if beaconOff then
		list[#list + 1] = {
			enabled = true,
			auto = false,
			id = "WrappedAction",
			params = { action = { id = "DeactivateBeacon", params = {} } }
		}
	end
	if withRole then
		list[#list + 1] = retCopy(fn.roleTask)
	end
	for _, t in ipairs(extra or {}) do
		list[#list + 1] = t
	end
	for i, t in ipairs(list) do
		t.number = i
		t.enabled = true
	end
	return list
end


--==================== DETECTION ====================

-- chasseurs ennemis en vol, vus par les radars du camp sideName
-- retourne la liste des menaces (une entrée par avion) et le nombre de pistes fraîches
local function retBuildThreats(sideName, sideNum, now)
	local threats = {}
	local nFresh = 0
	local tracks = Target_tracks and Target_tracks[sideName]
	if type(tracks) ~= "table" then return threats, nFresh end

	for trackName, trk in pairs(tracks) do
		local reason
		if type(trk) ~= "table" or type(trk.time) ~= "number" then
			reason = "piste invalide"
		elseif trk.time < now - retreatTrackAge then
			reason = "piste trop vieille (plus de " .. retreatTrackAge .. " s sans detection)"
		else
			nFresh = nFresh + 1
			local grp = Group.getByName(trackName)
			if not grp or not grp:isExist() then
				reason = "groupe introuvable"
			else
				local grpSide = grp:getCoalition()
				if grpSide == sideNum then
					reason = "AMI (meme camp) : ignore"
				elseif grpSide == coalition.side.NEUTRAL then
					reason = "neutre : ignore"
				else
					local nF, nGround, nOther = 0, 0, 0
					for _, u in ipairs(grp:getUnits() or {}) do
						if u and u:isExist() and u:isActive() then
							if not retIsFighter(u) then
								nOther = nOther + 1
							elseif not u:inAir() then
								nGround = nGround + 1
							else
								local p = u:getPoint()
								local v = u:getVelocity()
								local pos = u:getPosition()
								threats[#threats + 1] = {
									name = u:getName(),
									typeName = u:getTypeName(),
									group = trackName,
									x = p.x,
									y = p.z,
									vx = v.x,
									vy = v.z,
									nx = pos.x.x,
									ny = pos.x.z,
								}
								nF = nF + 1
							end
						end
					end
					if nF > 0 then
						reason = "MENACE : " .. nF .. " chasseur(s) en vol"
					elseif nGround > 0 then
						reason = "chasseurs AU SOL : ignore"
					elseif nOther > 0 then
						reason = "pas un chasseur (" .. nOther .. " avion(s)) : ignore"
					else
						reason = "groupe vide (avions abattus ou inactifs) : ignore"
					end
				end
			end
		end

		local key = sideName .. "|" .. tostring(trackName)
		if retTrkState[key] ~= reason then
			retDbg("TRK " .. sideName .. " '" .. tostring(trackName) .. "' : " .. reason)
			retTrkState[key] = reason
		end
	end

	return threats, nFresh
end


--==================== POSTE ET REFUGES ====================

local retRoleTasks = { Tanker = true, AWACS = true }
local retOrbitTasks = { Orbit = true }

-- cherche (récursivement) dans une tâche de waypoint une tâche dont l'id est dans la liste ids
local function retFindTask(t, ids, depth)
	if type(t) ~= "table" or depth > 8 then return nil end
	if type(t.id) == "string" and ids[t.id] then return t.id end
	for _, v in pairs(t) do
		if type(v) == "table" then
			local id = retFindTask(v, ids, depth + 1)
			if id then return id end
		end
	end
	return nil
end

-- poste d'origine dans la route du modèle de mission, par ordre de priorité :
--   1) deux WP consécutifs nommés "Station" (début et fin de l'hippodrome du poste) : poste = le premier
--   2) sinon le premier WP qui porte une tâche Tanker ou AWACS
--   3) sinon le premier WP qui porte une tâche Orbit
-- retourne index, raison, x, y (ou nil si introuvable)
local function retFindPost(gpName)
	local tpl = MissGroupByName and MissGroupByName[gpName]
	local pts = tpl and tpl.route and tpl.route.points
	if type(pts) ~= "table" then return nil end
	for i = 1, #pts - 1 do
		if pts[i].name == "Station" and pts[i + 1].name == "Station" then
			return i, "Station", pts[i].x, pts[i].y
		end
	end
	for i, p in ipairs(pts) do
		local id = retFindTask(p.task, retRoleTasks, 0)
		if id then return i, "tache " .. id .. ", pas de paire Station", p.x, p.y end
	end
	for i, p in ipairs(pts) do
		local id = retFindTask(p.task, retOrbitTasks, 0)
		if id then return i, "tache " .. id .. ", pas de paire Station", p.x, p.y end
	end
	return nil
end

-- grosse base amie (aérodrome de notre coalition, piste assez longue), sinon nil
local function retBaseInfo(ab, sideNum)
	if not ab or not ab:isExist() or ab:getCoalition() ~= sideNum then return nil end
	local desc = ab:getDesc()
	if not desc or desc.category ~= Airbase.Category.AIRDROME then return nil end
	local maxLen = 0
	local rws = ab.getRunways and ab:getRunways()
	for _, rw in ipairs(rws or {}) do
		if type(rw.length) == "number" and rw.length > maxLen then maxLen = rw.length end
	end
	if maxLen < retreatMinRunway then return nil end
	local p = ab:getPoint()
	return { x = p.x, y = p.z, kind = "base '" .. tostring(ab:getName()) .. "' (piste " .. retFmt(maxLen) .. " m)" }
end

-- tous les refuges amis possibles : zones SAM/AAA, grosses bases, porte-avions
local function retFindRefuges(sideName, sideNum)
	local list = {}
	local nZone, nBase, nCV = 0, 0, 0

	-- zones SAM / AAA amies
	local gt = campL and campL.groundthreats and campL.groundthreats[sideName]
	if type(gt) == "table" then
		for _, c in pairs(gt) do
			if type(c) == "table" and type(c.x) == "number" and type(c.y) == "number" and type(c.class) == "string" then
				local cl = string.upper(c.class)
				if string.find(cl, "SAM", 1, true) or string.find(cl, "AAA", 1, true) then
					list[#list + 1] = { x = c.x, y = c.y, kind = "zone " .. c.class }
					nZone = nZone + 1
				end
			end
		end
	end

	-- grosses bases amies
	for _, ab in ipairs(world.getAirbases() or {}) do
		local ok, info = pcall(retBaseInfo, ab, sideNum)
		if ok and info then
			list[#list + 1] = info
			nBase = nBase + 1
		elseif not ok then
			retLog("ERROR lecture d'une base : " .. tostring(info))
		end
	end

	-- porte-avions amis (liste DCE_carriers construite au chargement par DCE_RadioF10.lua)
	for _, cv in ipairs(DCE_carriers or {}) do
		local u = cv.name and Unit.getByName(cv.name)
		if u and u:isExist() and u:getCoalition() == sideNum then
			local p = u:getPoint()
			list[#list + 1] = { x = p.x, y = p.z, kind = "porte-avions '" .. tostring(cv.name) .. "'" }
			nCV = nCV + 1
		end
	end

	if not retRefugeLogged[sideName] then
		retRefugeLogged[sideName] = true
		retLog("REFUGES " .. sideName .. " : zones SAM/AAA " .. nZone .. ", grosses bases " .. nBase ..
			", porte-avions " .. nCV)
	end

	return list
end


--==================== RELEVE DES TANKERS / AWACS ====================
-- Deux avions peuvent se relever sur le même poste (même TACAN, même fréquence radio) : le descendant coupe tout et
-- rentre, le montant prend sa place. Après une menace, on ne remet en service QUE le bon :
--   - fin de service passée (ou dans moins de retreatReliefMargin s) => il rentre à sa base
--   - partenaire en vol sur le même TACAN et/ou la même fréquence radio (jamais sur la position : les patterns
--     étagés en altitude sont presque tous au même endroit) => le poste revient à celui dont la fin de service est
--     la plus tardive (le montant) ; horaires inconnus ou égaux => à celui qui a le plus de carburant ; l'autre rentre
--   - sinon => il reprend son poste
-- Rentrer à la base = la FIN de la route d'origine (après le poste) telle que DCE l'a construite : rien n'est
-- inventé, donc les bases virtuelles (cercle bas, atterrissage constaté au carburant restant) restent gérées par DCE.
-- Logs : lignes "DCE_RETREAT RELEVE ..."

-- horaire de service prévu : début = ETA du WP de poste ; fin = heure de fin (stopCondition.time) de la tâche
-- Tanker/AWACS/Orbit de ce WP, sinon ETA du 2e WP "Station" ; nil si introuvable
local function retServiceWindow(gpName)
	local tpl = MissGroupByName and MissGroupByName[gpName]
	local pts = tpl and tpl.route and tpl.route.points
	if type(pts) ~= "table" then return nil, nil end
	local idx, why = retFindPost(gpName)
	if not idx or not pts[idx] then return nil, nil end
	local p = pts[idx]
	local startT = tonumber(p.ETA)
	local endT
	local tasks = p.task and p.task.params and p.task.params.tasks
	for _, t in pairs(tasks or {}) do
		local inner = type(t) == "table" and t.id == "ControlledTask" and t.params and t.params.task
		local stop = inner and t.params.stopCondition and tonumber(t.params.stopCondition.time)
		if stop and (inner.id == "Tanker" or inner.id == "AWACS" or inner.id == "Orbit") then
			if not endT or stop > endT then endT = stop end
		end
	end
	if not endT and why == "Station" and pts[idx + 1] then
		endT = tonumber(pts[idx + 1].ETA)
	end
	return startT, endT
end

-- clés de relève : canal TACAN (ex. "9Y", lu dans la balise de la route) et fréquence radio du groupe
local function retReliefKeys(gpName, fn)
	local tacan, radio
	local b = fn.cmds["ActivateBeacon"]
	local a = b and b.params and b.params.action and b.params.action.params
	if type(a) == "table" and a.channel then
		tacan = tostring(a.channel) .. tostring(a.modeChannel or "")
	end
	local tpl = MissGroupByName and MissGroupByName[gpName]
	if tpl and tonumber(tpl.frequency) then
		radio = string.format("%.3f", tonumber(tpl.frequency)) .. "/" .. tostring(tpl.modulation or 0)
	end
	return tacan, radio
end

-- l'avion doit-il tenir le poste (true) ou rentrer à sa base (false) ? retourne la décision et le texte du log
local function retDecideStation(gp, unit, fn, now)
	local gpName = gp:getName()
	local startT, endT = retServiceWindow(gpName)
	local tacan, radio = retReliefKeys(gpName, fn)
	local myFuel = unit:getFuel() or 0
	local txt = "horaire debut=" .. retFmt(startT) .. " fin=" .. retFmt(endT) .. " t=" .. retFmt(now) ..
		" | tacan=" .. tostring(tacan) .. " radio=" .. tostring(radio) .. " carburant=" .. retFmt(myFuel * 100) .. "%"

	if endT and now >= endT - retreatReliefMargin then
		return false,
			txt .. " | fin de service passee ou dans moins de " .. retreatReliefMargin .. " s : RENTRE A SA BASE"
	end
	if not tacan and not radio then
		return true, txt .. " | ni TACAN ni frequence connus : pas de releve possible, reprend son poste"
	end

	local active, why = true, "aucun partenaire en vol sur ce TACAN / cette frequence : reprend son poste"
	local partners = ""
	for _, og in pairs(coalition.getGroups(unit:getCoalition(), Group.Category.AIRPLANE) or {}) do
		if og and og:isExist() and og:getID() ~= gp:getID() then
			local ou = retLeader(og)
			local orole = ou and retRole(ou)
			if orole and ou:isActive() and ou:inAir() then
				local ofn = retCollectFunction(og, ou, orole)
				local otacan, oradio = retReliefKeys(og:getName(), ofn)
				if (tacan and otacan == tacan) or (radio and oradio == radio) then
					local _, oEnd = retServiceWindow(og:getName())
					local oFuel = ou:getFuel() or 0
					partners = partners .. " | partenaire '" .. og:getName() .. "' fin=" .. retFmt(oEnd) ..
						" carburant=" .. retFmt(oFuel * 100) .. "%"
					if oEnd and now >= oEnd - retreatReliefMargin then
						partners = partners .. " (en fin de service, ne compte pas)"
					elseif endT and oEnd and oEnd ~= endT then
						if oEnd > endT then
							active, why = false, "le partenaire finit plus tard (c'est le montant) : RENTRE A SA BASE"
						elseif active then
							why = "finit plus tard que son partenaire (c'est le montant) : reprend son poste"
						end
					else
						if oFuel > myFuel then
							active, why = false,
								"horaires inconnus ou egaux, le partenaire a plus de carburant : RENTRE A SA BASE"
						elseif active then
							why =
							"horaires inconnus ou egaux, a plus de carburant que son partenaire : reprend son poste"
						end
					end
				end
			end
		end
	end
	return active, txt .. partners .. " | " .. why
end

-- fin de la route d'origine après le poste (après la paire "Station"), recopiée telle quelle ; retourne points, 1er WP
local function retBaseTail(gpName)
	local tpl = MissGroupByName and MissGroupByName[gpName]
	local pts = tpl and tpl.route and tpl.route.points
	if type(pts) ~= "table" or #pts == 0 then return nil, nil end
	local idx, why = retFindPost(gpName)
	local from
	if idx and why == "Station" then
		from = idx + 2
	elseif idx then
		from = idx + 1
	end
	if not from or from > #pts then from = #pts end
	-- le WP "Nav" qui suit le poste est à côté du poste (donc vers la menace) : on part directement du "Split"
	-- s'il existe (la coupure de balise du "Nav" est déjà faite par notre WP0)
	for i = from, #pts do
		if pts[i].name == "Split" then
			from = i
			break
		end
	end
	local out = {}
	for i = from, #pts do
		local c = retCopy(pts[i])
		c.ETA_locked = false
		if type(c.type) == "string" and string.find(c.type, "TakeOff", 1, true) then
			c.type = "Turning Point"
			c.action = "Turning Point"
			c.airdromeId = nil
			c.linkUnit = nil
			c.helipadId = nil
		end
		out[#out + 1] = c
	end
	return out, from
end


--==================== CONSTRUCTION DES ROUTES ====================

-- route de repli ; retourne la mission et les infos pour les logs
local function retBuildRetreat(gp, unit, role, th, fn, toBase)
	local p = unit:getPoint()
	local ax, ay, alt = p.x, p.z, p.y
	local desc = getCachedDesc(unit)
	local vmax = desc and desc.speedMax
	if type(vmax) ~= "number" or vmax < 80 then vmax = 220 end
	local sideNum = unit:getCoalition()
	local sideName = CoalitionIdToName[sideNum]

	-- axe de fuite : de la menace vers nous
	local fx, fy = ax - th.x, ay - th.y
	local m = math.sqrt(fx * fx + fy * fy)
	if m < 1 then
		-- menace sur nous : on fuit dans le sens de sa vitesse (on la laisse passer devant), sinon vers le nord
		fx, fy = th.vx, th.vy
		m = math.sqrt(fx * fx + fy * fy)
		if m < 1 then fx, fy, m = 1, 0, 1 end
	end
	fx, fy = fx / m, fy / m

	local leg1 = vmax * retreatLeg1Time
	local wp1x, wp1y = ax + fx * leg1, ay + fy * leg1

	-- refuge le plus proche du WP1, hors du côté de la menace (vu depuis l'avion)
	local best, bestD = nil, nil
	local nRef, nExcl, nFar = 0, 0, 0
	for _, r in ipairs(retFindRefuges(sideName, sideNum)) do
		nRef = nRef + 1
		local ang = retAngle(r.x - ax, r.y - ay, th.x - ax, th.y - ay)
		if ang == nil or ang >= 90 then
			local d = retDist(r.x, r.y, wp1x, wp1y)
			if d > retreatMaxRefugeDist then
				nFar = nFar + 1
			elseif not bestD or d < bestD then
				best, bestD = r, d
			end
		else
			nExcl = nExcl + 1
		end
	end

	local wp2x, wp2y, refugeTxt
	if best then
		wp2x, wp2y = best.x, best.y
		refugeTxt = best.kind .. " a " .. retFmt(bestD / 1000) .. " km du WP1"
	else
		wp2x, wp2y = wp1x + fx * retreatNoRefugeDist, wp1y + fy * retreatNoRefugeDist
		refugeTxt = "AUCUN REFUGE (" .. nRef .. " connus, " .. nExcl .. " du cote de la menace, " .. nFar ..
			" a plus de " .. retFmt(retreatMaxRefugeDist / 1000) .. " km) : axe de fuite prolonge"
	end

	-- WP0 : commandes (balise, radio, EPLRS...) toujours ; AWACS : sa tâche aussi, le radar tourne pendant toute la fuite
	--       Tanker : pas de ravitaillement pendant la fuite à vitesse max
	local isAwacs = (fn.roleId == "AWACS")
	local tasks0 = retMakeTasks(fn, true, isAwacs, nil)

	-- avion qui doit RENTRER (fin de service, ou relevé par un montant) : fuite, puis directement la fin de sa route
	-- d'origine vers sa base ; pas de balise, pas de tâche de rôle
	if toBase then
		local tail, from = retBaseTail(gp:getName())
		if tail and #tail > 0 then
			local points = {
				retWpt(ax, ay, alt, vmax, retMakeTasks(fn, true, false, nil, true), "Retreat WP0"),
				retWpt(wp1x, wp1y, alt, vmax, nil, "Retreat WP1"),
			}
			for _, c in ipairs(tail) do points[#points + 1] = c end
			local info = {
				wp1x = wp1x,
				wp1y = wp1y,
				leg1 = leg1,
				capFuite = retCap(fx, fy),
				refugeTxt = "RENTRE A SA BASE : fin de la route d'origine a partir du WP" .. tostring(from),
				points = points,
			}
			return { id = "Mission", params = { route = { points = points } } }, info
		end
		-- pas de fin de route exploitable : repli normal (refuge), mais sans balise ni tâche de rôle
		tasks0 = retMakeTasks(fn, true, false, nil, true)
	end

	-- WP2 : orbite au refuge ; Tanker : remis en service au refuge (au-dessus de la zone amie)
	local orbitSpeed = math.min(retreatOrbitSpeed, vmax * 0.8)
	local orbit = {
		enabled = true,
		auto = false,
		id = "Orbit",
		params = { altitude = alt, pattern = "Circle", speed = orbitSpeed }
	}
	local tasks2 = retMakeTasks(fn, false, (not isAwacs) and not toBase, { orbit })

	local points = {
		retWpt(ax, ay, alt, vmax, tasks0, "Retreat WP0"),
		retWpt(wp1x, wp1y, alt, vmax, nil, "Retreat WP1"),
		retWpt(wp2x, wp2y, alt, vmax, tasks2, "Retreat WP2"),
	}

	local info = {
		wp1x = wp1x,
		wp1y = wp1y,
		leg1 = leg1,
		capFuite = retCap(fx, fy),
		refugeTxt = refugeTxt,
		points = points,
	}
	return { id = "Mission", params = { route = { points = points } } }, info
end

-- route de retour au poste : position actuelle, puis la route d'origine recopiée à partir du poste
local function retBuildReturn(gpName, unit, st, fn)
	local tpl = MissGroupByName and MissGroupByName[gpName]
	local pts = tpl and tpl.route and tpl.route.points
	if type(pts) ~= "table" or #pts == 0 then return nil, "modele de mission introuvable" end

	local from = st.postIdx
	local why = "poste = WP" .. tostring(from) .. " (" .. tostring(st.postId) .. ")"
	if not from or from > #pts then
		from = #pts
		why = "poste introuvable : retour au dernier WP de la route (atterrissage)"
	end

	local p = unit:getPoint()
	local speed = (type(pts[from].speed) == "number" and pts[from].speed > 0) and pts[from].speed or 200
	-- WP0 : commandes + tâche de rôle remises DES LE DEBUT du retour (sans attendre d'atteindre le poste)
	local points = { retWpt(p.x, p.z, p.y, speed, retMakeTasks(fn, true, true, nil), "Retreat return") }

	for i = from, #pts do
		local c = retCopy(pts[i])
		c.ETA_locked = false
		-- un WP de décollage (le WP1 peut être un point de spawn ou de décollage) devient un simple point tournant
		if c.type == "TakeOffParking" or c.type == "TakeOffParkingHot" or c.type == "TakeOff" or c.type == "TakeOffGround"
			or c.type == "TakeOffGroundHot" then
			c.type = "Turning Point"
			c.action = "Turning Point"
			c.airdromeId = nil
			c.linkUnit = nil
			c.helipadId = nil
		end
		points[#points + 1] = c
	end

	return { id = "Mission", params = { route = { points = points } } }, why
end


--==================== ACTIONS (mode ON) ====================

-- file d'attente des injections : réserve un créneau d'injection pas avant "want" (temps absolu) et au moins
-- retreatInjectSpacing après la précédente injection réservée ; retourne le temps d'injection
-- (priorite = true : on ne fait pas attendre cet avion, les suivants sont décalés après lui)
local function retReserve(want, priorite)
	local at = want
	if not priorite then
		if retNextInject > at then at = retNextInject end
		if at - want > retreatInjectMaxWait then at = want + retreatInjectMaxWait end
	end
	if at + retreatInjectSpacing > retNextInject then retNextInject = at + retreatInjectSpacing end
	return at
end

-- envoie un texte aux joueurs/clients du camp à moins de maxDist du tanker/AWACS ; retourne la liste des noms
local function retTellNear(sideNum, gp, text, maxDist)
	local names = {}
	local u = gp and gp:isExist() and retLeader(gp)
	if not u then return names end
	local p = u:getPoint()
	for _, pUnit in ipairs(coalition.getPlayers(sideNum) or {}) do
		if pUnit and pUnit:isExist() then
			local pp = pUnit:getPoint()
			if retDist(pp.x, pp.z, p.x, p.z) <= maxDist then
				local ok, err = pcall(trigger.action.outTextForUnit, pUnit:getID(), text, 15)
				if ok then
					names[#names + 1] = tostring(pUnit:getPlayerName())
				else
					retLog("ERROR annonce a '" .. tostring(pUnit:getPlayerName()) .. "' : " .. tostring(err))
				end
			end
		end
	end
	return names
end

-- annonce du repli / retour : uniquement aux joueurs proches du tanker/AWACS concerné
local function retAnnounce(sideNum, gp, text)
	local names = retTellNear(sideNum, gp, text, retreatAnnounceDist)
	retLog("ANNONCE camp " .. tostring(CoalitionIdToName[sideNum]) .. " a " .. #names .. " joueur(s) a moins de " ..
		retFmt(retreatAnnounceDist / 1000) ..
		" km" .. (#names > 0 and (" (" .. table.concat(names, ", ") .. ")") or "") ..
		" : " .. text)
end

-- rappel "dans 5 s" aux joueurs encore très proches du tanker (planifié par retStartRetreat)
local function retWarnLast(arg)
	local ok, err = pcall(function()
		local gp = Group.getByName(arg[1])
		local names = retTellNear(arg[2], gp, arg[3] .. ": breaking off in " .. arg[4] .. " seconds", retreatPlayerDist)
		retLog("PREAVIS '" .. arg[1] .. "' : rappel dans " .. arg[4] .. " s a " .. #names .. " joueur(s)")
	end)
	if not ok then retLog("ERROR preavis : " .. tostring(err)) end
	return nil
end

local retCheck -- déclarée ici, définie plus bas (retCheckBody la replanifie)

-- repose une route déjà construite (WP0 recalé sur la position actuelle) ; utilisé quand l'IA l'a ignorée
local function retRepose(gpName, mission, label)
	local gp = Group.getByName(gpName)
	local u = gp and gp:isExist() and retLeader(gp)
	local ctr = gp and gp:isExist() and gp:getController()
	if not u or not ctr then
		retLog("ERROR REPOSE " .. label .. " '" .. gpName .. "' : groupe ou controleur disparu")
		return false
	end
	local p = u:getPoint()
	local pts = mission.params.route.points
	pts[1].x, pts[1].y = p.x, p.z
	Controller.setTask(ctr, mission)
	retLog("REPOSE " .. label .. " '" .. gpName .. "' : la route a ete renvoyee a l'IA")
	return true
end

-- vérifie que l'avion part bien vers sa cible (WP1 du repli, ou poste au retour) et qu'il a une tâche en cours
-- arg = { nom du groupe, x cible, y cible, distance au départ, étiquette, nom de la cible,
--         x/y du 2e point Station (ou nil), mission à reposer si problème (ou nil = contrôle pour info), contrôle final }
-- Si l'avion ne va pas vers sa cible (ni rapproché, ni dans le bon cap) ou n'a plus de tâche : la route est
-- reposée UNE fois, puis un contrôle final 60 s plus tard ; si c'est encore mauvais : ERROR, on n'insiste pas.
local function retCheckBody(arg)
	local gpName, wx, wy, d0, label, target, w2x, w2y = arg[1], arg[2], arg[3], arg[4], arg[5], arg[6], arg[7], arg[8]
	local mission, final = arg[9], arg[10]
	local gp = Group.getByName(gpName)
	local u = gp and gp:isExist() and retLeader(gp)
	if not u then
		retLog("CHECK " .. label .. " '" .. gpName .. "' : groupe disparu")
		return
	end
	local p = u:getPoint()
	local v = u:getVelocity()
	local d = retDist(p.x, p.z, wx, wy)
	local onPattern = false
	if w2x and w2y then
		-- poste en hippodrome (deux WP "Station") : être près de l'un OU l'autre des deux points suffit
		local d2 = retDist(p.x, p.z, w2x, w2y)
		onPattern = (d < 15000 or d2 < 15000)
	end
	local verdict
	if onPattern then
		verdict = "SUR L'HIPPODROME " .. target .. " (OK)"
	elseif d < d0 - 1000 then
		verdict = "SE RAPPROCHE " .. target .. " (OK)"
	elseif d < 5000 then
		verdict = "ARRIVE " .. target .. " (OK)"
	else
		verdict = "NE SE RAPPROCHE PAS " .. target .. " (PROBLEME)"
	end

	local taskTxt = "?"
	local noTask = false
	local ctr = gp:getController()
	if ctr and ctr.hasTask then
		local okT, has = pcall(ctr.hasTask, ctr)
		if okT then
			taskTxt = has and "oui" or "NON (PROBLEME : l'IA n'a plus de tache)"
			noTask = not has
		end
	end

	-- écart entre le cap réel et le cap vers la cible (0 à 180°) : un avion encore en virage n'est pas "en faute"
	local capDiff = math.abs(retCap(v.x, v.z) - retCap(wx - p.x, wy - p.z)) % 360
	if capDiff > 180 then capDiff = 360 - capDiff end
	local problem = noTask or (string.find(verdict, "PROBLEME", 1, true) and capDiff > 45)
	-- un avion encore en virage (ou qui vient de finir son virage) n'est pas "en faute" : on ne le dit PROBLEME que
	-- lorsque la décision de repose est possible (contrôle +90 s)
	if string.find(verdict, "NE SE RAPPROCHE", 1, true) and not (problem and mission) then
		verdict = "EN VIRAGE avant de se rapprocher " .. target .. " (OK)"
	end

	retLog("CHECK " .. label .. " '" .. gpName .. "' : " .. verdict ..
		" | dist " .. retFmt(d / 1000) .. " km (depart " .. retFmt(d0 / 1000) .. " km)" ..
		" | cap " .. retFmt(retCap(v.x, v.z)) .. " (cap vers cible " .. retFmt(retCap(wx - p.x, wy - p.z)) .. ")" ..
		" | vitesse " .. retFmt(math.sqrt(v.x * v.x + v.z * v.z)) .. " m/s alt " .. retFmt(p.y) .. " m" ..
		" | tache en cours : " .. taskTxt .. " | ecart de cap " .. retFmt(capDiff) .. " deg")

	if not mission or not problem then return end
	if final then
		retLog("ERROR CHECK " ..
			label .. " '" .. gpName .. "' : l'IA ignore toujours la route apres une nouvelle pose, " ..
			"on n'insiste pas (voir les DUMP pour la route envoyee)")
		return
	end
	if retRepose(gpName, mission, label) then
		local np = u:getPoint()
		local nd0 = retDist(np.x, np.z, wx, wy)
		timer.scheduleFunction(retCheck,
			{ gpName, wx, wy, nd0, label .. " apres repose +60s", target, w2x, w2y, mission, true },
			timer.getTime() + 60)
	end
end

retCheck = function(arg)
	local ok, err = xpcall(function() retCheckBody(arg) end, retErrorHandler)
	if not ok then retLog("ERROR CHECK : " .. tostring(err)) end
end

-- pose réellement la route de repli (immédiatement ou après le délai joueur)
local function retExecRetreatBody(arg)
	local gpName, mission, sideNum, text, wx, wy, gid = arg[1], arg[2], arg[3], arg[4], arg[5], arg[6], arg[7]
	local st = gid and retState[gid]
	if st then st.execTries = (st.execTries or 0) + 1 end
	local gp = Group.getByName(gpName)
	local u = gp and gp:isExist() and retLeader(gp)
	if not u then
		retLog("ERROR repli '" .. gpName .. "' : groupe disparu avant la manoeuvre")
		return
	end
	local ctr = gp:getController()
	if not ctr then
		retLog("ERROR repli '" .. gpName .. "' : pas de controleur")
		return
	end

	-- la route part de la position au moment du déclenchement : on recale le WP0 sur la position actuelle
	local p = u:getPoint()
	local pts = mission.params.route.points
	pts[1].x, pts[1].y = p.x, p.z

	Controller.setTask(ctr, mission)
	retLog("REPLI POSE '" .. gpName .. "' : route de repli envoyee a l'IA" ..
		((st and st.execTries > 1) and (" (essai " .. st.execTries .. ")") or "") ..
		((st and st.queued and st.queued > 0) and (" | file d'attente +" .. retFmt(st.queued) .. " s") or ""))
	if st then
		st.posed = true
		st.leg1End = timer.getTime() + retreatLeg1Time -- la fuite compte à partir de la pose réelle
	end
	retAnnounce(sideNum, gp, text)

	local d0 = retDist(p.x, p.z, wx, wy)
	timer.scheduleFunction(retCheck, { gpName, wx, wy, d0, "repli +30s", "du WP1" }, timer.getTime() + 30)
	timer.scheduleFunction(retCheck, { gpName, wx, wy, d0, "repli +90s", "du WP1", nil, nil, mission, false },
		timer.getTime() + 90)
end

local function retExecRetreat(arg)
	local ok, err = xpcall(function() retExecRetreatBody(arg) end, retErrorHandler)
	if not ok then retLog("ERROR repli : " .. tostring(err)) end
end


--==================== DECLENCHEMENT ET RETOUR ====================

local function retStartRetreat(gp, unit, role, best, now, forcedUntil)
	local gid = gp:getID()
	local gpName = gp:getName()
	local sideNum = unit:getCoalition()
	local callsign = tostring(unit:getCallsign())
	local th = best.th

	retLog("TRIGGER " .. tostring(CoalitionIdToName[sideNum]) .. " '" .. gpName .. "' " .. role .. " " ..
		tostring(unit:getTypeName()) .. " | menace '" .. th.name .. "' " .. th.typeName .. " (groupe '" .. th.group ..
		"') a " ..
		retFmt(best.d / 1000) .. " km, angle " .. retFmt(best.ang) .. " deg, HOT depuis " .. best.n .. " passages")

	-- fonction AWACS / ravitailleur lue dans TOUTE la route d'origine, remise dans la route de repli
	local fn = retCollectFunction(gp, unit, role)
	local onStation, reliefTxt = retDecideStation(gp, unit, fn, now)
	retLog("RELEVE '" .. gpName .. "' au repli : " .. reliefTxt)
	local mission, info = retBuildRetreat(gp, unit, role, th, fn, not onStation)
	retLog("POINT '" .. gpName .. "' : fuite cap " .. retFmt(info.capFuite) .. " sur " .. retFmt(info.leg1 / 1000) ..
		" km (" .. retreatLeg1Time .. " s a vitesse max), puis refuge : " .. info.refugeTxt)
	retLog("ROUTE '" .. gpName .. "'" .. retRouteTxt(info.points))
	if not onStation then
		retLog("ROLE '" .. gpName .. "' repli : RENTRE A SA BASE, balise coupee (DeactivateBeacon), pas de tache " ..
			fn.roleId .. " | " .. retFunctionTxt(fn))
	elseif fn.roleId == "AWACS" then
		retLog("ROLE '" .. gpName .. "' repli : WP0 = commandes + AWACS (radar actif pendant toute la fuite) | " ..
			retFunctionTxt(fn))
	else
		retLog("ROLE '" .. gpName .. "' repli : WP0 = commandes (Tanker coupe pendant la fuite), WP2 = Tanker remis " ..
			"en service au refuge | " .. retFunctionTxt(fn))
	end
	local tpl = MissGroupByName and MissGroupByName[gpName]
	retDump(gpName, "origin", (tpl and tpl.route) or { erreur = "modele de mission introuvable" })
	retDump(gpName, "retreat", mission)

	local postIdx, postId, postX, postY = retFindPost(gpName)
	if postIdx then
		retLog("POSTE '" .. gpName .. "' : WP" .. postIdx .. " (" .. tostring(postId) .. ") x=" ..
			retFmt(postX) .. " y=" .. retFmt(postY))
	else
		-- pas de tâche de poste dans la route : on reprendra la route au WP le plus proche de l'endroit où le repli
		-- a commencé (hors décollage / atterrissage), pour ne pas renvoyer l'avion se poser
		local pts = tpl and tpl.route and tpl.route.points
		local up = unit:getPoint()
		local bestD
		for i, pt in ipairs(pts or {}) do
			if type(pt.x) == "number" and type(pt.y) == "number" and pt.type ~= "Land"
				and not (type(pt.type) == "string" and string.find(pt.type, "TakeOff", 1, true)) then
				local d = retDist(pt.x, pt.y, up.x, up.z)
				if not bestD or d < bestD then
					bestD, postIdx, postX, postY = d, i, pt.x, pt.y
				end
			end
		end
		if postIdx then
			postId = "WP le plus proche du debut du repli"
			retLog("POSTE '" .. gpName .. "' : pas de tache Tanker/AWACS/Orbit dans la route d'origine, reprise au WP" ..
				postIdx .. " (le plus proche du debut du repli, " .. retFmt(bestD / 1000) .. " km)")
		else
			retLog("POSTE '" .. gpName .. "' : INTROUVABLE (route d'origine sans WP utilisable) : retour = atterrissage")
		end
	end

	local post2X, post2Y
	local tplPts = tpl and tpl.route and tpl.route.points
	if postId == "Station" and tplPts and tplPts[postIdx + 1] then
		post2X, post2Y = tplPts[postIdx + 1].x, tplPts[postIdx + 1].y
	end

	local mode = (DCE_AIR_RETREAT == "ON" or forcedUntil) and "ON" or "SIMUL"
	retState[gid] = {
		mode = mode,
		name = gpName,
		sideNum = sideNum,
		callsign = callsign,
		start = now,
		leg1End = now + retreatLeg1Time,
		clear = 0,
		postIdx = postIdx,
		postId = postId,
		postX = postX,
		postY = postY,
		post2X = post2X,
		post2Y = post2Y,
		posed = false,
		toBase = not onStation, -- rentre à sa base : pas de retour au poste après la menace
	}
	retHot[gid] = nil
	if forcedUntil then
		retState[gid].forcedUntil = forcedUntil
		retLog("SIMULATION F10 '" .. gpName .. "' : repli force jusqu'a t=" .. retFmt(forcedUntil))
	end

	if mode ~= "ON" then
		retLog("SIMUL '" .. gpName .. "' : mode " .. tostring(DCE_AIR_RETREAT) .. ", aucune annonce ni manoeuvre")
		return
	end

	-- joueur de notre camp proche du tanker : prévenu, et la manoeuvre attend un peu
	local delay = 0
	local near = retTellNear(sideNum, gp, callsign .. ": enemy fighters inbound, breaking off in " ..
		retreatPlayerDelay .. " seconds, disconnect now", retreatPlayerDist)
	if #near > 0 then
		delay = retreatPlayerDelay
		retLog("PREAVIS '" ..
			gpName .. "' : " .. #near .. " joueur(s) a moins de " .. retFmt(retreatPlayerDist / 1000) ..
			" km (" .. table.concat(near, ", ") .. ") : manoeuvre dans " .. delay .. " s")
		-- rappel 5 s avant la manoeuvre
		if delay > 5 then
			timer.scheduleFunction(retWarnLast, { gpName, sideNum, callsign, 5 }, timer.getTime() + delay - 5)
		end
	end

	-- file d'attente : jamais deux plans de vol injectés au même instant (joueur proche = prioritaire, il a son préavis)
	local nowT = timer.getTime()
	local want = nowT + delay
	local at = retReserve(want, #near > 0)
	local queued = at - want
	delay = at - nowT

	local text = callsign .. ": enemy fighters inbound, retreating" .. ((not onStation) and ", RTB" or "")
	local arg = { gpName, mission, sideNum, text, info.wp1x, info.wp1y, gid }
	local st = retState[gid]
	st.execArg = arg
	st.execAt = at
	st.queued = queued
	if delay <= 0 then
		-- pose IMMEDIATE (essai du 04/12 : une pose planifiée "à l'instant même" n'a jamais été exécutée par DCS)
		retExecRetreat(arg)
	else
		retLog("REPLI PROGRAMME '" .. gpName .. "' dans " .. retFmt(delay) .. " s (" ..
			(#near > 0 and "joueur proche" or "") .. ((#near > 0 and queued > 0) and ", " or "") ..
			(queued > 0 and ("file d'attente +" .. retFmt(queued) .. " s") or "") .. ")")
		timer.scheduleFunction(retExecRetreat, arg, at)
	end
end

-- injection du plan de retour (au poste ou à la base), éventuellement différée par la file d'attente
local function retExecReturnBody(arg)
	local gpName, mission, sideNum, callsign, onStation = arg[1], arg[2], arg[3], arg[4], arg[5]
	local postX, postY, post2X, post2Y, gid, queued = arg[6], arg[7], arg[8], arg[9], arg[10], arg[11]
	if gid and retState[gid] then
		retLog("RESTORE '" .. gpName .. "' annule : une nouvelle menace a relance un repli entre-temps")
		return
	end
	local gp = Group.getByName(gpName)
	local u = gp and gp:isExist() and retLeader(gp)
	local ctr = gp and gp:isExist() and gp:getController()
	if not u or not ctr then
		retLog("ERROR RESTORE '" .. gpName .. "' : " .. (u and "pas de controleur" or "groupe disparu avant l'injection"))
		return
	end
	-- la route part de la position au moment de l'injection (la file d'attente a pu retarder)
	local p = u:getPoint()
	local pts = mission.params.route.points
	pts[1].x, pts[1].y = p.x, p.z

	Controller.setTask(ctr, mission)
	retLog("RESTORE POSE '" .. gpName .. "' : route de retour envoyee a l'IA" ..
		((queued and queued > 0) and (" | file d'attente +" .. retFmt(queued) .. " s") or ""))
	retAnnounce(sideNum, gp, callsign .. (onStation and ": threat gone, back on station" or ": threat gone, RTB"))
	-- contrôle du retour : l'avion doit se rapprocher de son poste et avoir une tâche en cours
	if postX and postY then
		local d0 = retDist(p.x, p.z, postX, postY)
		timer.scheduleFunction(retCheck, { gpName, postX, postY, d0, "retour +90s",
			onStation and "du poste" or "de la route vers la base", post2X,
			post2Y, mission, false }, timer.getTime() + 90)
	end
end

local function retExecReturn(arg)
	local ok, err = xpcall(function() retExecReturnBody(arg) end, retErrorHandler)
	if not ok then retLog("ERROR RESTORE injection : " .. tostring(err)) end
	return nil
end

-- en repli : attend qu'il n'y ait plus de menace (ou qu'elles soient toutes COLD) autour de l'avion et de son poste
local function retWatchClear(gp, unit, st, threats, now)
	if st.toBase then
		return -- il rentre à sa base (fin de service ou relevé) : rien à remettre en service
	end
	if st.forcedUntil and now < st.forcedUntil then
		st.clear = 0
		retDbg("CLEAR '" .. st.name .. "' : repli simule (F10), fin dans " .. retFmt(st.forcedUntil - now) .. " s")
		return
	end
	local p = unit:getPoint()
	local refs = { { x = p.x, y = p.z, name = "avion" } }
	if st.postX and st.postY then
		refs[2] = { x = st.postX, y = st.postY, name = "poste" }
	end

	local blocking
	for _, th in ipairs(threats) do
		for _, r in ipairs(refs) do
			local d = retDist(th.x, th.y, r.x, r.y)
			if d < retreatThreatDist then
				local ang = retAspect(th, r.x, r.y)
				if ang == nil or ang < retreatColdAngle then
					blocking = "'" ..
						th.name .. "' " .. th.typeName .. " a " .. retFmt(d / 1000) .. " km du " .. r.name ..
						", angle " .. retFmt(ang)
					break
				end
			end
		end
		if blocking then break end
	end

	if blocking then
		st.clear = 0
		retDbg("CLEAR '" .. st.name .. "' : menace toujours la : " .. blocking)
		return
	end

	st.clear = st.clear + 1
	retDbg("CLEAR '" .. st.name .. "' : pas de menace (ou toutes COLD) " .. st.clear .. "/" .. retreatClearPasses ..
		(now < st.leg1End and (" (fin du WP1 dans " .. retFmt(st.leg1End - now) .. " s)") or ""))

	if st.clear < retreatClearPasses or now < st.leg1End then return end

	-- retour au poste
	local gid = gp:getID()
	retState[gid] = nil

	-- route de retour : construite (et tracée) aussi en mode LOG, mais injectée seulement en mode ON
	local role = retRole(unit) or "TANKER"
	local fn = retCollectFunction(gp, unit, role)
	local onStation, reliefTxt = retDecideStation(gp, unit, fn, now)
	retLog("RELEVE '" .. st.name .. "' au retour : " .. reliefTxt)
	local mission, why
	if onStation then
		mission, why = retBuildReturn(st.name, unit, st, fn)
	else
		-- il rentre à sa base : position actuelle (balise coupée, pas de tâche de rôle) puis la fin de sa route d'origine
		local tail, from = retBaseTail(st.name)
		if tail and #tail > 0 then
			local spd = (type(tail[1].speed) == "number" and tail[1].speed > 0) and tail[1].speed or 200
			local points = { retWpt(p.x, p.z, p.y, spd, retMakeTasks(fn, true, false, nil, true), "Retreat RTB") }
			for _, c in ipairs(tail) do points[#points + 1] = c end
			mission = { id = "Mission", params = { route = { points = points } } }
			why = "RENTRE A SA BASE : fin de la route d'origine a partir du WP" .. tostring(from)
			st.postX, st.postY, st.post2X, st.post2Y = tail[1].x, tail[1].y, nil,
				nil                                                          -- contrôle : il doit aller vers ce WP
		else
			mission, why = nil, "fin de route d'origine introuvable pour rentrer a la base"
		end
	end
	if not mission then
		retLog("ERROR RESTORE '" .. st.name .. "' : " .. tostring(why) .. ", l'avion reste en orbite au refuge" ..
			(st.mode == "ON" and "" or " (SIMUL)"))
		return
	end
	local prefix = (st.mode == "ON") and "RESTORE '" or "SIMUL RESTORE '"
	retLog(prefix .. st.name .. "' apres " .. retFmt(now - st.start) .. " s : " .. why ..
		retRouteTxt(mission.params.route.points))
	if onStation then
		retLog("ROLE '" .. st.name .. "' retour : WP0 = commandes + " .. fn.roleId .. " | " .. retFunctionTxt(fn))
	else
		retLog("ROLE '" .. st.name .. "' retour : RENTRE A SA BASE, balise coupee, pas de tache " .. fn.roleId)
	end
	retDump(st.name, "return", mission)

	if st.mode ~= "ON" then
		retLog("SIMUL '" .. st.name .. "' : mode LOG, route de retour non injectee")
		return
	end

	-- file d'attente : jamais deux plans de vol injectés au même instant
	local at = retReserve(now, false)
	local arg = { st.name, mission, st.sideNum, st.callsign, onStation, st.postX, st.postY, st.post2X, st.post2Y, gid, at -
	now }
	if at - now <= 0 then
		retExecReturn(arg)
	else
		retLog("RESTORE PROGRAMME '" .. st.name .. "' dans " .. retFmt(at - now) .. " s (file d'attente)")
		timer.scheduleFunction(retExecReturn, arg, at)
	end
end


--==================== BOUCLE PRINCIPALE ====================

local function airRetreatBody()
	retPass = retPass + 1
	local now = timer.getTime()

	if retLastMode ~= DCE_AIR_RETREAT then
		retLog("MODE " .. tostring(retLastMode) .. " -> " .. tostring(DCE_AIR_RETREAT))
		retLastMode = DCE_AIR_RETREAT
	end
	if DCE_AIR_RETREAT ~= "ON" and DCE_AIR_RETREAT ~= "LOG" then return end

	if not GCI or not GCI.EWR then
		if not AnnonceOneOunce["airRetreat"] then
			retLog("ERROR GCI/GCI.EWR absent : aucune piste radar, aucun repli possible")
			AnnonceOneOunce["airRetreat"] = true
		end
		return
	end

	local seen = {}
	local summary = ""

	for _, sideNum in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
		local sideName = CoalitionIdToName[sideNum]
		local threats, nFresh = nil, 0
		local nCand, nHot, nRet = 0, 0, 0
		local closest = nil -- menace la plus proche d'un tanker/AWACS de ce camp (pour régler la distance et l'angle)

		for _, gp in pairs(coalition.getGroups(sideNum, Group.Category.AIRPLANE) or {}) do
			local unit = gp and gp:isExist() and retLeader(gp)
			local role = unit and retRole(unit)
			if role and retHasPlayer(gp) then
				if not retKnown[gp:getID()] then
					retKnown[gp:getID()] = true
					retLog("CAND '" .. gp:getName() .. "' : groupe avec un JOUEUR, jamais gere par le repli")
				end
				role = nil
			end

			if role then
				local gid = gp:getID()
				local gpName = gp:getName()
				-- chaque tanker/AWACS est traité sous protection : une erreur sur l'un n'empêche pas de traiter les autres
				local okC, errC = xpcall(function()
					if not retKnown[gid] then
						retKnown[gid] = true
						local postIdx, postId = retFindPost(gpName)
						retLog("CAND " ..
							sideName .. " '" .. gpName .. "' " .. role .. " " .. tostring(unit:getTypeName()) ..
							" | poste : " ..
							(postIdx and ("WP" .. postIdx .. " (" .. tostring(postId) .. ")") or "pas de tache de poste (reprise au WP le plus proche au moment du repli)") ..
							" | fonction lue : " .. retFunctionTxt(retCollectFunction(gp, unit, role)))
					end

					if unit:isActive() and unit:inAir() then
						seen[gid] = true
						nCand = nCand + 1
						-- les menaces ne sont calculées que s'il y a au moins un candidat dans ce camp
						if not threats then
							threats, nFresh = retBuildThreats(sideName, sideNum, now)
						end

						local p = unit:getPoint()
						local ax, ay = p.x, p.z
						local st = retState[gid]

						for _, th in ipairs(threats) do
							local d = retDist(th.x, th.y, ax, ay)
							if not closest or d < closest.d then
								closest = { d = d, ang = retAspect(th, ax, ay), th = th, cand = gpName }
							end
						end

						if st then
							nRet = nRet + 1
							if st.mode == "ON" and not st.posed and st.execArg and timer.getTime() > (st.execAt or 0) + 5 then
								if (st.execTries or 0) < 3 then
									retLog("ERROR '" ..
										gpName .. "' : repli decide mais jamais pose (" .. tostring(st.execTries or 0) ..
										" essai(s)), nouvel essai immediat")
									retExecRetreat(st.execArg)
								else
									retLog("ERROR '" ..
									gpName .. "' : repli impossible a poser apres 3 essais, abandon du repli")
									retState[gid] = nil
									st = nil
								end
							end
						end
						if st and (st.mode ~= "ON" or st.posed) then
							retWatchClear(gp, unit, st, threats, now)
						else
							-- recherche d'une menace HOT depuis assez longtemps
							local prev = retHot[gid] or {}
							local newHot = {}
							local best = nil
							for _, th in ipairs(threats) do
								local d = retDist(th.x, th.y, ax, ay)
								if d < retreatThreatDist then
									local ang = retAspect(th, ax, ay)
									if ang == nil or ang < retreatHotAngle then
										local n = (prev[th.name] or 0) + 1
										newHot[th.name] = n
										nHot = nHot + 1
										retLog("HOT " ..
											sideName .. " '" .. gpName .. "' <- '" .. th.name .. "' " .. th.typeName ..
											" a " ..
											retFmt(d / 1000) .. " km angle " .. retFmt(ang) .. " deg : " .. n .. "/" ..
											retreatHotPasses)
										if n >= retreatHotPasses and (not best or d < best.d) then
											best = { th = th, d = d, ang = ang, n = n }
										end
									end
								end
							end
							retHot[gid] = newHot

							if best then
								retStartRetreat(gp, unit, role, best, now)
							end
						end
					end
				end, retErrorHandler)
				if not okC then
					retLog("ERROR '" .. tostring(gpName) .. "' : " .. tostring(errC))
					-- repli en cours : on le garde suivi malgré l'erreur (pas d'arrêt du suivi par erreur)
					if retState[gid] then seen[gid] = true end
				end
			end
		end

		summary = summary .. " || " .. sideName .. " tankers/awacs en vol " .. nCand .. " (en repli " .. nRet .. ")" ..
			" pistes fraiches " .. nFresh .. " chasseurs ennemis en vol " .. (threats and #threats or 0) ..
			" HOT " .. nHot
		if closest then
			summary = summary .. " | plus proche : '" .. closest.th.name .. "' " .. closest.th.typeName .. " a " ..
				retFmt(closest.d / 1000) .. " km de '" .. closest.cand .. "', angle " .. retFmt(closest.ang) .. " deg"
		end
	end

	-- nettoyage : groupes disparus, posés ou inactifs
	for gid, st in pairs(retState) do
		if not seen[gid] then
			retLog("END '" .. tostring(st.name) .. "' : groupe disparu, pose ou inactif pendant le repli, suivi arrete")
			retState[gid] = nil
		end
	end
	for gid, _ in pairs(retHot) do
		if not seen[gid] then retHot[gid] = nil end
	end

	retDbg("PASS #" .. retPass .. " t=" .. retFmt(now) .. " mode=" .. tostring(DCE_AIR_RETREAT) .. summary)
end

--==================== MENU F10 DE TEST (retreatTestMenu) ====================
-- "Simulate retreat" : TOUS les tankers et AWACS en vol du camp font retraite comme devant une vraie menace,
--   pendant retreatTestDuration s, menace fictive placée au bullseye ennemi (fuite à l'opposé de l'ennemi).
--   Fonctionne aussi en mode "LOG" (le repli simulé est toujours exécuté) ; rien en mode "OFF".
-- "End retreat" : fin de la simulation, retour au poste au passage suivant (sauf si une VRAIE menace est encore là).
-- Logs : lignes "DCE_RETREAT SIMULATION F10 ..."

-- menace fictive : au bullseye du camp ennemi, qui pointe vers l'avion
local function retFakeThreat(sideName, ax, ay)
	local eni = DCS_ENI_Side and DCS_ENI_Side[sideName]
	local be = eni and env.mission and env.mission.coalition and env.mission.coalition[eni] and
		env.mission.coalition[eni].bullseye
	local bx, by, where
	if be and type(be.x) == "number" and type(be.y) == "number" and retDist(be.x, be.y, ax, ay) > 1000 then
		bx, by, where = be.x, be.y, "bullseye " .. tostring(eni)
	else
		bx, by, where = ax + 100000, ay, "100 km au nord (pas de bullseye ennemi utilisable)"
	end
	local dx, dy = ax - bx, ay - by
	local m = math.sqrt(dx * dx + dy * dy)
	local th = {
		name = "SIMULATION F10",
		typeName = where,
		group = "menu F10",
		x = bx,
		y = by,
		vx = dx / m * 250,
		vy = dy / m * 250,
		nx = dx / m,
		ny = dy / m,
	}
	return { th = th, d = m, ang = 0, n = 0 }
end

local function retSimulateBody(arg)
	local sideNum, duration = arg[1], arg[2]
	local sideName = CoalitionIdToName[sideNum]
	if DCE_AIR_RETREAT ~= "ON" and DCE_AIR_RETREAT ~= "LOG" then
		trigger.action.outTextForCoalition(sideNum, "Retreat test: retreat function is OFF (DCE_AIR_RETREAT)", 15)
		retLog("SIMULATION F10 " .. tostring(sideName) .. " refusee : DCE_AIR_RETREAT = " .. tostring(DCE_AIR_RETREAT))
		return
	end
	local now = timer.getTime()
	local untilT = now + duration
	local nNew, nExt, nSkip = 0, 0, 0

	for _, gp in pairs(coalition.getGroups(sideNum, Group.Category.AIRPLANE) or {}) do
		local unit = gp and gp:isExist() and retLeader(gp)
		local role = unit and retRole(unit)
		if role and not retHasPlayer(gp) and unit:isActive() and unit:inAir() then
			local gid = gp:getID()
			local st = retState[gid]
			if st then
				-- déjà en repli (vrai ou simulé) : on prolonge seulement
				st.forcedUntil = math.max(st.forcedUntil or 0, untilT)
				nExt = nExt + 1
				retLog("SIMULATION F10 '" .. gp:getName() .. "' : deja en repli, prolonge jusqu'a t=" .. retFmt(untilT))
			else
				local p = unit:getPoint()
				local best = retFakeThreat(sideName, p.x, p.z)
				local okS, errS = xpcall(function() retStartRetreat(gp, unit, role, best, now, untilT) end,
					retErrorHandler)
				if okS then
					nNew = nNew + 1
				else
					nSkip = nSkip + 1
					retLog("ERROR SIMULATION F10 '" .. gp:getName() .. "' : " .. tostring(errS))
				end
			end
		end
	end

	retLog("SIMULATION F10 " ..
		tostring(sideName) .. " : " .. nNew .. " repli(s) lance(s), " .. nExt .. " prolonge(s), " ..
		nSkip .. " erreur(s), duree " .. duration .. " s")
	trigger.action.outTextForCoalition(sideNum, "Retreat test: " .. nNew .. " tanker/AWACS retreating for " ..
		math.floor(duration / 60) .. " min (" .. nExt .. " already retreating)", 15)
end

local function retSimulateEndBody(arg)
	local sideNum = arg[1]
	local now = timer.getTime()
	local n = 0
	for _, st in pairs(retState) do
		if st.sideNum == sideNum then
			st.forcedUntil = nil
			st.leg1End = math.min(st.leg1End or now, now)     -- fin manuelle : pas d'attente de fin de WP1
			st.clear = math.max(st.clear or 0, retreatClearPasses - 1) -- retour dès le prochain passage sans menace réelle
			n = n + 1
			retLog("SIMULATION F10 '" .. tostring(st.name) .. "' : fin demandee, retour au poste au prochain passage " ..
				"(sauf menace reelle)")
		end
	end
	trigger.action.outTextForCoalition(sideNum, "Retreat test: end requested, " .. n ..
		" tanker/AWACS back on station within " .. retreatCycle .. " s (unless a real threat is still there)", 15)
end

local function retSimulate(arg)
	local ok, err = xpcall(function() retSimulateBody(arg) end, retErrorHandler)
	if not ok then retLog("ERROR SIMULATION F10 : " .. tostring(err)) end
end

local function retSimulateEnd(arg)
	local ok, err = xpcall(function() retSimulateEndBody(arg) end, retErrorHandler)
	if not ok then retLog("ERROR SIMULATION F10 fin : " .. tostring(err)) end
end

if retreatTestMenu and missionCommands and missionCommands.addSubMenuForCoalition then
	local okM, errM = pcall(function()
		for _, sideNum in ipairs({ coalition.side.BLUE, coalition.side.RED }) do
			local sub = missionCommands.addSubMenuForCoalition(sideNum, "DCE test retreat")
			missionCommands.addCommandForCoalition(sideNum,
				"Simulate retreat " .. math.floor(retreatTestDuration / 60) ..
				" min (all tankers + AWACS)", sub, retSimulate, { sideNum, retreatTestDuration })
			missionCommands.addCommandForCoalition(sideNum, "End retreat (back to normal)", sub, retSimulateEnd,
				{ sideNum })
		end
	end)
	if okM then
		retLog("CONFIG menu F10 de test 'DCE test retreat' cree pour les deux camps")
	else
		retLog("ERROR creation du menu F10 de test : " .. tostring(errM))
	end
end


local function airRetreat()
	local ok, err = xpcall(airRetreatBody, retErrorHandler)
	if not ok then
		retLog("ERROR passage #" .. retPass .. " : " .. tostring(err))
	end
	-- relance TOUJOURS, même après une erreur
	return timer.getTime() + retreatCycle
end

retLog("CONFIG chargement : mode=" .. tostring(DCE_AIR_RETREAT) .. " debug=" .. tostring(DCE_AIR_RETREAT_DEBUG) ..
	" cycle=" .. retreatCycle .. "s distance=" .. retFmt(retreatThreatDist / 1000) .. "km refuge<=" ..
	retFmt(retreatMaxRefugeDist / 1000) .. "km HOT<" .. retreatHotAngle ..
	"deg x" .. retreatHotPasses .. " COLD>=" .. retreatColdAngle .. "deg fuite=" .. retreatLeg1Time ..
	"s retour apres " .. retreatClearPasses .. " passages calmes")
if DCE_AIR_RETREAT_DEBUG then
	if io and PathDCE and TableSerialization then
		retLog("CONFIG plans de vol complets (DUMP) ecrits dans : " .. PathDCE .. "Debug\\")
	else
		retLog("CONFIG ATTENTION : DUMP impossible (io=" .. tostring(io ~= nil) .. " PathDCE=" .. tostring(PathDCE) ..
			" TableSerialization=" .. tostring(TableSerialization ~= nil) .. ")")
	end
end

	--/AIR RETREAT************************************************************************************************AIR RETREAT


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
