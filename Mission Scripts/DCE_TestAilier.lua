-------------------------------------------------------------------------------------------------------
-- DCE_TestAilier.lua
-- OUTIL DE TEST (mission de test generee par ScriptsMod), jamais livre dans une campagne.
--
-- But : comprendre pourquoi l'ailier d'un intercepteur ne se pose pas quand son leader se pose.
-- Le script trouve tous les groupes avions dont le nom commence par "TEST_", les active un par un
-- (flag lu dans les triggers de la mission, comme le GCI), applique ou non un ordre selon le code
-- du nom (TEST_<code>_...), journalise tout et ecrit une synthese par groupe puis un recapitulatif.
--
-- Codes reconnus (voir la table "modes" plus bas) :
--   A, A17, H      temoin : aucun ordre
--   B              SwitchWaypoint vers le Land quand le leader est a 10 km de la base
--   C              SwitchWaypoint vers le Land quand le leader est a 70 km de la base
--   D              setTask d'une mission (position actuelle + Land) quand le leader est a 25 km
--   D300           comme D, avec 300 m/s au point Land (au lieu de 220)
--   A21B, D21B     comme A et D, sur MiG-21Bis officiel DCS (pour separer un probleme de mod d'un probleme d'ordres)
--   DS             meme mission que D, envoyee des que le leader est en l'air, ailier encore au sol
--   R              setTask en vol de la route du .miz (position actuelle + points restants jusqu'au Land), 90 s apres que tout le vol est en l'air
--   K, K17         le leader est retire du jeu (destroy) 5 s apres son atterrissage (comme despawnIA)
--   E, EL          plan GCI pose par setTask 2 s apres l'activation, puis plus rien
--   E2, E2L        comme E + SwitchWaypoint vers le Land du plan 90 s apres que tout le vol est en l'air
--   E3, E3L        comme E + le plan GCI est repose EN VOL (position actuelle, W3, Land) 90 s apres que tout le vol est en l'air
--   G, GL          comme E2 + resetTask() sur le controleur d'unite de l'ailier quand le leader est pose
--   (famille R2 = route du .miz sans Land, famille RL = route du .miz avec Land : lue dans la mission)
--
-- V2 (18/12/2026, apres le premier essai) : codes D (25 km), DS, R, E3, E3L ; suivi des avions poses au sol
--   (ligne SOL toutes les 15 s jusqu'a l'arret moteur) ; activation de tous les groupes a 15 s d'intervalle
--   si chaque groupe a sa propre base.
-- V3 (18/12/2026) : codes D300, A21B, D21B ; fin de mission automatique (taEndMission, flag 999).
--
-- LOGS : tout commence par "DCE_TAIL|" (une seule recherche dans dcs.log)
--   INIT    groupes trouves, flags, bases, heures d'activation prevues
--   ACTIV   flag leve                 PLAN   plan GCI pose          ORDRE  ordre envoye
--   CONTROLE  cap 30 s apres un ordre (OK / PAS VERS LA BASE)
--   EV      evenement DCS (avec nom d'unite, unitId de la mission, getID() et id_ de l'objet)
--   POS     toutes les 15 s : altitude, vitesse, cap, carburant, distance base, distance au leader, dernier point passe
--   SOL     toutes les 15 s apres l'atterrissage : vitesse au sol et distance au point de reference de la base
--   VERDICT / SYNTHESE  par groupe          RECAP  a la fin
--   FIN     fin de mission automatique (flag 999, trigger pose par ScriptsMod) : 60 s apres le recapitulatif,
--           ou recapitulatif partiel puis fin 45 min apres le debut du test (taEndMission = false pour garder la mission ouverte)
--   Les erreurs ("DCE_TAIL|ERREUR") sont toujours ecrites, meme avec taLog = false.
-------------------------------------------------------------------------------------------------------

-- >>> REGLAGES
local taActif = true				--false = le script ne fait rien
local taLog = true					--logs du test (toujours ecrits, independants de campL.debug : outil de test)
local taPrefix = "TEST_"			--prefixe des groupes de test

local taTick = 5					--secondes entre deux passages de la boucle (suivi des points passes)
local taPosPeriod = 15				--secondes entre deux lignes POS par avion en vol
local taFirstActivation = 30		--premier flag leve a T+30 s
local taBaseSpacing = 600			--ecart (s) entre deux groupes de la MEME base
local taBaseOffset = 15				--ecart (s) entre deux bases differentes pour un meme rang
local taGroundFollow = 900			--suivi au sol (ligne SOL) au plus 900 s apres l'atterrissage, ou jusqu'a l'arret moteur

local taLostDelay = 300				--un avion encore en vol taLostDelay s apres l'atterrissage de l'autre = perdu
local taFollowLost = 1200			--on continue de suivre un avion perdu pendant ce temps (s) apres le verdict
local taLostPosPeriod = 60			--periode (s) des lignes POS d'un avion perdu apres le verdict
local taGiveUp = 5400				--aucun atterrissage taGiveUp s apres l'activation : verdict "aucun pose"
local taDestroyLost = false			--true = l'avion perdu est retire du jeu a la fin du suivi

local taPassRadius = 4000			--un point de route est "passe" quand le leader en vol est a moins de 4 km
local taCheckDelay = 30				--controle du cap 30 s apres un ordre
local taCapOk = 45					--ecart de cap max (deg) pour dire OK

local taSwitchDelay = 90			--E2/G : SwitchWaypoint 90 s apres que tout le vol est en l'air
local taDespawnDelay = 5			--K : destroy du leader 5 s apres son atterrissage
local taResetDelay = 2				--G : resetTask de l'ailier 2 s apres l'atterrissage du leader

local taGciSpeed = 300				--plan GCI : vitesse (m/s), comme GCIscript
local taGciW3Dist = 60000			--plan GCI : point C fictif a 60 km de la base
local taOrbitDuration = 300			--plan GCI : orbite au W3 (s)
local taGciRtbBingo = false			--plan GCI : option 6 (RTB_ON_BINGO) au W1 ; false = comme le dernier test, 2 = jeu normal

local taRtbSpeed = 220				--D : vitesse de la mission de retour (m/s)
local taLandAlt = 2000				--D : altitude du point Land (m BARO), comme le W4 du plan GCI

local taEndMission = true			--fin de mission automatique (trigger de la mission : flag taEndFlag -> fin de mission) ; false = mission laissee ouverte
local taEndFlag = 999				--flag leve pour finir la mission
local taEndDelay = 60				--fin de mission 60 s apres le recapitulatif (tous les verdicts rendus)
local taEndLimit = 2700				--limite absolue : recapitulatif partiel puis fin de mission 45 min apres le debut du test
-- <<<

-- modes par code de nom
local modes = {
	A   = { label = "temoin" },
	A17 = { label = "temoin MiG-17" },
	H   = { label = "temoin depart en vol" },
	B   = { label = "SwitchWaypoint a 10 km", switchDist = 10000 },
	C   = { label = "SwitchWaypoint a 70 km", switchDist = 70000 },
	D   = { label = "setTask RTB a 25 km", setTaskDist = 25000 },
	D300 = { label = "setTask RTB a 25 km, Land a 300 m/s", setTaskDist = 25000, landSpeed = 300 },
	A21B = { label = "temoin MiG-21Bis officiel" },
	D21B = { label = "setTask RTB a 25 km, MiG-21Bis officiel", setTaskDist = 25000 },
	DS  = { label = "setTask RTB ailier encore au sol", setTaskWingGround = true },
	R   = { label = "reinjection route .miz en vol +90 s", reinjectAfterAir = true },
	E3  = { label = "plan GCI au sol + repose en vol +90 s", gciPlan = true, gciReposeAfterAir = true },
	E3L = { label = "plan GCI au sol + repose en vol +90 s", gciPlan = true, gciReposeAfterAir = true },
	K   = { label = "despawn du leader pose", despawnLeader = true },
	K17 = { label = "despawn du leader pose MiG-17", despawnLeader = true },
	E   = { label = "plan GCI seul", gciPlan = true },
	EL  = { label = "plan GCI seul", gciPlan = true },
	E2  = { label = "plan GCI + SwitchWaypoint +90 s", gciPlan = true, switchAfterAir = true },
	E2L = { label = "plan GCI + SwitchWaypoint +90 s", gciPlan = true, switchAfterAir = true },
	G   = { label = "plan GCI + Switch + resetTask ailier", gciPlan = true, switchAfterAir = true, resetWingman = true },
	GL  = { label = "plan GCI + Switch + resetTask ailier", gciPlan = true, switchAfterAir = true, resetWingman = true },
}
local roleName = { [1] = "leader", [2] = "ailier" }
--codes attendus dans la mission de test V3 (pour le log INIT seulement)
local expectedCodes = { "A", "A21B", "D", "D21B", "DS", "D300" }
local testStart = 0			--timer.getTime() du debut du test (limite absolue taEndLimit)
local endDone = false

local groups = {}			--[nom] = etat du groupe
local groupList = {}		--noms, dans l'ordre alphabetique
local unitIndex = {}		--[nom d'unite] = { st = etat du groupe, role = 1 ou 2 }
local recapDone = false
local lastActivation = 0

-------------------------------------------------------------------------------------------------------
-- OUTILS
-------------------------------------------------------------------------------------------------------
local function tlog(txt)
	if taLog then env.info("DCE_TAIL| " .. tostring(txt)) end
end

local function terr(txt)
	env.info("DCE_TAIL|ERREUR " .. tostring(txt))
end

--heure de la mission "hh:mm:ss" (temps absolu DCS)
local function clock(abs)
	if not abs then return "--:--:--" end
	local s = math.floor(abs) % 86400
	return string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

local function dist2D(ax, ay, bx, by)
	local dx, dy = ax - bx, ay - by
	return math.sqrt(dx * dx + dy * dy)
end

--cap (deg) d'un vecteur : dx vers le nord (x DCS), dy vers l'est (z DCS / y de la mission)
local function capOf(dx, dy)
	return math.floor(math.deg(math.atan2(dy, dx)) % 360 + 0.5)
end

local function capGap(a, b)
	local d = math.abs(a - b) % 360
	if d > 180 then d = 360 - d end
	return d
end

local function offsetPoint(x, y, cap, d)
	return x + math.cos(math.rad(cap)) * d, y + math.sin(math.rad(cap)) * d
end

local function groundAt(x, y)
	local ok, h = pcall(land.getHeight, { x = x, y = y })
	if ok and type(h) == "number" then return h end
	return 0
end

local function emptyTask()
	return { id = "ComboTask", params = { tasks = {} } }
end

--copie complete d'une table (les points de env.mission ne sont jamais modifies)
local function copyTable(t)
	if type(t) ~= "table" then return t end
	local c = {}
	for k, v in pairs(t) do c[k] = copyTable(v) end
	return c
end

--unite vivante, active, sans joueur (nil sinon)
local function getAiUnit(uName)
	local u = Unit.getByName(uName)
	if not (u and u:isExist()) then return nil end
	if u.isActive and not u:isActive() then return nil end
	if u:getPlayerName() then return nil end
	return u
end

-------------------------------------------------------------------------------------------------------
-- LECTURE DE LA MISSION
-------------------------------------------------------------------------------------------------------
--groupId -> flag, d'apres les triggers "c_flag_is_true(N) -> a_activate_group(groupId)"
local function buildFlagMap()
	local map = {}
	local tr = env.mission and env.mission.trigrules
	if type(tr) ~= "table" then return map end
	for _, rule in pairs(tr) do
		if type(rule) == "table" and type(rule.rules) == "table" and type(rule.actions) == "table" then
			local flag = nil
			for _, c in pairs(rule.rules) do
				if type(c) == "table" and c.predicate == "c_flag_is_true" then flag = c.flag end
			end
			if flag then
				for _, a in pairs(rule.actions) do
					if type(a) == "table" and a.predicate == "a_activate_group" and a.group then
						map[a.group] = flag
					end
				end
			end
		end
	end
	return map
end

local function findAirbase(airdromeId)
	if not airdromeId then return nil end
	local list = world.getAirbases() or {}
	for i = 1, #list do
		local ab = list[i]
		if ab and ab:isExist() and ab:getID() == airdromeId then return ab end
	end
	return nil
end

--fiche d'un groupe de test a partir de env.mission
local function readGroup(g, coalName, flagMap)
	local name = g.name
	local code = string.match(name, "^" .. taPrefix .. "(%w+)_")
	local mode = code and modes[code]
	if not mode then
		terr(name .. " : code inconnu (" .. tostring(code) .. "), traite comme temoin")
		mode = { label = "temoin (code inconnu)" }
	end

	local pts = g.route and g.route.points
	if type(pts) ~= "table" or not pts[1] then
		terr(name .. " : pas de route dans la mission, groupe ignore")
		return nil
	end
	if type(g.units) ~= "table" or not g.units[1] then
		terr(name .. " : pas d'unites, groupe ignore")
		return nil
	end

	local st = {
		name = name, code = code or "?", mode = mode, coal = coalName,
		groupId = g.groupId, typeName = tostring(g.units[1].type),
		u = {}, orders = {}, lastPos = 0,
	}

	--route du .miz : points (x, y), index du Land, base
	st.mizRaw = pts				--reference en lecture seule (copiee avant tout usage)
	st.mizPts = {}
	local types = {}
	for i, p in ipairs(pts) do
		st.mizPts[i] = { x = p.x or 0, y = p.y or 0 }
		types[#types + 1] = tostring(i) .. ":" .. tostring(p.type)
		if p.type == "Land" then
			st.mizLand = i
			st.airdromeId = st.airdromeId or p.airdromeId
		end
	end
	st.routeTxt = table.concat(types, " ")
	st.family = st.mizLand and "RL" or "R2"
	st.airStart = (pts[1].type ~= "TakeOffParking" and pts[1].type ~= "TakeOffParkingHot" and pts[1].type ~= "TakeOff")
	if pts[1].airdromeId then st.airdromeId = pts[1].airdromeId end

	--position de la base : l'aerodrome (getID = airdromeId), sinon le point 1 de la route
	local ab = findAirbase(st.airdromeId)
	if ab then
		local p = ab:getPoint()
		st.baseX, st.baseY, st.baseName = p.x, p.z, tostring(ab:getName())
	else
		st.baseX, st.baseY, st.baseName = pts[1].x or 0, pts[1].y or 0, "?"
		terr(name .. " : aerodrome " .. tostring(st.airdromeId) .. " introuvable, base = point 1 de la route")
	end

	--cap du plan GCI : vers le point 2 de la route du .miz (sinon 0)
	if pts[2] then
		st.gciCap = capOf((pts[2].x or 0) - st.baseX, (pts[2].y or 0) - st.baseY)
	else
		st.gciCap = 0
	end

	for role = 1, 2 do
		local un = g.units[role]
		if un then
			st.u[role] = { name = tostring(un.name), unitId = un.unitId, lastPos = 0 }
			unitIndex[tostring(un.name)] = { st = st, role = role }
		end
	end
	if not st.u[2] then terr(name .. " : une seule unite, pas d'ailier a observer") end

	st.flag = st.groupId and flagMap[st.groupId]
	if not st.flag then terr(name .. " : aucun trigger flag -> activation trouve pour groupId " .. tostring(st.groupId) .. ", activation directe par Group.activate") end

	--route active (celle dont on suit les points) : celle du .miz jusqu'a un setTask
	st.activePts = st.mizPts
	st.activeLand = st.mizLand
	st.lastPassed = 1
	return st
end

-------------------------------------------------------------------------------------------------------
-- ORDRES
-------------------------------------------------------------------------------------------------------
local function addOrder(st, txt)
	st.orders[#st.orders + 1] = clock(timer.getAbsTime()) .. " " .. txt
	tlog("ORDRE " .. st.name .. " : " .. txt)
end

--controle 30 s apres un ordre : chaque avion en vol a-t-il le cap de la base ?
local function scheduleCheck(st, what)
	timer.scheduleFunction(function()
		local ok, err = pcall(function()
			for role = 1, 2 do
				local ur = st.u[role]
				local u = ur and getAiUnit(ur.name)
				if u and u:inAir() then
					local p = u:getPoint()
					local v = u:getVelocity()
					local cap = capOf(v.x, v.z)
					local capBase = capOf(st.baseX - p.x, st.baseY - p.z)
					local d = capGap(cap, capBase)
					tlog("CONTROLE " .. st.name .. " " .. what .. " +" .. taCheckDelay .. " s : " .. roleName[role]
						.. " cap " .. cap .. ", cap base " .. capBase .. " (ecart " .. d .. ", base a "
						.. math.floor(dist2D(p.x, p.z, st.baseX, st.baseY) / 1000) .. " km)"
						.. (d < taCapOk and " -> OK" or " -> PAS VERS LA BASE"))
				end
			end
		end)
		if not ok then terr(st.name .. " controle : " .. tostring(err)) end
	end, nil, timer.getTime() + taCheckDelay)
end

local function sendSwitch(st, why)
	st.switchDone = true
	local g = Group.getByName(st.name)
	if not (g and g:isExist()) then
		terr(st.name .. " SwitchWaypoint impossible : groupe absent")
		return
	end
	if not st.activeLand then
		terr(st.name .. " SwitchWaypoint impossible : pas de point Land dans la route active")
		return
	end
	local from = st.lastPassed or 1
	if from < 1 then from = 1 end
	if from >= st.activeLand then from = st.activeLand - 1 end
	g:getController():setCommand({
		id = 'SwitchWaypoint',
		params = { fromWaypointIndex = from, goToWaypointIndex = st.activeLand },
	})
	local wingTxt = "ailier au sol"
	local w = st.u[2] and getAiUnit(st.u[2].name)
	if w and w:inAir() then wingTxt = "ailier en vol" end
	addOrder(st, "SwitchWaypoint " .. from .. " -> " .. st.activeLand .. " (" .. why .. ", " .. wingTxt .. ")")
	scheduleCheck(st, "SwitchWaypoint")
end

local function landPoint(st)
	return {
		type = "Land", action = "Landing", airdromeId = st.airdromeId,
		x = st.baseX, y = st.baseY, alt = taLandAlt, alt_type = "BARO",
		speed = st.mode.landSpeed or taRtbSpeed, speed_locked = true, ETA_locked = false,
		task = emptyTask(),
	}
end

local function sendSetTaskRTB(st, leader, why)
	st.setTaskDone = true
	if not st.airdromeId then
		terr(st.name .. " setTask RTB impossible : airdromeId inconnu")
		return
	end
	local g = Group.getByName(st.name)
	if not (g and g:isExist()) then
		terr(st.name .. " setTask RTB impossible : groupe absent")
		return
	end
	local p = leader:getPoint()
	local mission = {
		id = 'Mission',
		params = {
			route = {
				points = {
					[1] = {
						type = "Turning Point", action = "Turning Point",
						x = p.x, y = p.z, alt = p.y, alt_type = "BARO",
						speed = taRtbSpeed, speed_locked = true, ETA_locked = false,
						task = emptyTask(),
					},
					[2] = landPoint(st),
				},
			},
		},
	}
	g:getController():setTask(mission)
	st.activePts = { { x = p.x, y = p.z }, { x = st.baseX, y = st.baseY } }
	st.activeLand = 2
	st.lastPassed = 1
	addOrder(st, "setTask mission (position actuelle -> Land " .. st.baseName .. ") (" .. why .. ")")
	scheduleCheck(st, "setTask RTB")
end

--plan GCI : meme structure que GCI_Launch (W1 options, W2 a 2 km, W3 orbite, W4 Land), sans CustomIntercept
local function gciScriptTask(n, txt)
	return {
		number = n, auto = false, id = "WrappedAction", enabled = true,
		params = { action = { id = "Script", params = { command = string.format("env.info(%q)", "DCE_TAIL| WPT " .. txt) } } },
	}
end

--taches du W1 : log + options (16 = postcombustion, 6 = RTB_ON_BINGO), comme GCIscript
local function gciW1Tasks(st, label)
	return { id = "ComboTask", params = { tasks = {
		[1] = gciScriptTask(1, st.name .. " " .. label),
		[2] = { number = 2, enabled = true, auto = false, id = "WrappedAction",
			params = { action = { id = "Option", params = { value = false, name = 16 } } } },
		[3] = { number = 3, enabled = true, auto = false, id = "WrappedAction",
			params = { action = { id = "Option", params = { value = taGciRtbBingo, name = 6 } } } },
	} } }
end

--W3 (point C fictif) : EngageTargets + orbite taOrbitDuration s ; memes coordonnees au sol et en vol
local function gciW3Point(st, now)
	if not st.gciC then
		local xC, yC = offsetPoint(st.baseX, st.baseY, st.gciCap, taGciW3Dist)
		st.gciC = { x = xC, y = yC, alt = groundAt(xC, yC) + 1000 }
	end
	return {
		alt = st.gciC.alt, action = "Turning Point", type = "Turning Point", alt_type = "BARO",
		speed = taGciSpeed, ETA = now + 3000, ETA_locked = false, speed_locked = true,
		x = st.gciC.x, y = st.gciC.y, formation_template = "",
		task = { id = "ComboTask", params = { tasks = {
			[1] = gciScriptTask(1, st.name .. " W3"),
			[2] = { enabled = true, key = "CAP", id = "EngageTargets", number = 2, auto = true,
				params = { targetTypes = { [1] = "Air" }, priority = 0 },
				maxDistEnabled = true, maxDist = 150000 },
			[3] = { number = 3, auto = false, id = "ControlledTask", enabled = true,
				params = {
					task = { id = "Orbit", params = { altitude = 6000, pattern = "Circle", speed = 200 } },
					stopCondition = { duration = taOrbitDuration },
				} },
		} } },
	}
end

local function gciLandPoint(st, now)
	return {
		alt = taLandAlt, type = "Land", action = "Landing", airdromeId = st.airdromeId,
		alt_type = "BARO", formation_template = "", ETA = now + 3600, ETA_locked = false,
		x = st.baseX, y = st.baseY, speed = taGciSpeed, speed_locked = true,
		task = emptyTask(),
	}
end

--plan pose au sol (comme GCI_Launch)
local function buildGciPlan(st)
	local now = timer.getTime()
	local x0, y0 = offsetPoint(st.baseX, st.baseY, 90, 1500)
	local xB, yB = offsetPoint(st.baseX, st.baseY, st.gciCap, 2000)
	local w3 = gciW3Point(st, now)
	local plan = {
		id = 'Mission',
		params = {
			route = {
				points = {
					[1] = {
						alt = groundAt(x0, y0) + 500, action = "Turning Point", type = "Turning Point", alt_type = "BARO",
						name = "test W1", speed = taGciSpeed, ETA = now, ETA_locked = true, speed_locked = true,
						x = x0, y = y0, formation_template = "",
						task = gciW1Tasks(st, "W1"),
					},
					[2] = {
						alt = groundAt(xB, yB) + 1000, action = "Turning Point", type = "Turning Point", alt_type = "BARO",
						speed = taGciSpeed, ETA = now + 3000 / taGciSpeed, ETA_locked = false, speed_locked = true,
						x = xB, y = yB, formation_template = "",
						task = { id = "ComboTask", params = { tasks = {
							[1] = gciScriptTask(1, st.name .. " W2 (pas de CustomIntercept)"),
						} } },
					},
					[3] = w3,
					[4] = gciLandPoint(st, now),
				},
			},
		},
	}
	local planPts = { { x = x0, y = y0 }, { x = xB, y = yB }, { x = w3.x, y = w3.y }, { x = st.baseX, y = st.baseY } }
	return plan, planPts
end

--pose du plan GCI 2 s apres le flag, jusqu'a 4 essais (le groupe peut etre en cours d'activation)
local function assignGciPlan(st, attempt)
	attempt = attempt or 1
	local g = Group.getByName(st.name)
	local leader = st.u[1] and Unit.getByName(st.u[1].name)
	local ready = g and g:isExist() and leader and leader:isExist() and (not leader.isActive or leader:isActive())
	if not ready then
		if attempt < 4 then
			timer.scheduleFunction(function()
				local ok, err = pcall(assignGciPlan, st, attempt + 1)
				if not ok then terr(st.name .. " plan GCI : " .. tostring(err)) end
			end, nil, timer.getTime() + 2)
		else
			terr(st.name .. " plan GCI ABANDON : groupe pas actif apres " .. attempt .. " essais")
		end
		return
	end
	if not st.airdromeId then
		terr(st.name .. " plan GCI impossible : airdromeId inconnu")
		return
	end
	local plan, planPts = buildGciPlan(st)
	g:getController():setTask(plan)
	st.activePts = planPts
	st.activeLand = 4
	st.lastPassed = 0
	st.planOk = true
	tlog("PLAN " .. st.name .. " plan GCI pose par setTask (essai " .. attempt .. ", cap " .. st.gciCap
		.. ", W3 a " .. math.floor(taGciW3Dist / 1000) .. " km, orbite " .. taOrbitDuration .. " s, option6="
		.. tostring(taGciRtbBingo) .. ")")
	addOrder(st, "setTask plan GCI au sol")
end

--R : setTask en vol de la route du .miz (position actuelle + points restants jusqu'au Land, copies de env.mission)
local function sendReinject(st, leader, why)
	if not st.mizLand then
		terr(st.name .. " reinjection impossible : pas de Land dans la route du .miz")
		return
	end
	local g = Group.getByName(st.name)
	if not (g and g:isExist()) then
		terr(st.name .. " reinjection impossible : groupe absent")
		return
	end
	local p = leader:getPoint()
	local v = leader:getVelocity()
	local spd = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
	if spd < 100 then spd = taRtbSpeed end
	local pts = {
		[1] = {
			type = "Turning Point", action = "Turning Point",
			x = p.x, y = p.z, alt = p.y, alt_type = "BARO",
			speed = spd, speed_locked = true, ETA_locked = false,
			task = emptyTask(),
		},
	}
	local first = (st.lastPassed or 1) + 1
	if first < 2 then first = 2 end
	local list = {}
	for i = first, st.mizLand do
		local q = copyTable(st.mizRaw[i])
		if q then
			pts[#pts + 1] = q
			list[#list + 1] = tostring(i)
		end
	end
	if #pts < 2 then
		terr(st.name .. " reinjection impossible : aucun point restant")
		return
	end
	g:getController():setTask({ id = 'Mission', params = { route = { points = pts } } })
	st.activePts = {}
	for i, q in ipairs(pts) do st.activePts[i] = { x = q.x or 0, y = q.y or 0 } end
	st.activeLand = #pts
	st.lastPassed = 1
	addOrder(st, "setTask route du .miz reinjectee (position actuelle + points " .. table.concat(list, ",") .. ") (" .. why .. ")")
	scheduleCheck(st, "reinjection")
end

--E3 : le plan GCI est repose en vol (position actuelle avec les options du W1, W3 avec orbite, Land)
local function sendGciInFlight(st, leader, why)
	if not st.airdromeId then
		terr(st.name .. " plan GCI en vol impossible : airdromeId inconnu")
		return
	end
	local g = Group.getByName(st.name)
	if not (g and g:isExist()) then
		terr(st.name .. " plan GCI en vol impossible : groupe absent")
		return
	end
	local now = timer.getTime()
	local p = leader:getPoint()
	local w3 = gciW3Point(st, now)
	local plan = {
		id = 'Mission',
		params = {
			route = {
				points = {
					[1] = {
						alt = p.y, action = "Turning Point", type = "Turning Point", alt_type = "BARO",
						name = "test W1 vol", speed = taGciSpeed, ETA = now, ETA_locked = true, speed_locked = true,
						x = p.x, y = p.z, formation_template = "",
						task = gciW1Tasks(st, "W1 (plan repose en vol)"),
					},
					[2] = w3,
					[3] = gciLandPoint(st, now),
				},
			},
		},
	}
	g:getController():setTask(plan)
	st.activePts = { { x = p.x, y = p.z }, { x = w3.x, y = w3.y }, { x = st.baseX, y = st.baseY } }
	st.activeLand = 3
	st.lastPassed = 1
	addOrder(st, "setTask plan GCI repose en vol (position actuelle, W3, Land) (" .. why .. ")")
end

local function activateGroup(st)
	st.activatedAt = timer.getTime()
	st.activatedAbs = timer.getAbsTime()
	if st.flag then
		trigger.action.setUserFlag(st.flag, true)
		tlog("ACTIV " .. st.name .. " flag " .. tostring(st.flag) .. " leve")
	else
		local g = Group.getByName(st.name)
		if g and g:isExist() then
			g:activate()
			tlog("ACTIV " .. st.name .. " Group.activate (pas de flag)")
		else
			terr(st.name .. " activation impossible : groupe absent")
		end
	end
	if st.mode.gciPlan then
		timer.scheduleFunction(function()
			local ok, err = pcall(assignGciPlan, st, 1)
			if not ok then terr(st.name .. " plan GCI : " .. tostring(err)) end
		end, nil, timer.getTime() + 2)
	end
end

-------------------------------------------------------------------------------------------------------
-- EVENEMENTS
-------------------------------------------------------------------------------------------------------
local evNames = {}
local function addEv(key, label)
	local id = world.event[key]
	if id then evNames[id] = label end
end
addEv("S_EVENT_BIRTH", "NAISSANCE")
addEv("S_EVENT_ENGINE_STARTUP", "MOTEUR_ON")
addEv("S_EVENT_RUNWAY_TAKEOFF", "PISTE_QUITTEE")
addEv("S_EVENT_TAKEOFF", "DECOLLAGE")
addEv("S_EVENT_LAND", "ATTERRISSAGE")
addEv("S_EVENT_RUNWAY_TOUCH", "PISTE_TOUCHEE")
addEv("S_EVENT_ENGINE_SHUTDOWN", "MOTEUR_OFF")
addEv("S_EVENT_CRASH", "CRASH")
addEv("S_EVENT_DEAD", "MORT")
addEv("S_EVENT_PILOT_DEAD", "PILOTE_MORT")
addEv("S_EVENT_EJECTION", "EJECTION")
addEv("S_EVENT_UNIT_LOST", "UNITE_PERDUE")

local function onLeaderLanded(st)
	--K : le leader est retire du jeu, comme despawnIA
	if st.mode.despawnLeader and not st.despawnDone then
		st.despawnDone = true
		local lName = st.u[1].name
		timer.scheduleFunction(function()
			local ok, err = pcall(function()
				local u = getAiUnit(lName)
				if u then
					st.leaderDespawned = true
					addOrder(st, "destroy du leader " .. lName .. " (" .. taDespawnDelay .. " s apres son atterrissage)")
					u:destroy()
				else
					terr(st.name .. " destroy du leader impossible : unite absente ou joueur")
				end
			end)
			if not ok then terr(st.name .. " destroy leader : " .. tostring(err)) end
		end, nil, timer.getTime() + taDespawnDelay)
	end

	--G : resetTask sur le controleur d'unite de l'ailier
	if st.mode.resetWingman and not st.resetDone and st.u[2] then
		st.resetDone = true
		local wName = st.u[2].name
		timer.scheduleFunction(function()
			local ok, err = pcall(function()
				local u = getAiUnit(wName)
				if u and u:inAir() then
					u:getController():resetTask()
					addOrder(st, "resetTask() controleur d'unite de l'ailier " .. wName)
					scheduleCheck(st, "resetTask ailier")
				else
					tlog("ORDRE " .. st.name .. " resetTask ailier non envoye : ailier absent ou deja au sol")
				end
			end)
			if not ok then terr(st.name .. " resetTask ailier : " .. tostring(err)) end
		end, nil, timer.getTime() + taResetDelay)
	end
end

local function onEventBody(event)
	local label = evNames[event.id]
	if not label then return end
	local u = event.initiator
	if not u then return end
	local okN, uName = pcall(function() return u:getName() end)
	if not okN or not uName then return end
	local rec = unitIndex[uName]
	if not rec then return end
	local st, role = rec.st, rec.role
	local ur = st.u[role]
	local abs = timer.getAbsTime()

	--identite : unitId de la mission, getID() et id_ de l'objet
	local okId, gid = pcall(function() return u:getID() end)
	local idTxt = "unitId=" .. tostring(ur.unitId) .. " getID=" .. tostring(okId and gid or "?") .. " id_=" .. tostring(u.id_)
	if okId and gid and ur.unitId and tonumber(gid) ~= tonumber(ur.unitId) then
		idTxt = idTxt .. " (ATTENTION getID different de l'unitId de la mission)"
	end

	local placeTxt = ""
	if event.place then
		local okP, pName = pcall(function() return event.place:getName() end)
		local okI, pId = pcall(function() return event.place:getID() end)
		placeTxt = " lieu=" .. tostring(okP and pName or "?")
		if okI and st.airdromeId and pId ~= st.airdromeId then placeTxt = placeTxt .. " (PAS SA BASE)" end
	end

	tlog("EV " .. label .. " " .. st.name .. " " .. roleName[role] .. " " .. uName .. " " .. idTxt .. placeTxt)

	local id = event.id
	if id == world.event.S_EVENT_TAKEOFF or id == world.event.S_EVENT_RUNWAY_TAKEOFF then
		if not ur.takeoffAbs then
			ur.takeoffAbs = abs
			ur.takeoffT = timer.getTime()
		end
		ur.landAbs = nil		--redecollage eventuel
		ur.landT = nil
	elseif id == world.event.S_EVENT_LAND then
		if not ur.landAbs then
			ur.landAbs = abs
			ur.landT = timer.getTime()
			if role == 1 then onLeaderLanded(st) end
		end
	elseif id == world.event.S_EVENT_ENGINE_SHUTDOWN then
		if ur.landAbs and not ur.engineOffAbs then
			ur.engineOffAbs = abs
			tlog("SOL " .. st.name .. " " .. roleName[role] .. " moteur coupe " .. math.floor(timer.getTime() - (ur.landT or timer.getTime()))
				.. " s apres son atterrissage")
		end
	elseif id == world.event.S_EVENT_CRASH or id == world.event.S_EVENT_DEAD
		or id == world.event.S_EVENT_PILOT_DEAD or id == world.event.S_EVENT_EJECTION
		or id == world.event.S_EVENT_UNIT_LOST then
		if not ur.landAbs and not (role == 1 and st.leaderDespawned) then
			ur.deadAbs = ur.deadAbs or abs
		end
	end
end

local taEventHandler = {}
function taEventHandler:onEvent(event)
	if not event then return end
	local ok, err = pcall(onEventBody, event)
	if not ok then terr("evenement : " .. tostring(err)) end
end

-------------------------------------------------------------------------------------------------------
-- VERDICT, SYNTHESE, RECAP
-------------------------------------------------------------------------------------------------------
local function deltaTxt(a, b)
	if not (a and b) then return "" end
	local d = math.floor(b - a)
	if d >= 0 then return " (+" .. d .. " s)" end
	return " (" .. d .. " s)"
end

local function writeSynthesis(st)
	local l, w = st.u[1], st.u[2] or {}
	local head = "SYNTHESE " .. st.name .. " [" .. st.code .. ", " .. st.family .. ", " .. st.mode.label .. ", "
		.. st.typeName .. ", base " .. st.baseName .. "] : " .. st.verdict
	tlog(head)
	tlog("SYNTHESE " .. st.name .. "   leader : decolle " .. clock(l.takeoffAbs) .. ", pose " .. clock(l.landAbs)
		.. (l.deadAbs and (", detruit " .. clock(l.deadAbs)) or "") .. (st.leaderDespawned and ", retire par le test" or ""))
	tlog("SYNTHESE " .. st.name .. "   ailier : decolle " .. clock(w.takeoffAbs) .. deltaTxt(l.takeoffAbs, w.takeoffAbs)
		.. ", pose " .. clock(w.landAbs) .. deltaTxt(l.landAbs, w.landAbs)
		.. (w.deadAbs and (", detruit " .. clock(w.deadAbs)) or ""))
	if #st.orders == 0 then
		tlog("SYNTHESE " .. st.name .. "   ordres : aucun")
	else
		for i = 1, #st.orders do
			tlog("SYNTHESE " .. st.name .. "   ordre " .. i .. " : " .. st.orders[i])
		end
	end
end

local function setVerdict(st, verdict, kind)
	st.verdict = verdict
	st.kind = kind				--"pose", "perdu", "detruit", "aucun"
	st.verdictT = timer.getTime()
	tlog("VERDICT " .. st.name .. " : " .. verdict)
	writeSynthesis(st)
end

local function writeRecap(why)
	recapDone = true
	tlog("RECAP ===== recapitulatif (" .. why .. ") =====")
	local byCode = {}
	local codes = {}
	for _, name in ipairs(groupList) do
		local st = groups[name]
		local v = st.verdict or "PAS DE VERDICT"
		tlog("RECAP " .. name .. " [" .. st.code .. ", " .. st.family .. "] : " .. v)
		local c = byCode[st.code]
		if not c then
			c = { total = 0, pose = 0, family = st.family, label = st.mode.label }
			byCode[st.code] = c
			codes[#codes + 1] = st.code
		end
		c.total = c.total + 1
		if st.kind == "pose" then c.pose = c.pose + 1 end
	end
	table.sort(codes)
	for _, code in ipairs(codes) do
		local c = byCode[code]
		tlog("RECAP code " .. code .. " (" .. c.family .. ", " .. c.label .. ") : " .. c.pose .. "/" .. c.total .. " ailier(s) pose(s)")
	end
	tlog("RECAP ===== fin =====")
end

-------------------------------------------------------------------------------------------------------
-- BOUCLE
-------------------------------------------------------------------------------------------------------
local function posLine(st, role, u, now, period)
	local ur = st.u[role]
	if now - (ur.lastPos or 0) < period then return end
	ur.lastPos = now
	local p = u:getPoint()
	local v = u:getVelocity()
	local spd = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
	local fuel = u:getFuel() or 0
	local dLead = "-"
	if role == 2 then
		local l = st.u[1] and Unit.getByName(st.u[1].name)
		if l and l:isExist() then
			local lp = l:getPoint()
			dLead = string.format("%.1f km", dist2D(p.x, p.z, lp.x, lp.z) / 1000)
		else
			dLead = "leader absent"
		end
	end
	tlog(string.format("POS %s %s alt=%d m vit=%d m/s cap=%d carbu=%d%% base=%.1f km dLeader=%s pt=%s/%s",
		st.name, roleName[role], math.floor(p.y), math.floor(spd), capOf(v.x, v.z), math.floor(fuel * 100),
		dist2D(p.x, p.z, st.baseX, st.baseY) / 1000, dLead, tostring(st.lastPassed), tostring(st.activeLand)))
end

--dernier point de la route active passe par le leader en vol (le plus loin dans la liste a moins de taPassRadius)
local function updatePassed(st, lp)
	local pts = st.activePts
	if not pts then return end
	local last = st.activeLand and (st.activeLand - 1) or #pts
	for i = last, (st.lastPassed or 0) + 1, -1 do
		local q = pts[i]
		if q and dist2D(lp.x, lp.z, q.x, q.y) < taPassRadius then
			tlog("POINT " .. st.name .. " leader passe le point " .. i .. " (avant : " .. tostring(st.lastPassed) .. ")")
			st.lastPassed = i
			return
		end
	end
end

--avion pose : vitesse au sol et distance au point de reference de la base, toutes les taPosPeriod s
local function groundLine(st, role, u, now)
	local ur = st.u[role]
	if now - (ur.lastPos or 0) < taPosPeriod then return end
	ur.lastPos = now
	local p = u:getPoint()
	local v = u:getVelocity()
	local spd = math.sqrt(v.x * v.x + v.z * v.z)
	tlog(string.format("SOL %s %s vit=%.1f m/s base=%.2f km depuis atterrissage=%d s",
		st.name, roleName[role], spd, dist2D(p.x, p.z, st.baseX, st.baseY) / 1000, math.floor(now - ur.landT)))
end

--suivi au sol termine : chaque avion pose a coupe son moteur, a disparu, ou taGroundFollow s sont passees
local function groundDone(st, now)
	for role = 1, 2 do
		local ur = st.u[role]
		if ur and ur.landT and ur.alive and not ur.engineOffAbs and now - ur.landT <= taGroundFollow then
			return false
		end
	end
	return true
end

local function tickGroup(st, now, abs)
	if not st.activatedAt or st.finished then return end

	--etat des deux avions
	local nAlive, nAir = 0, 0
	for role = 1, 2 do
		local ur = st.u[role]
		if ur then
			local u = Unit.getByName(ur.name)
			ur.alive = false
			ur.inAir = false
			if u and u:isExist() and (not u.isActive or u:isActive()) then
				ur.alive = true
				nAlive = nAlive + 1
				if u:inAir() then
					ur.inAir = true
					nAir = nAir + 1
					if not ur.takeoffAbs then
						ur.takeoffAbs = abs
						ur.takeoffT = now
						tlog("EV DECOLLAGE " .. st.name .. " " .. roleName[role] .. " (constate par la boucle, pas d'evenement)")
					end
					local period = (st.verdict and st.kind == "perdu") and taLostPosPeriod or taPosPeriod
					posLine(st, role, u, now, period)
				elseif ur.takeoffAbs and not ur.landAbs and not ur.deadAbs then
					ur.landAbs = abs
					ur.landT = now
					tlog("EV ATTERRISSAGE " .. st.name .. " " .. roleName[role] .. " (constate par la boucle, pas d'evenement)")
					if role == 1 then onLeaderLanded(st) end
				elseif ur.landT and not ur.engineOffAbs and now - ur.landT <= taGroundFollow then
					groundLine(st, role, u, now)
				end
			elseif ur.takeoffAbs and not ur.landAbs and not ur.deadAbs and not (role == 1 and st.leaderDespawned) then
				ur.deadAbs = abs
				tlog("EV DISPARU " .. st.name .. " " .. roleName[role] .. " (unite absente sans atterrissage note)")
			end
		end
	end

	local l, w = st.u[1], st.u[2]

	--suivi apres verdict "perdu" : on regarde s'il finit par se poser
	if st.verdict then
		if st.kind == "perdu" and st.lostRole and not st.lostDone then
			local lr = st.u[st.lostRole]
			if lr.landAbs then
				st.lostDone = true
				tlog("VERDICT " .. st.name .. " : " .. roleName[st.lostRole] .. " finalement POSE a " .. clock(lr.landAbs)
					.. " (" .. math.floor(lr.landT - st.firstLandT) .. " s apres le premier atterrissage)")
			elseif lr.deadAbs then
				st.lostDone = true
				tlog("VERDICT " .. st.name .. " : " .. roleName[st.lostRole] .. " perdu finit detruit a " .. clock(lr.deadAbs))
			elseif now - st.verdictT > taFollowLost then
				st.lostDone = true
				tlog("VERDICT " .. st.name .. " : fin du suivi de l'avion perdu")
				if taDestroyLost then
					local u = getAiUnit(lr.name)
					if u then
						tlog("ORDRE " .. st.name .. " : avion perdu " .. lr.name .. " retire du jeu (taDestroyLost)")
						u:destroy()
					end
				end
			end
		else
			st.lostDone = true
		end
		if st.lostDone and groundDone(st, now) then st.finished = true end
		return
	end

	--suivi des points passes et ordres (leader en vol)
	local leader = l and getAiUnit(l.name)
	if leader and leader:inAir() then
		local lp = leader:getPoint()
		updatePassed(st, lp)
		local dBase = dist2D(lp.x, lp.z, st.baseX, st.baseY)
		local md = st.mode
		if md.switchDist and not st.switchDone and dBase >= md.switchDist then
			sendSwitch(st, "leader a " .. math.floor(dBase / 1000) .. " km de la base")
		end
		if md.setTaskDist and not st.setTaskDone and dBase >= md.setTaskDist then
			sendSetTaskRTB(st, leader, "leader a " .. math.floor(dBase / 1000) .. " km de la base")
		end
	end
	local m = st.mode
	--DS : des que le leader est en l'air (le test n'est valable que si l'ailier est encore au sol)
	if m.setTaskWingGround and not st.setTaskDone and leader and leader:inAir() then
		local wu = st.u[2] and getAiUnit(st.u[2].name)
		if wu and wu:inAir() then
			sendSetTaskRTB(st, leader, "ATTENTION ailier deja en vol : test DS non valide")
		else
			sendSetTaskRTB(st, leader, "leader en vol, ailier encore au sol")
		end
	end
	--ordres envoyes 90 s apres que tout le vol est en l'air (E2/G : Switch, R : reinjection, E3 : plan GCI en vol)
	local afterAir = m.switchAfterAir or m.reinjectAfterAir or m.gciReposeAfterAir
	if afterAir and not st.afterAirDone and (not m.gciPlan or st.planOk) then
		if nAlive > 0 and nAir == nAlive and not st.allAirT then
			st.allAirT = now
			tlog("ETAT " .. st.name .. " tout le vol en l'air, ordre dans " .. taSwitchDelay .. " s")
		end
		if st.allAirT and now - st.allAirT >= taSwitchDelay then
			st.afterAirDone = true
			local why = taSwitchDelay .. " s apres que tout le vol est en l'air"
			if m.switchAfterAir then
				sendSwitch(st, why)
			elseif leader and leader:inAir() then
				if m.reinjectAfterAir then
					sendReinject(st, leader, why)
				else
					sendGciInFlight(st, leader, why)
				end
			else
				terr(st.name .. " ordre +" .. taSwitchDelay .. " s non envoye : leader absent ou au sol")
			end
		end
	end

	--verdict
	if not w then
		if l.landAbs then setVerdict(st, "LEADER POSE (pas d'ailier)", "pose") end
		return
	end
	local landed = (l.landAbs and 1 or 0) + (w.landAbs and 1 or 0)
	if landed == 2 then
		setVerdict(st, "AILIER POSE (" .. math.floor(w.landT - l.landT) .. " s apres le leader)", "pose")
		return
	end
	if landed == 1 then
		local first, other = 1, 2
		if w.landAbs then first, other = 2, 1 end
		st.firstLandT = st.u[first].landT
		local o = st.u[other]
		if o.deadAbs then
			setVerdict(st, roleName[other] .. " DETRUIT a " .. clock(o.deadAbs) .. " (" .. roleName[first] .. " pose)", "detruit")
		elseif now - st.firstLandT > taLostDelay and o.takeoffAbs then
			st.lostRole = other
			setVerdict(st, string.upper(roleName[other]) .. " PERDU : encore en vol " .. math.floor(now - st.firstLandT)
				.. " s apres l'atterrissage du " .. roleName[first], "perdu")
		end
		return
	end
	if l.deadAbs and w.deadAbs then
		setVerdict(st, "LES DEUX DETRUITS", "detruit")
		return
	end
	if now - st.activatedAt > taGiveUp then
		setVerdict(st, "AUCUN POSE " .. math.floor(taGiveUp / 60) .. " min apres l'activation", "aucun")
	end
end

local function mainLoop()
	local ok, err = pcall(function()
		local now = timer.getTime()
		local abs = timer.getAbsTime()
		local allDone = true
		for _, name in ipairs(groupList) do
			local st = groups[name]
			local okG, errG = pcall(tickGroup, st, now, abs)
			if not okG then terr(name .. " boucle : " .. tostring(errG)) end
			if not st.verdict then allDone = false end
		end
		local limitReached = taEndMission and testStart > 0 and now > testStart + taEndLimit
		if not recapDone then
			if allDone and #groupList > 0 then
				writeRecap("tous les groupes ont un verdict")
			elseif limitReached then
				writeRecap("limite absolue de " .. math.floor(taEndLimit / 60) .. " min atteinte, recapitulatif partiel")
			elseif lastActivation > 0 and now > lastActivation + taGiveUp + 60 then
				writeRecap("delai maximum atteint")
			end
		end

		--fin de mission automatique : flag taEndFlag (trigger "fin de mission" pose par ScriptsMod)
		if taEndMission and recapDone and not endDone then
			endDone = true
			local delay = taEndDelay
			if limitReached then delay = 5 end
			tlog("FIN fin de mission dans " .. delay .. " s (flag " .. tostring(taEndFlag) .. ")")
			timer.scheduleFunction(function()
				local okF, errF = pcall(function()
					trigger.action.setUserFlag(taEndFlag, true)
					tlog("FIN flag " .. tostring(taEndFlag) .. " leve : fin de mission demandee")
				end)
				if not okF then terr("fin de mission : " .. tostring(errF)) end
			end, nil, timer.getTime() + delay)
		end
	end)
	if not ok then terr("boucle principale : " .. tostring(err)) end
	return timer.getTime() + taTick
end

-------------------------------------------------------------------------------------------------------
-- INITIALISATION
-------------------------------------------------------------------------------------------------------
local function initBody()
	if not (env.mission and env.mission.coalition) then
		terr("env.mission absent, test annule")
		return
	end

	--scripts DCE qui fausseraient le test
	if type(CustomIntercept) == "function" then tlog("ATTENTION CustomIntercept est charge (DCE_CustomTasksScript ?)") end
	if GCI then tlog("ATTENTION la table GCI existe (DCE_GCIscript ?)") end
	if BingoPlaneTab then tlog("ATTENTION BingoPlaneTab existe (DCE_RadioF10 : bingo actif ?)") end

	local flagMap = buildFlagMap()
	for coalName, coal in pairs(env.mission.coalition) do
		for _, country in pairs(coal.country or {}) do
			if country.plane and type(country.plane.group) == "table" then
				for _, g in pairs(country.plane.group) do
					if type(g) == "table" and type(g.name) == "string" and string.sub(g.name, 1, #taPrefix) == taPrefix then
						local okR, st = pcall(readGroup, g, coalName, flagMap)
						if not okR then
							terr(g.name .. " lecture : " .. tostring(st))
						elseif st then
							groups[st.name] = st
							groupList[#groupList + 1] = st.name
						end
					end
				end
			end
		end
	end
	table.sort(groupList)
	if #groupList == 0 then
		terr("aucun groupe " .. taPrefix .. " trouve dans la mission, test annule")
		return
	end

	testStart = timer.getTime()

	--heures d'activation : les groupes d'une meme base a taBaseSpacing s d'intervalle
	local slotByBase, baseOrder, nBases = {}, {}, 0
	for _, name in ipairs(groupList) do
		local st = groups[name]
		local key = tostring(st.airdromeId)
		if not baseOrder[key] then
			baseOrder[key] = nBases
			nBases = nBases + 1
			slotByBase[key] = 0
		end
		local delay = taFirstActivation + slotByBase[key] * taBaseSpacing + baseOrder[key] * taBaseOffset
		slotByBase[key] = slotByBase[key] + 1
		st.plannedDelay = delay
		if delay > lastActivation then lastActivation = delay end
		timer.scheduleFunction(function()
			local ok, err = pcall(activateGroup, st)
			if not ok then terr(st.name .. " activation : " .. tostring(err)) end
		end, nil, timer.getTime() + delay)

		tlog(string.format("INIT %s code=%s (%s) famille=%s type=%s base=%s (airdromeId %s) groupId=%s flag=%s unitIds=%s/%s route=[%s] activation T+%d s",
			name, st.code, st.mode.label, st.family, st.typeName, st.baseName, tostring(st.airdromeId),
			tostring(st.groupId), tostring(st.flag), tostring(st.u[1] and st.u[1].unitId), tostring(st.u[2] and st.u[2].unitId),
			st.routeTxt, delay))
	end
	lastActivation = timer.getTime() + lastActivation

	--codes attendus absents
	local present = {}
	for _, name in ipairs(groupList) do present[groups[name].code] = true end
	local missing = {}
	for _, code in ipairs(expectedCodes) do
		if not present[code] then missing[#missing + 1] = code end
	end
	if #missing > 0 then tlog("INIT codes attendus absents de la mission : " .. table.concat(missing, ", ")) end

	world.addEventHandler(taEventHandler)
	timer.scheduleFunction(mainLoop, nil, timer.getTime() + taTick)
	tlog("INIT " .. #groupList .. " groupe(s) de test, " .. nBases .. " base(s), derniere activation a T+"
		.. math.floor(lastActivation - timer.getTime()) .. " s")
end

if taActif then
	env.info("DCE_TAIL| START DCE_TestAilier.lua")
	timer.scheduleFunction(function()
		local ok, err = pcall(initBody)
		if not ok then terr("initialisation : " .. tostring(err)) end
	end, nil, timer.getTime() + 1)
else
	env.info("DCE_TAIL| DCE_TestAilier.lua charge mais desactive (taActif = false)")
end
