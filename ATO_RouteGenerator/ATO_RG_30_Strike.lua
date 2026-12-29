--ATO_RG_30_Strike.lua
--Routes d'attaque : IP, point Attack, Egress, points de descente et de montée
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_30_Strike.lua"] = "1.1.0"
-------------------------------------------------------------------------------------------------------

local heliRunOutSeconds = RouteGen.heliRunOutSeconds
local heliEgressClearance = RouteGen.heliEgressClearance
local heliEgressStep = RouteGen.heliEgressStep
local heliEgressMaxDist = RouteGen.heliEgressMaxDist
local attackAfterIpDist = RouteGen.attackAfterIpDist
local copyThreatTable = RouteGen.copyThreatTable
local legThreats = RouteGen.legThreats
local floor = math.floor


-- trace des anomalies de route difficiles à repérer
local function logRoute(msg)
	local f = io.open("Debug/RouteGen.log", "a")
	if f then
		f:write(os.date("%d/%m %H:%M:%S") .. " " .. msg .. "\n")
		f:close()
	end
end

-- un point de descente / montée ne doit pas sortir de son segment
local function limitToLeg(distance, A, B, label)
	local legLen = GetDistance(A, B)
	if distance <= legLen then return distance end
	logRoute(label .. " : distance " .. floor(distance) .. " m > segment " .. floor(legLen) .. " m, wpt " .. tostring(A.id))
	return legLen * 0.9
end


-- distance à parcourir depuis A (cap heading) avant d'entrer dans le premier cercle de menace
-- (0 = déjà dans un cercle). Sert à placer les points de descente / montée.
local function distanceToThreatCircles(A, heading, threat)
	local distance = 100000000
	for t = 1, #threat do
		if threat[t].poly then							--zone d'exclusion en polygone
			distance = math.min(distance, PolygonDistanceAlong(A, heading, threat[t]))
			if distance == 0 then break end
		else
			local p1_t_heading = GetHeadingDegre(A, threat[t])
			local alpha = math.abs(heading - p1_t_heading)						--angle beteen route and p1-threat
			if alpha > 180 then
				alpha = math.abs(alpha - 360)
			end
			local p1_t = GetDistance(A, threat[t])
			local p1_p90t = math.cos(math.rad(alpha)) * p1_t					--distance between p1 and point on route perpendicular to threat
			local p90t_t = p1_t * math.sin(math.rad(alpha))						--distance between threat and that point
			local p90t_pC = math.sqrt(threat[t].range * threat[t].range - p90t_t * p90t_t)
			local p1_pC = p1_p90t - p90t_pC										--distance from p1 to point on route intersecting threat circle
			if p1_pC <= 0 then													--intersection point is ahead of p1
				if threat[t].invert then										--area outside of EWR range is the threat area
					distance = -p1_pC
				else
					distance = 0
					break														--p1 is already within a threat circle
				end
			elseif p1_pC < distance then
				distance = p1_pC
			end
		end
	end
	return distance
end


-------------------------------------------------------------------------------------------------------
-- Strike, Anti-ship Strike, Reconnaissance, CSAR, Runway Attack : remplit "route", retourne le standoff
-------------------------------------------------------------------------------------------------------
function RouteGen.buildStrikeRoute(route, ctx, env)
	local basePoint, target, profile, task = env.basePoint, env.target, env.profile, env.task
	local multipackn, multipackmax, unit, viaFARP = env.multipackn, env.multipackmax, env.unit, env.viaFARP
	local route_axis, new_hCruise = env.route_axis, env.new_hCruise
	local is_helicopter, overflyLimit = env.is_helicopter, env.overflyLimit
	local findPath, computeJoinPoint, computeAssemblyPoint = env.findPath, env.computeJoinPoint, env.computeAssemblyPoint
	local standoff																--standoff distance of attack WP from target

	local function threatOnLeg(point1, point2, leg_alt)
		return legThreats(ctx, point1, point2, leg_alt)
	end

	-- niveau de menace cumulé d'un segment pour le choix de l'IP / de l'Egress.
	-- weighted = true : pondéré par l'approche de la menace (IP et Egress des frappes), sinon longueur dans la menace seule
	local function legThreatLevel(p1, p2, weighted)
		local threat = threatOnLeg(p1, p2, profile.hAttack)
		local total_threat_level = 0
		local ewr_penality = false
		for t = 1, #threat do
			local th = threat[t]
			if th.class == "EWR" then
				if ewr_penality == false then
					total_threat_level = total_threat_level + 0.1		--small bias for routes under an EWR (multiple EWR do not add up)
					ewr_penality = true
				end
			elseif weighted then
				local closest_approach = GetTangentDistance(p1, p2, th)
				local closest_approach_factor = 1 - closest_approach / th.range		--1 = on top, 0 not at all
				local lenght_in_threat = GetTangentLenght(p1, p2, th, th.range)
				total_threat_level = total_threat_level + th.level * (lenght_in_threat / (th.range * 2)) * closest_approach_factor
			else
				total_threat_level = total_threat_level + GetTangentLenght(p1, p2, th, th.range) / (th.range * 2) * th.level
			end
		end
		return total_threat_level
	end

	-- réduit la portée des EWR aux zones de chasseurs (le profil haute altitude n'est menacé que là)
	local function reduceEWRRanges(threat, A, B)
		local fighters = ctx.fighters
		for t = 1, #threat do
			if threat[t].class == "EWR" then
				local newEWRrange = 0											--reduce EWR range to point where route enters the first fighter threat
				for f = 1, #fighters do
					if GetTangentDistance(A, B, fighters[f]) < fighters[f].range then
						local heading1 = GetHeadingDegre(A, B)					--route heading
						local heading2 = GetHeadingDegre(A, fighters[f])		--heading to center of threat circle
						local alpha = math.abs(heading1 - heading2)
						if alpha > 180 then
							alpha = math.abs(alpha - 360)
						end
						alpha = math.rad(alpha)
						local a = fighters[f].range
						local b = GetDistance(A, fighters[f])
						local beta = math.asin(b / (a / math.sin(alpha)))		--sinus sentence
						beta = math.pi - beta									--only the second angle is valid
						local gamma = math.pi - alpha - beta
						local c = a / math.sin(alpha) * math.sin(gamma)			--distance from A to point intersecting threat circle
						local p = GetOffsetPoint(A, heading1, c)
						local EWR_p = GetDistance(threat[t], p)
						if EWR_p < threat[t].range and EWR_p > newEWRrange then
							newEWRrange = EWR_p
						end

						local heading_p_t = GetHeadingDegre(p, fighters[f])
						local heading_p_EWR = GetHeadingDegre(p, threat[t])
						local angle = math.abs(heading_p_t - heading_p_EWR)
						if angle > 180 then
							angle = math.abs(angle - 360)
						end
						if angle > 90 then
							threat[t].invert = true								--the threat circle of EWR is outside of the interception area!
						end
					end
				end
				if newEWRrange > 0 then
					threat[t].range = newEWRrange
				end
			end
		end
	end


	--///////////////////==========================================================
	--set Initial Point IP
	--///////////////////==========================================================
	local initialPoint = {}
	local base_target_route = findPath(basePoint, target)					--find the safest route between basePoint and target

	local ideal_axis														--ideal axis of the IP
	if #base_target_route.navpoints == 0 then
		ideal_axis = route_axis												--ideal IP is on base-target axis
	else
		ideal_axis = GetHeadingDegre(target, base_target_route.navpoints[#base_target_route.navpoints])	--ideal IP is on target-last navpoint axis
	end

	if profile.standoff then
		standoff = profile.standoff											--use value from loadout profile
	else
		standoff = profile.hAttack + profile.vAttack * 30					--standoff distance is attack alt plus 30 seconds at attack speed
		if is_helicopter then
			if task == "SAR" or task == "CSAR" then
				standoff = 0
			end
		elseif standoff < 7000 then											--standoff should be at least 7000m
			standoff = 7000
		end
	end

	do
		local ip_distance													--distance from target to IP
		local ip_distance_A = standoff + profile.vAttack * 60				--standoff range + 60 seconds run in at attack speed

		-- Temps de chute en fonction de l'altitude, distance horizontale parcourue pendant la chute
		local t_drop = math.sqrt(2 * profile.hAttack / 9.81)
		local drop_distance = profile.vAttack * t_drop

		-- Distance IP = standoff + distance de chute + marge de stabilisation (30 s)
		local ip_distance_B = standoff + drop_distance + profile.vAttack * 30

		if ip_distance_B < ip_distance_A then
			ip_distance = ip_distance_A
		else
			ip_distance = ip_distance_B
		end

		if profile.ingress then												--ingress distance is defined in loadout
			ip_distance = standoff + profile.ingress
		end
		local IP_table = {}													--table to store all possible IPs

		local maxAttackOffset = 90
		if profile.MaxAttackOffset then
			maxAttackOffset = profile.MaxAttackOffset
		end

		local heading_min = ideal_axis - maxAttackOffset					--lowest heading from target to IP
		local heading_max = ideal_axis + maxAttackOffset					--highest heading from target to IP
		if multipackmax > 1 then											--if this is part of a multi package attack
			ideal_axis = heading_min + (multipackn - 1) / (multipackmax - 1) * (maxAttackOffset * 2)	--distribute ideal axis evenly across maximal left/right offset
		end

		for n = 0, 180, 5 do												--find IP by evaluating threat level in 5 deg steps
			if initialPoint.x then											--break loop if an IP is set
				break
			end
			for m = 1, -1, -2 do											--try left and right option for each offset from ideal axis
				local ip_heading = ideal_axis + (n * m)
				if (ip_heading >= heading_min and ip_heading <= heading_max) or task == "CSAR" then
					local draft_IP = GetOffsetPoint(target, ip_heading, ip_distance)
					local draft_attackPoint = target
					if standoff > overflyLimit then							--standoff beyond the overfly limit : target will not be overflown
						draft_attackPoint = GetOffsetPoint(target, ip_heading, standoff)
					end

					local total_threat_level = legThreatLevel(draft_IP, draft_attackPoint, true)

					if total_threat_level == 0 then							--no threat : make this the IP and stop evaluation
						initialPoint = draft_IP
						initialPoint["ip_distance"] = ip_distance
						break
					else
						table.insert(IP_table, {point = draft_IP, ip_distance = ip_distance, threat = total_threat_level})
					end
				end
			end
		end

		if initialPoint.x == nil then										--if IP is not yet set, find the best from IP table
			local current_threat = 1000000
			for n = 1, #IP_table do
				local roundedThreat = math.floor(IP_table[n].threat * 10000000000) / 10000000000	--round threat value to remove rounding errors
				if roundedThreat < current_threat then
					initialPoint = IP_table[n].point
					initialPoint["ip_distance"] = IP_table[n].ip_distance
					current_threat = roundedThreat
				end
			end
		end
	end

	--///////////////////==========================================================
	--set attack point
	--///////////////////==========================================================
	local target_ip_heading = GetHeadingDegre(target, initialPoint)
	local attackPoint = GetOffsetPoint(target, target_ip_heading, standoff)	--attack point is standoff range from target on straight IP-target line

	local attackDebug = "standoff: "..floor(standoff)

	-- Loadout sans standoff et cible survolée : les scripts d'attaque (Bombing...) sont poussés à l'Attack.
	-- Trop près de la cible, l'IA n'a plus la distance de run-in et fait demi-tour : on recule l'Attack juste après l'IP.
	if (task == "Strike" or task == "Anti-ship Strike" or task == "Runway Attack")
	and not profile.standoff and standoff <= overflyLimit and initialPoint.ip_distance then
		local attackDist = initialPoint.ip_distance - attackAfterIpDist
		if attackDist > standoff then
			attackPoint = GetOffsetPoint(target, target_ip_heading, attackDist)
			attackDebug = "Attack reculee, distance cible: "..floor(attackDist).." (IP + "..attackAfterIpDist.." m)"
		end
	end

	--///////////////////==========================================================
	--set egress point
	--///////////////////==========================================================
	local egressPoint = {}
	do
		local egress_point_start											--point from where egress is initiated (target or attack point depending on standoff)
		local egress_table = {}
		local runOutSeconds = 90											--secondes de dégagement avant l'Egress
		if is_helicopter then runOutSeconds = heliRunOutSeconds end

		local egress_distance = standoff + profile.vAttack * runOutSeconds
		if profile.egress then
			egress_distance = standoff + profile.egress
		end

		local egress_heading

		if task == "Strike" or task == "Anti-ship Strike" or task == "Runway Attack" then

			if standoff <= overflyLimit then								--target will be overflown. Optimal egress should be 90 deg offset from ingress in direction of RTB
				egress_point_start = target

				if GetDeltaHeading(route_axis, target_ip_heading) > 0 then	--homebase is on left side of ingress heading
					egress_heading = target_ip_heading + 90
				else														--homebase is on right side of ingress heading
					egress_heading = target_ip_heading - 90
				end
			else															--stand off attack : optimal egress is in direction of home base
				egress_point_start = attackPoint
				egress_distance = profile.vAttack * runOutSeconds
				if profile.egress then
					egress_distance = profile.egress
				end
				egress_heading = GetHeadingDegre(attackPoint, basePoint)
			end

			if is_helicopter and standoff <= overflyLimit then
				--hélico qui survole la cible : cap fixe à 90 deg de l'entrée (côté base), sans balayage d'angle.
				--Si ce n'est pas suffisant, on allonge la distance jusqu'à (1) sortir des zones de menace
				--qui couvrent la cible et (2) ne plus repasser près de la cible en rentrant à la base.
				local distance = egress_distance
				local maxDistance = math.max(heliEgressMaxDist, egress_distance)
				local draft_egress = GetOffsetPoint(egress_point_start, egress_heading, distance)
				while distance < maxDistance do
					local clear = true
					local threat = threatOnLeg(egress_point_start, draft_egress, profile.hAttack)
					for t = 1, #threat do
						if threat[t].class ~= "EWR" and GetDistance(draft_egress, threat[t]) <= threat[t].range
						and (not threat[t].poly or IsInThreatPolygon(draft_egress, threat[t])) then
							clear = false									--l'Egress est encore dans une zone de menace
							break
						end
					end
					if clear and GetTangentDistance(draft_egress, basePoint, target) < heliEgressClearance then
						clear = false									--le retour vers la base repasse trop près de la cible
					end
					if clear then break end
					distance = math.min(distance + heliEgressStep, maxDistance)
					draft_egress = GetOffsetPoint(egress_point_start, egress_heading, distance)
				end
				egressPoint = draft_egress
			else
			for n = 0, 180, 5 do											--egress between egress heading and +/- 180 deg offset in 5 deg steps
				if egressPoint.x then
					break
				end
				for m = 1, -1, -2 do
					local egress_try = egress_heading + n * m
					local deltaIngress = GetDeltaHeading(egress_try, target_ip_heading)
					if deltaIngress >= 15 or deltaIngress <= -15 then		--valid egresses must be at least 15 deg offset from ingress
						local draft_egress = GetOffsetPoint(egress_point_start, egress_try, egress_distance)
						local total_threat_level = legThreatLevel(egress_point_start, draft_egress, true)
						if total_threat_level == 0 then
							egressPoint = draft_egress
							break
						else
							table.insert(egress_table, {point = draft_egress, threat = total_threat_level})
						end
					end
				end
			end
			end

		elseif task == "Reconnaissance" or task == "CSAR" then

			if task == "CSAR" then
				egress_distance = 0
			end
			egress_heading = GetHeadingDegre(initialPoint, target)
			for n = 0, 30, 5 do												--egress between egress heading and +/- 30 deg offset in 5 deg steps
				if egressPoint.x then
					break
				end
				for m = 1, -1, -2 do
					local draft_egress = GetOffsetPoint(target, egress_heading + n * m, egress_distance)
					local total_threat_level = legThreatLevel(target, draft_egress, false)
					if total_threat_level == 0 then
						egressPoint = draft_egress
						break
					else
						table.insert(egress_table, {point = draft_egress, threat = total_threat_level})
					end
				end
			end
		end

		if egressPoint.x == nil then										--if egress is not yet set, find the best from egress table
			local current_threat = 1000000
			for n = 1, #egress_table do
				if egress_table[n].threat < current_threat then
					egressPoint = egress_table[n].point
					current_threat = egress_table[n].threat
				end
			end
		end
	end

	--set outbound and inbound routes
	local outbound_navRoute = findPath(basePoint, initialPoint)				--find the safest route between basePoint and initialPoint
	local inbound_navRoute = findPath(basePoint, egressPoint)				--find the safest route between egressPoint and basePoint

	--///////////////////==========================================================
	--set form-up point (Join), split point (Split) and assemble point
	--///////////////////==========================================================
	local joinFirst = initialPoint											--join point is between basePoint and the first nav point (or the IP)
	if #outbound_navRoute.navpoints > 0 then joinFirst = outbound_navRoute.navpoints[1] end
	local joinPoint = computeJoinPoint(joinFirst, new_hCruise, 10)			--climb 6 deg pitch

	local splitFirst = egressPoint
	if #inbound_navRoute.navpoints > 0 then splitFirst = inbound_navRoute.navpoints[1] end
	local splitPoint = computeJoinPoint(splitFirst, new_hCruise, 4)			--descend 15 deg pitch

	local assemblyPoint = computeAssemblyPoint(joinPoint)

	--build complete route if virtual air base, in the AIR ;), Spawn
	-- Miguel21 modification M16.d : SpawnAir B1b & B-52 need BaseAirStart = true in db_aibase
	if basePoint.BaseAirStart == true then

		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Spawn", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise, hCruiseREF = profile.hCruiseREF})

	elseif is_helicopter and viaFARP then
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Taxi", alt = basePoint.h})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Departure", alt = basePoint.h })
		table.insert(route, {x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise , hCruiseREF = profile.hCruiseREF})
		table.insert(route, {x = viaFARP.x, y = viaFARP.y, id = "LandRefuel", alt = viaFARP.h })
	else
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Taxi", alt = basePoint.h})
		table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Departure", alt = basePoint.h })
		table.insert(route, {x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = new_hCruise })
		table.insert(route, {x = joinPoint.x, y = joinPoint.y, id = "Join", alt = new_hCruise , hCruiseREF = profile.hCruiseREF})
	end

	for n = 1, #outbound_navRoute.navpoints do
		table.insert(route, {x = outbound_navRoute.navpoints[n].x, y = outbound_navRoute.navpoints[n].y, id = "Nav", alt = outbound_navRoute.low and profile.hAttack or new_hCruise, debug = "Nav_A"})
	end

	-- Heavy bomber helper waypoint
	if Data_divers[unit.type] and Data_divers[unit.type].heavyBomber then

		local lastWp = route[#route]
		local distJoinIP = GetDistance(lastWp, initialPoint)

		if distJoinIP > 150000 then

			local headingPreIP = GetHeadingDegre(initialPoint, lastWp)
			local preIPDistance = math.min(100000, math.max(50000, math.floor(distJoinIP * 0.25)))
			local preIP = GetOffsetPoint(initialPoint, headingPreIP, preIPDistance)

			table.insert(route, {
				x = preIP.x,
				y = preIP.y,
				id = "PreIP",
				alt = profile.hAttack,
				debug = "HeavyBomber_PreIP "..preIPDistance
			})
		end
	end

	-- Décalage visuel des multipackages sur la même cible
	local attackTargetOffset = 0
	if multipackmax and multipackmax > 1 then
		local center = (multipackmax + 1) / 2
		attackTargetOffset = (multipackn - center) * 300
	end

	-- Décalage latéral du point Attack
	if attackTargetOffset ~= 0 then
		attackPoint = GetOffsetPoint(attackPoint, target_ip_heading + 90, attackTargetOffset)
	end

	table.insert(route, {x = initialPoint.x, y = initialPoint.y, id = "IP", alt = profile.hAttack, debug = "ip_distance: "..initialPoint.ip_distance})
	table.insert(route, {x = attackPoint.x, y = attackPoint.y, id = "Attack", alt = profile.hAttack, debug = attackDebug})

	if standoff <= overflyLimit then										--target is overflown. For higher standoff, Target is only inserted after route lenght and threats are calculated
		table.insert(route, {x = target.x, y = target.y, id = "Target", alt = profile.hAttack})
	end

	table.insert(route, {x = egressPoint.x, y = egressPoint.y, id = "Egress", alt = profile.hAttack})

	for n = #inbound_navRoute.navpoints, 1, -1 do
		table.insert(route, {x = inbound_navRoute.navpoints[n].x, y = inbound_navRoute.navpoints[n].y, id = "Nav", alt = inbound_navRoute.low and profile.hAttack or new_hCruise, debug = "Nav_B"})
	end

	table.insert(route, {x = splitPoint.x, y = splitPoint.y, id = "Split", alt = new_hCruise})
	table.insert(route, {x = basePoint.x, y = basePoint.y, id = "Land", alt = new_hCruise})

	--///////////////////==========================================================
	--set descend and climb points in route
	if new_hCruise > profile.hAttack then									--cruise higher than attack altitude : a descend and a climb point must be inserted

		--descend point
		for n = 3, #route - 2 do											--iterate through route between join and split point
			if route[n].alt == new_hCruise then

				local threat = {}											--threats on leg at high alt default to 0 as an earlier change in altitude is of no advantage
				if profile.hAttack < 1000 then								--if attack alt is at low altitude, collect actual threats to determine descend point
					threat = copyThreatTable(threatOnLeg(route[n], route[n + 1], new_hCruise))
				end

				reduceEWRRanges(threat, route[n], route[n + 1])

				if #threat == 0 then										--no threat on route
					if route[n].alt > route[n + 1].alt then					--but route segment is the descend leg
						local heading = GetHeadingDegre(route[n + 1], route[n])
						local distance = math.abs((new_hCruise - profile.hAttack)) * 6		--6 times the altitude difference (~-10 deg pitch)
						if distance < GetDistance(route[n + 1], route[n]) then
							local descendPoint = GetOffsetPoint(route[n + 1], heading, distance)
							descendPoint.id = "Nav"
							descendPoint.debug = "Nav_C"
							descendPoint.alt = new_hCruise
							table.insert(route, n + 1, descendPoint)
						end
						break
					end
				else														--threats on route leg : make the descend on this route leg
					for m = n, #route do									--all subsequent waypoints until IP to low alt
						if route[m + 1] and route[m + 1].alt and route[m + 1].alt == new_hCruise then
							route[m + 1].alt = profile.hAttack
						else
							break
						end
					end

					local heading = GetHeadingDegre(route[n], route[n + 1])
					local distance = distanceToThreatCircles(route[n], heading, threat)
					distance = limitToLeg(distance, route[n], route[n + 1], "descente")

					if distance == 0 then									--p1 is already within a threat circle : alter p1 to low level instead
						route[n].alt = profile.hAttack
					else													--descend point is beyond of route[n]
						local descendPointEnd = GetOffsetPoint(route[n], heading, distance)
						descendPointEnd.id = "Nav"
						descendPointEnd.debug = "Nav_D"
						descendPointEnd.alt = profile.hAttack
						table.insert(route, n + 1, descendPointEnd)
						local descend_distance = (new_hCruise - profile.hAttack) * 6
						if descend_distance < distance then
							local descendPointStart = GetOffsetPoint(route[n], heading, (distance - descend_distance))
							descendPointStart.id = "Nav"
							descendPointStart.debug = "descendPointStart_Nav_D2"
							descendPointStart.alt = new_hCruise
							table.insert(route, n + 1, descendPointStart)
						end
					end
					break
				end
			end
		end

		--climb point
		for n = #route - 1, 4, -1 do										--iterate through route backwards between split and join point
			if route[n].alt == new_hCruise then

				local threat = {}
				if profile.hAttack < 1000 then
					threat = copyThreatTable(threatOnLeg(route[n], route[n - 1], new_hCruise))
				end

				reduceEWRRanges(threat, route[n], route[n - 1])

				if #threat == 0 then
					if route[n].alt > route[n - 1].alt then					--but route segment is the climb leg
						local heading = GetHeadingDegre(route[n - 1], route[n])
						local distance = math.abs((new_hCruise - profile.hAttack)) * 10		--10 times the altitude difference (~-6 deg pitch)
						if distance < GetDistance(route[n - 1], route[n]) then
							local climbPoint = GetOffsetPoint(route[n - 1], heading, distance)
							climbPoint.id = "Nav"
							climbPoint.debug = "Nav_E"
							climbPoint.alt = new_hCruise
							table.insert(route, n, climbPoint)
						end
						break
					end
				else														--threats on route leg : make the climb on this route leg
					for m = n, 1, -1 do										--all previous waypoints until Egress to low alt
						if route[m - 1] and route[m - 1].alt == new_hCruise then
							route[m - 1].alt = profile.hAttack
						else
							break
						end
					end

					local heading = GetHeadingDegre(route[n], route[n - 1])
					local distance = distanceToThreatCircles(route[n], heading, threat)
					distance = limitToLeg(distance, route[n], route[n - 1], "montee")

					if distance == 0 then
						route[n].alt = profile.hAttack
					else
						local climbPointStart = GetOffsetPoint(route[n], heading, distance)
						climbPointStart.id = "Nav"
						climbPointStart.debug = "Nav_F"
						climbPointStart.alt = profile.hAttack
						table.insert(route, n, climbPointStart)
						local climb_distance = (new_hCruise - profile.hAttack) * 10
						if climb_distance < distance then
							local climbPointEnd = GetOffsetPoint(route[n + 1], heading, (distance - climb_distance))
							climbPointEnd.id = "Nav"
							climbPointEnd.debug = "Nav_F2"
							climbPointEnd.alt = new_hCruise
							table.insert(route, n + 1, climbPointEnd)
						end
					end
					break
				end
			end
		end

	elseif new_hCruise < profile.hAttack then								--cruise lower than attack altitude : a descend and a climb point must be inserted
		for n = 3, #route - 2 do
			if route[n].alt < route[n + 1].alt then							--climb route leg
				local heading = GetHeadingDegre(route[n + 1], route[n])
				local distance = math.abs((new_hCruise - profile.hAttack) * 10)
				if distance < GetDistance(route[n], route[n + 1]) then
					local climbPoint = GetOffsetPoint(route[n + 1], heading, distance)
					climbPoint.id = "Nav"
					climbPoint.debug = "Nav_G"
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
					descendPoint.debug = "Nav_H"
					descendPoint.alt = new_hCruise
					table.insert(route, n + 1, descendPoint)
				end
				break
			end
		end
	end

	return standoff
end
