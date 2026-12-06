--function type DCS, ne pas changer la casse
function aircraft_task(taskName)

	return taskName
end

loadoutStructures = {
	{name = "minscore", check = false },
	{name = "support", check = false },
	{name = "country", check = false },

	{name = "self_escort", check = false },
	{name = "attributes", check = false },
	{name = "code_loadout", check = false },
	{name = "weaponType", check = false },
	{name = "expend", check = false },
	{name = "attackType", check = false },

	{name = "day", check = false },
	{name = "night", check = false },
	{name = "adverseWeather", check = false },
	{name = "range", check = false },
	{name = "capability", check = false },
	{name = "firepower", check = false },
	{name = "vCruise", check = false },
	{name = "vAttack", check = false },
	{name = "hCruise", check = false },
	{name = "hAttack", check = false },
	{name = "standoff", check = false },
	{name = "ingress", check = false },
	{name = "egress", check = false },
	{name = "MaxAttackOffset", check = false },

	{name = "tStation", check = false },
	{name = "LDSD", check = false },
	{name = "sortie_rate", check = false },
	{name = "stores", check = false },


}

local item = 0
local lodaoutStructure = {}

function TableSerializationLoadout(t, i, iTotal)

	local text = ""

		local recal = false
		local tab1 = ""
		local tab = ""

		--ignore les chapitres 4 issue du rangement loadoutStructures
		if iTotal == 4 then
			recal = true
			text = ""
		else
			text = "{\n"
		end

		if iTotal >= 4 then i = iTotal-1 end

		for n = 1, i do																	--controls the indent for the current text line
			tab1 = tab1 .. "\t"
		end

		for n = 1, i + 1 do																	--controls the indent for the current text line
			tab = tab .. "\t"
		end



		for k, v in pairs(t) do

			if type(k) == "string" then
				if string.match(k, "%s") or  string.match(k, "%d") then
					text = text .. tab .. '["' .. k .. '"] = '
				else
					text = text .. tab  .. k .. ' = '
				end
			elseif iTotal ~= 3 then
				text = text .. tab .. "[" .. k .. "] = "
			end

			if type(v) == "string" then
				v = string.gsub(v, "\n", "\\n" )
				text = text .. '"' .. v .. '",\n'
			elseif type(v) == "number" then
				text = text .. v .. ",\n"
			elseif type(v) == "table" then
				local tableOneLigne = false

				if k == "attributes" or k == "code_loadout" then
					tableOneLigne = true
				end

				if tableOneLigne then
					text = text .." {"
					local passLoop = false
					for kTemp, vTemp in pairs(v) do
						text = text .." \""..vTemp.."\","
						passLoop = true
					end
					if passLoop then text = text:sub(1, -2) end
					text = text .." },\n"
				else
					text = text .. TableSerializationLoadout(v, i+1, iTotal + 1)
				end

			elseif type(v) == "boolean" then
				if v == true then
					text = text .. "true,\n"
				else
					text = text .. "false,\n"
				end
			elseif type(v) == "function" then
				text = text .. v .. ",\n"
			elseif v == nil then
				text = text .. "nil,\n"
			end
		end
		tab = ""
		for n = 1, i do																		--indent for closing bracket is one less then previous text line
			tab = tab .. "\t"
		end
		if not recal then
			if i == 0 then
				text = text .. tab .. "}\n"														--the last bracket should not be followed by an comma
			else
				text = text .. tab .. "},\n"													--all brackets with indent higher than 0 are followed by a comma
			end
		end

	return text
end



function MergeTablesDeep(target, source)
    for k, v in pairs(source) do
        if type(v) == "table" then
          target[k] = target[k] or {}
            MergeTablesDeep(target[k], v)
        else
          target[k] = v
        end
    end
end


function makeStrutureLoadout(loadoutTotal)

	for plane, loadoutsByTask in PairsByKeys(loadoutTotal) do
		for task, loadouts in PairsByKeys(loadoutsByTask) do

			for loadoutName, loadout in PairsByKeys(loadouts) do

				local loadoutTemp = {}

				--ajoutes les entrées selon le canevas
				for structN, struct in ipairs(loadoutStructures) do

					if loadout[struct.name] then
						local entrie = {
							[struct.name] = loadout[struct.name]
						}
						table.insert(loadoutTemp, entrie)
					end
				end

				--fait un repassage pour ajouter ce qui n etait pas dans le canevas
				for key, values in pairs(loadout) do
					local inStructure = false

					for structN, struct in ipairs(loadoutStructures) do
						if struct.name == key then
							inStructure = true
							break
						end
					end

					if not inStructure then

						local entrie = {
							[key] = values
						}

						-- print("EEE             entrie "..key.." "..tostring(entrie))

						table.insert(loadoutTemp, entrie)
					end
				end

				loadouts[loadoutName] = loadoutTemp
			end
		end
	end

	return loadoutTotal

end


--renommer les clefs, c'est obligatoire
-- les tables loadouts sauvegardé par le campaignMaker dans aved Games\DCS\MissionEditor\UnitPayloads
-- sont inutilisable dans le fichier mission, tel quel
function loadoutPylon(loadoutTable)
	for plane, loadoutByTask in pairs(loadoutTable) do
		for task, ltable in pairs(loadoutByTask) do
			for loadoutName, loadout in pairs(ltable) do

				-- if debug.debug then
				-- 	print("UtilF loadoutPylon loadoutName: "..tostring(loadoutName))
				-- end

				local newSortPylons = {}
				local newSort = false
				if loadout.stores and loadout.stores.pylons then

					for chapterN, emport in pairs(loadout.stores.pylons) do
						-- if debug.debug then
						-- 	print("UtilF loadoutPylon chapterN: "..tostring(chapterN).." emport: "..tostring(emport))
						-- end
						if emport.num and emport.num ~= chapterN then
							-- if debug.debug then
							-- 	print("UtilF incoherence pylon N and Num: |"..tostring(plane).."| |"..tostring(task).."| chapterN |"..tostring(chapterN))
							-- end
							newSort = true
						end
					end

					if newSort then
						for chapterN, emport in pairs(loadout.stores.pylons) do

							if not emport.num then
								-- AddLog("UtilF bug with plane "..plane.." loadoutName: "..loadoutName)
							else
								newSortPylons[emport.num] =
								{
									["CLSID"] =	emport.CLSID,
								}
								if emport.settings then
									newSortPylons[emport.num]["settings"] = emport.settings
								end
								newSort = true
							end


						end
					else
						for chapterN, emport in pairs(loadout.stores.pylons) do
							emport.num = nil

						end
					end
				end

				if newSort then
					loadout.stores.pylons = newSortPylons
				end

				--deletes deprecated variables
				if loadout.capability then
					loadout.capability = nil
				end
			end
		end
	end
	return loadoutTable
end




function LoadAllLoadouts(subFolder)

	-- 1) la table presente a l'entree vient du dossier Mods (LoadModData) : on la met de cote
	local modLoadouts = nil
	if type(db_loadouts) == "table" then
		modLoadouts = db_loadouts
	end

	-- 2) base centrale de DCE. Le dossier est repéré depuis la RACINE de ScriptsMod,
	--    plus depuis la position de ce fichier.
	local final = {}
	local files, folder = ListLuaFiles(subFolder)

	if #files == 0 then
		AddLog("DCE ERROR : aucun fichier .lua trouvé dans " .. folder)
	end

	for _, fullpath in ipairs(files) do

		db_loadouts = nil							-- on purifie avant le dofile

		local ok, err = pcall(dofile, fullpath)

		if not ok then
			AddLog("DCE ERROR : erreur dans " .. fullpath .. " : " .. tostring(err))
		elseif db_loadouts then
			MergeTablesDeep(final, db_loadouts)
			db_loadouts = nil
		end
	end

	if not modLoadouts then
		return final
	end

	-- 3) les loadouts des Mods ont le dernier mot : a nom identique, le loadout central
	--    est remplace EN ENTIER (aucun melange, sinon des pylones centraux resteraient)
	local logFile = nil
	if Debug and Debug.debug and LogMods then
		logFile = io.open("Debug/Mods.log", "a")
	end
	local function log(msg)
		if logFile then logFile:write(msg .. "\n") end
	end

	-- texte pour le journal : "USA, Turkey"
	local function asText(value)
		if type(value) == "table" then
			local list = {}
			for _, v in pairs(value) do list[#list + 1] = tostring(v) end
			return table.concat(list, ", ")
		end
		if value == nil then return "(non défini)" end
		return tostring(value)
	end

	log("")
	log("Loadouts des Mods appliqués sur la base centrale :")

	for plane, tasks in pairs(modLoadouts) do
		if type(tasks) ~= "table" then
			log("  IGNORÉ : [" .. tostring(plane) .. "] n'est pas une table")
		else
			final[plane] = final[plane] or {}

			for task, loadouts in pairs(tasks) do
				if type(loadouts) ~= "table" then
					log("  IGNORÉ : [" .. tostring(plane) .. "][" .. tostring(task) .. "] n'est pas une table")
				else
					final[plane][task] = final[plane][task] or {}

					for loadoutName, loadout in pairs(loadouts) do
						local where = tostring(plane) .. " | " .. tostring(task) .. " | " .. tostring(loadoutName)

						if type(loadout) ~= "table" then
							log("  IGNORÉ : " .. where .. " n'est pas une table")
						else
							local action = "ajouté  "
							if final[plane][task][loadoutName] then action = "remplacé" end

							final[plane][task][loadoutName] = DeepCopy(loadout)

							log("  " .. action .. " : " .. where
								.. "  [code_loadout : " .. asText(loadout.code_loadout)
								.. " ; country : " .. asText(loadout.country) .. "]")
						end
					end
				end
			end
		end
	end

	if logFile then logFile:close() end

	return final
end



-- Inscrit le code loadout dans la ligne "code_loadout = ..." de Init/camp_init.lua,
-- uniquement si cette ligne existe et n'a pas deja ce code. Ne touche a rien d'autre.
function SaveCodeLoadoutToCampInit(code)
	local path = "Init/camp_init.lua"
	local f = io.open(path, "r")
	if not f then return false end

	local lines, changed, found = {}, false, false
	for line in f:lines() do
		if not found and line:match("^%s*code_loadout%s*=") then
			found = true
			local newLine = setValueOnLine(line, code)
			if newLine ~= line then
				line = newLine
				changed = true
			end
		end
		lines[#lines + 1] = line
	end
	f:close()

	if not found then
		AddLog("SaveCodeLoadoutToCampInit : ligne code_loadout absente de "..path.." (lancer BAT_FirstMission ou BAT_SkipMission pour la creer)")
		return false
	end
	if not changed then return true end

	local out = io.open(path, "w")
	if not out then return false end
	out:write(table.concat(lines, "\n"))
	out:close()
	return true
end


-- Lit le code_loadout declare dans Init/camp_init.lua, sans executer le fichier
-- (evite d'ecraser la variable globale camp). Renvoie nil si absent ou vide.
function ReadCodeLoadoutFromCampInit()
	local f = io.open("Init/camp_init.lua", "r")
	if not f then return nil end
	local code = nil
	for line in f:lines() do
		if line:match("^%s*code_loadout%s*=") then
			code = line:match('^%s*code_loadout%s*=%s*"([^"]*)"')
			break
		end
	end
	f:close()
	if code and code ~= "" then return code end
	return nil
end


function BuildLoadout()

	if not camp.AuthorizedLoadout then
		camp.AuthorizedLoadout = {}
	end
	local addLoadoutsTag = false
	-- campaigns_code_loadout = { 
		-- ["Cyprus"] =		"Cyprus Incident",
		-- ["Crisis"] = 		"Crisis in PG",
		-- ["PG"] = 			"Over PG",
		-- ["Caucasus"] = 		"Over Caucasus",
		-- ["TF"] = 			"TF-71",             
		-- ["TF80s"] = 		"TF-71-80s",           
		-- ["TF80sRED"] = 		"TF-71-Fishbed-80s",   
		-- ["IPW71"] = 		"India Pak War 71",    
		-- ["HWITC"] = 		"Hot War in the Cold",
		-- ["IIW"] = 			"Iran Iraq War",
	-- }   



	if campMod.selectLoadout == "init" then
		require("Init/db_loadouts")
	else
		-- charge le loadout central en premier pour avoir la table de code_loadout
		-- Charge toute la base
		db_loadouts = LoadAllLoadouts("db_loadouts")
	end

	-- Fonction pour compter les mots dans une chaîne
	local function word_count(input)
		local count = 0
		for word in string.gmatch(input, "%S+") do
			count = count + 1
		end
		return count
	end



	-- cherche le code a appliquer au loadout, pour charger le bon..loadout ^^
	-- ordre de priorite :
	-- 1) camp.code_loadout (camp_status, copie de camp_init au lancement de la campagne)
	-- 2) code_loadout de Init/camp_init.lua (campagne deja lancee dont camp_status n'a pas le champ)
	-- 3) sinon (anciennes campagnes) : detection par le titre avec campaigns_code_loadout, comme avant
	if not camp.code_loadout or camp.code_loadout == "" then
		local initCode = ReadCodeLoadoutFromCampInit()
		if initCode then
			camp.code_loadout = initCode
		end
	end

	if camp.code_loadout and camp.code_loadout ~= "" then
		if campaigns_code_loadout and not campaigns_code_loadout[camp.code_loadout] then
			AddLog("Note for the Campaign Maker : code_loadout |"..tostring(camp.code_loadout).."| declared in camp_init but not found in campaigns_code_loadout")
		end
	elseif (campaigns_code_loadout )then
		local bestMatch = nil
		local bestMatchCount = 0


		-- Parcourir la table des codes
		for codeName, prefix_s in pairs(campaigns_code_loadout) do
			if type(prefix_s) == "table" then
				-- Plusieurs mots-clés à vérifier
				local matchCount = 0
				for _, prefix in ipairs(prefix_s) do
					if string.find(string.lower(camp.title), string.lower(prefix)) then
						matchCount = matchCount + 1
					end
				end
				-- Mise à jour du meilleur match
				if matchCount > bestMatchCount then
					bestMatch = codeName
					bestMatchCount = matchCount
				end
			else
				-- Un seul mot-clé à vérifier
				if string.find(string.lower(camp.title), string.lower(prefix_s)) then
					local number_of_words = word_count(prefix_s)
					if number_of_words > bestMatchCount then
						bestMatch = codeName
						bestMatchCount = 1
					elseif prefix_s == camp.title then
						bestMatch = codeName
						bestMatchCount = 100
					end

					if bestMatchCount < 1 then -- Priorité pour les correspondances plus spécifiques
						bestMatch = codeName
						bestMatchCount = 1
					end
				end
			end
		end

		-- campConfMod.code_loadout = bestMatch
		camp.code_loadout = bestMatch

		-- retrocompatibilite : on inscrit le code detecte dans Init/camp_init.lua (une seule fois)
		if bestMatch then
			SaveCodeLoadoutToCampInit(bestMatch)
		end
	end


	if Debug.debug then
		print("UtilF camp.title |"..camp.title.."| camp.code_loadout |"..tostring(camp.code_loadout) )
	end

	-- helper: vérifie si le loadout est autorisé par restrictedCondition
	local function allowed_by_restriction(loadData)
		if not loadData.restrictedCondition then
			return true
		end
		if type(loadData.restrictedCondition) == "string" then
			for _, campAuth in pairs(camp.AuthorizedLoadout) do
				if string.lower(tostring(loadData.restrictedCondition)) == string.lower(tostring(campAuth)) then
					return true
				end
			end
			return false
		end
		if not camp.AuthorizedLoadout then
			return true
		end
		for _, conditionName in pairs(loadData.restrictedCondition) do
			for _, campAuth in pairs(camp.AuthorizedLoadout) do
				if string.lower(tostring(conditionName)) == string.lower(tostring(campAuth)) then
					return true
				end
			end
		end
		return false
	end

	-- helper: vérifie si le code_loadout correspond à la configuration de la campagne
	local function codes_match(value, campaign_code)
		if not value.code_loadout or value.code_loadout == "" then
			return true
		end
		if not campaign_code or campaign_code == "" then
			return true
		end
		-- accepter une chaîne ou une table
		if type(value.code_loadout) == "string" then
			return string.lower(value.code_loadout) == string.lower(campaign_code) or string.lower(value.code_loadout) == "all"
		end
		if type(value.code_loadout) == "table" then
			for _, code in pairs(value.code_loadout) do
				if string.lower(tostring(code)) == string.lower(campaign_code) or string.lower(tostring(code)) == "all" then
					return true
				end
			end
		end
		return false
	end

	-- helper: vérifie si 
	local function plane_match(planeLoadout)

		for sideName, squads in pairs(oob_air) do
			for squadN, squad in pairs(squads) do
				if string.lower(squad.type) == string.lower(planeLoadout) then
					return true
				end
			end
		end
		return false
	end

	local function add_loadout(plane, taskName, loadoutName, value)
		LoadoutsList[plane] = LoadoutsList[plane] or {}
		LoadoutsList[plane][taskName] = LoadoutsList[plane][taskName] or {}
		LoadoutsList[plane][taskName][loadoutName] = value
	end

	for plane, planeTab in pairs(db_loadouts) do
		if plane_match(plane) then
			for taskName, loadout in pairs(planeTab) do
				for loadoutName, loadData in pairs(loadout) do
					if codes_match(loadData, camp.code_loadout) then
						if allowed_by_restriction(loadData) then
							add_loadout(plane, taskName, loadoutName, loadData)
						end
					end
				end
			end
		end
	end


	if campaigns_code_loadout and not addLoadoutsTag then
		for planeType, plane  in pairs(LoadoutsList) do
			for taskName, loadouts in pairs(plane) do
				for loadoutName, loadout  in pairs(loadouts) do
					-- print("UtilF "..plane.." "..taskName.." "..loadoutName)
					if loadout and loadout.code_loadout and loadout.code_loadout ~= "" then
						for code_loadout_number, code in ipairs(loadout.code_loadout) do
							if not campaigns_code_loadout[code]  then	--and not string.lower(code) == "all"

								if  string.lower(code) ~= "all"  then

									local bugTxt = ""..planeType.." ||| "..taskName.." ||| "..loadoutName.." ||| "..code.." not found in campaigns_code_loadout****************"
									AddLog("Note for the Campaign Maker"..bugTxt)
								end
							else
								-- print("UtilF camp.code_loadout "..camp.code_loadout.." found")						
							end
						end
					end
				end
			end
		end
	end


	LoadoutsList = loadoutPylon(LoadoutsList)

	if Debug.debug then
		local test_loadouts = DeepCopy(LoadoutsList)
		test_loadouts = makeStrutureLoadout(test_loadouts)

		local test_str = "db_loadouts = " .. TableSerializationLoadout(test_loadouts, 0, 0)					--make a string	
		local testFile = io.open("Debug/loadouts_clean.lua", "w") or error("Failed to open debug file")
		testFile:write(test_str)											--save new data
		testFile:close()


	end
end

--=========================================================================
-- A AJOUTER A LA FIN DE FUNC_Loadout.lua
--
-- Controle "loadout humain" : le joueur (squad.player) et les clients Multi
-- (squad.client) doivent avoir, pour leur type d'avion, au moins UN loadout
-- dans LoadoutsList (donc prevu pour cette campagne / ce code_loadout).
-- Sinon la generation est bloquee proprement, avec une explication claire.
--
-- Appel : MAIN_NextMission.lua, juste avant ATO_RouteGenerator.lua
--     CheckHumanLoadoutsOrStop()
--
-- Sortie vers DCE_Manager (mode machine), dans cet ordre :
--     ##DCEM_BLOCKED##NOLOADOUT|<type>|<squad>|<side>|<role>|<code_loadout>     (une ligne par avion fautif)
--     ##DCEM_OUTCOME##FAILED|<message sur une ligne>                             (format deja existant)
-- Fichier : Debug/Generation_Blocked.txt (message complet, ecrase a chaque blocage)
-- Sortie : os.exit(1), tout est sur stdout (print), aucune saisie attendue en mode machine.
-- Rien n'est ecrit avant ce controle dans MAIN_NextMission (ni .miz, ni Active\ de cette passe).
--
-- HUMAN_LOADOUT_CHECK = false : plus aucun controle (retour au comportement d'avant).
--=========================================================================

if HUMAN_LOADOUT_CHECK == nil then HUMAN_LOADOUT_CHECK = true end

-- nombre de loadouts (toutes taches confondues) connus pour un type d'avion
local function CountLoadoutsOfType(planeType)
	local list = LoadoutsList and LoadoutsList[planeType]
	if type(list) ~= "table" then return 0 end

	local n = 0
	for _, loadouts in pairs(list) do
		if type(loadouts) == "table" then
			for _, l in pairs(loadouts) do
				if type(l) == "table" then n = n + 1 end
			end
		end
	end
	return n
end

-- renvoie la liste des avions humains sans loadout : { {type=, squad=, side=, role=}, ... }
-- liste vide = tout va bien (ou impossible de juger : LoadoutsList absente)
if HUMAN_LOADOUT_CHECK == nil then HUMAN_LOADOUT_CHECK = true end

-- meme regle de pays que ATO_Gen_Main : pas de champ country = autorise a tous
local function countryAllowed(loadout, squadCountry)
	local country = loadout.country
	if country == nil then return true end

	if type(country) ~= "table" then country = { country } end

	local wanted = string.lower(tostring(squadCountry))
	for _, label in pairs(country) do
		local value = string.lower(tostring(label))
		if value == wanted or value == "all" then return true end
	end
	return false
end

-- cles d'une table, triees, en une ligne : "CAP, Strike"
local function sortedList(set)
	local list = {}
	for k in pairs(set) do list[#list + 1] = tostring(k) end
	table.sort(list)
	if #list == 0 then return "-" end
	return table.concat(list, ", ")
end

-- l'escadrille humaine a-t-elle au moins un loadout utilisable (une de ses taches + son pays) ?
-- renvoie nil si oui, sinon la description du probleme
local function findLoadoutProblem(squad)
	local list = LoadoutsList[squad.type]

	local squadTasks = {}
	if type(squad.tasks) == "table" then
		for task, taskBool in pairs(squad.tasks) do
			if taskBool and task ~= "Spotter" then squadTasks[task] = true end
		end
	end
	local filterTasks = next(squadTasks) ~= nil		--liste de taches inconnue : on ne filtre pas dessus

	local loadoutTasks = {}		--taches pour lesquelles le type a des loadouts
	local countries = {}		--pays autorises par les loadouts refuses
	local rejected = {}			--detail des loadouts refuses pour le pays
	local nbLoadouts = 0

	if type(list) == "table" then
		for task, loadouts in pairs(list) do
			if type(loadouts) == "table" then
				for loadoutName, loadout in pairs(loadouts) do
					if type(loadout) == "table" then
						nbLoadouts = nbLoadouts + 1
						loadoutTasks[task] = true

						if not filterTasks or squadTasks[task] then
							if countryAllowed(loadout, squad.country) then
								return nil		--au moins un loadout utilisable : tout va bien
							end

							local allowed = loadout.country
							if type(allowed) ~= "table" then allowed = { allowed } end
							local names = {}
							for _, label in pairs(allowed) do
								countries[tostring(label)] = true
								names[tostring(label)] = true
							end
							rejected[#rejected + 1] = tostring(task) .. " | " .. tostring(loadoutName)
								.. "  [country: " .. sortedList(names) .. "]"
						end
					end
				end
			end
		end
	end

	local problem = {}

	if nbLoadouts == 0 then
		problem.reason = "no loadout defined for this aircraft type"
		problem.advice = "add loadouts for this aircraft type"

	elseif #rejected == 0 then
		problem.reason = "loadouts exist (tasks: " .. sortedList(loadoutTasks)
			.. ") but none for the squadron tasks (" .. sortedList(squadTasks) .. ")"
		problem.advice = "add a loadout for one of the squadron tasks"

	else
		problem.reason = "loadouts exist but none allows country " .. tostring(squad.country)
			.. " (allowed: " .. sortedList(countries) .. ")"
		problem.advice = "add \"" .. tostring(squad.country) .. "\" to the country list of these loadouts"
	end

	table.sort(rejected)
	problem.rejected = rejected
	return problem
end

-- renvoie la liste des avions humains sans loadout utilisable :
-- { {type=, squad=, side=, role=, reason=, advice=, rejected={}}, ... }
-- liste vide = tout va bien (ou impossible de juger : LoadoutsList absente)
function FindHumanWithoutLoadout()
	local problems = {}

	if type(LoadoutsList) ~= "table" or next(LoadoutsList) == nil then
		AddLog("HumanLoadout: LoadoutsList absente ou vide, controle impossible (ignore)")
		return problems
	end

	local seen = {}
	for sideName, squads in pairs(oob_air or {}) do
		for _, squad in pairs(squads) do
			if type(squad) == "table" and not squad.inactive and (squad.player or squad.client) then
				local key = tostring(squad.name)
				if not seen[key] then
					seen[key] = true
					local problem = findLoadoutProblem(squad)
					if problem then
						problem.type  = tostring(squad.type)
						problem.squad = tostring(squad.name)
						problem.side  = tostring(sideName)
						problem.role  = squad.player and "player" or "client"
						problems[#problems + 1] = problem
					end
				end
			end
		end
	end

	table.sort(problems, function(a, b) return a.squad < b.squad end)
	return problems
end

-- arrete proprement la generation s'il y a un probleme, sinon ne fait rien
function CheckHumanLoadoutsOrStop()
	if not HUMAN_LOADOUT_CHECK then return end

	local problems = FindHumanWithoutLoadout()
	if #problems == 0 then return end

	local codeLoadout = tostring(camp and camp.code_loadout or "")

	-- message complet (console + fichier)
	local lines = {}
	lines[#lines + 1] = "MISSION GENERATION BLOCKED: no usable loadout for the aircraft chosen by a human pilot."
	if codeLoadout ~= "" then
		lines[#lines + 1] = "Campaign code_loadout: \"" .. codeLoadout .. "\""
	end

	local names = {}	--pour le message sur une ligne

	for _, p in ipairs(problems) do
		lines[#lines + 1] = ""
		lines[#lines + 1] = " - " .. p.type .. "  (squadron " .. p.squad .. ", " .. p.side .. ", " .. p.role .. ")"
		lines[#lines + 1] = "   Reason: " .. p.reason
		lines[#lines + 1] = "   What to do: " .. p.advice .. ", or pick another aircraft/squadron."
		for _, detail in ipairs(p.rejected) do
			lines[#lines + 1] = "     rejected: " .. detail
		end
		names[#names + 1] = p.type .. " (" .. p.squad .. "): " .. p.reason
	end
	local text = table.concat(lines, "\n")

	print("\n" .. text .. "\n")
	AddLog("|+HUMANLOADOUT| generation blocked: " .. names[1])

	local f = io.open("Debug/Generation_Blocked.txt", "w")
	if f then
		f:write(os.date("%Y-%m-%d %H:%M:%S") .. "\n\n" .. text .. "\n")
		f:close()
	end

	if DCEM_MachineMode then
		-- format des lignes ##DCEM_BLOCKED## inchange (lu par DCE_Manager), la raison est dans ##DCEM_OUTCOME##
		for _, p in ipairs(problems) do
			print("##DCEM_BLOCKED##NOLOADOUT|" .. p.type .. "|" .. p.squad .. "|" .. p.side .. "|" .. p.role .. "|" .. codeLoadout)
		end
		print("##DCEM_OUTCOME##FAILED|" .. table.concat(names, " ; "))
		os.exit(1)			--code NON NUL : DCE_Manager ne doit jamais croire a une generation reussie (0 = "mission generee")
	else
		os.execute 'pause'
		os.exit(1)
	end
end


-- arrete proprement la generation s'il y a un probleme, sinon ne fait rien
function CheckHumanLoadoutsOrStop()
	if not HUMAN_LOADOUT_CHECK then return end

	local problems = FindHumanWithoutLoadout()
	if #problems == 0 then return end

	local codeLoadout = tostring(camp and camp.code_loadout or "")

	-- message complet (console + fichier)
	local lines = {}
	lines[#lines + 1] = "MISSION GENERATION BLOCKED: no loadout defined for the aircraft type chosen by a human pilot."
	lines[#lines + 1] = ""
	for _, p in ipairs(problems) do
		lines[#lines + 1] = " - " .. p.type .. "  (squadron " .. p.squad .. ", " .. p.side .. ", " .. p.role .. ")"
	end
	lines[#lines + 1] = ""
	lines[#lines + 1] = "This campaign" .. ((codeLoadout ~= "") and (" (code_loadout \"" .. codeLoadout .. "\")") or "")
		.. " has no loadout for the aircraft above, so no mission can be built for it."
	lines[#lines + 1] = "What to do: pick another aircraft/squadron, or ask the campaign maker to add loadouts for this aircraft type."
	local text = table.concat(lines, "\n")

	print("\n" .. text .. "\n")
	AddLog("|+HUMANLOADOUT| generation blocked: " .. #problems .. " human aircraft without loadout (first: " .. problems[1].type .. ")")

	local f = io.open("Debug/Generation_Blocked.txt", "w")
	if f then
		f:write(os.date("%Y-%m-%d %H:%M:%S") .. "\n\n" .. text .. "\n")
		f:close()
	end

	-- message sur une seule ligne pour ##DCEM_OUTCOME##
	local names = {}
	for _, p in ipairs(problems) do names[#names + 1] = p.type .. " (" .. p.squad .. ")" end
	local oneLine = "No loadout defined in this campaign for: " .. table.concat(names, ", ")
		.. ". Choose another aircraft or ask the campaign maker to add loadouts for it."

	if DCEM_MachineMode then
		for _, p in ipairs(problems) do
			print("##DCEM_BLOCKED##NOLOADOUT|" .. p.type .. "|" .. p.squad .. "|" .. p.side .. "|" .. p.role .. "|" .. codeLoadout)
		end
		print("##DCEM_OUTCOME##FAILED|" .. oneLine)
		os.exit(1)			--code NON NUL : DCE_Manager ne doit jamais croire a une generation reussie (0 = "mission generee")
	else
		os.execute 'pause'
		os.exit(1)
	end
end






