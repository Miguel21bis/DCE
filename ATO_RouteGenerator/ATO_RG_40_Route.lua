--ATO_RG_40_Route.lua
--GetRoute : point d'entrée des routes, autres tâches, bordures et menaces de la route
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_40_Route.lua"] = "1.2.0"
-------------------------------------------------------------------------------------------------------

local assemblePlanePtDist = RouteGen.assemblePlanePtDist
local assembleHeliPtDist = RouteGen.assembleHeliPtDist
local planeJoinMinDist = RouteGen.planeJoinMinDist
local heliJoinMinDist = RouteGen.heliJoinMinDist
local heliJoinMaxDist = RouteGen.heliJoinMaxDist
local planeOverflyLimit = RouteGen.planeOverflyLimit
local heliOverflyLimit = RouteGen.heliOverflyLimit
local getRouteContext = RouteGen.getRouteContext
local findPathCtx = RouteGen.findPathCtx
local buildStrikeRoute = RouteGen.buildStrikeRoute


-------------------------------------------------------------------------------------------------------
-- RAVITAILLEURS ET NUAGES
-- Les patterns Refueling (waypoints "Station") sont placés hors de l'épaisseur des couches nuageuses.
--   Couches : fichier DCS Config/Effects/clouds.lua (lu une seule fois),
--             sinon table preset de DC_Weather.lua (globales CloudPresetsDCE / CloudPresetNameDCE).
--   L'altitude du targetlist (target.alt) est prioritaire : elle ne change que si elle est dans un nuage,
--   ou s'il faut faire de la place aux autres patterns du même lieu (échelonnement, jusqu'à 4 niveaux).
--   Si c'est impossible : le pattern va dans la couche la moins dense (coverage le plus faible).
--   Aucun math.random ici : même graine = même mission.
--   Journal : Debug/TankerClouds.log (réécrit à chaque génération) + une ligne console par lieu.
-------------------------------------------------------------------------------------------------------
local CLOUD_MARGE = 300				-- m gardés au-dessus et au-dessous de chaque couche
local TANKER_ECART = 300			-- m minimum entre deux patterns d'un même lieu
local TANKER_PAS = 152.4			-- m : altitudes essayées par pas de 500 ft
local TANKER_ALT_MIN = 600			-- m MSL
local TANKER_ALT_MAX = 10000		-- m MSL
local TANKER_GROUPE_DIST = 10000	-- m : cibles Refueling à moins de cette distance = même lieu (échelonnement)

local dcsCloudPresets = nil			-- presets lus dans clouds.lua de DCS (une seule lecture par lancement)
local dcsCloudTried = false			-- lecture déjà tentée (réussie ou non)
local cloudState = nil				-- couches actives de la mission en cours : { key, layers, source }
local tankerGroupCache = {}			-- [clé du groupe] = { [nom de la cible] = altitude }
local tankerSoloLogged = {}			-- cibles sans altitude déjà signalées dans le journal
local tankerErrorLogged = false
local tankerLogLines = {}			-- lignes du journal Debug/TankerClouds.log (génération en cours)


-- journal dédié, toujours écrit (même sans mode debug) ; console = true : aussi affiché dans la fenêtre
local function tankerLog(msg, console)
	tankerLogLines[#tankerLogLines + 1] = os.date("%H:%M:%S") .. " " .. tostring(msg)
	local f = io.open("Debug/TankerClouds.log", "w")
	if f then
		f:write(table.concat(tankerLogLines, "\n") .. "\n")
		f:close()
	end
	if console then print(msg) end
end


-- chemin de Config/Effects/clouds.lua dans l'installation DCS, ou nil
local function cloudsFilePath()
	local roots = {}
	roots[1] = rawget(_G, "pathDCS")
	roots[2] = os.getenv("pathDCS")
	if camp then
		roots[3] = camp.pathDCS
		roots[4] = camp.path_dcs
	end
	if arg and type(arg[-1]) == "string" then
		local exe = string.gsub(arg[-1], "\\", "/")
		roots[5] = string.match(exe, "^(.*)bin/[^/]+%.exe$")			-- ...\bin\luae.exe -> racine DCS
	end

	for i = 1, 5 do
		local r = roots[i]
		if type(r) == "string" and r ~= "" then
			r = string.gsub(r, "\\", "/")
			if not string.find(r, "/$") then r = r .. "/" end
			local path = r .. "Config/Effects/clouds.lua"
			local f = io.open(path, "r")
			if f then
				f:close()
				return path
			end
		end
	end
	return nil
end


-- lit clouds.lua dans un environnement à part : la fonction de traduction _() et les globales du fichier
-- (clouds, deepcopy, cloudsTechnique) n'existent que dans env, rien n'est écrit dans les globales de DCE
local function loadDcsClouds(path)
	local env = {
		_ = function(s) return s end,
		setmetatable = setmetatable,
		getmetatable = getmetatable,
		next = next,
		type = type,
		pairs = pairs,
		ipairs = ipairs,
	}

	local chunk, err
	if setfenv then
		chunk, err = loadfile(path)
		if chunk then setfenv(chunk, env) end
	else
		chunk, err = loadfile(path, "t", env)
	end
	if not chunk then return nil, err end

	local ok, err2 = pcall(chunk)
	if not ok then return nil, err2 end

	if type(env.clouds) ~= "table" or type(env.clouds.presets) ~= "table" then
		return nil, "no clouds.presets table"
	end
	return env.clouds.presets
end


-- base de la mission ramenée dans la plage du preset (DCS fait la même chose : "clamped")
local function clampBase(base, altMin, altMax)
	if altMin and altMax and altMin >= 0 and altMax >= altMin then
		if base < altMin then base = altMin end
		if base > altMax then base = altMax end
	end
	return base
end


-- couches actives (m MSL) d'un preset de clouds.lua : DCS décale toutes les couches pour que la 1re commence à la base
local function layersFromDcs(p, base)
	local list = {}
	if type(p.layers) ~= "table" or not p.layers[1] or not p.layers[1].altitudeMin then return list end

	base = clampBase(base, p.presetAltMin, p.presetAltMax)
	local shift = base - p.layers[1].altitudeMin

	for i, l in ipairs(p.layers) do
		-- couche inactive : coverage ou density à 0, ou épaisseur nulle
		if l.altitudeMin and l.altitudeMax and l.altitudeMax > l.altitudeMin and (l.coverage or 0) > 0 and (l.density or 0) > 0 then
			list[#list + 1] = {
				min = l.altitudeMin + shift,
				max = l.altitudeMax + shift,
				coverage = l.coverage,
				density = l.density,
				n = i,
			}
		end
	end
	return list
end


-- couverture (0 à 1) d'une couche de DC_Weather.lua, d'après son texte METAR
local function metarCoverage(txt, presetCover)
	local c = 0
	txt = string.upper(tostring(txt or ""))
	if string.find(txt, "OVC", 1, true) and c < 1.0 then c = 1.0 end
	if string.find(txt, "BKN", 1, true) and c < 0.75 then c = 0.75 end
	if string.find(txt, "SCT", 1, true) and c < 0.45 then c = 0.45 end
	if string.find(txt, "FEW", 1, true) and c < 0.2 then c = 0.2 end
	if c == 0 then c = (presetCover or 75) / 100 end
	return c
end


-- couches (m MSL) d'un preset de secours de DC_Weather.lua : base / ceiling en milliers de pieds, ceiling = 0 : sommet inconnu
local function layersFromFallback(p, base)
	local list = {}
	if type(p.layers) ~= "table" or not p.layers[1] or not p.layers[1].base then return list end

	base = clampBase(base, p.altiMin, p.altiMax)
	local shift = base - (p.layers[1].base * 304.8)

	for i, l in ipairs(p.layers) do
		if l.base then
			local lmin = l.base * 304.8
			local lmax = lmin + 300
			if l.ceiling and l.ceiling > l.base then lmax = l.ceiling * 304.8 end
			local cov = metarCoverage(l.presetMetar, p.cover)
			list[#list + 1] = {
				min = lmin + shift,
				max = lmax + shift,
				coverage = cov,
				density = cov,
				n = i,
			}
		end
	end
	return list
end


-- couches actives de la mission en cours (recalculées si la météo de la mission change)
local function getCloudState()
	local clouds = mission and mission.weather and mission.weather.clouds
	local key = "none"
	if clouds and clouds.preset and clouds.base then
		key = tostring(clouds.preset) .. "|" .. tostring(clouds.base)
	end
	if cloudState and cloudState.key == key then return cloudState end

	cloudState = { key = key, layers = {}, source = "none" }
	tankerGroupCache = {}
	tankerSoloLogged = {}

	if key == "none" then
		tankerLog("TankerClouds: no cloud preset in mission.weather, tanker altitudes unchanged")
		return cloudState
	end

	local presetName = clouds.preset
	local base = clouds.base

	-- 1) fichier DCS (lu une seule fois)
	if not dcsCloudTried then
		dcsCloudTried = true
		local path = cloudsFilePath()
		if path then
			local presets, err = loadDcsClouds(path)
			if presets then
				dcsCloudPresets = presets
				tankerLog("TankerClouds: DCS clouds file read: " .. path)
			else
				tankerLog("TankerClouds: DCS clouds file unreadable (" .. tostring(err) .. "): " .. path)
			end
		else
			tankerLog("TankerClouds: DCS clouds file not found (pathDCS / camp.pathDCS / luae.exe)")
		end
	end

	if dcsCloudPresets and type(dcsCloudPresets[presetName]) == "table" then
		cloudState.layers = layersFromDcs(dcsCloudPresets[presetName], base)
		cloudState.source = "DCS clouds.lua"
	end

	-- 2) secours : table preset de DC_Weather.lua
	if cloudState.source == "none" then
		local fallback = rawget(_G, "CloudPresetsDCE")
		local nameOf = rawget(_G, "CloudPresetNameDCE")
		if type(fallback) == "table" and type(nameOf) == "function" then
			for id = 1, #fallback do
				if fallback[id] and nameOf(id) == presetName then
					cloudState.layers = layersFromFallback(fallback[id], base)
					cloudState.source = "DC_Weather preset " .. id
					break
				end
			end
		end
	end

	local txt = "TankerClouds: preset " .. tostring(presetName) .. ", base " .. math.floor(base) .. " m, source " .. cloudState.source .. ", active layers:"
	if #cloudState.layers == 0 then
		txt = txt .. " none"
	end
	for _, l in ipairs(cloudState.layers) do
		txt = txt .. " [" .. math.floor(l.min) .. "-" .. math.floor(l.max) .. " m, cover " .. string.format("%.2f", l.coverage) .. "]"
	end
	-- tankerLog(txt, true)

	return cloudState
end


-- l'altitude touche-t-elle un nuage (marge comprise) ?
local function inCloud(alt, layers)
	for _, l in ipairs(layers) do
		if alt > l.min - CLOUD_MARGE and alt < l.max + CLOUD_MARGE then
			return true
		end
	end
	return false
end


-- l'altitude est-elle assez loin des patterns déjà placés ?
local function farFrom(alt, used)
	for _, a in ipairs(used) do
		if math.abs(alt - a) < TANKER_ECART then
			return false
		end
	end
	return true
end


-- altitude hors nuages la plus proche de wanted, ou nil : wanted d'abord, puis les multiples de 500 ft
-- autour (niveaux ronds FL225, FL230...), en essayant d'abord au-dessus
local function nearestFree(wanted, layers, used)
	if wanted >= TANKER_ALT_MIN and wanted <= TANKER_ALT_MAX and not inCloud(wanted, layers) and farFrom(wanted, used) then
		return wanted
	end
	local grid = math.floor(wanted / TANKER_PAS + 0.5) * TANKER_PAS
	for k = 0, 70 do
		local up = grid + k * TANKER_PAS
		local down = grid - k * TANKER_PAS
		if up >= TANKER_ALT_MIN and up <= TANKER_ALT_MAX and not inCloud(up, layers) and farFrom(up, used) then
			return up
		end
		if k > 0 and down >= TANKER_ALT_MIN and down <= TANKER_ALT_MAX and not inCloud(down, layers) and farFrom(down, used) then
			return down
		end
	end
	return nil
end


-- couche la moins dense (coverage puis density les plus faibles), dans la plage d'altitude des ravitailleurs
local function leastDenseLayer(layers)
	local best = nil
	for _, l in ipairs(layers) do
		if l.max >= TANKER_ALT_MIN and l.min <= TANKER_ALT_MAX then
			if not best or l.coverage < best.coverage or (l.coverage == best.coverage and l.density < best.density) then
				best = l
			end
		end
	end
	return best
end


-- altitude dans une couche : le milieu, puis de 300 m en 300 m autour, loin des patterns déjà placés
local function altInLayer(layer, used)
	local mid = (layer.min + layer.max) / 2
	if mid < TANKER_ALT_MIN then mid = TANKER_ALT_MIN end
	if mid > TANKER_ALT_MAX then mid = TANKER_ALT_MAX end
	for k = 0, 30 do
		local up = mid + k * TANKER_ECART
		local down = mid - k * TANKER_ECART
		if up <= TANKER_ALT_MAX and farFrom(up, used) then return up end
		if k > 0 and down >= TANKER_ALT_MIN and farFrom(down, used) then return down end
	end
	return mid
end


-- place les patterns d'un même lieu ; wanted = altitudes voulues (triées). Rend altitudes et raisons (même index)
local function placeLevels(wanted, layers)
	local n = #wanted
	local result, reason, used = {}, {}, {}

	-- 1) altitude du targetlist hors nuages et assez écartée des autres : gardée telle quelle
	for i = 1, n do
		if not inCloud(wanted[i], layers) and farFrom(wanted[i], used) then
			result[i] = wanted[i]
			reason[i] = "kept"
			used[#used + 1] = wanted[i]
		end
	end

	-- 2) les autres : altitude libre la plus proche
	local placed = 0
	for i = 1, n do
		if not result[i] then
			local a = nearestFree(wanted[i], layers, used)
			if a then
				result[i] = a
				reason[i] = "moved out of clouds"
				used[#used + 1] = a
			end
		end
		if result[i] then placed = placed + 1 end
	end

	-- 3) pas assez de place : on recommence sans garder les altitudes du targetlist (faire de la place)
	if placed < n then
		local result2, reason2, used2 = {}, {}, {}
		local placed2 = 0
		for i = 1, n do
			local a = nearestFree(wanted[i], layers, used2)
			if a then
				result2[i] = a
				if a == wanted[i] then reason2[i] = "kept" else reason2[i] = "moved to make room" end
				used2[#used2 + 1] = a
				placed2 = placed2 + 1
			end
		end
		if placed2 > placed then
			result, reason, used = result2, reason2, used2
		end
	end

	-- 4) reste : dans la couche la moins dense
	for i = 1, n do
		if not result[i] then
			local layer = leastDenseLayer(layers)
			if layer then
				result[i] = altInLayer(layer, used)
				reason[i] = "IN least dense layer " .. layer.n .. " (cover " .. string.format("%.2f", layer.coverage) .. ")"
			else
				result[i] = wanted[i]
				reason[i] = "no solution, unchanged"
			end
			used[#used + 1] = result[i]
		end
	end

	-- 5) on garde l'ordre vertical du targetlist (le "Low level" reste le plus bas) :
	--    les altitudes trouvées sont triées puis redonnées dans l'ordre des altitudes voulues (wanted est trié)
	local sorted = {}
	for i = 1, n do sorted[i] = result[i] end
	table.sort(sorted)
	for i = 1, n do
		result[i] = math.floor(sorted[i] + 0.5)
		if math.abs(result[i] - wanted[i]) < 1 then
			reason[i] = "kept"
		elseif inCloud(result[i], layers) then
			reason[i] = "IN least dense layer (no free altitude)"
		elseif inCloud(wanted[i], layers) then
			reason[i] = "moved out of clouds"
		else
			reason[i] = "moved to make room"
		end
	end
	return result, reason
end


-- altitude du pattern d'un ravitailleur (m MSL). defaultAlt = target.alt sinon hAttack du loadout
local function tankerStationAlt(target, sideName, defaultAlt)
	local wanted = tonumber(target.alt) or tonumber(defaultAlt)
	if not wanted then return defaultAlt end

	local state = getCloudState()
	if #state.layers == 0 then return wanted end

	-- cible sans altitude dans le targetlist : altitude du loadout, vérifiée seule (le loadout peut changer d'un appel à l'autre)
	if not tonumber(target.alt) then
		if not inCloud(wanted, state.layers) then return wanted end
		local res, reason = placeLevels({ wanted }, state.layers)
		local logKey = tostring(target.name) .. "|" .. wanted
		if not tankerSoloLogged[logKey] then
			tankerSoloLogged[logKey] = true
			tankerLog("TankerClouds: " .. tostring(target.name) .. " (loadout alt) " .. math.floor(wanted) .. " -> " .. res[1] .. " m, " .. reason[1])
		end
		return res[1]
	end

	-- échelonnement : toutes les cibles Refueling actives du même lieu qui ont une altitude
	local members = {}
	local list = targetlist and targetlist[sideName]
	if type(list) == "table" and target.x and target.y then
		for _, t in pairs(list) do
			if type(t) == "table" and t.task == "Refueling" and tonumber(t.alt) and not t.inactive and t.x and t.y
			and GetDistance(t, target) <= TANKER_GROUPE_DIST then
				members[#members + 1] = t
			end
		end
	end

	local found = false
	for _, t in ipairs(members) do
		if tostring(t.name) == tostring(target.name) then
			found = true
			break
		end
	end
	if not found then members[#members + 1] = target end

	table.sort(members, function(a, b)
		local aa, bb = tonumber(a.alt), tonumber(b.alt)
		if aa ~= bb then return aa < bb end
		return tostring(a.name) < tostring(b.name)
	end)

	local names = {}
	for i, t in ipairs(members) do
		names[i] = tostring(t.name)
	end
	local key = tostring(sideName) .. "|" .. table.concat(names, "|")

	local cache = tankerGroupCache[key]
	if not cache then
		local wantedList = {}
		for i, t in ipairs(members) do
			wantedList[i] = tonumber(t.alt)
		end
		local res, reason = placeLevels(wantedList, state.layers)
		cache = {}
		local txt = "TankerClouds: " .. tostring(sideName) .. " " .. #members .. " pattern(s):"
		for i = 1, #members do
			cache[names[i]] = res[i]
			txt = txt .. " | " .. names[i] .. " " .. math.floor(wantedList[i]) .. " -> " .. res[i] .. " m (" .. reason[i] .. ")"
		end
		-- tankerLog(txt, true)
		tankerGroupCache[key] = cache
	end

	return cache[tostring(target.name)] or wanted
end


-------------------------------------------------------------------------------------------------------
-- GetRoute
-------------------------------------------------------------------------------------------------------
function GetRoute(basePoint, target, profile, sideName, task, time, multipackn, multipackmax, unit, viaFARP)		--enemy: "blue" or "red"; time: "day" or "night"

	local route = {}															--table to store the route to be built
	local route_axis = GetHeadingDegre(target, basePoint)						--axis base-target
	local standoff																--standoff distance of attack WP from target
	local enemySide_name = DCS_ENI_Side[sideName]								--determine enemy side (opposite of unit side)

	local is_helicopter = false
	if IsHelicopter[unit.type] then
		is_helicopter = true
	end

	-- hélicos : la cible est survolée dès que le standoff est court, les armes à allonge tirent depuis le point Attack
	local overflyLimit = planeOverflyLimit
	if is_helicopter then overflyLimit = heliOverflyLimit end

	-- altitude randomization
	local new_hCruise = nil
	local altitudeOffset = 0
	if profile.hCruise and profile.hCruise > 2000 then

		local randomChance = math.random(0,100)

		if randomChance < 50 then
			altitudeOffset = math.random(100,200) * 10
		elseif randomChance < 70 then
			altitudeOffset = math.random(0,100) * 10
		end

		altitudeOffset = altitudeOffset * (math.random(0,1) * 2 - 1)

		new_hCruise = math.max(300, math.floor((profile.hCruise + altitudeOffset) / 500 + 0.5) * 500)	--pas de 500 m : cache réutilisé
	else
		new_hCruise = profile.hCruise
	end

	-- contexte de menaces (partagé entre les appels, voir plus haut)
	local ctx = getRouteContext(enemySide_name, time, is_helicopter, new_hCruise, profile.hAttack, profile.avoid_EWR and true or false)

	local function findPath(from, to)
		return findPathCtx(ctx, from, to)
	end

	-- distance base -> Join / Split : montée/descente, mais jamais trop près de la base ni (hélicos) trop loin
	local minLegDist = planeJoinMinDist
	if is_helicopter then minLegDist = heliJoinMinDist end
	local function legDistance(distance, firstLegDist)
		if is_helicopter and distance > heliJoinMaxDist then
			distance = heliJoinMaxDist
		end
		if distance >= firstLegDist then								--climb/descend distance bigger than distance to first WP
			return firstLegDist / 3 * 2									--point is 2/3 to first WP
		elseif distance < minLegDist then
			return minLegDist
		end
		return distance
	end

	-- point Join : sur l'axe base -> firstPoint
	local function computeJoinPoint(firstPoint, alt, pitchFactor)
		local heading = GetHeadingDegre(basePoint, firstPoint)
		local distance = legDistance(math.abs((alt - basePoint.h) * pitchFactor), GetDistance(basePoint, firstPoint))
		return GetOffsetPoint(basePoint, heading, distance)
	end

	-- point Assemble : sur l'axe base -> joinPoint
	local function computeAssemblyPoint(joinPoint)
		local offsetDist = assemblePlanePtDist
		if is_helicopter then offsetDist = assembleHeliPtDist end
		local heading = GetHeadingDegre(basePoint, joinPoint)
		if GetDistance(basePoint, joinPoint) < offsetDist then offsetDist = offsetDist * 2 / 3 end
		return GetOffsetPoint(basePoint, heading, offsetDist)
	end

	----- find a route depending on task -----
	if task == "Strike" or task == "Anti-ship Strike" or task == "Reconnaissance" or task == "CSAR" or task == "Runway Attack" then

		standoff = buildStrikeRoute(route, ctx, {							--voir ATO_RG_30_Strike.lua
			basePoint = basePoint, target = target, profile = profile, task = task,
			multipackn = multipackn, multipackmax = multipackmax, unit = unit, viaFARP = viaFARP,
			route_axis = route_axis, new_hCruise = new_hCruise,
			is_helicopter = is_helicopter, overflyLimit = overflyLimit,
			findPath = findPath, computeJoinPoint = computeJoinPoint, computeAssemblyPoint = computeAssemblyPoint,
		})

	elseif task == "Fighter Sweep" then

		--set outbound and inbound routes
		local sweepStart = target												--start point of sweep
		local sweepEnd															--end point of sweep
		if target.MultiPoints then												--the sweep target has multiple points
			sweepEnd = target.MultiPoints[#target.MultiPoints]					--sweep ends at last point
		else
			sweepEnd = target
		end

		local outbound_navRoute = findPath(basePoint, sweepStart)				--find the safest outbound route
		local inbound_navRoute = findPath(basePoint, sweepEnd)					--find the safest inbound route

		--set form-up point
		local joinFirst = sweepStart
		if #outbound_navRoute.navpoints > 0 then joinFirst = outbound_navRoute.navpoints[1] end
		local joinPoint = computeJoinPoint(joinFirst, new_hCruise, 7)			--climb 8 deg pitch

		--set split point
		local splitFirst = sweepEnd
		if #inbound_navRoute.navpoints > 0 then splitFirst = inbound_navRoute.navpoints[1] end
		local splitPoint = computeJoinPoint(splitFirst, new_hCruise, 7)			--descend 8 deg pitch

		local assemblyPoint = computeAssemblyPoint(joinPoint)

		--build complete route
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Taxi", alt = basePoint.h})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Departure", alt = basePoint.h })
		table.insert(route, {x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise, hCruiseREF = profile.hCruiseREF})
		for n = 1, #outbound_navRoute.navpoints do
			table.insert(route, {x = outbound_navRoute.navpoints[n].x, y = outbound_navRoute.navpoints[n].y, id = "Nav", alt = new_hCruise, debug = "Nav_I"})
		end
		if target.MultiPoints then												--the sweep target has multiple points
			for n = 1, #target.MultiPoints do
				table.insert(route, {x = target.MultiPoints[n].x, y = target.MultiPoints[n].y, id = "Sweep", alt = profile.hAttack})
			end
		else
			table.insert(route, {x = target.x, y = target.y, id = "Sweep", alt = profile.hAttack})
		end
		for n = #inbound_navRoute.navpoints, 1, -1 do
			table.insert(route, {x = inbound_navRoute.navpoints[n].x, y = inbound_navRoute.navpoints[n].y, id = "Nav", alt = new_hCruise, debug = "Nav_J"})
		end
		table.insert(route, {x = splitPoint.x, y = splitPoint.y, id = "Split", alt = new_hCruise})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Land", alt = new_hCruise})


	elseif task == "CAP" or task == "AWACS" or task == "Refueling" or task == "AFAC" then

		--set orbit points (orbit leg 3 minutes)
		local orbit_lenght = target.patternLength or tonumber(target.legLength) or profile.vAttack * 180		--camp_zones, puis targetlist

		local axeStart = route_axis + 90
		local axeEnd = route_axis - 90
		local axis = target.patternAxis or target.threatAxis or target.axis	--camp_zones, puis threatAuto, puis targetlist
		if axis then
			axeStart = axis														--centre -> Station 1
			axeEnd = axis + 180
		end

		local orbitStart = GetOffsetPoint(target, axeStart, orbit_lenght / 2)
		local orbitEnd = GetOffsetPoint(target, axeEnd, orbit_lenght / 2)

		--set outbound and inbound routes
		local outbound_navRoute = findPath(basePoint, orbitStart)				--find the safest outbound route
		local inbound_navRoute = findPath(basePoint, orbitEnd)					--find the safest inbound route

		if not basePoint.h then
			print("basePoint "..tostring(basePoint.name))
		end

		--set form-up point
		local joinFirst = orbitStart
		if #outbound_navRoute.navpoints > 0 then joinFirst = outbound_navRoute.navpoints[1] end
		local joinPoint = computeJoinPoint(joinFirst, new_hCruise, 7)

		--set split point
		local splitFirst = orbitEnd
		if #inbound_navRoute.navpoints > 0 then splitFirst = inbound_navRoute.navpoints[1] end
		local splitPoint = computeJoinPoint(splitFirst, new_hCruise, 7)

		local assemblyPoint = computeAssemblyPoint(joinPoint)

		--build complete route
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Taxi", alt =  basePoint.h})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Departure", alt = basePoint.h})
		table.insert(route, {x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise, hCruiseREF = profile.hCruiseREF})
		for n = 1, #outbound_navRoute.navpoints do
			table.insert(route, {x = outbound_navRoute.navpoints[n].x, y = outbound_navRoute.navpoints[n].y, id = "Nav", alt = new_hCruise})
		end

		local tempAlt = profile.hAttack
		if target.alt then
			tempAlt = target.alt
		end

		-- ravitailleurs : pattern hors des couches nuageuses (voir "RAVITAILLEURS ET NUAGES" plus haut)
		-- l'orbite Race-Track reprend cette altitude (ATO_FP_60_Loop.lua, TankerOrbitFix)
		if task == "Refueling" then
			local okAlt, cloudAlt = pcall(tankerStationAlt, target, sideName, tempAlt)
			if okAlt then
				if cloudAlt then tempAlt = cloudAlt end
			elseif not tankerErrorLogged then
				tankerErrorLogged = true
				tankerLog("TankerClouds ERROR (altitude unchanged): " .. tostring(cloudAlt), true)
				AddLog("TankerClouds ERROR (altitude unchanged): " .. tostring(cloudAlt))
			end
		end

		table.insert(route, {x = orbitStart.x, y = orbitStart.y, id = "Station", alt = tempAlt})
		table.insert(route, {x = orbitEnd.x, y = orbitEnd.y, id = "Station", alt = tempAlt})
		for n = #inbound_navRoute.navpoints, 1, -1 do
			table.insert(route, {x = inbound_navRoute.navpoints[n].x, y = inbound_navRoute.navpoints[n].y, id = "Nav", alt = new_hCruise})
		end
		table.insert(route, {x = splitPoint.x, y = splitPoint.y, id = "Split", alt = new_hCruise})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Land", alt = new_hCruise})


		--climb and descend points
		if new_hCruise < profile.hAttack then									--cruise lower than attack altitude
			for n = 3, #route - 2 do
				if route[n].alt < route[n + 1].alt then							--climb route leg
					local heading = GetHeadingDegre(route[n + 1], route[n])
					local distance = math.abs((new_hCruise - profile.hAttack) * 12)
					if distance < GetDistance(route[n], route[n + 1]) then
						local climbPoint = GetOffsetPoint(route[n + 1], heading, distance)
						climbPoint.id = "Nav"
						climbPoint.debug = "Nav_K"
						climbPoint.alt = new_hCruise
						table.insert(route, n + 1, climbPoint)
					end
					break
				end
			end
			for n = 3, #route - 2 do
				if route[n].alt > route[n + 1].alt then							--descend route leg
					local heading = GetHeadingDegre(route[n], route[n + 1])
					local distance = math.abs((new_hCruise - profile.hAttack) * 10)
					if distance < GetDistance(route[n + 1], route[n]) then
						local descendPoint = GetOffsetPoint(route[n], heading, distance)
						descendPoint.id = "Nav"
						descendPoint.debug = "Nav_L"
						descendPoint.alt = new_hCruise
						table.insert(route, n + 1, descendPoint)
					end
					break
				end
			end
		elseif new_hCruise > profile.hAttack then
			for n = 3, #route - 2 do
				if route[n].alt < route[n + 1].alt then							--climb route leg
					local heading = GetHeadingDegre(route[n], route[n + 1])
					local distance = math.abs((new_hCruise - profile.hAttack) * 10)
					if distance < GetDistance(route[n], route[n + 1]) then
						local climbPoint = GetOffsetPoint(route[n], heading, distance)
						climbPoint.id = "Nav"
						climbPoint.debug = "Nav_M"
						climbPoint.alt = new_hCruise
						table.insert(route, n + 1, climbPoint)
					end
					break
				end
			end
			for n = 3, #route - 2 do
				if route[n].alt > route[n + 1].alt then							--descend route leg
					local heading = GetHeadingDegre(route[n + 1], route[n])
					local distance = math.abs((new_hCruise - profile.hAttack) * 10)
					if distance < GetDistance(route[n + 1], route[n]) then
						local descendPoint = GetOffsetPoint(route[n + 1], heading, distance)
						descendPoint.id = "Nav"
						descendPoint.debug = "Nav_N"
						descendPoint.alt = new_hCruise
						table.insert(route, n + 1, descendPoint)
					end
					break
				end
			end
		end


	elseif task == "Transport" or task == "Nothing" then

		--set outbound route
		local outbound_navRoute = findPath(basePoint, target)					--find the safest outbound route

		--set form-up point
		local joinFirst = target
		if #outbound_navRoute.navpoints > 0 then joinFirst = outbound_navRoute.navpoints[1] end
		local joinPoint = computeJoinPoint(joinFirst, profile.hCruise, 7)

		--set split point
		local splitPoint = {}
		do
			local point															--split point is between target and this point
			if #outbound_navRoute.navpoints == 0 then
				point = joinPoint
			else
				point = outbound_navRoute.navpoints[#outbound_navRoute.navpoints]
			end
			local heading = GetHeadingDegre(target, point)
			local distance = legDistance(math.abs((new_hCruise - basePoint.h) * 7), GetDistance(basePoint, point))
			splitPoint = GetOffsetPoint(target, heading, distance)
		end

		local assemblyPoint = computeAssemblyPoint(joinPoint)

		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Taxi", alt = basePoint.h})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Departure", alt = basePoint.h })
		table.insert(route, {x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise})
		table.insert(route, {x = splitPoint.x, y = splitPoint.y, id = "Split", alt = new_hCruise})
		table.insert(route, {x = target.x, y = target.y, id = "Land", alt = new_hCruise})
	end


	if task == "Reconnaissance" then
		-- ajout des WPT in et out, entrée et sortie de la zone ENI
		if camp.boundary and camp.boundary[enemySide_name] and camp.boundary[enemySide_name] ~= nil then

			local new_route = {}

			for n = 1, #route - 1 do
				-- copier le waypoint courant (copie superficielle pour éviter de référencer la même table)
				local wp = route[n]
				local wp_copy = {}
				for k, v in pairs(wp) do wp_copy[k] = v end
				new_route[#new_route + 1] = wp_copy

				-- test de crossing entre route[n] et route[n+1]
				local ourBoundary = camp.boundary[sideName]
				local ourSideOfBorder_A = false
				local ourSideOfBorder_B = false
				if ourBoundary then
					ourSideOfBorder_A = CheckPointInPolygon(route[n], ourBoundary)
					ourSideOfBorder_B = CheckPointInPolygon(route[n + 1], ourBoundary)
				end

				local enemyBorderCrossPoint = CheckENY_BorderCrossPoint(route[n], route[n + 1], camp.boundary[enemySide_name])

				if enemyBorderCrossPoint then
					local newPoint = {
						x = enemyBorderCrossPoint.x,
						y = enemyBorderCrossPoint.y,
						alt = route[n + 1].alt,
					}

					if ourSideOfBorder_A == true and ourSideOfBorder_B == false then
						newPoint.id = "Border In"
					elseif ourSideOfBorder_A == false and ourSideOfBorder_B == true then
						newPoint.id = "Border Out"
					else
						newPoint.id = "Border"
					end

					new_route[#new_route + 1] = newPoint
				end
			end

			-- ajouter le dernier waypoint (copie aussi)
			if route[#route] then
				local last = {}
				for k, v in pairs(route[#route]) do last[k] = v end
				new_route[#new_route + 1] = last
			end

			-- remplacer la table route par la nouvelle table
			route = new_route
		end
	end


	--measure lenght of complete route
	local route_lenght = 0
	for n = 1, #route - 1 do
		route_lenght = route_lenght + GetDistance(route[n], route[n + 1])
	end
	route.lenght = route_lenght

	if DebugRoute then
		print("AtoRG passe BB route.lenght "..tostring(route.lenght))
	end

	--evaluate threat level of complete route
	do
		route.threats = {}														--table to store threats for route

		--ground threats
		route.threats.ground = {}
		for n = 1, #route - 1 do												--iterate through all route segements
			local A, B = route[n], route[n + 1]
			local minx, maxx, miny, maxy = A.x, B.x, A.y, B.y
			if minx > maxx then minx, maxx = maxx, minx end
			if miny > maxy then miny, maxy = maxy, miny end

			--une seule liste par segment ; au-dessus de la plus basse altitude, on prend la plus haute
			local legAlt = math.min(ctx.hCruise, ctx.hAttack)
			if B.alt > legAlt then legAlt = math.max(ctx.hCruise, ctx.hAttack) end

			for alt, threat in pairs(ctx.ground) do								--iterate through all ground threat altitudes
				if alt == legAlt then
					for t = 1, #threat do
						local th = threat[t]
						local r = th.range
						--au-dessus de l'altitude de la liste : ignorer les menaces dont le plafond est sous le segment
						if (B.alt <= alt or th.max_alt >= B.alt) and th.x + r >= minx and th.x - r <= maxx and th.y + r >= miny and th.y - r <= maxy then
							local distance = GetTangentDistance(A, B, th)		--distance of route segment to threat
							if distance < r then								--route segment is in range of threat
								local adjusted_threat = th.level - (th.level / r * distance)	--threat adjusted to distance to route leg
								local key = th.x .. "/" .. th.y
								local entry = route.threats.ground[key]
								if entry then
									if entry.level < adjusted_threat then
										entry.level = adjusted_threat
									end
								else
									route.threats.ground[key] = {
										level = adjusted_threat,
										offset = th.SEAD_offset
									}
								end
								if th.class == "SAM" then
									if A.SEAD_radius then
										if r > A.SEAD_radius then				--find longest ranging threat that route segment penetrates
											A.SEAD_radius = r
										end
									else
										A.SEAD_radius = r
									end
								end
							end
						end
					end
				end
			end
		end

		--air threats
		route.threats.air = {}
		local fighters = ctx.fighters
		for t = 1, #fighters do
			local fg = fighters[t]
			if fg.class == "CAP" or fg.class == "Intercept" then
				for n = 1, #route - 1 do

					local route_leg_alt
					local route_leg_band
					if route[n].alt >= 3000 and route[n + 1].alt >= 3000 then
						route_leg_alt = new_hCruise
						route_leg_band = "high"
					else
						route_leg_alt = profile.hAttack
						route_leg_band = "low"
					end

					if GetTangentDistance(route[n], route[n + 1], fg) < fg.range then		--route segment is in range of fighter threat
						local ewr_required												--whether ewr is required for the fighter to be a threat
						if fg.class == "CAP" then
							if route_leg_band == "high" then
								ewr_required = false									--CAP does not need ewr to be a threat
							elseif fg.LDSD then
								ewr_required = false									--look down/shoot down capable
							end
							-- ATO_RG_Debug02 quand les EWR sont détruits : on active les CAP, si les CAP ont besoin d'EWR c'est nul
						elseif fg.class == "Intercept" then
							ewr_required = true											--needs early warning to take off
						end

						if ewr_required == true then
							local break_loop = false
							local ewrs = ctx.ewr[route_leg_alt]
							for e = 1, #ewrs do
								if GetDistance(ewrs[e], fg) < ewrs[e].range + fg.range then		--fighter operation area and ewr coverage are overlapping
									if GetTangentDistance(route[n], route[n + 1], ewrs[e]) < ewrs[e].range then	--route leg is in range of ewr/awacs
										if route.threats.air[fg.name] then
											if route.threats.air[fg.name].level < fg.level then
												route.threats.air[fg.name].level = fg.level
											end
										else
											route.threats.air[fg.name] = {
												level = fg.level,
											}
										end
										break_loop = true
										break											--ewr loop
									end
								end
							end
							if break_loop == true then
								break													--route segment loop : go to next threat
							end
						else															--no ewr is needed for fighter to be a threat
							if route.threats.air[fg.name] then
								if route.threats.air[fg.name].level < fg.level then
									route.threats.air[fg.name].level = fg.level
								end
							else
								route.threats.air[fg.name] = {
									level = fg.level,
								}
							end
							break														--route segment loop : go to next threat
						end
					end
				end
			end
		end

		--combine route threats
		route.threats.SEAD_offset = 0											--counter for SEAD sorties required to offset ground threats
		route.threats.ground_total = 0.5										--cummulative route ground threat level (0.5 = no threat)
		route.threats.air_total = 0.5											--cummulative route air threat level (0.5 = no threat)

		for k, v in pairs(route.threats.ground) do
			route.threats.SEAD_offset = route.threats.SEAD_offset + v.offset
			route.threats.ground_total = route.threats.ground_total + v.level
		end
		for k, v in pairs(route.threats.air) do
			route.threats.air_total = route.threats.air_total + v.level
		end
	end


	if standoff and standoff > overflyLimit then								--standoff beyond the overfly limit : Target point has not yet been inserted
		for r = 1, #route do
			if route[r].id == "Attack" then
				local toTarget = GetHeadingDegre(route[r], target)
				-- Target au plus à 5 km de l'Attack, et à mi-chemin de la cible pour un standoff court (hélicos) : on ne survole pas la cible
				local towards_target = GetOffsetPoint(route[r], toTarget, math.min(5000, standoff / 2))
				table.insert(route, r + 1, {x = towards_target.x, y = towards_target.y, id = "Target", alt = profile.hAttack})
				break
			end
		end
	end

	return route
end
