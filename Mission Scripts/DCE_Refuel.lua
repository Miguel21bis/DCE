-- DCE_Refuel.lua
-- Escale de ravitaillement des helicos IA (waypoint "LandRefuel") : despawn au pose,
-- puis respawn EN VOL au-dessus de l'escale 900 s plus tard, avec la suite du plan de vol.
-- A charger APRES DCE_Util_Common, DCE_CustomTasksScript et DCE_Altitude.
-- Aucun autre fichier n'est modifie : retirer celui-ci suffit a revenir en arriere.
-- Dependances : Deepcopy, LastInjectFlightPlan, SatusGroupAircraft, campL, Custom_Altitude.
--
-- Ravitaillement EN VOL des avions IA (partie DCE_AAR, en fin de fichier) :
-- la mission pose "Follow tanker" (arret sur le flag DCE_AAR_...) puis "Refueling" ; ici on leve le flag quand
-- le vol est en place et que la place derriere le tanker est libre (un vol a la fois par tanker).
-------------------------------------------------------------------------------------------------------

local REFUEL_ON    = true	-- false : fichier sans effet
local LOG_ON       = true	-- journal DCE_REFUEL (seulement si campL.debug ; les erreurs sont toujours ecrites)

local PERIOD       = 5		-- s : surveillance
local WAIT_GROUND  = 900	-- s : duree de l'escale, apres le dernier pose
local DESPAWN_DELAY= 10		-- s : entre le pose et le retrait
local MAX_WAIT     = 600	-- s : apres le 1er pose, attente maximale des autres helicos du groupe
local DIST_FARP    = 1000	-- m : pose considere "a l'escale" (FARP)
local DIST_BASE    = 3000	-- m : idem (aerodrome)
local SPAWN_AGL    = 100	-- m : hauteur du respawn
local SPAWN_SPEED  = 30		-- m/s
local SPAWN_GAP    = 150	-- m : entre deux helicos
local ALTI_DELAY   = 8		-- s : apres la reprise, calcul du relief (Custom_Altitude)
local WARN_DIST    = 10000	-- m : joueurs en helico prevenus autour de l'escale

local groups = {}		-- [nom de groupe] = etat
local byUnit = {}		-- [nom d'unite] = { g = etat, u = unite }
local byId = {}			-- [id_ de l'objet] = idem (objet deja supprime a la mort)

-------------------------------------------------------------------------------------------------------
local function logErr(txt)
	env.info("DCE_REFUEL ERREUR " .. tostring(txt))
end

local function log(txt)
	if LOG_ON and campL and campL.debug then env.info("DCE_REFUEL " .. tostring(txt)) end
end

-- chrono d'une fonction (temps processeur) ; timer.getTime() n'avance pas pendant une fonction
local function perf(label, f)
	local t0 = os and os.clock and os.clock()
	f()
	if t0 then env.info(string.format("DCE_PERF DCE_Refuel %s : %.1f ms", label, (os.clock() - t0) * 1000)) end
end

local function dist(x1, y1, x2, y2)
	return math.sqrt((x1 - x2) ^ 2 + (y1 - y2) ^ 2)
end

local function isStopPoint(p)
	-- pas de test sur p.type : l'atterrissage final peut aussi etre "LandingReFuAr"
	return type(p) == "table" and p.briefing_name == "LandRefuel"
end

local function findStop(points)
	for i = 1, #points do
		if isStopPoint(points[i]) then return i end
	end
	return nil
end

local function tasksOf(p)
	return p and p.task and p.task.params and p.task.params.tasks
end

-------------------------------------------------------------------------------------------------------
-- lecture de la mission : groupes d'helicos IA qui ont une escale
-------------------------------------------------------------------------------------------------------
local function addGroup(sideName, country, grp)
	if type(grp.units) ~= "table" or not grp.route or type(grp.route.points) ~= "table" then return end
	local k = findStop(grp.route.points)
	if not k then return end

	for _, unit in ipairs(grp.units) do
		if unit.skill == "Client" or unit.skill == "Player" then return end
	end

	local stop = grp.route.points[k]
	local g = {
		name = grp.name,
		side = (sideName == "red") and coalition.side.RED or coalition.side.BLUE,
		countryId = country.id,
		data = grp,
		k = k,
		x = stop.x,
		y = stop.y,
		isBase = (stop.airdromeId ~= nil),
		phase = "flight",
		units = {},
	}
	for i, unit in ipairs(grp.units) do
		g.units[i] = { name = unit.name, data = unit }
		byUnit[unit.name] = { g = g, u = g.units[i] }
	end
	groups[grp.name] = g
	log(g.name .. " | suivi : escale au waypoint " .. k .. (g.isBase and " (aerodrome)" or " (FARP)")
		.. " | helicos = " .. #g.units)
end

local function readMission()
	for sideName, side in pairs(env.mission.coalition) do
		if (sideName == "blue" or sideName == "red") and side.country then
			for _, country in pairs(side.country) do
				if country.helicopter and country.helicopter.group then
					for _, grp in pairs(country.helicopter.group) do
						local ok, err = pcall(addGroup, sideName, country, grp)
						if not ok then logErr("lecture groupe " .. tostring(grp.name) .. " : " .. tostring(err)) end
					end
				end
			end
		end
	end
end

-------------------------------------------------------------------------------------------------------
-- suivi des poses
-------------------------------------------------------------------------------------------------------
-- information seulement : nombre de places de la base / FARP la plus proche de l'escale
local function logParking(g)
	if g.parkingLogged or not (LOG_ON and campL and campL.debug) then return end
	g.parkingLogged = true
	local ok, err = pcall(function()
		local best, bestD = nil, 5000
		for _, ab in ipairs(world.getAirbases()) do
			local p = ab:getPoint()
			local d = dist(p.x, p.z, g.x, g.y)
			if d < bestD then best, bestD = ab, d end
		end
		if not best then
			log(g.name .. " | aucune base / FARP a moins de 5 km du point d'escale")
			return
		end
		local all = best:getParking()
		local free = best:getParking(true)
		log(g.name .. " | escale " .. tostring(best:getName()) .. " | places = " .. tostring(all and #all)
			.. " | libres = " .. tostring(free and #free))
	end)
	if not ok then log(g.name .. " | places non lisibles : " .. tostring(err)) end
end

local function markLanded(g, u, source)
	if u.landedAt or u.dead then return end
	u.landedAt = timer.getTime()
	if not g.firstLand then g.firstLand = u.landedAt end
	g.lastLand = u.landedAt
	log(g.name .. " | " .. u.name .. " pose a l'escale (" .. source .. ")")
	logParking(g)
end

local function markDead(g, u, why)
	if u.dead or u.removed then return end
	u.dead = true
	log(g.name .. " | " .. u.name .. " perdu (" .. why .. ") : ne sera pas recree")
end

local function removeUnit(g, u, why)
	local obj = Unit.getByName(u.name)
	if obj and obj:isExist() then
		if obj:getPlayerName() then return end		-- jamais de destroy sur un joueur
		local fuel, life = obj:getFuel(), obj:getLife()
		log(string.format("%s | %s retire (%s) | en vol = %s | carburant = %.2f | vie = %.0f", g.name, u.name, why,
			tostring(obj:inAir()), fuel or -1, life or -1))
		u.removed = true		-- avant destroy : un eventuel event ne doit pas compter une perte
		obj:destroy()
	else
		log(g.name .. " | " .. u.name .. " deja retire (" .. why .. ")")
	end
	u.removed = true
	-- un plan de relief en attente ne doit plus etre injecte
	if DCE_ALTI_PENDING then DCE_ALTI_PENDING[g.name] = nil end
end

-- releve d'un helico pas encore retire
local function checkUnit(g, u)
	local obj = Unit.getByName(u.name)
	if not obj or not obj:isExist() then
		if u.landedAt then
			u.removed = true		-- retire par le despawn d'EventsTracker (porte-avions, FARP, Kola)
		elseif u.seen then
			markDead(g, u, "disparu en vol")
		end
		return
	end
	if not obj:isActive() then return end
	if obj:getPlayerName() then
		g.phase = "ignored"
		log(g.name .. " | un joueur occupe " .. u.name .. " : groupe ignore")
		return
	end

	u.seen = true
	u.objId = obj.id_
	if u.objId then byId[u.objId] = { g = g, u = u } end
	if not u.fuelMax then
		local desc = obj:getDesc()
		u.fuelMax = desc and desc.fuelMassMax
	end

	if obj:inAir() then
		u.wasAir = true
		-- redecollage pendant l'attente des autres (aerodrome)
		if u.landedAt then removeUnit(g, u, "redecollage") end
		return
	end

	if not u.wasAir or u.landedAt then return end
	local v = obj:getVelocity()
	if v.x * v.x + v.y * v.y + v.z * v.z > 1 then return end

	local p = obj:getPoint()
	if dist(p.x, p.z, g.x, g.y) <= (g.isBase and DIST_BASE or DIST_FARP) then
		markLanded(g, u, "releve")
	elseif not u.elsewhere then
		u.elsewhere = true
		log(string.format("%s | %s pose ailleurs, a %.0f m de l'escale : aucune action", g.name, u.name,
			dist(p.x, p.z, g.x, g.y)))
	end
end

local function checkFlight(g)
	local now = timer.getTime()

	for _, u in ipairs(g.units) do
		if not u.dead and not u.removed then
			checkUnit(g, u)
			if g.phase ~= "flight" then return end
		end
	end

	-- les autres helicos tardent trop : retires et recrees avec le groupe
	if g.firstLand and now - g.firstLand > MAX_WAIT then
		for _, u in ipairs(g.units) do
			if not u.dead and not u.landedAt then
				local obj = Unit.getByName(u.name)
				if obj and obj:isExist() then
					markLanded(g, u, "delai maximum depasse")
					removeUnit(g, u, "delai maximum")
				else
					markDead(g, u, "absent au delai maximum")
				end
			end
		end
	end

	local alive, landed = 0, 0
	for _, u in ipairs(g.units) do
		if not u.dead then
			alive = alive + 1
			if u.landedAt then landed = landed + 1 end
		end
	end
	if alive == 0 then
		g.phase = "done"
		log(g.name .. " | plus d'helico vivant : abandon")
		return
	end

	-- FARP : chacun est retire apres son pose (place liberee).
	-- Aerodrome : on attend que tous les vivants soient poses (un ailier seul "devient bete").
	local allLanded = (landed == alive)
	for _, u in ipairs(g.units) do
		if u.landedAt and not u.removed and now - u.landedAt >= DESPAWN_DELAY then
			if not g.isBase or allLanded then removeUnit(g, u, "escale") end
		end
	end

	for _, u in ipairs(g.units) do
		if not u.dead and not u.removed then return end
	end
	g.phase = "waiting"
	g.respawnAt = g.lastLand + WAIT_GROUND
	log(string.format("%s | groupe retire, reprise dans %.0f s", g.name, g.respawnAt - now))
end

-------------------------------------------------------------------------------------------------------
-- messages aux joueurs en helico proches de l'escale
-------------------------------------------------------------------------------------------------------
local function warnPlayers(g, text)
	local players = coalition.getPlayers(g.side)
	for _, pUnit in ipairs(players or {}) do
		local ok, err = pcall(function()
			local desc = pUnit:getDesc()
			if not desc or desc.category ~= Unit.Category.HELICOPTER then return end
			local p = pUnit:getPoint()
			if dist(p.x, p.z, g.x, g.y) <= WARN_DIST then
				trigger.action.outTextForUnit(pUnit:getID(), text, 20)
			end
		end)
		if not ok then logErr("message joueur : " .. tostring(err)) end
	end
end

local function placeName(g)
	return g.isBase and "the airbase" or "the FARP"
end

-------------------------------------------------------------------------------------------------------
-- construction de la suite du plan de vol
-------------------------------------------------------------------------------------------------------
-- options et commandes posees sur les waypoints deja passes (la derniere valeur gagne)
local KEEP_COMMANDS = { SetInvisible = true, SetImmortal = true, SetFrequency = true, EPLRS = true }

local function collectOptions(points, last)
	local list, index = {}, {}
	for i = 1, last do
		local tasks = tasksOf(points[i])
		if tasks then
			for _, t in ipairs(tasks) do
				local action = t and t.id == "WrappedAction" and t.params and t.params.action
				if action then
					local key
					if action.id == "Option" and action.params then
						key = "Option" .. tostring(action.params.name)
					elseif KEEP_COMMANDS[action.id] then
						key = action.id
					end
					if key then
						if not index[key] then index[key] = #list + 1 end
						list[index[key]] = Deepcopy(t)
					end
				end
			end
		end
	end
	return list
end

-- renumerote, dans une table de taches, tout ce qui designe un waypoint (decalage = k - 1)
local function renumber(node, k)
	if type(node) ~= "table" then return end

	local stopc = node.stopCondition
	if type(stopc) == "table" and tonumber(stopc.lastWaypoint) then
		local n = tonumber(stopc.lastWaypoint)
		if n > k then stopc.lastWaypoint = n - k + 1 else stopc.lastWaypoint = nil end
	end

	if node.id == "SwitchWaypoint" and type(node.params) == "table" then
		local prm = node.params
		local from, to = tonumber(prm.fromWaypointIndex), tonumber(prm.goToWaypointIndex)
		if from then prm.fromWaypointIndex = math.max(1, from - k + 1) end
		if to then prm.goToWaypointIndex = math.max(1, to - k + 1) end
	end

	if type(node.command) == "string" then
		node.command = string.gsub(node.command, "Custom_Altitude%s*%b()", function(call)
			return (string.gsub(call, "(,%s*['\"]?)(%d+)(['\"]?%s*%))$", function(a, n, b)
				return a .. math.max(1, tonumber(n) - k + 1) .. b
			end))
		end)
	end

	for _, v in pairs(node) do
		if type(v) == "table" then renumber(v, k) end
	end
end

-- taches a ne pas reprendre : SwitchWaypoint vers un point deja passe, 2e lancement de Custom_SAR
local function dropTask(t, k)
	local action = t.params and t.params.action
	if not action or not action.params then return false end
	if action.id == "SwitchWaypoint" then
		local to = tonumber(action.params.goToWaypointIndex)
		return to ~= nil and to <= k
	end
	return action.id == "Script" and string.find(tostring(action.params.command), "Custom_SAR%s*%(") ~= nil
end

local function cleanTasks(point, k)
	local tasks = tasksOf(point)
	if not tasks then
		point.task = { id = "ComboTask", params = { tasks = {} } }
		return
	end
	local out = {}
	local keys = {}
	for key in pairs(tasks) do
		if type(key) == "number" then keys[#keys + 1] = key end
	end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local t = tasks[key]
		if type(t) == "table" and not dropTask(t, k) then
			renumber(t, k)
			out[#out + 1] = t
			t.number = #out
		end
	end
	point.task.params.tasks = out
end

-- spawn : position du 1er helico ; retourne la liste des points de la nouvelle route
local function buildRoute(g, alt)
	local source, k = g.data.route.points, g.k
	local options = collectOptions(source, g.k)
	if g.sarRoute then
		-- CSAR : la suite est celle calculee par Custom_SAR (point 1 = ancienne position)
		source, k = g.sarRoute, 1
	end

	local first = Deepcopy(g.data.route.points[g.k])
	first.x, first.y = g.x, g.y
	first.type, first.action = "Turning Point", "Turning Point"
	first.alt, first.alt_type = alt, "BARO"
	first.speed = SPAWN_SPEED
	first.briefing_name, first.name = "", "DCE_REFUEL_RESTART"
	first.linkUnit, first.helipadId, first.airdromeId = nil, nil, nil
	for i, t in ipairs(options) do t.number = i end
	first.task = { id = "ComboTask", params = { tasks = options } }

	local points = { first }
	for i = k + 1, #source do
		local p = Deepcopy(source[i])
		cleanTasks(p, k)
		points[#points + 1] = p
	end

	-- horaires recalcules a partir de l'heure reelle
	local eta = timer.getTime()
	for i, p in ipairs(points) do
		if not tonumber(p.speed) or p.speed < 5 then p.speed = 40 end
		if i > 1 then eta = eta + dist(p.x, p.y, points[i - 1].x, points[i - 1].y) / p.speed end
		p.ETA = eta
		p.ETA_locked = false
		p.speed_locked = true
	end
	return points
end

-------------------------------------------------------------------------------------------------------
-- respawn en vol
-------------------------------------------------------------------------------------------------------
local function groupAlive(name)
	local grp = Group.getByName(name)
	if not grp or not grp:isExist() then return false end
	for _, u in ipairs(grp:getUnits()) do
		if u and u:isExist() then return true end
	end
	return false
end

local function resume(g, mission)
	local ok, err = pcall(function()
		local grp = Group.getByName(g.name)
		if not grp or not grp:isExist() then
			logErr(g.name .. " : groupe introuvable apres le respawn")
			return
		end
		grp:getController():setTask(mission)
		LastInjectFlightPlan[Group.getID(grp)] = mission
		log(g.name .. " | plan de vol repris : " .. #mission.params.route.points .. " waypoints")
		timer.scheduleFunction(function()
			-- wptTag 0 : le 1er point (et ses options) est remplace par la position de l'helico
			local okA, errA = pcall(Custom_Altitude, g.name, 1, 0)
			if not okA then logErr(g.name .. " : Custom_Altitude : " .. tostring(errA)) end
		end, nil, timer.getTime() + ALTI_DELAY)
	end)
	if not ok then logErr(g.name .. " : reprise : " .. tostring(err)) end
end

local function respawn(g)
	g.phase = "done"
	if groupAlive(g.name) then
		logErr(g.name .. " : un groupe de ce nom existe deja, pas de respawn")
		return
	end

	local ground = land.getHeight({ x = g.x, y = g.y })
	local points = buildRoute(g, ground + SPAWN_AGL)
	if #points < 2 then
		logErr(g.name .. " : aucun waypoint apres l'escale, pas de respawn")
		return
	end
	local heading = math.atan2(points[2].y - g.y, points[2].x - g.x)

	local units = {}
	for _, u in ipairs(g.units) do
		if u.removed and not u.dead then
			local data = Deepcopy(u.data)
			local n = #units
			data.x = g.x - n * SPAWN_GAP * math.cos(heading)
			data.y = g.y - n * SPAWN_GAP * math.sin(heading)
			data.alt = math.max(ground, land.getHeight({ x = data.x, y = data.y })) + SPAWN_AGL + n * 10
			data.alt_type = "BARO"
			data.speed = SPAWN_SPEED
			data.heading = heading
			data.psi = -heading
			data.parking, data.parking_id = nil, nil
			if u.fuelMax and data.payload then data.payload.fuel = u.fuelMax end
			units[#units + 1] = data
		end
	end
	if #units == 0 then return end

	local groupData = Deepcopy(g.data)
	groupData.units = units
	groupData.route = { points = { [1] = {} } }
	groupData.x, groupData.y = units[1].x, units[1].y
	groupData.start_time = 0
	groupData.lateActivation = nil
	groupData.uncontrolled = false

	local ok, err = pcall(coalition.addGroup, g.countryId, Group.Category.HELICOPTER, groupData)
	if not ok then
		logErr(g.name .. " : addGroup : " .. tostring(err))
		return
	end
	log(g.name .. " | recree en vol : " .. #units .. " helico(s)")

	if SatusGroupAircraft and SatusGroupAircraft[g.name] then
		SatusGroupAircraft[g.name]["landing"] = false
	end

	local mission = { id = "Mission", params = { route = { points = points } } }
	timer.scheduleFunction(function() resume(g, mission) end, nil, timer.getTime() + 1)
end

local function checkWaiting(g)
	local left = g.respawnAt - timer.getTime()
	if left <= 0 then
		respawn(g)
	elseif left <= 30 then
		if not g.warned30 then
			g.warned30, g.warned120 = true, true
			warnPlayers(g, "Friendly helicopters will spawn in the air over " .. placeName(g) .. " in 30 seconds. Stay clear!")
		end
	elseif left <= 120 and not g.warned120 then
		g.warned120 = true
		warnPlayers(g, "Friendly helicopters will spawn in the air over " .. placeName(g) .. " in 2 minutes. Please stay clear.")
	end
end

local function tick()
	for name, g in pairs(groups) do
		local ok, err = true, nil
		if g.phase == "flight" then
			ok, err = pcall(checkFlight, g)
		elseif g.phase == "waiting" then
			ok, err = pcall(checkWaiting, g)
		end
		if not ok then
			g.errors = (g.errors or 0) + 1
			logErr(name .. " : " .. tostring(err))
			if g.errors >= 3 then g.phase = "ignored" end		-- on ne touche plus a ce groupe
		end
	end
	return timer.getTime() + PERIOD
end

-------------------------------------------------------------------------------------------------------
-- events : pose et pertes
-------------------------------------------------------------------------------------------------------
local eventHandlerRefuel = {}

local DEATH = {
	[world.event.S_EVENT_DEAD] = true,
	[world.event.S_EVENT_CRASH] = true,
	[world.event.S_EVENT_UNIT_LOST] = true,
	[world.event.S_EVENT_PILOT_DEAD] = true,
	[world.event.S_EVENT_EJECTION] = true,
	[world.event.S_EVENT_KILL] = true,
}

local function findEntry(obj)
	if not obj then return nil end
	local ok, name = pcall(function() return obj:getName() end)
	if ok and name and byUnit[name] then return byUnit[name] end
	local okId, id = pcall(function() return obj.id_ end)
	return okId and id and byId[id] or nil
end

local function onEvent(event)
	if DEATH[event.id] then
		local victim = event.initiator
		if event.id == world.event.S_EVENT_KILL then victim = event.target end
		local e = findEntry(victim)
		if e and e.g.phase == "flight" then markDead(e.g, e.u, "event " .. event.id) end
	elseif event.id == world.event.S_EVENT_LAND then
		local e = findEntry(event.initiator)
		if e and e.g.phase == "flight" and not e.u.removed then
			local p = event.initiator:getPoint()
			if dist(p.x, p.z, e.g.x, e.g.y) <= (e.g.isBase and DIST_BASE or DIST_FARP) then
				e.u.wasAir, e.u.seen = true, true
				markLanded(e.g, e.u, "event")
			end
		end
	end
end

function eventHandlerRefuel:onEvent(event)
	if not event or not event.id then return end
	local ok, err = pcall(onEvent, event)
	if not ok then logErr("event " .. tostring(event.id) .. " : " .. tostring(err)) end
end

-------------------------------------------------------------------------------------------------------
-- raccords avec les scripts existants (sans les modifier)
-------------------------------------------------------------------------------------------------------
-- CSAR : Custom_SAR remplace toute la route et perd l'escale. On injecte "position -> escale"
-- et on garde le reste du plan SAR pour la reprise. Custom_SAR n'est pas relance.
local function insertStopInSar(g, before)
	local grp = Group.getByName(g.name)
	if not grp or not grp:isExist() or g.phase ~= "flight" then return end
	local gid = Group.getID(grp)
	local plan = LastInjectFlightPlan[gid]
	if not plan or plan == before then
		logErr(g.name .. " : plan Custom_SAR introuvable, escale non ajoutee")
		return
	end
	local sar = plan.params.route.points
	local first = Deepcopy(sar[1])
	local stop = Deepcopy(g.data.route.points[g.k])
	stop.ETA = timer.getTime() + dist(first.x, first.y, stop.x, stop.y) / math.max(20, tonumber(stop.speed) or 40)
	stop.ETA_locked = false

	g.sarRoute = Deepcopy(sar)
	local mission = { id = "Mission", params = { route = { points = { first, stop } } } }
	if DCE_ALTI_PENDING then DCE_ALTI_PENDING[g.name] = nil end
	LastInjectFlightPlan[gid] = mission
	grp:getController():setTask(mission)
	log(g.name .. " | CSAR : escale inseree avant la recherche du pilote")
end

local hookedSar, hookedAlti = false, false

local function installHooks()
	-- relief : le calcul s'arrete a l'escale, les waypoints suivants sont repris tels quels
	if not hookedAlti and type(DCE_ALTI_Hook1) == "function" then
		hookedAlti = true
		local oldHook = DCE_ALTI_Hook1
		DCE_ALTI_Hook1 = function(grpName, wptTag, nNext, route, ...)
			local ok, k = pcall(findStop, route)
			if ok and k and groups[grpName] and k < nNext then nNext = k end
			return oldHook(grpName, wptTag, nNext, route, ...)
		end
	end

	if not hookedSar and type(Custom_SAR) == "function" then
		hookedSar = true
		local oldSar = Custom_SAR
		Custom_SAR = function(grpName, ...)
			local g = groups[grpName]
			if g and g.phase == "flight" and not g.firstLand then
				local ok, before = pcall(function() return LastInjectFlightPlan[Group.getID(Group.getByName(grpName))] end)
				if not ok then before = nil end
				timer.scheduleFunction(function()
					local okI, errI = pcall(insertStopInSar, g, before)
					if not okI then logErr(g.name .. " : escale CSAR : " .. tostring(errI)) end
				end, nil, timer.getTime() + 2)
			end
			return oldSar(grpName, ...)
		end
	end
end

-------------------------------------------------------------------------------------------------------
if REFUEL_ON then
	local ok, err = pcall(function()
		perf("lecture helicos", readMission)
		if not next(groups) then
			log("aucun helico IA avec escale dans cette mission")
			return
		end
		installHooks()
		timer.scheduleFunction(function()
			local okH, errH = pcall(installHooks)
			if not okH then logErr("raccords : " .. tostring(errH)) end
		end, nil, timer.getTime() + 1)
		world.addEventHandler(eventHandlerRefuel)
		timer.scheduleFunction(tick, nil, timer.getTime() + PERIOD)
	end)
	if not ok then logErr("demarrage : " .. tostring(err)) end
end

-------------------------------------------------------------------------------------------------------
-- RAVITAILLEMENT EN VOL (avions IA) : fin du Follow par flag, aucun plan de vol n'est injecte
-------------------------------------------------------------------------------------------------------
local aarOn          = true			-- false : les flags ne sont plus leves (le Follow ne s'arrete alors jamais)
local aarPrefix      = "DCE_AAR_"	-- debut du nom des flags poses par ScriptsMod
local aarPeriod      = 5			-- s : surveillance
local aarDistWpt     = 10000		-- m : la surveillance ne commence qu'a l'approche du waypoint de ravitaillement
local aarDistJoin    = 350			-- m : chef de vol "en place" (le 3e vol en attente est a 300 m)
local aarDistNear    = 20000		-- m : a partir de cette distance, le delai maximum court
local aarTimeBase    = 300			-- s : delai maximum = base
local aarTimePlane   = 240			-- s : + par avion (le vol et ceux qui passent avant lui)
local aarBack        = 300			-- m : couloir surveille, derriere le tanker seulement
local aarSide        = 40			-- m : demi-largeur du couloir
local aarHeight      = 60			-- m : demi-hauteur du couloir
local aarFreeTime    = 30			-- s : le couloir doit rester vide
local aarDistGone    = 3000			-- m : un avion plus loin a fini avec ce tanker
local aarMinAgl      = 1500			-- m sol : tanker plus bas apres avoir ete haut = il rentre

local aarGroups = {}	-- [nom du groupe receveur] = { list = passages dans l'ordre, n = passage en cours }
local aarActive = {}	-- [nom du groupe libere] = { tanker, units, size, limit } : il ravitaille
local aarTankers = {}	-- [nom du tanker] = { seen, high }

local function aarLog(txt)
	if LOG_ON and campL and campL.debug then env.info("DCE_AAR " .. tostring(txt)) end
end

-- premiere unite vivante d'un groupe, ou nil
local function aarLeader(name)
	local grp = Group.getByName(name)
	if not grp or not grp:isExist() then return nil end
	for _, u in ipairs(grp:getUnits()) do
		if u and u:isExist() and u:isActive() then return u end
	end
	return nil
end

local function aarReadMission()
	local nameById, planes = {}, {}
	for sideName, side in pairs(env.mission.coalition) do
		if (sideName == "blue" or sideName == "red") and side.country then
			for _, country in pairs(side.country) do
				if country.plane and country.plane.group then
					for _, grp in pairs(country.plane.group) do
						if grp.groupId then nameById[grp.groupId] = grp.name end
						planes[#planes + 1] = grp
					end
				end
			end
		end
	end

	for _, grp in ipairs(planes) do
		local human = false
		for _, unit in ipairs(grp.units or {}) do
			if unit.skill == "Client" or unit.skill == "Player" then human = true end
		end

		local list = {}
		local points = grp.route and grp.route.points or {}
		for i = 1, #points do
			for _, t in pairs(tasksOf(points[i]) or {}) do
				local prm = type(t) == "table" and t.id == "ControlledTask" and t.params
				local flag = prm and prm.stopCondition and prm.stopCondition.userFlag
				local follow = prm and prm.task and prm.task.id == "Follow" and prm.task.params
				if follow and type(flag) == "string" and string.sub(flag, 1, #aarPrefix) == aarPrefix then
					local tanker = nameById[follow.groupId]
					if not tanker then
						logErr("AAR " .. tostring(grp.name) .. " : tanker inconnu, groupId " .. tostring(follow.groupId))
					end
					-- tanker inconnu : le flag sera leve a la premiere surveillance
					list[#list + 1] = { flag = flag, tanker = tanker, x = points[i].x, y = points[i].y }
				end
			end
		end

		if #list > 0 then
			if human then
				aarLog(grp.name .. " : groupe avec joueur, ignore")
			else
				aarGroups[grp.name] = { list = list, n = 1 }
				aarLog(grp.name .. " : " .. #list .. " ravitaillement(s) suivi(s)")
			end
		end
	end
end

-- nombre d'avions vivants du groupe
local function aarSize(name)
	local grp = Group.getByName(name)
	if not grp or not grp:isExist() then return 0 end
	local n = 0
	for _, u in ipairs(grp:getUnits()) do
		if u and u:isExist() then n = n + 1 end
	end
	return n
end

local function aarDist3(a, b)
	return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

-- leve le flag du passage en cours ; occupy = le vol part ravitailler, les suivants l'attendent
local function aarRaise(name, g, pass, why, occupy)
	trigger.action.setUserFlag(pass.flag, true)
	aarLog(string.format("%s | flag %s leve (%s) | tanker = %s | t = %.0f", name, pass.flag, why,
		tostring(pass.tanker), timer.getTime()))
	g.n = g.n + 1
	g.leave = pass		-- passage suivant : il faut d'abord avoir quitte ce waypoint

	local grp = occupy and Group.getByName(name)
	if not grp then return end
	local units, size = {}, 0
	for _, u in ipairs(grp:getUnits()) do
		if u and u:isExist() then
			units[u:getName()] = { done = false }
			size = size + 1
		end
	end
	aarActive[name] = { tanker = pass.tanker, units = units, size = size,
		limit = timer.getTime() + aarTimeBase + aarTimePlane * size }
end

-- un vol libere a fini : chaque avion vivant a decroche ou est parti (ou delai depasse)
local function aarUpdateActive()
	for name, act in pairs(aarActive) do
		local tanker = aarLeader(act.tanker)
		local busy = false
		if tanker and timer.getTime() < act.limit then
			local t = tanker:getPoint()
			for uName, st in pairs(act.units) do
				local u = Unit.getByName(uName)
				if not st.done and u and u:isExist() then
					if aarDist3(u:getPoint(), t) > aarDistGone then st.done = true else busy = true end
				end
			end
		end
		if not busy then
			aarActive[name] = nil
			local how = " | ravitaillement termine avec "
			if timer.getTime() >= act.limit then how = " | delai depasse, fin de ravitaillement non constatee avec " end
			aarLog(name .. how .. tostring(act.tanker))
		end
	end
end

-- personne derriere le tanker (ni a gauche ni a droite : seul le couloir arriere compte)
local function aarCorridorFree(tanker, ownName)
	local v = tanker:getVelocity()
	local speed = math.sqrt(v.x * v.x + v.z * v.z)
	if speed < 1 then return false end
	local fx, fz = v.x / speed, v.z / speed
	local t = tanker:getPoint()
	local tankerName = tanker:getName()
	for _, grp in ipairs(coalition.getGroups(tanker:getCoalition(), Group.Category.AIRPLANE) or {}) do
		if grp:isExist() and grp:getName() ~= ownName then
			for _, u in ipairs(grp:getUnits()) do
				if u and u:isExist() and u:getName() ~= tankerName then
					local p = u:getPoint()
					local dx, dz = p.x - t.x, p.z - t.z
					local along = dx * fx + dz * fz
					local side = dz * fx - dx * fz
					if along < 0 and along > -aarBack and math.abs(side) <= aarSide and math.abs(p.y - t.y) <= aarHeight then
						return false
					end
				end
			end
		end
	end
	return true
end

-- avions qui passent avant ce vol sur le meme tanker, et le vol est-il le premier de la file
local function aarQueue(name, pass)
	local ahead, first = 0, true
	for _, act in pairs(aarActive) do
		if act.tanker == pass.tanker then ahead, first = ahead + act.size, false end
	end
	for other, g in pairs(aarGroups) do
		local p = g.list[g.n]
		if other ~= name and p and p.tanker == pass.tanker and p.inPlace
			and (not pass.arrival or p.arrival < pass.arrival or (p.arrival == pass.arrival and other < name)) then
			ahead = ahead + aarSize(other)
			if pass.inPlace then first = false end
		end
	end
	return ahead, first
end

local function aarCheck(name, g)
	local pass = g.list[g.n]
	if not pass then
		aarGroups[name] = nil
		return
	end
	if not pass.tanker then
		aarRaise(name, g, pass, "tanker inconnu")
		return
	end
	pass.inPlace = false

	local leader = aarLeader(name)
	if not leader or not leader:inAir() then return end
	local a = leader:getPoint()

	if g.leave then
		if dist(a.x, a.z, g.leave.x, g.leave.y) <= aarDistWpt then return end
		g.leave = nil
	end

	-- avant le waypoint de ravitaillement, le Follow n'a pas commence : on ne leve rien
	if not pass.armedAt then
		if dist(a.x, a.z, pass.x, pass.y) > aarDistWpt then return end
		pass.armedAt = timer.getTime()
	end

	local now = timer.getTime()
	local size = aarSize(name)
	local state = aarTankers[pass.tanker]
	if not state then
		state = {}
		aarTankers[pass.tanker] = state
	end

	local tanker = aarLeader(pass.tanker)
	if not tanker then
		-- deja vu puis disparu : detruit. Jamais vu : pas encore apparu, on attend (avec le delai maximum)
		if state.seen then
			aarRaise(name, g, pass, "tanker disparu")
		elseif now - pass.armedAt > aarTimeBase + aarTimePlane * size then
			aarRaise(name, g, pass, "tanker absent")
		end
		return
	end
	state.seen = true

	local b = tanker:getPoint()
	local agl = b.y - land.getHeight({ x = b.x, y = b.z })
	if tanker:inAir() and agl >= aarMinAgl then
		state.high = true
	elseif state.high then
		aarRaise(name, g, pass, "tanker pose ou en descente")
		return
	end

	local d = aarDist3(a, b)
	if d <= aarDistNear and not pass.nearSince then pass.nearSince = now end

	if d <= aarDistJoin then
		pass.inPlace = true
		pass.arrival = pass.arrival or now
	end

	local ahead, first = aarQueue(name, pass)
	pass.ahead = math.max(pass.ahead or 0, ahead)	-- le delai ne raccourcit pas quand la file avance

	if pass.inPlace and first and aarCorridorFree(tanker, name) then
		pass.freeSince = pass.freeSince or now
		if now - pass.freeSince >= aarFreeTime then
			aarRaise(name, g, pass, string.format("place libre, a %.0f m", d), true)
			return
		end
	else
		pass.freeSince = nil
	end

	if pass.nearSince and now - pass.nearSince > aarTimeBase + aarTimePlane * (size + pass.ahead) then
		aarRaise(name, g, pass, string.format("delai maximum, a %.0f m", d), true)
	end
end

local function aarTick()
	local okA, errA = pcall(aarUpdateActive)
	if not okA then
		logErr("AAR suivi : " .. tostring(errA))
		aarActive = {}
	end
	for name, g in pairs(aarGroups) do
		local ok, err = pcall(aarCheck, name, g)
		if not ok then
			logErr("AAR " .. name .. " : " .. tostring(err))
			-- en cas d'erreur on libere le vol plutot que de le laisser suivre
			for i = g.n, #g.list do pcall(trigger.action.setUserFlag, g.list[i].flag, true) end
			aarGroups[name] = nil
		end
	end
	if not next(aarGroups) and not next(aarActive) then return nil end
	return timer.getTime() + aarPeriod
end

-- contact / decrochage des avions d'un vol libere
local eventHandlerAar = {}
function eventHandlerAar:onEvent(event)
	if not event then return end
	local stop = event.id == world.event.S_EVENT_REFUELING_STOP
	if not stop and event.id ~= world.event.S_EVENT_REFUELING then return end
	local ok, err = pcall(function()
		local uName = event.initiator:getName()
		for _, act in pairs(aarActive) do
			if act.units[uName] then act.units[uName].done = stop end
		end
	end)
	if not ok then logErr("AAR event : " .. tostring(err)) end
end

if aarOn then
	local ok, err = pcall(function()
		perf("lecture avions (AAR)", aarReadMission)
		if not next(aarGroups) then
			aarLog("aucun ravitaillement avec Follow dans cette mission")
			return
		end
		world.addEventHandler(eventHandlerAar)
		timer.scheduleFunction(aarTick, nil, timer.getTime() + aarPeriod)
	end)
	if not ok then logErr("AAR demarrage : " .. tostring(err)) end
end

env.info("DCE_REFUEL END OF LOADING")
