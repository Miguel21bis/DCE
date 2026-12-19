--=======================================================================================
-- TestMissions\TEST_Ailier.lua   (lu par BAT_TestMission.lua)
-- Mission de test « ailier intercepteur » (Kola), demande de l'agent InGame V6 (échange de bases).
-- Repart de la V4 avec l'option 35 ; seule l'affectation des bases change.
--
-- 18 paires d'intercepteurs ROUGES, une base imposée par groupe (par son nom dans db_airbases).
-- Deux types : vwv_mig21mf (mod) et MiG-21Bis (module officiel DCS).
--   vwv_mig21mf : copie d'un vrai intercepteur de la dernière mission (Active/last_Mission.lua)
--   MiG-21Bis   : même copie, puis type, emport et livrée repris d'un MiG-21Bis posé dans la campagne ou dans
--                 base_mission.miz (sinon emport MIG21BIS_PAYLOAD et livrée par défaut)
-- Commun : task "Intercept", lateActivation, hidden, skill High / Average, départ TakeOffParkingHot,
--          option 35 (échange de position dans la formation) au WP1.
-- Activation par flag (901..918) ; flag 999 = fin de mission. C'est le script InGame qui lève les flags.
--
-- Route (RL, comme la V4) : WP1 TakeOffParkingHot, WP2 Turning Point (~1,4 km, celui du modèle),
--                           WP3 à 40 km (4000 m), WP4 décalé de 15 km (4000 m), WP5 Land sur la même base
-- USE_RUNWAY_POINTS = true remet les points à 10 Nm dans l'axe de piste (rassemblement et approche).
--
-- Une base introuvable, ambiguë ou inutilisable arrête la génération (on ne change pas de base sans accord).
-- Une base non rouge passe ROUGE dans cette mission (indiqué dans le rapport).
--=======================================================================================

-- réglages du test
local SIDE = "red"
local TYPE_VWV = "vwv_mig21mf"
local TYPE_BIS = "MiG-21Bis"

local RL_DIST = 40000				-- m : WP à 40 km de la base
local RL_SHIFT = 15000				-- m : second WP décalé de 15 km
local RL_ALT = 4000					-- m BARO
local LAND_ALT = 2000				-- m BARO (point Land)
local LEG_SPEED = 200				-- m/s : vitesse des points ajoutés et du point Land (= celle des Land des vols DCE ordinaires)
local END_FLAG = 999				-- flag de fin de mission

-- points à 10 Nm dans l'axe de piste (V5) : désactivés en V6
local USE_RUNWAY_POINTS = false
local NM = 1852						-- m
local ASSEMBLE_DIST = 10 * NM		-- point de rassemblement : 10 Nm de la piste
local ASSEMBLE_OFFSET = 30			-- ° d'écart avec le cap de décollage (piste au 180 -> point au 150 ou au 210)
local ASSEMBLE_AGL = 1500			-- m au-dessus de l'aérodrome
local APPROACH_DIST = 10 * NM		-- point d'approche : 10 Nm avant la piste, dans l'axe
local APPROACH_AGL = 900			-- m au-dessus de l'aérodrome
local APPROACH_SPEED = 150			-- m/s

-- option IA 35 « échange de position dans la formation autorisé » sur le WP1
-- SWAP_DEFAULT = valeur pour tous les groupes ; un groupe peut la changer avec swap = true / false dans GROUPS
local SWAP_DEFAULT = true
local SWAP_OPTION = 35
local SWAP_LABEL = "Allow formation position swap"

-- emport MiG-21Bis de secours : air-air standard (2 x R-3S, réservoir central 490 l), carburant interne plein
local MIG21BIS_PAYLOAD = {
	["pylons"] = {
		[1] = { ["CLSID"] = "{R-3S}" },
		[3] = { ["CLSID"] = "{PTB_490_MIG21}" },
		[5] = { ["CLSID"] = "{R-3S}" },
	},
	["fuel"] = 2280,
	["flare"] = 40,
	["chaff"] = 18,
	["gun"] = 100,
}

-- groupes : nom, type, flag, base (nom de l'aérodrome, retrouvé dans db_airbases) ; swap = option 35 (sinon SWAP_DEFAULT)
local GROUPS = {
	-- les ordres de retour sur les bases « mauvaises »
	{ name = "TEST_D_SetTaskRTB_n1",     type = TYPE_VWV, flag = 907, base = "Ivalo" },
	{ name = "TEST_D_SetTaskRTB_n2",     type = TYPE_VWV, flag = 908, base = "Alakurtti" },
	{ name = "TEST_D_SetTaskRTB_n3",     type = TYPE_VWV, flag = 909, base = "Murmansk" },
	{ name = "TEST_D_SetTaskRTB_n4",     type = TYPE_VWV, flag = 910, base = "Banak" },
	{ name = "TEST_D_SetTaskRTB_n5",     type = TYPE_VWV, flag = 911, base = "Kirkenes" },
	{ name = "TEST_D_SetTaskRTB_n6",     type = TYPE_VWV, flag = 912, base = "Kilpyavr" },
	-- les témoins (aucun ordre) sur des bases où les groupes D réussissaient
	{ name = "TEST_A_Temoin_n1",         type = TYPE_VWV, flag = 901, base = "Afrikanda" },
	{ name = "TEST_A_Temoin_n2",         type = TYPE_VWV, flag = 902, base = "Koshka Yavr" },
	{ name = "TEST_A_Temoin_n3",         type = TYPE_VWV, flag = 903, base = "Bardufoss" },
	{ name = "TEST_A21B_Temoin_n1",      type = TYPE_BIS, flag = 904, base = "Olenya" },
	{ name = "TEST_A21B_Temoin_n2",      type = TYPE_BIS, flag = 905, base = "Severomorsk-1" },
	{ name = "TEST_A21B_Temoin_n3",      type = TYPE_BIS, flag = 906, base = "Bodo" },
	-- les ordres de retour sur des bases où les témoins se posaient
	{ name = "TEST_D21B_SetTaskRTB_n1",  type = TYPE_BIS, flag = 913, base = "Andoya" },
	{ name = "TEST_D21B_SetTaskRTB_n2",  type = TYPE_BIS, flag = 914, base = "Monchegorsk" },
	{ name = "TEST_D21B_SetTaskRTB_n3",  type = TYPE_BIS, flag = 915, base = "Severomorsk-3" },
	-- inchangés (contrôle de reproductibilité)
	{ name = "TEST_DS_SetTaskSol",       type = TYPE_VWV, flag = 916, base = "Jokkmokk" },
	{ name = "TEST_D300_SetTask_n1",     type = TYPE_VWV, flag = 917, base = "Kallax" },
	{ name = "TEST_D300_SetTask_n2",     type = TYPE_VWV, flag = 918, base = "Kemi Tornio" },
}

-- sonde exécutée au démarrage avant chaque script et après le dernier (voir dcs.log, lignes "[TEST probe]") :
-- dit si BingoPlaneTab existe déjà, et quelles variables globales DCE / Bingo / Fuel sont présentes
local PROBE = [[
local found = {}
for k, v in pairs(_G) do
	if type(k) == "string" and (string.find(k, "Bingo") or string.find(k, "^DCE") or string.find(k, "Fuel") or string.find(k, "GCI")) then
		found[#found + 1] = k .. "(" .. type(v) .. ")"
	end
end
table.sort(found)
env.info("[TEST probe] " .. TM_PROBE_LABEL .. " : BingoPlaneTab = " .. type(BingoPlaneTab) .. " ; globals : " .. table.concat(found, ", "))
]]


-- aérodrome utilisable : vrai aérodrome (pas FARP, pas porte-avions, pas de départ en vol forcé),
-- connu de warehouses, au moins 2 places de parking si la campagne le précise
-- retour : true, ou false + raison
local function checkAirbase(name, b)
	if b.helipadId or b.unitname then return false, "not an airfield (FARP / ship)" end
	if b.BaseAirStart then return false, "BaseAirStart (air start forced)" end
	if b.inactive then return false, "inactive" end
	if not b.x or not b.y or b.x > 9999999 then return false, "no position" end
	if b.LimitedParkNb and b.LimitedParkNb < 2 then return false, "LimitedParkNb " .. b.LimitedParkNb .. " (< 2 parking slots)" end
	if not (warehouses and warehouses.airports and warehouses.airports[b.airdromeId]) then return false, "not in warehouses" end
	return true
end

-- cap du WP à 40 km : opposé à la base ennemie la plus proche (0° = nord s'il n'y en a pas)
local function outboundHeading(TM, base)
	local enemy = TM.NearestEnemyBase(base, SIDE)
	if not enemy then return 0 end
	return TM.Heading(enemy, base)
end

-- route après le WP1 : [rassemblement], WP à 40 km, WP décalé de 15 km, [approche], Land
-- retourne un petit texte pour le rapport
local function buildRoute(TM, group, base, heading)
	local elev = base.elevation or 0
	local rw
	if USE_RUNWAY_POINTS then
		local pts = group.route.points
		for i = #pts, 2, -1 do pts[i] = nil end		-- le WP2 du modèle (base + 1 km) est remplacé
		rw = TM.ActiveRunway(base, heading)
		local hdgA = (rw.hdg + ASSEMBLE_OFFSET) % 360
		local hdgB = (rw.hdg - ASSEMBLE_OFFSET) % 360
		rw.hdgAssemble = hdgA
		if TM.AngleDiff(hdgB, heading) < TM.AngleDiff(hdgA, heading) then rw.hdgAssemble = hdgB end
		local pAssemble = TM.Offset(rw, rw.hdgAssemble, ASSEMBLE_DIST)
		TM.AddPoint(group, { name = "Assemble", x = pAssemble.x, y = pAssemble.y, alt = elev + ASSEMBLE_AGL, alt_type = "BARO", speed = LEG_SPEED })
	end

	local p1 = TM.Offset(base, heading, RL_DIST)
	local p2 = TM.Offset(p1, heading + 90, RL_SHIFT)
	TM.AddPoint(group, { x = p1.x, y = p1.y, alt = RL_ALT, alt_type = "BARO", speed = LEG_SPEED })
	TM.AddPoint(group, { x = p2.x, y = p2.y, alt = RL_ALT, alt_type = "BARO", speed = LEG_SPEED })

	if USE_RUNWAY_POINTS then
		local pApproach = TM.Offset(rw, rw.hdg + 180, APPROACH_DIST)
		TM.AddPoint(group, { name = "Approach", x = pApproach.x, y = pApproach.y, alt = elev + APPROACH_AGL, alt_type = "BARO", speed = APPROACH_SPEED })
	end

	TM.AddPoint(group, {
		name = "Land",
		type = "Land",
		action = "Landing",
		x = base.x,
		y = base.y,
		alt = LAND_ALT,
		alt_type = "BARO",
		speed = LEG_SPEED,
		speed_locked = true,
		ETA_locked = false,
		airdromeId = base.airdromeId,
	})

	if rw then
		return string.format("   runway %s %03.0f (%s), assemble %03.0f", tostring(rw.name or "?"), rw.hdg, rw.source, rw.hdgAssemble)
	end
	return ""
end

-- modèle MiG-21Bis : un MiG-21Bis posé dans la campagne (dernière mission) ou dans base_mission.miz
-- ordre : rouge Intercept (de préférence sur la base), rouge n'importe quelle tâche, puis n'importe quel camp
local function findBisTemplate(TM, airdromeId)
	return TM.FindTemplate(SIDE, "Intercept", TYPE_BIS, airdromeId)
		or TM.FindTemplate(SIDE, nil, TYPE_BIS, airdromeId)
		or TM.FindTemplate(nil, nil, TYPE_BIS, airdromeId)
end

-- les avions du groupe deviennent des MiG-21Bis (module officiel).
-- Avec un modèle MiG-21Bis : type, emport, livrée et propriétés de ses avions.
-- Sans modèle : type, MIG21BIS_PAYLOAD, livrée par défaut.
-- Le reste (task, route, activation, noms, ids) reste celui de l'intercepteur copié.
local function makeMiG21Bis(TM, group, bisTpl)
	for i, u in ipairs(group.units) do
		u.type = TYPE_BIS
		if bisTpl then
			local src = bisTpl.group.units[i] or bisTpl.group.units[1]
			u.payload = TM.DeepCopy(src.payload)
			u.livery_id = src.livery_id
			u.AddPropAircraft = TM.DeepCopy(src.AddPropAircraft or {})
		else
			u.payload = TM.DeepCopy(MIG21BIS_PAYLOAD)
			u.livery_id = nil				-- les livrées vwv n'existent pas pour le MiG-21Bis : livrée par défaut
			u.AddPropAircraft = {}
		end
	end
end


TestMission = {
	name = "Ailier",
	description = "V6 : 18 paires d'intercepteurs rouges (vwv_mig21mf et MiG-21Bis), bases echangees, option 35 au WP1, activees par flag (901-918), fin de mission par le flag 999, par DCE_TestAilier.lua. Voir Debug/TestMission_Ailier_report.txt",
	theatre = "Kola",
	startTime = 36000,						-- 10:00
	scripts = {								-- uniquement ceux-ci, dans cet ordre, au démarrage
		"DCE_Util_Common.lua",
		"DCE_TestAilier.lua",
	},
	probe = PROBE,

	Build = function(TM)
		-- 1. les bases : retrouvées par leur nom, toutes différentes et utilisables, sinon arrêt
		local errors = {}
		local byBase = {}
		for _, def in ipairs(GROUPS) do
			local id, nameOrErr = TM.FindAirdromeByName(def.base)
			if not id then
				errors[#errors + 1] = def.name .. " : " .. nameOrErr
			else
				local ok, why = checkAirbase(nameOrErr, db_airbases[nameOrErr])
				if not ok then
					errors[#errors + 1] = def.name .. " : " .. nameOrErr .. " (airdromeId " .. id .. ") not usable : " .. why
				elseif byBase[id] then
					errors[#errors + 1] = def.name .. " : " .. nameOrErr .. " (airdromeId " .. id .. ") already used by " .. byBase[id]
				else
					byBase[id] = def.name
					def.airdromeId = id
					def.baseName = nameOrErr
				end
			end
		end
		if #errors > 0 then
			for _, e in ipairs(errors) do TM.Log("TEST_Ailier base error: " .. e, true) end
			TM.Stop(#errors .. " airbase problem(s), nothing changed (see log) : " .. errors[1])
		end

		-- 2. les groupes
		for _, def in ipairs(GROUPS) do
			local base = TM.FindBase(def.airdromeId)
			if not base then TM.Stop("airdromeId " .. def.airdromeId .. " not found (db_airbases)") end

			local extra = ""
			if base.side ~= SIDE then extra = extra .. "   airbase forced RED (was " .. tostring(base.side) .. ")" end
			TM.ForceAirportSide(def.airdromeId, SIDE)

			-- modèle : intercepteur vwv_mig21mf, de préférence sur cette base
			local tpl = TM.FindTemplate(SIDE, "Intercept", TYPE_VWV, def.airdromeId)
			if not tpl then TM.Stop("no " .. SIDE .. " Intercept " .. TYPE_VWV .. " in Active/last_Mission.lua to copy") end
			local tplWp1 = tpl.group.route.points[1]
			local note = "template: " .. tostring(tpl.group.name) .. " (groupId " .. tostring(tpl.group.groupId) .. ", airdromeId " .. tostring(tplWp1 and tplWp1.airdromeId) .. ")"

			-- copie : 2 avions, leader High, ailier Average
			local g = TM.CopyGroup(tpl.group, def.name, 2)
			g.units[1].skill = "High"
			g.units[2].skill = "Average"
			if def.type == TYPE_BIS then
				local bisTpl = findBisTemplate(TM, def.airdromeId)
				makeMiG21Bis(TM, g, bisTpl)
				if bisTpl then
					note = note .. ", " .. TYPE_BIS .. " payload/livery from " .. tostring(bisTpl.group.name) .. " (" .. bisTpl.source .. ")"
				else
					note = note .. ", " .. TYPE_BIS .. " with default payload (no MiG-21Bis found in last_Mission / base_mission)"
					TM.Log("TEST_Ailier warning: no MiG-21Bis template found, default payload used for " .. def.name)
				end
			end

			-- départ parking moteur tournant, puis route RL
			TM.SetTakeOffBase(g, base)
			g.route.points[1].type = "TakeOffParkingHot"
			g.route.points[1].action = "From Parking Area Hot"

			local heading = outboundHeading(TM, base)
			local rwText = buildRoute(TM, g, base, heading)

			-- option 35 sur le WP1 (posée ou retirée, indépendamment de la dernière mission de la campagne)
			local swap = SWAP_DEFAULT
			if def.swap ~= nil then swap = def.swap end
			def.swap = swap
			TM.SetPointOption(g, 1, SWAP_OPTION, swap and true or nil, SWAP_LABEL)

			TM.AddGroup(SIDE, tpl.countryId, tpl.countryName, "plane", g, {
				airdromeId = def.airdromeId,
				baseName = def.baseName,
				note = "route RL   Land speed " .. LEG_SPEED .. " m/s   option 35 " .. (swap and "ON" or "OFF") .. "   heading " .. string.format("%.0f", heading) .. rwText .. extra .. "   " .. note,
			})
			TM.AddFlagActivation(g, def.flag)
		end

		-- 3. fin de mission
		TM.AddFlagEndMission(END_FLAG)
	end,

	-- contrôle sur la mission relue depuis le fichier final : les 18 groupes, leur base et l'option 35
	-- remplit aussi le résumé en tête du rapport (nom, groupId, type, flag, base, airdromeId, option 35)
	Check = function(mis, TM)
		local byName = {}
		for _, side in pairs(mis.coalition) do
			for _, country in pairs(side.country or {}) do
				for _, g in pairs(country.plane and country.plane.group or {}) do
					byName[g.name] = g
				end
			end
		end

		TM.Summary[#TM.Summary + 1] = string.format("%-24s %-8s %-12s %-5s %-24s %-11s %s", "group", "groupId", "type", "flag", "base", "airdromeId", "option 35")
		local problems = {}
		for _, def in ipairs(GROUPS) do
			local g = byName[def.name]
			if not g then
				problems[#problems + 1] = def.name .. " missing"
			else
				local has = TM.HasPointOption(g, 1, SWAP_OPTION, true)
				local wp1 = g.route.points[1]
				if has ~= def.swap then problems[#problems + 1] = def.name .. " option 35 " .. tostring(has) .. " (expected " .. tostring(def.swap) .. ")" end
				if wp1.airdromeId ~= def.airdromeId then problems[#problems + 1] = def.name .. " WP1 airdromeId " .. tostring(wp1.airdromeId) end
				local units = g.units or {}
				if #units ~= 2 or units[1].name ~= def.name .. "-1" or units[2].name ~= def.name .. "-2" then
					problems[#problems + 1] = def.name .. " unit names"
				end
				TM.Summary[#TM.Summary + 1] = string.format("%-24s %-8s %-12s %-5s %-24s %-11s %s", def.name, tostring(g.groupId), tostring(units[1] and units[1].type),
					tostring(def.flag), def.baseName, tostring(def.airdromeId), has and "YES" or "no")
			end
		end
		if #problems > 0 then return table.concat(problems, " ; ") end
		TM.Summary[#TM.Summary + 1] = "checked on the final mission file : " .. #GROUPS .. " groups, option 35 as expected"
		return nil
	end,
}
