--ATO_RG_40_Route.lua
--GetRoute : point d'entrée des routes, autres tâches, bordures et menaces de la route
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_40_Route.lua"] = "1.0.0"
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
		local orbit_lenght = profile.vAttack * 180

		local axeStart = route_axis + 90
		local axeEnd = route_axis - 90
		if target.axis then
			axeStart = target.axis
			axeEnd = target.axis + 180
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
