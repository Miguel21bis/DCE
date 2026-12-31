--To create the briefing for the next mission
--Initiated by MAIN_NextMission.lua
------------------------------------------------------------------------------------------------------- 
-- -- last modification: debug_k
-- if not versionDCE then versionDCE = {} end
-- versionDCE["DC_Briefing.lua"] = "1.25.161"
-- ------------------------------------------------------------------------------------------------------- 

-- if Debug.debug then
-- 	print("START DC_Briefing.lua "..versionDCE["DC_Briefing.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
-- end

local nbPasse = 0
local target_picture = {}

-- Anomalies de donnees : ecrites dans le journal (AddLog) pour retrouver la cause sans planter le briefing.
local function BriefLog(msg)
	if type(AddLog) == "function" then
		AddLog("DC_Briefing: " .. tostring(msg))
	else
		print("DC_Briefing: " .. tostring(msg))
	end
end

----- Mission Title -----
mission.sortie = camp.title .. " - " .. camp.mission

local function freqInRange(freq, range)
    if not range or not range.min or not range.max then
        return false
    end
    return freq >= range.min and freq <= range.max
end

local function freqInRanges(freq, ranges)
    if not ranges then
		 return false
    end

    if ranges.min and ranges.max then
		return freqInRange(freq, ranges)
    end

    for _, r in ipairs(ranges) do
		if freqInRange(freq, r) then
			return true
        end
    end

	return false
end

function FreqCapabilityNG(testFreq, planeType, radioN, info)

	local freq = tonumber(testFreq)
    if not freq then
		return false
    end

    local dbPlane = Db_Frequency[planeType]
    if not dbPlane then
		return false
    end

    ------------------------------------------------------------------
    -- CAS 2 : radioN PRÉSENT → panelRadio[radioN] uniquement
    ------------------------------------------------------------------
    if not dbPlane.radio then
		return false
    end

    local radio = dbPlane.radio[radioN]
    if not radio then
		return false
    end

   if radio.range then
		return freqInRanges(freq, radio.range)
    end

    return false
end

function FreqCapabilityNG2(testFreq, planeType, radioN, info)

    local freq = tonumber(testFreq)
    if not freq then
        return false
    end

    local dbPlane = Db_Frequency[planeType]
    if not dbPlane then
        return false
    end

    ------------------------------------------------------------------
    -- CAS 1 : radioN ABSENT → HumanRadio uniquement
    ------------------------------------------------------------------
    if not radioN then
        local hr = dbPlane.HumanRadio
        if not hr then
            return false
        end

        -- Cas prioritaire : rangeFrequency (le plus restrictif)
        if hr.rangeFrequency then
            return freqInRanges(freq, hr.rangeFrequency)
        end

        -- Cas standard : minFrequency / maxFrequency
        if hr.minFrequency and hr.maxFrequency then
            return freq >= hr.minFrequency and freq <= hr.maxFrequency
        end

        return false
    end

    ------------------------------------------------------------------
    -- CAS 2 : radioN PRÉSENT → panelRadio[radioN] uniquement
    ------------------------------------------------------------------
    if not dbPlane.panelRadio then
        return false
    end

    local radio = dbPlane.panelRadio[radioN]
    if not radio then
        return false
    end

    -- Cas : radio.range existe
    if radio.range then
        return freqInRanges(freq, radio.range)
    end

    return false
end


local function hasAnEmergencyFreq(radioPlane)

	local emergencyFreq = 0
	local emergencyPreset = 0

	for nRadio, values in pairs(radioPlane) do
		for key, value in pairs(values) do
			if key  == "emergencyFreq" then
				emergencyFreq = value

			elseif key  == "emergencyPreset" then
				emergencyPreset = value

			end
		end
	end

	return emergencyFreq, emergencyPreset

end


--=======================================================================
--   GESTION CENTRALISEE DES CANAUX RADIO   (anti-doublon + logs)
--=======================================================================
-- Avant : chaque bloc (ATC, EWR, Tanker, CAP...) refaisait a la main
-- "je regarde combien de canaux sont pris, j'insere, je vais chercher le
-- nom du canal". Aucun ne verifiait si la frequence etait deja posee, et
-- le bloc ATC inserait meme la frequence une fois par plage de la radio.
-- Tout passe maintenant par AddRadioChannel().
--
-- Mettre DCE_RADIO_DEBUG a true pour tracer chaque canal refuse.
DCE_RADIO_DEBUG = false

local function RadioLog(txt)
	if DCE_RADIO_DEBUG then
		print("DC_Briefing RADIO | " .. tostring(txt))
	end
end

-- radio[] est reconstruit par DCE_FindCommonRadioRanges() (UTIL_Functions).
-- Les entrees issues de panelRadio portent panelIndex ; repli sur radioN
-- pour rester compatible avec une version plus ancienne du fichier.
local function RadioPanelIndex(radioP, radioN)
	local r = radioP and radioP[radioN]
	if r and r.panelIndex then return r.panelIndex end
	return radioN
end

-- Nom du canal tel que l'affiche le cockpit (ex: "Channel 7").
local function RadioChannelName(planeType, radioP, radioN, channelPos)
	local db = Db_Frequency[planeType]
	local pIdx = RadioPanelIndex(radioP, radioN)
	if db and db.panelRadio and db.panelRadio[pIdx]
	   and db.panelRadio[pIdx].channels
	   and db.panelRadio[pIdx].channels[channelPos]
	   and db.panelRadio[pIdx].channels[channelPos].name then
		return db.panelRadio[pIdx].channels[channelPos].name
	end
	RadioLog("nom de canal introuvable, repli generique : " .. tostring(planeType)
		.. " radio " .. tostring(radioN) .. " (panelRadio " .. tostring(pIdx) .. ")"
		.. " canal " .. tostring(channelPos))
	return "Channel " .. tostring(channelPos)
end

-- Position d'une frequence deja presente dans la liste des canaux, ou nil.
local function FindChannelPos(channels, freqA)
	if not channels then return nil end
	for n = 1, #channels do
		if tonumber(channels[n]) == freqA then return n end
	end
	return nil
end

-- Copie d'une ligne du briefing. Les lignes sont plates (name, call, freq, radio : que des textes),
-- une copie simple suffit et evite le DeepCopy complet (plus lent) appele pour chaque ligne et chaque radio.
local function CopyEntry(entry)
	local copy = {}
	for k, v in pairs(entry) do copy[k] = v end
	return copy
end

-- Pose une frequence sur une radio et ajoute la ligne au briefing.
--   context   : texte libre, uniquement pour les logs de debug
--   retourne  : true si la ligne a ete ajoutee au briefing
--
-- Regles :
--   * radio a presets, frequence nouvelle  -> occupe le canal suivant
--   * radio a presets, frequence deja posee -> AUCUN nouveau canal, mais la
--     ligne est quand meme affichee en pointant le canal existant
--   * radio manuelle / sans preset -> ligne affichee, pas de canal
--   * radio pleine -> ligne refusee + log
local function AddRadioChannel(context, unit, radioP, radioN, freqA, entry, entriesRadio, planeType)

	local radio = radioP and radioP[radioN]
	if not radio then
		RadioLog(tostring(context) .. " : radio " .. tostring(radioN) .. " inconnue")
		return false
	end

	freqA = tonumber(freqA)
	if not freqA or freqA <= 0 then
		RadioLog(tostring(context) .. " : frequence invalide (" .. tostring(freqA) .. ")")
		return false
	end

	-- entriesRadio n'etait pre-dimensionne que jusqu'a 5 : un avion avec
	-- davantage de radios (waves HumanRadio ajoutees) plantait ici.
	if not entriesRadio[radioN] then entriesRadio[radioN] = {} end

	----------------------------------------------------------------
	-- radio sans preset (reglage manuel) : on affiche, sans canal
	----------------------------------------------------------------
	if radio.manual or not radio.nbCanal or radio.nbCanal == 0 then
		table.insert(entriesRadio[radioN], CopyEntry(entry))
		return true
	end

	----------------------------------------------------------------
	-- radio a presets
	----------------------------------------------------------------
	if not (unit["Radio"] and unit["Radio"][radioN] and unit["Radio"][radioN]["channels"]) then
		RadioLog(tostring(context) .. " : pas de table Radio pour la radio " .. tostring(radioN)
			.. " (" .. tostring(radio.name) .. ")")
		return false
	end

	local channels = unit["Radio"][radioN]["channels"]

	-- deja posee ? on reutilise le canal existant au lieu d'en gaspiller un
	local channelPos = FindChannelPos(channels, freqA)
	if channelPos then
		entry["radio"] = RadioChannelName(planeType, radioP, radioN, channelPos)
		table.insert(entriesRadio[radioN], CopyEntry(entry))
		RadioLog(tostring(context) .. " : " .. tostring(freqA) .. " deja sur "
			.. tostring(radio.name) .. " canal " .. tostring(channelPos) .. ", pas de nouveau canal")
		return true
	end

	-- plus de canal libre
	if #channels >= radio.nbCanal then
		RadioLog(tostring(context) .. " : " .. tostring(radio.name) .. " pleine ("
			.. tostring(radio.nbCanal) .. " canaux), " .. tostring(freqA) .. " non attribuee")
		return false
	end

	table.insert(channels, freqA)
	entry["radio"] = RadioChannelName(planeType, radioP, radioN, #channels)
	table.insert(entriesRadio[radioN], CopyEntry(entry))
	return true
end

--=======================================================================

-- Choisit UNE SEULE frequence parmi plusieurs bandes proposees pour un meme
-- point de contact (ATC, Divert...), au lieu de toutes les afficher.
-- freqOrTable : soit une frequence unique, soit une table de frequences
--               representant la meme station sur differentes bandes
--               (ex: ATC_frequency = {"4.725","40.350","120.200","251.900"}).
-- Priorite de bande : wavePriority[side][plane|helicopter] (FUNC_Radio.lua) :
--   UHF>VHF>FM>HF pour blue, VHF en tete pour red, FM>VHF>UHF>HF pour un helico.
-- Si la bande prioritaire n'est recevable par AUCUNE radio de l'avion, on
-- retombe sur la bande suivante ("si indispo, VHF etc...").
local function PickBestBandFreq(freqOrTable, planeType, radioP, side)

	local function isReceivable(f)
		for radioN = 1, #radioP do
			if FreqCapabilityNG(f, planeType, radioN) then
				return true
			end
		end
		return false
	end

	-- cas simple : une seule frequence, pas de choix de bande a faire
	if type(freqOrTable) ~= "table" then
		local f = tonumber(freqOrTable)
		if f and f > 0 and isReceivable(f) then return f end
		return nil
	end

	local category = (IsHelicopter and IsHelicopter[planeType]) and "helicopter" or "plane"
	local order = WavePriority and side and WavePriority[side] and WavePriority[side][category]

	if order then
		for _, wave in ipairs(order) do
			for _, raw in ipairs(freqOrTable) do
				local f = tonumber(raw)
				if f and f > 0 and BandOfFrequency(f) == wave and isReceivable(f) then
					return f
				end
			end
		end
	end

	-- repli : priorite indisponible (side/planeType inconnu) ou aucune bande
	-- prioritaire recevable -- on garde la premiere frequence recevable du
	-- tableau d'origine plutot que de ne rien afficher du tout.
	for _, raw in ipairs(freqOrTable) do
		local f = tonumber(raw)
		if f and f > 0 and isReceivable(f) then return f end
	end

	return nil
end

-- Aligne des colonnes de texte. Meme sortie qu'avant, mais construite dans un tampon (table.concat)
-- et avec string.rep pour les espaces : l'ancienne version recollait "txt .. ' '" un espace a la fois,
-- ce qui recopiait tout le texte deja construit a chaque espace (temps qui explose sur les longues listes).
local function writeWordsNicelyTidy(entries)
	local buf, nb = {}, 0
	local count = #entries

	--determine maximum string length for each entry
	for e = 1, count do
		local ent = entries[e]
		local width = string.len(ent.header) + 1												--largeur mini : l'en-tete + 1
		local values = ent.values
		for n = 1, #values do
			local l = string.len(tostring(values[n])) + 1
			if l > width then width = l end														--la plus longue valeur
		end
		ent.str_length = width
	end

	--build the list header
	for e = 1, count do
		local ent = entries[e]
		if ent.header then
			nb = nb + 1 buf[nb] = ent.header
			if e < count then																	--pas d'espaces apres la derniere colonne
				nb = nb + 1 buf[nb] = string.rep(" ", ent.str_length - string.len(ent.header))
			end
		end
	end
	nb = nb + 1 buf[nb] = "\n"

	--build the list
	for n = 1, #entries[1].values do
		for e = 1, count do
			local ent = entries[e]
			local txt = tostring(ent.values[n])
			nb = nb + 1 buf[nb] = txt
			if e < count then
				nb = nb + 1 buf[nb] = string.rep(" ", ent.str_length - string.len(txt))
			end
		end
		nb = nb + 1 buf[nb] = "\n"
	end

	return table.concat(buf)
end

--Order of Battle
do
	local s =  FormatDate(camp.date.day, camp.date.month, camp.date.year) .. ", " .. FormatTime(camp.time, "hh:mm") .. ":\n\n"		--add date and time header

	if AirLiftObjectif and next(AirLiftObjectif) ~= nil then
		s = s .. "AirLift:\n\n"
		for place, airTxt in pairs(AirLiftObjectif) do
			s = s ..airTxt.. "\n"
		end
		s = s .. " \n\n"
	end


	s = s.."Order of Battle:\n\n"																--make lists of the air order of battle for all sides

	--air units****************************************************************************
	for sideName, oobTbl in pairs(oob_air) do															--iterate through sides in oob_air

		if sideName == "blue" then
			s = s .. "\nBlue Air Units:\n"															--side header
		elseif sideName == "red" then
			s = s .. "\nRed Air Units:\n"															--side header
		elseif sideName == "neutral" then
		end

		 -- Crée une copie triée des unités
		local sorted_units = {}
		for _, unit in pairs(oobTbl) do
			table.insert(sorted_units, unit)
		end
		table.sort(sorted_units, function(a, b)
			return tostring(a.name) < tostring(b.name)
		end)

		--define list entries
		local entries = {
			[1] = {
				header = "Unit",
				values = {},
			},
			[2] = {
				header = "Type",
				values = {},
			},
			[3] = {
				header = "Base",
				values = {},
			},
			[4] = {
				header = "Lst",
				values = {},
			},
			[5] = {
				header = "Dm",
				values = {},
			},
			[6] = {
				header = "Rdy",
				values = {},
			},
		}

		--add list values
		for _, unit in ipairs(sorted_units) do															--iterate through units
			if unit.inactive ~= true then															--unit is active
				table.insert(entries[1].values, unit.name)											--unit name
				table.insert(entries[2].values, AliasTypeName(unit.type))							--unit type
				table.insert(entries[3].values, AliasBaseName(unit.base))											--unit base
				table.insert(entries[4].values, unit.roster.lost)									--unit lost aircraft
				table.insert(entries[5].values, unit.roster.damaged)								--unit damaged aircraft
				table.insert(entries[6].values, unit.roster.ready)									--unit ready aircraft
			end
		end

		-- Détermine la largeur max de chaque colonne
		for e = 1, #entries do
			entries[e].str_length = string.len(entries[e].header)
			for n = 1, #entries[e].values do
				local l = string.len(tostring(entries[e].values[n]))
				if l > entries[e].str_length then
					entries[e].str_length = l
				end
			end
		end

		-- Prépare le format string pour chaque colonne
		local formatStr = ""
		for e = 1, #entries do
			formatStr = formatStr .. "%-" .. (entries[e].str_length + 2) .. "s"
		end
		formatStr = formatStr .. "\n"

		-- Affiche l'entête
		local headers = {}
		for e = 1, #entries do
			table.insert(headers, entries[e].header)
		end
		s = s .. string.format(formatStr, unpack(headers))

		-- Affiche les lignes
		for n = 1, #entries[1].values do
			local row = {}
			for e = 1, #entries do
				table.insert(row, tostring(entries[e].values[n]))
			end
			s = s .. string.format(formatStr, unpack(row))
		end

		s = s .. "\n\n"																		--make a new line after each side

	end

	--FIN air units****************************************************************************


	--ground targets
	for sideName, targetTbl in pairs(targetlist) do														--iterate through sides in targetlist
		if sideName == "blue" then																	--owner of the target is the opposite of targetlist side
			s = s .. "Red Ground Assets:\n"														--side header
		else
			s = s .. "Blue Ground Assets:\n"														--side header
		end

		-- local sort_table = {}																		--array to sort the targetlist
		-- for k,v in pairs(side) do
		-- 	table.insert(sort_table, k)																--insert key into sort table
		-- end
		-- table.sort(sort_table)																		--sort the table

		local entries = {
			[1] = {
				header = "Name",
				values = {},
			},
			[2] = {
				header = "(pourcent)",
				values = {},
			},
			[3] = {
				header = "Position",
				values = {},
			},
		}

		for targetN, target in ipairs(targetTbl) do															--iterate through sort table
			if target.inactive ~= true then														--target is active
				if target.alive and target.type ~= "Ejected Pilot" then																--target is a ground target
					if target.hidden == nil or target.hidden == false then						--target is not hidden
						-- s = s .. "- " .. target.titleName .. " (" .. math.ceil(target.alive) .. "%)"	--\n"		--add target name and alive percentage
						local entry =  "- " .. target.titleName 		--add target name and alive percentage

						table.insert(entries[1].values, entry)

						table.insert(entries[2].values, " (" .. math.ceil(target.alive) .. "%)")

						if target.expand then														--target elements should be displayed expanded
							if target.elements then												--target has elements
								local max_strl = 0
								for e = 1, #target.elements do										--iterate through elements
									local strl = string.len(target.elements[e].name)				--get elements name stringh lenght
									if strl > max_strl then
										max_strl = strl												--find longest string name
									end
								end
								for elementN, element in pairs(target.elements) do										--iterate through elements
									local space = max_strl - string.len(element.name) + 5
									s = s .. "   - " .. element.name					--list each element
									for m = 1, space do
										s = s .. " "												--add one space for every missing letter
									end
									if camp.ShipHealth and camp.ShipHealth[element.name] then		--ship has a health entry
										if camp.ShipHealth[element.name] == 0 then					--ship is sunk
											s = s .. "(sunk)"
										elseif camp.ShipHealth[element.name] < 33 then				--ship has less than 33% health
											s = s .. "(heavy damage)"
										elseif camp.ShipHealth[element.name] < 66 then				--ship has less than 66% health
											s = s .. "(moderate damage)"
										elseif camp.ShipHealth[element.name] < 100 then				--ship has less than 100% health
											s = s .. "(light damage)"
										end
									end
									s = s .. "\n"
								end
							end
						end
						if target.lat and target.lon then
							local dms_string = " " ..Format_dms(target.lat, target.lon, 4)
							table.insert(entries[3].values, dms_string)
						else
							table.insert(entries[3].values, "")			--garde les 3 colonnes alignees ligne par ligne
						end
						-- s = s .. "\n"
					end
				end
			end
		end


		local txt = writeWordsNicelyTidy(entries)

		s = s .. txt .. "\n"

		s = s .. "\n\n"																			--make a new line after each side
	end

	if camp.pendingBriefing then
		Briefing_text = camp.pendingBriefing .. Briefing_text																--briefing text to be added this mission instance
		camp.pendingBriefing = nil																		--reset pending briefing text
	end

	mission.descriptionText = Briefing_text

	mission.descriptionText = mission.descriptionText .. "\n" .. s

end


-- Horaires et altitude de la piste d'un vol de soutien (ravitailleur, AWACS).
-- On lit les 2 waypoints "Station" de sa route : le 1er = arrivee sur piste, le 2e = depart de piste.
-- Retourne arrivee (s), depart (s), altitude (m) ; nil si absent.
local function StationWindow(route)
	local tIn, tOut, alt
	for _, wpt in ipairs(route or {}) do
		if wpt.id == "Station" then
			if not tIn then
				tIn = wpt.eta
				alt = wpt.alt
			elseif not tOut then
				tOut = wpt.eta
			end
		end
	end
	return tIn, tOut, alt
end

-- "1215-1300" (format militaire, sans les deux points : court, comme dans un brief de ravitailleur)
local function FormatStationWindow(tIn, tOut)
	if not tIn then return "" end
	local txt = (string.gsub(FormatTime(camp.time + tIn, "hh:mm"), ":", ""))
	if tOut then
		txt = txt .. "-" .. (string.gsub(FormatTime(camp.time + tOut, "hh:mm"), ":", ""))
	end
	return txt
end

-- Un vol par piste (flight == 1), classees de la plus haute a la plus basse (puis par indicatif).
local function SortedPatternHeads(list)
	local heads = {}
	for _, v in ipairs(list) do
		if v.flight == 1 then heads[#heads + 1] = v end
	end
	table.sort(heads, function(a, b)
		local altA, altB = a.alt or 0, b.alt or 0
		if altA ~= altB then return altA > altB end
		return tostring(a.callsign) < tostring(b.callsign)
	end)
	return heads
end

-- Tous les vols d'une meme piste (meme frequence), tries par heure d'arrivee :
-- "Shell771 (1215-1300) - Shell761 (1250-1335)"
local function PatternCallsigns(list, freqA)
	local members = {}
	for _, v in ipairs(list) do
		if (tonumber(v.freq) or 0) == freqA then members[#members + 1] = v end
	end
	table.sort(members, function(a, b)
		local tA, tB = a.timeIn or 0, b.timeIn or 0
		if tA ~= tB then return tA < tB end
		return tostring(a.callsign) < tostring(b.callsign)
	end)
	local parts = {}
	for _, v in ipairs(members) do
		local window = FormatStationWindow(v.timeIn, v.timeOut)
		if window ~= "" then
			parts[#parts + 1] = tostring(v.callsign) .. " (" .. window .. ")"
		else
			parts[#parts + 1] = tostring(v.callsign)
		end
	end
	return table.concat(parts, " - ")
end

-- Altitude de piste ultra courte, façon plan de vol OACI : FL240 (niveau de vol) ou A065 (altitude, centaines de pieds).
-- Avion du joueur en instruments métriques (russes) : 7300m. altM = altitude en mètres MSL ; nil -> "".
local function FormatTrackAlt(altM, planeType)
	altM = tonumber(altM)
	if not altM then return "" end
	local units = Data_divers and Data_divers[planeType] and Data_divers[planeType].instrumentUnits
	if units == "metric" or units == "russian" then
		return tostring(math.floor(altM / 100 + 0.5) * 100) .. "m"
	end
	local hundredsFt = math.floor(altM * 3.28084 / 100 + 0.5)		--centaines de pieds, arrondi à 100 ft
	if hundredsFt >= 180 then
		return string.format("FL%03d", hundredsFt)					--FL180 et au-dessus : niveau de vol
	end
	return string.format("A%03d", hundredsFt)						--en dessous : altitude (A065 = 6500 ft)
end

-- Heure de fin de piste du joueur (CAP, AWACS, Refueling) : le waypoint qui suit la cible.
-- Si ce waypoint n'existe pas (plan de vol plus court que prevu), on prend l'heure du waypoint cible et on le note.
local function StationEndTime(player)
	local wp = player.waypoints[player.tgt_wp + 1]
	if not wp or not wp.ETA then
		BriefLog("pas de waypoint apres la cible (tgt_wp=" .. tostring(player.tgt_wp) .. ", " .. tostring(#player.waypoints) .. " waypoints) : heure de fin = heure sur cible")
		wp = player.waypoints[player.tgt_wp]
	end
	return FormatTime(camp.time + wp.ETA, "hh:mm")
end

-- modification M11B. : Multiplayer
local briefing = {
				  ["blue"] = "",
					["red"] = "",
				  }

local briefPlaneTaskTarget = {}																			--evite la répétition des briefings surtout en MP

for sideName, packs in pairs(ATO) do																		--iterate through sides in ATO
	for p = 1, #packs do																					--iterate through packages in sides
		for _, flight in pairs(packs[p]) do															--iterate through roles in package (main, SEAD, escort)		
			for f = 1, #flight do

				local idName = flight[f].type..flight[f].task..flight[f].target_name
				local allowedBrief = false																--evite la répétition des briefings surtout en MP

				-- inheritedFrom 
				local planeType = flight[f].type
				-- if Data_divers and Data_divers[flight[f].type] and Data_divers[flight[f].type].inheritedFrom then
				-- 	planeType = Data_divers[flight[f].type].inheritedFrom
				-- end

				if PlayerFlight and (flight[f].player or flight[f].client) then

					if not briefPlaneTaskTarget[idName] then
						allowedBrief = true
					end

					briefPlaneTaskTarget[idName] = true													--evite la répétition des briefings surtout en MP

					local tempPlayer = {}

					--CLIENT************************************************
					if flight[f].client then

						-- print("DcBriefing client flight[f].IdClient : "..tostring(flight[f].IdClient))
						-- print("DcBriefing client flight[f].type : "..tostring(flight[f].type))

						--attention, ne pas enlever Deepcopy ici
						tempPlayer = DeepCopy(camp.client[flight[f].IdClient])

						tempPlayer.package = {
							[tempPlayer.pack_n] = DeepCopy(camp.client.package[tempPlayer.pack_n]),
						}

						local tagBreak
						--##parse mission table:
						for _, side in pairs(mission.coalition) do
							for _, country in pairs(side.country) do
								for category, groups in pairs(country) do
									if (category == "plane" or category == "helicopter" ) and type(groups) == "table" and groups["group"]  then	--and groups[1].units
										for _, group in pairs(groups["group"]) do

											if group.name == tempPlayer.groupName then

												--attention, ne PAS mettre Deepcopy ici, sinon les canaux de frequence ne pourront se mettre à jour
												tempPlayer["waypoints"] = group.route.points
												tempPlayer["group"] = group
												tagBreak = true
												break
											
											end
										end
									end
									if tagBreak then break end
								end
								if tagBreak then break end
							end
							if tagBreak then break end
						end


					--*** PLAYER ************************************************
					elseif flight[f].player then

						--attention, ne pas enlever Deepcopy ici
						tempPlayer = DeepCopy(camp.player)

						local tagBreak
						--##parse mission table:
						for _, side in pairs(mission.coalition) do
							for _, country in pairs(side.country) do
								for category, groups in pairs(country) do
									if (category == "plane" or category == "helicopter" ) and type(groups) == "table" and groups["group"] then	--and groups[1].units
										
										for _, group in pairs(groups["group"]) do

											if group.name == tempPlayer.groupName then

												--///////////////////////////////////////////////////////////////////////
												--ATTENTION, ne PAS mettre Deepcopy ici, sinon les canaux de frequence ne pourront se mettre à jour
												tempPlayer["waypoints"] = group.route.points
												tempPlayer["group"] = group
												tagBreak = true
												break

											end
										end
									end
									if tagBreak then break end
								end
								if tagBreak then break end
							end
							if tagBreak then break end
						end
					end

					local s =""

					--ajoute air tasking Order seulement pour les joueurs solo
					-- if Multi.NbGroup <= 1 then
					if nbPasse < 1 then
						--*****Air Tasking Order******--

						s = "Air Tasking Order:\n"

						--define list entries
						local entries = {
							{
								header = "Pack",
								values = {},
							},
							{
								header = "Sorties",
								values = {},
							},
							{
								header = "Type(main)",
								values = {},
							},
							{
								header = "Mission",
								values = {},
							},
							{
								header = "TOT",
								values = {},
							},
						}

						-- 1. Copier les packages dans une table temporaire
						local sorted_packs = {}
                        for packN, pack in pairs(ATO[tempPlayer.side]) do
                            pack.main[1].TOT = camp.time + pack.main[1].route[1].eta
							pack.main[1].init_packN = packN --store the original package number
							for wpN, wp in pairs(pack.main[1].route) do --iterate through waypoints of first main flight
								if wp.id == "Target" or wp.id == "Station" then --if wp is target or station
									pack.main[1].TOT = camp.time + wp.eta
								end
							end
                            table.insert(sorted_packs, pack)
                        end

                        -- 2. Trier selon le eta du premier waypoint du main
						table.sort(sorted_packs, function(a, b)
							local eta_a = a.main[1].TOT or 0
							local eta_b = b.main[1].TOT or 0
							return eta_a < eta_b
                        end)

						--sum together packages package sortie numbers
						local ATOList = {}
						for newSortN, pack in ipairs(sorted_packs) do --go through ATO on player side

							-- --package time on target
							-- local tot = FormatTime(camp.time + pack.main[1].route[1].eta, "hh:mm:ss")				--time on target (use first wapoint if no Target or Station WP is found below)
							-- for wp_n,wp in pairs(pack.main[1].route) do												--iterate through waypoints of first main flight
							-- 	if wp.id == "Target" or wp.id == "Station" then										--if wp is target or station
							-- 		tot = FormatTime(camp.time + wp.eta, "hh:mm:ss")								--make this the time on target			
							-- 	end
                            -- end

							--package time on target
							local tot = FormatTime(pack.main[1].TOT, "hh:mm") --time on target (use first wapoint if no Target or Station WP is found below)

							--package sortie number
							local sortie_n = 0																		--number of aircraft (sorties) in package
							for role, flights in pairs(pack) do														--iterate through roles in package
								
								-- for n, flight_ in ipairs(flights) do        --iterate through flights in role
								-- 	sortie_n = sortie_n + flight.number --count number of aircraft
                                -- end
								
								for n = 1, #flights do --iterate through flights in role
									sortie_n = sortie_n + flights[n].number --count number of aircraft
								end
							end

							if #ATOList == 0 then																	--ATOList is still empty
								ATOList[#ATOList + 1] = {
									target_name = pack.main[1].target_name,
									init_packN = pack.main[1].init_packN,
									sortie_n = sortie_n,
									tot = tot,
									type = AliasTypeName(pack.main[1].type),
								}
							else																					--ATOList has content
								for a = 1, #ATOList do																--go through ATOList to see if there is already a package entered with same target
									if pack.main[1].target_name == ATOList[a].target_name then						--find packages with same target to combine them 
										ATOList[a].sortie_n = ATOList[a].sortie_n + sortie_n
										break
									end
									if a == #ATOList then															--no package with same target was found in ATOList
										ATOList[#ATOList + 1] = {
											target_name = pack.main[1].target_name,
											init_packN = pack.main[1].init_packN,
											sortie_n = sortie_n,
											tot = tot,
											type = AliasTypeName(pack.main[1].type),
										}
									end
								end
							end
						end

						--add list values
						for newSortN, pack in pairs(ATOList) do														--iterate through packages
							-- table.insert(entries[1].values, pack_n)
							table.insert(entries[1].values, pack.init_packN)
							table.insert(entries[2].values, pack.sortie_n)											--number of sorties in package
							table.insert(entries[3].values, pack.type)
							table.insert(entries[4].values, pack.target_name)										--package target
							table.insert(entries[5].values, pack.tot)												--package time on target
						end

						--determine maximum string length for each entry
						for e = 1, #entries do																		--iterate through entries
							entries[e].str_length = string.len(entries[e].header) + 1									--store string length of header for this entry
							for n = 1, #entries[e].values do														--iterate through values of this entry
								local l = string.len(tostring(entries[e].values[n])) + 1 								--get string length of value of this entry
								if l > entries[e].str_length then													--if the string length is larger than the previous
									entries[e].str_length = l														--make it the new length (find the largest)
								end
							end
						end

						--build the list header
						for e = 1, #entries do																		--iterate through entries
							s = s .. entries[e].header																--add header
							if e < #entries then																	--if this is not the last header, add spaces to the next header	
								local space = entries[e].str_length + 0 - string.len(entries[e].header)				--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
								for m = 1, space * 1.0 do
									s = s .. " "																	--add 1.5 spaces for every missing letter
								end
							end
						end
						s = s .. "\n"

						--build the list		
						for n = 1, #entries[1].values do															--iterate through number of values (number of units)
							for e = 1, #entries do																	--iterate through entries
								s = s .. tostring(entries[e].values[n])														--add value to list
								if e < #entries then																--if this is not the last header, add spaces to the next header	
									local space = entries[e].str_length + 0 - string.len(tostring(entries[e].values[n]))	--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
									for m = 1, space * 1.0 do
										s = s .. " "																--add 1.5 spaces for every missing letter
									end
								end
							end
							s = s .. "\n"																			--make a new line after each unit
						end
						nbPasse = nbPasse + 1
					end
					--Assign briefing text to mission file
					mission.descriptionText = mission.descriptionText .. s

					if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end



					----- ******Task Briefing ******-----

					--recupere les units des instruments de l'avion
					local unitsUse = mission_ini.units

					if Data_divers and Data_divers[tempPlayer.type] then
						if Data_divers[tempPlayer.type].instrumentUnits then
							unitsUse = Data_divers[tempPlayer.type].instrumentUnits

						end
					end


					--Mission overview					
					local squad = tempPlayer.squadName
					local target_name = tempPlayer.target.titleName									--get the target of the player flight
					local player_task = tempPlayer.task											--get the task of the player flight
					local target = tempPlayer.target											--get target table
					local time_start = FormatTime(camp.time + tempPlayer.waypoints[1].ETA, "hh:mm")								--player spawn time
					local time_launch

					s = "\n\n\n\n".."\n"
					local sBrief = "_________________________________________ BRIEFING Part: _______________________________________\n"
					s = s..sBrief
					local sName = " "..AliasTypeName(flight[f].type).." "..squad.." "..player_task.." "
					local space = string.len(tostring(sBrief)) - string.len(tostring(sName))									--calculate number of spaces that need 
					for n = 1, (space / 2)-1  do
						s = s .. "_"
					end
					s = s..sName
					for n = 1, (space / 2)-1  do
						s = s .. "_"
					end
					s = s.."\n"
					s = s.."________________________________________________________________________________________________\n"
					s = s.."\n"

					if tempPlayer.target.picture  then
						if  type(tempPlayer.target.picture) == "table" and tempPlayer.target.picture[1]  ~= "" then
							if not target_picture[sideName] then target_picture[sideName] = {} end
							target_picture[sideName] = tempPlayer.target.picture						--get the target picture M05
						elseif  type(tempPlayer.target.picture) ~= "table" and tempPlayer.target.picture  ~= "" then
							if not target_picture[sideName] then target_picture[sideName] = {} end
							target_picture[sideName] = tempPlayer.target.picture						--get the target picture M05
						end
					end

					if tempPlayer.waypoints[2] then
						time_launch = FormatTime(camp.time + tempPlayer.waypoints[2].ETA , "hh:mm")								--player take off time
					end

					local time_target = FormatTime(camp.time + tempPlayer.waypoints[tempPlayer.tgt_wp].ETA, "hh:mm")					--player time on target

					--CAP
					if player_task == "CAP" then
						local time_station = StationEndTime(tempPlayer)			--player time to leave stations (for CAP, AWACS and Refueling)
						s = s .. "You are tasked to perform a Combat Air Patrol " .. target.text .. " from " .. time_target .. " to " .. time_station .. ". Engage all hostile aircraft threatening friendly forces in your CAP area.\n"

					--Intercept
					elseif player_task == "Intercept" then

						local airbase = tempPlayer.airbase

						if tempPlayer.tgt_pack then	 --ATO[tempPlayer.tgt_side][tempPlayer.tgt_pack]

							local tgt_heading = GetHeadingDegre(tempPlayer.waypoints[1], ATO[tempPlayer.tgt_side][tempPlayer.tgt_pack].main[1].route[1])
							local tgt_distance = GetDistance(tempPlayer.waypoints[1], ATO[tempPlayer.tgt_side][tempPlayer.tgt_pack].main[1].route[1])
							local tgt_n = 0
							for role, flightInter in pairs (ATO[tempPlayer.tgt_side][tempPlayer.tgt_pack]) do
								for n = 1, #flightInter do
									tgt_n = tgt_n + flightInter[n].number
								end
							end
							if tgt_n == 1 then
								s = s .. "You are assigned to ground alert intercept duty at " .. AliasBaseName(airbase) .. ". Early warning radar has detected " .. tgt_n .. " target inbound to your sector at " .. math.floor(tgt_heading) .. "°/" .. FormatDistance(tgt_distance, unitsUse) .. ". Launch imediately for interception.\n"
							else
								s = s .. "You are assigned to ground alert intercept duty at " .. AliasBaseName(airbase) .. ". Early warning radar has detected " .. tgt_n .. " targets inbound to your sector at " .. math.floor(tgt_heading) .. "°/" .. FormatDistance(tgt_distance, unitsUse) .. ". Launch imediately for interception.\n"
							end
					else
							s = s .. "You are assigned to ground alert intercept duty at " .. AliasBaseName(airbase) .. " Wait for the GCI to scramble you..."

					end
					--Fighter Sweep
					elseif player_task == "Fighter Sweep" then
						s = s .. "You are tasked to perform a Fighter Sweep " .. target.text .. ". Your Time On Target is " .. time_target .. ".\n"

					--Airbase Strike
					elseif player_task == "Strike" and target.class == "airbase" then
						s = s .. "You are tasked to strike " .. target.name .. " which hosts the " .. target.unit.name .. " equipped with " .. AliasTypeName(target.unit.type) .. ". Attack any parked aircraft on the airbase. Your Time On Target is " .. time_target .. "."
						if target.LaserCode then
							s = s .. " Target designation laser code " .. target.LaserCode .. "."
						end
						s = s .. "\n"

					--Strike
					elseif player_task == "Strike" then
						s = s .. "You are tasked to strike " .. target_name .. " with a Time On Target of " .. time_target .. "."
						if target.LaserCode then
							s = s .. " Target designation laser code " .. target.LaserCode .. "."
						end
						s = s .. "\n"

					--Anti-ship Strike
					elseif player_task == "Anti-ship Strike" then
						s = s .. "You are tasked to strike " .. target_name .. " with a Time On Target of " .. time_target .. "."
						if target.LaserCode then
							s = s .. " Target designation laser code " .. target.LaserCode .. "."
						end
						s = s .. "\n"

					--Escort
					elseif player_task == "Escort" then
						if target.class == "airbase" then
							s = s .. "Escort a strike mission against " .. AliasBaseName(target.name) .. ". Engage all hostile aircraft posing a threat to the strike package. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Strike" or target.task == "Anti-ship Strike" then
							s = s .. "Escort a strike mission against the " .. target_name .. ". Engage all hostile aircraft posing a threat to the strike package. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Reconnaissance" then
							s = s .. "Escort a recon mission " .. target.text .. ". Engage all hostile aircraft posing a threat to the recon element. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						end
						s = s .. "\n"

					--SEAD
					elseif player_task == "SEAD" then
						if target.class == "airbase" then
							s = s .. "Provide SEAD escort for a strike mission against " .. target.name .. ". Engage all hostile air defense systems posing a threat to the strike package. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Strike" or target.task == "Anti-ship Strike" then
							s = s .. "Provide SEAD escort for a strike mission against the " .. target_name .. ". Engage all hostile air defense systems posing a threat to the strike package. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Reconnaissance" then
							s = s .. "Provide SEAD escort for a recon mission " .. target.text .. ". Engage all hostile air defense systems posing a threat to the recon element. "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						end
						s = s .. "\n"

					--Escort Jammer
					elseif player_task == "Escort Jammer" then
						if target.class == "airbase" then
							s = s .. "Provide jammer escort for a strike mission against " .. target.name .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Strike" or target.task == "Anti-ship Strike" then
							s = s .. "Provide jammer escort for a strike mission against the " .. target_name .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Reconnaissance" then
							s = s .. "Provide jammer escort for a recon mission " .. target.text .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						end
						s = s .. "\n"

					--Flare Illumination
					elseif player_task == "Flare Illumination" then
						if target.class == "airbase" then
							s = s .. "Provide battlefield flare illumination for a strike mission against " .. target.name .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Strike" or target.task == "Anti-ship Strike" then
							s = s .. "Provide battlefield flare illumination for a strike mission against the " .. target_name .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Reconnaissance" then
							s = s .. "Provide battlefield flare illumination for a recon mission " .. target.text .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						end
						s = s .. "\n"

					--Laser Illumination
					elseif player_task == "Laser Illumination" then
						if target.class == "airbase" then
							s = s .. "Provide target laser designation for a strike mission against " .. target.name .. ". "
							s = s .. "Set your laser designator to code " .. target.LaserCode .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Strike" or target.task == "Anti-ship Strike" then
							s = s .. "Provide target laser designation for a strike mission against the " .. target_name .. ". "
							s = s .. "Set your laser designator to code " .. target.LaserCode .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						elseif target.task == "Reconnaissance" then
							s = s .. "Provide target laser designation for a recon mission " .. target.text .. ". "
							s = s .. "Set your laser designator to code " .. target.LaserCode .. ". "
							--s = s .. "Man your aircraft at " .. time_start .. " and prepare to launch at " .. time_launch .. ". Your Time on Target is " .. time_target .. ". Good Luck."
						end
						s = s .. "\n"

					--Reconnaissance
					elseif player_task == "Reconnaissance" then
						s = s .. "You are tasked to perform reconnaissance " .. target.text .. ". Your Time On Target is " .. time_target .. ".\n"

					--AWACS
					elseif player_task == "AWACS" then
						local time_station = StationEndTime(tempPlayer)		--player time to leave stations (for CAP, AWACS and Refueling)
						s = s .. "You are tasked to perform a AWACS patrol " .. target.text .. " from " .. time_target .. " to " .. time_station .. ".\n"

					--Refueling
					elseif player_task == "Refueling" then
						local time_station = StationEndTime(tempPlayer)		--player time to leave stations (for CAP, AWACS and Refueling)
						s = s .. "You are tasked to perform tanker support " .. target.text .. " from " .. time_target .. " to " .. time_station .. ". Provide fuel to friendly aircraft in your patrol area.\n"

					--Transport
					elseif player_task == "Transport" then
						s = s .. "Fly a transport mission from " .. AliasBaseName(target.base) .. " to " .. AliasBaseName(target.destination) .. ".\n"

					--Nothing/Ferry
					elseif player_task == "Nothing" then
						s = s .. "Ferry flight from " .. AliasBaseName(target.base) .. " to " .. AliasBaseName(target.destination) .. ".\n"
					--SAR
					elseif player_task == "SAR" then
						local airbase = tempPlayer.airbase
						s = s .. "You are assigned to ground alert SAR duty at " .. airbase ..  ".\n"
						.. "Your main mission is SAR for pilots shot down in friendly or enemy territory not too far from the border.\n"
						.. "You have artillery support up to 20 km beyond the border.\n"
						.. "You can view the list of pilots shot down during previous missions in the SAR menu with F10.\n"
					--CSAR
					elseif player_task == "CSAR" then
						s = s .. "You are tasked to Search and Rescue " .. target_name  ..  ".\n"

					end

					local precisionGPS = 4
					if camp.date.year >= 1999 then
						precisionGPS = 8
					end
					if (player_task == "Strike" or player_task == "Anti-ship Strike") then
						for targetN, targetPlayer in ipairs(targetlist[tempPlayer.side]) do
							
							local attributMaster = ""

							if targetPlayer.attributes then
								for attributN, attribut in pairs(targetPlayer.attributes) do
									if string.lower(attribut) == "soft" or string.lower(attribut) == "static" then
										-- precisionGPS = 4
										attributMaster = "soft"
									end
								end
							end

							if attributMaster == "" and targetPlayer.class and targetPlayer.class == "static" then

								-- precisionGPS = 4
								attributMaster = "soft"

							end

							if targetPlayer.titleName == target_name and targetPlayer.elements  then									--if the target is a scenery, vehicle or ship target
								s = s .. "\nTarget:\n" .. target_name .. " (" .. math.ceil(targetPlayer.alive) .. "%)"		--\n --Target name and percentage of alive sub-elements 

								if targetPlayer.lat and targetPlayer.lon then
									local dms_string = " " .. Format_dms(targetPlayer.lat, targetPlayer.lon, 4)
									s = s .. dms_string
								end

								s = s .. "\n"

								if #targetPlayer.elements < 10 or camp.date.year >= 1999 then
									for elementN, element in pairs(targetPlayer.elements) do						--list all target elements
										
										if element.type then
											local ename = element.type
											local i = string.find(ename, "#")													--position of # in string
											if i then
												ename = element.type
											end
											s = s .. "- " .. ename
											if element.dead == true then			--if the target element is destroyed
												s = s .. " (destroyed)\n"														--mark as destroyed and make new line
											else
												if element.lat and element.lon then --and attributMaster ~= "soft"  

													local dms_string =  " " ..Format_dms(element.lat, element.lon, precisionGPS)

													s = s ..dms_string

												end
												s = s .. "\n"
											end
										end
									end
								else
									local listType = {}															--list of types of target elements
									for elementN, element in pairs(targetPlayer.elements) do

										if element.type and not element.dead then

											local aliasType = AliasTypeName(element.type)

											if listType[aliasType] then
												listType[aliasType] = listType[aliasType] + 1
											else
												listType[aliasType] = 1
											end
										end
									end

									for type, nb in pairs(listType) do

										s = s .. "- " .. type .. "\t(" .. nb .. ")\n"

									end
									s = s .. "\n"
								end
							end
						end
					end
					-- modification M11B. : Multiplayer--briefing pour chaque camp 16 X briefing[sideName]
					if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end									--add mission overview string to briefing string



					--Package overview ********************************************************************
					s = "Package: "..p.."\n"																		--make a list of the details of all flights in the player package

					local entries = {																			--list entries that are making up the package overview
						[1] = {
							lookup = "task",																	--lookup in the ATO flight table
							header = "Task",																	--name which should be displayer in the list header
							str_length = 4,																		--string length of largest entry of this type (default the string length of the header)
						},
						[2] = {
							lookup = "number",
							header = "Num",
							str_length = 3,
						},
						[3] = {
							lookup = "type",
							header = "Type",
							str_length = 4,
						},
						[4] = {
							lookup = "base",
							header = "Base",
							str_length = 4,
						},
						[5] = {
							lookup = "callsign",
							header = "Callsign",
							str_length = 8,
						},
						[6] = {
							lookup = "player",
							header = "",
							str_length = 0,
						},
					}

					--collect the maximum string length of each entry in the list
					for role_name,role in pairs(tempPlayer.package[tempPlayer.pack_n]) do											--iterate through roles in the player package
						for flight_n,flight2 in pairs(role) do													--iterate through the flights in all roles
							for e = 1, #entries do																--iterate through all entries
								local value = flight2[entries[e].lookup]

								if entries[e].header == "Type" then
									value = AliasTypeName(flight2[entries[e].lookup])
								elseif entries[e].header == "Base" then
									value = AliasBaseName(flight2[entries[e].lookup])
								end

								local l = string.len(tostring(value)) + 3										--get the string length of the current entry for this flight
								if l > entries[e].str_length then												--if the string length is larger than the previous
									entries[e].str_length = l													--make it the new length (find the largest)
								end
							end
						end
					end

					--build the list header
					for e = 1, #entries do																		--iterate through all entries
						s = s .. entries[e].header																--add entry of this flight to list
						if e ~= #entries then																	--if this is not the last entry of the flight, add spaces to the next entry	
							space = entries[e].str_length + 0 - string.len(tostring(entries[e].header))	--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
							for n = 1, space * 1.0 do
								s = s .. " "																	--add 1.5 spaces for every missing letter
							end
						end
					end
					s = s .. "\n"

					--build the overview list with the entries of all flights
					for role_name,role in pairs(tempPlayer.package[tempPlayer.pack_n]) do											--iterate through roles in the player package	
						for flight_n,flight2 in pairs(role) do													--iterate through flights in all roles
							for e = 1, #entries do																--iterate through all entries
								if type(flight2[entries[e].lookup]) == "string" or type(flight2[entries[e].lookup]) == "number" then	--entry is a string or number

									local value = flight2[entries[e].lookup]

									if entries[e].header == "Type" then
										value = AliasTypeName(flight2[entries[e].lookup])
									elseif entries[e].header == "Base" then
										value = AliasBaseName(flight2[entries[e].lookup])
									end

									s = s .. value																--add entry of this flight to list
									if e ~= #entries then																			--if this is not the last entry of the flight, add spaces to the next entry	
										space = entries[e].str_length + 0 - string.len(tostring(value))	--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
										for n = 1, space * 1.0 do
											s = s .. " "														--add 1.5 spaces for every missing letter
										end
									end
								elseif flight2[entries[e].lookup] then											--entry is true (player marking)
									local client = ""
									if flight[f].player then client = "player" end
									if flight[f].client then client = "client" end
									s = s .. "("..client..")"															--add player flight marking
								end
							end
							s = s .. "\n"																		--make a new line after each flight
						end
					end

					if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end													--add package overview string to briefing string

					--Flight overview*********************************************************************

					-- s = "Flight:\n"																		--make a list of the details of all flights in the player package
					-- s = s.."Role 	CallSign    Designated aircraft number \n"

					-- for role_name, role in pairs(tempPlayer.package[tempPlayer.pack_n]) do												--iterate through roles in the player package	
					-- 	for flight_n, _flight in pairs(role) do													--iterate through flights in all roles
					-- 		if _flight.units then
					-- 			for u=1 , #_flight.units do
					-- 				if type(_flight.units[u].callsign) == "table" then
					-- 					s = s.."       ".. tostring(role_name).."       ".. tostring(_flight.units[u].callsign.name).."       "..tostring(_flight.units[u].onboard_num).. "\n"
					-- 				else
					-- 					s = s.."       ".. tostring(role_name).."       ".. tostring(_flight.units[u].callsign) .."       "..tostring(_flight.units[u].onboard_num).. "\n"
					-- 				end
					-- 			end
					-- 		end
					-- 	end
					-- end
					-- if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end

					-- Collecte des données
					local rows = {}
					local headers = {"Role", "CallSign", "Designated aircraft number"}
					local colWidths = {#headers[1], #headers[2], #headers[3]}

					for role_name, role in pairs(tempPlayer.package[tempPlayer.pack_n]) do
						for _, _flight in pairs(role) do
							if _flight.units then
								for u = 1, #_flight.units do
									local callsign = _flight.units[u].callsign
									if type(callsign) == "table" then callsign = callsign.name end
									local row = {tostring(role_name), tostring(callsign), tostring(_flight.units[u].onboard_num)}
									-- Mise à jour des largeurs max
									for i = 1, 3 do
										if #row[i] > colWidths[i] then colWidths[i] = #row[i] end
									end
									table.insert(rows, row)
								end
							end
						end
					end

					-- Construction du format string
					local fmt = string.format("%%-%ds  %%-%ds  %%-%ds\n", colWidths[1], colWidths[2], colWidths[3])

					-- Construction du texte final
					s = "Flight:\n"
					s = s .. string.format(fmt, unpack(headers))
					for _, row in ipairs(rows) do
						s = s .. string.format(fmt, unpack(row))
					end

					if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n" s = "" end

					--Flight overview*********************************************************************
					--*********END****************


					-- modification M27 	movedBullseye
					if Brief[sideName] then
						if Brief[sideName].bullseye then
							s = "Bullseye:\n"
							s = s.." bullseye Name " .. AliasBaseName(Brief[sideName].bullseye.name)
							if Brief[sideName]["bullseye"].lat then
								s = s.." " .. Format_dms(Brief[sideName]["bullseye"].lat ,Brief[sideName]["bullseye"].lon ,4)  .." \n"
							end
							s = s.." \n"
							if allowedBrief then  briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end
						else
							print("\r\n ***ATTENTION***.")
							print("You need to add the bulleyes parameters to your map, in the conf_mod, in the “movedBullseye” table.") os.execute 'pause'
						end
					end

					if player_task ~= "Intercept" and  player_task ~= "SAR" then
						--Navigation overview
						s = "Flightplan:\n"																	--make a list with details of the player waypoints

						entries = {																			--list entries that are making up the navigaion overview
							[1] = {
								lookup = "number",																	--lookup in the player.waypoints table
								header = "WP",																		--name which should be displayer in the list header
								str_length = 2,																		--string length of largest entry of this type (default the string length of the header)
							},
							[2] = {
								lookup = "briefing_name",
								header = "Descr",
								str_length = 5,
							},
							[3] = {
								lookup = "alt",
								header = "Altitude",
								str_length = 8,
							},
							[4] = {
								lookup = "speed",
								header = "Speed",
								str_length = 5,
							},
							[5] = {
								lookup = "ETA",																		-- M58 flight plan, heading, Dist, ETE
								header = "ETA",
								str_length = 3,
							},
							[6] = {
								lookup = "name",
								header = "    Cap   /   Dist   /   ETE  ",
								str_length = 28,
							},
						}

						--collect the maximum string length of each entry in the list	
						for w = 1, #tempPlayer.waypoints do														--iterate through the waypoints
							for e = 1, #entries do																	--iterate through all entries
								local entry																			--lookup of entry e of WP w
								if entries[e].lookup == "number" then
									entry = w - 1																	--waypoint number, starts with 0
								elseif entries[e].lookup == "ETA" then
									entry = FormatTime(camp.time + tempPlayer.waypoints[w][entries[e].lookup], "hh:mm:ss")	--format the time in the hh:mm:ss format
								elseif entries[e].lookup == "alt" then
									entry = FormatAlt(tempPlayer.waypoints[w][entries[e].lookup], unitsUse)					--format altitude in meters or feet
								elseif entries[e].lookup == "speed" then
									entry = FormatSpeed(tempPlayer.waypoints[w][entries[e].lookup], unitsUse)				--format speed in kph or kts
								else
									entry = tempPlayer.waypoints[w][entries[e].lookup]								--no special formating
								end
								local l = string.len(tostring(entry)) + 3 												--get the string length
								if l > entries[e].str_length then													--if the string length is larger than the previous
									entries[e].str_length = l														--make it the new length (find the largest)
								end
							end
						end

						--build the list header
						for e = 1, #entries do																		--iterate through all entries
							s = s .. entries[e].header																--add entry of this waypoint to list
							if e ~= #entries then																	--if this is not the last entry of the waypoints, add spaces to the next entry	
								space = entries[e].str_length + 0 - string.len(tostring(entries[e].header))	--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
								for n = 1, space * 1.0 do
									s = s .. " "																	--add 1.5 spaces for every missing letter
								end
							end
						end
						s = s .. "\n"

						--build the overview list with the entries of all waypoints
						local WP_num = 0																			--waypoint number, starts with 0
						for w = 1, #tempPlayer.waypoints do														--iterate through all waypoints

							if tempPlayer.waypoints[w].briefing_name ~= "Taxi" then								--do not list taxi waypoint in overview
								for e = 1, #entries do																--iterate through all entries
									local entry
									if entries[e].lookup == "number" then
										entry = WP_num
										WP_num = WP_num + 1
									elseif entries[e].lookup == "ETA" then
										local modifiefDepartureETA = 0
										if tempPlayer.waypoints[w].briefing_name == "Departure" then
											modifiefDepartureETA = tempPlayer.waypoints[w].ETA + mission_ini.startup_time_player
										end

										-- entry = FormatTime(camp.time + tempPlayer.waypoints[w][entries[e].lookup], "hh:mm:ss")	--format the time in the hh:mm:ss format
										entry = FormatTime(camp.time + tempPlayer.waypoints[w][entries[e].lookup] + modifiefDepartureETA, "hh:mm")	--format the time in the hh:mm:ss format
									elseif entries[e].lookup == "alt" then
										entry = FormatAlt(tempPlayer.waypoints[w][entries[e].lookup], unitsUse)				--format altitude in meters or feet
									elseif entries[e].lookup == "speed" then
										entry = FormatSpeed(tempPlayer.waypoints[w][entries[e].lookup], unitsUse)			--format speed in kph or kts
									else
										entry = tempPlayer.waypoints[w][entries[e].lookup]							--no special formating
									end
									s = s .. tostring(entry)
									if e ~= #entries then															--if this is not the last entry of the waypoint, add spaces to the next entry	
										space = entries[e].str_length + 0 - string.len(tostring(entry))		--calculate number of spaces that need to be added for alignement (string length of largest entry of same type + 3 - length of current entry = number of spaces)
										for n = 1, space * 1.0 do
											s = s .. " "															--add 1.5 spaces for every missing letter
										end
									end
								end
								s = s .. "\n"																		--make a new line after each waypoint
							end
						end
						-- M58 flight plan, heading, Dist, ETE
						if tempPlayer.waypoints[#tempPlayer.waypoints].briefing_name == "Land" and tempPlayer.waypoints[#tempPlayer.waypoints]["TotFlightDist"]then
							s = s.. "\n"
							s = s .. "                                                           TOTAL   "..tempPlayer.waypoints[#tempPlayer.waypoints]["TotFlightDist"] .." / "..tempPlayer.waypoints[#tempPlayer.waypoints]["TotFlightTime"] .. "\n"

						end
					end

					if allowedBrief then briefing[sideName] = briefing[sideName] .. s .. "\n\n"	s="" end													--add navigation overview string to briefing string


					local refuelable = true
					--flight[f].helicopter
					for side_name,side in pairs(oob_air) do
						for n,unit in pairs(side) do
							if unit.name == tempPlayer.unitname and (unit.helicopter or unit.refuelable == false)  then
								refuelable = false
							end
						end
					end

					--Radio navigation

					s = "Radio Navigation:\n"
					s = s .."Base: ".. AliasBaseName(tempPlayer.airbase)
					--homebase TACAN
					if db_airbases[tempPlayer.airbase].TACAN then
						s = s .. " TACAN: " .. db_airbases[tempPlayer.airbase].TACAN
					end
					if db_airbases[tempPlayer.airbase].tacan then
						s = s .. " TACAN: " .. db_airbases[tempPlayer.airbase].tacan
					end
					if db_airbases[tempPlayer.airbase].VOR then										--M33.d02
						s = s .. " VOR: " .. db_airbases[tempPlayer.airbase].VOR
					end
					if db_airbases[tempPlayer.airbase].NDB then
						s = s .. " NDB: " .. db_airbases[tempPlayer.airbase].NDB
					end
					if db_airbases[tempPlayer.airbase].ILS then
						s = s .. " ILS: " .. db_airbases[tempPlayer.airbase].ILS
					end
					--carrier ICLS
					if db_airbases[tempPlayer.airbase].icls then
						s = s .. " ICLS: Channel " .. db_airbases[tempPlayer.airbase].icls
					end
					s = s .. "\n"

					--Divert BASE	M33.d				
					if TabDivert[tempPlayer.pack_n] then
						for Divert, _base in pairs(TabDivert[tempPlayer.pack_n]) do
							if Divert ~= tempPlayer.unitname then
								s = s .."Divert: ".. AliasBaseName(_base)
								--Divert TACAN
								if db_airbases[_base].TACAN then
									s = s .. " TACAN: " .. db_airbases[_base].TACAN
								end
								--Divert TACAN
								if db_airbases[_base].tacan then
									s = s .. " TACAN: " .. db_airbases[_base].tacan
								end
								--Divert VOR
								if db_airbases[_base].VOR then
									s = s .. " VOR: " .. db_airbases[_base].VOR
								end
								--Divert NDB
								if db_airbases[_base].NDB then
									s = s.. " NDB: " .. db_airbases[_base].NDB
								end
								--Divert ILS
								if db_airbases[_base].ILS then
									s = s.. " ILS: " .. db_airbases[_base].ILS
								end
								--Divert ils
								if db_airbases[_base].ils then
									s = s.. " ILS: " .. db_airbases[_base].ils
								end
								--Divert icls
								if db_airbases[_base].icls then
									s = s.. " ICLS: Channel " .. db_airbases[_base].icls
								end
								s = s.. "\n"
							end
						end
					end

					--tanker TACAN
					local tanker_TACAN = {}
					if refuelable then
						for _,pack in pairs(ATO[tempPlayer.side]) do
							for _, roles in pairs(pack) do
								for _, role in pairs(roles) do
									if role and role.task == "Refueling" then
										if role.tacan then
											s = s .. "Tanker " .. role.callsign .. ", TACAN " .. role.tacan .. "Y "..tostring(role.target.text).."\n"
											tanker_TACAN[role.callsign] = role.tacan .. "Y"
										end
									end
								end
							end
						end
					end

					--ravitaillement en vol impose (ATO_AirRefuel.lua)
					local ownFlight = ATO[tempPlayer.side][tempPlayer.pack_n]
					ownFlight = ownFlight and ownFlight[tempPlayer.role] and ownFlight[tempPlayer.role][tempPlayer.flight]
					if ownFlight and ownFlight.airRefuel then
						for _, wp in ipairs(ownFlight.route) do
							if wp.id == "Refuel" then
								s = s .. "\nAIR REFUELING (mandatory): Refuel waypoint at " .. FormatTime(camp.time + wp.eta, "hh:mm") .. ".\n"
							end
						end
						local present = {}
						for _, name in ipairs(ownFlight.airRefuel.tankers or {}) do present[name] = true end
						local found = false
						for _, pack in pairs(ATO[tempPlayer.side]) do
							for _, roles in pairs(pack) do
								for _, role in pairs(roles) do
									if role.task == "Refueling" and present[role.groupName] then
										found = true
										s = s .. "Tanker " .. tostring(role.callsign) .. " (" .. tostring(role.type) .. "), " .. tostring(role.frequency) .. " MHz"
										if role.tacan then s = s .. ", TACAN " .. role.tacan .. "Y" end
										s = s .. "\n"
									end
								end
							end
						end
						if not found then s = s .. "Warning: no compatible tanker is planned on station at that time.\n" end
					end

					-- for copy_vN, copyValue in pairs(copy_tanker_freq) do
					-- 	if tonumber(copyValue.freq) == freqA  then
					-- 		-- call = call .. ""..copyValue.callsign.." ("..copyValue.time..")"
					-- 		call = call .. ""..copyValue.callsign
					-- 	end
					-- end

					if allowedBrief then briefing[sideName] = briefing[sideName] .. s ..  "\n\n" s="" end


					--Communication
					s = "Communication:\n"																		--overview of relevant comms frequencies
					local MC = 0

					for u = 1, #tempPlayer.group["units"] do
						if Db_Frequency[planeType] then
							for radioN=1, #Db_Frequency[planeType].radio do
								if Db_Frequency[planeType].radio[radioN].nbCanal > 0 then
									if not tempPlayer.group["units"][u]["Radio"] then tempPlayer.group["units"][u]["Radio"] = {} end

										tempPlayer.group["units"][u]["Radio"][radioN] = {
											["channels"] = {},
										}
									end
							end
						end
					end

					local frew_AWACS = {}
					local freq_AFAC = {}																				--table to store AWACS frequencies
					local frq_Tanker = {}																				--table to store tanker frequencies
					local freq_EWR = {}																					--table to store EWR frequencies
					local freq_EWR_temp = {}
					local freq_CAP = {}
					local freq_ATC_Divert = {}
					local freq_All = {}

					for packN, pack in pairs(ATO[tempPlayer.side]) do														--iterate through packages in player side
						for roleName, role in pairs(pack) do															--iterate through roles in package													--iterate through the flights in role
							if role[1] and role[1].task == "AWACS" then													--if first flight is AWACS
								for fr = 1 , #role do
									local timeIn, timeOut, trackAlt = StationWindow(role[fr].route)

									local tabElement = {
										['callsign'] = role[fr].callsign,
										['freq'] = role[fr].frequency,													--store callsign and frequency
										['type'] = AliasTypeName(role[fr].type),
										['timeIn'] = timeIn,															--arrivee sur piste (s)
										['timeOut'] = timeOut,															--depart de piste (s)
										['alt'] = trackAlt,																--altitude de la piste (m)
										['flight'] = fr,
									}
									table.insert(frew_AWACS, tabElement)
								end
							elseif role[1] and role[1].task == "Refueling" then											--if first flight is tanker

								if Data_divers[tempPlayer.type] and (Data_divers[tempPlayer.type].tanker_type or 0) > 0 then	--0 = pas d'AAR

									if Data_divers[role[1].type] and Data_divers[role[1].type].tanker_type and
										Data_divers[role[1].type].tanker_type == Data_divers[tempPlayer.type].tanker_type then

										for fr = 1 , #role do
											local timeIn, timeOut, trackAlt = StationWindow(role[fr].route)
											if not trackAlt and role[fr].target then trackAlt = role[fr].target.alt end

											local tabElement = {
												['callsign'] = role[fr].callsign,
												['freq'] = role[fr].frequency,											--store callsign and frequency
												['type'] = AliasTypeName(role[fr].type),
												['timeIn'] = timeIn,
												['timeOut'] = timeOut,
												['alt'] = trackAlt,
												['flight'] = fr,
												['text'] = role[fr].target.text,
											}
											table.insert(frq_Tanker, tabElement)
										end
									end
								end
							elseif role[1] and role[1].task == "AFAC" then											--if first flight is tanker
								for fr = 1 , #role do
									local time = ""
									local occurence = 0

									for w , wpt in ipairs(role[fr].route) do
										if wpt.id == "Station" and occurence == 0 then
											time = FormatTime(camp.time + wpt.eta, "hh:mm")
											occurence = occurence + 1
										elseif wpt.id == "Station" and occurence == 1 then
											time = time .. " "..FormatTime(camp.time + wpt.eta, "hh:mm")
											occurence = occurence + 1
										end
									end

									local tabElement = {
										['callsign'] = role[fr].callsign,
										['freq'] = role[fr].frequency,															--store callsign and frequency
										['type'] = AliasTypeName(role[fr].type),
										['time'] = time,
										['flight'] = fr,
										['LaserCode'] = role[1].target.LaserCode,
									}
									table.insert(freq_AFAC, tabElement)
								end

							elseif role[1] and role[1].task == "CAP" then												--if first flight is tanker
								freq_CAP[role[1].callsign] = role[1].frequency											--store callsign and frequency

							elseif role[1] and string.find(role[1].task,"Strike") and packN ~= tempPlayer.pack_n then								--and  string.find(role[1].task,"Strike")

								if not freq_All[role[1].callsign] then freq_All[role[1].callsign] = {} end

								if not freq_All[role[1].callsign].freq then freq_All[role[1].callsign].freq = role[1].frequency end
								if not freq_All[role[1].callsign].task then freq_All[role[1].callsign].task = role[1].task end
								if not freq_All[role[1].callsign].name then freq_All[role[1].callsign].name = "Pack "..packN.." "..AliasTypeName(role[1].type) end

							end
						end
					end

					--make EWR_freq table				
					local tempEWR = EWR_DB[tempPlayer.side]

					local comparePossible = true
					for z=1, #tempEWR do
						if type(tempEWR[z].callsign) ~= "number" then
							comparePossible = false
						end
					end

					if comparePossible then																				--sort by name, if name is a number
						table.sort(tempEWR, function(a,b) return a.callsign < b.callsign  end)
					end

					freq_EWR = {}
					for _, ewr in ipairs(tempEWR) do																	--iterate through EWR on player side
						if ewr.frequency and ewr.callsign then															--if EWR has a freqency and callsign
							freq_EWR_temp = {}
							freq_EWR_temp[ewr.callsign] = {}

							freq_EWR_temp[ewr.callsign]["freq"] = ewr.frequency												--store callsign and frequency
							freq_EWR_temp[ewr.callsign]["callsign"] = ewr.callsign

							freq_EWR[#freq_EWR+1] = freq_EWR_temp
						end
					end

					-- frequency[inheritedType].radio[1].nbCanal					
					--reprend sous une forme plus simple les butées des radios
					-- local _radio = {}
					local radioP = {}
					local u = 1
					local unit = tempPlayer.group["units"][u]

					if not Db_Frequency[planeType] then
						--structure alignee sur celle produite par DCE_FindCommonRadioRanges()
						--(l'ancien repli n'avait pas de .range : le bloc ATC plantait dessus)
						radioP[1] = {
							name    = "Radio VHF",
							nbCanal = 0,
							manual  = true,
							range   = { { min = 116, max = 149 } },
							VHF     = { min = 116, max = 149 },
							source  = "defaut",
						}
					else
						for i=1, #Db_Frequency[planeType].radio do
							radioP[i] = Db_Frequency[planeType].radio[i]
						end
					end

					local radioName = {}																								--creation table des noms de radio
					for radioN = 1, 10 do
						if  radioP[radioN] and  radioP[radioN].name then
							radioName[radioN] = radioP[radioN].name
						elseif  radioP[radioN] then
							radioName[radioN] = "Radio "..radioN
						end
					end

					--Divert BASE
					--make ATC_Divert_freq table
					if tempPlayer.divert then
						for divertName, base in pairs(tempPlayer.divert) do
							if divertName ~= tempPlayer.unitname then
								local landingPossible = false
								local divertLowerStr = string.lower(divertName)
								if string.find(divertLowerStr, "farp") or  string.find(divertLowerStr, "lha") then
									if IsHelicopter[planeType] or planeType == "AV8BNA" then
										landingPossible = true
									end
								else
									landingPossible = true
								end

								if landingPossible then
									for radioN=1, #radioP do
										if db_airbases[base].ATC_frequency and type(db_airbases[base].ATC_frequency)~= "table" then
											if FreqCapabilityNG(db_airbases[base].ATC_frequency, planeType, radioN, planeType.." Divert: ") then
												freq_ATC_Divert[divertName] = db_airbases[base].ATC_frequency
											end
										elseif db_airbases[base].ATC_frequency and type(db_airbases[base].ATC_frequency)== "table" then
											for n , freq in ipairs(db_airbases[base].ATC_frequency) do
												if FreqCapabilityNG(freq, planeType, radioN, planeType.."Divert: ") then
													freq_ATC_Divert[divertName] = freq
												end
											end
										end
									end
								end
							end
						end
					end

					--found soviet emergencyFreq
					local emergencyFreq, emergencyPreset = hasAnEmergencyFreq(radioP)


					--***************************************************************************				
					--******************** build list ********************
					--***************************************************************************	

					s = "Communication:\n"
					entries = {}
					local entry = {name = "", call = "", freq = "",radio = ""}
					-- local  u = 1

					local entriesRadio = {
						[1] = {},
						[2] = {},
						[3] = {},
						[4] = {},
						[5] = {},
					}

					--***************************************************************************
					--Flight_freq (UNIQUEMENT EN MP) **************************************************************
					if mission_ini.MP_PlaneRecovery and Multi.NbGroup >= 1 then
						for radioN = 1, #radioP do

							local freqA = tonumber(tempPlayer.group.DCE_FreqFlight)
							if not freqA then
								if radioN == 1 then BriefLog("pas de frequence Flight (DCE_FreqFlight) pour " .. tostring(tempPlayer.group.name)) end
								freqA = 0									--0 : refusee par FreqCapabilityNG, la ligne n'est pas ajoutee
							end
							entry = {name = "", call = "", freq = "",radio = ""}
							entry["name"] = "Flight: "
							entry["call"] = ""
							-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

							if freqA < 30 then
								-- HF : pas de padding
								entry["freq"] = string.format("%.3f", freqA) .. " MHz"
							else
								-- VHF/UHF : format fixe
								entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
							end

							if FreqCapabilityNG(freqA, planeType, radioN, flight[f].type) then

								AddRadioChannel("Flight", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)

							end
						end
					end
					--***************************************************************************
					--PACKAGE_freq **************************************************************

					for radioN = 1, #radioP do

						local freqA = tonumber(tempPlayer.group.frequency)
						if not freqA then
							if radioN == 1 then BriefLog("pas de frequence Package (group.frequency) pour " .. tostring(tempPlayer.group.name)) end
							freqA = 0										--0 : refusee par FreqCapabilityNG, la ligne n'est pas ajoutee
						end
						entry = {name = "", call = "", freq = "",radio = ""}
						entry["name"] = "Package: "
						entry["call"] = ""
						-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

						if freqA < 30 then
							-- HF : pas de padding
							entry["freq"] = string.format("%.3f", freqA) .. " MHz"
						else
							-- VHF/UHF : format fixe
							entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
						end

						if FreqCapabilityNG(freqA, planeType, radioN, flight[f].type) then

							-- local channelN = unit["Radio"] and unit["Radio"][radioN] and #unit["Radio"][radioN]["channels"] or 0
							AddRadioChannel("Package", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
						else
							-- print("Package B ERROR ")
							-- print("DcBriefing "..tostring(freqA).." ".. tostring(planeType).." "..tostring(radioN).." "..tostring(flight[f].type) )
							-- os.execute 'pause'
						end
					end


					--***************************************************************************
					--ATC_freq*******************************************************************
					-- CORRECTIF : le test de plage et l'insertion etaient imbriques.
					-- La boucle d'insertion "for radioN = 1, #radioP" tournait a
					-- l'interieur des boucles de test (radio n, plage rangeN), donc une
					-- frequence etait posee autant de fois qu'il existait de couples
					-- (radio, plage) capables de la recevoir -- sur CHAQUE radio.
					-- Exemple F-4E : 250.050 acceptee par l'ARC-159 (1 plage UHF) et par
					-- l'ARC-182 (plage UHF) = 2 couples = 2 canaux identiques par radio.
					-- Tant que radio.range etait une plage unique {min=,max=}, le test
					-- type(freqTest)=="table" echouait et le bloc ne posait rien du tout :
					-- c'est la normalisation des plages en tableau qui a reveille le bug.
					--
					-- On construit d'abord la liste dedupliquee des frequences ATC de la
					-- base joueur, puis on insere une seule fois par radio.
					-- entry = {name = "", call = "", freq = "",radio = ""}
					--ATC_frequency = {"4.725", "40.350", "120.200", "251.900" }
					-- local atc_PlayerFreq = db_airbases[tempPlayer.airbase].ATC_frequency
					-- local freqA = 0

					-- local atcFreqList = {}
					-- local atcSeen = {}

					-- local function CollectAtcFreq(f)
					-- 	local n = tonumber(f)
					-- 	if n and n > 0 and not atcSeen[n] then
					-- 		atcSeen[n] = true
					-- 		atcFreqList[#atcFreqList + 1] = n
					-- 	end
					-- end

					-- if type(atc_PlayerFreq) == "table" then
					-- 	--ordre d'origine conserve (du dernier au premier)
					-- 	for i = #atc_PlayerFreq, 1, -1 do
					-- 		CollectAtcFreq(atc_PlayerFreq[i])
					-- 	end
					-- else
					-- 	CollectAtcFreq(atc_PlayerFreq)
					-- end

					-- if #atcFreqList == 0 then
					-- 	RadioLog("ATC base joueur " .. tostring(tempPlayer.airbase) .. " : aucune frequence exploitable")
					-- end

					-- for _, atcFreq in ipairs(atcFreqList) do
					-- 	for radioN = 1, #radioP do
					-- 		if FreqCapabilityNG(atcFreq, planeType, radioN, planeType .. " ATC") then
					-- 			entry = {name = "", call = "", freq = "",radio = ""}
					-- 			entry["name"] = "ATC: "
					-- 			entry["call"] = AliasBaseName(tempPlayer.airbase)

					-- 			if atcFreq < 30 then
					-- 				-- HF : pas de padding
					-- 				entry["freq"] = string.format("%.3f", atcFreq) .. " MHz"
					-- 			else
					-- 				-- VHF/UHF : format fixe
					-- 				entry["freq"] = string.format("%07.3f", atcFreq) .. " MHz"
					-- 			end

					-- 			AddRadioChannel("ATC base joueur", unit, radioP, radioN, atcFreq, entry, entriesRadio, planeType)
					-- 		end
					-- 	end
					-- end

					--freqA reste renseignee pour le code aval qui la relisait
					-- freqA = atcFreqList[1] or 0
					--***************************************************************************
					--ATC_freq*******************************************************************
					-- CORRECTIF : quand la base ATC publie plusieurs frequences pour des bandes
					-- differentes (HF/LVHF/VHF/UHF, ex: ATC_frequency =
					-- {"4.725","40.350","120.200","251.900"}), on ne garde plus toutes les
					-- bandes -- ca affichait "ATC: Lar" plusieurs fois sur une meme radio
					-- multi-bande (ARC-182). On ne garde desormais qu'UNE seule bande, choisie
					-- par priorite via PickBestBandFreq() / wavePriority[sideName], puis
					-- dupliquee sur toutes les radios compatibles (comme avant).
					entry = {name = "", call = "", freq = "",radio = ""}
					--ATC_frequency = {"4.725", "40.350", "120.200", "251.900" }
					local atc_PlayerFreq = db_airbases[tempPlayer.airbase].ATC_frequency
					local freqA = PickBestBandFreq(atc_PlayerFreq, planeType, radioP, sideName)

					if not freqA then
						RadioLog("ATC base joueur " .. tostring(tempPlayer.airbase) .. " : aucune frequence exploitable")
					else
						for radioN = 1, #radioP do
							if FreqCapabilityNG(freqA, planeType, radioN, planeType .. " ATC") then
								entry = {name = "", call = "", freq = "",radio = ""}
								entry["name"] = "ATC: "
								entry["call"] = AliasBaseName(tempPlayer.airbase)

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								AddRadioChannel("ATC base joueur", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
							end
						end
					end

					--freqA reste renseignee pour le code aval qui la relisait
					freqA = freqA or 0

					--***************************************************************************
					--Soviet Emergency 121.5 ****************************************************
					if emergencyFreq then
						freqA = tonumber(emergencyFreq) or 0
						local call = ""
						local lib = ""

						if freqA > 0 then
							for radioN = 1, #radioP do
								entry = {name = "", call = "", freq = "",radio = ""}
								entry["name"] = "Emergency :"
								entry["call"] = call
								-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								--CORRECTIF : la branche "radio manuelle" etait imbriquee DANS la
								--branche "nbCanal > 0" (donc jamais atteinte), et son table.insert
								--utilisait emergencyPreset comme index alors qu'il pouvait etre nil.
								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("Emergency", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end

					--***************************************************************************
					--COMMON_freq****************************************************************
					if mission_ini.MP_PlaneRecovery and Multi.NbGroup >= 1 then
						if CommonFreq[sideName]["UHF"][1] ~= 0 then
							for cf = 1 , #CommonFreq[sideName]["UHF"] do
								freqA = tonumber(CommonFreq[sideName]["UHF"][cf]) or 0
								local call = ""
								local lib = ""
								if cf == 1 then lib = "A" else lib = "B" end

								for radioN = 1, #radioP do
									entry = {name = "", call = "", freq = "",radio = ""}
									entry["name"] = "Coalition UHF("..lib.."):"
									entry["call"] = call
									-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

									if freqA < 30 then
										-- HF : pas de padding
										entry["freq"] = string.format("%.3f", freqA) .. " MHz"
									else
										-- VHF/UHF : format fixe
										entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
									end

									if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
										AddRadioChannel("COMMON_UHF", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
									end

								end
							end
						end

						--***************************************************************************
						--COMMON_VHF_freq
						if CommonFreq[sideName]["VHF"][1] ~= 0 then
							for cf = 1 , #CommonFreq[sideName]["VHF"] do
								freqA = tonumber(CommonFreq[sideName]["VHF"][cf]) or 0
								local call = ""
								local lib = ""
								if cf == 1 then lib = "C" else lib = "D" end

								for radioN = 1, #radioP do
									entry = {name = "", call = "", freq = "",radio = ""}
									entry["name"] = "Coalition VHF("..lib.."):"
									entry["call"] = call
									-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

									if freqA < 30 then
										-- HF : pas de padding
										entry["freq"] = string.format("%.3f", freqA) .. " MHz"
									else
										-- VHF/UHF : format fixe
										entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
									end

									if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
										AddRadioChannel("COMMON_VHF", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
									end
								end
							end
						end

						--***************************************************************************
						--COMMON_HF_freq
						if CommonFreq[sideName]["HF"][1] ~= 0 then
							for cf = 1 , #CommonFreq[sideName]["HF"] do
								freqA = tonumber(CommonFreq[sideName]["HF"][cf]) or 0
								local call = ""
								local lib = ""
								if cf == 1 then lib = "G" else lib = "H" end
								for radioN = 1, #radioP do

									entry = {name = "", call = "", freq = "",radio = ""}
									entry["name"] = "Coalition HF("..lib.."):"
									entry["call"] = call
									-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

									if freqA < 30 then
										-- HF : pas de padding
										entry["freq"] = string.format("%.3f", freqA) .. " MHz"
									else
										-- VHF/UHF : format fixe
										entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
									end

									if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
										AddRadioChannel("COMMON_HF", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)

									end
								end
							end
						end

						--***************************************************************************
						--COMMON_LVHF_freq
						if CommonFreq[sideName]["LVHF"][1] ~= 0 then
							for cf = 1 , #CommonFreq[sideName]["LVHF"] do
								freqA = tonumber(CommonFreq[sideName]["LVHF"][cf]) or 0
								local call = ""
								local lib = ""
								if cf == 1 then lib = "E" else lib = "F" end

								for radioN = 1, #radioP do
									entry = {name = "", call = "", freq = "",radio = ""}
									entry["name"] = "Coalition LVHF("..lib.."):"
									entry["call"] = call
									-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

									if freqA < 30 then
										-- HF : pas de padding
										entry["freq"] = string.format("%.3f", freqA) .. " MHz"
									else
										-- VHF/UHF : format fixe
										entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
									end

									if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
										AddRadioChannel("COMMON_LVHF", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
									end
								end
							end
						end
					end
					--***************************************************************************
					--AWACS_freq (une ligne par piste, horaires de chaque vol dans la colonne Call)
					for _, value in ipairs(SortedPatternHeads(frew_AWACS)) do
						freqA = tonumber(value.freq) or 0
						local call = PatternCallsigns(frew_AWACS, freqA)

						for radioN = 1, #radioP do
							entry = {name = "", call = "", freq = "",radio = ""}
							entry["name"] = "AWACS: "..value.type
							entry["call"] = call

							if freqA < 30 then
								-- HF : pas de padding
								entry["freq"] = string.format("%.3f", freqA) .. " MHz"
							else
								-- VHF/UHF : format fixe
								entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
							end

							if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
								AddRadioChannel("AWACS", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
							end
						end
					end

					--***************************************************************************
					--EWR_freq
					for ewr_callsign, data_EWR in ipairs(freq_EWR) do
						for call, freq in pairs(data_EWR) do
							freqA = tonumber(freq.freq) or 0

							for radioN = 1, #radioP do
								entry = {name = "", call = "", freq = "",radio = ""}
								entry["name"] = "EWR: "
								entry["call"] = call
								-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("EWR", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end

					--***************************************************************************
					--tanker_freq (du plus haut au plus bas, horaires de chaque vol dans la colonne Call)
					if refuelable then

						for _, value in ipairs(SortedPatternHeads(frq_Tanker)) do
							local callINI = value.callsign
							freqA = tonumber(value.freq) or 0
							local call = PatternCallsigns(frq_Tanker, freqA)

							for radioN = 1, #radioP do
								local postTxt = ""
								if value.text then postTxt = value.text end
								entry = {name = "", call = "", freq = "", radio = ""}
								local tacanTxt = ""
								if tanker_TACAN[callINI] then tacanTxt = tanker_TACAN[callINI] .. " " end		--pas de "nil" si le TACAN est inconnu
								local altTxt = FormatTrackAlt(value.alt, planeType)
								if altTxt ~= "" then altTxt = altTxt .. " " end
								entry["name"] = "Tanker: "..tacanTxt..altTxt..value.type.." "..postTxt
								entry["call"] = call

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("tanker", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end

					--***************************************************************************
					--AFAC_freq				
					local freq_AFAC_2 = DeepCopy(freq_AFAC)
					for vN, value in pairs(freq_AFAC) do
						freqA = tonumber(value.freq) or 0
						local call = ""
						local n_txt = ""
						local occurenceN = 0

						for tankerN, value2 in pairs(freq_AFAC_2) do
							if occurenceN >= 1 then n_txt = " - " else n_txt = "" end
							if tonumber(value2.freq) == freqA  then
								call = call .. n_txt..value2.callsign
								occurenceN = occurenceN + 1
							end
						end

						if value.flight == 1 then
							for radioN = 1, #radioP do
								entry = {name = "", call = "", freq = "",radio = ""}
								entry["name"] = "AFAC: "..value.type .. (value.LaserCode and " (laser: ".. tostring(value.LaserCode)..")" or "")
								entry["call"] = call
								-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("AFAC", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end					
					--***************************************************************************
					--CAP_freq
					for call,freq in pairs(freq_CAP) do
						freqA = tonumber(freq) or 0

						for radioN = 1, #radioP do
							entry = {name = "", call = "", freq = "", radio = ""}
							entry["name"] = "CAP: "
							entry["call"] = call
							-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

							if freqA < 30 then
								-- HF : pas de padding
								entry["freq"] = string.format("%.3f", freqA) .. " MHz"
							else
								-- VHF/UHF : format fixe
								entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
							end

							if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
								AddRadioChannel("CAP", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
							end
						end
					end

					--***************************************************************************
					--ATC_Divert_freq
					for call,freq in pairs(freq_ATC_Divert) do
						freqA = PickBestBandFreq(freq, planeType, radioP, sideName) or 0
						if freqA and freqA ~= nil then
							for radioN = 1, #radioP do
								entry = {name = "", call = "", freq = "", radio = ""}
								entry["name"] = "Divert: "
								entry["call"] = AliasBaseName(call)
								-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("ATC_Divert", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end

					--***************************************************************************
					--ATC all freq
					-- CORRECTIF : freqA etait recalculee a chaque radioN en ne gardant que "le
					-- plus petit index compatible du tableau", sans rapport avec une priorite
					-- de bande. On calcule maintenant UNE fois par base la meilleure bande
					-- recevable via PickBestBandFreq(), puis on la duplique sur toutes les
					-- radios compatibles.
					-- CORRECTIF 2 : la base du joueur est deja affichee par le bloc ATC_freq
					-- dedie ci-dessus ("ATC: <base>") -- on l'exclut ici pour eviter de la
					-- reafficher une seconde fois (sous le libelle "ATC" sans les deux-points)
					-- dans la liste generale de toutes les bases du camp.
					for baseName, base in pairs(db_airbases) do
						if base.side == sideName and baseName ~= tempPlayer.airbase then

							local all_ATC_Freq = base.ATC_frequency
							freqA = PickBestBandFreq(all_ATC_Freq, planeType, radioP, sideName)

							if freqA then
								for radioN = 1, #radioP do
									if FreqCapabilityNG(freqA, planeType, radioN, planeType.." ATC "..tostring(baseName)) then
										entry = {name = "", call = "", freq = "", radio = ""}
										entry["name"] = "ATC"
										entry["call"] = AliasBaseName(baseName)

										if freqA < 30 then
											-- HF : pas de padding
											entry["freq"] = string.format("%.3f", freqA) .. " MHz"
										else
											-- VHF/UHF : format fixe
											entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
										end

										AddRadioChannel("ATC", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
									end
								end
							end
						end
					end
					--***************************************************************************
					--All_freq
					for call,freq in pairs(freq_All) do
						freqA = tonumber(freq.freq) or 0
						if freqA and type(freqA) == "number" and freqA > 0 then

							for radioN = 1, #radioP do
								entry = {name = "", call = "", freq = "", radio = ""}
								entry["name"] = freq.task.." "..freq.name..": "
								entry["call"] = call
								-- entry["freq"] = string.format("%07.3f", freqA).. " MHz"

								if freqA < 30 then
									-- HF : pas de padding
									entry["freq"] = string.format("%.3f", freqA) .. " MHz"
								else
									-- VHF/UHF : format fixe
									entry["freq"] = string.format("%07.3f", freqA) .. " MHz"
								end

								if FreqCapabilityNG(freqA, planeType, radioN, planeType) then
									AddRadioChannel("All", unit, radioP, radioN, freqA, entry, entriesRadio, planeType)
								end
							end
						end
					end

					for nn = 1, #entriesRadio do
						if radioName[nn] and radioName[nn] ~= nil then
							entries[#entries+1] = {name = "Radio: "..radioName[nn], call = "", freq = "", radio = ""}
							for mm = 1, #entriesRadio[nn] do
								entries[#entries+1] = entriesRadio[nn][mm]
							end
						end
					end

					s = s .."\n"

					-- recopie l'assignation radio aux autres ailier client
					for u2 = 2, #tempPlayer.group.units do
						if tempPlayer.group["units"][1]["skill"] == "Client" or tempPlayer.group["units"][1]["skill"] == "Player" then
							tempPlayer.group["units"][u2]["Radio"] = tempPlayer.group["units"][1]["Radio"]
						end
					end

					-- recopie l'assignation radio aux recovery
					if mission_ini.MP_PlaneRecovery and Multi.NbGroup >= 1  then
						for _,coal in pairs(mission.coalition) do
							for _,country in pairs(coal.country) do
								if country.plane then
									for _,group in pairs(country.plane.group) do
										if group.name == "Recovery "..tempPlayer.group.name  then
											for w = 1, #group.units do
												group["units"][w]["Radio"] = tempPlayer.group["units"][1]["Radio"]
											end
										end
									end
								end
								if country.helicopter then
									for _,group in pairs(country.helicopter.group) do
										if group.name == "Recovery "..tempPlayer.group.name  then
											for w = 1, #group.units do
												group["units"][w]["Radio"] = tempPlayer.group["units"][1]["Radio"]
											end
										end
									end
								end
							end
						end
					end


					local struct = {																			--list entries that are making up the navigaion overview
						[1] = {
							lookup = "name",																	--lookup in the player.waypoints table
							header = "Name",																		--name which should be displayer in the list header
							str_length = 4,																		--string length of largest entry of this type (default the string length of the header)
						},
						[2] = {
							lookup = "call",
							header = "Call",
							str_length = 4,
						},
						[3] = {
							lookup = "freq",
							header = "Freq",
							str_length = 4,
						},
						[4] = {
							lookup = "radio",
							header = "Radio",
							str_length = 5,
						},
					}

					-- largeur de chaque colonne = texte le plus long + 3
					local colWidth = {}
					for t = 1, #struct do colWidth[t] = 0 end
					for e = 1, #entries do
						local ent = entries[e]
						for t = 1, #struct do
							local value = ent[struct[t].lookup]
							if value ~= nil then
								local l = string.len(tostring(value)) + 3
								if l > colWidth[t] then colWidth[t] = l end
							end
						end
					end

					--build the list : tampon + string.rep (l'ancien code recollait les espaces un par un sur tout le texte)
					local buf, nb = {}, 0
					for e = 1, #entries do
						local ent = entries[e]
						for t = 1, #struct do
							local lookup = struct[t].lookup
							local txt = tostring(ent[lookup])
							if lookup == "name" and string.find(txt, "Radio: ", 1, true) then
								nb = nb + 1 buf[nb] = "\n"												--ligne vide avant chaque titre de radio
							end
							nb = nb + 1 buf[nb] = txt
							nb = nb + 1 buf[nb] = string.rep(" ", colWidth[t] - string.len(txt))
						end
						nb = nb + 1 buf[nb] = "\n"
					end
					s = s .. table.concat(buf)
					ScratchpadCom = s																		--(avant : recopie a chaque ligne de la liste)
					if allowedBrief then  briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end

					-- Modification M15 info catapulte/pont dans briefing	
					local tabNam = {}
					s = ""
					if PlacePA then
						for side , pPA in pairs(PlacePA) do
							if sideName == side then																	--if camp.player.side == side then
								for base , Tmn in pairs(pPA) do
									if base == tempPlayer.airbase then
										s = s..AliasBaseName(base).." Takeoff time on the platform at ...\n"
										for sec, name in PairsByKeys(Tmn) do
											if tabNam[name] ~= true then
												local catTime = camp.time + sec
												s = s.." "..FormatTime(catTime, "hh:mm").. " - "..tostring(name).."\n"
												tabNam[name] = true
											end
										end
									end
								end
							end
						end
					if allowedBrief then  briefing[sideName] = briefing[sideName] .. s .. "\n\n" s="" end
					end



					--Meteo
					s = "Meteo:\n"																				--overview of Weather
				
					s = s ..camp.weather.brief

					local lMetar = TabMetar and TabMetar[tempPlayer.airbase] and TabMetar[tempPlayer.airbase][unitsUse]
					if not lMetar then
						BriefLog("pas de METAR pour " .. tostring(tempPlayer.airbase) .. " (unites " .. tostring(unitsUse) .. ")")
						lMetar = ""
					end


					if allowedBrief then 
						briefing[sideName] = briefing[sideName] .. s .. "\n\n" ..tostring(lMetar) .. "\n"

						if MoonTxt then 
							briefing[sideName] = briefing[sideName] .. tostring(MoonTxt).. "\n"
						end
					end

					--Assign briefing text to mission file
					if sideName == "blue" then
						mission.descriptionBlueTask = briefing[sideName]
					else
						mission.descriptionRedTask = briefing[sideName]
					end

					-- Sratchpad written in the Sratchpad file, if this modul is installed
					local scratchpadPath = "../../../../../../Config/ScratchpadConfig.lua"
					local testPath = io.open(scratchpadPath, "r")

					-- Scratchpad written in the Sratchpad file, if this modul is installed
					if testPath ~= nil then
						io.close(testPath)
						local scratBriefTXT = StringToTxtBrief(briefing[sideName])
						local previousConfig = config									--le global "config" appartient peut-etre a un autre script
						config = {}
						dofile(scratchpadPath)
						local scratFil = io.open(scratchpadPath, "w") or error("Failed to open Scratchpad file")
						config.content = scratBriefTXT
						local scratConfig = "config = " .. TableSerialization(config, 0)
						scratFil:write(scratConfig)
						scratFil:close()
						config = previousConfig
					-- elseif Debug.debug then
					-- 	local scratBriefTXT = StringToTxtBrief(briefing[sideName])
					-- 	local debugFile = io.open("Debug/scratchpad_TXT_Briefing.txt", "w")  or error("Failed to open debug file")
					-- 	debugFile:write(scratBriefTXT)																		--save new data
					-- 	debugFile:close()

					-- 	config = {
					-- 		content = scratBriefTXT
					-- 	}
						
					-- 	local scratConfig = "config = " .. TableSerialization(config, 0)
					-- 	debugFile = io.open("Debug/scratchpad_Config_DC_Briefing.lua", "w")  or error("Failed to open debug file")
					-- 	debugFile:write(scratConfig)																		--save new data
					-- 	debugFile:close()

					end
				end
			end
		end
	end
end

dictionary.DictKey_descriptionText_1 = mission.descriptionText
mission.descriptionText = "DictKey_descriptionText_1"

dictionary.DictKey_descriptionRedTask_2 = mission.descriptionRedTask
mission.descriptionRedTask = "DictKey_descriptionRedTask_2"

dictionary.DictKey_descriptionBlueTask_3 = mission.descriptionBlueTask
mission.descriptionBlueTask = "DictKey_descriptionBlueTask_3"

-- ajoute les images permanentes du briefing
if not (EndCampaign or camp.endCampaign) and PictureBrief then
	for side, file in pairs(PictureBrief) do
		if side == "blue" then
			for nb, filename in ipairs(file) do
				table.insert(BriefingImagesB, filename)
				-- print("DcBrief A table.insert(BriefingImagesB blue "..filename)
			end
		elseif side == "red" then
			for nb, filename in ipairs(file) do
				table.insert(BriefingImagesR, filename)
			end
		end
	end

	 -- ajoute les images du target selectionné
	if target_picture["blue"] then
		for TP_n, targetPicture in ipairs(target_picture.blue) do
			local filename = targetPicture
			table.insert(BriefingImagesB, filename)
			-- print("DcBrief B table.insert(BriefingImagesB blue "..filename)
		end
	end
	if target_picture["red"] then
		for TP_n, targetPicture in ipairs(target_picture.red) do
			local filename = targetPicture
			table.insert(BriefingImagesR, filename)
		end
	end
end

  -- ajout du BriefingImagesB/R sauvegardé dans le camp_status en cas de d'attente de generation de mission
if BriefingImagesB and camp.BriefingImagesB and not TaskRefused then
	for iCamp = 1, #camp.BriefingImagesB do
		local found = false
		for iBase = 1, #BriefingImagesB do
			if BriefingImagesB[iBase] == camp.BriefingImagesB[iCamp]  then
				found = true
				break
			end
		end
		if not found then
			table.insert(BriefingImagesB, camp.BriefingImagesB[iCamp])
			-- print("DcBrief C if not found table.insert(BriefingImagesB blue "..camp.BriefingImagesB[iCamp])
		end
	end
	camp.BriefingImagesB = nil
end

if BriefingImagesR and camp.BriefingImagesR and not TaskRefused then
	for iCamp = 1, #camp.BriefingImagesR do
		local found = false
		for iBase = 1, #BriefingImagesR do
			if BriefingImagesR[iBase] == camp.BriefingImagesR[iCamp]  then
				found = true
				break
			end
		end
		if not found then
			table.insert(BriefingImagesR, camp.BriefingImagesR[iCamp])
		end
	end
	camp.BriefingImagesR = nil
end


local frontlineN = 0
for imageN, image in pairs(BriefingImagesB) do
	local found_Frontline = false
	if string.find(image, "Frontline") then
		found_Frontline = true
		frontlineN = frontlineN + 1
	end

	if not found_Frontline or (found_Frontline and frontlineN == 1) then
		mission.maxDictId = mission.maxDictId + 1
		mapResource["ResKey_ImageBriefing_" .. mission.maxDictId] = image     --define key in mapResource file
		table.insert(mission.pictureFileNameB, "ResKey_ImageBriefing_" .. mission.maxDictId)  --add picture to blue briefing
	end
end

frontlineN = 0
if SinglePlayer then
	for imageN, image in pairs(BriefingImagesR) do
		local found_Frontline = false
		if string.find(image, "Frontline") then
			found_Frontline = true
			frontlineN = frontlineN + 1
		end

		if not found_Frontline or (found_Frontline and frontlineN == 1) then
			mission.maxDictId = mission.maxDictId + 1
			mapResource["ResKey_ImageBriefing_" .. mission.maxDictId] = image     --define key in mapResource file
			table.insert(mission.pictureFileNameR, "ResKey_ImageBriefing_" .. mission.maxDictId)  --add picture to blue briefing
		end
	end
end

local briefingTmp = StringToTxt(dictionary.DictKey_descriptionRedTask_2)
briefingTmp = briefingTmp.."\n\n"..StringToTxt(dictionary.DictKey_descriptionBlueTask_3)
local debugBriefingFile = io.open("Debug/briefing.txt", "w") or error("Failed to open Debug/briefing.txt file")
debugBriefingFile:write(briefingTmp)																		--save new data
debugBriefingFile:close()


briefingTmp = StringToTxt(dictionary.DictKey_descriptionText_1)
debugBriefingFile = io.open("Debug/briefingDescriptionText.txt", "w")	 or error("Failed to open Debug/briefingDescriptionText file")
debugBriefingFile:write(briefingTmp)																		--save new data
debugBriefingFile:close()


