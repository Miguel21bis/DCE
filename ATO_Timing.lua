--To define Time on target for all packages and ETA for all aircraft waypoints
--Initiated by Main_NextMission.lua
-------------------------------------------------------------------------------------------------------
-- Chaque waypoint contient sa propre alt, alt_type, speed, et speed_locked.
-- Quand l’IA se déplace d’un waypoint N vers un waypoint N+1 :
-- Elle utilise la vitesse définie dans le waypoint N+1 comme consigne pour ce segment de vol.
-- Idem pour l’altitude : l’IA cherchera à être à l’altitude du waypoint N+1 lorsqu’elle l’atteint.
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START ATO_Timing.lua =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

-- local Correction_startup_time_player = 0
local tempTxt = ""
local debugTxt_AtoT = {}
local timingQuarOccupation = {
	blue = {0,0,0,0},
	red = {0,0,0,0},
}
local TOT_TimeOccupation = {}

--table to store target TOT
local TOTtable = {
	red = {},
	blue = {},
	neutral = {},
}

local tasksInterdit = {
	CAP = true,
	AWACS = true,
	Refueling = true,
	Intercept = true,
	SAR = true,
	Transport = true,
}

-- ============================================================================
-- HELICOPTERES IA : temps au sol avant le decollage (mise en route + taxi)
-- ============================================================================
--Pourquoi: avant, un helico recevait le meme temps de taxi qu'un avion (600 s ou db_airbases[base].startup, ex: 900 s a Vuojarvi).
--Un helico ne roule pas : il decollait presque tout de suite, puis tournait sur Assemble pendant tout ce temps (constate : CSAR ~15 min en rond).
--Regle (base d'assignation de l'escadrille, pas le nombre d'helicos) :
--  - FARP, base avec parkAlertSAR, porte-avions / LHA : pas de taxi, seulement HELI_STARTUP_NOTAXI de mise en route ; flight.noTaxi = true
--    (HeliAssembleFix, dans ATO_FP_60_Loop.lua, ne pose alors pas d'orbite sur Assemble)
--  - autre base : la moitie du temps de taxi prevu pour la base, orbite Assemble comme les avions
--Joueurs / clients : non concernes (leur temps reste startup_time_player).
HELI_STARTUP_NOTAXI = HELI_STARTUP_NOTAXI or 120		--s : mise en route d'un helico IA sans taxi

--true si un helico de cette base decolle sans rouler (FARP, emplacements parkAlertSAR, porte-avions / LHA)
function HeliBaseNoTaxi(baseName)
	local base = db_airbases[baseName]
	if not base then return false end
	if type(baseName) == "string" and string.find(baseName, "FARP", 1, true) then return true end
	if base.type == "FARP" then return true end
	if base.helipadId then return true end
	if type(base.parkAlertSAR) == "table" and #base.parkAlertSAR >= 1 then return true end
	if base.unitname then return true end
	if type(baseName) == "string" and (string.find(baseName, "CV", 1, true) or string.find(baseName, "LHA", 1, true)) then return true end
	return false
end

--Temps passe au sol a un waypoint LandRefuel (ravitaillement helico), en secondes.
--L'ETA du waypoint est l'heure d'ARRIVEE : le temps d'arret s'ajoute sur le troncon qui repart de ce point.
local refuelTime = 900

local function stopTime(wp)
	if wp and wp.id == "LandRefuel" then return refuelTime end
	return 0
end

--- Recalcule les ETA d'une portion de route après suppression d'un ou plusieurs waypoints.
--- Repart d'un point d'ancrage (anchorIndex) dont l'ETA reste fiable, et propage vers l'avant
--- en utilisant la vitesse déjà stockée sur chaque waypoint (pas besoin de redéterminer vAttack/
--- vCruise/Assemble*0.9/etc, cette logique a déjà été appliquée à l'origine et reste valide
--- pour peu que route[w].speed soit correct pour CE waypoint, peu importe son prédécesseur).
--- route        : la table flight[f].route, DÉJÀ nettoyée des waypoints supprimés
--- anchorIndex  : index du waypoint dont l'ETA est fiable, point de départ du recalcul
--- endIndex     : dernier index à recalculer (par défaut #route)
--- fallbackSpeed: vitesse à utiliser si un waypoint n'a pas de .speed défini
function RecalcEtaFromAnchor(route, anchorIndex, endIndex, fallbackSpeed)

	if not route or not route[anchorIndex] or not route[anchorIndex].eta then
		return false
	end

	endIndex = endIndex or #route

	local eta = route[anchorIndex].eta

	for w = anchorIndex + 1, endIndex do
		local wp = route[w]
		local prevWp = route[w - 1]
		if wp then
			if wp.id == "Station" and prevWp and prevWp.id == "Station" then
				-- jambe Station -> Station : c'est le temps sur zone (loiter), pas une distance à parcourir, géré ailleurs
				eta = wp.eta or eta
			else
				local speed = wp.speed or fallbackSpeed

				if speed and speed > 0 then
					local leg = GetDistance(prevWp, wp)
					eta = eta + stopTime(prevWp) + (leg / speed)

					wp.eta = eta

					wp["debug"] = (wp["debug"] or "")..
						"\nRecalcEtaFromAnchor w "..w..
						"\nRecalcEtaFromAnchor eta "..eta..
						"\nRecalcEtaFromAnchor speed "..speed..
						"\nRecalcEtaFromAnchor leg "..leg
				else
					print("RecalcEtaFromAnchor: invalid speed at index "..w)
				end
			end
		end
	end

	return true
end

--- Recalcule les ETA d'une portion de route EN REMONTANT depuis un point d'ancrage FIXE
--- (typiquement Target, dont le TOT ne doit jamais être modifié).
--- route       : la table flight[f].route
--- anchorIndex : index du waypoint dont l'ETA est fixe (ex: Target) — jamais modifié
--- startIndex  : premier index à recalculer, remonte jusqu'à startIndex+1 inclus (défaut 1)
--- fallbackSpeed : vitesse de secours si un waypoint n'a pas de .speed défini
function RecalcEtaBackwardFromAnchor(route, anchorIndex, startIndex, fallbackSpeed)

	if not route or not route[anchorIndex] or not route[anchorIndex].eta then
		return false
	end

	startIndex = startIndex or 1

	local eta = route[anchorIndex].eta

	for w = anchorIndex, startIndex + 1, -1 do
		local wp = route[w]
		local prevWp = route[w - 1]
		if wp and prevWp then
			if wp.id == "Station" and prevWp.id == "Station" then
				-- jambe Station -> Station : c'est le temps sur zone (loiter), pas une distance à parcourir, géré ailleurs
				eta = prevWp.eta or eta
			else
				local speed = wp.speed or fallbackSpeed

				if speed and speed > 0 then
					local leg = GetDistance(prevWp, wp)
					eta = eta - (leg / speed) - stopTime(prevWp)

					prevWp.eta = eta

					prevWp["debug"] = (prevWp["debug"] or "")..
						"\nRecalcEtaBackwardFromAnchor w "..(w-1)..
						"\nRecalcEtaBackwardFromAnchor eta "..eta..
						"\nRecalcEtaBackwardFromAnchor speed "..speed..
						"\nRecalcEtaBackwardFromAnchor leg "..leg
				else
					print("RecalcEtaBackwardFromAnchor: invalid speed at index "..w)
				end
			end
		end
	end

	return true
end


for sideName, packs in pairs(ATO) do
	local pack_n = {}																							--table to store all package numbers. Numbe sequence needs to be adjusted to do timingh for player package ahead of all other packages
	local tabPackPrioritaire = 0																				--table pour prioriser les packages clients
	local tabPackStudied = {}

	for n = 1, #packs do
		if PlayerFlight and camp.player and sideName == camp.player.side and n == camp.player.pack_n then							--if p is the player package number

			table.insert(pack_n, 1, n)																			--insert at start of table
			tabPackStudied[n] = true
		elseif PlayerFlight and camp.client then

			for i=1, Multi.NbGroup do
				if sideName == camp.client[i].side and n == camp.client[i].pack_n and not tabPackStudied[n] then
					table.insert(pack_n, tabPackPrioritaire+1, n)
					tabPackPrioritaire = tabPackPrioritaire+1																			--insert at the end of table
					tabPackStudied[n] = true
				elseif  not tabPackStudied[n] then																										--if p is not th eplayer package number
					table.insert(pack_n, n)																				--insert at the end of table
					tabPackStudied[n] = true
				end
			end
		end

		if not tabPackStudied[n] then
			table.insert(pack_n, n)																				--insert at the end of table
			tabPackStudied[n] = true
		end
	end


	--iterate through package numbers (player package always comes first)
	for k,p in ipairs(pack_n) do

		local player_start_shift = 0																			--waypoint time shift to start player at mission start
		local shiftDefined = false																				--vrai des qu'un vol joueur / client du package a fixe le decalage

		local mainFlight = packs[p].main[1]
		local tot = 0 																							--set time on target in seconds after mission start

		if packs[p].main and mainFlight and mainFlight.tot then
			-- _affiche(pack[p].main, "AtoT pack[p].main")
		elseif not packs[p].main then
			print("DEBUG: pack["..tostring(p).."].main is nil")
			_affiche(packs[p], "AtoT pack[p] (main missing)")
		elseif not mainFlight then
			print("DEBUG: pack["..tostring(p).."].main[1] is nil")
			_affiche(packs[p].main, "AtoT pack[p].main (main[1] missing)")
			if not packs[p].main or not mainFlight then
				print("AtoT Critical: invalid main package p="..tostring(p))
				break
			end
		end

		--package already has a tot (target package for player intercept)
		if mainFlight.tot then
			tot = mainFlight.tot																			--set package tot
			TOTtable[sideName][mainFlight.target_name] = tot															--store TOT for target

			if Debug.debug then
				print("TOT REUSE", sideName, mainFlight.target_name, "stored="..tostring(TOTtable[sideName][mainFlight.target_name]))
			end

		elseif TOTtable[sideName][mainFlight.target_name] then														--target already has a TOT assigned from another package
			if mainFlight.standoff == nil or mainFlight.standoff <= 15000 then		--if package overflies the target, add 15 seconds tot interval between multi-packages
				TOTtable[sideName][mainFlight.target_name] = TOTtable[sideName][mainFlight.target_name] + 15
			end
			tot = TOTtable[sideName][mainFlight.target_name]															--give this package the same TOT

			local earliest = mainFlight.tot_from + mission_ini.startup_time_player   --600														--earliest TOT is 10 minutes after tot_from to make sure it is at least 10 minutes after mission start


			if mainFlight.standoff and mainFlight.standoff > 0 then															--for strikes
				if mainFlight.vAttack and mainFlight.vAttack > 0 then
					earliest = earliest + mainFlight.standoff / mainFlight.vAttack
				else
					print("AtoT Critical: invalid vAttack for "..tostring(mainFlight.type))
				end		--earliest TOT to make sure that aircraft always spawn 10 minutes ahead of IP at mission start

			else

			end
			local latest = mainFlight.tot_to												--latest TOT

			if tot < earliest then																		--if this tot is too early for this package
				-- tot = earliest
				local randtot = 0
				if earliest < latest/2 then
					randtot = math.random(earliest, latest/2)
				else
					earliest = math.floor(earliest)
					latest = math.floor(latest)

					if earliest > latest then
						latest = earliest
					end

					randtot = math.random(earliest, latest)
				end

				tot = randtot
				if Debug.debug then print("AtoT Ab tot < earliest tot: "..tostring(tot).." |randtot: "..tostring(randtot) ) end

			elseif tot > latest	then																	--if this tot is too late for this package
				tot = latest																			--give package the latest possible tot
				if Debug.debug then print("AtoT Ac  tot > latest  "..tostring(tot) ) end
			end
			if earliest > latest then																	--if there is no valid TOT
				tot = earliest
				if Debug.debug then print("AtoT Ad earliest  "..tostring(earliest) .." >latest ".. tostring(latest)) end
			end
		else
			-- local earliest = pack[p].main[1].tot_from + 2400 + mission_ini.startup_time_player		--600
			local earliest = mainFlight.tot_from + mission_ini.startup_time_player		--600												--earliest TOT is 10 minutes after tot_from to make sure it is at least 10 minutes after mission start

			if mainFlight.task == "AWACS" or mainFlight.task == "Refueling" then
				earliest = mainFlight.tot_from
			elseif mainFlight.task == "AFAC" then
				earliest = earliest
			end

			if (mainFlight.standoff and mainFlight.standoff > 0 ) and mainFlight.task ~= "CAP" then															--for strikes
				if not mainFlight.vAttack then
					print("AtoT Bug: no vAttack p "..p.." for this "..mainFlight.type.." |loadout_name:| "..mainFlight.loadout_name)
					print("task: "..mainFlight.task)
					os.execute 'pause'
				end
				earliest = earliest + mainFlight.standoff / mainFlight.vAttack		--earliest TOT to make sure that aircraft always spawn 10 minutes ahead of IP at mission start
			end

						--wargame airlift : pour un vol Transport, le TOT vise l'atterrissage final (derniere WP).
			--Il doit donc laisser le temps de voler TOUTE la route (base > Load > Drop > base),
			--sinon le vol devient "air start" en plein milieu de la route (Taxi et Departure supprimes).
			if mainFlight.task == "Transport" and mainFlight.route then
				local isAirlift = false
				local routeLen = 0
				local stops = 0
				for w = 1, #mainFlight.route do
					stops = stops + stopTime(mainFlight.route[w])
					if mainFlight.route[w].id == "Load" then isAirlift = true end
					if w > 1 then routeLen = routeLen + GetDistance(mainFlight.route[w - 1], mainFlight.route[w]) end
				end
				local vRef = (mainFlight.loadout and mainFlight.loadout.vCruise) or mainFlight.vCruise
				if isAirlift and vRef and vRef > 0 then
					earliest = earliest + routeLen / (vRef * 0.9) + stops	--0.9 = meme vitesse mini que le calcul des ETA en amont
				end
			end

			-- local latest = pack[p].main[1].tot_to
			local latest = mainFlight.tot_to + mission_ini.startup_time_player 															--latest TOT
			-- local latest = pack[p].main[1].tot_to + mission_ini.mission_duration

			if latest > mission_ini.mission_duration   then
				latest = math.random(mission_ini.mission_duration - (mission_ini.mission_duration/3), mission_ini.mission_duration )
			end

			if earliest > latest then																	--if there is no valid TOT
				tot = earliest
			else

				--divise le temps possible par quartTime
				-- pour peupler chaque quart par un TOT, si c'est possible
				local randtot
				if mainFlight.task ~= "AWACS" and mainFlight.task ~= "Refueling" and mainFlight.task ~= "SAR" and mainFlight.task ~= "Intercept" then
					local i = 1
					local i_choice = 1
					repeat
						i_choice = math.random(1, 4)
						i=i+1
					until timingQuarOccupation[sideName][i_choice] == 0 or i > 20

					if i > 20 then
						-- print("AtoT i: "..i.." reset Quart ")
						TOT_TimeOccupation[#TOT_TimeOccupation+1]= DeepCopy(timingQuarOccupation)
						timingQuarOccupation[sideName] =  {0,0,0,0}
						repeat
							i_choice = math.random(1, 4)
							i=i+1
						until timingQuarOccupation[sideName][i_choice] == 0 or i > 40
					end
					-- local quartTime = (latest - earliest) / 4
					local quartTime = math.floor((latest - earliest) / 4)

					if quartTime < 1 then
						quartTime = 1
					end

					local quartStart = earliest + ((i_choice - 1) * quartTime)
					local quartEnd   = quartStart + quartTime

					--ERROR en bas, ne respecte pas le startup_time_player
					-- randtot = math.random(0, quartTime)

					randtot = math.random(quartStart, quartEnd)
					timingQuarOccupation[sideName][i_choice] = randtot.." _ "..mainFlight.target_name
				else
					earliest = math.floor(earliest)
					latest = math.floor(latest)

					if earliest > latest then
						latest = earliest
					end

					randtot = math.random(earliest, latest)
				end

				tot = randtot

			end
			TOTtable[sideName][mainFlight.target_name] = tot															--store TOT for target

		end

		local main_vCruise = mainFlight.vCruise															--set package cruise speed
		local main_vAttack = mainFlight.vAttack															--set package attack speed

		local targetWpByFlight = {}														--numéro du WP cible de CHAQUE vol (relu dans la 2e boucle)
		local partial_station = 0																				--local variable to hold time that an orbiting flight is already on station at mission start

		for role, flight in pairs(packs[p]) do																	--iterate through roles in package (main, SEAD, escort)
			--flight route offset within package (lateral and ETA)
			for f = 1, #flight do																				--iterate through flights in roles
				-- local target_wp = 1

				if flight[f].loadout.vCruise then main_vCruise = flight[f].loadout.vCruise end
				if flight[f].loadout.vAttack then main_vAttack = flight[f].loadout.vAttack end

				flight[f].eta_offset = 0																	--ETA delay in seconds for longitudinal flight separation
				--not any of these tasks, as these do not operate with simultaneous flights on the same route
				-- définir une table de lookup une fois, en haut du fichier / avant la boucle
				-- local tasksInterdit = {"CAP", "AWACS", "Refueling", "Intercept", "SAR", "Transport"}

				if not tasksInterdit[flight[f].task] then
					local tSeparation = 8																	--basic separation between flights in seconds at cruise speed
					local separation = tSeparation * main_vCruise													--basic separation between flights in meters
					local offset = separation																		--lateral offset of flight route in meters from route of lead flight

					if role == "main" or  role == "Strike" or  role == "Anti-ship Strike" then
						if math.floor((f - 1) / 3) == (f - 1) / 3 then											--flight 1, 4, 7...
							offset = 0
							flight[f].eta_offset = tSeparation * ((f - 1) / 3 * 2)								--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 2) / 3) == (f - 2) / 3 then										--flight 2, 5, 8...
							offset = separation																	--to the right side of lead flight
							flight[f].eta_offset = tSeparation * ((f - 2) / 3 * 2 + 1)							--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 3) / 3) == (f - 3) / 3 then										--flight 3, 6, 9...
							offset = separation * -1															--to the left side of lead flight
							flight[f].eta_offset = tSeparation * ((f - 3) / 3 * 2 + 1)							--ETA delay in seconds for longitudinal flight separation
						end
					elseif role == "SEAD" then
						offset = separation / 2																	--all SEAD routes are offset slightly to the right
						if math.floor((f - 1) / 3) == (f - 1) / 3 then											--flight 1, 4, 7...
							flight[f].eta_offset = -60 + tSeparation * ((f - 1) / 3)							--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 2) / 3) == (f - 2) / 3 then										--flight 2, 5, 8...
							offset = offset - separation														--to the left side of lead flight
							flight[f].eta_offset = -60 + tSeparation * ((f - 2) / 3)							--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 3) / 3) == (f - 3) / 3 then										--flight 3, 6, 9...
							offset = offset + separation														--to the right side of lead flight
							flight[f].eta_offset = -60 + tSeparation * ((f - 3) / 3)							--ETA delay in seconds for longitudinal flight separation
						end
					elseif role == "Escort" then
						offset = separation / -2																--all escort routes are offset slightly to the left
						if math.floor((f - 1) / 4) == (f - 1) / 4 then											--flight 1, 5, 9...
							flight[f].eta_offset = -90 + tSeparation * ((f - 1) / 4)							--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 2) / 4) == (f - 2) / 4 then										--flight 2, 6, 10...
							offset = offset + separation * (3 + ((f - 2) / 4))									--to the right side of lead flight
							flight[f].eta_offset = tSeparation * ((f - 2) / 4)									--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 3) / 4) == (f - 3) / 4 then										--flight 3, 7, 11...
							offset = offset - separation * (3 + ((f - 3) / 4))									--to the left side of lead flight
							flight[f].eta_offset = tSeparation * ((f - 3) / 4)									--ETA delay in seconds for longitudinal flight separation
						elseif math.floor((f - 4) / 4) == (f - 4) / 4 then										--flight 4, 8, 12...
							flight[f].eta_offset = -240 + tSeparation * ((f - 4) / 4)							--ETA delay in seconds for longitudinal flight separation
						end
					elseif role == "Escort Jammer" then
						offset = 0
						flight[f].eta_offset = tSeparation														--escort jammer flies in the center of strike package
					elseif role == "Flare Illumination" then
						offset = 0
						flight[f].eta_offset = -120																--flare illumination flies 2 minutes ahead
					elseif role == "Laser Illumination" then
						offset = 0
						flight[f].eta_offset = tSeparation * 3													--laser illumination flies slightly behind strike package
					end

					--TODO, inutile ou bizarre, les transport sont interdit plus haut
					if mainFlight.task == "Transport" or mainFlight.task == "Nothing" then
                        for w = 3, #flight[f].route - 1 do                              --iterate through all waypoints that require lateral offset (taxi, departure and landing WP exluded)
                            if flight[f].route[w].id ~= "Target" and flight[f].route[w].id ~= "LandRefuel" then   --Target and refuel WP do not need lateral offset
                                local inbound_heading = GetHeadingDegre(flight[f].route[w - 1], flight[f].route[w]) --inbound heading to WP of lead flight
                                local outbound_heading = GetHeadingDegre(flight[f].route[w], flight[f].route[w + 1]) --outbound heading from WP of lead flight
                                local delta_heading = GetDeltaHeading(inbound_heading, outbound_heading) --amount of heading change at WP

                                if delta_heading < 66 and delta_heading > -66 then      --if heading change is small, flights stay at the present side of lead flight (check turn)
                                    local alpha = inbound_heading + 90 + (delta_heading / 2)
                                    local dist = offset / math.cos(math.rad(delta_heading / 2))
                                    local offset_WP = GetOffsetPoint(flight[f].route[w], alpha, dist)
                                    flight[f].route[w].x = offset_WP.x
                                    flight[f].route[w].y = offset_WP.y
                                else --if heading change is big, flights switch side from lead flight (tactical turn and cross turn)
                                    local alpha = outbound_heading - 90 + ((180 - delta_heading) / 2)
                                    local dist = offset / math.cos(math.rad((180 - delta_heading) / 2))
                                    local offset_WP = GetOffsetPoint(flight[f].route[w], alpha, dist)
                                    flight[f].route[w].x = offset_WP.x
                                    flight[f].route[w].y = offset_WP.y
                                    offset = offset * -1 --switch side
                                end
                            end
                        end

					else	-- tous les autres tasks

						if #flight[f].route >= 4 then
							for w = 3, #flight[f].route - 1 do															--iterate through all waypoints that require lateral offset (taxi, departure and landing WP exluded)
								if flight[f].route[w].id ~= "Target" and flight[f].route[w].id ~= "WPT Before Landing" and flight[f].route[w].id ~= "LandRefuel" then --Target and refuel WP do not need lateral offset

									local inbound_heading, outbound_heading, delta_heading

									if mainFlight.route[w] and mainFlight.route[w+1] and mainFlight.route[w-1] then
										inbound_heading = GetHeadingDegre(mainFlight.route[w - 1], mainFlight.route[w], mainFlight)		--inbound heading to WP of lead flight
										outbound_heading = GetHeadingDegre(mainFlight.route[w], mainFlight.route[w + 1], mainFlight)		--outbound heading from WP of lead flight
										delta_heading = GetDeltaHeading(inbound_heading, outbound_heading)			--amount of heading change at WP
									end

									if delta_heading then
										if delta_heading < 66 and delta_heading > -66 then									--if heading change is small, flights stay at the present side of lead flight (check turn)
											local alpha = inbound_heading + 90 + (delta_heading / 2)
											local dist = offset / math.cos(math.rad(delta_heading / 2))
											local offset_WP = GetOffsetPoint(flight[f].route[w], alpha, dist)
											flight[f].route[w].x = offset_WP.x
											flight[f].route[w].y = offset_WP.y
										else																				--if heading change is big, flights switch side from lead flight (tactical turn and cross turn)
											local alpha = outbound_heading - 90 + ((180 - delta_heading) / 2)
											local dist = offset / math.cos(math.rad((180 - delta_heading) / 2))
											local offset_WP = GetOffsetPoint(flight[f].route[w], alpha, dist)
											flight[f].route[w].x = offset_WP.x
											flight[f].route[w].y = offset_WP.y
											offset = offset * -1															--switch side
										end
									end
								end
							end
						else
							print("AtoT Bug role :"..role.." f: "..f)
							_affiche(flight[f], "ATO_Timing Bug with route length < 4 :")
							print("(↑↑↑...) ATO_Timing Bug with route length < 4  (...↑↑↑)")
							os.execute 'pause'

						end
					end
				end
			end


			-- Chaque waypoint contient sa propre alt, alt_type, speed, et speed_locked.
			-- Quand l’IA se déplace d’un waypoint N vers un waypoint N+1 :
			-- Elle utilise la vitesse définie dans le waypoint N+1 comme consigne pour ce segment de vol.
			-- Idem pour l’altitude : l’IA cherchera à être à l’altitude du waypoint N+1 lorsqu’elle l’atteint.


			--set WP ETAs going backwards from target to take off
			-- local startUp_time = 600
			for f = 1, #flight do
				local startUp_time = 600				--buffer pour décollage au sol (mise en route + taxi), affiné par db_airbases[base].startup
				local airSpawn_buffer = 300			--buffer pour spawn en vol (assemblage/radio), indépendant du taxi au sol
				local target_wp = 1					--WP cible de CE vol
				tempTxt = ""
				-- local target_wp
				if flight[f].player or flight[f].client then --for player flight
                    if mission_ini.startup_time_player then --if player value defined in camp -- modification M17.b Option F-14B, changement du temps avant start, possible � chaque mission plutot qu'au demarrage de la campagne
                        startUp_time = mission_ini.startup_time_player --use this value instead
                        -- elseif camp.startup then										--if player value defined in camp
                        -- 	start_up_time = camp.startup							--time for player start-up
                    else
                        startUp_time = startUp_time +  300               --if player start-up is undefined, add 5 minutes as default
                     end
				else
					if db_airbases[flight[f].base].startup then						--if there is a specific value defined for that airbase, use this instead
						startUp_time = db_airbases[flight[f].base].startup
					end

					--HELICOPTERES IA : pas de taxi sur FARP / parkAlertSAR / porte-avions, moitie du taxi ailleurs (voir HeliBaseNoTaxi en tete de fichier)
					if IsHelicopter and IsHelicopter[flight[f].type] then
						if HeliBaseNoTaxi(flight[f].base) then
							startUp_time = HELI_STARTUP_NOTAXI
							flight[f].noTaxi = true
						else
							startUp_time = startUp_time / 2
							flight[f].noTaxi = nil
						end
						tempTxt = "AtoT HELI "..tostring(flight[f].name).." "..tostring(flight[f].type).." base "..tostring(flight[f].base).." task "..tostring(flight[f].task)
							.." startUp_time "..tostring(startUp_time).." noTaxi "..tostring(flight[f].noTaxi)
					end

                end

				table.insert(debugTxt_AtoT, tempTxt)

				if flight[f].loadout.vCruise then main_vCruise = flight[f].loadout.vCruise end
				if flight[f].loadout.vAttack then main_vAttack = flight[f].loadout.vAttack end

				-- AJOUT : pas de vAttack (Transport, helico, escorte de Transport...) -> on prend vCruise
				if not main_vAttack then
					if Debug.debug then print("AtoT: pas de vAttack pour "..tostring(flight[f].type).." task="..tostring(flight[f].task).." role="..tostring(role).." -> vCruise utilise") end
					main_vAttack = main_vCruise
				end

				--flight TOT for packages continously covering a station
				if flight[f].task == "AWACS" or flight[f].task == "Refueling" or flight[f].task == "AFAC" then		--flight is part of a package that continously covers a station
					local available_station_coverage = #flight * flight[f].loadout.tStation							--total time that station can be covered
					local required_station_coverage = flight[f].tot_to - flight[f].tot_from	+ flight[f].loadout.tStation	--total time that station must be covered
					local station_uncovered = required_station_coverage - available_station_coverage				--total time that station is uncovered

					if station_uncovered <= 0 then																	--station can be covered continously
						if f == 1 then																				--for first flight in package
							partial_station = math.random(0, flight[f].loadout.tStation)													--set time that first flight was already on station at mission start
							if camp.time + flight[f].tot_from - partial_station < mission_ini.dawn and flight[f].loadout.night == false then		--if before dawn and not night capable
								partial_station = camp.time - mission_ini.dawn																--make partial_station to match dawn
							elseif camp.time + flight[f].tot_from - partial_station < mission_ini.dusk and flight[f].loadout.day == false then		--if before dusk and not day capable
								partial_station = camp.time - mission_ini.dusk																--make partial_station to match dusk
							end
						end

						tot = flight[f].tot_from + (f - 1) * flight[f].loadout.tStation + 1							--flight TOT (+1 second so that first flight spanwns at mission start a little ahead of station)
						tot = tot - partial_station																--remove time that the first flight was already on station at mission start
					else																							--station cannot be covered continously
						if f == 1 then																				--for first flight in package
							local from = flight[f].tot_from - flight[f].loadout.tStation							--first possible station start
							local to = flight[f].tot_to / #flight - flight[f].loadout.tStation						--last possible station start
							if from <= to then
								tot = math.random(from, to) + 1
							else
								tot = from + 1
							end
							if tot < 0 then																			--if tot is before mission start
								partial_station = tot * -1															--time on station until mission start
							else																					--tot after mission start
								partial_station = 0																	--time already on station is zero
							end
						else
							tot = tot + flight[f].tot_to / #flight
						end
						-- print("AtoT Cb  tot   "..tostring(tot) )
					end
				end

				if flight[f].task == "CAP" then
					if f == 1 then																				--for first flight in package
						tot = tot
					else
						tot = tot +  (flight[f].loadout.tStation * #flight) - flight[f].loadout.tStation
					end
				end

				--flight TOT for interceptors
				if flight[f].task == "Intercept" or flight[f].task == "SAR" then
					flight[f].route[1].eta = 0									--interceptors only have one waypoint and start at mission start (but idle until activated by EWR)
				end
				--find target WP
				if not tot then
					_affiche(flight[f], "Bug TOT with: ")
				end


				--***********************************////////////////////////////////////////////////////////////////////////////
				--Make ETA at target the TOT plus ETA offset for flight tSeparation within package
				--Déterminer l'heure d'arrivée prévue à la cible en ajoutant le décalage TOT et ETA pour la séparation des vols dans le cadre du package.
				--***********************************////////////////////////////////////////////////////////////////////////////

				local eta = tot + flight[f].eta_offset

				if role == "main" and f == 1 then
					TOTtable[sideName][mainFlight.target_name] = eta
				end

				for w = 1, #flight[f].route do									--iterate through all waypoints of flight
					if flight[f].route[w].id == "Target" or flight[f].route[w].id == "Station" or flight[f].route[w].id == "Sweep" then	--if target WP is found (target or orbit start)
						flight[f].route[w].eta = eta							--set ETA for target WP
						target_wp = w											--store target WP number
						if flight[f].player then								--if this is the player flight
							camp.player.tgt_wp = w								--store the target wp for the player
						elseif flight[f].client then								--if this is the player flight
							camp.client[flight[f].IdClient].tgt_wp = w								--store the target wp for the player
						end

						flight[f].route[w]["debug"] = (flight[f].route[w]["debug"] or "")..
							"\n AtoT_TargetWPT  eta "..eta..
							"\n AtoT_TargetWPT w "..w..
							"\n AtoT_TargetWPT eta_offset: "..flight[f].eta_offset

						break
					end
				end

				--flight TOT for ferry flight (Nothing task)
				if flight[f].task == "Nothing" or flight[f].task == "Transport" then

					--store target WP number (destination WP)
					target_wp = #flight[f].route
					flight[f].route[target_wp].eta = eta					--set ETA for target WP (destination WP)
					flight[f].route[target_wp].speed = flight[f].loadout.vCruise or main_vCruise						--set NEWSPEED

					if flight[f].player then									--if this is the player flight
						camp.player.tgt_wp = target_wp - 1					--store the target wp for the player
					elseif flight[f].client then								--if this is the player flight
						camp.client[flight[f].IdClient].tgt_wp = target_wp - 1								--store the target wp for the player
					end

					flight[f].route[target_wp]["debug"] = (flight[f].route[target_wp]["debug"] or "")..
						"\n AtoT_TargetWPT ferry flight eta "..eta..
						"\n AtoT_TargetWPT  target_wp "..target_wp

				end



				targetWpByFlight[flight[f]] = target_wp
				if target_wp == 1 and #flight[f].route > 3 then		--aucun WP Target/Station/Sweep : anormal, on trace
					table.insert(debugTxt_AtoT, "AtoT ATTENTION pas de WP Target/Station/Sweep : task "..tostring(flight[f].task)..
						" type "..tostring(flight[f].type).." target "..tostring(flight[f].target_name).." nbWP "..#flight[f].route)
				end

				--***********************************////////////////////////////////////////////////////////////////////////////
				--set WP ETAs going forward from target to landing
				--set WP ETAs going forward from target to landing
				--***********************************////////////////////////////////////////////////////////////////////////////

				local speed
				local safeWpt = false
				for w = target_wp + 1, #flight[f].route  do						--iterate through flight waypoints from target foward
					speed = main_vCruise												-- ATO_T_Debug01 vCruise by default
					-- local speed = main_vCruise

					if flight[f].route[w].id == "Station" then					--if WP is the end point of an orbit station

						if not flight[f].loadout.tStation then
							flight[f].loadout.tStation = 3600
						end

						eta = flight[f].route[w - 1].eta + flight[f].loadout.tStation	--WP ETA is orbit start WP ETA plus on station time
						if eta > mission_ini.dawn and flight[f].loadout.day == false then	--if ETA after dawn and not day capable
							eta = mission_ini.dawn										--make dawn the orbit end ETA
						elseif eta > mission_ini.dusk and flight[f].loadout.night == false then	--if ETA after dusk and not night capable
							eta = mission_ini.dusk										--make dusk the orbit end ETA
						end
						flight[f].route[w].eta = eta							--set ETA at waypoint
						flight[f].route[w].speed = speed						--set NEWSPEED
					else
						if flight[f].route[w].id == "Egress" then
							speed = main_vAttack										--egress from target is at attack seed
						else
							speed = main_vCruise										--everything else is at cruise speed
						end

						if flight[f].task == "Reconnaissance" and flight[f].route[w].id == "Border Out" then
							safeWpt = true										--reconnaissance is at attack speed in hostile territory
						end
						if flight[f].task == "Reconnaissance" and not safeWpt then
							speed = main_vAttack										--reconnaissance is at attack speed in hostile territory
						elseif flight[f].task == "Reconnaissance" and safeWpt then
							speed = main_vCruise										--reconnaissance is at cruise speed in safe territory
						end

						if flight[f].loadout.vCruise then
							if speed < flight[f].loadout.vCruise then
								speed = flight[f].loadout.vCruise
							end
						end

						local leg = GetDistance(flight[f].route[w - 1], flight[f].route[w])	--measure lenght of the next route leg
						if speed and speed > 0 then
							eta = eta + stopTime(flight[f].route[w - 1]) + leg / speed
						else
							print("AtoT Critical: invalid speed")
						end								--calculate ETA at next waypoint

						flight[f].route[w].eta = eta							--set ETA at waypoint
						flight[f].route[w].speed = speed						--set NEWSPEED
						flight[f].route[w]["debug"] = (flight[f].route[w]["debug"] or "") ..
							"\nAtoT_TargetToLanding id " .. flight[f].route[w].id ..
							"\nAtoT_TargetToLanding eta " .. eta ..
							"\nAtoT_TargetToLanding w " .. w ..
							"\nAtoT_TargetToLanding speed w " .. speed ..
							"\nAtoT_TargetToLanding leg [w - 1]TO[w] " .. leg

					end
				end

				--***********************************////////////////////////////////////////////////////////////////////////////
				--set WP ETA landing
				--***********************************////////////////////////////////////////////////////////////////////////////
				-- local wptAfterTargetTxt
				if flight[f].task ~= "Nothing" and flight[f].task ~= "Transport" then
					if target_wp >= 2 and target_wp + 1 >= #flight[f].route then
						local wptLandind = #flight[f].route
						speed = main_vCruise										--everything else is at cruise speed

						local leg = GetDistance(flight[f].route[#flight[f].route - 1], flight[f].route[wptLandind])	--measure lenght of the next route leg

						if speed and speed > 0 then
							eta = eta + leg / speed
						else
							print("AtoT Critical B: invalid speed")
						end									--calculate ETA at next waypoint
						flight[f].route[wptLandind].eta = eta				--set ETA at waypoint
						flight[f].route[wptLandind].speed = speed						--set NEWSPEED

						flight[f].route[wptLandind]["debug"] = (flight[f].route[wptLandind]["debug"] or "") ..
							"\nAtoT_wptAfterTargetTxt  |speed: "..speed..
							"\nAtoT_wptAfterTargetTxt  |leg: "..leg.." |eta: "..eta

					end
				end

				--***********************************////////////////////////////////////////////////////////////////////////////
				-- iterate through flight waypoints from target backwards
				-- Itérer les waypoints du vol en partant de target vers l’arrière
				--***********************************////////////////////////////////////////////////////////////////////////////
				eta = tot + flight[f].eta_offset								--reset target WP ETA
				local etaSpawn = tot + flight[f].eta_offset

				local safeWptBefore = false
				for w = target_wp, 2, -1 do
					if flight[f].route[w] then
						speed = flight[f].loadout.vCruise or main_vCruise
						local debug_TgtToLand = "\nAtoT_TgtTakeOff speed_F "..speed

						if w == target_wp then
							speed = flight[f].loadout.vAttack or main_vAttack
							debug_TgtToLand = debug_TgtToLand.."\nAtoT_TgtTakeOff speed_G1 target_wp "..speed
						elseif flight[f].route[w].id == "Attack" then
							speed = flight[f].loadout.vAttack or main_vAttack
							debug_TgtToLand = debug_TgtToLand.."\nAtoT_TgtTakeOff speed_G2 Attack "..speed
						elseif flight[f].route[w].id == "Assemble" then
							speed = (flight[f].loadout.vCruise or main_vCruise) * 0.9
							debug_TgtToLand = debug_TgtToLand.."\nAtoT_TgtTakeOff speed_H "..speed
						end

						local minCruise = (flight[f].loadout.vCruise or main_vCruise) * 0.9
						if speed < minCruise then
							speed = minCruise
							debug_TgtToLand = debug_TgtToLand.."\nAtoT_TgtTakeOff speed_I "..speed
						end

						if flight[f].task == "Reconnaissance" and flight[f].route[w].id == "Border In" then
							safeWptBefore = true										--reconnaissance is at attack speed in hostile territory
						end
						if flight[f].task == "Reconnaissance" and not safeWptBefore then
							speed = main_vAttack										--reconnaissance is at attack speed in hostile territory
						elseif flight[f].task == "Reconnaissance" and safeWptBefore then
							speed = main_vCruise										--reconnaissance is at cruise speed in safe territory
						end

						local leg = GetDistance(flight[f].route[w], flight[f].route[w - 1])
						if speed and speed > 0 then
							eta = eta - (leg / speed)
							etaSpawn = etaSpawn - (leg / speed)
						else
							print("AtoT Critical C: invalid speed")
						end
						eta = eta - stopTime(flight[f].route[w - 1])
						etaSpawn = etaSpawn - stopTime(flight[f].route[w - 1])


						flight[f].route[w-1]["debug"] = (flight[f].route[w-1]["debug"] or "")..
							debug_TgtToLand.."\nAtoT_TgtTakeOff eta J "..eta.." leg "..leg

						-- Cas du premier WP
						if w - 1 == 1 then
							-- Spawn au sol, on ajoute le temps de startup/taxi (dépend de la base / distance de taxi ; helicos : voir HeliBaseNoTaxi)
							eta = eta - startUp_time
							flight[f].route[w - 1].eta = eta
							--temps au sol reellement retenu pour ce vol (lu par le detecteur |+T13| de ATO_FP_60_Loop.lua)
							flight[f].route[w - 1].baseStartup = startUp_time

							-- Spawn en vol : marge fixe par défaut, indépendante du taxi/startup au sol
							etaSpawn = etaSpawn - airSpawn_buffer
							flight[f].route[w - 1].etaSpawn = etaSpawn

						elseif w - 1 == 2 then
							flight[f].route[w - 1].baseStartup = startUp_time
						-- 	-- WP 2, form-up/taxi
						-- 	eta = eta - startUp_time
						-- 	flight[f].route[w - 1].eta = eta
						end

						-- Sauvegarde systématique des deux valeurs
						flight[f].route[w-1].eta = eta
						flight[f].route[w-1].etaSpawn = etaSpawn

						flight[f].route[w-1]["debug"] = (flight[f].route[w-1]["debug"] or "")..
							"\nAtoT_TgtTakeOff eta K "..eta.." WPT: "..w..
							"\nAtoT_TgtTakeOff etaSpawn L "..etaSpawn.." WPT: "..w

						flight[f].route[w].speed = speed

						if (flight[f].player or flight[f].client) and w - 1 == 1 then
							--plusieurs vols humains : celui qui doit partir le plus tot part au debut de mission
							if not shiftDefined or -eta > player_start_shift then
								player_start_shift = 0 - eta
								shiftDefined = true
							end
						end
					end
				end


			end
		end

		-- Ajuster le TOT pour toutes les occurences dans pack[p].main
		for i = 1, #packs[p].main do
			if packs[p].main[i].target_name and TOTtable[sideName][packs[p].main[i].target_name] then
				TOTtable[sideName][packs[p].main[i].target_name] = TOTtable[sideName][packs[p].main[i].target_name] + player_start_shift
			end
		end


		for _, flight in pairs(packs[p]) do
			for f = 1, #flight do

				local target_wp = targetWpByFlight[flight[f]] or 1		--WP cible propre à ce vol, pas celui du dernier vol de la 1re boucle

				if flight[f].loadout.vCruise then main_vCruise = flight[f].loadout.vCruise end
				if flight[f].loadout.vAttack then main_vAttack = flight[f].loadout.vAttack end

				for w = 1, #flight[f].route do
					if not flight[f].route[w].eta then
						flight[f].route[w].eta = 0
					end

					if flight[f].route[w].id == "Station" and flight[f].route[w].eta + player_start_shift < 0 then		--Start or end of a station would be shifted before mission start
						flight[f].route[w].eta = 1																	--adjust WP eta to mission start
					else
						flight[f].route[w].eta = flight[f].route[w].eta + player_start_shift							--adjust WP eta by time difference for player to start at mission start
						if flight[f].route[w].etaSpawn then
							flight[f].route[w].etaSpawn = flight[f].route[w].etaSpawn + player_start_shift
						end

						flight[f].route[w]["debug"] = (flight[f].route[w]["debug"] or "")..
							"\nAtoT_eta player_start_shift "..player_start_shift.." WPT: "..w..
							"\nAtoT_eta suite_start_shift new eta "..flight[f].route[w].eta
					end
				end

				--Air starts

				local airstart = 0							--if TOT causes a take off before mission start, flight becomes air start and this variable gets the number of the spawn WP
				local deltaETA = 0

				for w = target_wp - 1, 1, -1 do							--iterate through waypoints backwards

					--ETA before mission start
					if ( flight[f].route[w].eta < 0 ) and not (flight[f].client or flight[f].player) then

						deltaETA = flight[f].route[1].eta

						--find flight position at mission start and make it a WP
						local heading = GetHeadingDegre(flight[f].route[w + 1], flight[f].route[w])		--heading from last WP with positive ETA

						----review

						--TODO, revoir cette partie, y'a souvent erreur d'ETA ici
						local dist = flight[f].route[w + 1].eta * flight[f].route[w + 1].speed							--distance covered from mission start to first positive ETA

						local wasRefuel = flight[f].route[w].id == "LandRefuel"		--air start sur le point d'escale d'un helico
						if dist > GetDistance(flight[f].route[w], flight[f].route[w + 1]) then	--if distance is ahead of WP (caused by extra minutes at take off WP), keep spawn point over take off point but adjust id and alt for air spawn

							flight[f].route[w].name = "Create Spawn Wp in AtoTiming "..flight[f].route[w].id.." "..tostring(debug.getinfo(1).currentline)
							flight[f].route[w].id = "Spawn"
							--v1.7.73 : le Spawn prend l'altitude du WP suivant (avant : alt = alt, donc l'altitude du WP au sol, ex. 7 m)
							flight[f].route[w].alt = flight[f].route[w + 1].alt
							flight[f].route[w].eta = 0											--ETA of WP is at mission start
							if wasRefuel then flight[f].route[w].etaSpawn = nil end				--sinon une ETA negative revient plus bas

						else							--else move the spawn point to new location

							local offset_WP = GetOffsetPoint(flight[f].route[w + 1], heading, dist)

							flight[f].route[w] = {
								name = "Create Spawn Wp in AtoTiming "..flight[f].route[w].id.." "..tostring(debug.getinfo(1).currentline),
								x = offset_WP.x,
								y = offset_WP.y,
								eta = 0,												--ETA of WP is at mission start
								id = "Spawn",											--WP is spawn point
								alt = flight[f].route[w + 1].alt,
								speed = flight[f].route[w + 1].speed,													--set NEWSPEED
							}
						end

						airstart = w											--store the number of the spawn WP (WPs ahead will be removed)
						break

					end
				end


				if Data_divers[flight[f].type] and Data_divers[flight[f].type].fuelStupidNeedAirSpawn then
					flight[f].route[1].name = "Create Spawn Wp fuelStupidNeedAirSpawn in AtoTiming "..flight[f].route[1].id.." "..tostring(debug.getinfo(1).currentline)
					flight[f].route[1].id = "Spawn"

					flight[f].route[1].alt = flight[f].loadout.hCruise or 2000
					flight[f].route[1].speed = flight[f].loadout.vCruise or 200
				end


				--remove WPs ahead of spawn WP
				local flight_tgt_wp = target_wp													--local copy of the target waypoint number for this flight only
				if airstart ~= 0 then														--if the flight is an air start

					for w = airstart - 1, 1, -1 do												--iterate through all the WPs from airstart WP to first WP
						table.remove(flight[f].route, w)										--remove all WPs ahead of spwan WP
						flight_tgt_wp = flight_tgt_wp - 1										--adjust flight target_wp
					end
					flight[f].route[1].deltaETA = deltaETA
					flight[f].route[1].airstart = true
				end

				if flight[f].route[1].id == "Spawn" then

					-- Waypoints à supprimer (dans l'ordre décroissant)
					for idx = #flight[f].route, 1, -1 do
						local wp = flight[f].route[idx]
						if wp and (wp.id == "Departure" or wp.id == "Assemble") then
							table.remove(flight[f].route, idx)
							if idx <= flight_tgt_wp then
								flight_tgt_wp = flight_tgt_wp - 1
							end
						end
					end

					-- ***** route[1].etaSpawn porte déjà la bonne valeur : buffer air-spawn (5 min) déjà appliqué plus haut *****
					if flight[f].route[1].etaSpawn then
						flight[f].route[1].eta = flight[f].route[1].etaSpawn

						flight[f].route[1]["debug"] = (flight[f].route[1]["debug"] or "")..
							"\nAtoT_eta id == Spawn , WPT: 1"..
							"\nAtoT_eta suite_Spawn, new eta "..flight[f].route[1].eta
					end

					-- ***** recalcule EN REMONTANT depuis flight_tgt_wp (Target/Station, ancre TOT, jamais modifiée) *****
					if flight_tgt_wp then
						RecalcEtaBackwardFromAnchor(flight[f].route, flight_tgt_wp, 1, flight[f].loadout.vCruise or main_vCruise)
					end
				end

				if flight[f].task == "Escort" and ( mainFlight.task ~= "Transport" and mainFlight.task ~= "Nothing") and flight_tgt_wp > 1 then
					local removedAttack = false

					table.remove(flight[f].route, flight_tgt_wp)
					if flight[f].route[flight_tgt_wp - 1].id ~= "Spawn" then
						table.remove(flight[f].route, flight_tgt_wp - 1)
						removedAttack = true
					end

					local anchorIndex = removedAttack and (flight_tgt_wp - 2) or (flight_tgt_wp - 1)
					RecalcEtaFromAnchor(flight[f].route, anchorIndex, #flight[f].route, flight[f].loadout.vCruise or main_vCruise)

					if flight[f].player then
						camp.player.tgt_wp = camp.player.tgt_wp - 2
					elseif flight[f].client then
						camp.client[flight[f].IdClient].tgt_wp = camp.client[flight[f].IdClient].tgt_wp - 2
					end
				end

			end
		end
	end
end

for side, pack in pairs(ATO) do
    for p = 1, #pack do
        local subPack = pack[p]

        for role, flight in pairs(subPack) do
            for f = 1, #flight do

                local fl = flight[f]

                ----------------------------------------------------------------
                -- BLOC DE PROTECTION : si un élément manque, on saute ce flight
                ----------------------------------------------------------------
                repeat
                    if not fl then break end
                    if not fl.route or not fl.route[1] or not fl.route[#fl.route] then break end
                    if not fl.route[1].eta or not fl.route[#fl.route].eta then break end
                    if not fl.loadout or not fl.loadout.sortie_rate then break end
                    if not fl.name then break end
                    if not fl.number then break end

                    ----------------------------------------------------------------
                    -- CALCULS : ici tous les champs sont garantis non-nil
                    ----------------------------------------------------------------

					local downtime_hour

					if #fl.route <= 3 then
						--si vol de type Inter ou SAR, pas de plan de vol complet, on prend donc en compte que le sortie_rate
						local operating_hours = 86400   -- en secondes
						local time_to_next_mission_h = operating_hours / fl.loadout.sortie_rate / 3600
						local flightStartTime_hour = (CampTotalTimeH) + (fl.route[1].eta / 3600)
						downtime_hour = flightStartTime_hour + time_to_next_mission_h
					else
						-- 1) durée du vol en secondes
						local flight_duration_s = fl.route[#fl.route].eta - fl.route[1].eta
						if flight_duration_s < 0 then flight_duration_s = 0 end

						-- 2) durée allouée par sortie (selon sortie_rate)
						local sortie_time_s = 86400 / fl.loadout.sortie_rate

						-- 3) temps de remise en œuvre = temps alloué - vol réel
						local turnaround_time_s = sortie_time_s - flight_duration_s
						if turnaround_time_s < 0 then turnaround_time_s = 0 end
						-- print("AtoT type: "..tostring(fl.type).." name: "..tostring(fl.name).." sortie_rate: "..tostring(fl.loadout.sortie_rate).." turnaround_time_s_h: "..tostring(turnaround_time_s/3600))

						-- 4) temps de fin du vol en heures
						local flightEndTime_hour = (CampTotalTimeH) + (fl.route[#fl.route].eta / 3600)

						-- 5) downtime = fin du vol + remise en œuvre
						downtime_hour = flightEndTime_hour + (turnaround_time_s / 3600)
					end

                    ------------------------------------------------------------
                    -- Enregistrement de l'indisponibilité
                    ------------------------------------------------------------

                    for u = 1, fl.number do

						-- print("AtoT type: "..tostring(fl.type).." name: "..tostring(fl.name).." sortie_rate: "..tostring(fl.loadout.sortie_rate).." time_to_next_mission_h: "..tostring(downtime_hour))

                        if fl.task == "Refueling" or fl.task == "AWACS" then
                            local limit = CampTotalTimeH + (mission_ini.idle_time_min / 3600)
                            if downtime_hour < limit then
                                table.insert(AcftAvail[fl.name].unavailable, downtime_hour)
                            end
                        else
                            table.insert(AcftAvail[fl.name].unavailable, downtime_hour)
                        end
                    end

                until true  -- fin du simulateur de "continue"
            end
        end
    end
end


if Debug.debug then
	local camp_str = "AtoTiming = " .. TableSerialization(ATO, 0)						--make a string
	local campFile = io.open("Debug/ATO_3_AtoTiming.lua", "w") or error("Failed to open debug file")
	campFile:write(camp_str)															--save new data
	campFile:close()


	-- print("AtoT #TOT_TimeOccupation " ..tostring(#TOT_TimeOccupation))
	if #TOT_TimeOccupation == 0 then
		table.insert(TOT_TimeOccupation, timingQuarOccupation)
	else
		-- _affiche(TOT_TimeOccupation, "TOT_TimeOccupation")
		-- _affiche(timingQuarOccupation, "timingQuarOccupation")
		table.insert(TOT_TimeOccupation, timingQuarOccupation)
	end

	camp_str = "TOT_TimeOccupation = " .. TableSerialization(TOT_TimeOccupation, 0)
	campFile = io.open("Debug/TOT_TimeOccupation_AtoT.lua", "w") or error("Failed to open debug file")
	campFile:write(camp_str)
	campFile:close()

	local test_str = "AcftAvail = " .. TableSerialization(AcftAvail, 0)
	local testFile = io.open("Debug/Aircraft_availability_AtoT.lua", "w") or error("Failed to open debug file")
	testFile:write(test_str)
	testFile:close()

	local debugTmp = StringToTxt(table.concat(debugTxt_AtoT, "\n"))
	local debugTmpFile = io.open("Debug/Timing_ATO_TimingDebug.lua", "w") or error("Failed to open debug file")
	debugTmpFile:write(debugTmp)
	debugTmpFile:close()


end


