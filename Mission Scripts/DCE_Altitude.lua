-- DCE_Altitude.lua
-- Adapte l'altitude des helicos aux chaines montagneuses (Custom_Altitude).
-- Fichier initie par MAIN_NextMission (DOIT etre charge APRES DCE_Util_Common.lua).
-- Appele par nom depuis les waypoints "Script" injectes par DCE_CustomTasksScript.lua
-- (Custom_AddWptSAR, Custom_SAR) et par DCE_SAR.lua.
-- Dependances (globales) : LastInjectFlightPlan, MissGroupByName, Deepcopy, GetOffsetPoint,
--                          GetHeading, TableSerialization, campL, PathDCE
-- Etape 1 : simple deplacement depuis DCE_CustomTasksScript.lua, code strictement inchange.
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["Mission Scripts/DCE_Altitude.lua"] = "1.0.0"
-------------------------------------------------------------------------------------------------------

env.info("DCE START LOADING DCE_Altitude.lua " .. tostring(versionDCE["Mission Scripts/DCE_Altitude.lua"]))

----------------------------------------------------------------------------------------------------
------------------------------------- Custom_Altitude task -----------------------------------------
----------------------------------------------------------------------------------------------------
-- cache global du relief pour eviter les appels repetes a land.getHeight
TerrainHeightCache = {}

TerrainStats_N = TerrainStats_N or 0
TerrainStats_Cache_N = TerrainStats_Cache_N or 0

-- retourne l'altitude terrain avec mise en cache (precision par pas de 50m)
-- pourquoi: evite des milliers d'appels couteux a land.getHeight
function GetTerrainHeightCached(arg_x, arg_y)
	local qx = math.floor(arg_x / 50)
	local qy = math.floor(arg_y / 50)
	local key = qx .. "_" .. qy

	local cached = TerrainHeightCache[key]
	if cached then
		TerrainStats_Cache_N = TerrainStats_Cache_N + 1
		return cached
	end

	local h = land.getHeight({ x = arg_x, y = arg_y })
    TerrainHeightCache[key] = h

    TerrainStats_N = TerrainStats_N + 1

	return h
end




-- =========================================
-- Cache terrain LOCAL Custom_Altitude
-- Pourquoi : réduire drastiquement les appels land.getHeight
-- Résolution volontairement grossière (hélico)
-- =========================================
-- local terrainCache = {}
-- local terrainCellSize = 100  -- mètres (50–150 ok pour hélico)

-- local function getTerrainCachedLocal(x, y)
-- 	local cx = math.floor(x / terrainCellSize)
-- 	local cy = math.floor(y / terrainCellSize)
-- 	local key = cx .. ":" .. cy

-- 	if terrainCache[key] then
-- 		TerrainStats_Cache_N = TerrainStats_Cache_N + 1
-- 		return terrainCache[key]
-- 	end

-- 	local h = land.getHeight({ x = x, y = y })
-- 	terrainCache[key] = h
-- 	return h
-- end

AltiMaxHeli = {
	["UH-1H"] = 2000,
	["AH-64D"] = 3505,
	["AH-64D_BLK_II"] = 2990,
	["SH-3D"] = 2500,
	["SA342M"] = 2000,
	["SA342L"] = 2000,
	["SA342Minigun"] = 2000,
	["Mi-8MT"] = 3960,
	["Mi-24P"] = 1500,
	["Mi-24V"] = 1500,
	["Mi-26"] = 1500,

}



--adapte l'altitude aux chaines montagneuse
function Custom_Altitude(grpName, wptAlti, wptTag)

    local t_init

	TerrainStats_N = 0
    TerrainStats_Cache_N = 0

	if wptTag then
		wptTag = tonumber(wptTag) or 0
	else
		wptTag = 0
	end

    if not wptAlti or wptAlti == nil then
        wptAlti = 1
        env.info("Custom_Altitude, B1 wptAlti  11|" .. tostring(grpName) .. " |wptAlti: " .. tostring(wptAlti))
    end

    local current_time = timer.getTime()

	local localTerrainCache = {}

	local function getTerrainLocal(x, y)
		local k = math.floor(x / 50) .. "_" .. math.floor(y / 50)

		local h = localTerrainCache[k]
		if not h then
			h = GetTerrainHeightCached(x, y)
			localTerrainCache[k] = h
		end
		return h
	end

	-- =================================================
	-- Cherche un point bas proche (vallée locale)
	-- Pourquoi : sauver un WP trop haut
	-- =================================================
	local function findNearbyValley(origin, heading, maxDist)
		local best = nil
		local bestAlt = 999999

		for angle = -90, 90, 15 do
			local hdg = heading + angle

			for d = 200, maxDist, 200 do
				local p = GetOffsetPoint(origin, hdg, d)
				local h = getTerrainLocal(p.x, p.y)

				if h < bestAlt then
					bestAlt = h
					best = p
				end
			end
		end

		return best, bestAlt
	end

	local function execute()
		-- current_time = timer.getTime()
		local flight = Group.getByName(grpName)

		local selectedMember
		local wingman = flight:getUnits()

		local injectTrail = false

		for memberN, _unit in ipairs(wingman) do
			if _unit and _unit:isExist() and _unit:isActive() and _unit:inAir() then
				selectedMember = _unit
				break
			end
		end

		if not selectedMember then
			return
		end

		local ctr = selectedMember:getGroup():getController()
		local actualPositionVec3 = selectedMember:getPoint()
		local actualPositionXY = {
			x = actualPositionVec3.x,
			y = actualPositionVec3.z,
		}

		local addAlti = 150
		local str_selectedMember = selectedMember:getTypeName()

		-- local str_selectedMember = selectedMember:getTypeName()
		if type(str_selectedMember) ~= "string" then
			return
		end

		if (str_selectedMember == "Mi-24P" or str_selectedMember == "UH-1H") then
			addAlti = 250
		end

		if ctr then
			local gpGid = Group.getID(flight)
			local foundAeronef = false
			local copyRoute = {}

			for tblGrpId, value in pairs(LastInjectFlightPlan) do
				if tblGrpId == gpGid then
					copyRoute = Deepcopy(value.params.route.points)
					foundAeronef = true
					break
				end
			end

			if not foundAeronef then
				copyRoute = MissGroupByName[grpName]["route"]["points"]
			end

			--enleve le script Custom_Altitude pour eviter de le reinjecter et d avoir une boucle
			if wptTag and wptTag ~= nil then
				for pointN, point in ipairs(copyRoute) do
					if tonumber(pointN) == wptTag then
						copyRoute[tonumber(pointN)].name = "deleteBeforHere"
						if point.task and point.task.params and point.task.params.tasks then
							for Ntask, taskFinal in ipairs(point.task.params.tasks) do
								if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
									if taskFinal.params.action.params and taskFinal.params.action.params.command and string.find(taskFinal.params.action.params.command, "Custom_Altitude") then
										point.task.params.tasks[Ntask] = nil

										-- env.info( "Custom_Altitude, E1_f set name = deleteBeforHere  Npoint "..tostring(Npoint))
									end
								end
							end
						end
					end
				end
			else
				for pointN, point in ipairs(copyRoute) do
					local distance = math.sqrt(math.pow(point.x - actualPositionVec3.x, 2) + math.pow(point.y - actualPositionVec3.z, 2))
					if distance < 1000 then
						if point.task and point.task.params and point.task.params.tasks then
							for Ntask, taskFinal in ipairs(point.task.params.tasks) do
								if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
									if taskFinal.params.action.params and taskFinal.params.action.params.command and string.find(taskFinal.params.action.params.command, "Custom_Altitude") then
										point.task.params.tasks[Ntask] = nil
									end
								end
							end
						end
					end
				end
			end

			if wptTag and wptTag > 0 then
				for i = #copyRoute, 1, -1 do
					if i <= wptTag then
						table.remove(copyRoute, i)
						env.info("CustomAlti F removing wpt Npoint: " .. tostring(i) .. " wptTag: " .. tostring(wptTag))
					end
				end
			end

			--cherche la prochaine action pour ne pas trop calculer de wpt intermedaire
			local nWptNextCustom = 9999
			for pointN, point in ipairs(copyRoute) do
				-- env.info("CustomAlti G checking Npoint: " .. tostring(Npoint))
				if point.task and point.task.params and point.task.params.tasks then
					for taskN, taskFinal in ipairs(point.task.params.tasks) do
						if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
							if taskFinal.params.action.params and taskFinal.params.action.params.command then
                                print("DCE Custom_Altitude G5 pointN: "..pointN.." command: "..tostring(taskFinal.params.action.params.command))
								if (string.find(taskFinal.params.action.params.command, "Custom_SAR")
                                    or string.find(taskFinal.params.action.params.command, "Custom_AddWptSAR")
									or string.find(taskFinal.params.action.params.command, "Custom_Altitude"))
                                then
									env.info("DCE Custom_Altitude G6 " )
									local convertedNpoint = tonumber(pointN) -- Conversion sécurisée
									if convertedNpoint then
                                        nWptNextCustom = convertedNpoint
										env.info("DCE Custom_Altitude G7 nWptNextCustom: " .. nWptNextCustom)
									end
								end
							end
						end
					end
				end
			end


			local copyRoute2 = {}
			env.info("DCE Custom_Altitude H nWptNextCustom: " .. tostring(nWptNextCustom))

			local valleyHeading = nil

            for n = 1, #copyRoute - 1 do


				-- =========================================
				-- Template waypoint Custom_Altitude
				-- Pourquoi : éviter allocations Lua répétées
				-- =========================================
				local baseInterWpt = {
					speed_locked = true,
					type = "Turning Point",
					action = "Fly Over Point",
					alt_type = "BARO",
					formation_template = "",
					name = "from Cus_tom_Alti_tude",
					ETA_locked = false,
					task = {
						id = "ComboTask",
						params = {
							tasks = {}
						}
					}
				}

				if n >= nWptNextCustom then --ne pas ajouter trop de wpt, sinon ça plante DCS (75 wpt max)
					break
				end

                if n == 1 then --force la position de l'etat actuel
                    copyRoute[1].x = actualPositionXY.x
                    copyRoute[1].y = actualPositionXY.y
                end
				--actualise l'alti:
				copyRoute[n].alt = GetTerrainHeightCached(copyRoute[n].x, copyRoute[n].y)
				copyRoute[n].alt_type = "BARO"

				local typeHeli = MissGroupByName[grpName]["units"][1]["type"]
				-- local altiHoover = AltiMaxHeli[typeHeli]
				local altiMaxHeli = AltiMaxHeli[typeHeli] or 99999

				local terrainAlt = copyRoute[n].alt

                -- if altiMaxHeli and altiMaxHeli >= copyRoute[n].alt then--C-


				--E+
				-- Anticipation relief frontal
				local lookAheadMax = 15000 -- 15 km
				local step = 800 -- pas de sondage
				local futureMax = 0

				local origin1 = {
					x = copyRoute[n].x,
					y = copyRoute[n].y
				}

				local hdg1 = GetHeading(
					origin1,
					{ x = copyRoute[n + 1].x, y = copyRoute[n + 1].y }
				)

                for d = 2000, lookAheadMax, step do
                    local p = GetOffsetPoint(origin1, hdg1, d)
                    local h = GetTerrainHeightCached(p.x, p.y)

                    if h > futureMax then
                        futureMax = h
                    end
                end

				local needValley = false

				-- Danger immédiat
				if terrainAlt > altiMaxHeli then
					needValley = true
				end

				-- Danger futur
				if futureMax + 150 > altiMaxHeli then
					needValley = true
				end
				--E+



				--C+
				-- =====================================
				-- Correction WPT trop haut → vallée
				-- Pourquoi : éviter d’ignorer le point
				-- =====================================

				local goto_skip = false

				-- Si trop haut pour l'hélico → tentative de correction
				-- if terrainAlt > altiMaxHeli then--E-
				if needValley then--E+
					local origin = {
						x = copyRoute[n].x,
						y = copyRoute[n].y
					}

					local hdg = GetHeading(
						origin,
						{ x = copyRoute[n + 1].x, y = copyRoute[n + 1].y }
					)

					-- Recherche vallée proche
					if findNearbyValley then
						local newPos, newAlt = findNearbyValley(origin, hdg, 20000)

						if newPos and newAlt then
							-- Déplacement du WPT
							copyRoute[n].x = newPos.x
							copyRoute[n].y = newPos.y
							copyRoute[n].alt = newAlt + 50

							-- Recalcul terrain
							terrainAlt = GetTerrainHeightCached(
								newPos.x,
								newPos.y
							)

							env.info("Custom_Altitude: WPT déplacé vers vallée")
						else
							goto_skip = true
						end
					else
						goto_skip = true
					end
				end


				-- Si toujours impossible → on ignore
				if goto_skip then
					env.info("Custom_Altitude: A WPT ignoré (pas de vallée)")
				else
				--C+

					env.info("Custom_Altitude: B " .. terrainAlt .. " <=? " .. altiMaxHeli)

                    if terrainAlt <= altiMaxHeli then

                        env.info("Custom_Altitude: C pass OK ")

						table.insert(copyRoute2, copyRoute[n])
						--l'alti de consigne pour n est n-1
						if n > 1 and #copyRoute2 >= 2 and copyRoute2[#copyRoute2 - 1] and copyRoute2[#copyRoute2 - 1].alt then
							copyRoute2[#copyRoute2 - 1].alt = copyRoute2[#copyRoute2].alt
						end


						-- local distance = math.sqrt(math.pow(copyRoute[n].x - copyRoute[n + 1].x, 2) + math.pow(copyRoute[n].y - copyRoute[n + 1].y, 2))
						local dx = copyRoute[n].x - copyRoute[n + 1].x
						local dy = copyRoute[n].y - copyRoute[n + 1].y

						local distance = math.sqrt(dx * dx + dy * dy)

						-- local heading = GetHeading({ x = copyRoute[n].x, y = copyRoute[n].y }, { x = copyRoute[n + 1].x, y = copyRoute[n + 1].y })--E-

						--E+
						local heading

                        if valleyHeading then
                            heading = valleyHeading
                        else
                            heading = GetHeading(
                                { x = copyRoute[n].x, y = copyRoute[n].y },
                                { x = copyRoute[n + 1].x, y = copyRoute[n + 1].y }
                            )
                        end
						--E+

						local altiMax = 1

						-- local origineN = #copyRoute2
						-- local distInterWpt = 0
						local sondagePt, sondageAlti, selectedPoint, headingAlt
						local interDistance = 2500 --7500m ou 2500 m --B-
						local oldAltiMax = 0
						local oldHeadingAlt = 0

						selectedPoint = { x = copyRoute[n].x, y = copyRoute[n].y }
						oldAltiMax = GetTerrainHeightCached(selectedPoint.x, selectedPoint.y)

						--[[ --B+
						-- =========================================
						-- Pré-analyse rapide du segment
						-- Pourquoi : estimer relief global
						-- =========================================

						local roughMin = 999999
						local roughMax = 0

						for d = 0, math.min(distance, 3000), 800 do
							local p = GetOffsetPoint(
								{ x = copyRoute[n].x, y = copyRoute[n].y },
								heading,
								d
							)

							local h = GetTerrainHeightCached(p.x, p.y)

							if h < roughMin then roughMin = h end
							if h > roughMax then roughMax = h end
						end

						local roughDiff = roughMax - roughMin

						local interDistance

						if roughDiff > 900 then
							interDistance = 1200
						elseif roughDiff > 400 then
							interDistance = 1800
						else
							interDistance = 2500
						end
						--B+ ]]


						for interval = 1, distance, interDistance do
							if interval == 1 then
								-- selectedPoint = {x=copyRoute[n].x, y=copyRoute[n].y}
								-- oldAltiMax = land.getHeight({x =selectedPoint.x, y = selectedPoint.y})
							else
								-- prend le nouveau cap pour aller du point precedent calculé au futur point prévu par l'ancienne route
                                -- heading = GetHeading({ x = selectedPoint.x, y = selectedPoint.y }, { x = copyRoute[n + 1].x, y = copyRoute[n + 1].y })--E-
								--E+
                                if valleyHeading then
                                    heading = valleyHeading
                                else
                                    heading = GetHeading(
                                        { x = selectedPoint.x, y = selectedPoint.y },
                                        { x = copyRoute[n + 1].x, y = copyRoute[n + 1].y }
                                    )
                                end
								--E+
							end

							-- =========================================
							-- PREFILTRE terrain : faut-il chercher une vallée ?
							-- Pourquoi : éviter addHeading coûteux en terrain plat
							-- =========================================
							local preMin = 999999
							local preMax = 0

							for d = 0, interDistance, 500 do--B-
							-- for d = 0, interDistance, 800 do--B+
								local p = GetOffsetPoint(selectedPoint, heading, d)
								local h = GetTerrainHeightCached(p.x, p.y)

								if h < preMin then preMin = h end
								if h > preMax then preMax = h end
							end

							local preDiff = preMax - preMin

							-- Terrain peu accidenté → pas de recherche vallée
							local skipValleySearch = (preDiff < 200)--B-
							-- local skipValleySearch = (preDiff < 250)--B+

							local addHeadingMin = -5
							local addHeadingMax = 5
							local addDistance = 1000
							local altiMin0 = 999999
							local altiMax0 = 0
							local diffHeading = 10


							if not skipValleySearch then
								-- regarde la topographie devant l helico
								--si c est montagneux, on augmente le nb de wpt, sinon on ne fait rien ou presque
								for addHeading = -90, 90 do
									for interval0 = 0, 1500, 150 do
										local headingAlt0 = heading + addHeading
										local sondagePt0 = GetOffsetPoint(selectedPoint, headingAlt0, interval0)
										sondageAlti = GetTerrainHeightCached(sondagePt0.x, sondagePt0.y)--B-

										if altiMin0 >= sondageAlti then
											altiMin0 = sondageAlti
										end
										if altiMax0 <= sondageAlti then
											altiMax0 = sondageAlti
										end
									end
								end
							end

							local diffAlti0 = altiMax0 - altiMin0

							if diffAlti0 >= 900 then
								interDistance = 1200
							elseif diffAlti0 >= 500 then
								interDistance = 1800
							end

							if diffAlti0 >= 450 and diffAlti0 < 950 then
								addHeadingMin = -25
								addHeadingMax = 25
								addDistance = 1100
								diffHeading = 1
							elseif diffAlti0 >= 950 then
								addHeadingMin = -50
								addHeadingMax = 50
								addDistance = 400
								diffHeading = 5
							end

							local sumAlti = {}

							-- Réduction dynamique de la recherche angulaire
							if oldHeadingAlt ~= 0 and math.abs(oldHeadingAlt - heading) < 5 then
								addHeadingMin = math.max(addHeadingMin, -15)
								addHeadingMax = math.min(addHeadingMax, 15)
							end

							--B+
							-- local centerHeading = 0
							-- if oldHeadingAlt ~= 0 then
							-- 	centerHeading = oldHeadingAlt - heading
							-- end
							--B+

							--cumul les alti pour trouver la plus petite sur les differents chemin calculé
							-- calcul pour la prochaine tranche de 5000m
							-- for AddHeading = -30 , 30 do
							for addHeading = addHeadingMin, addHeadingMax do--B-
							-- for addHeading = math.max(addHeadingMin, centerHeading - 15), math.min(addHeadingMax, centerHeading + 15) do--B+

								local addHeading_str = tostring(addHeading)

								for interval0 = addDistance, interDistance, addDistance do
									headingAlt = heading + addHeading
									sondagePt = GetOffsetPoint(selectedPoint, headingAlt, interval0)
									sondageAlti = GetTerrainHeightCached(sondagePt.x, sondagePt.y)--B-
									-- sondageAlti = getTerrainLocal(sondagePt.x, sondagePt.y)--B+

									if not sumAlti[addHeading_str] then
										sumAlti[addHeading_str] = {}
									end
									if not sumAlti[addHeading_str]["sum"] then sumAlti[addHeading_str]["sum"] = 0 end
									if not sumAlti[addHeading_str]["altiMax"] then sumAlti[addHeading_str]["altiMax"] = 0 end
									if not sumAlti[addHeading_str]["distance"] then sumAlti[addHeading_str]["distance"] = 0 end


									sumAlti[addHeading_str]["sum"] = sumAlti[addHeading_str]["sum"] + sondageAlti
									sumAlti[addHeading_str]["distance"] = interval0

									if sumAlti[addHeading_str]["altiMax"] < sondageAlti then
										sumAlti[addHeading_str]["altiMax"] = sondageAlti
									end
								end


								--regarde l'alti max sur une tres longue distance, pour ne pas s orienter vers une trop grande montagne
								for interval0 = 600, 10000, 500 do--B-
								-- for interval0 = 600, 10000, 800 do--B+

									headingAlt = heading + addHeading
									sondagePt = GetOffsetPoint(selectedPoint, headingAlt, interval0)
									-- sondageAlti = GetTerrainHeightCached(sondagePt.x, sondagePt.y) --B-
									sondageAlti = getTerrainLocal(sondagePt.x, sondagePt.y)--B+

									-- if sondageAlti > 3000 then--B+
									-- 	break
									-- end


									if not sumAlti[addHeading_str] then
										sumAlti[addHeading_str] = {}
									end
									if not sumAlti[addHeading_str]["altiMaxLong"] then sumAlti[addHeading_str]["altiMaxLong"] = 0 end

									if sumAlti[addHeading_str]["altiMaxLong"] < sondageAlti then
										sumAlti[addHeading_str]["altiMaxLong"] = sondageAlti

									end
								end

							end


							if skipValleySearch then
								sumAlti = {
									["0"] = {
										sum = preMax,
										altiMax = preMax,
										altiMaxLong = preMax,
										distance = interDistance
									}
                                }
								valleyHeading = nil --E+
							end




							--selectionne la route ou la somme d'alti est la plus faible, cela fait suivre les vallees :)
							-- et evite toutes les directions où l'alti est trop haute
							local selectHdg = 0
							local selectSum = 999999

							--regarde si au moins un cap est inferieur à l altiMaxLong
							local foundLowAltiMaxLong = false
							for addHdg_N, value in pairs(sumAlti) do
								if sumAlti[tostring(addHdg_N)].altiMaxLong < 2500 then
									foundLowAltiMaxLong = true
									break
								end
							end


							for addHdg_N, value in pairs(sumAlti) do
								local addHdg_N_str = tostring(addHdg_N)
								if foundLowAltiMaxLong then
									if sumAlti[addHdg_N_str].sum < selectSum and sumAlti[addHdg_N_str].altiMaxLong < 3500 then
										selectSum = sumAlti[addHdg_N_str].sum
										local convertHdg = tonumber(addHdg_N)
										if convertHdg then
											selectHdg = convertHdg
										end
									end
								elseif sumAlti[addHdg_N_str].sum < selectSum then
									selectSum = sumAlti[addHdg_N_str].sum
									local convertHdg = tonumber(addHdg_N)
									if convertHdg then
										selectHdg = convertHdg
									end
								end
							end

                            -- altiMax = sumAlti[tostring(selectHdg)].altiMax--C-
							--C+
							local sel = sumAlti[tostring(selectHdg)]
							if not sel then break end
                            altiMax = sel.altiMax
							--C+

							headingAlt = heading + tonumber(selectHdg)
							valleyHeading = headingAlt--E+

							local selectedPointNew = GetOffsetPoint(selectedPoint, headingAlt,
								sumAlti[tostring(selectHdg)].distance)
							selectedPoint = selectedPointNew

							local printAltiMaxLong = 0
							if sumAlti[tostring(selectHdg)] and sumAlti[tostring(selectHdg)].altiMaxLong then
								printAltiMaxLong = math.floor(sumAlti[tostring(selectHdg)].altiMaxLong)
							end

							local alt_type = "BARO"

							if (math.abs(oldAltiMax - altiMax) > 300 or math.abs(oldHeadingAlt - headingAlt) > diffHeading) then
								oldAltiMax = altiMax
								oldHeadingAlt = headingAlt


								-- Altitude calculée par terrain
								local alti = altiMax + addAlti

								-- Sécurité montagne lointaine
								-- if printAltiMaxLong >= 3500 then
								if printAltiMaxLong >= 3500 then
									alti = printAltiMaxLong + addAlti
								end

								-- Sécurité minimale au-dessus du sol
								local ground = GetTerrainHeightCached(selectedPoint.x, selectedPoint.y)

								if alti < ground + 50 then
									alti = ground + 50
								end

								-- Construction légère du waypoint
								local interWpt = {}
								for k, v in pairs(baseInterWpt) do
									interWpt[k] = v
								end

								interWpt.x = selectedPoint.x
								interWpt.y = selectedPoint.y
								interWpt.alt = tonumber(alti)
								interWpt.alt_type = tostring(alt_type)
								interWpt.speed = tonumber(copyRoute[n].speed)
								interWpt.ETA = (interval / copyRoute[n].speed) + copyRoute[n].ETA

								-- pour passer dans les vallées, il faut etre en file indienne trail
								--TODO revenir à une formation standart si on sort des vallées ou relief
								--diffHeading = 1
								if not injectTrail and (#copyRoute2 == 2)  then
									interWpt.task.params.tasks =
									{
										["enabled"] = true,
										["auto"] = false,
										["id"] = "WrappedAction",
										["number"] = 1,
										["params"] =
										{
											["action"] =
											{
												["id"] = "Option",
												["params"] =
												{
													["value"] = 720896,
													["name"] = 5,
													["formationIndex"] = 11,
												}, -- end of ["params"]
											}, -- end of ["action"]
										}, -- end of ["params"]
									}

									injectTrail = true
								end

								if alti > altiMaxHeli then
									table.insert(copyRoute2, interWpt)

									--l'alti de consigne pour n est n-1
									if n > 1 and #copyRoute2 >= 2 and copyRoute2[#copyRoute2 - 1] and copyRoute2[#copyRoute2 - 1].alt then
										copyRoute2[#copyRoute2 - 1].alt = copyRoute2[#copyRoute2].alt
									end
								end


								altiMax = 1
							end
							if #copyRoute2 > 50 then break end
						end
					end
				end

				--ajuste l'altitude des wpt d origine:
				-- if origineN > 1 then
				-- 	-- local altitude = land.getHeight({ x = copyRoute2[origineN].x, y = copyRoute2[origineN].y })
				-- 	local altitude = getTerrainCachedLocal(copyRoute2[origineN].x, copyRoute2[origineN].y)
				-- 	if copyRoute2[origineN - 1].alt > altitude then
				-- 		altitude = copyRoute2[origineN - 1].alt
				-- 	end
				-- 	copyRoute2[origineN].alt = altitude
				-- end
			end

			-- --supprime le premier wpt, sinon l'helico revient sur ses pas.
			-- table.remove(copyRoute2, 1)

			--ajoute les waypoint apres nWptNextCustom, de copyRoute dans copyRoute2 sans modification d'altitude
            for n = nWptNextCustom + 1, #copyRoute do
                table.insert(copyRoute2, copyRoute[n])
            end

			local mission = {
				id = 'Mission',
				params = {
					route = {
						points = copyRoute2
					},
				}
			}

			if campL.debug then
				local logStr = "Mission = " .. TableSerialization(mission, 0)
				local grpnameClean = grpName:gsub('[%p%c%s]', '_')
				local logFile = io.open(
					PathDCE .. "Debug\\Custom_Altitude_" .. grpnameClean .. "_C_A_" .. current_time ..
					".lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				else
					env.info("DCE_Custom_Altitude_: Failed to open log file for writing.")
				end
			end

			Controller.setTask(ctr, mission) --activate task with mission for retreat AWACS
		end

	end

	execute()

end
