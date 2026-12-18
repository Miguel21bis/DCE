--=======================================================================================
-- TestMissions\TEST_Ailier.lua   (lu par BAT_TestMission.lua)
-- Mission de test « ailier intercepteur » (Kola), demande de l'agent InGame V2.
--
-- Paires d'intercepteurs ROUGES, copiées d'un vrai intercepteur de la dernière mission (Active/last_Mission.lua) :
-- même emport, même carburant, même livrée, task "Intercept", lateActivation, hidden, départ TakeOffParking.
-- Chaque groupe est activé par son flag (901..918) : c'est le script InGame qui lève les flags.
--
-- Routes :
--   R2  = route actuelle des intercepteurs, inchangée : WP1 TakeOffParking, WP2 Turning Point (~1,4 km)
--   RL  = R2 + WP3 (100 km, 6000 m) + WP4 (décalé de 30 km, 6000 m) + WP5 Land sur la même base (2000 m)
--   AIR = départ en vol à 30 km de la base (3000 m) puis WP1 (100 km) -> WP2 (décalé 30 km) -> Land
-- La direction du WP à 100 km : à l'opposé de la base ennemie la plus proche.
--=======================================================================================

-- réglages du test
local SIDE = "red"
local TYPE_21 = "vwv_mig21mf"
local TYPE_17 = "vwv_mig17f"

local RL_DIST = 100000				-- m : WP à 100 km de la base
local RL_SHIFT = 30000				-- m : second WP décalé de 30 km
local RL_ALT = 6000					-- m BARO
local LAND_ALT = 2000				-- m BARO (point Land)
local LEG_SPEED = 200				-- m/s : vitesse des points ajoutés (= vitesse des points Land des vols DCE ordinaires de la campagne)
local AIR_DIST = 30000				-- m : départ en vol à 30 km de la base
local AIR_ALT = 3000				-- m BARO

-- groupes : nom, route, type, flag, airdromeId de la base
-- les paires R2 / RL à comparer (E/EL, E2/E2L, G/GL) sont sur la même base
local GROUPS = {
	-- sans plan GCI
	{ name = "TEST_A_Temoin",        route = "RL",  type = TYPE_21, flag = 901, base = 10 },
	{ name = "TEST_A17_Temoin",      route = "RL",  type = TYPE_17, flag = 902, base = 18 },
	{ name = "TEST_B_SwitchProche",  route = "RL",  type = TYPE_21, flag = 903, base = 12 },
	{ name = "TEST_C_SwitchLoin",    route = "RL",  type = TYPE_21, flag = 904, base = 28 },
	{ name = "TEST_D_SetTaskRTB",    route = "RL",  type = TYPE_21, flag = 905, base = 33 },
	{ name = "TEST_H_Air",           route = "AIR", type = TYPE_21, flag = 906, base = 10 },
	{ name = "TEST_K_Despawn",       route = "RL",  type = TYPE_21, flag = 907, base = 12 },
	{ name = "TEST_K17_Despawn",     route = "RL",  type = TYPE_17, flag = 908, base = 19 },
	-- avec plan GCI posé par script (comparaison R2 / RL)
	{ name = "TEST_E_PlanGCI",       route = "R2",  type = TYPE_21, flag = 909, base = 28 },
	{ name = "TEST_EL_PlanGCI",      route = "RL",  type = TYPE_21, flag = 910, base = 28 },
	{ name = "TEST_E2_Switch_n1",    route = "R2",  type = TYPE_21, flag = 911, base = 33 },
	{ name = "TEST_E2_Switch_n2",    route = "R2",  type = TYPE_21, flag = 912, base = 30 },
	{ name = "TEST_E2L_Switch_n1",   route = "RL",  type = TYPE_21, flag = 913, base = 33 },
	{ name = "TEST_E2L_Switch_n2",   route = "RL",  type = TYPE_21, flag = 914, base = 30 },
	{ name = "TEST_E2_Switch17",     route = "R2",  type = TYPE_17, flag = 915, base = 19 },
	{ name = "TEST_E2L_Switch17",    route = "RL",  type = TYPE_17, flag = 916, base = 19 },
	{ name = "TEST_G_ResetAilier",   route = "R2",  type = TYPE_21, flag = 917, base = 10 },
	{ name = "TEST_GL_ResetAilier",  route = "RL",  type = TYPE_21, flag = 918, base = 10 },
}


-- cap du WP à 100 km pour une base : opposé à la base ennemie la plus proche (0° = nord s'il n'y en a pas)
local function outboundHeading(TM, base)
	local enemy = TM.NearestEnemyBase(base, SIDE)
	if not enemy then
		TM.Log("TEST_Ailier warning: no enemy base found, heading 0 for " .. tostring(base.name))
		return 0
	end
	local h = TM.Heading(enemy, base)		-- de l'ennemi vers notre base = on s'éloigne de l'ennemi
	return h
end

-- ajoute WP à 100 km, WP décalé de 30 km, Land sur la base
local function addLongLegAndLand(TM, group, base, heading)
	local p1 = TM.Offset(base, heading, RL_DIST)
	local p2 = TM.Offset(p1, heading + 90, RL_SHIFT)
	TM.AddPoint(group, { x = p1.x, y = p1.y, alt = RL_ALT, alt_type = "BARO", speed = LEG_SPEED })
	TM.AddPoint(group, { x = p2.x, y = p2.y, alt = RL_ALT, alt_type = "BARO", speed = LEG_SPEED })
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
end

-- départ en vol : WP1 = point d'apparition (Turning Point), avions côte à côte, cap vers le WP suivant
local function setAirStart(TM, group, base, heading)
	local spawn = TM.Offset(base, heading, AIR_DIST)
	local wp1 = TM.MakePoint({
		x = spawn.x, y = spawn.y, alt = AIR_ALT, alt_type = "BARO", speed = LEG_SPEED,
		ETA = 0, ETA_locked = true, speed_locked = true,
	})
	group.route.points = { wp1 }
	group.x = spawn.x
	group.y = spawn.y

	local headingRad = math.rad(heading)
	for i, u in ipairs(group.units) do
		local pos = TM.Offset(spawn, heading + 90, (i - 1) * 150)		-- 150 m entre les avions
		u.x = pos.x
		u.y = pos.y
		u.alt = AIR_ALT
		u.alt_type = "BARO"
		u.speed = LEG_SPEED
		u.heading = headingRad
		u.psi = -headingRad
		u.parking = nil
		u.parking_id = nil
	end
end


TestMission = {
	name = "Ailier",
	description = "Paires d'intercepteurs rouges, activees par flag (901-918) par DCE_TestAilier.lua. Voir Debug/TestMission_Ailier_report.txt",
	theatre = "Kola",
	startTime = 36000,						-- 10:00
	scripts = {								-- dans cet ordre, au démarrage
		"DCE_Util_Common.lua",
		"DCE_TestAilier.lua",
	},

	Build = function(TM)
		local headingByBase = {}

		for _, def in ipairs(GROUPS) do
			-- base
			local base = TM.FindBase(def.base)
			if not base then TM.Stop("airdromeId " .. def.base .. " not found (db_airbases / last_Mission)") end
			if base.side and base.side ~= SIDE then
				TM.Stop("base " .. tostring(base.name) .. " (airdromeId " .. def.base .. ") is " .. tostring(base.side) .. ", not " .. SIDE)
			end
			TM.ForceAirportSide(def.base, SIDE)

			-- modèle : intercepteur de ce type, de préférence sur cette base
			local tpl = TM.FindTemplate(SIDE, "Intercept", def.type, def.base)
			if not tpl then TM.Stop("no " .. SIDE .. " Intercept " .. def.type .. " in Active/last_Mission.lua to copy") end
			local tplWp1 = tpl.group.route.points[1]
			local note = "template: " .. tostring(tpl.group.name) .. " (groupId " .. tostring(tpl.group.groupId) .. ", airdromeId " .. tostring(tplWp1 and tplWp1.airdromeId) .. ")"
			if not (tplWp1 and tplWp1.airdromeId == def.base) then
				TM.Log("TEST_Ailier: no " .. def.type .. " template on airdromeId " .. def.base .. ", using " .. tostring(tpl.group.name))
			end

			-- copie exacte : 2 avions, leader High, ailier Average
			local g = TM.CopyGroup(tpl.group, def.name, 2)
			g.units[1].skill = "High"
			g.units[2].skill = "Average"

			if not headingByBase[def.base] then headingByBase[def.base] = outboundHeading(TM, base) end
			local heading = headingByBase[def.base]

			if def.route == "R2" then
				TM.SetTakeOffBase(g, base)
				-- route du modèle, inchangée (2 points)

			elseif def.route == "RL" then
				TM.SetTakeOffBase(g, base)
				addLongLegAndLand(TM, g, base, heading)

			elseif def.route == "AIR" then
				setAirStart(TM, g, base, heading)
				addLongLegAndLand(TM, g, base, heading)

			else
				TM.Stop("unknown route " .. tostring(def.route) .. " for " .. def.name)
			end

			TM.AddGroup(SIDE, tpl.countryId, tpl.countryName, "plane", g, {
				airdromeId = def.base,
				baseName = base.name,
				note = "route " .. def.route .. "   heading " .. string.format("%.0f", heading) .. "   " .. note,
			})
			TM.AddFlagActivation(g, def.flag)
		end
	end,
}
