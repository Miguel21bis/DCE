--To run during mission to track destroyed static objects and trigger debriefing actions on mission end
--Script attached to mission and executed via trigger
--Requires DCS os and io functions sanitizer to be deactivated
-------------------------------------------------------------------------------------------------------

Info_event_C = {}

for eventName, eventId in pairs(world.event) do
	if not Info_event_C[eventId] then
		Info_event_C[eventId] = eventName
	end
end

Info_event_B = {}

-------------------------------------------------
-- GLOBAL TABLE
-------------------------------------------------
EjectedPaths = {}
ParachuteTracker = {}

-------------------------------------------------
-- LOCAL
-------------------------------------------------
local active = {}
local nextId = 0

-- Local cache
local tracked = {}

local hit1sQueue = {}
local hit1sQueueTimerId = nil
local refuelStartByUnit = {}					--table used to store the start time of refueling for each unit
local refuelNotifyByUnit = {}				--table used to store the notification time for refueling for each unit
local tankerToPlane = {}		--table to store refueling units
local survey_EVENT_BDA = false	--

local trackedBombs = {}

-- Paramètres globaux pour le flood BDA
local bdaTimestamps = {}
local BDA_WINDOW = 0.4      -- fenêtre de temps en secondes
local BDA_THRESHOLD = 15    -- nombre d'événements BDA tolérés dans cette fenêtre

for eventName, eventId in pairs(world.event) do
	table.insert(Info_event_B, eventId, eventName)
end

local scenLog = {}
local eventIdTotal = {}
local tabEjection = {}
local despawn = {}
local eventHandlerDCE = {}
local refuelProgressTimerId = nil
-- EventHandler robuste pour détecter uniquement les bombes larguées


local function WarningText()
	local text = "WARNING:\n"
	text = text .. "sanitizeModule('os') in MissionScripting.lua has not been disabled. Mission results will not be accounted and campaign will not progress."
	text = text .. "\n\nMissionScripting.lua gets automatically restored to default state after every DCS update and has to be manually adjusted each time. Modification at your own risk."
	trigger.action.outText(text, 600)
end
local ErrorMessage = timer.scheduleFunction(WarningText, {}, timer.getTime() + 1)	--schedule output of warning text
local check = os.time()							--run random os function. If os functions are sanitized this will fail and stop the script
timer.removeFunction(ErrorMessage)							--if the script continues to here, os functions work and the sdchedzled warning message is removed

-------------------------------------------------
-- POSITION DES AVIONS / HELICOS PERDUS (crash, kill, dead, unit lost)
-------------------------------------------------
-- Probleme : sur DEAD / UNIT_LOST / KILL le moteur DCS peut avoir deja supprime
-- l'objet avant d'appeler le script. Toute methode (getPoint, getName...) leve alors
-- "Unit doesn't exist" (ou l'initiator est nil). Le champ .id_ reste lisible (simple
-- champ de table, deja utilise dans DCE_Background.lua).
-- Solution en 3 temps :
--   1) lecture protegee par pcall (SafeGet / SafePoint), jamais de plantage ;
--   2) a la naissance (BIRTH) on note quels objets sont des avions/helicos (cle .id_) ;
--   3) a chaque HIT sur l'un d'eux on memorise sa derniere position connue,
--      reutilisee si l'objet n'a plus de position au moment de sa perte.
-- Positions stockees au format DCE : x = vec3.x, y = vec3.z, z = vec3.y (altitude MSL).
-- Resultat : les entrees "crash", "kill", "dead", "unit lost" d'un avion/helico
-- recoivent x, y, z + posSource ("event" | "last_known" | "none") dans MissionEventsLog.lua.
-- Les lignes "DCE_AirLoss" dans dcs.log permettent de verifier ce que DCS fournit reellement.

local airById = {}	-- [id_] = { name, t, x, y, z, tPos, lostAt }

local function readField(o, k)
	return o[k]
end

-- appelle obj:method() sans jamais planter (nil si l'objet n'existe plus)
local function SafeGet(obj, method)
	if not obj then return nil end
	local okF, f = pcall(readField, obj, method)
	if not okF or not f then return nil end
	local ok, res = pcall(f, obj)
	if ok then return res end
	return nil
end

local function readIdField(o)
	return o.id_
end

-- identifiant interne de l'objet (champ id_), lisible meme si l'objet est supprime
local function SafeIdField(obj)
	if not obj then return nil end
	local ok, id = pcall(readIdField, obj)
	if ok then return id end
	return nil
end

-- vec3 DCS ou nil (un point 0,0,0 est considere comme invalide)
local function SafePoint(obj)
	local p = SafeGet(obj, "getPoint")
	if p and p.x and p.y and p.z and not (p.x == 0 and p.y == 0 and p.z == 0) then
		return p
	end
	return nil
end

local function IsAirCategory(cat)
	return cat == Unit.Category.AIRPLANE or cat == Unit.Category.HELICOPTER
end

-- BIRTH : note les avions/helicos vivants (cache par getID, sinon getDesc une seule fois)
local function RegisterAir(obj, objCat, getIdValue)
	if objCat ~= Object.Category.UNIT then return end
	local id = SafeIdField(obj)
	if not id or airById[id] then return end

	local cat
	local entry = Cache_UnitCategoryByGetID and getIdValue and Cache_UnitCategoryByGetID[getIdValue]
	if entry then cat = entry.category end
	if cat == nil then
		local desc = SafeGet(obj, "getDesc")
		cat = desc and desc.category
	end

	if IsAirCategory(cat) then
		airById[id] = { name = SafeGet(obj, "getName"), t = timer.getTime() }
	end
end

-- HIT : memorise la derniere position connue d'un avion/helico touche
local function RememberAirPos(obj)
	local id = SafeIdField(obj)
	local mem = id and airById[id]
	if not mem then return end
	local p = SafePoint(obj)
	if p then
		mem.x, mem.y, mem.z, mem.tPos = p.x, p.z, p.y, timer.getTime()
	end
end

-- CRASH / KILL / DEAD / UNIT_LOST : ajoute la position de la victime (avion/helico) au log_entry
-- KILL : la victime est event.target (l'initiator est le tueur) ; autres : event.initiator
local function AddAirLossPosition(log_entry, event, victimObjCat)
	local isKill = (event.id == world.event.S_EVENT_KILL)
	local victim
	if isKill then victim = event.target else victim = event.initiator end
	if not victim then return end

	local id = SafeIdField(victim)
	local mem = id and airById[id]

	-- CRASH ne concerne que des appareils ; sinon on se fie au registre de naissance
	local isAir = (mem ~= nil) or (event.id == world.event.S_EVENT_CRASH)
	if not isAir and victimObjCat == Object.Category.UNIT then
		-- dernier recours, seulement si l'objet repond encore
		local desc = SafeGet(victim, "getDesc")
		isAir = (desc ~= nil) and IsAirCategory(desc.category)
	end
	if not isAir then return end

	local now = timer.getTime()
	local x, y, z, src, age
	local p = SafePoint(victim)
	if p then
		x, y, z, src = p.x, p.z, p.y, "event"
	elseif mem and mem.x then
		x, y, z, src = mem.x, mem.y, mem.z, "last_known"
		age = math.floor(now - (mem.tPos or now))
	end

	if x then
		log_entry.x = x
		log_entry.y = y
		log_entry.z = z
	end
	log_entry.posSource = src or "none"
	if age then log_entry.posAge = age end
	if id then log_entry.victimObjId = id end

	-- nom de la victime si l'objet ne l'a plus donne
	if mem and mem.name then
		if isKill then
			if not log_entry.target or log_entry.target == "" then log_entry.target = mem.name end
		elseif not log_entry.initiator or log_entry.initiator == "unknown" then
			log_entry.initiator = mem.name
		end
	end

	if mem and not mem.lostAt then mem.lostAt = now end

	local victimName = isKill and log_entry.target or log_entry.initiator
	local txt = "DCE_AirLoss " .. tostring(log_entry.infoEvent) .. " | " .. tostring(victimName) .. " | pos=" .. tostring(src or "none")
	if x then
		txt = txt .. " x=" .. tostring(math.floor(x)) .. " y=" .. tostring(math.floor(y)) .. " alt=" .. tostring(math.floor(z))
	end
	if age then txt = txt .. " age=" .. tostring(age) .. "s" end
	env.info(txt)
end

-- nettoyage periodique : retire les appareils perdus depuis plus de 5 minutes
local function purgeAirById()
	local now = timer.getTime()
	for id, mem in pairs(airById) do
		if mem.lostAt and now - mem.lostAt > 300 then
			airById[id] = nil
		end
	end
	return now + 120
end

local function health1s(arg)

	local healthTemp = arg[1]
	local event = arg[2]

	-- PilotName = log_entry.targetPilotName,
	-- typeEvent = log_entry.type,
	-- objSujet
	-- life = life,
	-- health0 = init_life,
	-- health = log_entry.health,

	--TODO ajouter une condition d'existence de l'unite, inutile de demander à un dead

	-- Object.Category
	-- 	UNIT    1
	-- 	WEAPON  2
	-- 	STATIC  3
	-- 	BASE    4
	-- 	SCENERY 5
	-- 	Cargo   6

    if healthTemp then
        local health1sCategory = Object.getCategory(healthTemp.objSujet)
        -- env.info( "DCE_EventT (health1s) targetCategory| "..tostring(health1sCategory))

        if health1sCategory ~= 0 then
            if health1sCategory and (health1sCategory == 1 or health1sCategory == 3 or health1sCategory == 4) then
                --Function also works with Unit, Static Object, Airbase
                local tempName = healthTemp.objSujet:getName()
                -- env.info( "DCE_EventT (health1s) |getName| "..tostring(tempName))

                if health1sCategory == 3 then
                    local staticHealth1sCategory = event.target:getDesc().category
                    -- env.info( "DCE_EventT (health1s) |staticHealth1sCategory| "..tostring(staticHealth1sCategory))
                end
            end

            local lifeActual1s = healthTemp.objSujet:getLife() --651: Unit doesn't exist
            local lifePourcent = (lifeActual1s / healthTemp.health0) * 100
            -- local initDesc = healthTemp.objSujet:getDesc()	--tooHeavy

            local health1s_entry = {
                PilotName = healthTemp.PilotName,
                lifeActual1s = lifeActual1s,
                health0 = healthTemp.health0,
                lifePourcent = lifePourcent,
                event = healthTemp.typeEvent,
                -- description = initDesc,	--tooHeavy
            }

            table.insert(CustomLog, health1s_entry)
        end
    end

end

--1s apres le hit, la valeur est plus proche de la réalité
local function schedulHit(hitTemp)


	scenLog[hitTemp.scenaryName] = {							--add scenery object to table
		lifePourcent = 0,
		x = hitTemp.x,
		y = hitTemp.y,
        z = hitTemp.z,
		initiator = hitTemp.initiator,
		event = hitTemp.event,
	}


end




-------------------------------------------------
-- START (EVENT)
-------------------------------------------------
local function startTrack(unit)

    if not unit then return end

    local p = unit:getPoint()

    nextId = nextId + 1

    active[nextId] = {
        id = nextId,

        start = {
            x = p.x,
            y = p.y,
            z = p.z
        },

        center = p,

        object = nil,

        scans = 0,
        lastPos = nil
    }

    env.info("PARA TRACK START "..nextId)

    timer.scheduleFunction(
        scanStep,
        active[nextId],
        timer.getTime() + 1
    )
end


-------------------------------------------------
-- SCAN STEP (UNIT + STATIC)
-------------------------------------------------
function scanStep(ctx)

    if not active[ctx.id] then return end
    if ctx.object then return end
    if ctx.scans > 30 then return end

    ctx.scans = ctx.scans + 1


    local volume = {
        id = world.VolumeType.SPHERE,
        params = {
            point = ctx.center,
            radius = 7000
        }
    }


    -- ===== SCAN UNIT =====
    world.searchObjects(
        Object.Category.UNIT,
        volume,

        function(obj)

            if not obj then return true end

            local p = obj:getPoint()
            local v = obj:getVelocity()

            if p.y > 50 and v.y < -1 then

                ctx.object = obj

                env.info("PARA FOUND UNIT "..obj:getID())

                timer.scheduleFunction(
                    followStep,
                    ctx,
                    timer.getTime() + 1
                )

                return false
            end

            return true
        end
    )


    -- ===== SCAN STATIC =====
    if not ctx.object then

        world.searchObjects(
            Object.Category.STATIC,
            volume,

            function(obj)

                if not obj then return true end

                local p = obj:getPoint()
                local v = obj:getVelocity()

                if p.y > 50 and v.y < -1 then

                    ctx.object = obj

                    env.info("PARA FOUND STATIC "..obj:getID())

                    timer.scheduleFunction(
                        followStep,
                        ctx,
                        timer.getTime() + 1
                    )

                    return false
                end

                return true
            end
        )
    end


    if not ctx.object then
        return timer.getTime() + 1
    end
end


-------------------------------------------------
-- FOLLOW
-------------------------------------------------
function followStep(ctx)

    if not active[ctx.id] then return end

    if not ctx.object or not Object.isExist(ctx.object) then

        finishTrack(ctx)
        return
    end


    local p = ctx.object:getPoint()

    ctx.lastPos = p


    if p.y < 5 then

        finishTrack(ctx)
        return
    end


    return timer.getTime() + 1
end


-------------------------------------------------
-- FINISH
-------------------------------------------------
function finishTrack(ctx)

    if not active[ctx.id] then return end


    local endPos = ctx.lastPos or ctx.center


    table.insert(EjectedPaths, {

        start = ctx.start,

        finish = {
            x = endPos.x,
            y = endPos.y,
            z = endPos.z
        }
    })


    env.info("PARA TRACK END "..ctx.id)

    active[ctx.id] = nil
end




local function destructionScenaryInZone(point, radius, launcherName)

    if radius > 1000 then
		if campL.debug then
			env.info("DCE_EventT destructionScenaryInZone: radius too big, RETURN ")
		end

		return
	end

	local function if_found(obj)
		local objName = obj.getName and obj:getName() or "unknown"
		local objType = obj:getTypeName()
		local objVec3 = obj:getPoint()

		if not scenLog[objName] then

			-- Optimisation: évite de traiter les objets de forêt (très nombreux) pour économiser du CPU
			-- On ne fait la détection qu'une fois, et on saute le traitement si c'est une forêt
			if objType and objType:find("FOREST", 1, true) then
				return -- On sort immédiatement, on ne log pas les forêts
			end

			scenLog[objName] = {
				event = "BOMB_IMPACT_ZONE",
				-- weaponName = weaponName,
				-- explosiveMass = explosiveMass,
				x = objVec3.x,
				y = objVec3.z,
				z = objVec3.y,
				initiator = launcherName,
				time = timer.getTime(),
				-- valid = true,
			}
		end
	end

	local searchArea = {
		id = world.VolumeType.SPHERE,
		params = {
			point = {
				x = point.x,
				y = land.getHeight({x = point.x, y = point.z}),
				z = point.z
			},
			radius = radius
		}
	}
    world.searchObjects(Object.Category.SCENERY, searchArea, if_found)
end


local function processhit1sQueue()

    local batchSize = 10
    local count = 0
    while #hit1sQueue > 0 and count < batchSize do
        local hitTemp = table.remove(hit1sQueue, 1)
        -- addHit1s(hitTemp)
		schedulHit(hitTemp)		--schedule hit 1s after the hit
        count = count + 1
    end
    if #hit1sQueue > 0 then
        return timer.getTime() + 0.7
    else
        hit1sQueueTimerId = nil -- plus rien à traiter, on arrête le cycle
        return nil
    end
end

-- Calcule le prochain intervalle de suivi selon l'altitude
local function getTrackingInterval(alt)
    if alt > 5000 then return 3.0 end     -- Haute altitude
    if alt > 1000 then return 2.0 end     -- Moyenne
    return 0.3                            -- Basse, proche sol
end

local function updateTrackedBombs()
	local now = timer.getTime()

	for id, data in pairs(trackedBombs) do
		local bomb = data.bomb

		if bomb and bomb:isExist() then
			local pos = bomb:getPoint()
			if pos then
				data.lastPosVec3 = pos
			end
		else
			--  IMPACT détecté
			if not data.impactHandled then
				data.impactHandled = true

				if data.lastPosVec3 then
					local p = data.lastPosVec3

					scenLog["BOMB_" .. id] = {
						event = "BOMB_IMPACT",
						weaponName = data.weaponName,
						explosiveMass = data.explosiveMass,
						x = p.x,
						y = p.z,
						z = p.y,
						initiator = data.initiator,
						time = now,
						valid = true,
					}

					-- Rayon corrigé
					local radius = 50
					if data.explosiveMass > 0 then
						radius = 4.0 * (data.explosiveMass) ^ (1 / 3)
					end

					--  Traitement scenery différé
					timer.scheduleFunction(function()
						destructionScenaryInZone(p, radius, data.initiator)
					end, {}, now + 120)
				end
			end

			trackedBombs[id] = nil
		end
	end

	return now + 0.2
end


local function trackBomb(bomb, desc, initiator)

    if not bomb or not bomb.isExist or not bomb:isExist() then
		return
	end

	local id = (bomb.getID and bomb:getID()) or GenerateIdAleatoire()

	trackedBombs[id] = {
		bomb = bomb,
		weaponName = desc and (desc.displayName or bomb:getTypeName()) or "unknown",
		explosiveMass = desc and desc.warhead and desc.warhead.explosiveMass or 0,
		initiator = initiator and initiator.getName and initiator:getName() or "unknown",
		lastPosVec3 = nil,
		impactHandled = false,
    }

end

-- Fonction périodique pour notifier le joueur pendant le ravitaillement
local function CheckRefuelProgress()
    local anyRefueling = false

    for uid, plane in pairs(refuelStartByUnit) do

		-- env.info("DCE_EventT_Refuel PROGRESS_A2 plane.uName "..tostring(plane.uName).." plane.fuel "..tostring(plane.fuel))

		if refuelStartByUnit[uid].status == "REFUELING" then
			-- env.info("DCE_EventT_Refuel PROGRESS_A3 REFUELING OK ")

			local plane_obj = nil
			-- if plane.uName.getByName then	--ATTENTION, ça ne marche pas pour les string
			plane_obj = Unit.getByName(plane.uName)

			-- env.info("DCE_EventT_Refuel PROGRESS_B0 fff uid "..tostring(uid).." unit "..tostring(plane_obj))

			if (plane_obj and plane_obj.isExist and plane_obj.inAir and plane_obj:isExist() and plane_obj:inAir())  then	--and timerPass

				anyRefueling = true
				local fuelMassMax = plane.fuelMassMax
				local fuelNowPourcent = plane_obj:getFuel()
				-- env.info("DCE_EventT_Refuel PROGRESS_C fuelMassMax "..tostring(fuelMassMax).." fuelNow "..tostring(fuelNowPourcent))

				if fuelMassMax > 0 and fuelNowPourcent then

					local fuelNowKg = fuelNowPourcent * fuelMassMax
					local fuelNowLbs = fuelNowKg * 2.20462
					local fuel_now = Deepcopy(plane["unit_kg"] and fuelNowKg or fuelNowLbs)

					-- Initialisation si nécessaire
					if not plane.fuel_init_pourcent then
						plane.fuel_init_pourcent = plane_obj:getFuel()		--getFuel() returns pourcent
						-- env.info("DCE_EventT_Refuel PROGRESS_D1 make plane.fuel_init_pourcent "..tostring(plane.fuel_init_pourcent))
					end
					if not plane.fuel then
						plane.fuel_palier = 0
						plane.fuel = Deepcopy(fuel_now)

						-- env.info("DCE_EventT_Refuel PROGRESS_D2 make plane.fuel "..tostring(plane.fuel))
					end

					-- env.info("DCE_EventT_Refuel PROGRESS_D3 add start_time")
					plane.start_time = timer.getTime()

					-- env.info("DCE_EventT_Refuel PROGRESS_D5 fuel_now: "..tostring(fuel_now).." >=? .fuel "..tostring(plane["fuel"] + 1000))

					-- On affiche seulement les paliers de 1000 lbs ajoutés
					while fuel_now >= plane["fuel"] + 1000 do
						plane["fuel"] = plane["fuel"] + 1000
						plane["fuel_palier"] = plane["fuel_palier"] + 1000
						env.info("DCE_EventT_Refuel PROGRESS_F palier atteint ------------------===============>>>>>>>>>>: "..tostring(plane["fuel_palier"]))
						trigger.action.outTextForUnit(uid, string.format("%d lbs ajouté", plane["fuel_palier"]), 30)
					end
				end
			end

		else 	--refuelStartByUnit[uid].status == "REFUELING_STOP"

			local plane_obj = nil
			plane_obj = Unit.getByName(plane.uName)

			-- env.info("DCE_EventT_Refuel PROGRESS_G REFUELING ")

			if (plane_obj and plane_obj.isExist and plane_obj.inAir and plane_obj:isExist() and plane_obj:inAir())  then

				anyRefueling = true

				-- env.info("DCE_EventT_Refuel PROGRESS_G2 REFUELING_STOP? "..tostring(refuelStartByUnit[uid].status).." PROGRESS_X getTime "..timer.getTime().." start_time + 120>? "..tostring(plane.start_time + 120))

				if plane.start_time and timer.getTime() > plane.start_time + 120 then

					anyRefueling = false

					env.info("DCE_EventT_Refuel PROGRESS_G3 Z88 = nil")
					plane.fuel_palier = 0
					plane.fuel_init_pourcent = nil
					plane.fuel = nil
				end
			end

		end
    end
    if anyRefueling then
		-- env.info("DCE_EventT_Refuel PROGRESS_Y scheduleFunction + 5s ")
        refuelProgressTimerId = timer.scheduleFunction(CheckRefuelProgress, nil, timer.getTime() + 5)
    else
		env.info("DCE_EventT_Refuel PROGRESS_Z99 NIL")
        refuelProgressTimerId = nil -- plus personne ne ravitaille, on arrête le cycle
    end
end

local eventsSurvey = {

		[world.event.S_EVENT_MISSION_START] = true,--
		[world.event.S_EVENT_MISSION_END] = true,--

		[world.event.S_EVENT_PLAYER_ENTER_UNIT] = true,--
		[world.event.S_EVENT_PLAYER_LEAVE_UNIT] = true,--

		[world.event.S_EVENT_BIRTH] = true,--

		[world.event.S_EVENT_SHOT] = true,--
		[world.event.S_EVENT_HIT] = true,--
		[world.event.S_EVENT_BDA] = true,--


		[world.event.S_EVENT_DEAD] = true,--
		[world.event.S_EVENT_KILL] = true,--
		[world.event.S_EVENT_UNIT_LOST] = true,--

		[world.event.S_EVENT_TAKEOFF] = true,--
		[world.event.S_EVENT_LAND] = true,--
		[world.event.S_EVENT_CRASH] = true,--

		[world.event.S_EVENT_REFUELING] = true,--
		[world.event.S_EVENT_REFUELING_STOP] = true,--

		[world.event.S_EVENT_EJECTION] = true,--
		[world.event.S_EVENT_PILOT_DEAD] = true,--
		[world.event.S_EVENT_DISCARD_CHAIR_AFTER_EJECTION] = true,--
		[world.event.S_EVENT_LANDING_AFTER_EJECTION] = true,--

	}

Info_event = {
		[0] = "S_EVENT_INVALID",
		[1] = "S_EVENT_SHOT",
		[2] = "S_EVENT_HIT",
		[3] = "S_EVENT_TAKEOFF",
		[4] = "S_EVENT_LAND",
		[5] = "S_EVENT_CRASH",
		[6] = "S_EVENT_EJECTION",
		[7] = "S_EVENT_REFUELING",
		[8] = "S_EVENT_DEAD",
		[9] = "S_EVENT_PILOT_DEAD",
		[10] = "S_EVENT_BASE_CAPTURED",
		[11] = "S_EVENT_MISSION_START",
		[12] = "S_EVENT_MISSION_END",
		[13] = "S_EVENT_TOOK_CONTROL",
		[14] = "S_EVENT_REFUELING_STOP",
		[15] = "S_EVENT_BIRTH",
		[16] = "S_EVENT_HUMAN_FAILURE",
		[17] = "S_EVENT_DETAILED_FAILURE",
		[18] = "S_EVENT_ENGINE_STARTUP",
		[19] = "S_EVENT_ENGINE_SHUTDOWN",
		[20] = "S_EVENT_PLAYER_ENTER_UNIT",
		[21] = "S_EVENT_PLAYER_LEAVE_UNIT",
		[22] = "S_EVENT_PLAYER_COMMENT",
		[23] = "S_EVENT_SHOOTING_START",
		[24] = "S_EVENT_SHOOTING_END",
		[25] = "S_EVENT_MARK_ADDED",
		[26] = "S_EVENT_MARK_CHANGE",
		[27] = "S_EVENT_MARK_REMOVED",
		[28] = "S_EVENT_KILL",
		[29] = "S_EVENT_SCORE",
		[30] = "S_EVENT_UNIT_LOST",
		[31] = "S_EVENT_LANDING_AFTER_EJECTION",
		[32] = "S_EVENT_PARATROOPER_LENDING",
		[33] = "S_EVENT_DISCARD_CHAIR_AFTER_EJECTION",
		[34] = "S_EVENT_WEAPON_ADD",
		[35] = "S_EVENT_TRIGGER_ZONE",
		[36] = "S_EVENT_LANDING_QUALITY_MARK",
		[37] = "S_EVENT_BDA",
		[38] = "S_EVENT_AI_ABORT_MISSION",
		[39] = "S_EVENT_DAYNIGHT",
		[40] = "S_EVENT_FLIGHT_TIME",
		[41] = "S_EVENT_PLAYER_SELF_KILL_PILOT",
		[42] = "S_EVENT_PLAYER_CAPTURE_AIRFIELD",
		[43] = "S_EVENT_EMERGENCY_LANDING" ,
		[44] = "S_EVENT_UNIT_CREATE_TASK",
		[45] = "S_EVENT_UNIT_DELETE_TASK",
		[46] = "S_EVENT_SIMULATION_START",
		[47] = "S_EVENT_WEAPON_REARM",
		[48] = "S_EVENT_WEAPON_DROP",
		[49] = "S_EVENT_UNIT_TASK_TIMEOUT",
		[50] = "S_EVENT_UNIT_TASK_STAGE",
		[51] = "S_EVENT_MAC_EXTRA_SCORE",
		[52] = "S_EVENT_MISSION_RESTART",
		[53] = "S_EVENT_MISSION_WINNER",
		[54] = "S_EVENT_RUNWAY_TAKEOFF",
		[55] = "S_EVENT_RUNWAY_TOUCH",
		[56] = "S_EVENT_MAC_LMS_RESTART",
		[57] = "S_EVENT_SIMULATION_FREEZE",
		[58] = "S_EVENT_SIMULATION_UNFREEZE",
		[59] = "S_EVENT_HUMAN_AIRCRAFT_REPAIR_START",
		[60] = "S_EVENT_HUMAN_AIRCRAFT_REPAIR_FINISH",
		[61] = "S_EVENT_MAX",
	}

	-- ============================================================================
-- LISTE BLANCHE DES EVENTS TRAITÉS PAR CE FICHIER — SEULE AUTORITÉ.
-- Si un event.id n'est PAS dans cette table, TOUT LE RESTE DE eventHandlerDCE
-- L'IGNORE (early return juste après le bloc debug, plus bas dans la fonction).
-- Avant d'ajouter un nouveau "if event.id == world.event.S_EVENT_XXX" n'importe
-- où plus bas dans cette fonction, il FAUT d'abord l'ajouter ICI, sinon le
-- nouveau code ne sera jamais exécuté.
-- ============================================================================
local DCE_EventsTracker_Whitelist = {
    [world.event.S_EVENT_BDA]                          = true, -- anti-flood BDA
    [world.event.S_EVENT_SHOT]                         = true, -- log_entry "shot" + tracking bombes (trackBomb)
    [world.event.S_EVENT_HIT]                          = true, -- log_entry "hit" + queue hit1s (scenery) + derniere position des avions (RememberAirPos)
    [world.event.S_EVENT_KILL]                         = true, -- log_entry "kill" + destruction scenery (kill) + position de l'avion abattu (AddAirLossPosition)
    [world.event.S_EVENT_UNIT_LOST]                    = true, -- log_entry "unit lost" + destruction scenery + position avion perdu
    [world.event.S_EVENT_TAKEOFF]                      = true, -- log_entry "takeoff" + SatusGroupAircraft
    [world.event.S_EVENT_LAND]                         = true, -- log_entry "land" + despawn Pedro/CV + SatusGroupAircraft
    [world.event.S_EVENT_LANDING_QUALITY_MARK]         = true, -- log_entry "land quality"
    [world.event.S_EVENT_CRASH]                        = true, -- log_entry "crash" + position du crash (AddAirLossPosition)
    [world.event.S_EVENT_EJECTION]                     = true, -- log_entry "eject" + startTrack (parachute)
    [world.event.S_EVENT_REFUELING]                    = true, -- log_entry "refueling" + CheckRefuelProgress
    [world.event.S_EVENT_REFUELING_STOP]               = true, -- fin de ravitaillement (2e chaîne)
    [world.event.S_EVENT_DEAD]                         = true, -- log_entry "dead" + destruction scenery + position avion mort
    [world.event.S_EVENT_PILOT_DEAD]                   = true, -- log_entry "pilot dead"
    [world.event.S_EVENT_DISCARD_CHAIR_AFTER_EJECTION] = true, -- log_entry "pilot seat separation"
    [world.event.S_EVENT_LANDING_AFTER_EJECTION]       = true, -- log_entry "pilot land"
    [world.event.S_EVENT_BASE_CAPTURED]                = true, -- log_entry "base captured"
    [world.event.S_EVENT_MISSION_START]                = true, -- log_entry "mission start"
    [world.event.S_EVENT_MISSION_END]                  = true, -- log_entry "mission end" + export debriefing complet
    [world.event.S_EVENT_TOOK_CONTROL]                 = true, -- log_entry "took control"
    [world.event.S_EVENT_BIRTH]                        = true, -- log_entry "birth" + registre des avions/helicos (RegisterAir)
    [world.event.S_EVENT_ENGINE_STARTUP]               = true, -- log_entry "engine startup"
    [world.event.S_EVENT_ENGINE_SHUTDOWN]              = true, -- log_entry "engine shutdown"
    [world.event.S_EVENT_PLAYER_ENTER_UNIT]            = true, -- log_entry "player enter unit"
    [world.event.S_EVENT_PLAYER_LEAVE_UNIT]            = true, -- log_entry "player leave unit"
}

-------------------------------------------------
-- TRACES DES JOUEURS (avions / helicos) POUR LE DEBRIEFING
-------------------------------------------------
-- But : ecrire PENDANT la mission la trajectoire des unites pilotees par un joueur, pour que
-- DCE_Manager dessine la trace sur la carte du debriefing.
-- Options (camp_status) : campL.debugTracePlayers = false coupe les traces des joueurs/clients,
--   campL.debugTraceAI = false coupe celles des IA. Seul false desactive (absente ou true = actif).
--   Les deux a false : aucun fichier, aucun timer.
-- Fichier : PathDCE .. "MissionTracks.txt", la ou sont ecrits les autres fichiers de fin de mission.
--
-- Format : lignes simples separees par ";" (jamais de syntaxe Lua : une derniere ligne coupee
-- par un crash est simplement ignoree par le lecteur).
--   H;1                                     version du format
--   U;<id>;<unite>;<joueur>;<type>;<camp>   une fois par "session" (une unite), camp = blue / red. joueur vide = IA
--   T;<t>;<id>;<x>;<y>;<z>                  un point. t = secondes entieres (meme base que le t de MissionEventsLog)
--   F;<t>                                   derniere ligne, ecrite a la fin propre de la mission
-- Coordonnees : convention des events (x = vec3.x nord, y = vec3.z est, z = altitude MSL), en metres entiers.
-- Une nouvelle session (nouvel id) commence si : le joueur change, l'objet DCS change (respawn),
-- ou l'unite n'a pas ete vue pendant plus de GAP secondes. Le lecteur ne doit donc pas relier deux ids.
--
-- Cout : toutes les PERIOD secondes, 2 appels coalition.getPlayers + quelques lectures par joueur.
--   Les lignes restent en memoire et sont ecrites toutes les FLUSH_EVERY secondes en UN seul write + flush.
--   Le fichier reste ouvert pendant toute la mission : jamais d'open/close en cours de partie.
--   Un point n'est ecrit que si l'unite a bouge d'au moins 50 m depuis le dernier point ecrit,
--   ou si MAX_WAIT secondes se sont ecoulees (un joueur au parking ne produit presque rien).
-- Securite : tout est sous pcall, une erreur ici ne doit jamais gener le reste du script.
-- IA : tous les avions / helicos IA sont suivis aussi (champ joueur vide dans la ligne U).
--   campL.debug actif : IA relevees a chaque tick, comme les joueurs.
--   campL.debug inactif : IA relevees 1 tick sur AI_DIVIDER (5), soit toutes les 25 s.
--   Les joueurs / clients gardent toujours la meme precision (un releve toutes les PERIOD secondes).

local FlightTracks = {}

do
	local PERIOD = 5				-- secondes entre deux releves (joueurs)
	local AI_DIVIDER = 5			-- IA : 1 releve sur AI_DIVIDER quand campL.debug est inactif
	local FLUSH_EVERY = 30			-- secondes entre deux ecritures dans le fichier
	local MIN_MOVE2 = 50 * 50		-- distance mini (50 m) au carre : evite une racine carree
	local MAX_WAIT = 60				-- secondes maxi sans ecrire de point pour une unite
	local GAP = 12					-- joueur non vu pendant plus que ca = nouvelle session
	local GAP_AI = 60				-- idem pour une IA (relevee moins souvent : doit rester > 2 x PERIOD x AI_DIVIDER)
	local MAX_FAIL = 10				-- releves complets rates de suite avant d'arreter la fonction

	local file = nil				-- fichier ouvert (nil = fonction inactive)
	local buf = {}					-- lignes en attente d'ecriture
	local nbuf = 0
	local sessions = {}				-- [nom d'unite] = session en cours
	local lastId = 0
	local lastFlush = 0
	local sides = nil
	local cats = nil				-- categories de groupes scannees pour les IA (avions, helicos)
	local wantPlayers = true		-- campL.debugTracePlayers ~= false
	local wantAI = true				-- campL.debugTraceAI ~= false
	local aiTick = AI_DIVIDER		-- compteur de ticks pour le rythme des IA (demarre plein : 1er releve immediat)
	local failCount = 0				-- releves complets rates de suite
	local errLogged = 0				-- erreurs "unite" deja loguees (evite d'inonder le log)
	local nbLines = 0				-- statistiques, loguees a l'arret
	local nbFlush = 0
	local maxFlush = 0
	local nbRun = 0					-- duree des releves (juge le cout du suivi des IA)
	local sumRun = 0
	local maxRun = 0

	-- le ; et les sauts de ligne casseraient le format
	local function clean(s)
		return (string.gsub(tostring(s or ""), "[;\r\n]", " "))
	end

	local function addLine(line)
		nbuf = nbuf + 1
		buf[nbuf] = line
	end

	-- arret : ferme le fichier et loggue un bilan (dont la duree maxi d'une ecriture, en ms)
	local function shutdown(reason)
		local f = file
		file = nil
		if f then pcall(f.close, f) end
		local avgRun = 0
		if nbRun > 0 then avgRun = sumRun / nbRun end
		env.info("DCE_FlightTracks arret (" .. tostring(reason) .. ") | lignes=" .. nbLines
			.. " ecritures=" .. nbFlush .. " ecriture_max=" .. string.format("%.1f", maxFlush * 1000) .. " ms"
			.. " | releves=" .. nbRun .. " releve_moy=" .. string.format("%.1f", avgRun * 1000)
			.. " ms releve_max=" .. string.format("%.1f", maxRun * 1000) .. " ms (0.0 = sous la resolution de l'horloge)")
	end

	-- Un write / flush a REUSSI s'il ne leve pas d'erreur et ne renvoie pas "nil + message".
	-- Le Lua de DCS ne renvoie rien (ou nil) quand tout va bien : ne surtout pas exiger un retour "vrai".
	local function writeFailed(ok, res, err)
		if not ok then return true, res end					-- erreur levee (res = message)
		if res == nil and err ~= nil then return true, err end	-- forme standard d'un echec : nil, message
		return false, nil
	end

	-- ecrit d'un coup toutes les lignes en attente
	local function flush()
		if not file then return end
		lastFlush = timer.getTime()
		if nbuf == 0 then return end

		local text = table.concat(buf, "\n") .. "\n"
		nbLines = nbLines + nbuf
		buf = {}
		nbuf = 0

		local t0 = os.clock()
		local ok, res, werr = pcall(file.write, file, text)
		local bad, why = writeFailed(ok, res, werr)
		if not bad then
			ok, res, werr = pcall(file.flush, file)
			bad, why = writeFailed(ok, res, werr)
		end
		local dt = os.clock() - t0
		nbFlush = nbFlush + 1
		if dt > maxFlush then maxFlush = dt end

		if bad then
			shutdown("erreur d'ecriture : " .. tostring(why))
		end
	end

	-- releve d'une unite (appelee sous pcall : si l'unite disparait entre deux appels, l'erreur est absorbee)
	local function sample(u, camp, now)
		if not u:isExist() then return end
		local player = u:getPlayerName()
		player = player or ""								-- une IA a un nom de joueur vide
		if player == "" then
			if not wantAI then return end
		elseif not wantPlayers then
			return											-- un joueur aussi present dans les groupes IA
		end
		local name = u:getName()
		local p = u:getPoint()
		if not name or not p then return end

		local oid = u.id_									-- identifiant de l'objet : change si l'unite est recreee
		local gap = GAP
		if player == "" then gap = GAP_AI end				-- une IA est relevee moins souvent
		local s = sessions[name]
		if not s or s.oid ~= oid or s.player ~= player or now - s.seen > gap then
			lastId = lastId + 1
			s = { id = lastId, oid = oid, player = player, seen = now }
			sessions[name] = s

			-- la categorie n'est lue qu'une fois par session (getDesc est lourd)
			local desc = u:getDesc()
			if desc and IsAirCategory(desc.category) then
				local typeName = u:getTypeName()
				addLine("U;" .. lastId .. ";" .. clean(name) .. ";" .. clean(player) .. ";" .. clean(typeName) .. ";" .. camp)
				env.info("DCE_FlightTracks session " .. lastId .. " | " .. clean(name) .. " | " .. clean(player) .. " | " .. clean(typeName) .. " | " .. camp)
			else
				s.skip = true								-- pas un avion / helico : ignore pour toute la session
			end
		end
		s.seen = now
		if s.skip then return end

		local mustWrite = false
		if not s.lx then
			mustWrite = true								-- premier point de la session
		else
			local dx = p.x - s.lx
			local dy = p.z - s.ly
			if dx * dx + dy * dy >= MIN_MOVE2 or now - s.lt >= MAX_WAIT then
				mustWrite = true
			end
		end

		if mustWrite then
			s.lx, s.ly, s.lt = p.x, p.z, now
			addLine(string.format("T;%d;%d;%d;%d;%d", math.floor(now), s.id,
				math.floor(p.x + 0.5), math.floor(p.z + 0.5), math.floor(p.y + 0.5)))
		end
	end

	-- erreur sur une unite ou un groupe : on la compte et on loggue seulement les premieres
	local function noteError(err)
		errLogged = errLogged + 1
		if errLogged <= 5 then
			env.info("DCE_FlightTracks erreur unite : " .. tostring(err))
		end
	end

	-- releve d'une unite sous pcall : si elle disparait entre deux appels, l'erreur est absorbee
	local function trySample(u, camp, now)
		local ok, err = pcall(sample, u, camp, now)
		if not ok then noteError(err) end
	end

	-- IA : releve de toutes les unites d'un groupe
	local function sampleGroup(grp, camp, now)
		local units = grp:getUnits()
		if units then
			for k = 1, #units do
				trySample(units[k], camp, now)
			end
		end
	end

	-- un releve complet (appele sous pcall par tick)
	local function run()
		local now = timer.getTime()

		-- IA : a chaque tick si campL.debug, sinon 1 tick sur AI_DIVIDER
		aiTick = aiTick + 1
		local scanAI = false
		if wantAI and (campL.debug or aiTick >= AI_DIVIDER) then scanAI = true end
		if aiTick >= AI_DIVIDER then aiTick = 0 end

		for i = 1, #sides do
			local camp = sides[i].camp

			-- les joueurs : a chaque tick (une unite deja relevee dans le meme tick ne produit pas de doublon)
			if wantPlayers then
				local list = coalition.getPlayers(sides[i].id)
				if list then
					for j = 1, #list do
						trySample(list[j], camp, now)
					end
				end
			end

			-- IA : tous les avions et helicos du camp
			if scanAI then
				for c = 1, #cats do
					local groups = coalition.getGroups(sides[i].id, cats[c])
					if groups then
						for g = 1, #groups do
							local ok, err = pcall(sampleGroup, groups[g], camp, now)
							if not ok then noteError(err) end
						end
					end
				end
			end
		end
		if now - lastFlush >= FLUSH_EVERY then flush() end
	end

	local function tick()
		if not file then return nil end						-- fin de mission ou arret : le timer s'eteint
		local t0 = os.clock()
		local ok, err = pcall(run)
		local dt = os.clock() - t0
		nbRun = nbRun + 1
		sumRun = sumRun + dt
		if dt > maxRun then maxRun = dt end
		if ok then
			failCount = 0
		else
			failCount = failCount + 1
			if failCount <= 3 then
				env.info("DCE_FlightTracks erreur releve : " .. tostring(err))
			end
			if failCount >= MAX_FAIL then
				shutdown("trop d'erreurs de suite")
				return nil
			end
		end
		if file then return timer.getTime() + PERIOD end
		return nil
	end

	-- demarrage (appele une fois, sous pcall, en bas du fichier)
	function FlightTracks.start()
		-- if campL and campL.debugTracePlayers == false then wantPlayers = false end
		-- if campL and campL.debugTraceAI == false then wantAI = false end

        if campL and campL.flightTrack == false then
            wantPlayers = false
			wantAI = false
		end

		if not wantPlayers and not wantAI then
			env.info("DCE_FlightTracks inactif (debugTracePlayers et debugTraceAI = false)")
			return
		end
		if type(coalition.getPlayers) ~= "function" or type(coalition.getGroups) ~= "function" then
			env.info("DCE_FlightTracks inactif : fonction coalition.getPlayers / getGroups absente")
			return
		end

		local path = PathDCE .. "MissionTracks.txt"
		local f, err = io.open(path, "w")					-- "w" : fichier vide a chaque chargement de mission
		if not f then
			env.info("DCE_FlightTracks ERREUR ouverture " .. tostring(path) .. " : " .. tostring(err))
			return
		end
		f:write("H;1\n")
		f:flush()

		file = f
		sides = {
			{ id = coalition.side.RED,  camp = "red" },
			{ id = coalition.side.BLUE, camp = "blue" },
		}
		cats = { Group.Category.AIRPLANE, Group.Category.HELICOPTER }
		lastFlush = timer.getTime()
		timer.scheduleFunction(tick, nil, timer.getTime() + PERIOD)
		local mode = "IA : 1 releve sur " .. AI_DIVIDER
		if campL and campL.debug then mode = "debug : IA a chaque releve" end
		if not wantAI then mode = "IA : non" end
		local pmode = "joueurs a chaque releve"
		if not wantPlayers then pmode = "joueurs : non" end
		env.info("DCE_FlightTracks actif (" .. pmode .. ", " .. mode .. ") : " .. path)
	end

	-- fin de mission (appele depuis S_EVENT_MISSION_END, AVANT le lancement du debriefing) :
	-- derniere ecriture, ligne F, fermeture. Le fichier est complet et ferme quand DCE_Manager le copie.
	function FlightTracks.close()
		if not file then return end
		addLine("F;" .. math.floor(timer.getTime()))
		flush()
		if file then shutdown("fin de mission") end
	end
end

--###################  ######   #####################################
--###################  MAIN   #####################################
--###################  ######   #####################################

function eventHandlerDCE:onEvent(event)

	-- LOG DEBRIEF (temporaire)
	if event and event.id == world.event.S_EVENT_MISSION_END then
		env.info("DCE_DEBRIEF 0 S_EVENT_MISSION_END arrive dans eventHandlerDCE")

		-- fermeture du fichier de traces des joueurs AVANT tout le reste (et avant le lancement du debriefing).
		-- Sous pcall : ne doit jamais bloquer l'export de fin de mission.
		local okFT, errFT = pcall(FlightTracks.close)
		if not okFT then env.info("DCE_FlightTracks ERREUR fermeture : " .. tostring(errFT)) end
	end

	if campL.debug then
		if event and event.id then
			if Info_event then
				if Info_event[tonumber(event.id)] then
					local idLabel = tostring(Info_event[tonumber(event.id)])
					env.info("DCE_EventsTracker event.id "..tostring(event.id).." " ..idLabel)
				else
					env.info("DCE_EventsTracker this is a  NEW ID "..tostring(event.id))
				end
			end
		end
	end

	-- FILTRE PRINCIPAL : voir DCE_EventsTracker_Whitelist en haut du fichier.
	-- La liste blanche fait foi : un event absent d'ici est ignoré, point.
	if not DCE_EventsTracker_Whitelist[event.id] then
		return
	end


	-- Anti-flood BDA (global, sans getID ni getName)
    if event.id == world.event.S_EVENT_BDA then

		if survey_EVENT_BDA then

			-- Vérification du flood BDA
			if not bdaTimestamps then
				bdaTimestamps = {}
			end

			env.info("[BDA-FLOOD A] S_EVENT_BDA detected ")

			local now = timer.getTime()
			table.insert(bdaTimestamps, now)

			-- Nettoyage des timestamps trop anciens
			local recent = {}
			for _, t in ipairs(bdaTimestamps) do
				if now - t < BDA_WINDOW then
					table.insert(recent, t)
				end
			end
			bdaTimestamps = recent

			-- Détection du flood
			if #recent >= BDA_THRESHOLD then
				trigger.action.outText("BDA FLOOD détecté : " .. #recent .. " événements en " .. BDA_WINDOW .. "s", 20)
				env.info("[BDA-FLOOD B] Seuil atteint : " .. #recent)

				local tgt = event.target

				if tgt then

					local tgtName = tgt.getName and tgt:getName() or "unknown"

					trigger.action.outText("BDA flood détecté tgtName : " .. tgtName ..  " sera upprimé", 20)
					env.info("[BDA-FLOOD C]BDA flood détecté tgtName : " .. tgtName ..  "  sera upprimé")

					local isPlayer = tgt.getPlayerName and tgt:getPlayerName()
					if not isPlayer and tgtName then
						isPlayer = Players[tgtName]
					end

					if tgt and tgt.isExist and not isPlayer then
						if tgt:isExist() then tgt:destroy() end
						env.info("[BDA-FLOOD C]BDA flood détecté tgtName : " .. tgtName ..  " supprimés OK")
					elseif isPlayer then
						env.info("[BDA-FLOOD C]BDA flood détecté mais la cible est un joueur : " .. tostring(isPlayer) ..  " ne sera pas supprimé")
					end
				end

				local init = event.initiator
				if init then

					local initName = init.getName and init:getName() or "unknown"

					trigger.action.outText("BDA flood détecté initName: "  .. initName .. " supprimé", 20)
					env.info("[BDA-FLOOD C]BDA flood détecté initName: " .. initName .. " supprimé")

					local isPlayer = init.getPlayerName and init:getPlayerName()
					if not isPlayer and initName then
						isPlayer = Players[initName]
					end

					if init and init.isExist and not isPlayer then
						if init:isExist() then init:destroy() end
						env.info("[BDA-FLOOD C]BDA flood détecté initName : " .. initName ..  " supprimés OK")
					elseif isPlayer then
						env.info("[BDA-FLOOD C]BDA flood détecté mais l initiateur est un joueur : " .. isPlayer ..  " ne sera pas supprimé")
					end


				end

				bdaTimestamps = {}
			end
		end
	end



	--custom events log
	local log_entry = {							--create a custom log entry for this event
		t = timer.getTime(),							--store time of event
		infoEvent = Info_event[event.id] or "S_EVENT_UNKNOWN",		--store event name
	}
	if event.id == world.event.S_EVENT_SHOT then				--1
		log_entry.type = "shot"
	elseif event.id == world.event.S_EVENT_HIT then								--2
		log_entry.type = "hit"
	elseif event.id == world.event.S_EVENT_KILL then							--28
		log_entry.type = "kill"
	elseif event.id == world.event.S_EVENT_UNIT_LOST then						--30
		log_entry.type = "unit lost"
	elseif event.id == world.event.S_EVENT_TAKEOFF then							--3
		log_entry.type = "takeoff"
	elseif event.id == world.event.S_EVENT_LAND then							--4
		log_entry.type = "land"
	elseif event.id == world.event.S_EVENT_LANDING_QUALITY_MARK then			--36
		log_entry.type = "land quality"
	elseif event.id == world.event.S_EVENT_CRASH then							--5
		log_entry.type = "crash"
	elseif event.id == world.event.S_EVENT_EJECTION then						--6
		log_entry.type = "eject"
	elseif event.id == world.event.S_EVENT_REFUELING then						--7
		log_entry.type = "refueling"
	elseif event.id == world.event.S_EVENT_DEAD then							--8
		log_entry.type = "dead"
	elseif event.id == world.event.S_EVENT_PILOT_DEAD then						--9
		log_entry.type = "pilot dead"
	elseif event.id == world.event.S_EVENT_DISCARD_CHAIR_AFTER_EJECTION then	--33
		log_entry.type = "pilot seat separation"
	elseif event.id == world.event.S_EVENT_LANDING_AFTER_EJECTION then			--31
		log_entry.type = "pilot land"
	elseif event.id == world.event.S_EVENT_BASE_CAPTURED then					--10
		log_entry.type = "base captured"
	elseif event.id == world.event.S_EVENT_MISSION_START then					--11
		log_entry.type = "mission start"
	elseif event.id == world.event.S_EVENT_MISSION_END then						--12
		log_entry.type = "mission end"
	elseif event.id == world.event.S_EVENT_TOOK_CONTROL then
		log_entry.type = "took control"
	elseif event.id == world.event.S_EVENT_BIRTH then							--15
		log_entry.type = "birth"
	elseif event.id == world.event.S_EVENT_ENGINE_STARTUP then					--18
		log_entry.type = "engine startup"
	elseif event.id == world.event.S_EVENT_ENGINE_SHUTDOWN then					--19
		log_entry.type = "engine shutdown"
	elseif event.id == world.event.S_EVENT_PLAYER_ENTER_UNIT then				--20
		log_entry.type = "player enter unit"
	elseif event.id == world.event.S_EVENT_PLAYER_LEAVE_UNIT then				--21
		log_entry.type = "player leave unit"
	end

	if campL.debug then
		env.info("DCE_EventsTracker log_entry.type: "..tostring(log_entry.type).." | "..tostring(log_entry.infoEvent))
	end

	if not eventIdTotal[event.id] then eventIdTotal[event.id] = 0 end
	eventIdTotal[event.id] = eventIdTotal[event.id] + 1

	--recupere le SIDE une fois pour toute:
	local initiatorSideName
	local initiatorName
	local targetSideName
	local initiatorVec3
	local initiatorId

	local initiatorObjCategory
	local targetObjCategory

	-- Lectures protegees (SafeGet / pcall) : sur DEAD / UNIT_LOST / KILL l'objet peut deja
	-- avoir ete supprime par le moteur ("Unit doesn't exist"). Meme resultat qu'avant si l'objet existe.
	if event.initiator then
		local okCat, catInit = pcall(Object.getCategory, event.initiator)
		initiatorObjCategory = okCat and catInit or 0
		initiatorName = SafeGet(event.initiator, "getName") or "unknown"
		initiatorVec3 = SafeGet(event.initiator, "getPoint")
		initiatorId = SafeGet(event.initiator, "getID") or "unknown"

		if Object_Category[initiatorObjCategory] then
			local coalitionId = SafeGet(event.initiator, "getCoalition")
			if coalitionId then
				initiatorSideName = CoalitionIdToName[tonumber(coalitionId)]
			end
		end
	end

	if event.target then
		local okCatT, catTgt = pcall(Object.getCategory, event.target)
		targetObjCategory = okCatT and catTgt or 0

		-- priorité : utiliser les données déjà présentes dans l'event (0 coût CPU, 0 risque)
		local targetCoalId = event.target_coalition

		if targetCoalId and targetCoalId ~= 0 then
			targetSideName = CoalitionIdToName[targetCoalId]
		else
			-- fallback uniquement si vraiment nécessaire
			if Object_Category[targetObjCategory] then
				-- filtre dur : uniquement les UNIT
				if targetObjCategory == Object.Category.UNIT then
					if event.target
						and event.target.getCoalition
						and event.target.isExist
						and event.target:isExist()
					then
						targetCoalId = event.target:getCoalition()
						targetSideName = CoalitionIdToName[targetCoalId]
					else
						env.info("DCE_EventsTracker target invalid (UNIT expected)")
					end
				else
					-- debug utile pour comprendre les cas foireux (point, weapon, etc.)
					env.info("DCE_EventsTracker target skipped (not UNIT): " .. tostring(targetObjCategory))
				end
			end
		end
	end -- fin de "if event.target then" (ce end manquait : tout le reste du handler, dont l'export de fin de mission, etait saute quand l'event n'a pas de cible)

	-- Suivi des avions / helicos (voir bloc "POSITION DES AVIONS / HELICOS PERDUS" en haut du fichier)
	if event.id == world.event.S_EVENT_BIRTH then
		if event.initiator then
			local okReg, errReg = pcall(RegisterAir, event.initiator, initiatorObjCategory, initiatorId)
			if not okReg then env.info("DCE_AirLoss ERROR RegisterAir " .. tostring(errReg)) end
		end
	elseif event.id == world.event.S_EVENT_HIT then
		if event.target then
			local okRem, errRem = pcall(RememberAirPos, event.target)
			if not okRem then env.info("DCE_AirLoss ERROR RememberAirPos " .. tostring(errRem)) end
		end
	end

		if log_entry.type == "eject"  then
            env.info("DCE_EventT_eject A, id: " .. tostring(event.id) .. " event.initiator " .. tostring(event.initiator))
			_affiche(event.initiator, "event.initiator: ")
			_affiche(event.target, "event.target: ")
			if event.initiator then
				local pilotEjection = {}
				local sideName
				if initiatorVec3 and initiatorVec3.x then
					local altiLand = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z })
                    pilotEjection = {
						unit = event.initiator,
						unitObj = event.initiator,
						pos = {
							vec3x = initiatorVec3.x,
							vec3y = initiatorVec3.y,
							vec3z = initiatorVec3.z,
							x = initiatorVec3.x,
							y = initiatorVec3.z,
							z = initiatorVec3.y,
							altiLand = altiLand,
						},
					}
					-- _affiche(pilotEjection, "A eject pilotEjection: ")

					local playerName = event.initiator:getPlayerName()
					if playerName then
						-- local desc = event.initiator:getDesc()
                        -- if desc.category == Unit.Category.HELICOPTER then
                        --     local aircraftName = event.initiator:getName()
                        --     timer.scheduleFunction(MonitorPlayerAircraftActivity,
                        --         { "out", playerName, aircraftName, desc.category }, timer.getTime() + 1)
                        -- end

						local elementId = event.initiator:getID()
						local catEntry = elementId and Cache_UnitCategoryByGetID[elementId]
                        local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)
						if isHelo then
							local aircraftName = event.initiator:getName()
							timer.scheduleFunction(MonitorPlayerAircraftActivity, { "out", playerName, aircraftName, Unit.Category.HELICOPTER }, timer.getTime() + 1)
						end
					end

					if initiatorName then
						pilotEjection.initiator, log_entry.initiator = initiatorName, initiatorName
					end

					if initiatorObjCategory == Object.Category.UNIT then
						if event.initiator.getPlayerName then
							pilotEjection.pilotName = event.initiator:getPlayerName()
							if pilotEjection.pilotName then
								pilotEjection.pilotName = CleanName(pilotEjection.pilotName)
								log_entry.pilotName = pilotEjection.pilotName
							end
						end
						pilotEjection.coalitionId = event.initiator:getCoalition()
					end

					if initiatorObjCategory ~= Object.Category.SCENERY and event.initiator.getID then				--initator is not a scenery object debug_ET01.h
						pilotEjection.initiatorMissionID = initiatorId                 --store ID
						pilotEjection.coalitionId = event.initiator:getCoalition()
						pilotEjection.sideName = CoalitionIdToName[tonumber(pilotEjection.coalitionId)]
						sideName = pilotEjection.sideName

						local countryId = event.initiator:getCountry()
						pilotEjection.countryId = countryId
						pilotEjection.countryName = string.lower(country.name[countryId])
					end

					-- land.SurfaceType
					-- LAND             1
					-- SHALLOW_WATER    2
					-- WATER            3
					-- ROAD             4
					-- RUNWAY           5
					-- local point = {
					-- 	x = pilotEjection.x,
					-- 	y = pilotEjection.z,
                    -- }

					pilotEjection.SurfaceType = land.getSurfaceType({ x = pilotEjection.pos.vec3x, y = pilotEjection.pos.vec3z })
					-- pilotEjection.grid = coord.LLtoMGRS(coord.LOtoLL(pilotEjection.unit:getPosition().p))
					pilotEjection.grid = coord.LLtoMGRS(coord.LOtoLL({x=pilotEjection.pos.vec3x, y=pilotEjection.pos.vec3y, z=pilotEjection.pos.vec3z} ))

					local closeRoad = {}
					-- Roadtype can be 'railroads' or 'roads'
					local x, y = land.getClosestPointOnRoads('roads', pilotEjection.pos.vec3x, pilotEjection.pos.vec3z)
					closeRoad.x = x
					closeRoad.y = y
					pilotEjection.closeRoad = closeRoad

					table.insert(tabEjection, pilotEjection)

                    if event.initiator and event.initiator.getPlayerName then
						env.info( "DCE_EventT_eject H :radioTransmission frequency A  "..tostring(campL.EjectedPilotFrequency[sideName].GuardEjection).." | "..tostring('GuardEjection'..pilotEjection.initiator))

						trigger.action.radioTransmission('l10n/DEFAULT/ejectionRadioBeacon.ogg', pilotEjection, 0, true, campL.EjectedPilotFrequency[sideName].GuardEjection, RadioWatt, 'GuardEjection'..pilotEjection.initiator)

						env.info( "DCE_EventT_eject I :radioTransmission frequency B  "..tostring(campL.EjectedPilotFrequency[sideName].GuardEjection).." | "..tostring('GuardEjection'..pilotEjection.initiator))
					end

					local ejectionSeatTemp = {
						radio_on = true,
						time_on = log_entry.t,
						name = pilotEjection.initiator,
					}

					table.insert(EjectionSeatFrequency, ejectionSeatTemp)


					--****************************************************************************
					--permet le spawn du soldat meme si le joueur ... s'ejecte d'un helico au sol
					if pilotEjection.pos.z - pilotEjection.pos.altiLand <= 5 then
						if event.initiator.getPlayerName and event.initiator.getGroup then
							-- local playerName = event.initiator:getPlayerName()
							local groupObj = event.initiator:getGroup()

							if playerName and groupObj then

								SumSoldierAliasPilot = SumSoldierAliasPilot + 1

								if pilotEjection.pilotName then
									pilotEjection.name = "Mis" ..
									campL.mission ..
									"_Pilot_" .. pilotEjection.pilotName .. "_Nb" .. tostring(SumSoldierAliasPilot)
								else
									pilotEjection.name = "Mis"..campL.mission.."_Pilot_"..pilotEjection.initiator.."_Nb"..tostring(SumSoldierAliasPilot)
								end

								pilotEjection.name = CleanName(pilotEjection.name)

								local distanceBase, baseName = ProxyBase(pilotEjection)
								if distanceBase then
									distanceBase = math.floor(distanceBase)
								else
									distanceBase = 0
								end
								env.info("DCE_EvenT: pilotLand_C G baseName "..tostring(baseName).." distanceBase "..tostring(distanceBase))

								-- if distanceBase > 6000 and pilotEjection.SurfaceType ~= land.SurfaceType.WATER and pilotEjection.SurfaceType ~= land.SurfaceType.RUNWAY  then
								if pilotEjection.SurfaceType ~= land.SurfaceType.WATER and pilotEjection.SurfaceType ~= land.SurfaceType.RUNWAY  then
									AddSoldierAliasPilot(pilotEjection)
									pilotEjection.createdSoldier = true

									--ajoute l'ejectedPilot dans la liste SAR, pour etre recupéré par le module SAR
									pilotEjection = Add_MGRS_Chute(pilotEjection)
									if pilotEjection.MGRS_Chute then
										if ZoneSAR[pilotEjection.MGRS_Chute] == nil then
											ZoneSAR[pilotEjection.MGRS_Chute] = {}
										end
										table.insert(ZoneSAR[pilotEjection.MGRS_Chute], pilotEjection)
									end
								end

								CheckImmediatSAR(pilotEjection)


                           		getOut({ groupObj, playerName })
							end
						end
					end



				end
				if initiatorSideName then
					log_entry.initiatorSideName = initiatorSideName
				end
				if targetSideName then
					log_entry.targetSideName = targetSideName
				end
			end

			local u = event.initiator
			if not u then
				env.info("DCE_PARA_TRACK event EJECT RETURN A ")
				return

				end

			-- ParachuteTracker.startSearch({
			-- 	pos = u:getPoint()
			-- 		})

			if event.initiator then
				env.info("DCE_PARA_TRACK startTrack ")
				startTrack(event.initiator)
			end

		elseif log_entry.type == "pilot seat separation"  then
			env.info( "DCE_EventT_seat A , id: "..tostring(event.id).."_type_"..tostring(log_entry.type))

            if event.initiator then
                _affiche(event.initiator, "event.initiator: ")
				_affiche(event.target, "event.target: ")
				if initiatorVec3 and initiatorVec3.x then

					--pour fumigene
					-- local pilotVec3 = {
					-- 	x = initiatorVec3.x,
					-- 	y = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z }),
					-- 	z = initiatorVec3.z,
					-- }

					log_entry.initiatorMissionID = initiatorId
					log_entry.x = initiatorVec3.x
					log_entry.y = initiatorVec3.z
					log_entry.z = initiatorVec3.y

					--TODO revoir ça, normalement l'id du parachut devrait etre celui de plane, quid d'un biplace?
					--attention l'id disparait si le parachute tombe dans l'eau

					local selected_distance = 9999999
					local selectedEjection = {}

					for n=1, #tabEjection do
						if tabEjection[n] and tabEjection[n] ~= nil then
							-- local distance = math.sqrt(math.pow(initiatorVec3.x - tabEjection[n].pos.vec3x, 2) + math.pow(initiatorVec3.z - tabEjection[n].pos.vec3z, 2))
							local distance = GetDistance({ x = initiatorVec3.x, y = initiatorVec3.z }, { x = tabEjection[n].pos.vec3x, y = tabEjection[n].pos.vec3z })
							if distance < selected_distance and (not tabEjection[n].SumEjectedPilotDay) then
								env.info( "DCE_EventT_seat F , selected_distance: "..tostring(selected_distance))
								selected_distance = distance
								selectedEjection = tabEjection[n]
							end
						end
					end

					env.info( "DCE_EventT_seat G , selected_distance: "..tostring(selected_distance))

					if selected_distance <= 4000 then
						log_entry.pilotName = selectedEjection.pilotName
						log_entry.initiator = selectedEjection.initiator

						--selectedEjection.pos.vec3x = initiatorVec3.x
						--selectedEjection.pos.vec3y = initiatorVec3.y
						--selectedEjection.pos.vec3z = initiatorVec3.z
						--selectedEjection.pos.x = initiatorVec3.x
						--selectedEjection.pos.y = initiatorVec3.z
						--selectedEjection.pos.z = initiatorVec3.y
						--selectedEjection.pos.altiLand = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z })

						selectedEjection["pos"] = {

							vec3x = initiatorVec3.x,
							vec3y = initiatorVec3.y,
							vec3z = initiatorVec3.z,
							x = initiatorVec3.x,
							y = initiatorVec3.z,
							z = initiatorVec3.y,
							altiLand = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z }),
						}

						if selectedEjection.unitObj.isExist and selectedEjection.unitObj:isExist() then
							selectedEjection.grid = coord.LLtoMGRS(coord.LOtoLL(selectedEjection.unit:getPosition().p))
						end

						-- _affiche(selectedEjection, "B pilot seat selectedEjection: ")

					end
				end
				if initiatorSideName then
					log_entry.initiatorSideName = initiatorSideName
				end
				if targetSideName then
					log_entry.targetSideName = targetSideName
				end
			else
				-- env.info( "DCE_EventT_seat, J ")
				-- _affiche(event, "BUG pilot seat separation event ")
			end

		elseif log_entry.type == "pilot land"  then
			env.info( "DCE_EventT_pilot_land A id: "..tostring(event.id))

			if event.initiator then
				if initiatorVec3 and initiatorVec3.x then
					--active fumigene
					-- local pilotVec3 = {
					-- 	x = initiatorVec3.x,
					-- 	-- y = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z }),
					-- 	y = initiatorVec3.y,
					-- 	z = initiatorVec3.z,
					-- }

					--inscrit position et name dans le log
					log_entry.initiatorMissionID = initiatorId
					log_entry.x = initiatorVec3.x
					log_entry.y = initiatorVec3.z
					log_entry.z = initiatorVec3.y

					local selected_distance = 9999999
					local selPilotEject = {}
					local ejectN = 0
					for n = 1, #tabEjection do
						if tabEjection[n] and tabEjection[n]["pos"] and tabEjection[n]["pos"].x and tabEjection[n]["pos"].vec3z then
                            if not initiatorVec3.x then
                                env.info("DCE_EvenT: pilotLand_I pb initiatorVec3.x nil")
                            end

							if initiatorVec3.x then
                                -- local distance = math.sqrt(math.pow(initiatorVec3.x - tabEjection[n]["pos"].vec3x, 2) + math.pow(initiatorVec3.z - tabEjection[n]["pos"].vec3z, 2))
								local distance = GetDistance({ x = initiatorVec3.x, y = initiatorVec3.z }, { x = tabEjection[n].pos.vec3x, y = tabEjection[n].pos.vec3z })
                                if distance < selected_distance and (not tabEjection[n].createdSoldier) then
                                    selected_distance = distance
                                    ejectN = n
                                end
                            end
                        else

							env.info("DCE_EventT_pilot_land DCE_ERROR pb tabEjection[n][pos].x nil, n: " .. n .. " total tabEjection " .. #tabEjection)
							_affiche(tabEjection[n], "C tabEjection[n] ")

							local locTime = timer.getTime()
							local logStr = "tabEjection = " .. TableSerialization(tabEjection, 0)
							local logFile = io.open( PathDCE .. "Debug\\tabEjection" .. "_" .. locTime .. "_" .. "tabEjection.lua", "w")
							if logFile then
								logFile:write(logStr)
								logFile:close()
							else
								env.info("DCE_EventT_pilot_land K: Failed to open log file for writing.")
							end

						end
					end

					env.info( "DCE_EventT_pilot_land L selected_distance: "..tostring(selected_distance))

					if selected_distance <= 8000 and ejectN ~= 0 then

						selPilotEject = tabEjection[ejectN]
						log_entry.pilotName = selPilotEject.pilotName
						log_entry.initiator = selPilotEject.initiator

						--on change la position, car le vent peut pousser le parachute de la mere vers la terre

						selPilotEject["pos"] = {
							vec3x = initiatorVec3.x,
							vec3y = initiatorVec3.y,
							vec3z = initiatorVec3.z,
							x = initiatorVec3.x,
							y = initiatorVec3.z,
							z = initiatorVec3.y,
							altiLand = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z }),
							surfaceType = land.getSurfaceType({x = selPilotEject.x, y = selPilotEject.z})

						}

						-- _affiche(selPilotEject, "D selPilotEject ")

						SumSoldierAliasPilot = SumSoldierAliasPilot + 1

						if selPilotEject.pilotName then
							selPilotEject.name = "Mis" ..
							campL.mission ..
								"_Pilot_" .. selPilotEject.pilotName .. "_Nb" .. tostring(SumSoldierAliasPilot)
						else
							selPilotEject.name = "Mis"..campL.mission.."_Pilot_"..selPilotEject.initiator.."_Nb"..tostring(SumSoldierAliasPilot)
						end

						selPilotEject.name = CleanName(selPilotEject.name)

						local distanceBase, baseName = ProxyBase(selPilotEject)
						if distanceBase then
							distanceBase = math.floor(distanceBase)
						else
							distanceBase = 0
						end
						env.info("DCE_EvenT: pilotLand_C G baseName "..tostring(baseName).." distanceBase "..tostring(distanceBase))

						--if distanceBase > 6000 and selPilotEject.SurfaceType ~= land.SurfaceType.WATER and selPilotEject.SurfaceType ~= land.SurfaceType.RUNWAY  then
							AddSoldierAliasPilot(selPilotEject)
                            selPilotEject.createdSoldier = true

                            --ajoute l'ejectedPilot dans la liste SAR, pour etre recupéré par le module SAR
                            selPilotEject = Add_MGRS_Chute(selPilotEject)
							if selPilotEject.MGRS_Chute then
								if ZoneSAR[selPilotEject.MGRS_Chute] == nil then
									ZoneSAR[selPilotEject.MGRS_Chute] = {}
								end
								table.insert(ZoneSAR[selPilotEject.MGRS_Chute], selPilotEject)
							end
						--end

						CheckImmediatSAR(selPilotEject)

					end
				end

				if initiatorSideName then
					log_entry.initiatorSideName = initiatorSideName
				end
				if targetSideName then
					log_entry.targetSideName = targetSideName
				end
			end

		elseif log_entry.type == "pilot dead"  then

			if event.initiator then
				-- local ptEventVec3 = event.initiator:getPoint()
				if initiatorVec3 and initiatorVec3.x then
					--TODO les reste n'est pas utilisé, pourquoi?
					local PilotVec3 = {
						x = initiatorVec3.x,
						y = land.getHeight({ x = initiatorVec3.x, y = initiatorVec3.z }),
						z = initiatorVec3.z,
					}
				end
			end

			if initiatorSideName then
				log_entry.initiatorSideName = initiatorSideName
			end
			if targetSideName then
				log_entry.targetSideName = targetSideName
			end

		-- miguel modification M18.d destroy Plane Landing CV
		elseif log_entry.type == "land" then									--hit event with initiator or any other event (excludes hit events without initiator, like collisions)

			if event.initiator then

                local playerName = event.initiator:getPlayerName()

				-- env.info("DCE_EventT land B " .. tostring(playerName))

				if event.place then
                    -- env.info("DCE_EventT land C place name: " .. tostring(event.place:getName()) .. " | place type: " .. tostring(event.place:getTypeName()))

					log_entry.place = event.place and event.place:getName() or "unknown"
					log_entry.placeTypeName = tostring(event.place:getTypeName())
					-- local baseCoalitionId = Airbase.getCoalition(event.place)
					log_entry.objCategory = initiatorObjCategory

					-- local initDesc = event.initiator:getDesc()
					local elementId = event.initiator:getID()
					local catEntry = elementId and Cache_UnitCategoryByGetID[elementId]
					local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)

					local placeDesc = event.place:getDesc()

					-- Airbase.Category = {
					-- 	AIRDROME = 0,
					-- 	HELIPAD = 1,
					-- 	SHIP = 2,
					-- }
					-- if event.place:getCategory() == Airbase.Category.SHIP    and not event.initiator:getPlayerName() then

					if not playerName then
                        -- env.info("DCE_EventT land D place category: " .. tostring(placeDesc.category) .. " | Airbase.Category.SHIP: " .. tostring(Airbase.Category.SHIP)
						-- .. " | isHelo: " .. tostring(isHelo))

						if env.mission.theatre ~= "Kola" then
							-- env.info("DCE_EventT land E theatre: " .. tostring(env.mission.theatre))

                            if placeDesc.category == Airbase.Category.SHIP then -- category ship
                                -- env.info(
                                    -- "DCE_EventT land F category ship detected, check if it's a Pedro and relaunch it if needed")

                                --relance un Pedro si c'est un Pedro qui se pose
                                if initiatorName and string.find(initiatorName, "Pedro") then
                                    -- env.info("DCE_EventT land G Pedro detected: " .. tostring(initiatorName))
                                    --["name"] = "Unit_Pedro_CVN-71 Theodore Roosevelt_1",
                                    -- local cvName = initiatorName

                                    -- cvName = cvName:gsub( "Unit_Pedro_", "")
                                    -- cvName, _ = cvName:match("([^,]+)_([^,]+)")
                                    local cvName = initiatorName:gsub("Unit_Pedro_", "")
                                    cvName = cvName:match("(.+)_") -- tout jusqu’au dernier underscore

                                    -- env.info("DCE_EventT A check cvName " .. tostring(cvName))

                                    --cherche le type d'helico et les parametres de store et autre à lui coller pour creer un autre Pedro identique
                                    if not TypePedroByCV[cvName] then
                                        for coalitionN, coalition in pairs(env.mission.coalition) do
                                            for countryN, state in pairs(coalition.country) do
                                                if state.helicopter then
                                                    for groupN, _group in pairs(state.helicopter.group) do
                                                        -- if _group.task == "Transport" and _group.name:find(cvName) and _group.name:find("Pedro") then
                                                        -- env.info("DCE_EventT B Check cvName Pedro " .. tostring(_group.name))
                                                        if _group.name:find(cvName) and _group.name:find("Pedro") then
                                                            -- env.info("DCE_EventT C found cvName Pedro " .. tostring(_group.name))
                                                            TypePedroByCV[cvName] = {
                                                                type = _group.units[1].type,
                                                                payload = _group.units[1].payload,
                                                                livery_id = _group.units[1].livery_id,
                                                                AddPropAircraft = _group.units[1].AddPropAircraft,
                                                                callsign = _group.units[1].callsign,
                                                            }
                                                            break
                                                        end
                                                    end
                                                end
                                            end
                                        end
                                    end

                                    if TypePedroByCV[cvName] then
                                        _affiche(TypePedroByCV[cvName], "TypePedroByCV[cvName]: ")
                                        NeedPedro(cvName, TypePedroByCV[cvName])
                                    else
                                        env.info("DCE_EventsT DCE_BUG Pedro introuvable initiatorName: " ..
                                        tostring(initiatorName) .. " cvName: " .. tostring(cvName))
                                    end
                                end

                                -- if initDesc.category == Unit.Category.HELICOPTER then
                                --     table.insert(despawn, event.initiator)
                                -- end
                                -- env.info("DCE_EventT land H despawn initiator: " .. tostring(initiatorName) .. " | isHelo: " .. tostring(isHelo))
                                -- if isHelo then
                                -- env.info("DCE_EventT land I despawn initiator: " .. tostring(initiatorName))
                                table.insert(despawn, event.initiator)
                                -- end

                                -- env.info("DCE_EventT land J place category: " ..  tostring(placeDesc.category) ..
                                -- " | Airbase.Category.HELIPAD: " .. tostring(Airbase.Category.HELIPAD))
                            elseif placeDesc.category == Airbase.Category.HELIPAD then -- category ship ??heing???
                                -- env.info( "DCE_EventT land K category helipad detected, check if it's a Pedro and relaunch it if needed")
                                table.insert(despawn, event.initiator)
                            end
							-- env.info("DCE_EventT land L end of ship check, isHelo: " .. tostring(isHelo))
                        else
							-- env.info("DCE_EventT land M theatre is Kola, despawn without check")
							table.insert(despawn, event.initiator)
						end

					end


					-- if initDesc.displayName then
					-- 	log_entry.initiator = initiatorName --store initiator name
					-- 	log_entry.type_name = event.initiator:getTypeName()

					-- 	log_entry.placeTypeName = CleanName(log_entry.placeTypeName)
					-- 	log_entry.placeCoalitionId = Airbase.getCoalition(event.place)
					-- 	log_entry.place = CleanName(log_entry.place)


                    if initiatorName then
                        log_entry.initiator = initiatorName --store initiator name
                        -- log_entry.type_name = event.initiator:getTypeName()

                        log_entry.placeTypeName = CleanName(log_entry.placeTypeName)
                        log_entry.placeCoalitionId = Airbase.getCoalition(event.place)
                        log_entry.place = CleanName(log_entry.place)
                    end

					if event.initiator.getTypeName then
						event.initiator:getTypeName()
					end

					if initiatorObjCategory == Object.Category.UNIT and playerName then			--initiator is a unit debug_ET01.h
						log_entry.pilotName = playerName
						log_entry.pilotName = log_entry.pilotName:gsub("['\"]", '')
					end

                   log_entry.initiatorMissionID = initiatorId --store ID

					-- local initPointVec3 = event.initiator:getPoint()
					if initiatorVec3 and initiatorVec3.x then
						log_entry.x = initiatorVec3.x
						log_entry.y = initiatorVec3.z
						log_entry.z = initiatorVec3.y
					end

					local life = event.initiator:getLife()							--get current life of unit
					local init_life = event.initiator:getLife0()							--get initial life of unit
					log_entry.health = math.ceil(100 / init_life * life)							--store unit health to log entry

					local healthTemp = {
						PilotName = playerName,
						typeEvent = log_entry.type,
						life = life,
						objSujet = event.initiator,
						health0 = init_life,
						health = log_entry.health,
					}

					timer.scheduleFunction(health1s, {healthTemp, event}, timer.getTime() + 1)

				end
			end

		elseif log_entry.type and ((log_entry.type == "hit" and event.initiator) or log_entry.type ~= "hit" ) then								--hit event with initiator or any other event (excludes hit events without initiator, like collisions)

			if event.initiator and initiatorObjCategory ~= 0 then																		--event has an initiator

                -- local initDesc = event.initiator:getDesc()
				local catEntry = initiatorId and Cache_UnitCategoryByGetID[initiatorId]
				local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)
				if event.initiator.getName then
					log_entry.initiator = initiatorName
				end

				if initiatorObjCategory == Object.Category.UNIT then										--initiator is a unit debug_ET01.h

					-- local unitCat = initDesc.category
					log_entry.pilotName = SafeGet(event.initiator, "getPlayerName")

					if log_entry.pilotName then
						log_entry.pilotName = CleanName(log_entry.pilotName)
					end

					if log_entry.type == "unit lost" and campL.SAR and campL.SAR.pilotEjected then
						if isHelo then
							if log_entry.initiator and EjectedPilotOnBoard[log_entry.initiator] then
								-- Itérer en boucle inversée pour supprimer des éléments dans une table indexée numériquement
								for i = #EjectedPilotOnBoard[log_entry.initiator], 1, -1 do
									local ejectedPilot_OB_name = EjectedPilotOnBoard[log_entry.initiator][i]

									-- Parcourir les pilotes éjectés dans la campagne
									for pilotN, ejectedPilot_camp in pairs(campL.SAR.pilotEjected) do
										if ejectedPilot_camp.name == ejectedPilot_OB_name then
											-- Marquer le pilote dans la campagne comme "mort"
											ejectedPilot_camp.status = "dead"
											-- Supprimer l'entrée de la table
											table.remove(EjectedPilotOnBoard[log_entry.initiator], i)
											break -- Sortir de la boucle interne car le pilote est déjà traité
										end
									end
								end
							end
						end
					end
				end

				--util uniquement pour les AFAC?
				if log_entry.type == "unit lost" and initiatorObjCategory and (initiatorObjCategory == Object.Category.STATIC or initiatorObjCategory == Object.Category.UNIT) then
					-- local victimMissionID = event.initiator:getID()
					if initiatorId and AFAC_targetStatus[initiatorId] then
						trigger.action.setUserFlag("targetDestroyed_Flag_" .. initiatorId, 1)
						AFAC_targetStatus[initiatorId] = nil
					end
				end

				if event.initiator.getID then
					log_entry.initiatorMissionID = initiatorId --store IDs
				end

				if initiatorSideName then
					log_entry.initiatorSideName = initiatorSideName
				end
				if targetSideName then
					log_entry.targetSideName = targetSideName
				end

			end


			if event.target then																			--event has a target

				-- Object.Category
				-- UNIT    1
				-- WEAPON  2
				-- STATIC  3
				-- BASE    4
				-- SCENERY 5
				-- Cargo   6

				if event.target.getName  then
					--Function also works with UNIT, STATIC, BASE
					log_entry.target = SafeGet(event.target, "getName") or ""

					if targetObjCategory == Object.Category.UNIT and event.target.getID and event.target.isExist and SafeGet(event.target, "isExist") then
						log_entry.targetMissionID = SafeGet(event.target, "getID")
					end

				else
					log_entry.target = ""
				end

				-- Group.Category = {
				-- 	AIRPLANE      = 0
				-- 	HELICOPTER    = 1
				-- 	GROUND        = 2
				-- 	SHIP          = 3
				-- 	TRAIN         = 4
				--   }

				if targetObjCategory and targetObjCategory == Object.Category.UNIT then												--target is a unit
					log_entry.targetPilotName = SafeGet(event.target, "getPlayerName")									--store player name
					-- local desc = event.target:getDesc()
                    -- local unitCat = desc.category
					local elementId = SafeGet(event.target, "getID")
					local catEntry = elementId and Cache_UnitCategoryByGetID[elementId]
					local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)

					if log_entry.type == "hit" then														--log entry is a hit event
						-- if unitCat and (unitCat == Unit.Category.AIRPLANE or unitCat == Unit.Category.HELICOPTER) then
						if isHelo then
							local life = event.target:getLife()														--get current life of unit
							local init_life = event.target:getLife0()															--get initial life of unit
							log_entry.health = math.ceil(100 / init_life * life)												--store unit health to log entry

							local healthTemp = {
								PilotName = log_entry.targetPilotName,
								typeEvent = log_entry.type,
								objSujet = event.target,
								life = life,
								health0 = init_life,
								health = log_entry.health,
							}

                            --ATTENTION  structurellement, c’est le même pattern que l’ancien tracking bombes (en beaucoup moins grave).
							--prevoir la même solution que pour les bombes (queue + scheduler unique) sera applicable.
							timer.scheduleFunction(health1s, {healthTemp, event}, timer.getTime() + 1)

							local posVec3 = event.target:getPoint()
							if posVec3 and posVec3.x then
								log_entry.x = posVec3.x
								log_entry.y = posVec3.z
								log_entry.z = posVec3.y

								local agl = posVec3.y - land.getHeight({x=posVec3.x, y = posVec3.z})
								log_entry.agl = agl
							end
						end
					end
				end
			end
		end

		--position des avions / helicos perdus : crash (point d'impact), kill / dead / unit lost (point de destruction)
		--lecture protegee, ne doit jamais empecher l'insertion de l'entree dans CustomLog
		if log_entry.type == "crash" or log_entry.type == "dead" or log_entry.type == "unit lost" or log_entry.type == "kill" then
			local victimObjCat = initiatorObjCategory
			if event.id == world.event.S_EVENT_KILL then victimObjCat = targetObjCategory end
			local okAir, errAir = pcall(AddAirLossPosition, log_entry, event, victimObjCat)
			if not okAir then env.info("DCE_AirLoss ERROR AddAirLossPosition " .. tostring(errAir)) end
		end

		--*********************insert CustomLog ********************
		--*********************insert CustomLog ********************
		table.insert(CustomLog, log_entry)
		--*********************insert CustomLog ********************
		--*********************insert CustomLog ********************

		--mission end
        if event.id == world.event.S_EVENT_MISSION_END then
            -- LOG DEBRIEF (temporaire) : chercher "DCE_DEBRIEF" dans dcs.log
            env.info("DCE_DEBRIEF 1 S_EVENT_MISSION_END recu")
            env.info("DCE_DEBRIEF 1 PathDCE = " .. tostring(PathDCE))
            env.info("DCE_DEBRIEF 1 PathDD = " .. tostring(PathDD))
            env.info("DCE_DEBRIEF 1 campL.path = " .. tostring(campL.path))
            env.info("DCE_DEBRIEF 1 campL.title = " .. tostring(campL.title))
            env.info("DCE_DEBRIEF 1 campL.DCEManagerExe = " .. tostring(campL.DCEManagerExe))
            --collect health of ships
            if campL.ShipHealth == nil then --table to store ship damage does not exist yet
                campL.ShipHealth = {} --create table to store ship damage
            end

            campL.ShipDamagedLast = {}                        --table to collect ship names that took new additional damage during this mission
            for coalition_name, coal in pairs(env.mission.coalition) do --iterate through coalitions in mission
                for country_n, country in pairs(coal.country) do --iterate through countries in coalitions
                    if country.ship then                      --country has ships
                        for group_n, group in pairs(country.ship.group) do --iterate through groups in ships
                            for unit_n, unit in pairs(group.units) do --iterate through units in group
                                local u = Unit.getByName(unit.name) --get unit
                                if u then                     --unit exists
                                    local health = u:getLife() --get current health of unit
                                    local health0 = campL.ShipHealth0
                                    [unit.name]               --get maximum health of unit
                                    local newhealth = math.floor(health / health0 * 100) --health percentage of ship

                                    if campL.ShipHealth[unit.name] then
                                        if newhealth < campL.ShipHealth[unit.name] - 5 then --new health is lower than previous health
                                            campL.ShipDamagedLast[unit.name] = true --mark that ship has taken new damage during this mission
                                        end
                                    else
                                        if newhealth < 100 then
                                            campL.ShipDamagedLast[unit.name] = true --mark that ship has taken new damage during this mission
                                        end
                                    end
                                    campL.ShipHealth[unit.name] = newhealth --store new health of ship
                                end
                            end
                        end
                    end
                end
            end

            campL.RunwayLife = RunwayLife

            env.setErrorMessageBoxEnabled(true) -- debug_ET02	n'affiche pas les messages d'error sauf à la fin de mission

            -- modification M35.d (d: info log) version ScriptsMod
            if campL.VersionPackageICM then
                env.info("DCE_VersionPackageICM  " .. tostring(campL.VersionPackageICM))
            end
            if campL.MissionFilename then
                env.info("DCE_MissionFilename  " .. tostring(campL.MissionFilename))
            end
            if campL.version then
                env.info("DCE_versionCampaign  " .. tostring(campL.version))
            end


            env.info("DCE_DEBRIEF 2 bloc navires passe, debut ecriture des fichiers")

            --export custom mission log
            local logStr = "events = " .. TableSerialization(CustomLog, 0)
            local logFile, logErr = io.open(PathDCE .. "MissionEventsLog.lua", "w")
            if logFile then
                logFile:write(logStr)
                logFile:close()
                env.info("DCE_DEBRIEF 3 OK " .. tostring(PathDCE) .. "MissionEventsLog.lua")
            else
                env.info("DCE_MissionEventsLog: Failed to open log file for writing. " .. tostring(logErr))
            end

            --export data for destroyed static objects (this is not tracked in DCS's debrief.log)
            local scenDescr = "--Destroyed scenery objects\n\n"
            local scenStr = "scen_log = " .. TableSerialization(scenLog, 0)
            local scenFile, scenErr = io.open(PathDCE .. "scen_destroyed.lua", "w")
            if scenFile then
                scenFile:write(scenStr)
                scenFile:close()
                env.info("DCE_DEBRIEF 3 OK " .. tostring(PathDCE) .. "scen_destroyed.lua")
            else
                env.info("DCE_scen_destroyed: Failed to open log file for writing. " .. tostring(scenErr))
            end


            if campL.debugTraceability then
                campL.debugTraceability = {}
            end
            if campL.Briefing_text then
                campL.Briefing_text = ""
            end

            --export camp stats file
            local campStr = "campL = " .. TableSerialization(campL, 0)
            local campFile, campErr = io.open(PathDCE .. "camp_status.lua", "w")
            if campFile then
                campFile:write(campStr)
                campFile:close()
                env.info("DCE_DEBRIEF 3 OK " .. tostring(PathDCE) .. "camp_status.lua")
            else
                env.info("DCE_camp_status: Failed to open log file for writing. " .. tostring(campErr))
            end

            --export zoneSAR file
            local SAR_Str = "zoneSAR = " .. TableSerialization(ZoneSAR, 0)
            local SAR_File, SAR_Err = io.open(PathDCE .. "zoneSAR.lua", "w")
            if SAR_File then
                SAR_File:write(SAR_Str)
                SAR_File:close()
                env.info("DCE_DEBRIEF 3 OK " .. tostring(PathDCE) .. "zoneSAR.lua")
            else
                env.info("DCE_zoneSAR: Failed to open log file for writing. " .. tostring(SAR_Err))
            end


            --export eventIdTotal
            if campL.debug then
                local fileStr = "scen_log = " .. TableSerialization(eventIdTotal, 0)
                local fileFile = io.open(PathDCE .. "Debug\\" .. "eventIdTotal.lua", "w")
                if fileFile then
                    fileFile:write(fileStr)
                    fileFile:close()
                else
                    env.info("DCE_eventIdTotal: Failed to open log file for writing.")
                end

                fileStr = "EWR_optionPlayer = " .. TableSerialization(EWR_optionPlayer, 0)
                fileFile = io.open(PathDCE .. "Debug\\" .. "EWR_optionPlayer.lua", "w")
                if fileFile then
                    fileFile:write(fileStr)
                    fileFile:close()
                else
                    env.info("DCE_EWR_optionPlayer: Failed to open log file for writing.")
                end


                -- fileStr = "Cache_UnitCategoryByGetID = " .. TableSerialization(Cache_UnitCategoryByGetID, 0)
                -- fileFile = io.open(PathDCE .. "Debug\\" .. "Cache_UnitCategoryByGetID.lua", "w")
                -- if fileFile then
                --     fileFile:write(fileStr)
                --     fileFile:close()
                -- else
                --     env.info("DCE_EWR_optionPlayer: Failed to open log file for writing.")
                -- end

				fileStr = "EjectedPaths = " .. TableSerialization(EjectedPaths, 0)
				fileFile = io.open(PathDCE .. "Debug\\" .. "EjectedPaths.lua", "w")
				if fileFile then
					fileFile:write(fileStr)
					fileFile:close()
				else
					env.info("DCE_EjectedPaths: Failed to open log file for writing.")
				end
            end

            -- os.execute('start "EventPath" cmd  /k "c: & cd '..path..' & call \Init\\path.bat && pause"')

			--Launch external LUA environment to evaluate debrief.log, update campaign status files and generate the next campaign mission
			if campL.DCEManagerExe and campL.DCEManagerExe ~= "" then
				--Mission generee par DCE_Manager : il reprend la main sur le debriefing.
				--Les chemins voyagent en slashes normaux dans campL (TableSerialization
				--n'echappe pas les antislashs), on les reconvertit juste avant l'appel.
				local exe = string.gsub(campL.DCEManagerExe, "/", "\\")

				--Le slash final doit sauter AVANT la conversion : un antislash juste avant
				--le guillemet fermant serait pris pour un echappement et casserait l'argument.
				local savedGames = string.gsub(campL.path, "[/\\]+$", "")
				savedGames = string.gsub(savedGames, "/", "\\")

				local cmdDCEM = 'start "" "' .. exe .. '" --debrief "' .. campL.title ..
					'" --saved-games "' .. savedGames .. '"'
				env.info("DCE_DEBRIEF 4 appel DCE_Manager : " .. cmdDCEM)
				local retDCEM = os.execute(cmdDCEM)
				env.info("DCE_DEBRIEF 5 retour os.execute : " .. tostring(retDCEM))
			else
				--Ancien fonctionnement : console DOS + luae.exe.
				env.info("DCE_DEBRIEF 4 pas de campL.DCEManagerExe : ancien fonctionnement (console DOS)")
				os.execute('start "Debriefing" cmd  /k "set \"DCSDIR=%cd%\" &  ' ..
					PathDD ..
					' & cd ' ..
					PathDCE ..
					' & call \"%DCSDIR%\\bin\\luae.exe\" ..\\..\\..\\ScriptsMod.' ..
					campL.VersionPackageICM .. '\\DEBRIEF_Master.lua"')
			end
        elseif event.id == world.event.S_EVENT_HIT then
            if event.target and event.initiator then
                if targetObjCategory == Object.Category.SCENERY and event.target.getDesc then
                    local lifePourcent = 0
                    local initPointVec3 = event.target:getPoint()
                    local scenaryName = event.target:getName()

                    local hitTemp = {
                        scenaryName = scenaryName,
                        initiator = initiatorName,
                        lifePourcent = lifePourcent,
                        x = initPointVec3.x,
                        y = initPointVec3.z,
                        z = initPointVec3.y,
                        event = "S_EVENT_HIT",

                    }

                    -- Ajoute à la file d'attente au lieu d'appeler directement
                    table.insert(hit1sQueue, hitTemp)
                    if not hit1sQueueTimerId then
                        hit1sQueueTimerId = timer.scheduleFunction(processhit1sQueue, nil, timer.getTime() + 0.1)
                    end
                end
            end
        elseif event.id == world.event.S_EVENT_DEAD then
            if event.initiator then
                if initiatorObjCategory == 5 then --if initiator is a scenery object
                    local scenaryName = initiatorName

                    if scenLog[scenaryName] and initiatorVec3 then
                        -- local initPointVec3 = event.initiator:getPoint()				--get point of dead scenery object
                        scenLog[scenaryName].x = initiatorVec3.x
                        scenLog[scenaryName].y = initiatorVec3.z
                        scenLog[scenaryName].z = initiatorVec3.y
                        scenLog[scenaryName].event = "S_EVENT_DEAD"
                        local initDesc = event.initiator:getDesc() --debug ET01
                        if initDesc then
                            scenLog[scenaryName].Desc = initDesc
                        end
                    end
                end
            end
        elseif event.id == world.event.S_EVENT_UNIT_LOST then
            if event.initiator then
                if initiatorObjCategory == 5 then --if initiator is a scenery object
                    local scenaryName = initiatorName

                    if scenLog[scenaryName] and initiatorVec3 then
                        -- local initPointVec3 = event.initiator:getPoint()				--get point of dead scenery object
                        scenLog[scenaryName].x = initiatorVec3.x
                        scenLog[scenaryName].y = initiatorVec3.z
                        scenLog[scenaryName].z = initiatorVec3.y

                        scenLog[scenaryName].event = "S_EVENT_UNIT_LOST"

                        local initDesc = event.initiator:getDesc() --debug ET01
                        if initDesc then
                            scenLog[scenaryName].Desc = initDesc
                        end
                    end
                end
            end
        elseif event.id == world.event.S_EVENT_KILL then
            if event.initiator then
                if initiatorObjCategory == 5 then --if initiator is a scenery object
                    local scenaryName = initiatorName

                    if scenLog[scenaryName] and initiatorVec3 then
                        -- local initPointVec3 = event.initiator:getPoint()				--get point of dead scenery object
                        scenLog[scenaryName].x = initiatorVec3.x
                        scenLog[scenaryName].y = initiatorVec3.z
                        scenLog[scenaryName].z = initiatorVec3.y

                        scenLog[scenaryName].event = "S_EVENT_KILL"

                        local initDesc = event.initiator:getDesc() --debug ET01
                        if initDesc then
                            scenLog[scenaryName].Desc = initDesc
                        end
                    end
                end
            end
        elseif event.id == world.event.S_EVENT_REFUELING then
            -- env.info("DCE_EventT_Refuel START_A "..tostring(event.initiator))

            local uid, uName, fuelMassMax, playerName

            if event.initiator then
                local desc = event.initiator:getDesc()
                -- Détection si c'est un tanker
                if desc and desc.attributes and desc.attributes.Tankers then
                    env.info("DCE_EventT_Refuel: START_C initiator est un TANKER, recherche du receveur...")

                    local tanker = event.initiator
                    local tankerPosVec3 = tanker:getPoint()
                    local minDist = 99999
                    local closestUnit = nil

                    -- Récupère la coalition du tanker
                    local tankerCoalitionId = tanker:getCoalition()
                    local coalitionSide = tankerCoalitionId == coalition.side.BLUE and coalition.side.BLUE or
                    coalition.side.RED

                    -- Parcours uniquement les groupes aériens de la coalition du tanker
                    local groups = coalition.getGroups(coalitionSide, Group.Category.AIRPLANE)
                    for _, group in ipairs(groups) do
                        for i = 1, group:getSize() do
                            local unit = group:getUnit(i)
                            if unit and unit:isExist() and unit ~= tanker then
                                local posVec3 = unit:getPoint()
                                local dx = posVec3.x - tankerPosVec3.x
                                local dz = posVec3.z - tankerPosVec3.z
                                local dist = math.sqrt(dx * dx + dz * dz)
                                -- On ne prend que l’unité la plus proche à moins de 200m et en vol
                                if dist < 200 and unit:inAir() then
                                    if dist < minDist then
                                        minDist = dist
                                        closestUnit = unit
                                        tankerToPlane[tanker:getID()] =
                                        closestUnit   -- Enregistre la relation tanker -> receveur
                                    end
                                end
                            end
                        end
                    end

                    if closestUnit then
                        env.info("DCE_EventT_Refuel: START_D Avion receveur trouvé: " .. closestUnit:getName())
                        uid = closestUnit:getID()
                        uName = closestUnit:getName()
                        desc = closestUnit:getDesc()
                        fuelMassMax = desc and desc.fuelMassMax or 0

                        if not refuelStartByUnit[uid] then
                            refuelStartByUnit[uid] = {
                                uName = uName,
                                fuelMassMax = fuelMassMax,
                                fuel_init_pourcent = event.initiator:getFuel(),
                                unit_lbs = true,
                                unit_kg = false,
                                obj_unit = closestUnit, -- Ajout de l'objet unité pour référence
                            }
                            env.info("DCE_EventT_Refuel: START_D2 ")
                        else
                            refuelStartByUnit[uid].start_time = timer.getTime()
                            env.info("DCE_EventT_Refuel: START_D3 ")
                        end
                    else
                        env.info("DCE_EventT_Refuel: START_E Aucun receveur trouvé à proximité du tanker.")
                    end
                else
                    -- Sinon, comportement normal (initiator = receveur)
                    uid = initiatorId
                    uName = initiatorName
                    fuelMassMax = desc and desc.fuelMassMax or 0
                    if not refuelStartByUnit[uid] then
                        refuelStartByUnit[uid] = {
                            uName = uName,
                            fuel_init_pourcent = event.initiator:getFuel(),
                            fuelMassMax = fuelMassMax,
                            unit_lbs = true,
                            unit_kg = false,
                            obj_unit = event.initiator, -- Ajout de l'objet unité pour référence
                        }
                        env.info("DCE_EventT_Refuel: START_F1 ")
                    else
                        refuelStartByUnit[uid].start_time = timer.getTime()
                        env.info("DCE_EventT_Refuel: START_F2 ")
                    end
                end

                env.info("DCE_EventT_Refuel START_G -----------------==================> uid: " ..
                tostring(uid) .. " / uName: " .. tostring(uName))

                if refuelStartByUnit[uid].obj_unit.getPlayerName then
                    playerName = refuelStartByUnit[uid].obj_unit:getPlayerName()
                end

                refuelStartByUnit[uid].status = "REFUELING"

                -- trigger.action.outTextForUnit(uid, "S_EVENT_REFUELING "..tostring(uName).." "..tostring(playerName), 20)

                if not refuelProgressTimerId then
                    -- env.info("DCE_EventT_Refuel START_G ")
                    refuelProgressTimerId = timer.scheduleFunction(CheckRefuelProgress, nil, timer.getTime() + 0.01)
                end
            end
        elseif event.id == world.event.S_EVENT_REFUELING_STOP then
            -- env.info("DCE_EventT_Refuel STOP_A S_EVENT_REFUELING_STOP")

            if event.initiator and event.initiator.getID and event.initiator.getFuel and event.initiator.isExist and event.initiator:isExist() then
                local tanker_uid = initiatorId
                local plane_obj
                local uid

                if tankerToPlane[tanker_uid] then
                    plane_obj = tankerToPlane[tanker_uid]
                    uid = plane_obj:getID()
                    tankerToPlane[tanker_uid] = nil
                    -- env.info("DCE_EventT_Refuel STOP_B1 tankerToPlane[uid] found on en deduit LE_Plane: " .. tostring(uid))
                else
                    plane_obj = event.initiator
                    uid = tanker_uid
                    -- env.info("DCE_EventT_Refuel STOP_B2 tankerToPlane not found: c est donc LR_Plane " .. tostring(uid))
                end

                if refuelStartByUnit[uid] and refuelStartByUnit[uid].fuel_init_pourcent then
                    local fuelBefore = refuelStartByUnit[uid].fuel_init_pourcent

                    if fuelBefore then
                        local fuelAfter = plane_obj:getFuel()

                        -- env.info("DCE_EventT_Refuel STOP_D1 uid: " .. tostring(uid) .. " / fuelBefore: " .. tostring(fuelBefore).. " / fuelAfter: " .. tostring(fuelAfter))

                        local fuelTransferred = fuelAfter - fuelBefore
                        local fuelMassMax = refuelStartByUnit[uid].fuelMassMax
                        local fuelTransferredKg = math.floor(fuelTransferred * fuelMassMax)
                        local fuelTransferredLbs = math.floor(fuelTransferredKg * 2.20462 + 0.5)
                        local fuelAfterKg = fuelAfter * fuelMassMax
                        local fuelTotalLbs = math.floor(fuelAfterKg * 2.20462 + 0.5)

                        refuelStartByUnit[uid].status = "REFUELING_STOP"

                        local playerName = plane_obj.getPlayerName and plane_obj:getPlayerName() or nil

                        if playerName then
                            trigger.action.outTextForUnit(uid,
                                string.format("Total: %.0f lbs, fuel transferred: %.0f lbs", fuelTotalLbs,
                                    fuelTransferredLbs), 30)

                            env.info(
                            "DCE_EventT_Refuel outTextForUnit Stop for unit -----------------==================> " ..
                            string.format("(outText_All) Total: %.0f lbs, fuel transferred: %.0f lbs", fuelTotalLbs,
                                fuelTransferredLbs))
                        end
                    end
                end
                -- Le timer s'arrêtera tout seul si plus personne ne ravitaille (voir CheckRefuelProgress)
            end
        elseif event.id == world.event.S_EVENT_SHOT then
            local weapon = event.weapon
            if weapon and weapon.getDesc and weapon.isExist and weapon:isExist() then
                local desc = weapon:getDesc()
                if desc and desc.category == Weapon.Category.BOMB then
                    trackBomb(weapon, desc, event.initiator)
                end
            end
        elseif event.id == world.event.S_EVENT_TAKEOFF then
            local groupName = "inc_" .. timer.getTime()
            if event.initiator and event.initiator.getGroup then
                local group = event.initiator:getGroup()
                if group and group.getName then
                    groupName = group:getName()
                    -- flightName est maintenant le nom du groupe d'avion
                end
            end

            if not SatusGroupAircraft[groupName] then
                SatusGroupAircraft[groupName] = {
                    ["spawn"] = false,
                    ["takeoff"] = false,
                    ["landing"] = false,
                    ["waypoints"] = {}, -- suivi des waypoints
                    -- ["currentWP"] = 1, -- index du waypoint à atteindre
                }
            end

            SatusGroupAircraft[groupName]["takeoff"] = true
        elseif event.id == world.event.S_EVENT_LAND then
            local groupName = "inc_" .. timer.getTime()
            if event.initiator and event.initiator.getGroup then
                local group = event.initiator:getGroup()
                if group and group.getName then
                    groupName = group:getName()
                    -- flightName est maintenant le nom du groupe d'avion
                end
            end

            if not SatusGroupAircraft[groupName] then
                SatusGroupAircraft[groupName] = {
                    ["spawn"] = false,
                    ["takeoff"] = false,
                    ["landing"] = false,
                }
            end

            SatusGroupAircraft[groupName]["landing"] = true
        end

end


world.addEventHandler(eventHandlerDCE)


--collect initial health of ships
if campL.ShipHealth0 == nil then													--table does not exist yet
	campL.ShipHealth0 = {}													--create table
end
for coalition_name,coal in pairs(env.mission.coalition) do														--iterate through coalitions in mission
	for country_n,country in pairs(coal.country) do														--iterate through countries in coalitions
		if country.ship then													--country has ships
			for group_n,group in pairs(country.ship.group) do													--iterate through groups in ships
				for unit_n,unit in pairs(group.units) do													--iterate through units in group
					local u = Unit.getByName(unit.name)													--get unit
					if u then													--unit exists
						local health = u:getLife()													--get current health of unit
						campL.ShipHealth0[unit.name] = health													--store initial ship health
					end
				end
			end
		end
	end
end

--apply ship damage
if campL.ShipHealth then													--table with ship health exists
	for name,health_stored in pairs(campL.ShipHealth) do														--iterate through ships in table
		if health_stored < 66 and campL.ShipHealth0[name] > 10 then											--health is less than 100% and ship has more than 10 health points (do not do for exteremly small boats)
			local u = Unit.getByName(name)													--get unit
			if u then													--unit exists
				local counter = 1
				repeat
					local h = u:getLife()													--get current health of unit
					local h0 = campL.ShipHealth0[name]													--get maximum health of unit
					local health_current = math.floor(h / h0 * 100)											--store health percentage of ship
					local pointVec3 = u:getPoint()													--get position of ship
					local power = h0 / 100													--explosive power is relatve to ship strenght
					--trigger.action.outText(counter .. " / Name: " .. name .. " / Power: " ..power .. " / Health: " .. health_current, 1)	--DEBUG
					trigger.action.explosion(pointVec3, power)													--apply explosion
					counter = counter + 1													--counter to prevent runaway repeat
				until health_current < health_stored + 5 or counter > 100										--repeat until ship health reaches dieserd level or for a maximum of 100 times
			end
		end
	end
end

-- modification M18.c despawn/destroy Plane on BaseAirStart
local function CheckRtbAirbase()

	-- BaseAirStart = {
		-- ['BA Wahda'] = {
			-- coalition = "blue"
			-- x = 00549355,
			-- y = -00892454,
			-- elevation = 0,
			-- airdromeId = nil,
			-- ATC_frequency = "0",
			-- BaseAirStart = true,
		-- },
	-- }

	if campL.BaseAirStart then
		for base_name, base in pairs(campL.BaseAirStart) do
			if not base.side and base.coalition then base.side = base.coalition end
			if env.mission.coalition[base.side] then
				for country_n, country in pairs(env.mission.coalition[base.side].country) do
					if country.plane then
						for group_n,group in ipairs(country.plane.group) do
							local groupAero = Group.getByName(group.name)
							if groupAero then
								for n=1  , #group.units do
									local unitAero = groupAero:getUnit(n)
									if unitAero and unitAero ~= nil and unitAero:isActive() and unitAero:inAir() then
										local unitAeroPointVec3 = unitAero:getPoint()
										local unitAeroFuel = unitAero:getFuel()
										local alti = unitAeroPointVec3.y - base.elevation
										if alti <= 1000 and unitAeroFuel <= 0.75 then

											-- local distance = math.floor(math.sqrt(math.pow(base.x - unitAeroPointVec3.x, 2) + math.pow(base.y - unitAeroPointVec3.z, 2)))
											local distance = math.floor(GetDistance(base, { x = unitAeroPointVec3.x, y = unitAeroPointVec3.z }))

											if distance <= 20000 then

												env.info( "DCE_CheckRtbAirbase despawn/destroy BaseAirStart "..tostring(group.units[n].name)
													.." ||Alti: "..tostring(alti)
													.." ||Fuel: "..tostring(unitAeroFuel)
													.." ||distance: "..tostring(distance)
												)
												unitAero:destroy()

											end
										end
									end
								end
							end
						end
					end
				end
			else
				env.info( "DCE_INFO : ***WARNING***, the AIRSTART base "..tostring(base_name).." does not have a declared coalition and therefore cannot despawn aircraft arriving at its level. ")
			end
		end
	end

	return timer.getTime() + 30

end




-------------------------------------------------
-- DESPAWN DES IA POSEES (porte-avions, FARP, et tout aerodrome sur Kola : evite les collisions au sol)
-- Les avions sont mis en file par S_EVENT_LAND (plus haut dans ce fichier) et detruits ici toutes les 30 s.
-- [DESPAWN-2] apres la destruction d'un avion pose sur un AERODROME, son groupe est verifie 2 s plus tard :
--   s'il ne reste QUE des avions vivants EN VOL (les abattus ne comptent pas, ils ne sont plus dans le groupe),
--   ils recoivent un plan simple : position actuelle -> Land sur ce meme aerodrome.
--   Raison : sur aerodrome l'ailier IA suit son leader jusqu'au toucher ; si le leader est supprime pendant
--   l'approche de l'ailier, celui-ci garde son cap et part tout droit.
--   S'il reste un avion du groupe au sol (despawn a venir), on ne touche a rien : sa propre destruction refera la verification.
--   Porte-avions et FARP : rien ne change (pas de re-tache).
-- LOGS : chercher "DCE_DESPAWN" dans dcs.log ; pour les couper : DESPAWN_LOG = false
--   D1 = avion detruit | D2 = verification du groupe prevue | D3 = re-tache posee | D4 = pas de re-tache (et pourquoi)
--   Les erreurs ("DCE_DESPAWN ERREUR") restent toujours visibles.
-- Pour couper la re-tache (retour a l'ancien comportement) : DESPAWN_RETASK = false
-------------------------------------------------
local DESPAWN_LOG = true
local DESPAWN_RETASK = true
local DESPAWN_AIRDROME_DIST = 5000 --distance max (m) entre l'avion detruit et l'aerodrome retenu

local function dlog(code, txt)
	if DESPAWN_LOG then env.info("DCE_DESPAWN " .. code .. " " .. txt) end
end

--aerodrome (pas navire, pas FARP) le plus proche du point vec3, a moins de DESPAWN_AIRDROME_DIST ; nil sinon
local function despawnNearestAirdrome(p)
	local best = nil
	local bestD2 = DESPAWN_AIRDROME_DIST * DESPAWN_AIRDROME_DIST
	local list = world.getAirbases()
	for i = 1, #list do
		local ab = list[i]
		if ab and ab:isExist() then
			local d = ab:getDesc()
			if d and d.category == Airbase.Category.AIRDROME then
				local q = ab:getPoint()
				local dx = q.x - p.x
				local dz = q.z - p.z
				local d2 = dx * dx + dz * dz
				if d2 < bestD2 then
					best = ab
					bestD2 = d2
				end
			end
		end
	end
	return best
end

--verifie le groupe et re-tache les avions encore en vol (arg = { nom du groupe, nom de l'aerodrome })
local function retaskSurvivorsBody(arg)
	local gName = arg[1]
	local abName = arg[2]
	local grp = Group.getByName(gName)
	if not (grp and grp:isExist()) then
		dlog("D4", gName .. " : groupe disparu (tous poses ou detruits), rien a faire")
		return
	end

	local units = grp:getUnits()
	local nAir, nGround, lead = 0, 0, nil
	for i = 1, #units do
		local u = units[i]
		if u and u:isExist() then
			if u:getPlayerName() then
				dlog("D4", gName .. " : groupe avec joueur, pas de re-tache")
				return
			end
			if u:inAir() then
				nAir = nAir + 1
				lead = lead or u
			else
				nGround = nGround + 1
			end
		end
	end
	if nAir == 0 then
		dlog("D4", gName .. " : plus aucun avion en vol")
		return
	end
	if nGround > 0 then
		dlog("D4", gName .. " : " .. nGround .. " avion(s) encore au sol (despawn a venir), re-tache reportee")
		return
	end

	local ab = Airbase.getByName(abName)
	if not (ab and ab:isExist()) then
		dlog("D4", gName .. " : aerodrome " .. tostring(abName) .. " introuvable")
		return
	end

	local p = lead:getPoint()
	local v = lead:getVelocity()
	local spd = math.sqrt(v.x * v.x + v.z * v.z)
	if spd < 120 then spd = 120 end
	local q = ab:getPoint()
	local dist = math.floor(math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2))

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
						speed = spd,
						speed_locked = true,
						ETA_locked = false,
						task = { id = "ComboTask", params = { tasks = {} } },
					},
					[2] = {
						type = "Land",
						action = "Landing",
						airdromeId = ab:getID(),
						x = q.x,
						y = q.z,
						alt = q.y,
						alt_type = "BARO",
						speed = spd,
						speed_locked = true,
						ETA_locked = false,
						task = { id = "ComboTask", params = { tasks = {} } },
					},
				},
			},
		},
	}
	grp:getController():setTask(mission)
	dlog("D3", gName .. " : " .. nAir .. " avion(s) en vol re-tache(s) -> Land sur " .. abName .. " (" .. dist .. " m)")
end

local function retaskSurvivors(arg)
	local ok, err = pcall(retaskSurvivorsBody, arg)
	if not ok then env.info("DCE_DESPAWN ERREUR re-tache " .. tostring(arg and arg[1]) .. " : " .. tostring(err)) end
end

--detruit un avion pose ; retourne nom du groupe et nom de l'aerodrome si une verification du groupe est utile
local function despawnOneBody(u)
	if not (u and u.isExist and u:isExist()) then
		dlog("D1", "unite deja disparue, rien a detruire")
		return nil
	end
	local uName = u:getName()
	local grp = u:getGroup()
	local gName = grp and grp:getName()
	local ab = nil
	if DESPAWN_RETASK and gName then
		ab = despawnNearestAirdrome(u:getPoint())
	end
	u:destroy()
	if ab then
		dlog("D1", tostring(uName) .. " detruit (aerodrome " .. ab:getName() .. ")")
		return gName, ab:getName()
	end
	dlog("D1", tostring(uName) .. " detruit (porte-avions / FARP / pas d'aerodrome proche)")
	return nil
end

local function despawnIA()
	local list = despawn
	despawn = {}    --vide avant le traitement : un S_EVENT_LAND pendant le traitement n'est pas perdu
	local toCheck = {} --un seul controle par groupe
	for n = 1, #list do
		local ok, gName, abName = pcall(despawnOneBody, list[n])
		if not ok then
			env.info("DCE_DESPAWN ERREUR " .. tostring(gName))
		elseif gName then
			toCheck[gName] = abName
		end
	end
	for gName, abName in pairs(toCheck) do
		dlog("D2", gName .. " : verification des survivants dans 2 s")
		timer.scheduleFunction(retaskSurvivors, { gName, abName }, timer.getTime() + 2)
	end
	return timer.getTime() + 30
end

timer.scheduleFunction(CheckRtbAirbase, nil, timer.getTime() + 5)

timer.scheduleFunction(despawnIA, nil, timer.getTime() + 10)

timer.scheduleFunction(updateTrackedBombs, {}, timer.getTime() + 0.2)

timer.scheduleFunction(purgeAirById, nil, timer.getTime() + 120)

--traces des joueurs pour le debriefing (voir bloc "TRACES DES JOUEURS" plus haut dans le fichier)
local okFT, errFT = pcall(FlightTracks.start)
if not okFT then env.info("DCE_FlightTracks ERREUR au demarrage : " .. tostring(errFT)) end

env.info("DCE_EventT END OF LOADING EventsTracker script ")

