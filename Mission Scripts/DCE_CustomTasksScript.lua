-- --To provide custom AI Attack Tasks 
--Script attached to mission and executed via trigger
--Functions accessed via LUA Run Script on waypoint
------------------------------------------------------------------------------------------------------- 

GroupStateMemory = GroupStateMemory or {}


local selectedTransport = 0			--util pour embarked
local SAR_HOVER_ONLY = true -- true = recuperation en stationnaire uniquement (pas d'atterrissage)
local falseCycleCount = {}												--table to count how many flights have already attacked and distribute subsequent attacks accordingly

--TODO encore utile?
local baseFullName =
{
	["Sukhumi"]  = "Sukhumi-Babushara";
	["Anapa"]  = "Anapa-Vityazevo";
	["Maykop"]  = "Maykop-Khanskaya";
	["Sochi"]  = "Sochi-Adler";
	["Senaki"]  = "Senaki-Kolkhi";
	["Mineralnye"]  = "Mineralnye Vody";
	["Tbilisi"]  = "Tbilisi-Lochini";
}



function CustomSearchThenEngage(groupName, radius, targetType, searchTime)
	
	-- simple, friendly version with a small cache to avoid calling getDesc()/getPlayerName() every loop
	
	local MIN_SEARCH_RADIUS = 30000
	local HELICOPTER_ZONE_RADIUS = 15000
	local ENGAGE_DURATION = 25	--50
	local RECHECK_INTERVAL = 30	--60
	local CACHE_TTL = 60 -- seconds: don't re-call heavy APIs more often than this

	radius = tonumber(radius) or MIN_SEARCH_RADIUS
	if radius < MIN_SEARCH_RADIUS then radius = MIN_SEARCH_RADIUS end

	env.info("DCE_CustomSearchThenEngage A called for " .. tostring(groupName) .. " with radius " .. tostring(radius) .. " and targetType " .. tostring(targetType))

	if CustomSearchThenEngageActive == nil then CustomSearchThenEngageActive = {} end
	if CustomSearchThenEngageActive[groupName] then
		env.info("DCE_CustomSearchThenEngage B return: already active for " .. tostring(groupName))
		return
	end
	CustomSearchThenEngageActive[groupName] = true

	-- per-unit cache kept by the closure
    local unitCache = {} -- unitId -> { playerName, desc, lastUpdate }
	
	-- cache de l'unité active (évite getUnits() en boucle)
	local activeUnit = nil
	
	-- cache état et position
	local lastAirCheck = 0
	local lastInAir = false

	local lastPosTime = 0
	local lastPos = nil

	local AIR_CHECK_INTERVAL = 10
	local POSITION_UPDATE_INTERVAL = 20

	-- Rafraîchit le cache d'une unité (infos statiques + joueur)
	-- Objectif : éviter pcall() et appels DCS coûteux répétés
	local function refreshUnitCache(u)

		-- garde-fous DCS suffisants (pcall inutile ici)
		if not u or not u.isExist or not u:isExist() then return nil end

		local id = u:getID()
		if not id then return nil end

		local now = timer.getTime()
		local c = unitCache[id]

		if not c then
			c = { static = false, dynamic = false }
			unitCache[id] = c
		end

		-- ===== STATIC (getDesc) : une seule fois par unité =====
		if c.static == false then
			local desc = u:getDesc()
			c.static = desc or nil
		end

		-- ===== DYNAMIC (playerName) : une seule fois =====
		if c.dynamic == false then
			local pname = u:getPlayerName()
			c.dynamic = pname or nil
		end

		return {
			playerName = c.dynamic,
			desc = c.static,
			lastUpdate = now
		}
	end


	local function buildTask(isHelo, x, y, rad)
		local zone = isHelo and HELICOPTER_ZONE_RADIUS or rad
		return {
			id = 'ControlledTask',
			params = {
				task = {
					enabled = true,
					auto = false,
					id = 'EngageTargetsInZone',
					number = 1,
					params = {
						targetTypes = { targetType },
						x = x,
						y = y,
						priority = 0,
						zoneRadius = zone,
					}
				},
				stopCondition = { duration = ENGAGE_DURATION }
			}
		}
	end

	-- retourne l'unité active sans rescanner si possible
	local function getActiveUnit(flight)
		if activeUnit then
			if activeUnit:isExist() and activeUnit:isActive() then
				return activeUnit
			end
			activeUnit = nil
		end

		local units = flight:getUnits()
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() and u:isActive() then
				activeUnit = u
				return u
			end
		end

		return nil
	end

	-- loop called by timer
    local function loop(_, t)
		
        local next_time = nil
        local flight = Group.getByName(groupName)

		if campL.debug then env.info("DCE_CustomSearchThenEngage loop C tick for " .. tostring(groupName) .. " at time " .. tostring(t)) end

        if flight and type(flight.isExist) == 'function' and flight:isExist() then

			local element = getActiveUnit(flight)

			if campL.debug then env.info("DCE_CustomSearchThenEngage loop D active unit for " .. tostring(groupName) .. " is " .. tostring(element and element:getName())) end

            if element then
				if campL.debug then env.info("DCE_CustomSearchThenEngage loop E check landing for " .. tostring(groupName)) end
                -- if group is landing stop the loop
                if SatusGroupAircraft and SatusGroupAircraft[groupName] and SatusGroupAircraft[groupName]["landing"] then
                    -- env.info("DCE_CustomSearchThenEngage RETURN landing " .. tostring(groupName))
					if campL.debug then env.info("DCE_CustomSearchThenEngage loop F landing detected for " .. tostring(groupName) .. ", stopping loop.") end
                    CustomSearchThenEngageActive[groupName] = nil
                    next_time = nil
                else
                   local now = timer.getTime()

					if now - lastAirCheck > AIR_CHECK_INTERVAL then
						lastInAir = element:inAir()
						lastAirCheck = now
					end

					if campL.debug then env.info("DCE_CustomSearchThenEngage loop G inAir for " .. tostring(groupName) .. " is " .. tostring(lastInAir)) end

					if lastInAir then

						if campL.debug then env.info("DCE_CustomSearchThenEngage loop H in air, checking cache for " .. tostring(groupName)) end

                        -- refresh cached infos (playerName, desc) but cache limits calls
                        local cached = refreshUnitCache(element)
                        if not (cached and cached.playerName) then
                            local cntrl = flight:getController()

							if campL.debug then env.info("DCE_CustomSearchThenEngage loop I no playerName, got controller for " .. tostring(groupName) .. ": " .. tostring(cntrl)) end
                            if cntrl then
                                -- local pos = element:getPoint()
								if not lastPos or (now - lastPosTime > POSITION_UPDATE_INTERVAL) then
									lastPos = element:getPoint()
									lastPosTime = now
								end

                                local pos = lastPos
								local elementId = element:getID()
								local catEntry = elementId and Cache_UnitCategoryByGetID[elementId]
								local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)
                                local task = buildTask(isHelo, pos.x, pos.z, radius)

								if campL.debug then env.info("DCE_CustomSearchThenEngage loop J built task for " .. tostring(groupName) .. ": " .. TableSerialization(task, 0)) end

								if isHelo then
									if campL.debug then env.info("DCE_CustomSearchThenEngage J2 : isHelo: " .. tostring(groupName)) end
								end

                                cntrl:setOption(AI.Option.Air.id.PROHIBIT_AG, true)
                                local okPush, errPush = pcall(function() cntrl:pushTask(task) end)
                                if not okPush then
                                    if campL.debug then env.info("DCE_CustomSearchThenEngage J3: pushTask failed: " .. tostring(errPush)) end
                                end

                                next_time = t + RECHECK_INTERVAL
                            else
                                next_time = t + RECHECK_INTERVAL
                            end
                        else
                            -- player onboard, recheck later
                            next_time = t + RECHECK_INTERVAL
                        end
                    else
                        -- not in air, recheck later
                        next_time = t + RECHECK_INTERVAL
                    end
                end
            else
                -- no active element found, recheck later
                next_time = t + RECHECK_INTERVAL
            end
        else
            -- flight gone -> cleanup
            CustomSearchThenEngageActive[groupName] = nil
            next_time = nil
        end

		return next_time
    end
	
	timer.scheduleFunction(loop, nil, timer.getTime() + 1)
end



----------------------------------------------------------------------------------------------------
----- CustomIntercept (etape 1 : fiabilite, CAP limitee dans le temps, retour base)
----------------------------------------------------------------------------------------------------
-- Appele par le waypoint W2 de GCIscript : CustomIntercept(cible, inter, camp, vitesse, xCAP, yCAP)
-- Etats : INTERCEPT -> CAP (CAP_DURATION s, repart de zero apres chaque engagement) -> RTB
-- 19/12/2026 : version jouee avant la recherche du bug de l'ailier, avec deux corrections du leader gardees :
--   route de CAP = position actuelle -> point de CAP (orbite limitee) -> atterrissage (13/12, voir goCAP)
--   plus de resetTask avant setTask dans goCAP et sendRTB (15/12)
--   L'option 35 (echange de position dans la formation) est posee par DCE_GCIscript (W1 et setOption).
-- Des qu'un avion du vol s'est pose, le script n'envoie plus aucun ordre au groupe : DCS gere les restants.
-- LOGS : "DCE_CINT" dans dcs.log, seulement si la mission est en debug (campL.debug) ET CINT_LOG = true
--        (les erreurs restent toujours visibles)
do
	local CINT_LOG = true

	local MAX_INTERCEPT_RANGE = 100000 -- m
	local KEEP_TARGET_DIST = 10000  -- m : sous cette distance on garde la meme cible
	local REEVAL_INTERVAL = 15      -- s
	local CAP_DURATION = 600        -- s
	local CAP_ALT = 6000            -- m
	local CAP_SPEED = 200           -- m/s
	local RTB_SPEED = 220           -- m/s
	local RTB_LAND_ALT = 2000       -- m
	local MAX_ERRORS = 5            -- erreurs consecutives avant abandon de la surveillance

	local interceptors = {}         -- [nom du groupe] = etat

	local function clog(txt)
		if CINT_LOG and campL and campL.debug then env.info("DCE_CINT " .. txt) end
	end

	local function cerr(txt)
		env.info("DCE_CINT ERREUR " .. txt)
	end

	-- export du plan de vol / de la tache, seulement en debug
	local function dumpDebug(name, label, data)
		if not (campL and campL.debug and io and PathDCE and TableSerialization) then return end
		local clean = name:gsub('[%p%c%s]', '_')
		local f = io.open(
			PathDCE .. "Debug\\" .. clean .. "_Intercept_" .. label .. "_" .. tostring(timer.getTime()) .. ".lua", "w")
		if f then
			f:write("params = " .. TableSerialization(data, 0))
			f:close()
		end
	end

	local function setMemory(name, value)
		GroupStateMemory = GroupStateMemory or {}
		GroupStateMemory[name] = value
	end

	-- premiere unite en vol d'un groupe (nil sinon)
	local function airUnit(group)
		if not group or not group:isExist() then return nil end
		local u = group:getUnit(1)
		if u and u:isExist() then
			if u:inAir() then return u end
			return nil
		end
		local units = group:getUnits()
		for i = 1, #units do
			u = units[i]
			if u and u:isExist() and u:inAir() then return u end
		end
		return nil
	end

	local function dist2D(a, b)
		local dx, dz = a.x - b.x, a.z - b.z
		return math.sqrt(dx * dx + dz * dz)
	end

	-- choix de cible : meme logique qu'avant (sera revu aux etapes 2 et 3)
	local function chooseTarget(st, interPos)
		if st.targetName then
			local group = Group.getByName(st.targetName)
			local u = airUnit(group)
			if not u then
				st.targetName = nil
			elseif dist2D(u:getPoint(), interPos) < KEEP_TARGET_DIST then
				return st.targetName
			end
		end

		local enemy = (st.side == "red") and coalition.side.BLUE or coalition.side.RED
		local categories = { Group.Category.AIRPLANE, Group.Category.HELICOPTER }
		local bestName, bestScore = nil, math.huge

		for c = 1, #categories do
			local groups = coalition.getGroups(enemy, categories[c]) or {}
			for i = 1, #groups do
				local u = airUnit(groups[i])
				if u then
					local p = u:getPoint()
					local d = dist2D(p, interPos)
					if d < MAX_INTERCEPT_RANGE then
						local v = u:getVelocity()
						local approaching = (p.x - interPos.x) * v.x + (p.z - interPos.z) * v.z < 0
						local score = approaching and d * 0.6 or d
						if score < bestScore then
							bestName, bestScore = groups[i]:getName(), score
						end
					end
				end
			end
		end
		return bestName
	end

	local function engage(st, targetName)
		st.state = "INTERCEPT"
		st.targetName = targetName
		st.capStart = nil
		setMemory(st.name, "INTERCEPT")
		clog(st.name .. " INTERCEPT cible " .. targetName)

		timer.scheduleFunction(function()
			-- l'etat a pu changer pendant le delai
			if interceptors[st.name] ~= st or st.noOrder or st.state ~= "INTERCEPT" or st.targetName ~= targetName then return end
			local ok, err = pcall(function()
				local group = Group.getByName(st.name)
				local target = Group.getByName(targetName)
				if not (group and group:isExist() and target and target:isExist()) then return end
				local task = {
					id = 'EngageGroup',
					params = {
						visible = false,
						groupId = target:getID(),
						priority = 1,
						weaponType = 1069547520,
					},
				}
				group:getController():pushTask(task)
				dumpDebug(st.name, "pushTask", task)
			end)
			if not ok then cerr(st.name .. " engagement : " .. tostring(err)) end
		end, nil, timer.getTime() + 1.5)
	end


	-- base de retour : donnees GCI du vol, sinon dernier waypoint "Land" du plan d'origine
	local function findHome(st)
		local tpl = MissGroupByName and MissGroupByName[st.name]
		local pts = tpl and tpl.route and tpl.route.points
		local side = GCI and GCI.Interceptor and GCI.Interceptor[st.side]
		local flight = side and side.assigned and side.assigned[st.name]

		if flight and flight.airdromeId then
			local ab = flight.baseName and Airbase.getByName(flight.baseName)
			if ab and ab:isExist() then
				local desc = ab:getDesc()
				if desc and desc.category == Airbase.Category.SHIP then
					-- porte-avions : position actuelle ; airdromeId de GCIdata = unitId du navire
					local p = ab:getPoint()
					return { x = p.x, y = p.z, linkUnit = flight.airdromeId, label = flight.baseName }
				end
			end
			-- navire introuvable (coule) : son unitId ne doit pas etre pris pour un aerodrome
			local fromShip = pts and pts[1] and pts[1].linkUnit
			if flight.x and flight.y and not fromShip then
				return { x = flight.x, y = flight.y, airdromeId = flight.airdromeId, label = tostring(flight.baseName) }
			end
		end

		local last = pts and pts[#pts]
		if last and last.type == "Land" then
			return {
				x = last.x,
				y = last.y,
				airdromeId = last.airdromeId,
				linkUnit = last.linkUnit,
				label =
				"plan d'origine"
			}
		end
		return nil
	end


	-- point d'atterrissage pour une base trouvee par findHome (aucun numero de parking impose)
	local function landPointFor(home)
		local landPoint = {
			type = "Land",
			action = "Landing",
			x = home.x,
			y = home.y,
			alt = RTB_LAND_ALT,
			alt_type = "BARO",
			speed = RTB_SPEED,
			speed_locked = true,
			ETA_locked = false,
			task = { id = "ComboTask", params = { tasks = {} } },
		}
		if home.linkUnit then
			landPoint.linkUnit = home.linkUnit
			landPoint.helipadId = home.linkUnit
		else
			landPoint.airdromeId = home.airdromeId
		end
		return landPoint
	end

	-- 13/12/2026 : la route de CAP commence par la position actuelle.
	-- Avant : une route d'UN seul point (le point de CAP). DCS prend le 1er point d'une route pour le point de depart :
	-- route "deja finie" -> le leader rentrait se poser aussitot (MiG-25 du Pack 6 et du Pack 8, log du 13/12).
	-- Maintenant : WP1 = position actuelle, WP2 = point de CAP (orbite limitee a CAP_DURATION s), WP3 = atterrissage a la base.
	-- Le vol rentre donc tout seul a la fin de la CAP, meme si le script n'envoie plus d'ordre (un avion du vol deja pose).
	local function goCAP(st, group, leader)
		local p = leader:getPoint()
		local capX = st.capX or p.x
		local capY = st.capY or p.z

		local points = {
			[1] = {
				type = "Turning Point",
				action = "Turning Point",
				x = p.x,
				y = p.z,
				alt = p.y,
				alt_type = "BARO",
				speed = CAP_SPEED,
				speed_locked = true,
				ETA_locked = false,
				task = { id = "ComboTask", params = { tasks = {} } },
			},
			[2] = {
				type = "Turning Point",
				action = "Turning Point",
				x = capX,
				y = capY,
				alt = CAP_ALT,
				alt_type = "BARO",
				speed = CAP_SPEED,
				speed_locked = true,
				ETA_locked = false,
				task = {
					id = "ComboTask",
					params = {
						tasks = {
							[1] = {
								number = 1,
								id = 'EngageTargets',
								auto = false,
								enabled = true,
								params = {
									targetTypes = { "Air" },
									priority = 0,
									maxDist = 150000,
									maxDistEnabled = true,
								},
							},
							[2] = {
								number = 2,
								id = 'ControlledTask',
								auto = false,
								enabled = true,
								params = {
									task = {
										id = 'Orbit',
										params = {
											pattern = 'Circle',
											speed = CAP_SPEED,
											altitude = CAP_ALT,
										},
									},
									stopCondition = {
										duration = CAP_DURATION,
									},
								},
							},
							[3] = {
								number = 3,
								auto = false,
								id = "WrappedAction",
								name = "BINGO RTB: ignorer le ravito Vol WPT1",
								enabled = true,
								params = {
									action = {
										id = "Option",
										params = { value = 2, name = 6 },
									},
								},
							},
						},
					},
				},
			},
		}
		local home = findHome(st)
		if home then
			points[3] = landPointFor(home)
		end

		local capMission = {
			id = 'Mission',
			params = {
				route = {
					points = points,
				},
			},
		}

		local ctr = group:getController()
		-- 15/12/2026 : pas de resetTask avant setTask : setTask remplace deja la tache ; le reset laissait le controleur sans tache -> RTB du leader
		ctr:setTask(capMission)

		-- fin de CAP vue par la surveillance : trajet jusqu'au point de CAP + CAP_DURATION (+ 60 s de marge)
		local dx, dz = capX - p.x, capY - p.z
		local transit = math.sqrt(dx * dx + dz * dz) / CAP_SPEED

		st.state = "CAP"
		st.targetName = nil
		st.capStart = timer.getTime()
		st.capEnd = st.capStart + transit + CAP_DURATION + 60
		setMemory(st.name, "CAP")
		clog(st.name ..
		" CAP pour " ..
		CAP_DURATION .. " s (trajet " .. math.floor(transit) .. " s), retour " .. (home and home.label or "non defini"))
		dumpDebug(st.name, "CAP", capMission)
	end

	-- route de retour : aucun numero de parking impose
	local function sendRTB(st, group, leader, why)
		st.state = "RTB"
		st.targetName = nil
		st.capStart = nil
		st.capEnd = nil
		setMemory(st.name, "RTB")

		local home = findHome(st)
		if not home then
			cerr(st.name .. " RTB (" .. why .. ") : base introuvable, mission actuelle conservee")
			return
		end

		local p = leader:getPoint()
		local mission = {
			id = 'Mission',
			params = {
				route = {
					points = {
						[1] = {
							type = "Turning Point",
							action = "Turning Point",
							x = p.x,
							y = p.z,
							alt = p.y,
							alt_type = "BARO",
							speed = RTB_SPEED,
							speed_locked = true,
							ETA_locked = false,
							task = { id = "ComboTask", params = { tasks = {} } },
						},
						[2] = landPointFor(home),
					},
				},
			},
		}

		local ctr = group:getController()
		-- 15/12/2026 : pas de resetTask avant setTask (meme raison que dans goCAP)
		ctr:setTask(mission)
		clog(st.name .. " RTB (" .. why .. ") vers " .. home.label)
		dumpDebug(st.name, "RTB", mission)
	end

	-- nombre d'avions du groupe declares bingo (table remplie par DCE_RadioF10)
	local function countBingo(groupId)
		local t = BingoPlaneTab and BingoPlaneTab[groupId]
		local n = 0
		if t then
			for _ in pairs(t) do n = n + 1 end
		end
		return n
	end


	-- retourne false quand la surveillance doit s'arreter
	local function interceptStep(st)
		local group = Group.getByName(st.name)
		if not group or not group:isExist() or group:getID() ~= st.groupId then
			clog(st.name .. " FIN : groupe disparu")
			return false
		end

		local units = group:getUnits()
		local leader = nil
		local nAlive = 0
		local landed = false
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() then
				nAlive = nAlive + 1
				if u:getPlayerName() then
					clog(st.name .. " FIN : groupe avec joueur, jamais pilote par le script")
					return false
				end
				local uName = u:getName()
				if u:inAir() then
					st.flew[uName] = true
					if not leader then leader = u end
				elseif st.flew[uName] then
					landed = true -- a vole et se retrouve au sol
				end
			end
		end
		if nAlive == 0 then
			clog(st.name .. " FIN : plus d'avion")
			return false
		end
		if not leader then
			if st.airborne then
				clog(st.name .. " FIN : pose")
				return false
			end
			return true -- pas encore decolle
		end
		st.airborne = true

		if landed and not st.noOrder then
			st.noOrder = true
			clog(st.name .. " un avion du vol s'est pose : plus aucun ordre envoye au groupe")
		end
		if st.noOrder then return true end

		local nBingo = countBingo(st.groupId)
		if nBingo > st.bingoSeen then
			-- au bingo, DCE_RadioF10 change aussi la tache : on (re)pose notre route de retour
			st.bingoSeen = nBingo
			sendRTB(st, group, leader, "bingo")
			return true
		end
		if st.state == "RTB" then return true end

		local targetName = chooseTarget(st, leader:getPoint())
		if targetName then
			if st.state ~= "INTERCEPT" or st.targetName ~= targetName then
				engage(st, targetName)
			end
		elseif st.state ~= "CAP" then
			goCAP(st, group, leader)
		elseif timer.getTime() >= (st.capEnd or (st.capStart + CAP_DURATION)) then
			sendRTB(st, group, leader, "fin de CAP")
		end
		return true
	end

	local function interceptLoop(st)
		if interceptors[st.name] ~= st then return nil end -- remplace par un nouveau groupe

		local ok, res = pcall(interceptStep, st)
		if not ok then
			st.errors = st.errors + 1
			cerr(st.name .. " (" .. st.errors .. "/" .. MAX_ERRORS .. ") : " .. tostring(res))
			res = (st.errors < MAX_ERRORS)
		else
			st.errors = 0
		end

		if res then return timer.getTime() + REEVAL_INTERVAL end
		interceptors[st.name] = nil
		setMemory(st.name, nil)
		return nil
	end

	function CustomIntercept(argTargetName, argInterName, argFriendSide, argSpeed, argPosX, argPosY)
		local group = Group.getByName(argInterName)
		if not group or not group:isExist() then return end

		local groupId = group:getID()
		local old = interceptors[argInterName]
		if old and old.groupId == groupId then return end -- deja surveille

		local st = {
			name = argInterName,
			groupId = groupId,
			side = argFriendSide,
			capX = tonumber(argPosX),
			capY = tonumber(argPosY),
			airborne = false,
			flew = {},
			bingoSeen = 0,
			errors = 0,
		}
		interceptors[argInterName] = st
		setMemory(argInterName, nil)
		clog(argInterName .. " debut de surveillance (cible initiale " .. tostring(argTargetName) .. ")")

		timer.scheduleFunction(interceptLoop, st, timer.getTime() + 1)
	end
end



----------------------------------------------------------------------------------------------------
----- ForceToLand -----
----------------------------------------------------------------------------------------------------
function Custom_ForceToLand(argGroupName, argSpeed, argAltLanding, argLandingX, argLandingY, argLinkUnit)
    

	env.info( "DCE_Custom_ForceToLand A0 argFlightName |"..tostring(argGroupName).."| argLandingX |"..tostring(argLandingX).."| argLandingY |"..tostring(argLandingY).."| argLinkUnit |"..tostring(argLinkUnit))

	env.info("DCE_Custom_ForceToLand A1 start func() " .. tostring(argGroupName) )

	local groupObj = Group.getByName(argGroupName)
	if groupObj and groupObj:isExist() then
		-- local leaderObj = groupObj:getUnit(1)
	
		-- local units = groupObj:getUnits()
		-- for _, unitObj in ipairs(units) do
        -- if unit and unit:isExist() and unit:isActive() and unit:inAir() then
		
		local unitObj = groupObj:getUnit(1)
		if unitObj and unitObj:isExist() then
			local leaderPosVec3 = unitObj:getPoint()

			local landingPos = { x = argLandingX, y = argLandingY }
			local curPos = { x = leaderPosVec3.x, y = leaderPosVec3.z }
			local initLinkUnit = nil

			if landingPos.x and curPos.y then

				local dist = GetDistance(curPos, landingPos)

				if SatusGroupAircraft and SatusGroupAircraft[argGroupName] then
					local oldRoute = SatusGroupAircraft[argGroupName]["waypoints"]
					initLinkUnit = oldRoute and #oldRoute > 0 and oldRoute[#oldRoute].linkUnit or nil
					SatusGroupAircraft[argGroupName]["forcedLanding"] = true
				else
					env.info(string.format("DCE_Custom_ForceToLand B BUG NO SatusGroupAircraft with " ..
					tostring(argGroupName)))
				end
				local varLinkUnit = argLinkUnit or initLinkUnit

				-- forcer l'atterrissage et marquer

				env.info(string.format("DCE_Custom_ForceToLand C forced landing for %s (dist=%.0f)", argGroupName,
				dist))

				-- Construire une mission simple : WP courant (Turning Point) -> WP atterrissage (Land)
				local newRoute = {
					id = 'Mission',
					params = {
						route = {
							points = {
								[1] = {
									action = "Turning Point",
									type = "Turning Point",
									x = curPos.x,
									y = curPos.y,
									alt = leaderPosVec3.y or 500,
									alt_type = "BARO",
									speed = argSpeed or 230,
									ETA_locked = false,
									task = { id = "ComboTask", params = { tasks = {} } },
								},
								[2] = nil -- on remplira ci-dessous selon landingWp
							}
						}
					}
				}

				-- Si landingWp contient un linkUnit (base/ship), on le réutilise pour avoir un "vrai" landing
				local landPoint = {
					action = "Landing",
					type = "Land",
					alt = argAltLanding or 0,
					alt_type = "RADIO",
					speed = argSpeed or 230,
					x = landingPos.x,
					y = landingPos.y,
					ETA_locked = false,
					task = { id = "ComboTask", params = { tasks = {} } },
				}

				if varLinkUnit then
					landPoint.linkUnit = varLinkUnit
					landPoint.helipadId = varLinkUnit
				end

				newRoute.params.route.points[2] = landPoint

				-- Appliquer en remplaçant la mission : Controller.setTask
				local ctrl = groupObj:getController()
				if ctrl then
                    -- On utilise pcall pour éviter crash si API différente
					
					-- local ok, err = pcall(function()
					-- 	Controller.setTask(ctrl, newRoute)
                    -- end)
					
                    Controller.setTask(ctrl, newRoute)
					
					-- if not ok then
					-- 	env.info("DCE_Custom_ForceToLand D Controller.setTask failed: " .. tostring(err))
					-- 	return false
					-- end
					env.info("DCE_Custom_ForceToLand E  mission d'atterrissage appliquée pour " .. tostring(groupObj:getName()))
					return true
				end



				if campL.debug then
					--export custom mission log
					local current_time = timer.getTime()
					local logStr = "newRoute = " .. TableSerialization(newRoute, 0)
					local flightNameClean = argGroupName:gsub('[%p%c%s]', '_')
					local logFile = io.open(
					PathDCE .. "Debug\\" .. flightNameClean .. "_" .. "Custom_ForceToLand" .. "_" .. tostring(current_time) .. ".lua", "w")
					if logFile then
						logFile:write(logStr)
						logFile:close()
					else
						env.info("DCE_Custom_ForceToLand F Failed to open log file for writing.")
					end
				end
				-- break
			else
				env.info("DCE_Custom_ForceToLand Z ERROR missing landingPos or curPos")
				_affiche(landingPos, "DCE_Custom_ForceToLand C landingPos")
				_affiche(curPos, "DCE_Custom_ForceToLand D curPos")
			end
		end
	end
end


----------------------------------------------------------------------------------------------------
----- orbit position task -----
----------------------------------------------------------------------------------------------------

--lets flight orbit at the current position the task was applied (regardless of waypoints)
function OrbitPosition(arg_FlightName, arg_Alt, arg_Speed, arg_UntilTime)
	
	local flight = Group.getByName(arg_FlightName)							--get group
	local current_time0 = timer.getTime()
	-- env.info(
	-- 	"DCE_Orbit A, grpname |"..tostring(arg_FlightName).."|Alt|"..tostring(arg_Alt).."|Speed|"
	-- 	..tostring(arg_Speed).."|UntilTime|"..tostring(arg_UntilTime).."|current_time0|"..tostring(current_time0)
	-- )

	local function execute()
		-- env.info("DCE_Orbit B ")

		if flight then														--group still exists

			local current_time = timer.getTime()
			env.info( "DCE_Orbit C "..tostring(arg_FlightName).." "..tostring(current_time))

			-- local var_duration = tonumber(UntilTime) - current_time

			local leader = flight:getUnit(1)								--get first unit in group
			local cntrl = flight:getController()							--get controller of group
			local posVec3 = leader:getPoint()									--get position

			local task_entry = {
				["enabled"] = true,
				["auto"] = false,
				["id"] = "ControlledTask",
				["number"] = 1,
				["params"] =
				{
					["task"] =
					{
						["id"] = "Orbit",
						["params"] =
						{
							["altitude"] = arg_Alt,
							["pattern"] = "Circle",
							["speed"] = arg_Speed,
							["point"] = { x = posVec3.x, y = posVec3.z},
						},
					},
					["stopCondition"] =
					{
						["time"] = tonumber(arg_UntilTime),
						-- ["duration"] = tonumber(var_duration),
					}
				}
			}
			cntrl:pushTask(task_entry)										--set task for group

			-- if campL.debug then
			-- 	local logStr = "OrbitPosition = " .. TableSerialization(task_entry, 0)
			-- 	local flightNameClean = arg_FlightName:gsub('[%p%c%s]', '_')
			-- 	local logFile = io.open(PathDCE.."Debug\\"..flightNameClean.."_".. "OrbitPosition_"..current_time..".lua", "w")
			-- 	if logFile then
			-- 		logFile:write(logStr)
			-- 		logFile:close()
			-- 	else
			-- 		env.info("DCE_OrbitPosition: Failed to open log file for writing.")
			-- 	end
			-- end
		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 2)

end


----------------------------------------------------------------------------------------------------
------------------------------------ RTB task ------------------------------------------------------
----------------------------------------------------------------------------------------------------

--actualizes the xy position of the CV/base to assign a correct position to WPT landing
function Custom_RTB_2_Base(grpname, BaseName, speed, alt)
	
	env.info( "Custom_RTB_2_Base A, grpname |"..tostring(grpname).."|"..tostring(BaseName).."|"..tostring(speed).."|"..tostring(alt))

	local function execute()

		local flight = Group.getByName(grpname)								--get Group
		if not flight or not flight:isExist() then return end				--groupe disparu (detruit, retire)
		local gpGid = Group.getID(flight)
		local leader = flight:getUnit(1)									--get first unit in group
		local base = Unit.getByName(BaseName)								--trouve le CV si c'en est un

		if not base or base == nil then
			base = Airbase.getByName(BaseName)								--trouve la base si c'est un Airbase

			if not base or base == nil then									--trouve la base si le nom est incomplet
				if  baseFullName[BaseName] then
					BaseName =  baseFullName[BaseName]
					base = Airbase.getByName(BaseName)
					env.info( "Custom_RTB_2_Base B, BaseName |"..tostring(BaseName).."| base |"..tostring(base))
				end
			end

			env.info( "Custom_RTB_2_Base C, BaseName |"..tostring(BaseName).."| base |"..tostring(base))
			-- _affiche(base, "Custom_RTB_2_Base D base")
		end

		if leader and base  then													--unit still exists

			-- env.info( "Custom_RTB_2_Base, PASSE if flight and Base ")
			-- trigger.action.outText( "Custom_RTB_2_Base, PASSE if flight and Base ", 30)

			local posFlightVec3 = leader:getPoint()									--get position
			local pt_start = {
				x = posFlightVec3.x,
				y = posFlightVec3.z,
				z = posFlightVec3.y,
			}

			local posBaseVec3 = base:getPoint()										--get position	
			local uId = base:getID()
			local pt_landing = {
				x = posBaseVec3.x,
				y = posBaseVec3.z,
				z = posBaseVec3.y,
				Id = uId,
			}

			local current_time = timer.getTime()
			local distance01 = math.sqrt(math.pow(pt_start.x - pt_landing.x, 2) + math.pow(pt_start.y - pt_landing.y, 2))

			local route = {}
			route = {
					[1] =
					{
						["alt"] = tonumber(pt_start.z + 100),
						["action"] = "Turning Point",
						["type"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = speed,
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["ETA"] = current_time + 1 ,
						["ETA_locked"] = true,
						["y"] = pt_start.y,
						["x"] = pt_start.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					}, -- end of [1]  
				[2] =
				{
					["alt"] = tonumber((pt_start.z + pt_landing.z + 100) / 2),
					["action"] = "Landing",
					["alt_type"] = "BARO",
					["speed"] = speed,
					["task"] =
					{
						["id"] = "ComboTask",
						["params"] =
						{
							["tasks"] =
							{
							}, -- end of ["tasks"]
						}, -- end of ["params"]
					}, -- end of ["task"]
					["type"] = "Land",
					["ETA"] = (distance01 / speed) + current_time,
					["ETA_locked"] = false,
					["y"] = pt_landing.y,
					["x"] = pt_landing.x,
					["name"] = "",
					["formation_template"] = "",
					["speed_locked"] = true,
					['linkUnit'] = pt_landing.Id,
					['helipadId'] = pt_landing.Id,
				}
			}

			local Mission = {
				id = 'Mission',
				params = {
					route = {
						points = route
					}
				}
			}

			if campL.debug then
				local logStr = "Custom_RTB_2_Base = " .. TableSerialization(Mission, 0)
				local grpnameClean = grpname:gsub('[%p%c%s]', '_')
				local logFile = io.open(PathDCE.."Debug\\"..grpnameClean.."_".. "Custom_RTB_2_Base.lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				else
					env.info("DCE_Custom_RTB_2_Base: Failed to open log file for writing.")
				end
			end
			env.info( "Custom_RTB_2_Base M,  setTask ")

			--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
			LastInjectFlightPlan[gpGid] = Mission

			local ctr = flight:getController()
			Controller.setTask(ctr, Mission)


		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)

end	--Custom_RTB_2_Base


----------------------------------------------------------------------------------------------------
------------------------------------ Custom_AddWptSAR task ------------------------------------------
----------------------------------------------------------------------------------------------------

--ajoute des wpt lorsqu'il trouve un EjectedPilot en plus
--04/12/2026 : retour CSAR sans repasser par la zone de ramassage d'origine (voir le bloc "CSAR" plus bas)
--13/12/2026 : les commandes de waypoint sont construites avec string.format("%q") : un nom avec apostrophe (base Tha'lah, groupe...) ne casse plus la commande
function Custom_AddWptSAR(grpname, baseName, mgrsChute, speed, alt)
	local current_time = timer.getTime()
	env.info("current_time: " ..
	tostring(current_time) ..
	" Custom_AddWptSAR A, grpname |" ..
	tostring(grpname) .. "|" .. tostring(baseName) .. "|" .. tostring(speed) .. "|" .. tostring(alt))

	--rayon (m) de la zone de ramassage d'origine autour du point "Attack" : les points dedans (Attack, Target, Egress...) sont deja faits
	local SAR_ZONE_RAMASSAGE = 1000

	--fin de route de retour memorisee par groupe (sert si "Attack" n'est plus trouvable)
	if not CSAR_RouteRetour then CSAR_RouteRetour = {} end

	--tache "Script" a coller dans un ComboTask de waypoint
	local function scriptTask(num, cmd)
		return
		{
			["enabled"] = true,
			["auto"] = false,
			["id"] = "WrappedAction",
			["number"] = num,
			["params"] =
			{
				["action"] =
				{
					["id"] = "Script",
					["params"] =
					{
						["command"] = cmd,
					},
				},
			},
		}
	end

	--numero du point nomme "Attack" dans une liste de waypoints (0 si absent)
	local function findAttackPoint(pts)
		if pts then
			for Npoint, point in ipairs(pts) do
				if point.name == "Attack" then
					return Npoint
				end
			end
		end
		return 0
	end

	--le point est-il dans la zone de ramassage d'origine ? (jamais vrai pour un point d'atterrissage)
	local function dansZone(p, ax, ay)
		if type(p) ~= "table" or p.type == "Land" then return false end
		local px, py = tonumber(p.x), tonumber(p.y)
		if not (px and py and ax and ay) then return false end
		return (px - ax) ^ 2 + (py - ay) ^ 2 < SAR_ZONE_RAMASSAGE ^ 2
	end

	--retire d'un waypoint les scripts qui ne doivent plus tourner au retour :
	--Custom_SAR / Custom_AddWptSAR (ramassage non voulu) et Custom_Altitude (numero de tag de l'ancienne route, faux ici)
	local function retireScripts(pt)
		local t = pt and pt.task and pt.task.params and pt.task.params.tasks
		if type(t) ~= "table" then return end
		local garde = {}
		local keys = {}
		for k, _ in pairs(t) do
			if type(k) == "number" then keys[#keys + 1] = k end
		end
		table.sort(keys)
		for _, k in ipairs(keys) do
			local tk = t[k]
			if type(tk) == "table" then
				local cmd = tk.params and tk.params.action and tk.params.action.params and
				tk.params.action.params.command
				cmd = cmd and tostring(cmd)
				if not (cmd and (string.find(cmd, "Custom_SAR(", 1, true) or string.find(cmd, "Custom_AddWptSAR(", 1, true)
						or string.find(cmd, "Custom_Altitude(", 1, true))) then
					garde[#garde + 1] = tk
					tk.number = #garde
				end
			end
		end
		pt.task.params.tasks = garde
	end

	local function execute()
		local flight = Group.getByName(grpname)
		if not flight or not flight:isExist() then
			return
		end

		local coalitionId = tostring(flight:getCoalition()) --obligé pour le string, car 0 est impossible en numerotation de table
		local leader = flight:getUnit(1)
		local base = Unit.getByName(baseName)         --trouve le CV si c'en est un
		local gpGid = Group.getID(flight)

		if not base or base == nil then
			base = Airbase.getByName(baseName) --trouve la base si c'est un Airbase

			if not base or base == nil then --trouve la base si le nom est incomplet
				if baseFullName[baseName] then
					baseName = baseFullName[baseName]
					base = Airbase.getByName(baseName)
				end
			end
		end

		if leader and base then
			local posFlightVec3 = leader:getPoint()
			local pt_start = {
				x = posFlightVec3.x,
				y = posFlightVec3.z,
				z = posFlightVec3.y,
			}
			local pt_dest = {
				x = 0,
				y = 0,
				z = 0,
				Id = 0,
			}
			local fuelPercent = Unit.getFuel(leader)

			local posBaseVec3 = base:getPoint()
			local uId = base:getID()

			local pt_landing = {
				x = posBaseVec3.x,
				y = posBaseVec3.z,
				z = posBaseVec3.y,
				Id = uId,
			}

			current_time = timer.getTime()
			local distanceLanding = math.sqrt(math.pow(pt_start.x - pt_landing.x, 2) +
			math.pow(pt_start.y - pt_landing.y, 2))
			local selectedDistance = 999999
			local nb_survivor = 0

			for MGRS_Chute, zone in pairs(ZoneSAR) do
				for N_Pilot, uPilot in ipairs(zone) do
					if string.lower(uPilot.sideName) == CoalitionIdAlphaToName[coalitionId] then
						if uPilot.name and uPilot.embarked ~= true and (uPilot.status == "MIA" or uPilot.status == "EVAC_possible") and uPilot.pos then
							local distance = math.sqrt(math.pow(pt_start.x - uPilot.pos.x, 2) +
								math.pow(pt_start.y - uPilot.pos.y, 2))
							if distance < selectedDistance then
								selectedDistance = distance
								pt_dest = {
									x = uPilot.pos.x,
									y = uPilot.pos.y,
									z = land.getHeight({
										x = uPilot.pos.x,
										y =
											uPilot.pos.y
									}),
									Id = 0
								}
								nb_survivor = nb_survivor + 1
							end
						end
					end
				end
			end

			local newRoute = {}
			if nb_survivor >= 1 and fuelPercent >= 0.5 and selectedDistance < 15001 then
				local distance01 = math.sqrt(math.pow(pt_start.x - pt_dest.x, 2) + math.pow(pt_start.y - pt_dest.y, 2))
				local heading = GetHeading({ x = pt_dest.x, y = pt_dest.y }, { x = pt_landing.x, y = pt_landing.y })
				local pt_inter = GetOffsetPoint({ x = pt_dest.x, y = pt_dest.y }, heading, 1000)

				pt_inter.alti = land.getHeight({ x = pt_inter.x, y = pt_inter.y })

				newRoute = {
					[1] =
					{
						["alt"] = tonumber(pt_start.z + 100),
						["action"] = "Turning Point",
						["type"] = "Turning Point",
						["alt_type"] = "BARO",
						["name"] = "if nb_survivor >= 1",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(1,
										string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["ETA"] = current_time,
						["ETA_locked"] = true,
						["y"] = pt_start.y,
						["x"] = pt_start.x,
						["formation_template"] = "",
						["speed_locked"] = true,
					}, -- end of [1]
					[2] =
					{
						["alt"] = tonumber(pt_dest.z + 100),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = current_time + 1,
						["ETA_locked"] = false,
						["y"] = pt_dest.y,
						["x"] = pt_dest.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[3] =
					{
						["alt"] = tonumber(pt_dest.z + 100),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(1,
										-- %q : un nom de base avec apostrophe (ex. Tha'lah) cassait la commande (log du 12/12)
										string.format("Custom_SAR(%q, %q, %q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName),
											tostring(pt_landing.x), tostring(pt_landing.y), tostring(mgrsChute), tostring(speed), tostring(alt))),
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = (distance01 / speed) + current_time,
						["ETA_locked"] = false,
						["y"] = pt_dest.y,
						["x"] = pt_dest.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[4] =
					{
						["alt"] = tonumber(pt_inter.alti + 250),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(2,
										string.format("Custom_Altitude(%q, '  nil  ', '4')", tostring(grpname))), -- %q : nom protege
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = current_time + 1,
						["ETA_locked"] = false,
						["y"] = pt_inter.y,
						["x"] = pt_inter.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[5] =
					{
						["alt"] = tonumber((pt_dest.z + pt_landing.z + 100) / 2),
						["action"] = "Landing",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Land",
						["ETA"] = (distanceLanding / speed) + current_time,
						["ETA_locked"] = false,
						["y"] = pt_landing.y,
						["x"] = pt_landing.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
						['linkUnit'] = tonumber(pt_landing.Id),
						['helipadId'] = tonumber(pt_landing.Id),
					}
				}
			else --si rien d'autre, on rentre à la base
				--CSAR : retour par la FIN de la route originale (ce qui suit la zone de ramassage : Split, Land...), jamais en ligne droite.
				--La route d'origine est cherchee en premier dans MissGroupByName, car Custom_SAR a ecrase LastInjectFlightPlan avec sa propre
				--route, qui ne contient plus "Attack".
				--04/12/2026 :
				--  * les points de la zone de ramassage d'origine (a moins de SAR_ZONE_RAMASSAGE m du point "Attack" : Attack, Target, Egress...)
				--    ne sont plus recopies : apres un detour vers un 2e pilote, l'helico ne repasse plus par le 1er ;
				--  * ces points sont aussi RETIRES du plan de vol original (MissGroupByName) ;
				--  * la fin de route gardee est memorisee (CSAR_RouteRetour) : si "Attack" n'est plus trouvable, on la reprend.
				--  Le 1er point du retour = position actuelle avec Custom_Altitude tag 1 : le trajet est recalcule par les vallees.
				local copyRoute = nil
				if GetGroupTask(grpname) == "CSAR" then
					local src
					local attackPoint = 0

					local mg = MissGroupByName and MissGroupByName[grpname]
					src = mg and mg.route and mg.route.points
					attackPoint = findAttackPoint(src)

					if attackPoint == 0 then
						local lastPlan = LastInjectFlightPlan and LastInjectFlightPlan[gpGid]
						src = lastPlan and lastPlan.params and lastPlan.params.route and lastPlan.params.route.points
						attackPoint = findAttackPoint(src)
					end

					local suite = nil --points du retour, apres la zone de ramassage
					if attackPoint > 0 then
						local copie = Deepcopy(src)
						local ax, ay = tonumber(copie[attackPoint].x), tonumber(copie[attackPoint].y)

						suite = {}
						local nRetire = 0
						for i = attackPoint + 1, #copie do
							if dansZone(copie[i], ax, ay) then
								nRetire = nRetire + 1
							else
								suite[#suite + 1] = copie[i]
							end
						end

						--retire la zone de ramassage (Attack compris) du plan de vol original
						if mg and mg.route and src == mg.route.points and ax and ay then
							local garde = {}
							for _, p in ipairs(mg.route.points) do
								if not dansZone(p, ax, ay) then garde[#garde + 1] = p end
							end
							env.info("DCE_Custom_AddWptSAR CSAR " ..
								tostring(grpname) .. " : zone de ramassage retiree du plan original ("
								.. tostring(#mg.route.points) .. " -> " .. tostring(#garde) .. " points)")
							mg.route.points = garde
						end

						if #suite > 0 then
							CSAR_RouteRetour[grpname] = Deepcopy(suite)
						end
						env.info("DCE_Custom_AddWptSAR CSAR " .. tostring(grpname) .. " : retour = " .. tostring(#suite)
							.. " points d'origine, " .. tostring(nRetire) .. " points de ramassage sautes")
					elseif CSAR_RouteRetour[grpname] then
						suite = Deepcopy(CSAR_RouteRetour[grpname])
						env.info("DCE_Custom_AddWptSAR CSAR " ..
						tostring(grpname) .. " : Attack introuvable, fin de route memorisee reprise")
					end

					if suite and #suite > 0 then
						for i = 1, #suite do
							retireScripts(suite[i])
						end

						--point de depart = position actuelle ; son Custom_Altitude (tag 1) lance le calcul du retour par les vallees
						copyRoute = {
							[1] =
							{
								["alt"] = tonumber(pt_start.z + 100),
								["action"] = "Turning Point",
								["type"] = "Turning Point",
								["alt_type"] = "BARO",
								["name"] = "Retour CSAR",
								["speed"] = tonumber(speed) or tonumber(suite[1].speed) or 55,
								["task"] =
								{
									["id"] = "ComboTask",
									["params"] =
									{
										["tasks"] =
										{
											[1] = scriptTask(1,
												string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
										}, -- end of ["tasks"]
									}, -- end of ["params"]
								}, -- end of ["task"]
								["ETA"] = current_time,
								["ETA_locked"] = true,
								["y"] = pt_start.y,
								["x"] = pt_start.x,
								["formation_template"] = "",
								["speed_locked"] = true,
							},
						}
						for i = 1, #suite do
							copyRoute[#copyRoute + 1] = suite[i]
						end
					end
				end

				if copyRoute then
					newRoute = copyRoute
				else --pas de CSAR, ou pas de route d'origine exploitable : route generique (depart avec tag 1, puis Landing)
					newRoute = {
						[1] =
						{
							["alt"] = tonumber(pt_start.z + 100),
							["action"] = "Turning Point",
							["type"] = "Turning Point",
							["alt_type"] = "BARO",
							["name"] = "ELSE SAR&Autre",
							["speed"] = tonumber(speed),
							["task"] =
							{
								["id"] = "ComboTask",
								["params"] =
								{
									["tasks"] =
									{
										[1] = scriptTask(1,
											string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
									}, -- end of ["tasks"]
								}, -- end of ["params"]
							}, -- end of ["task"]
							["ETA"] = current_time + 1,
							["ETA_locked"] = true,
							["y"] = pt_start.y,
							["x"] = pt_start.x,
							["formation_template"] = "",
							["speed_locked"] = true,
						}, -- end of [1]
						[2] =
						{
							["alt"] = tonumber((pt_dest.z + pt_landing.z + 100) / 2),
							["action"] = "Landing",
							["alt_type"] = "BARO",
							["speed"] = tonumber(speed),
							["task"] =
							{
								["id"] = "ComboTask",
								["params"] =
								{
									["tasks"] =
									{
									}, -- end of ["tasks"]
								}, -- end of ["params"]
							}, -- end of ["task"]
							["type"] = "Land",
							["ETA"] = (distanceLanding / speed) + current_time,
							["ETA_locked"] = false,
							["y"] = pt_landing.y,
							["x"] = pt_landing.x,
							["name"] = "",
							["formation_template"] = "",
							["speed_locked"] = true,
							['linkUnit'] = tonumber(pt_landing.Id),
							['helipadId'] = tonumber(pt_landing.Id),
						}
					}
				end --if copyRoute
			end --if nb_survivor >= 1 and fuelPercent >= 0.5 and selectedDistance < 15001

			local Mission = {
				id = 'Mission',
				params = {
					route = {
						points = newRoute
					}
				}
			}

			if campL.debug then
				local logStr = "Custom_AddWptSAR = " .. TableSerialization(Mission, 0)
				local grpnameClean = grpname:gsub('[%p%c%s]', '_')
				local logFile = io.open(PathDCE .. "Debug\\" .. grpnameClean ..
				"_Custom_AddWptSAR_" .. current_time .. ".lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				end
			end

			--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
			LastInjectFlightPlan[gpGid] = Mission
			local ctr = flight:getController()
			Controller.setTask(ctr, Mission)
		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)
end --Custom_AddWptSAR



----------------------------------------------------------------------------------------------------
-------------------------------------------- SAR task ----------------------------------------------
----------------------------------------------------------------------------------------------------

--Makes a personalized approach depending on the presence of a landing point or a soldier or the sea 
function Custom_SAR(grpname, baseName, baseNameX, baseNameY, mgrsChute, speed, alt)
	
    local current_time = timer.getTime()
	local t0
	
    local function execute()
	
		current_time = timer.getTime()
		local flight = Group.getByName(grpname)								--get Group
		if not flight or not flight:isExist() then return end				--groupe disparu avant l'execution (1 s apres l'appel)
		local leader = flight:getUnit(1)									--get first unit in group
		if not leader then return end
		local base = Unit.getByName(baseName)								--get unit
		local grpCoalitionId = tostring(flight:getCoalition())
		local gpGid = Group.getID(flight)

		local posFlightVec3 = leader:getPoint()									--get position
		local currentPos = {
			x = posFlightVec3.x,
			y = posFlightVec3.z,
			z = posFlightVec3.y,
		}

		-- local uSAR_Speed = speed /2 *3
		local pt_dest = {
			x = 0,
			y = 0,
			z = 0,
			Id = 0,
			SoldierGroupID = 0,
			landingPossible = false,
			uPilotName = "",
		}

		local posBaseVec3
		local uId
		local baseNameZ = land.getHeight({x = baseNameX, y = baseNameY})
		local pt_landing = {
			x = baseNameX,
			y = baseNameY,
			z = baseNameZ,
		}

		--TODO CV est aussi une base, il faut donc lui coller l'alti, ici aussi

		if base then
			posBaseVec3 = base:getPoint()
			uId = base:getID()

			pt_landing.x = posBaseVec3.x
			pt_landing.y = posBaseVec3.z
			pt_landing.Id = uId

		end

		--TODO ajouter la distinction par camp (???)
		local posEjectPilotVec3

		local selected_distance = 9999999
		local selectedEjection = {}

		--13/12/2026 : le pilote vise (5e argument : nom du pilote, ou nom de la zone MGRS) est choisi en priorite, sans limite de distance.
		--Utile quand Custom_SAR est lance juste apres le decollage (WP2 pres de la base) : le pilote peut etre a plus de 15 km.
		--S'il n'est pas (ou plus) eligible : le plus proche a moins de 15 km, comme avant.
		local wanted = tostring(mgrsChute or "")
		local bestWanted = nil		-- meilleur candidat parmi les pilotes vises (sans limite de distance)
		local bestNear = nil		-- meilleur candidat a moins de 15 km

		for MGRS_Chute, zone in pairs(ZoneSAR) do
			for N_Pilot, uPilot in ipairs(zone) do
				if  string.lower(uPilot.sideName) ==  CoalitionIdAlphaToName[grpCoalitionId]  then
					local authorisesRescue = true
					local wrongSide = false
					local eny_Side = DCS_ENI_Side[uPilot.sideName]
					if GetGroupTask(grpname) ~= "CSAR" and campL.boundary and campL.boundary[eny_Side] and campL.boundary[eny_Side] ~= nil then
						wrongSide =  CheckPointInPoly_XY_2({x=uPilot.pos.x,y=uPilot.pos.y} , campL.boundary[eny_Side])
						if wrongSide  then
							authorisesRescue = false
						end
					end

					if authorisesRescue and uPilot.name and uPilot.name ~= nil and not uPilot.embarked then

						local unitPilot = Unit.getByName(uPilot.name)
						local temp_x, temp_y, temp_z = 0, 0, 0
						local distance = 0
						local temp_SoldierGroupID = 0
						local temp_landingPossible = uPilot.landingPossible

						if uPilot.pos.surfaceType == 3 then												--dans l'eau: pas de soldat
							temp_x, temp_y, temp_z = uPilot.pos.x, uPilot.pos.y, uPilot.pos.z
							temp_SoldierGroupID = 0
						elseif unitPilot and unitPilot ~= nil then
							posEjectPilotVec3 = unitPilot:getPoint()
							temp_x, temp_y, temp_z = posEjectPilotVec3.x, posEjectPilotVec3.z, posEjectPilotVec3.y
							temp_SoldierGroupID = unitPilot:getGroup():getID()
							-- temp_landingPossible = unitPilot.landingPossible

						end

						--pas de soldat et pas dans l eau : position inconnue (0,0), pilote ignore
						if not (temp_x == 0 and temp_y == 0) then
							distance = math.sqrt(math.pow(currentPos.x - temp_x, 2) + math.pow(currentPos.y - temp_y, 2))

							local cand = {
								distance = distance,
								x = temp_x, y = temp_y, z = temp_z,
								landingPossible = temp_landingPossible,
								SoldierGroupID = temp_SoldierGroupID,
								uPilot = uPilot,
							}
							if wanted ~= "" and (uPilot.name == wanted or MGRS_Chute == wanted) then
								if not bestWanted or distance < bestWanted.distance then bestWanted = cand end
							end
							if distance <= 15000 and (not bestNear or distance < bestNear.distance) then
								bestNear = cand
							end
						end
					end
				end
			end
		end

		local chosen = bestWanted or bestNear
		if chosen then
			selected_distance = chosen.distance
			pt_dest.x = chosen.x
			pt_dest.y = chosen.y
			pt_dest.z = chosen.z
			pt_dest.landingPossible = chosen.landingPossible
			pt_dest.SoldierGroupID = chosen.SoldierGroupID
			pt_dest.uPilotName = chosen.uPilot.name
			selectedEjection = chosen.uPilot
			if campL and campL.debug then
				env.info("DCE_Custom_SAR: " .. tostring(grpname) .. " -> " .. tostring(pt_dest.uPilotName) .. " a " .. math.floor(selected_distance) .. " m ("
					.. (chosen == bestWanted and "pilote vise" or "le plus proche a moins de 15 km") .. ")")
			end
		end

		-- si pas de présence de soldat, simulant le piloteEjecté: on sort (cas des ejected en mer, par exemple)
		if pt_dest.x == 0 then
			env.info("DCE_Custom_SAR: aucun pilote eligible pour " .. tostring(grpname) .. " (pilote vise : " .. wanted .. ") -> route conservee")
			return
		end

		local distanceLanding = math.sqrt(math.pow(currentPos.x - pt_landing.x, 2) + math.pow(currentPos.y - pt_landing.y, 2))
		local headingRTB = GetHeading({x=pt_dest.x, y=pt_dest.y} , {x=pt_landing.x, y=pt_landing.y} )
		-- local distanceRTB = distanceLanding/2
		local distanceRTB = 1500
		local pointRTB = GetOffsetPoint({x=pt_dest.x, y=pt_dest.y}, headingRTB, distanceRTB)
		local pointRTBz = land.getHeight({x =pointRTB.x, y = pointRTB.y})
		local pt50m
		selectedTransport = 1

		--test tous les cas: landing or not
		if pt_dest.SoldierGroupID == 0 or pt_dest.theatreCercle == false then
			-- si pas Id soldier: ejectedPilot sur l eau, on ne se pose pas
			pt_dest.landingPossible = false

		elseif pt_dest.landingPossible then

			--on tente la position  50m plus loin que l'ejectedPilot pour ne par lui tomber dessus
			pt50m = GetOffsetPoint({x=pt_dest.x, y=pt_dest.y}, 0, 50 )

			local certitudeLand  = true     --on est sur que le terrain n'est pas en partie, de l'eau
			local altiMax = 0
			local altiMin = 999999
			for angle = 0, 360, 45 do

				local sondagePt = GetOffsetPoint({x=pt50m.x, y=pt50m.y}, angle, 25 )
				local sondageAlti = land.getHeight({x =sondagePt.x, y = sondagePt.y})
				local typeLand = land.getSurfaceType({x =sondagePt.x, y = sondagePt.y})
				if typeLand ~= 1 then
					certitudeLand = false
				end
				if sondageAlti > altiMax then
					altiMax = sondageAlti
				end
				if sondageAlti < altiMin then
					altiMin = sondageAlti
				end
			end
			local testDeniv = altiMax - altiMin

			if testDeniv < 5 and certitudeLand then
				-- si le denivelé est faible, on se pose
				pt_dest.landingPossible = true
			else
				-- si le denivelé est faible, on se pose
				pt_dest.landingPossible = false
			end

		end

        if SAR_HOVER_ONLY then pt_dest.landingPossible = false end
		
		-- le debut de la route, identique pour tous
		local route = {
			[1] =
				{
					["alt"] = currentPos.z,
					["action"] = "Turning Point",
					["type"] = "Turning Point",
					["alt_type"] = "BARO",
					["speed"] = tonumber(speed),
					["task"] =
					{
						["id"] = "ComboTask",
						["params"] =
						{
							["tasks"] =
							{
								[1] = {
									["enabled"] = true,
									["auto"] = false,
									["id"] = "WrappedAction",
									["number"] = 1,
									["params"] = {
										["action"] = {
											["id"] = "Script",
											["params"] = {
												["command"] = string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname)) } -- %q : nom protege
										}
									},
								},
							}, -- end of ["tasks"]
						}, -- end of ["params"]
					}, -- end of ["task"]
					["ETA"] = current_time ,
					["ETA_locked"] = true,
					["y"] = currentPos.y,
					["x"] = currentPos.x,
					["name"] = "Custom_SAR() A",
					["formation_template"] = "",
					["speed_locked"] = true,
				}, -- end of [1]  
			[2] =
			{
				["alt"] = pt_dest.z + 150 ,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (selected_distance / speed) + current_time ,
				["ETA_locked"] = false,
				["y"] = pt_dest.y,
				["x"] = pt_dest.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},
			[3] =
			{
				["alt"] = pt_dest.z + 150,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (selected_distance / speed) + current_time + 2 ,
				["ETA_locked"] = false,
				["y"] = pt_dest.y,
				["x"] = pt_dest.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},	--[3] = 
			[4] =
			{
				["alt"] = pointRTBz + 150 ,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						[1] =
							{
								["enabled"] = true,
								["auto"] = false,
								["id"] = "WrappedAction",
								["number"] = 1,
								["params"] =
								{
									["action"] =
									{
										["id"] = "Script",
										["params"] =
										{
											["command"] = string.format("Custom_Altitude(%q, '  nil  ', '4')", tostring(grpname)), -- %q : nom protege
										},
									},
								},
							}, -- end of [1]
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (distanceRTB / speed) + current_time ,
				["ETA_locked"] = false,
				["y"] = pointRTB.y,
				["x"] = pointRTB.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},
			[5] =
			{
				["alt"] = tonumber(pt_landing.z + 100),
				["action"] = "Landing",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Land",
				["ETA"] = (distanceLanding / speed) + current_time,
				["ETA_locked"] = false,
				["y"] = tonumber(pt_landing.y),
				["x"] = tonumber(pt_landing.x),
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
				['linkUnit'] = tonumber(pt_landing.Id),
				['helipadId'] = tonumber(pt_landing.Id),
			},
		}


		if pt_dest.SoldierGroupID == 0 and pt_dest.landingPossible then

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() B",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "ControlledTask",
							["enabled"] = true,
							["params"] =
							{
								["task"] =
								{
									["id"] = "Orbit",
									["params"] =
									{
										["speedEdited"] = true,
										["pattern"] = "Circle",
										["speed"] = 0,		--["speed"] = 0.27777777777778,
										["altitude"] = pt_dest.z + 80,
										["altitudeEdited"] = true,
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["duration"] = 90,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [2]
						-- [3] = 
						-- {
						-- 	["enabled"] = true,
						-- 	["auto"] = false,
						-- 	["id"] = "WrappedAction",
						-- 	["number"] = 3,
						-- 	["params"] = 
						-- 	{
						-- 		["action"] = 
						-- 		{
						-- 			["id"] = "Script",
						-- 			["params"] = 
						-- 			{
						-- 				["command"] = "Custom_Altitude('" .. grpname .. "',  '  nil  ', '" .."3".. "')",
						-- 			},
						-- 		},
						-- 	},
						-- }, -- end of [3]
					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}


		elseif pt_dest.landingPossible then

			env.info( "Custom_SAR Z  ")

			selectedTransport = selectedTransport + 1

			-- env.info( "Custom_SAR M selectedTransport "..tostring(selectedTransport))

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() C",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "Embarking",
							["number"] = 1,
							["params"] =
							{
								["selectedTransport"] = tonumber(selectedTransport),
								["distributionFlag"] = false,
								["groupsForEmbarking"] =
								{
									[1] = tonumber(pt_dest.SoldierGroupID),
								}, -- end of ["groupsForEmbarking"]
								["durationFlag"] = true,
								["y"] = pt50m.y,
								["x"] = pt50m.x,
								["distribution"] =
									{
										[tonumber(selectedTransport)] =
										{
											[1] = tonumber(pt_dest.SoldierGroupID),
										}, -- end of [1]
									}, -- end of ["distribution"]
									["duration"] = 800,
							}, -- end of ["params"]
						}, -- end of [1]
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "DespawnSoldierAliasPilot('" .. pt_dest.uPilotName .. "')",
										["command"] = string.format("local g = Group.getByName(%q) local u = g and g:getUnit(1) if u and u:isExist() then DespawnSoldierAliasPilot({%q, true, nil, u:getName()}) end", tostring(grpname), tostring(pt_dest.uPilotName)), -- %q : noms proteges ; 14/12/2026 : rien si l helico a disparu
									},
								},
							},

						},
						[3] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
																				["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [3]
						-- [4] = 
						-- {
						-- 	["enabled"] = true,
						-- 	["auto"] = false,
						-- 	["id"] = "WrappedAction",
						-- 	["number"] = 4,
						-- 	["params"] = 
						-- 	{
						-- 		["action"] = 
						-- 		{
						-- 			["id"] = "Script",
						-- 			["params"] = 
						-- 			{
						-- 				["command"] = "Custom_Altitude('" .. grpname .. "',  '  nil  ', '" .."3".. "')",
						-- 			},
						-- 		},
						-- 	},
						-- }, -- end of [4]
					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}	--route[3]["task"]

			-- env.info( "Custom_SAR N testDeniv < 5 landingPossible? (norm OUI) "..tostring(selectedEjection.landingPossible))


		elseif not pt_dest.landingPossible then
			-- testDeniv > 5  ( le denivellé est trop important, l helico se pose pas)

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() D",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "ControlledTask",
							["enabled"] = true,
							["params"] =
							{
								["task"] =
								{
									["id"] = "Follow",
									["params"] =
									{
										["lastWptIndexFlagChangedManually"] = true,
										["groupId"] = tonumber(pt_dest.SoldierGroupID),
										["lastWptIndexFlag"] = false,
										["pos"] =
										{
											["y"] = 60,
											["x"] = 0,
											["z"] = 0,
										}, -- end of ["pos"]
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["duration"] = 150,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "DespawnSoldierAliasPilot('" .. pt_dest.uPilotName .. "')",
										["command"] = string.format("local g = Group.getByName(%q) local u = g and g:getUnit(1) if u and u:isExist() then DespawnSoldierAliasPilot({%q, false, nil, u:getName()}) end", tostring(grpname), tostring(pt_dest.uPilotName)), -- %q : noms proteges ; 14/12/2026 : rien si l helico a disparu
									},
								},
							},

						},
						[3] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [2]

					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}	--route[3]["task"]

			if not pt_dest.SoldierGroupID or pt_dest.SoldierGroupID == 0 then

				route[3]["task"]["params"]["tasks"][1]["params"]["task"] =
				{
					["id"] = "Orbit",
					["params"] =
					{
						["speedEdited"] = true,
						["name"] = "Custom_SAR() E",
						["pattern"] = "Circle",
						["speed"] = 0,		--["speed"] = 0.27777777777778,
						["altitude"] = 10,
						["altitudeEdited"] = true,
					}, -- end of ["params"]
				}

			end

			selectedEjection.landingPossible = false
			-- env.info( "Custom_SAR O testDeniv > 5 landingPossible? (norm NON) "..tostring(selectedEjection.landingPossible))

		end

		local mission = {
			id = 'Mission',
			params = {
				route = {
					points = route
				}
			}
		}

		if campL.debug then
			local logStr = "Custom_SAR = " .. TableSerialization(mission, 0)
			local grpnameClean = grpname:gsub('[%p%c%s]', '_')
			local logFile = io.open(PathDCE.."Debug\\"..grpnameClean.."_".. "Custom_SAR_"..current_time..".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				env.info("DCE_Custom_SAR_: Failed to open log file for writing.")
			end
		end
		-- env.info( "Custom_SAR, PASSE setTask PathDCE: "..tostring(PathDCE))

		--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
		LastInjectFlightPlan[gpGid] = mission

		local ctr = flight:getController()
		Controller.setTask(ctr, mission)

	end     --fin execute

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)

end	--Custom_SAR
