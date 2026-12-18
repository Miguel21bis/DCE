--To run during mission to detect targets by EWR and launch interceptors
--Script attached to mission and executed via trigger
--Requires GCIdata.lua to be attached and run in mission in order to get access to table GCI
-------------------------------------------------------------------------------------------------------
-- Etape 1 de l'audit : les modifications sont reperees par [AUDIT-n] (n = numero du point de l'audit)
--   [AUDIT-1] fiabilite : pcall sur le cycle, gardes nil, ControlFunction qui ne s'arrete plus
--   [AUDIT-2] pistes : lancement uniquement sur piste fraiche (TRACK_FRESH), pistes expirees supprimees
--   [AUDIT-3] goodTargetType remis a true pour chaque base
--   [AUDIT-4] assignMission : groupe re-recupere dans la fonction, 4 essais, leaderObj/getDesc inutiles retires
--   [AUDIT-6] debug : io teste avant utilisation
-- Etape 2 : [RECYCLE] recyclage des intercepteurs poses (bloc "RECYCLAGE" avant GCI_Cycle_Body, marqueurs [RECYCLE])
--   delais reels des files : ready30 -> ready15 apres 3600 s, ready15 -> ready apres 1800 s, ready -> lancable apres 900 s
-- Etape 3 : [GCI-3]
--   position reelle de la base (GCIBasePos) : un porte-avions se deplace, sa position GCIdata (debut de mission) devient fausse
--   atterrissage W4 sur porte-avions : linkUnit + helipadId (airdromeId de GCIdata = unitId du navire pour un porte-avions)
--   altitudes W1/W2/W3 calees sur le relief (land.getHeight + marge) au lieu de valeurs BARO fixes
--   vol recycle apparu en l'air : W1 et W2 places devant lui sur l'axe de la cible (plus de demi-tour)
-- Etape 4 : [GCI-4]
--   le recyclage ne depend plus du fait que le groupe reste au sol : les atterrissages sont notes par evenement (S_EVENT_LAND)
--   si le groupe disparait apres atterrissage (despawn de DCE_EventsTracker : porte-avions, FARP, tout aerodrome sur Kola),
--   le vol est quand meme remis en file avec les avions poses ; lancable RECYCLE_GROUND_DELAY s apres le dernier atterrissage
--   parking : plus aucun numero de parking impose a la recreation, la base place les avions (seul le nombre de places libres est teste)
--   lancement d'un vol regroupe dans GCI_Launch (utilise aussi par la relance de test)
--   vol avec un joueur : jamais recycle
-- 13/12/2026 : commandes de waypoint construites avec string.format("%q") (noms avec apostrophe) ; traces interceptPlanDeVol en debug seulement
-------------------------------------------------------------------------------------------------------

ControlTime = 0

env.info("DCE_GCI INIT loading GCIScript")
env.info("DCE_GCI Unit.Category.AIRPLANE A: "..tostring(Unit.Category.AIRPLANE))
env.info("DCE_GCI Unit.Category.HELICOPTER B: "..tostring(Unit.Category.HELICOPTER))

--example of data structure for table GCI supplied by GCIdata.lua
--[[
GCI = {
	EWR = {
		["blue"] = {
			["EWR 1"] = true,
			["EWR 2"] = true,
		},
		["red"] = {},
	},
	Interceptor = {
		["blue"] = {
			base = {
				["base_XYZ"] = {
					ready30 = {},
					ready15 = {},
					ready15_n = 0,
					ready = {},
					ready_n = 0,
				},
			},
			assigned = {},
		},
		["red"] = {
			base = {
				["base_XYZ"] = {
					ready30 = {},
					ready15 = {},
					ready15_n = 1,
					ready = {
						[1] = {
							name = "Flight 1",
							number = 2,
							range = 150000,
							x = 123,
							y = 123,
							tot_from,
							tot_to,
							airdromeId,
							time = -900,
						},
					},
					ready_n = 1,
				},
			},
			assigned = {},
		}
	}
}
]]--

--function to return a new point offset from an initial point
--TODO ATTENTION si la fonction n arrive pas , renommer en GETHEADINGGEO
-- function GetOffsetPointIM(point, heading, distance)
-- 	return {
-- 		x = point.x + math.cos(math.rad(heading)) * distance,
-- 		y = point.y + math.sin(math.rad(heading)) * distance
-- 	}
-- end
--function to return heading between two vector2 points
function GetHeadingIM(p1, p2)

	local deltax = p2.x - p1.x
	local deltay = p2.y - p1.y
	if (deltax > 0) and (deltay == 0) then
		return 0
	elseif (deltax > 0) and (deltay > 0) then
		return math.deg(math.atan(deltay / deltax))
	elseif (deltax == 0) and (deltay > 0) then
		return 90
	elseif (deltax < 0) and (deltay > 0) then
		return 90 - math.deg(math.atan(deltax / deltay))
	elseif (deltax < 0) and (deltay == 0) then
		return 180
	elseif (deltax < 0) and (deltay < 0) then
		return 180 + math.deg(math.atan(deltay / deltax))
	elseif (deltax == 0) and (deltay < 0) then
		return 270
	elseif (deltax > 0) and (deltay < 0) then
		return 270 - math.deg(math.atan(deltax / deltay))
	else
		return 0
	end
end


local errorMsg = ""												--variable to store script status in case of error

--[AUDIT-2] age max (en secondes) d'une piste pour pouvoir lancer un intercepteur dessus (cycle EWR = 18 s, donc 60 s tolere un scan rate)
local TRACK_FRESH = 60
--[AUDIT-1] cache typeName -> category : evite un getDesc() par detection et par cycle
local typeCategoryCache = {}
--[AUDIT-1] derniere erreur loguee : evite de saturer le log si la meme erreur se repete a chaque cycle
local lastErrLogged = ""

------------------------------------------------------------------------------------------------------
-- [GCI-3] POSITION REELLE DE LA BASE
-- Un porte-avions se deplace pendant la mission : la position x/y de GCIdata (debut de mission) devient fausse.
-- Pour un navire (Airbase de categorie SHIP, trouve par le nom de la base GCI = nom de l'unite navire) on lit sa position actuelle.
-- Pour un aerodrome, ou si la lecture echoue : position de GCIdata (flight.x / flight.y), comme avant.
-- Cache remis a zero a chaque cycle GCI : une seule lecture par base et par cycle.
------------------------------------------------------------------------------------------------------
local basePosCache = {}

local function GCIBasePosBody(base_name)
	local ab = Airbase.getByName(base_name)
	if ab and ab:isExist() then
		local desc = ab:getDesc()
		if desc and desc.category == Airbase.Category.SHIP then
			local p = ab:getPoint()
			if p and p.x and p.z then
				return { x = p.x, y = p.z }, true
			end
		end
	end
	return nil, false
end

--retourne pos {x, y}, isShip
local function GCIBasePos(base_name, flight)
	local c = basePosCache[base_name]
	if not c then
		local ok, pos, isShip = pcall(GCIBasePosBody, base_name)
		if not ok then
			env.info("DCE_GCI ERREUR GCIBasePos " .. tostring(base_name) .. " : " .. tostring(pos))
			pos = nil
		end
		c = { pos = pos, isShip = (pos ~= nil) and isShip or false }
		basePosCache[base_name] = c
	end
	if c.pos then return c.pos, c.isShip end
	return { x = flight.x, y = flight.y }, false
end

------------------------------------------------------------------------------------------------------
-- [RECYCLE] RECYCLAGE DES INTERCEPTEURS QUI SE SONT POSES
-- Principe : un vol qui a decolle puis s'est pose est remis dans une file (ready, sinon ready15, sinon ready30) de SA base,
-- avec seulement les avions qui se sont poses. Il devient lancable RECYCLE_GROUND_DELAY s apres le dernier atterrissage
-- (simule ravitaillement / rearmement).
--   - si le groupe est encore la (pas de despawn) : il attend au sol, puis il est detruit au bout du delai
--   - si le groupe a disparu apres atterrissage (despawn DCE_EventsTracker) : remise en file sans destroy, meme delai
-- Le groupe est recree seulement au moment du lancement (coalition.addGroup), avec le type de depart d'origine :
--   parking / parking hot d'un aerodrome -> au sol si assez de places libres (la base choisit les places), sinon en l'air
--   piste (TakeOff)                      -> depart piste
--   porte-avion / FARP / depart en l'air -> apparition en l'air (toujours)
--
-- LOGS : chercher "DCE_GCI_RECYCLE" dans dcs.log
--   R1  = vol en l'air                          L1 = un avion du vol s'est pose (evenement)    L2 = un avion pose a redecolle
--   R2  = tous au sol, compte a rebours          R2b = a redecolle, compte a rebours annule      R2w = des avions poses, d'autres encore en vol
--   R3  = remise en file (avec ou sans destroy)  R4 = type d'apparition choisi                   R5 = groupe cree
--   R6  = groupe disparu sans atterrissage note (abattu / detruit) : vol retire
--   R0  = vol avec joueur : jamais recycle       M1 = plan d'interception pose sur le groupe      T1 = relance de test
--   R2d = avion encore en vol GCI_STRAGGLER_DELAY s apres l'atterrissage d'un autre : retire du jeu, compte comme pose
-- Pour couper ces logs : GCI_RECYCLE_LOG = false (chaque appel rlog tient sur UNE ligne ; ne pas toucher a la fonction rlog)
-- Les erreurs ("DCE_GCI_RECYCLE ERREUR" / "ABANDON") ne passent pas par rlog et restent toujours visibles.
-- Pour couper tout le recyclage : GCI_RECYCLE = false (retour au comportement de l'etape 1)
local GCI_RECYCLE = true
local GCI_RECYCLE_LOG = true

-- >>> REGLAGES DE TEST : pour tester, RECYCLE_GROUND_DELAY = 300 et GCI_RECYCLE_TEST_LAUNCH = true
-- 14/12/2026 : retour aux reglages de jeu normal (log du 14/12 : Pack 12 relance 5 min 30 apres l'atterrissage du leader)
local RECYCLE_GROUND_DELAY = 1200				--secondes entre le dernier atterrissage et la disponibilite du vol (jeu normal : 1200 = 20 min ; test : 300)
local GCI_RECYCLE_TEST_LAUNCH = false			--TEST : un vol recycle est relance des qu'il est disponible, meme sans ennemi, vers sa derniere zone d'interception
local GCI_RECYCLE_TEST_MAX = 2					--TEST : nombre max de relances de test par vol
-- <<<

-- 13/12/2026 : contournement du bug DCS "ailier qui part tout droit quand le leader s'est pose".
-- Si un avion du vol s'est pose et que d'autres sont encore en vol GCI_STRAGGLER_DELAY s apres le dernier atterrissage,
-- ces avions sont retires du jeu (destroy) et comptes comme poses : le vol entier est ensuite recycle normalement
-- (groupe detruit et remis en file, avec tous ses avions). 0 = desactive.
local GCI_STRAGGLER_DELAY = 300

-- 17/12/2026 (TEST) : un lancement GCI sur deux sans CustomIntercept, pour savoir d'ou vient l'ailier perdu.
-- lancements 1, 3, 5... : plan GCI seul (pas de CustomIntercept au W2), orbite W3 limitee a 300 s
-- lancements 2, 4, 6... : plan normal (CustomIntercept au W2)
-- false = jeu normal
local GCI_TEST_ALTERNE = false			--17/12/2026 : test termine
local gciTestCount = 0

-- 17/12/2026 (TEST) : plus de retour au bingo par DCS pour les intercepteurs (option RTB_ON_BINGO = false au W1)
-- false = jeu normal (RTB_ON_BINGO = 2 au W1)
local GCI_TEST_SANS_BINGO = true
local GCI_ORBIT_DURATION = 600				--17/12/2026 : duree de l'orbite au W3 (s), comptee a partir de l'arrivee au W3 (avant : jusqu'a +3600 s apres le lancement)

local RECYCLE_AIR_ALT = 1500					--altitude (m au-dessus du sol) de l'apparition en l'air
local RECYCLE_AIR_SPEED = 220					--vitesse (m/s) de l'apparition en l'air
local RECYCLE_AIR_DIST = 3000					--distance (m) entre la base et le point d'apparition en l'air, vers la cible

local function rlog(code, txt)
	if GCI_RECYCLE_LOG then env.info("DCE_GCI_RECYCLE " .. code .. " " .. txt) end
end

local function copyTable(t)
	if type(t) ~= "table" then return t end
	local c = {}
	for k, v in pairs(t) do c[k] = copyTable(v) end
	return c
end

--liste des noms d'une table [nom] = true, pour les logs
local function namesList(t)
	local s = ""
	for k, _ in pairs(t or {}) do
		if s ~= "" then s = s .. ", " end
		s = s .. tostring(k)
	end
	return s
end

--retrouve l'aerodrome par son airdromeId (nil si introuvable)
local function recycleFindAirbase(airdromeId)
	local list = world.getAirbases()
	for i = 1, #list do
		local ab = list[i]
		if ab and ab:getID() == airdromeId then return ab end
	end
	return nil
end

--decide du type d'apparition d'apres le point 1 de la route d'origine : retourne "ground" ou "air", et la raison
local function recycleSpawnMode(tpl, flight)
	local pts = tpl.route and tpl.route.points
	local p1 = pts and pts[1]
	if not p1 then return "air", "pas de waypoint 1 dans le template" end

	local t = p1.type
	if t ~= "TakeOffParking" and t ~= "TakeOffParkingHot" and t ~= "TakeOff" then
		return "air", "depart d'origine en l'air (" .. tostring(t) .. ")"
	end
	if p1.linkUnit or p1.helipadId then
		return "air", "depart d'origine sur porte-avion / FARP : toujours en l'air"
	end
	if not p1.airdromeId then
		return "air", "pas d'airdromeId dans le template"
	end
	if t == "TakeOff" then
		return "ground", "depart piste (pas de test de place possible)"
	end

	local ab = recycleFindAirbase(p1.airdromeId)
	if not ab then return "air", "aerodrome " .. tostring(p1.airdromeId) .. " introuvable" end
	local okP, parkings = pcall(function() return ab:getParking(true) end)
	if not okP or type(parkings) ~= "table" then return "air", "getParking en echec" end

	--[GCI-4] seul le nombre de places libres compte : aucun numero de parking n'est impose (la base place les avions)
	local nFree = 0
	for _, spot in pairs(parkings) do
		if spot.Term_Index then nFree = nFree + 1 end
	end

	local needed = 0
	for _, u in ipairs(tpl.units or {}) do
		if flight.aliveNames == nil or flight.aliveNames[u.name] then
			needed = needed + 1
		end
	end
	if nFree < needed then
		return "air", "pas assez de parkings libres (" .. tostring(nFree) .. " pour " .. tostring(needed) .. ")"
	end
	return "ground", "assez de parkings libres (" .. tostring(nFree) .. " pour " .. tostring(needed) .. "), la base choisit les places"
end

--construit la table pour coalition.addGroup a partir du template de la mission (copie : l'original n'est jamais modifie)
--origin = position actuelle de la base [GCI-3] (un porte-avions a bouge depuis le debut de mission)
local function recycleBuildData(flight, tpl, mode, bearing, origin)
	local data = copyTable(tpl)
	data.groupId = nil
	data.lateActivation = false
	data.uncontrolled = false
	data.start_time = 0

	--seulement les avions encore en vie au moment du recyclage
	local units = {}
	for _, u in ipairs(data.units or {}) do
		if flight.aliveNames == nil or flight.aliveNames[u.name] then
			u.unitId = nil
			units[#units + 1] = u
		end
	end
	if #units == 0 then return nil, "aucune unite survivante retrouvee dans le template (noms ?)" end
	data.units = units

	--les taches de la route d'origine sont retirees : le vrai plan de vol est pose par assignMission 2 s plus tard
	local pts = data.route.points
	for _, p in ipairs(pts) do
		p.task = { id = "ComboTask", params = { tasks = {} } }
	end

	if mode == "air" then
		local p1 = pts[1]
		local o = origin or { x = p1.x, y = p1.y }
		local sp = GetOffsetPoint({ x = o.x, y = o.y }, bearing, RECYCLE_AIR_DIST)
		local alt = land.getHeight({ x = sp.x, y = sp.y }) + RECYCLE_AIR_ALT
		p1.type = "Turning Point"
		p1.action = "Turning Point"
		p1.airdromeId = nil
		p1.linkUnit = nil
		p1.helipadId = nil
		p1.x = sp.x
		p1.y = sp.y
		p1.alt = alt
		p1.alt_type = "BARO"
		p1.speed = RECYCLE_AIR_SPEED
		data.x = sp.x
		data.y = sp.y
		for i, u in ipairs(units) do
			local pos = GetOffsetPoint(sp, bearing + 90, (i - 1) * 60)			--les avions en ligne, 60 m d'ecart
			u.x = pos.x
			u.y = pos.y
			u.alt = alt
			u.alt_type = "BARO"
			u.speed = RECYCLE_AIR_SPEED
			u.heading = math.rad(bearing)
			u.parking = nil
			u.parking_id = nil
		end
	else
		--[GCI-4] au sol : jamais de numero de parking impose (place peut-etre occupee en cours de mission), la base choisit
		for _, u in ipairs(units) do
			u.parking = nil
			u.parking_id = nil
		end
	end

	return data
end

--retourne ok, info, mode ("ground" / "air")
local function recycleSpawnBody(flight, bearing, origin)
	local old = Group.getByName(flight.name)
	if old and old:isExist() then return false, "un groupe de meme nom existe encore" end

	local tpl = MissGroupByName and MissGroupByName[flight.name]
	if not tpl then return false, "template absent de MissGroupByName" end
	if not flight.countryId then return false, "countryId inconnu" end

	local mode, why = recycleSpawnMode(tpl, flight)
	rlog("R4", flight.name .. " apparition=" .. mode .. " : " .. why)

	local data, err = recycleBuildData(flight, tpl, mode, bearing, origin)
	if not data then return false, err end

	coalition.addGroup(flight.countryId, flight.category or Group.Category.AIRPLANE, data)
	return true, mode .. " (" .. why .. "), " .. #data.units .. " avion(s)", mode
end

--enveloppe : une erreur ici ne doit jamais bloquer le cycle GCI
local function recycleSpawn(flight, bearing, origin)
	local ok, res, info, mode = pcall(recycleSpawnBody, flight, bearing, origin)
	if not ok then return false, "ERREUR " .. tostring(res) end
	return res, info, mode
end

--remet le vol en file d'attente sur sa base d'origine (detruit le groupe s'il existe encore)
--group / units peuvent etre nil : groupe deja supprime par le despawn apres atterrissage
--retourne true si le vol a ete remis en file (il est alors retire de side.assigned)
local function recycleFlight(side_name, side, flight_name, flight, group, units, tTrack, current_time, why)
	local base = side.base[flight.baseName]
	if not base then
		flight.noRecycle = true
		env.info("DCE_GCI_RECYCLE ERREUR " .. flight_name .. " : base d'origine inconnue (" .. tostring(flight.baseName) .. "), pas de recyclage")
		return false
	end
	if not (MissGroupByName and MissGroupByName[flight_name]) then
		flight.noRecycle = true
		env.info("DCE_GCI_RECYCLE ERREUR " .. flight_name .. " : template absent de MissGroupByName, pas de recyclage")
		return false
	end

	--survivants = avions poses (evenements, meme s'ils ont ete despawnes) + avions encore presents (forcement au sol ici)
	local alive, nAlive = {}, 0
	for uName, _ in pairs(flight.landed or {}) do
		alive[uName] = true
		nAlive = nAlive + 1
	end
	for i = 1, #(units or {}) do
		local u = units[i]
		if u and u:isExist() then
			local uName = u:getName()
			if not alive[uName] then
				alive[uName] = true
				nAlive = nAlive + 1
			end
			flight.countryId = flight.countryId or u:getCountry()
		end
	end
	if group and group:isExist() then
		flight.category = flight.category or group:getCategory()
	end
	if nAlive == 0 then
		flight.noRecycle = true
		rlog("R6", flight_name .. " aucun survivant pose : pas de recyclage")
		return false
	end
	if not flight.countryId then
		flight.noRecycle = true
		env.info("DCE_GCI_RECYCLE ERREUR " .. flight_name .. " : pays inconnu, pas de recyclage")
		return false
	end

	--nouvelle fiche de vol : copie de l'ancienne sans les champs propres au vol precedent
	local rec = {}
	for k, v in pairs(flight) do
		if k ~= "target" and k ~= "airborne" and k ~= "landedTime" and k ~= "noRecycle" and k ~= "spawnFails"
			and k ~= "landed" and k ~= "lastLandTime" and k ~= "waitLog" and k ~= "waitKey" then
			rec[k] = v
		end
	end
	rec.number = nAlive
	rec.aliveNames = alive
	rec.needSpawn = true
	if GCI_RECYCLE_TEST_LAUNCH and flight.lastTargetPos then
		rec.testPos = flight.lastTargetPos											--TEST : relance vers la derniere zone d'interception
	end

	--le vol quitte la piste cible
	if tTrack then
		tTrack.assigned = tTrack.assigned - flight.number
		if tTrack.assigned < 0 then tTrack.assigned = 0 end
	end
	side.assigned[flight_name] = nil
	local destroyed = false
	if group and group:isExist() then
		group:destroy()
		destroyed = true
	end

	--etats memorises par nom de groupe : remis a zero pour le futur groupe
	if GroupStateMemory then GroupStateMemory[flight_name] = nil end
	if SatusGroupAircraft then
		SatusGroupAircraft[flight_name] = { ["spawn"] = false, ["takeoff"] = false, ["landing"] = false, ["task"] = "", ["waypoints"] = {} }
	end

	--disponible RECYCLE_GROUND_DELAY s apres le dernier atterrissage
	local release = (flight.lastLandTime or flight.landedTime or current_time) + RECYCLE_GROUND_DELAY

	--file d'attente : ready si de la place, sinon ready15, sinon ready30
	local queue
	if #base.ready < base.ready_n then
		rec.time = release - 901									--lancable a release (ready : time + 900 < now)
		table.insert(base.ready, rec)
		queue = "ready"
	elseif #base.ready15 < base.ready15_n then
		rec.time = release											--attendra ensuite 1800 s avant de passer en ready
		table.insert(base.ready15, rec)
		queue = "ready15"
	else
		rec.time = release											--attendra ensuite 3600 s avant de passer en ready15 (si une place s'y libere)
		table.insert(base.ready30, rec)
		queue = "ready30"
	end
	local destroyTxt = "groupe deja supprime (despawn)"
	if destroyed then destroyTxt = "groupe detruit" end
	rlog("R3", flight_name .. " (" .. tostring(why) .. ") " .. destroyTxt .. ", " .. nAlive .. " avion(s) [" .. namesList(alive) .. "] remis en " .. queue .. " de " .. tostring(flight.baseName) .. ", disponible dans " .. math.max(0, math.floor(release - current_time)) .. " s")
	return true
end

--appele a chaque cycle pour chaque vol assigne dont le groupe existe
local function recycleWatch(side_name, side, flight_name, flight, group, units, tTrack, current_time)
	local nAir, nGround = 0, 0
	for i = 1, #units do
		local u = units[i]
		if u and u:isExist() then
			if u:getPlayerName() then
				flight.noRecycle = true
				rlog("R0", flight_name .. " vol avec joueur (" .. tostring(u:getPlayerName()) .. ") : jamais recycle")
				return
			end
			if u:inAir() then
				nAir = nAir + 1
			else
				nGround = nGround + 1
			end
			flight.countryId = flight.countryId or u:getCountry()
		end
	end
	flight.category = flight.category or group:getCategory()

	if nAir > 0 then
		if not flight.airborne then
			flight.airborne = true
			rlog("R1", flight_name .. " en vol (" .. nAir .. " avion(s))")
		end
		if flight.landedTime then
			flight.landedTime = nil
			rlog("R2b", flight_name .. " a redecolle, compte a rebours annule")
		end
		if flight.landed and next(flight.landed) then
			--log seulement quand la situation change (avant : la meme ligne toutes les 2 min)
			local key = nAir .. "|" .. namesList(flight.landed)
			if flight.waitKey ~= key then
				flight.waitKey = key
				rlog("R2w", flight_name .. " pose(s) : [" .. namesList(flight.landed) .. "], encore " .. nAir .. " avion(s) en vol : on attend")
			end

			--13/12/2026 : avions restes en vol trop longtemps apres l'atterrissage d'un autre : retires et comptes comme poses
			local lastLand = flight.lastLandTime or current_time
			if GCI_STRAGGLER_DELAY > 0 and lastLand + GCI_STRAGGLER_DELAY < current_time then
				for i = 1, #units do
					local u = units[i]
					if u and u:isExist() and u:inAir() then
						local uName = u:getName()
						flight.landed[uName] = true
						rlog("R2d", flight_name .. " : " .. tostring(uName) .. " encore en vol " .. math.floor(current_time - lastLand)
							.. " s apres le dernier atterrissage : retire du jeu, compte comme pose")
						u:destroy()
					end
				end
				--les avions retires comptent comme poses maintenant : le delai au sol n'est pas relance, le vol se recycle au cycle suivant
			end
		end
		return
	end

	if not flight.airborne then return end									--jamais decolle (encore au parking) : rien a recycler

	if not flight.landedTime then
		flight.landedTime = current_time
		rlog("R2", flight_name .. " tous au sol (" .. nGround .. " avion(s)), disponible " .. RECYCLE_GROUND_DELAY .. " s apres le dernier atterrissage")
		return
	end

	local lastLand = flight.lastLandTime or flight.landedTime
	if lastLand + RECYCLE_GROUND_DELAY < current_time then
		recycleFlight(side_name, side, flight_name, flight, group, units, tTrack, current_time, "delai au sol ecoule")
	end
end

------------------------------------------------------------------------------------------------------
-- [GCI-4] ATTERRISSAGES DES INTERCEPTEURS ASSIGNES (evenements)
-- Note chaque avion pose (et le retire s'il redecolle) : le recyclage s'en sert si le groupe disparait (despawn).
-- Ne regarde que les groupes presents dans GCI.Interceptor[side].assigned ; tout est sous pcall.
------------------------------------------------------------------------------------------------------
local function gciFindAssigned(gName)
	if not (GCI and GCI.Interceptor) then return nil end
	for _, side in pairs(GCI.Interceptor) do
		local f = side.assigned and side.assigned[gName]
		if f then return f end
	end
	return nil
end

local function gciOnEventBody(event)
	local u = event.initiator
	if not u then return end
	local grp = u:getGroup()
	if not grp then return end
	local gName = grp:getName()
	local flight = gciFindAssigned(gName)
	if not flight or flight.noRecycle then return end
	if u:getPlayerName() then return end

	local uName = u:getName()
	if event.id == world.event.S_EVENT_LAND then
		flight.landed = flight.landed or {}
		flight.landed[uName] = true
		flight.lastLandTime = timer.getTime()
		flight.countryId = flight.countryId or u:getCountry()
		flight.category = flight.category or grp:getCategory()
		local placeName = "?"
		if event.place and event.place.getName then placeName = tostring(event.place:getName()) end
		rlog("L1", gName .. " : " .. tostring(uName) .. " pose a " .. placeName)
	elseif flight.landed and flight.landed[uName] then
		flight.landed[uName] = nil
		rlog("L2", gName .. " : " .. tostring(uName) .. " a redecolle, retire des avions poses")
	end
end

local gciEventHandler = {}
function gciEventHandler:onEvent(event)
	if not GCI_RECYCLE or not event then return end
	if event.id ~= world.event.S_EVENT_LAND and event.id ~= world.event.S_EVENT_TAKEOFF then return end
	local ok, err = pcall(gciOnEventBody, event)
	if not ok then env.info("DCE_GCI_RECYCLE ERREUR evenement : " .. tostring(err)) end
end
world.addEventHandler(gciEventHandler)

------------------------------------------------------------------------------------------------------
-- [GCI-4] LANCEMENT D'UN VOL
-- flag pour un vol d'origine, creation du groupe pour un vol recycle, puis plan d'interception 2 s plus tard.
-- target = piste de Target_tracks (ou fausse piste de test) ; retourne true si le vol est lance (passe en assigned)
------------------------------------------------------------------------------------------------------
local function GCI_Launch(friendSideName, base_name, base, flight_n, flightInter, target_name, target, current_time)
	local selectInterName = flightInter.name
	local tgtPoint = { x = target.pointVec3.x, y = target.pointVec3.z }

	--[AUDIT-1] flag absent de la structure documentee : on log au lieu de planter (le vol est alors suppose deja actif)
	if flightInter.needSpawn then
		--[RECYCLE] vol recycle : pas de flag, le groupe est cree plus bas (apres le calcul du cap)
	elseif flightInter.flag then
		trigger.action.setUserFlag(flightInter.flag, true)						--set flag true to launch interceptor
	else
		env.info("DCE_GCI ERROR : pas de flag pour " .. tostring(selectInterName))
	end

	local groupObj = Group.getByName(selectInterName)
	if groupObj and not groupObj:isExist() then
		return false
	end

	--[GCI-3] position actuelle de la base (porte-avions : position du navire maintenant, pas celle du debut de mission)
	local basePos, baseIsShip = GCIBasePos(base_name, flightInter)
	local bearing = math.floor(GetHeading(basePos, tgtPoint))
	target.bearing = bearing

	local spawnedInAir = false														--[GCI-3] vol recycle apparu en l'air : W1/W2 places devant lui
	if flightInter.needSpawn then													--[RECYCLE] vol recycle : le groupe n'existe plus, on le cree maintenant
		local okSpawn, infoSpawn, modeSpawn = recycleSpawn(flightInter, bearing, basePos)
		if okSpawn then
			flightInter.needSpawn = false
			spawnedInAir = (modeSpawn == "air")
			rlog("R5", selectInterName .. " groupe cree : " .. tostring(infoSpawn))
		else
			flightInter.spawnFails = (flightInter.spawnFails or 0) + 1
			env.info("DCE_GCI_RECYCLE ERREUR creation " .. selectInterName .. " (essai " .. flightInter.spawnFails .. ") : " .. tostring(infoSpawn))
			if flightInter.spawnFails >= 3 then
				table.remove(base.ready, flight_n)
				env.info("DCE_GCI_RECYCLE ABANDON " .. selectInterName .. " : 3 echecs de creation, vol retire de la file")
			end
			return false
		end
	end

	-- local speed = 340 --mach 0.95 au sol
	local speed = 300
	local bearingWing = 90

	--[GCI-3] W1 et W2 : altitudes calees sur le relief ; vol apparu en l'air : points devant lui sur l'axe de la cible (sinon demi-tour)
	local point_0, pointB, alt_0, alt_B
	if spawnedInAir then
		point_0 = GetOffsetPoint(basePos, bearing, RECYCLE_AIR_DIST + 2000)
		pointB = GetOffsetPoint(basePos, bearing, RECYCLE_AIR_DIST + 4000)
		alt_0 = land.getHeight({ x = point_0.x, y = point_0.y }) + RECYCLE_AIR_ALT
		alt_B = land.getHeight({ x = pointB.x, y = pointB.y }) + RECYCLE_AIR_ALT
	else
		point_0 = GetOffsetPoint(basePos, bearingWing, 1500)
		pointB = GetOffsetPoint(basePos, bearing, 2000)
		alt_0 = land.getHeight({ x = point_0.x, y = point_0.y }) + 500
		alt_B = land.getHeight({ x = pointB.x, y = pointB.y }) + 1000
	end

	--[AUDIT-4] compteur d'essais : le groupe est re-recupere DANS la fonction (avant : groupObj capture avant le delai, donc nil si le groupe n'existait pas encore)
	local assignAttempts = 0
	local function assignMission()										--function to set interception mission (to be executed with 2 seconds delay, in order for the group to activate first)

		assignAttempts = assignAttempts + 1
		local groupObj = Group.getByName(selectInterName)
		if not (groupObj and groupObj:isExist()) then
			if assignAttempts < 4 then
				return timer.getTime() + 2									--[AUDIT-4] on retente dans 2 s (le groupe peut etre en cours d'activation)
			end
			env.info("DCE_Gci ASSIGN ABANDON : groupe absent apres " .. tostring(assignAttempts) .. " essais : " .. tostring(selectInterName))
			return
		end

		local ctr = groupObj:getController()			--get controller of interceptor group

		local distBaseTarget = GetDistance2D(basePos, tgtPoint)

		env.info("DCE_Gci D distBaseTarget: " .. tostring(distBaseTarget))

		-- local pointC = GetOffsetPoint( tgtPoint, bearing, distBaseTarget * 2/3)
		local pointC = GetOffsetPoint( tgtPoint, bearing, distBaseTarget)
		local alt_C = land.getHeight({ x = pointC.x, y = pointC.y }) + 1000				--[GCI-3] cale sur le relief

		--17/12/2026 (TEST) : un lancement sur deux sans CustomIntercept
		local testSansCint = false
		if GCI_TEST_ALTERNE then
			gciTestCount = gciTestCount + 1
			testSansCint = (gciTestCount % 2 == 1)
		end
		local cintCommand
		if testSansCint then
			cintCommand = string.format("env.info(%q)", "DCE_GCI_TEST " .. tostring(selectInterName) .. " : W2 atteint, sans CustomIntercept")
		else
			cintCommand = string.format(
				"CustomIntercept(%q, %q, %q, %s, %s, %s)", -- %q : noms avec apostrophe acceptes
				tostring(target_name),
				tostring(selectInterName),
				tostring(friendSideName),
				tostring(speed or 0),
				tostring(pointC.x or 0),
				tostring(pointC.y or 0)
			)
		end

		local planDeVol = {													--define mission for interceptor group
			id = 'Mission',
			params = {
				route = {
					["points"] = {
						{
							["alt"] = alt_0,
							["action"] = "Turning Point",
							["type"] = "Turning Point",
							["alt_type"] = "BARO",
							["name"] = "intercept new wpt 1",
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
											["number"] = 1,
											["auto"] = false,
											["id"] = "WrappedAction",
											["name"] = "partie GCIscript",
											["enabled"] = true,
											["params"] =
											{
												["action"] =
												{
													["id"] = "Script",
													["params"] =
													{
														["command"] = string.format("if campL and campL.debug then env.info(%q) end", "DCE_interceptPlanDeVol W1 A " .. tostring(selectInterName)), -- %q + debug seulement
													},
												},
											},
										},
										[2] =
										{
											["number"] = 2,
											["enabled"] = true,
											["auto"] = false,
											["id"] = "WrappedAction",
											["name"] = "force la PC after burner (interception)",
											["params"] =
											{
												["action"] =
												{
													["id"] = "Option",
													["params"] =
													{
														["value"] = false,
														["name"] = 16,
													},
												},
											},
										},
										[3] = {
											["number"] = 4,
											["auto"] = false,
											["id"] = "WrappedAction",
											["name"] = "BINGO RTB: ignorer le ravito Vol WPT1",
											["enabled"] = true,
											["params"] =
											{
												["action"] =
												{
													["id"] = "Option",
													["params"] =
													{
														["value"] = (not GCI_TEST_SANS_BINGO) and 2 or false,	--17/12/2026 (TEST) : false = pas de RTB au bingo
														["name"] = 6,
													},
												},
											},
										},
									},
								},
							},
							["ETA"] = current_time ,
							["ETA_locked"] = true,
							["y"] = point_0.y,
							["x"] = point_0.x,
							["formation_template"] = "",
							["speed_locked"] = true,
						}, -- end of [1]

						{
							["alt"] = alt_B,
							["type"] = "Turning Point",
							["action"] = "Turning Point",
							["alt_type"] = "BARO",
							["formation_template"] = "",
							["ETA"] = tonumber((3000 / speed) + current_time) ,
							["y"] = pointB.y,
							["x"] = pointB.x,
							["speed"] = tonumber(speed),
							["speed_locked"] = true,
							["ETA_locked"] = false,
							["task"] = {
								["id"] = "ComboTask",
								["params"] = {
									["tasks"] = {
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
														["command"] = string.format("if campL and campL.debug then env.info(%q) end", "DCE_interceptPlanDeVol W2 A " .. tostring(selectInterName)), -- %q + debug seulement
													},
												},
											},
										},

										[2] =
										{
											["enabled"] = true,
											["auto"] = false,
											["id"] = "WrappedAction",
											["number"] = 2,
											["params"] = {
												["action"] = {
													["id"] = "Script",
													["params"] = {
														["command"] = cintCommand,		--17/12/2026 : CustomIntercept, ou log seul en mode test
													},
												},
											},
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
														["command"] = string.format("if campL and campL.debug then env.info(%q) end", "DCE_interceptPlanDeVol W2 C " .. tostring(selectInterName)), -- %q + debug seulement
													},
												},
											},
										},

									},
								},
							},
						},

						{
							["alt"] = alt_C,
							["type"] = "Turning Point",
							["action"] = "Turning Point",
							["alt_type"] = "BARO",
							["formation_template"] = "",
							["ETA"] = current_time + 3000,
							["y"] = pointC.y,
							["x"] = pointC.x,
							["speed"] = tonumber(speed),
							["ETA_locked"] = false,
							["task"] = {
								["id"] = "ComboTask",
								["params"] = {
									["tasks"] = {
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
														["command"] = string.format("if campL and campL.debug then env.info(%q) end", "DCE_interceptPlanDeVol W3 D " .. tostring(selectInterName)), -- %q + debug seulement

													},
												},
											},
										},
										[2] =
										{
											["enabled"] = true,
											["key"] = "CAP",
											["id"] = "EngageTargets",
											["number"] = 2,
											["auto"] = true,
											["params"] =
											{
												["targetTypes"] =
												{
													[1] = "Air",
												}, -- end of ["targetTypes"]
												["priority"] = 0,
											}, -- end of ["params"]
											["maxDistEnabled"] = true,
											["maxDist"] = 150000,
										}, -- end of [1]

										[3] = {
											["number"] = 3,
											["auto"] = false,
											["id"] = "ControlledTask",
											["enabled"] = true,
											["params"] = {
												["task"] = {
													["id"] = "Orbit",
													["params"] = {
														["altitude"] = 6000,
														["pattern"] = "Circle",
														["speed"] = 200,
													},
												},
												["stopCondition"] = {
													["duration"] = testSansCint and 300 or GCI_ORBIT_DURATION,	--17/12/2026 : duree comptee a partir du debut de l'orbite
												}
											}
										},
									},
								},
							},
							["speed_locked"] = true,
						},
						{
							["alt"] = 2000,
							["type"] = "Land",
							["action"] = "Landing",
							["airdromeId"] = flightInter.airdromeId,
							["alt_type"] = "BARO",
							["formation_template"] = "",
							["ETA"] = current_time + 3600,
							["y"] = basePos.y,
							["x"] = basePos.x,
							["speed"] = tonumber(speed),
							["ETA_locked"] = false,
							["task"] = {
								["id"] = "ComboTask",
								["params"] = {
									["tasks"] = {
									},
								},
							},
							["speed_locked"] = true,
						},
					},
				}
			}
		}

		--[GCI-3] retour sur porte-avions : un navire se designe par linkUnit/helipadId (= unitId du navire, stocke dans airdromeId par GCIdata), pas par airdromeId
		if baseIsShip then
			local pts = planDeVol.params.route.points
			local landPt = pts[#pts]
			landPt.airdromeId = nil
			landPt.linkUnit = flightInter.airdromeId
			landPt.helipadId = flightInter.airdromeId
		end

		Controller.setTask(ctr, planDeVol)															--activate task with mission for interceptor group
		rlog("M1", selectInterName .. " plan d'interception pose (essai " .. assignAttempts .. ", cible " .. tostring(target_name) .. ", cap " .. tostring(bearing) .. ")")
		if GCI_TEST_ALTERNE then
			env.info("DCE_GCI_TEST " .. tostring(selectInterName) .. " lancement " .. gciTestCount .. " : " .. (testSansCint and "SANS CustomIntercept (plan GCI seul, orbite 300 s)" or "AVEC CustomIntercept (RTB immediat si CINT_TEST_RTB_IMMEDIAT)"))
		end

		if campL and campL.debug and io then															--[AUDIT-6] io teste avant utilisation
			--export custom mission log
			local logStr = "ComboTask = " .. TableSerialization(planDeVol, 0)
			local FlightNameClean = selectInterName:gsub('[%p%c%s]', '_')
			local logFile = io.open(PathDCE.."Debug\\"..FlightNameClean.."_".. "INTERCEPTOR".."_"..tostring(current_time)..".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				env.info("DCE_INTERCEPTOR: Failed to open log file for writing.")
			end
		end

	end

	timer.scheduleFunction(assignMission, nil, timer.getTime() + 2)													--set intercept mission with 2 seconds delay

	errorMsg = "Assign interceptors; Target: " .. tostring(target_name) .. "; Selected Flight: " .. selectInterName .. "; Update GCI Table."				--Error message in case follow on code fails

	--move flight from ready to assigned status
	GCI.Interceptor[friendSideName].assigned[selectInterName] = flightInter
	table.remove(base.ready, flight_n)
	flightInter.target = target_name																				--store target name
	flightInter.baseName = base_name																				--[RECYCLE] base d'origine, pour remettre le vol en file apres atterrissage
	flightInter.lastTargetPos = tgtPoint																			--[GCI-4] derniere zone d'interception (relance de test)
	target.assigned = target.assigned + flightInter.number															--mark target as assigned for interception

	if campL and campL.debug and io then																			--[AUDIT-6] io teste avant utilisation
		--export custom mission log
		local logStr = "GCI = " .. TableSerialization(GCI, 0)
		local logFile = io.open(PathDCE.."Debug\\GCI".."_".. "TABLE".."_"..tostring(current_time)..".lua", "w")
		if logFile then
			logFile:write(logStr)
			logFile:close()
		else
			env.info("DCE_GCI TABLE: Failed to open log file for writing.")
		end
	end

	return true
end

-- --target tracks
-- Target_tracks = {
-- 	["blue"] = {},
-- 	["red"] = {}
-- }

--[AUDIT-1] ex-GCI_Cycle : le travail est identique, il est maintenant appele via pcall par GCI_Cycle() plus bas
local function GCI_Cycle_Body()

	local current_time = timer.getTime()

	basePosCache = {}																--[GCI-3] positions des bases relues a chaque cycle

	--[AUDIT-1] sans ces tables le cycle ne peut rien faire : erreur visible (log + message de ControlFunction) plutot qu'un crash obscur
	if not GCI or not GCI.EWR or not GCI.Interceptor or not Target_tracks then
		errorMsg = "GCI / GCI.EWR / GCI.Interceptor / Target_tracks absent (GCIdata.lua charge ?)"
		error(errorMsg)
	end

	--remove old targets from target_tracks
	errorMsg = "Remove old tracks."											--Error message in case follow on code fails
	for track_side, side in pairs(Target_tracks) do								--iterate through sides in target tracks table
		for target_name, target in pairs(side) do								--iterate through targets
			errorMsg = "Remove old tracks: " .. target_name .. " no time stamp."				--Error message in case follow on code fails
			if target.time + 300 < current_time then								--if target was not detected for more than 5 minutes
				side[target_name] = nil											--[AUDIT-2] la piste est supprimee (avant : number=0 / assigned=0 mais la piste restait en memoire pour toute la mission)
			end
		end
	end

	--update assigned interceptors table
	errorMsg = "Update interceptor table."									--Error message in case follow on code fails
	for side_name, side in pairs(GCI.Interceptor) do							--iterate through sides in Interceptor table
		for base_name, base in pairs(side.base) do									--iterate through bases in Interceptor table
			--move ready 15 flights to ready
			while #base.ready < base.ready_n and base.ready15[1] and base.ready15[1].time + 1800 < current_time do		--moins de vols en ready que prevu ET un vol en ready15 depuis plus de 1800 s (30 min) ; time = moment d'entree dans ready15
				base.ready15[1].time = current_time										--time remis a zero : le vol devra encore attendre 900 s (15 min) en ready avant d'etre lancable
				table.insert(base.ready, base.ready15[1])										--move ready15 flight to ready
				table.remove(base.ready15, 1)													--move ready15 flight to ready
			end

			--move ready 30 flights to ready 15
			while #base.ready15 < base.ready15_n and base.ready30[1] and base.ready30[1].time + 3600 < current_time do							--moins de vols en ready15 que prevu ET un vol en ready30 depuis plus de 3600 s (60 min)
				base.ready30[1].time = current_time										--time remis a zero : le vol devra ensuite attendre 1800 s (30 min) en ready15 avant de passer en ready
				table.insert(base.ready15, base.ready30[1])										--move ready30 flight to ready15
				table.remove(base.ready30, 1)													--move ready30 flight to ready15
			end
		end

		for flight_name, flight in pairs(side.assigned) do										--iterate through assigned interceptors
			errorMsg = "Update interceptor table: "	.. 	flight_name								--Error message in case follow on code fails
			local tTrack = Target_tracks[side_name] and Target_tracks[side_name][flight.target]	--[AUDIT-1] la piste peut ne plus exister (supprimee apres 5 min sans detection)
			local group = Group.getByName(flight_name)											--get group of flight
			local units = group and group:isExist() and group:getUnits() or nil
			if units and #units > 0 then														--[AUDIT-1] isExist ajoute ; [GCI-4] groupe vide = groupe disparu
				local difference = #units - flight.number										--number of of interceptors that died since last cylce
				if tTrack then
					tTrack.assigned = tTrack.assigned + difference								--remove dead interceptors from assigned number of target track
				end
				flight.number = #units															--store new number of interceptors
				if GCI_RECYCLE and not flight.noRecycle then										--[RECYCLE] surveille l'atterrissage, recycle le vol apres le delai au sol
					local okR, errR = pcall(recycleWatch, side_name, side, flight_name, flight, group, units, tTrack, current_time)
					if not okR then
						flight.noRecycle = true
						env.info("DCE_GCI_RECYCLE ERREUR recycleWatch " .. tostring(flight_name) .. " : " .. tostring(errR))
					end
				end
			else																			--group doesnt exist
				--[GCI-4] groupe disparu : s'il s'etait pose (despawn apres atterrissage), le vol est quand meme recycle
				local recycled = false
				if GCI_RECYCLE and not flight.noRecycle then
					if flight.landed and next(flight.landed) then
						local okR, resR = pcall(recycleFlight, side_name, side, flight_name, flight, nil, nil, tTrack, current_time, "groupe disparu apres atterrissage")
						if okR then
							recycled = resR
						else
							env.info("DCE_GCI_RECYCLE ERREUR recycleFlight " .. tostring(flight_name) .. " : " .. tostring(resR))
						end
					else
						rlog("R6", flight_name .. " groupe disparu sans atterrissage note (abattu / detruit) : vol retire")
					end
				end
				if not recycled then
					if tTrack then
						tTrack.assigned = tTrack.assigned - flight.number						--remove dead interceptors from assigned number of target track
					end
					side.assigned[flight_name] = nil											--remove flight from Interceptors table
				end
			end
			if tTrack and tTrack.assigned < 0 then												--make sure that assigned number of target track is not negative (lost track resets number to 0 and dead interceptor can further subtract form that)
				tTrack.assigned = 0
			end
		end
	end

	--EWR target detection
	errorMsg = "EWR target detection."											--Error message in case follow on code fails
	for ewr_side, ewr_table in pairs(GCI.EWR) do									--iterate through sides in EWR table
		Target_tracks[ewr_side] = Target_tracks[ewr_side] or {}							--[AUDIT-1] cote absent de Target_tracks : on le cree plutot que de planter
		for ewr_name, bool in pairs(ewr_table) do									--iterate through EWR radars
			errorMsg = "EWR target detection: "	.. ewr_name								--Error message in case follow on code fails
			local unit = Unit.getByName(ewr_name)										--get EWR unit
			if unit and unit:isExist() then												--if unit exists
				local ewrGroup = unit:getGroup()												--[AUDIT-1] gardes nil
				local ctr = ewrGroup and ewrGroup:getController()								--get unit controller
				local targets = ctr and ctr:getDetectedTargets() or {}							--get detected targets of this EWR
				local track_update = {}														--local table to store which group tracks were already updated (to prevent multiple detected targets from the same group to update same track)
				for t = 1, #targets do														--iterate through detected targets
					--le radar peut aussi detecter les missiles, il faut donc prouver que c'est une unité avant toute chose
					local obj = targets[t].object
					if obj and obj:isExist() and Object.getCategory(obj) == Object.Category.UNIT then	--[AUDIT-1] isExist avant tout appel

						--[AUDIT-1] categorie via cache par typeName (un seul getDesc() par type d'appareil pour toute la mission)
						local targetTypeName = obj:getTypeName()
						local targetCat = targetTypeName and typeCategoryCache[targetTypeName]
						if targetTypeName and targetCat == nil then
							local targetDesc = obj:getDesc()
							targetCat = targetDesc and targetDesc.category or false
							typeCategoryCache[targetTypeName] = targetCat
						end

						if targetCat and obj:inAir() and (targetCat == Unit.Category.AIRPLANE or targetCat == Unit.Category.HELICOPTER) then
							local targetGpObject = obj:getGroup()
							if targetGpObject then														--[AUDIT-1] garde nil
								local target_name = targetGpObject:getName()			--get target group name

								if track_update[target_name] == nil then							--the target track for this group has not yet been updated
									track_update[target_name] = true								--the target track for this group is updated
									local target_number = targetGpObject:getSize()					--[AUDIT-1] get target group size (getSize evite de construire la table getUnits)
									local target_pointVec3 = obj:getPoint()						--get target point
									local leaderObj = targetGpObject:getUnit(1)						--[AUDIT-1] le leader peut etre mort : on retombe sur le type de l'unite detectee
									local target_typeName = (leaderObj and leaderObj:isExist() and leaderObj:getTypeName()) or targetTypeName
									errorMsg = "EWR target detection: " .. ewr_name	.. "; Target: " .. target_name 	--Error message in case follow on code fails

									if Target_tracks[ewr_side][target_name] then					--existing track
										if Target_tracks[ewr_side][target_name].time > current_time - 30 then	--last detection was within 30 seconds
											Target_tracks[ewr_side][target_name].history = Target_tracks[ewr_side][target_name].history + 1		--increase detection history by one
										else													--last detection is older than 30 seconds
											Target_tracks[ewr_side][target_name].history = 0					--reset detection history to 0
										end
										Target_tracks[ewr_side][target_name].number = target_number
										Target_tracks[ewr_side][target_name].time = current_time
										Target_tracks[ewr_side][target_name].pointVec3 = target_pointVec3
										Target_tracks[ewr_side][target_name].category = targetCat
										-- target_tracks[ewr_side][target_name].target_Type = targetDesc.typeName
									else															--new track
										Target_tracks[ewr_side][target_name] = {
											number = target_number,								--number of aircraft in traget group
											time = current_time,									--time of current detection
											pointVec3 = target_pointVec3, --position of this target group
											typeName = target_typeName,
											history = 0,											--number of detections in sequence
											assigned = 0,											--number of interceptors assigned to this target group
											category = targetCat,
											-- target_Type = targetDesc.typeName,
										}

									end
								end
							end
						end
					end
				end
			end
		end
	end

	--assign interceptors to targets
	errorMsg = "Assign interceptors."											--Error message in case follow on code fails
	for friendSideName, targetData in pairs(Target_tracks) do									--iterate throug sides in target_tracks table
		for target_name, target in pairs(targetData) do									--iterate through targets
			errorMsg = "Assign interceptors; Target: " .. target_name								--Error message in case follow on code fails

			if target.history > 0 then															--target was detected at least two times in sequence
				--ne declenche les intercepteur que si les ENI franchissent la frontiere
				-- ou si le target est entre chez nous et chez eux (zone tampon ou eau international)
				local ourSideOfBorder = false
				local enemySideOfBorder = false
				local authorizedInter = true

				--TODO prevoir une exeception pour intercepter au dela de la frontiere
				-- local authorizedInter = false

				-- if campL.boundary and campL.boundary[friendSideName] and campL.boundary[friendSideName] ~= nil then

				-- 	ourSideOfBorder =  CheckPointInPoly_XY_3({x=target.pointVec3.x,y=target.pointVec3.z}, campL.boundary[friendSideName])
				-- 	enemySideOfBorder =  CheckPointInPoly_XY_3({x=target.pointVec3.x,y=target.pointVec3.z}, campL.boundary[DCS_ENI_Side[friendSideName]])

				-- 	if ourSideOfBorder then
				-- 		authorizedInter = true
				-- 	elseif not ourSideOfBorder and not enemySideOfBorder then
				-- 		authorizedInter = true
				-- 	else

				-- 	end
				-- else
				-- 	authorizedInter = true
				-- end

				--[AUDIT-2] piste fraiche exigee (avant : une piste de 5 min, voire une cible deja morte, pouvait declencher un decollage) ; [AUDIT-1] cote absent de GCI.Interceptor tolere
				if authorizedInter and target.assigned < target.number and target.time > current_time - TRACK_FRESH and GCI.Interceptor[friendSideName] then		--if target has less interceptors assigned than it has aircraft in group
					--find all flights in range to intercept target
					local eligible_flights = {}												--table of flights eligible for interception of this target
					for base_name, base in pairs(GCI.Interceptor[friendSideName].base) do				--iterate through bases in GCI table
						local goodTargetType = true												--[AUDIT-3] remis a true pour CHAQUE base (avant : declare hors boucle, valeur heritee de la base precedente)
						if base.targetPlane then
							goodTargetType = false
							for tPlaneN, tPlane in pairs(base.targetPlane) do
								if tPlane == target.typeName then
									goodTargetType = true
									break
								end
							end
						end

						if goodTargetType then
							for flight_n, flight in pairs(base.ready) do								--iterate through ready interceptor flights
								if flight.time + 900 < current_time then								--vol en ready depuis plus de 900 s (15 min) : lancable (time = -900 pour un vol qui demarre en ready au debut de la mission ; vol recycle : voir recycleFlight)
									errorMsg = "Assign interceptors; Target: " .. target_name .. "; Interceptor: " .. flight.name						--Error message in case follow on code fails

									local fBasePos = GCIBasePos(base_name, flight)						--[GCI-3] position actuelle de la base (porte-avions)
									local distance = GetDistance(fBasePos, { x = target.pointVec3.x, y = target.pointVec3.z })
									if distance < flight.range then									--target is in interception range
										eligible_flights[flight.name] = distance					--store flight name and interception distance in table
									end
								end
							end
						end


					end

					--select the flight closest to target for interception
					local selectInterName														--currently selected flight for interception
					local selected_distance = 9999999												--interception distance of currently selected flight
					for flight_name, distance in pairs(eligible_flights) do							--iterate through eligible flights
						if distance < selected_distance then										--if distance of current flight is lower than of currently selected flight
							selectInterName = flight_name											--select this flight instead
							selected_distance = distance											--make this the new distance
						end
					end

					--assign selected flight to target
					errorMsg = "Assign interceptors; Target: " .. target_name .. "; Select Flight."					--Error message in case follow on code fails

					if selectInterName then
						local found = false
						for base_name, base in pairs(GCI.Interceptor[friendSideName].base) do				--iterate through bases in GCI table
							for flight_n, flightInter in pairs(base.ready) do								--iterate through ready interceptor flights
								if flightInter.name == selectInterName then									--find selected interceptor flight in ready table
									errorMsg = "Assign interceptors; Target: " .. target_name .. "; Selected Flight: " .. selectInterName				--Error message in case follow on code fails
									GCI_Launch(friendSideName, base_name, base, flight_n, flightInter, target_name, target, current_time)
									found = true
									break
								end
							end
							if found then
								break
							end
						end
					end
				end
			end
		end
	end

	--[GCI-4] TEST : un vol recycle disponible est relance vers sa derniere zone d'interception, meme sans ennemi
	if GCI_RECYCLE and GCI_RECYCLE_TEST_LAUNCH then
		errorMsg = "Test launch."
		for side_name, side in pairs(GCI.Interceptor) do
			for base_name, base in pairs(side.base) do
				for flight_n, flight in ipairs(base.ready) do
					if flight.needSpawn and flight.testPos and flight.time + 900 < current_time and (flight.testCount or 0) < GCI_RECYCLE_TEST_MAX then
						flight.testCount = (flight.testCount or 0) + 1
						rlog("T1", flight.name .. " relance de test n" .. flight.testCount .. "/" .. GCI_RECYCLE_TEST_MAX .. " vers x=" .. math.floor(flight.testPos.x) .. " y=" .. math.floor(flight.testPos.y))
						local fakeTrack = { pointVec3 = { x = flight.testPos.x, y = 0, z = flight.testPos.y }, assigned = 0, number = flight.number }
						GCI_Launch(side_name, base_name, base, flight_n, flight, "TEST_RECYCLE", fakeTrack, current_time)
						break																	--une seule relance par base et par cycle (GCI_Launch retire le vol de la file)
					end
				end
			end
		end
	end

end

--[AUDIT-1] enveloppe du cycle : pcall sur la fonction nommee (pas de closure creee a chaque tour, 1 appel par cycle de 18 s = cout negligeable)
--le cycle se re-arme TOUJOURS : une erreur fait sauter un seul cycle au lieu d'arreter le GCI pour toute la mission
local function GCI_Cycle()

	local ok, err = pcall(GCI_Cycle_Body)

	if ok then
		lastErrLogged = ""
		ControlTime = timer.getTime()										--update ControlTime to tell ControlFunction() that cylce is still running
	else
		local msg = "DCE_GCI_Cycle ERROR: " .. tostring(errorMsg) .. " | " .. tostring(err)
		if msg ~= lastErrLogged then										--meme erreur qui se repete : un seul log
			lastErrLogged = msg
			env.info(msg)
		end
	end

	return timer.getTime() + 18											--repeat GCI cycle every 18 seconds (revolution time of 1L13 EWR radar)
end
timer.scheduleFunction(GCI_Cycle, nil, timer.getTime() + 1)										--start GCI cylce


--Control function to report when GCI_Cylce() stopped working
--[AUDIT-1] ne s'arrete plus apres avoir signale : le message n'est affiche qu'une fois par episode d'erreur, et la surveillance continue
local gciErrorShown = false
local function ControlFunction()
	if ControlTime + 30 < timer.getTime() then										--if ControlTime was not updated since 30 seconds
		if not gciErrorShown then
			gciErrorShown = true
			trigger.action.outText("GCI_Cycle() Error: " .. errorMsg, 60)						--print error
			env.info("DCE_GCI_Cycle() Error: " .. errorMsg)
		end
	else
		gciErrorShown = false
	end
	return timer.getTime() + 15
end
timer.scheduleFunction(ControlFunction, nil, timer.getTime() + 2)

env.info("DCE_GCI END OF LOADING GCIScript")
