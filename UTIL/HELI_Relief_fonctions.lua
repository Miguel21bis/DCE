--=======================================================================================
-- BLOC 1 : remplace toute la fonction "local function HeliSpawnFix(...)"
--=======================================================================================

-- relief max (m) autour d'un point ; s'il est illisible, une seule alerte par base dans le bug log
local reliefBaseLogged = {}
local function heliReliefAround(baseName, x, y)
	local relief, why = nil, "UTIL_Relief.lua non charge"
	if ReliefAround then
		relief, why = ReliefAround(camp.theatre, x, y, HELI_RAYON_GRILLE)
	end
	if not relief and not reliefBaseLogged[baseName] then
		reliefBaseLogged[baseName] = true
		AddLog("AtoFP HELI relief illisible pour un depart en vol pres de |" .. tostring(baseName) .. "| : " .. tostring(why))
	end
	return relief
end

-- Appelee par spawnOn (ATO_FP_40_Spawn.lua) : helico prevu au sol mais finalement mis en vol (parking plein, pont trop tard...).
-- Le depart en vol est au-dessus de sa base : altitude = relief max autour + ORBIT_MARGE, en BARO.
-- Relief inconnu ou trop haut pour ce type : on ne touche a rien (spawnOn garde son altitude habituelle).
function AtoFP.HeliSpawnOnRelief(fl, waypoints)
	local info = heliInfo[fl]
	if info and info.spawnAlt then return end			-- deja calcule par HeliSpawnFix
	if HeliBaseIsCarrier(fl.base) then return end		-- en mer : pas de relief

	local relief = heliReliefAround(fl.base, waypoints[1]["x"], waypoints[1]["y"])
	if not relief then return end

	local ceiling = HeliCeiling(fl.type)
	local alt = math.ceil(relief + ORBIT_MARGE)
	if alt > ceiling then return end

	if not info then
		info = { ceiling = ceiling }
		heliInfo[fl] = info
	end
	info.spawnAlt = alt
	waypoints[1]["alt"] = alt
	waypoints[1]["alt_type"] = "BARO"
end

-- Apres WpAttackPrep : altitude du Spawn en vol des helicopters IA (et du Departure qui le suit : meme altitude, meme type BARO)
local function HeliSpawnFix(res, flight, f, role, altRole, is_helicopter, pn, w, waypoints)
	if not is_helicopter then return end
	local fl = flight[f]

	-- Departure juste apres un spawn en vol : WpTypesSpeeds recopie l'altitude du spawn, mais WpAltitudeLand
	-- marque tout Departure d'helico en RADIO (hauteur sol) : on lui redonne le meme type que le spawn (BARO)
	if fl.route[w].id == "Departure" and w > 1 and heliInfo[fl] and heliInfo[fl].spawnAlt then
		waypoints[w]["alt"] = waypoints[w - 1]["alt"]
		waypoints[w]["alt_type"] = waypoints[w - 1]["alt_type"]
		return
	end

	if fl.route[w].id ~= "Spawn" or w ~= 1 then return end
	if fl.player or fl.client or fl.task == "SAR" then return end		-- joueurs/clients : jamais en vol ; SAR : sa propre logique d'alerte
	if not waypoints[1] or waypoints[1]["type"] ~= "Turning Point" then return end

	local ceiling = HeliCeiling(fl.type)
	local info = { ceiling = ceiling }
	heliInfo[fl] = info

	local base = db_airbases[fl.base]
	local baseRelief = HeliBaseRelief(fl.base)
	local relief, relocate

	if HeliBaseIsCarrier(fl.base) then
		relief = baseRelief or 0								-- en mer : pas de relief
	else
		local around = heliReliefAround(fl.base, waypoints[1]["x"], waypoints[1]["y"])
		if around and around + ORBIT_MARGE <= ceiling then
			relief = around
		elseif baseRelief and base and base.x and base.y then
			relief = baseRelief									-- repli : le spawn est ramene au-dessus de la base
			relocate = { x = base.x, y = base.y }
		else
			return												-- aucune donnee : spawn inchange (deja signale par heliReliefAround)
		end
	end

	local alt = math.ceil(relief + ORBIT_MARGE)
	if alt > ceiling then alt = ceiling end

	waypoints[1]["alt"] = alt
	waypoints[1]["alt_type"] = "BARO"
	info.spawnAlt = alt
	info.relocate = relocate
end


--=======================================================================================
-- BLOC 2 : remplace toute la fonction "local function HeliFinish(...)"
--=======================================================================================

-- Avant FlightInsertInMission : Custom_Altitude sur wp1 (spawn en vol, helicopters IA) + objectif trop haut signale
local function HeliFinish(flight, f, p, sideName, group, groupName, groupRTB, isHumain, is_helicopter, baseIsCarrier)
	if not is_helicopter then return end
	local fl = flight[f]
	local info = heliInfo[fl] or {}
	local ceiling = info.ceiling or HeliCeiling(fl.type)
	local wp1 = group.route.points[1]

	local airStart = wp1 ~= nil and wp1["type"] == "Turning Point" and wp1["action"] == "Turning Point"

	if airStart and not fl.client and not fl.player and wp1["task"] and wp1["task"]["params"] and wp1["task"]["params"]["tasks"] then
		local task_entry = {
			["enabled"] = true,
			["auto"] = false,
			["id"] = "WrappedAction",
			["number"] = #wp1["task"]["params"]["tasks"] + 1,
			["params"] =
			{
				["action"] = {
					["id"] = "Script",
					["params"] = {
						["command"] = string.format("Custom_Altitude(%s, nil, %s)", quote(groupName), tostring(1)),
					},
				},
			},
		}
		table.insert(wp1["task"]["params"]["tasks"], task_entry)
	end

	-- objectif au-dessus du plafond du type : signale (pas interdit pour l'instant)
	local tgt = fl.target
	if tgt and tgt.elevation and tgt.elevation > ceiling then
		local key = tostring(fl.type) .. "|" .. tostring(fl.target_name)
		if not heliObjLogged[key] then
			heliObjLogged[key] = true
			AddLog("AtoFP HELI objectif au-dessus du plafond : " .. tostring(fl.target_name) .. " elevation " .. tostring(tgt.elevation) .. " m > plafond " .. tostring(ceiling) .. " m (" .. tostring(fl.type) .. ")")
		end
	end
end
