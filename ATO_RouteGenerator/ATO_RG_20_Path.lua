--ATO_RG_20_Path.lua
--Recherche d'une route de contournement des menaces entre deux points
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_20_Path.lua"] = "1.1.0"
-------------------------------------------------------------------------------------------------------

local pointKey = RouteGen.pointKey
local markExplored = RouteGen.markExplored
local legThreatsCoarse = RouteGen.legThreatsCoarse


-- retire (sans modifier la liste en cache) les menaces qui couvrent déjà p1 ou pEnd : on ne peut pas les éviter
local function dropCoveredThreats(threat, p1, pEnd)
	local kept = nil
	for t = 1, #threat do
		local th = threat[t]
		local r2 = th.range * th.range
		local dx1, dy1 = p1.x - th.x, p1.y - th.y
		local dx2, dy2 = pEnd.x - th.x, pEnd.y - th.y
		local covered
		if th.poly then
			covered = IsInThreatPolygon(p1, th) or IsInThreatPolygon(pEnd, th)
		else
			covered = dx1 * dx1 + dy1 * dy1 <= r2 or dx2 * dx2 + dy2 * dy2 <= r2
		end
		if covered then
			if not kept then
				kept = {}
				for i = 1, t - 1 do kept[i] = threat[i] end
			end
		elseif kept then
			kept[#kept + 1] = th
		end
	end
	return kept or threat
end


-------------------------------------------------------------------------------------------------------
-- RECHERCHE D'UNE ROUTE DE CONTOURNEMENT DES MENACES entre deux points
-- Retourne {navpoints = {...}, dist = ..., threats = ...}. Résultat conservé dans le contexte.
-------------------------------------------------------------------------------------------------------
local function findPathCtx(ctx, from, to)

	local pathKey = pointKey(from) .. "|" .. pointKey(to)
	local cachedPath = ctx.paths[pathKey]
	if cachedPath then return cachedPath end

	local hAttack = ctx.hAttack
	local exploredLegCache = {}					--segments déjà explorés
	local queue = {}							--file des FindPathLeg à exécuter (chaque exécution peut en ajouter)
	local navRoutes = {}						--toutes les routes possibles trouvées
	local direct_distance = GetDistance(from, to)
	local no_threat_route = {}					--par altitude : instance à laquelle une route sans menace a été trouvée
	local bestRouteScore = math.huge			--Branch & Bound : meilleur score (distance + menace) connu

	local function FindPathLeg(point1, point2, pointEnd, distance, arg_route, instance, leg_alt)

		instance = instance + 1

		if markExplored(exploredLegCache, point1, point2, leg_alt, instance) then
			return
		end

		--also try a low variant (first instance only, if attack alt is lower than cruise alt)
		if instance == 1 and leg_alt > hAttack then
			queue[#queue + 1] = {point1, point2, pointEnd, distance + 1, arg_route, instance - 1, hAttack}	--distance + 1 : léger biais contre la route basse
		end

		--abort unneeded pathfinding after a no-threat route has been found at this altitude
		if no_threat_route[leg_alt] and instance > no_threat_route[leg_alt] then
			return
		end

		local distance_remain = GetDistance(point1, pointEnd)
		local threat = legThreatsCoarse(ctx, point1, point2, leg_alt)

		--sum of threat factors from point1 to the end
		local threatsum = 0
		if point2 == pointEnd then
			for t = 1, #threat do
				threatsum = threatsum + threat[t].approachfactor
			end
		else
			local threat2 = legThreatsCoarse(ctx, point1, pointEnd, leg_alt)
			for t = 1, #threat2 do
				threatsum = threatsum + threat2[t].approachfactor
			end
		end

		-- Branch & Bound : on coupe si le score minimal possible est déjà pire que la meilleure route connue
		local score = distance + distance_remain + threatsum * direct_distance
		if score >= bestRouteScore then
			return
		end

		--save the current route variant directly to end before trying to refine it further
		navRoutes[#navRoutes + 1] = {navpoints = arg_route, dist = distance + distance_remain, threats = threatsum, low = leg_alt < ctx.hCruise}
		bestRouteScore = score

		if threatsum == 0 then													--there are no threats to end
			return
		end

		--ignore threats that directly cover point1 or pointEnd (cannot be avoided)
		threat = dropCoveredThreats(threat, point1, pointEnd)

		if instance > 7 then
			return
		elseif distance + distance_remain > (direct_distance * 3.5) then
			return
		elseif #threat == 0 then												--no more avoidable threats on this leg
			if point2 == pointEnd then
				no_threat_route[leg_alt] = instance								--cancels subsequent route finding at this altitude
				return
			else
				distance = distance + GetDistance(point1, point2)
				local new_route = {}		--copie : arg_route est partagée avec d'autres branches
				for k = 1, #arg_route do new_route[k] = arg_route[k] end
				new_route[#new_route + 1] = point2
				queue[#queue + 1] = {point2, pointEnd, pointEnd, distance, new_route, instance, leg_alt}
			end
		else																	--there is a threat on leg : try left and right side alternates
			local point1_point2_heading = GetHeadingDegre(point1, point2)
			for s = 1, -1, -2 do
				local point2alt
				if threat[1].poly then
					point2alt = PolygonDetourPoint(threat[1], point1, point2, s)
				else
					point2alt = GetOffsetPoint(threat[1], point1_point2_heading + (s * 90), threat[1].range * 4 / 3)
				end
				local threat_leg = dropCoveredThreats(legThreatsCoarse(ctx, point1, point2alt, leg_alt), point1, pointEnd)

				if #threat_leg == 0 then										--no threat between point1 and point2alt
					local distance_alt = distance + GetDistance(point1, point2alt)
					local route_alt = {}
					for k = 1, #arg_route do
						route_alt[k] = {x = arg_route[k].x, y = arg_route[k].y}
					end
					route_alt[#route_alt + 1] = point2alt
					queue[#queue + 1] = {point2alt, pointEnd, pointEnd, distance_alt, route_alt, instance, leg_alt}
				else															--threat between point1 and point2alt : find new route to point2alt
					queue[#queue + 1] = {point1, point2alt, pointEnd, distance, arg_route, instance, leg_alt}
				end
			end
		end
	end

	queue[1] = {from, to, to, 0, {}, 0, ctx.hCruise}

	local q = 1
	while queue[q] do
		local a = queue[q]
		FindPathLeg(a[1], a[2], a[3], a[4], a[5], a[6], a[7])
		q = q + 1
	end

	--Determine best nav route
	local temp_route = {
		navpoints = {},
		dist = direct_distance
	}
	for n = 1, #navRoutes do
		if n == 1 then
			temp_route = navRoutes[n]
		elseif navRoutes[n].threats < temp_route.threats or (navRoutes[n].threats == temp_route.threats and navRoutes[n].dist < temp_route.dist) then
			temp_route = navRoutes[n]
		end
	end

	ctx.paths[pathKey] = temp_route
	return temp_route
end

RouteGen.findPathCtx = findPathCtx
