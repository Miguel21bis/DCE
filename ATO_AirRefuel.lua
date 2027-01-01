--Ravitaillement en vol : choix des vols et ajout du waypoint "Refuel"
--Charge par ATO_FlightPlan\ATO_FP_60_Loop.lua : donc APRES ATO_Timing.lua et AVANT la boucle du plan de vol
-------------------------------------------------------------------------------------------------------
-- conf_mod.lua (mission_ini) :
--   airRefuel_AI_maxPack = 2      nombre de packages IA ravitailles par camp (0 = desactive)
--   airRefuel_player     = true   true = ravitaillement en vol obligatoire pour les joueurs / clients
-- Variable absente du conf_mod : la valeur par defaut ci-dessus s'applique.
-- Les deux a 0 / false : ce fichier ne touche a rien.
--
-- IA      : seulement les vols "main" en tache Strike (pas les helicos, pas les bombardiers lourds),
--           les cibles les plus lointaines d'abord, a l'aller seulement, et seulement si un ravitailleur
--           compatible (tanker_type) est en station a l'heure voulue.
-- Humains : tous les vols joueurs / clients compatibles (hors SAR, Intercept, Transport...).
--
-- Le point "Refuel" est place avant Join (ou avant le premier point de travail). Le temps de ravitaillement
-- (5 min + 4 min par avion) et le detour avancent le decollage ; si le decollage passait avant le debut
-- de la mission, TOUT le package est retarde d'autant (escortes comprises).
--
-- Journal : Debug\AirRefuel.log
-------------------------------------------------------------------------------------------------------

local TIME_BASE = 300			--s : rejointe du ravitailleur
local TIME_PER_PLANE = 240		--s : par avion
local MAX_DETOUR_AI = 200000	--m : detour maximum accepte pour un vol IA
local TANKER_MARGIN = 300		--s : le ravitailleur doit etre en station dans cette marge

local lines = {}
local followers = {}	--nom du ravitailleur -> creneaux {from, to} des vols IA qui vont le suivre

local function refuelLog(msg)
	lines[#lines + 1] = tostring(msg)
end

local function writeLog()
	local logFile = io.open("Debug/AirRefuel.log", "w")
	if logFile then
		logFile:write(table.concat(lines, "\n") .. "\n")
		logFile:close()
	end
end

local function tankerType(planeType)
	local data = Data_divers and Data_divers[planeType]
	if not data then return 0 end
	local value = data.tanker_type
	if value == nil and data.inheritedFrom and Data_divers[data.inheritedFrom] then
		value = Data_divers[data.inheritedFrom].tanker_type
	end
	return tonumber(value) or 0
end

local function isHuman(flight)
	return flight.player or flight.client
end

local function label(flight)
	return tostring(flight.groupName or flight.name).." ("..tostring(flight.type).." x"..tostring(flight.number)
		..", "..tostring(flight.task)..", "..tostring(flight.target_name)..")"
end

--ravitailleurs d'un camp : position, altitude et horaires de la station (calcules par ATO_Timing)
local function listTankers(sideName)
	local tankers = {}
	for _, pack in ipairs(ATO[sideName] or {}) do
		for _, flights in pairs(pack) do
			for _, flight in ipairs(flights) do
				if flight.task == "Refueling" and flight.route then
					local first, last
					for _, wp in ipairs(flight.route) do
						if wp.id == "Station" then
							first = first or wp
							last = wp
						end
					end
					local kind = tankerType(flight.type)
					if first and first.eta and last.eta and kind > 0 then
						table.insert(tankers, {
							kind = kind,
							x = (first.x + last.x) / 2,
							y = (first.y + last.y) / 2,
							alt = first.alt,
							from = first.eta,
							to = last.eta,
							groupName = flight.groupName,
							type = flight.type,
							target_name = flight.target_name,
						})
					else
						local why = (kind <= 0) and "pas de tanker_type pour ce type" or "pas de station horodatee"
						refuelLog("ravitailleur ignore ("..why..") : "..label(flight))
					end
				end
			end
		end
	end
	return tankers
end

local BEFORE_WORK = { Join = true, Station = true, Sweep = true, PreIP = true, IP = true, Target = true, ["Border In"] = true }
local NO_REFUEL_TASK = { AWACS = true, Refueling = true, Intercept = true, SAR = true, CSAR = true, Transport = true, Nothing = true }

local function insertIndex(route)
	for i = 2, #route do
		if BEFORE_WORK[route[i].id] then return i end
	end
	return nil
end

--peut-il ravitailler ? rend le type de ravitaillement, sinon nil + la raison
local function receiverKind(flight)
	if IsHelicopter and IsHelicopter[flight.type] then return nil, "helicoptere" end
	if NO_REFUEL_TASK[flight.task] then return nil, "tache sans ravitaillement" end
	local kind = tankerType(flight.type)
	if kind == 0 then return nil, "pas de tanker_type pour ce type (UTIL_Data / mod)" end
	if not flight.route or not insertIndex(flight.route) then return nil, "route sans point ou inserer le ravitaillement" end
	return kind
end

--calcule (sans rien modifier) le point Refuel d'un vol avec un ravitailleur donne
local function computePlan(flight, tanker)
	local route = flight.route
	local index = insertIndex(route)
	local prevWp, nextWp = route[index - 1], route[index]
	local speed = nextWp.speed or (flight.loadout and flight.loadout.vCruise) or flight.vCruise or 200
	if speed <= 0 then speed = 200 end

	local wp = {
		id = "Refuel",
		x = tanker.x,
		y = tanker.y,
		alt = math.max((tanker.alt or nextWp.alt or 6000) - 300, 1500),
		speed = speed,
		refuelStop = TIME_BASE + TIME_PER_PLANE * (flight.number or 1),
	}
	wp.eta = (nextWp.eta or 0) - GetDistance(wp, nextWp) / speed - wp.refuelStop

	local delta = wp.eta - GetDistance(prevWp, wp) / speed - (prevWp.eta or 0)	--negatif : on decolle plus tot
	local detour = GetDistance(prevWp, wp) + GetDistance(wp, nextWp) - GetDistance(prevWp, nextWp)

	local segment = string.format("entre %s et %s (%d km)", tostring(prevWp.id), tostring(nextWp.id), math.floor(GetDistance(prevWp, nextWp) / 1000))

	return { flight = flight, index = index, wp = wp, delta = delta, detour = detour, takeOff = (route[1].eta or 0) + delta, segment = segment }
end

local function onStation(tanker, arrival)
	return tanker.from <= arrival + TANKER_MARGIN and tanker.to >= arrival + TANKER_MARGIN
end

--ravitailleur compatible le plus pratique ; mustBeThere : refuse s'il n'est pas en station a l'heure
local function bestPlan(flight, kind, tankers, mustBeThere)
	local best
	for _, tanker in ipairs(tankers) do
		if tanker.kind == kind then
			local plan = computePlan(flight, tanker)
			plan.tanker = tanker
			--heure reelle d'arrivee : le package est retarde si le decollage passe avant T0
			plan.covered = onStation(tanker, plan.wp.eta + math.max(0, -plan.takeOff))
			if plan.covered or not mustBeThere then
				if not best or (plan.covered and not best.covered)
				or (plan.covered == best.covered and plan.detour < best.detour) then
					best = plan
				end
			end
		end
	end
	return best
end

--diagnostic : ravitailleur compatible le plus proche de la route, sans tenir compte des horaires
local function nearestInfo(flight, kind, tankers)
	local best, tanker
	for _, t in ipairs(tankers) do
		if t.kind == kind then
			local plan = computePlan(flight, t)
			if not best or plan.detour < best.detour then best, tanker = plan, t end
		end
	end
	if not best then return "" end
	return string.format(" | le plus proche : %s, detour %d km, en station de T+%d a T+%d s, vol attendu vers T+%d s",
		tostring(tanker.groupName), math.floor(best.detour / 1000), math.floor(tanker.from), math.floor(tanker.to),
		math.floor(best.wp.eta + math.max(0, -best.takeOff)))..", "..best.segment
end

local function shiftPack(pack, shift)
	for _, flights in pairs(pack) do
		for _, flight in ipairs(flights) do
			for _, wp in ipairs(flight.route or {}) do
				if wp.eta then wp.eta = wp.eta + shift end
				if wp.etaSpawn then wp.etaSpawn = wp.etaSpawn + shift end
			end
		end
	end
end

local function applyPlan(plan)
	local flight = plan.flight
	local route = DeepCopy(flight.route)		--au cas ou la table route serait partagee entre plusieurs vols
	for i = 1, plan.index - 1 do
		if route[i].eta then route[i].eta = route[i].eta + plan.delta end
		if route[i].etaSpawn then route[i].etaSpawn = route[i].etaSpawn + plan.delta end
	end
	table.insert(route, plan.index, plan.wp)
	flight.route = route
	flight.airRefuel = { kind = plan.tanker.kind }

	--le numero du waypoint cible du joueur / client glisse d'un cran
	local human
	if flight.player and camp.player then
		human = camp.player
	elseif flight.client and camp.client then
		human = camp.client[flight.IdClient]
	end
	if human and human.tgt_wp and human.tgt_wp >= plan.index then human.tgt_wp = human.tgt_wp + 1 end
end

--ravitailleurs presents a l'heure, le meilleur en premier : celui qui reste tout le ravitaillement, sinon le plus longtemps
--(evite de designer un ravitailleur qui rentre pendant la releve)
local function presentTankers(plan, tankers, arrival)
	local list = {}
	for _, tanker in ipairs(tankers) do
		if tanker.kind == plan.tanker.kind and tanker.target_name == plan.tanker.target_name and onStation(tanker, arrival) then
			table.insert(list, tanker)
		end
	end
	local finish = arrival + plan.wp.refuelStop
	table.sort(list, function(a, b)
		local wholeA, wholeB = a.to >= finish, b.to >= finish
		if wholeA ~= wholeB then return wholeA end
		if a.to ~= b.to then return a.to > b.to end
		return tostring(a.groupName) < tostring(b.groupName)
	end)
	local names = {}
	for _, tanker in ipairs(list) do table.insert(names, tanker.groupName) end
	return names
end

--place derriere le ravitailleur : 1, puis 2 et 3 si d'autres vols IA le suivent en meme temps
--(3 au maximum : DCE_Refuel.lua demande de rester a moins de 300 m)
local function followSlot(tankerName, from, to)
	followers[tankerName] = followers[tankerName] or {}
	local slot = 1
	for _, other in ipairs(followers[tankerName]) do
		if from < other.to and to > other.from then slot = slot + 1 end
	end
	table.insert(followers[tankerName], { from = from, to = to })
	return math.min(slot, 3)
end

--applique les plans d'un package, retarde le package si besoin, puis note les ravitailleurs presents
local function commitPack(pack, plans, shift, tankers)
	for _, plan in ipairs(plans) do applyPlan(plan) end
	if shift > 0 then
		shiftPack(pack, shift)
		refuelLog(string.format("  package retarde de %d s (decollage avant le debut de mission)", math.ceil(shift)))
	end
	for _, plan in ipairs(plans) do
		local arrival = plan.wp.eta	--le retard du package est deja inclus (shiftPack)
		local present = presentTankers(plan, tankers, arrival)
		plan.flight.airRefuel.tankers = present
		--plan.wp est la table inseree dans la route : FP_60 lit ces champs
		for _, wp in ipairs(plan.flight.route) do
			if wp.id == "Refuel" then
				wp.tankerOk = #present > 0
				wp.tankerName = present[1]
				if present[1] and not isHuman(plan.flight) then
					wp.followSlot = followSlot(present[1], wp.eta, wp.eta + wp.refuelStop)
				end
				arrival = wp.eta
			end
		end
		refuelLog(string.format("RAVITAILLEMENT %s | arrivee T+%d s | arret %d s | detour %d km | %s | %s",
			label(plan.flight), math.floor(arrival), plan.wp.refuelStop, math.floor(plan.detour / 1000), plan.segment,
			#present > 0 and ("ravitailleur "..table.concat(present, ", ")) or "ATTENTION : aucun ravitailleur en station a cette heure"))
	end
end

--retard a appliquer au package pour que les decollages ne passent pas avant T0
local function neededShift(plans)
	local shift = 0
	for _, plan in ipairs(plans) do
		if -plan.takeOff > shift then shift = -plan.takeOff end
	end
	return shift
end

local function hasHuman(pack)
	for _, flights in pairs(pack) do
		for _, flight in ipairs(flights) do
			if isHuman(flight) then return true end
		end
	end
	return false
end

local function planHumans(sideName, tankers)
	for _, pack in ipairs(ATO[sideName] or {}) do
		local plans = {}
		for _, flights in pairs(pack) do
			for _, flight in ipairs(flights) do
				if isHuman(flight) and not flight.airRefuel then
					local kind, reason = receiverKind(flight)
					local plan = kind and bestPlan(flight, kind, tankers, false)
					if plan then
						table.insert(plans, plan)
					else
						refuelLog("joueur / client SANS ravitaillement : "..label(flight).." : "..(reason or "aucun ravitailleur compatible dans l'ATO"))
					end
				end
			end
		end
		if #plans > 0 then commitPack(pack, plans, neededShift(plans), tankers) end
	end
end

local function planAI(sideName, tankers, maxPack)
	local candidates = {}
	for p, pack in ipairs(ATO[sideName] or {}) do
		if pack.main and not hasHuman(pack) then
			local farthest = 0
			for _, flight in ipairs(pack.main) do
				if flight.task == "Strike" and flight.route then
					for _, wp in ipairs(flight.route) do
						if wp.id == "Target" then
							farthest = math.max(farthest, GetDistance(flight.route[1], wp))
						end
					end
				end
			end
			if farthest > 0 then table.insert(candidates, { p = p, pack = pack, distance = farthest }) end
		end
	end
	table.sort(candidates, function(a, b)
		if a.distance ~= b.distance then return a.distance > b.distance end
		return a.p < b.p
	end)

	local done = 0
	for _, candidate in ipairs(candidates) do
		if done >= maxPack then break end
		local plans = {}
		for _, flight in ipairs(candidate.pack.main) do
			if flight.task == "Strike" then
				local kind, reason = receiverKind(flight)
				local data = Data_divers and Data_divers[flight.type]
				if data and data.heavyBomber then kind, reason = nil, "bombardier lourd" end
				local plan = kind and bestPlan(flight, kind, tankers, true)
				if plan and plan.detour <= MAX_DETOUR_AI then
					table.insert(plans, plan)
				else
					refuelLog("IA non ravitaille : "..label(flight).." : "..(reason
						or (plan and ("detour trop long, "..math.floor(plan.detour / 1000).." km"))
						or "aucun ravitailleur compatible en station")..(kind and nearestInfo(flight, kind, tankers) or ""))
				end
			end
		end

		if #plans > 0 then
			local shift = neededShift(plans)
			--le retard du package ne doit pas faire manquer le ravitailleur
			local stillThere = true
			for _, plan in ipairs(plans) do
				if not onStation(plan.tanker, plan.wp.eta + shift) then stillThere = false end
			end
			if stillThere then
				commitPack(candidate.pack, plans, shift, tankers)
				done = done + 1
			else
				refuelLog("IA non ravitaille : pack "..candidate.p.." : ravitailleur parti apres le retard du package")
			end
		end
	end
	refuelLog(sideName.." : "..done.." package(s) IA ravitaille(s) sur "..maxPack.." demande(s)")
end

local maxPack = tonumber(mission_ini.airRefuel_AI_maxPack) or 2
local forcePlayer = mission_ini.airRefuel_player ~= false

if maxPack > 0 or forcePlayer then
	refuelLog("--- "..os.date("%Y-%m-%d %H:%M:%S").." | airRefuel_AI_maxPack = "..maxPack.." | airRefuel_player = "..tostring(forcePlayer))
	local dataVersion = versionDCE and versionDCE["UTIL_Data.lua"]
	refuelLog("UTIL_Data.lua charge : version "..tostring(dataVersion))
	if Data_divers["KC-135"] and tankerType("KC-135") == 0 then	--absent si aucun KC-135 dans la campagne (CleanDataDivers)
		refuelLog("ATTENTION : le KC-135 n'a pas de tanker_type -> UTIL_Data.lua trop ancien (1.15.96 minimum)")
	end
	local ok, err = pcall(function()
		for _, sideName in ipairs({ "blue", "red" }) do
			local tankers = listTankers(sideName)
			refuelLog(sideName.." : "..#tankers.." vol(s) ravitailleur(s)")
			for _, t in ipairs(tankers) do
				refuelLog(string.format("  %s (%s, %s) en station de T+%d a T+%d s", tostring(t.groupName),
					tostring(t.type), t.kind == 1 and "perche" or "panier", math.floor(t.from), math.floor(t.to)))
			end
			if forcePlayer then planHumans(sideName, tankers) end
			if maxPack > 0 then planAI(sideName, tankers, maxPack) end
		end
	end)
	if not ok then
		refuelLog("ERREUR : "..tostring(err))
		AddLog("AirRefuel ERROR: "..tostring(err))
	end
	writeLog()
end
