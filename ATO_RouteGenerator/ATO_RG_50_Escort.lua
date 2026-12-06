--ATO_RG_50_Escort.lua
--GetEscortRoute : route d'escorte à partir de la route du package
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_50_Escort.lua"] = "1.0.1"
-------------------------------------------------------------------------------------------------------

local assemblePlanePtDist = RouteGen.assemblePlanePtDist
local heliJoinMinDist = RouteGen.heliJoinMinDist
local heliJoinMaxDist = RouteGen.heliJoinMaxDist
local heliEscortHoldDist = RouteGen.heliEscortHoldDist


function GetEscortRoute(basePoint, orig_route, task, loadouts, unitEscort, mainUnit)	--get the escort route given the escort start point and an existing package route

	--make a local copy of the route table forwarded as function argument (otherwise the original route gets adjusted
	local route = DeepCopy(orig_route)

	-- décalage latéral permanent de l'escorte
	local escortOffset = 300

	if math.random(0,1) == 1 then
		escortOffset = -escortOffset
	end

	if route and #route <= 4 then return end

	-- ne recopie pas le Spawn des B1b et B-52 en apparation sur une base virtuel en alti
	if route[1].id == "Spawn" then
		route[1].id = "Taxi"
	end

	route[1].id = "Taxi"
	route[1].x = basePoint.x													--modify route to start at escort start point
	route[1].y = basePoint.y
	route[1].alt = basePoint.h

	-- chercher un waypoint "Departure" existant
	local departurIndex = nil
	for i, w in ipairs(route) do
		if w.id == "Departure" then
			departurIndex = i
			break
		end
	end

	if not departurIndex then
		local tempDeparture = {
			id = "Departure",
			x = basePoint.x,
			y = basePoint.y,
			alt = basePoint.h,
		}
		table.insert(route, 2, tempDeparture)
	else
		route[departurIndex].x = basePoint.x
		route[departurIndex].y = basePoint.y
		route[departurIndex].alt = basePoint.h
	end

	-- change l'altitude des differents role, sinon, Strike Escorte et SEAD sont à la meme alti, pas bien
	local randomAlti = math.random(4500, 7600)
	if IsHelicopter[unitEscort.type] then
		if loadouts.hCruise then
			randomAlti = math.random(loadouts.hCruise*2/3, loadouts.hCruise)
		else
			randomAlti = math.random(0, 700)
		end
	end


	--******************* w route ************************
	for w = 1, #route do

		if not IsHelicopter[unitEscort.type] then
			if loadouts.hAttack then
				-- ne pas avoir d'avion haute altitude en escorte TBA
				if route[w].id == "IP" or route[w].id == "Attack" or route[w].id == "Target" or route[w].id == "Egress" then
					route[w].alt = loadouts.hAttack
				end
			else
				route[w].alt = randomAlti
			end
		else
			route[w].alt = randomAlti
		end

		if IsHelicopter[mainUnit.type] and not IsHelicopter[unitEscort.type] then
			-- les avions escorte d helicopter doivent etre a leur alti conso
			route[w].alt = route[w].alt + randomAlti
		end

		if route[w].id == "Land" then
			route[w].alt = basePoint.h
		end
	end


	-- décale tous les waypoints hérités du MAIN
	for w = 3, #route - 2 do

		local heading

		if route[w + 1] then
			heading = GetHeadingDegre(route[w], route[w + 1])
		else
			heading = GetHeadingDegre(route[w - 1], route[w])
		end

		local offsetPoint = GetOffsetPoint(route[w], heading + 90, escortOffset)

		route[w].x = offsetPoint.x
		route[w].y = offsetPoint.y
	end

	--adjust route for escort joining the package
	local join_distance = 99999999												--shortest distance from escort start point to package route leg
	local jointWP
	for n = 4, #route - 1 do													--iterate through route points from Join Point on
		local d = GetTangentDistance(route[n], route[n + 1], basePoint)
		if d < join_distance then												--distance to this route leg is shorter than to previous leg
			join_distance = d													--set new shortest join distance
			jointWP = n
		else																	--distance to this route leg is longer than to previous leg
			break																--stop searching
		end
		if route[n + 1].id == "IP" then											--only search to IP
			break
		end
	end

	if not IsHelicopter[unitEscort.type] then
		local heading = GetHeadingDegre(basePoint, route[jointWP])		--de la base VERS le package
		local offsetDist = math.min(assemblePlanePtDist, GetDistance(basePoint, route[jointWP]) * 2 / 3)
		local assemblyPoint = GetOffsetPoint(basePoint, heading, offsetDist)

		local altitude = AltitudeCruise * 2 / 3

		if Data_divers[unitEscort.type] and Data_divers[unitEscort.type].hCruise then
			altitude = Data_divers[unitEscort.type].hCruise * 2 / 3
		end

		-- chercher un waypoint "Assemble" existant
		local assembleIndex = nil
		for i, w in ipairs(route) do
			if w.id == "Assemble" then
				assembleIndex = i
				break
			end
		end

		if assembleIndex then
			-- mettre à jour l'existant
			route[assembleIndex].x = assemblyPoint.x
			route[assembleIndex].y = assemblyPoint.y
			route[assembleIndex].alt = altitude
		else
			-- insérer en position 3 sans remplacer
			table.insert(route, 3, { x = assemblyPoint.x, y = assemblyPoint.y, id = "Assemble", alt = altitude })
			jointWP = jointWP + 1		--tous les index ont glissé d'un cran
		end

	end


	if GetDistance(basePoint, route[jointWP]) == join_distance then				--shortest distance to route leg is to first leg waypoint
		route[4].x = route[jointWP].x
		route[4].y = route[jointWP].y
	elseif GetDistance(basePoint, route[jointWP + 1]) == join_distance then		--shortest distance to route leg is to second leg waypoint
		route[4].x = route[jointWP + 1].x
		route[4].y = route[jointWP + 1].y
	else																		--shortest distance to route leg is between first and second leg waypoint
		local join_heading
		local heading1 = GetHeadingDegre(route[jointWP], route[jointWP + 1])
		local heading2 = GetHeadingDegre(route[jointWP], basePoint)
		if heading1 - heading2 > 180 then
			heading1 = heading1 - 360
		elseif heading2 - heading1 > 180 then
			heading2 = heading2 - 360
		end
		if heading1 <= heading2 then
			join_heading = heading1 - 90
		else
			join_heading = heading1 + 90
		end
		local mod_joinPoint = GetOffsetPoint(basePoint, join_heading, join_distance)	--modify the Joint Point to be between route leg jointWP 1 and 2
		route[4].x = mod_joinPoint.x
		route[4].y = mod_joinPoint.y
	end
	--les Nav situés avant le point de jonction feraient revenir l'escorte en arrière
	for n = math.min(jointWP, #route), 5, -1 do
		if route[n].id == "Nav" then table.remove(route, n) end
	end
	-- (ATO_RG_Debug03 : les anciennes boucles table.remove, vides depuis longtemps, ont été retirées)


	--adjust route for escort to leave the package
	local split_distance = 99999999												--shortest distance from escort end point to package route leg
	for n = #route - 1, 2, -1 do												--iterate backwards through route points from Split Point on
		local d = GetTangentDistance(route[n], route[n - 1], basePoint)
		if d < split_distance then												--distance to this route leg is shorter than to previous leg
			split_distance = d													--set new shortest split distance
			jointWP = n
		else																	--distance to this route leg is longer than to previous leg
			break																--stop searching
		end
		if route[n - 1].id == "Egress" then										--only search to Egress
			break
		end
	end


	if mainUnit.task == "Transport" or mainUnit.task == "Nothing" then

		--comme le groupe Transport n'a pas de retour vers sa base de départ, on se doit d'en créer pour ses escortes
		--ajoute le wpt land
		table.insert(route, { x = basePoint.x, y = basePoint.y, id = "Land", alt = basePoint.h })

		--renomme l'ancien wpt land en attack
		route[#route - 1].id = "Target"
		local targetPoint = route[#route - 1]

		--renomme le wpt join en TransmitMessage
		local altMax = 0
		for n = 1, #route do
			if route[n].id == "Split" then
				route[n].id = "Nav"
				route[n].debug = "Nav_O"
			end
			if route[n].alt > altMax then
				altMax = route[n].alt
			end
		end

		--ajoute le WPT Egress pour obtenir un CERCLE d'attente
		local egressPoint = {}
		do
			local heading = GetHeadingDegre(targetPoint, route[#route - 2])
			local holdDist = 5000
			if IsHelicopter[unitEscort.type] then holdDist = heliEscortHoldDist end
			egressPoint = GetOffsetPoint(targetPoint, heading, holdDist)
		end

		table.insert(route, #route, { x = egressPoint.x, y = egressPoint.y, id = "Egress", alt = altMax })

		--ajoute un WPT Split
		local newPoint = {}
		do
			local heading = GetHeadingDegre(basePoint, targetPoint)

			local distance = math.abs((altMax - basePoint.h) * 4)				--distance to descend from cruise alt to base elevation with 15 deg pitch
			local targetDist = GetDistance(basePoint, targetPoint)
			if IsHelicopter[unitEscort.type] then
				--hélico : entre heliJoinMinDist et heliJoinMaxDist, jamais au dela de la destination
				distance = math.max(heliJoinMinDist, math.min(distance, heliJoinMaxDist))
				if distance >= targetDist then distance = targetDist / 3 * 2 end
			else
				if distance >= GetDistance(basePoint, targetPoint) then				--descend distance bigger than distance to last WP
					distance = GetDistance(basePoint, targetPoint) / 3 * 2			--join point is 2/3 to last WP
				elseif distance < 15000 then										--descend distance less than 15 km
					distance = 15000												--split point should be at least 15 km from base
				end
			end

			newPoint = GetOffsetPoint(basePoint, heading, distance)
		end

		table.insert(route, #route, { x = newPoint.x, y = newPoint.y, id = "Split", alt = altMax })

	else	--pour les escortes de tous les autres task main

		route[#route].x = basePoint.x											--modify route to end at escort land point
		route[#route].y = basePoint.y

		--INFO ne pas supprimer, cela evite aux ESCORT de suivre les bombers jusqu'a leur base
		if GetDistance(basePoint, route[jointWP]) == split_distance then
			route[#route - 1].x = route[jointWP].x
			route[#route - 1].y = route[jointWP].y
			for n = #route - 2, jointWP, -1 do
				table.remove(route, n)
			end
		elseif GetDistance(basePoint, route[jointWP - 1]) == split_distance then
			route[#route - 1].x = route[jointWP - 1].x
			route[#route - 1].y = route[jointWP - 1].y
			for n = #route - 2, jointWP - 1, -1 do
				table.remove(route, n)
			end
		else --if a point between last Nav and Split Point is closest to escort land point
			local split_heading
			local heading1 = GetHeadingDegre(route[jointWP], route[jointWP - 1])
			local heading2 = GetHeadingDegre(route[jointWP], basePoint)
			if heading1 - heading2 > 180 then
				heading1 = heading1 - 360
			elseif heading2 - heading1 > 180 then
				heading2 = heading2 - 360
			end
			if heading1 <= heading2 then
				split_heading = heading1 - 90
			else
				split_heading = heading1 + 90
			end
			local mod_splitPoint = GetOffsetPoint(basePoint, split_heading, split_distance)	--modify the Split Point to be between last Nav and old Split Point
			route[#route - 1].x = mod_splitPoint.x
			route[#route - 1].y = mod_splitPoint.y
			for n = #route - 2, jointWP, -1 do
				table.remove(route, n)
			end
		end

		--ajoute un WPT descent, proche de la base si necessaire, cela permet aux escortes (notamment) de se poser correctement.
		local newPoint = {}
		local heading
		if IsHelicopter[unitEscort.type] then
			if GetDistance(basePoint, route[#route - 1]) > 5000 then
				heading = GetHeadingDegre(basePoint, route[#route - 1])
				--aux deux tiers du chemin, 10 km maxi : l'hélico ne repart jamais plus loin que son dernier point
				newPoint = GetOffsetPoint(basePoint, heading, math.min(10000, GetDistance(basePoint, route[#route - 1]) * 2 / 3))
				table.insert(route, #route, { x = newPoint.x, y = newPoint.y, id = "WPT Before Landind", alt = route[#route - 1].alt })
			end
		else
			heading = GetHeadingDegre(basePoint, route[#route - 1])
			newPoint = GetOffsetPoint(basePoint, heading, 30000)
			table.insert(route, #route, { x = newPoint.x, y = newPoint.y, id = "WPT Before Landing", alt = route[#route - 1].alt })
		end
	end

	--measure lenght of complete route
	local route_lenght = 0
	for n = 1, #route - 1 do
		route_lenght = route_lenght + GetDistance(route[n], route[n + 1])
	end
	route.lenght = route_lenght

	if DebugRoute then
		print("AtoRG passe CC route.lenght "..tostring(route.lenght))
	end

	return route
end
