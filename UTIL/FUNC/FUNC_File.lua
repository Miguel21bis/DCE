

--//####################### file function:
function Try_dofile(path)
	local f3 = io.open(path, "r")
	if f3 then f3:close(); dofile(path); return true end
	return false
end


-- function loadDataFile(path, globalName)
-- 	local ok, err = pcall(dofile, path)
-- 	if not ok then
-- 		return nil, "impossible de charger " .. path .. " globalName: " .. globalName .. " (" .. tostring(err) .. ")"
-- 	end
-- 	if _G[globalName] == nil then
-- 		return nil, path .. " ne définit pas " .. globalName
-- 	end
-- 	return _G[globalName]
-- end

local function loadDataFile(path, globalName)
	-- Sauvegarde/restauration de la variable globale visée : si un état vivant
	-- (ex: camp = { mission = 7, ... } chargé depuis Active/camp_status.lua)
	-- porte déjà ce nom, le dofile() ci-dessous ne doit jamais l'écraser.
	-- Seule la valeur nouvellement chargée doit être renvoyée à l'appelant.
	local previousValue = _G[globalName]
	_G[globalName] = nil

	local ok, err = pcall(dofile, path)
	local loadedValue = _G[globalName]

	_G[globalName] = previousValue

	if not ok then
		return nil, "impossible de charger " .. path .. " globalName: " .. globalName .. " (" .. tostring(err) .. ")"
	end
	if loadedValue == nil then
		return nil, path .. " ne définit pas " .. globalName
	end
	return loadedValue
end

-- Fonction pour vérifier l'existence d'un fichier
function FileExists(path)
    local file = io.open(path, "r")
    if file then
        file:close()
        return true
    end
    return false
end

-- Écriture sécurisée dans un fichier
function WriteToFile(path, content)
    local file, err = io.open(path, "w")
    if not file then
        error("Impossible d'ouvrir le fichier '" .. path .. "' pour écriture : " .. tostring(err))
    end
    file:write(content)
    file:close()
end


-- Safe helper: debug may be overridden in some environments, avoid calling nil
--On ne demande plus que la ligne courante ("l"). Meme resultat, beaucoup moins cher.
function SafeGetLine()

    if type(debug) == "table" and type(debug.getinfo) == "function" then

        local info = debug.getinfo(2, "l")

        return info and info.currentline or 0

    end

    return 0

end

-- Remplace uniquement la partie "valeur" d'une ligne "clé = valeur, -- commentaire",
-- en conservant l'indentation, la clé et le commentaire tels quels.
function setValueOnLine(line, value)
	local beforeEq, afterEq = line:match("^(%s*[%a_][%w_]*%s*=)%s*(.*)$")
	if not beforeEq then return line end
	local comment = afterEq:match("%-%-.*$") or ""
	return beforeEq .. " " .. serializeScalar(value) .. (comment ~= "" and (", " .. comment) or ",")
end


-- Applique un ensemble {chemin.point = valeur} sur conf_mod.lua, en ne
-- touchant qu'aux lignes correspondantes, sans réordonner le reste du fichier.
local function applyUpdatesToFile(path, updates)
	local file = io.open(path, "r")
	if not file then
		print("[UpdateConfMod] impossible d'ouvrir " .. path)
		return false
	end

	local pathStack, outLines, applied = {}, {}, {}
	for line in file:lines() do
		local key = line:match("^%s*([%a_][%w_]*)%s*=")
		if key and line:match("=%s*{") then
			pathStack[#pathStack + 1] = key
			outLines[#outLines + 1] = line
		elseif key then
			local full = (#pathStack > 0 and (table.concat(pathStack, ".") .. "." .. key)) or key
			if updates[full] ~= nil then
				outLines[#outLines + 1] = setValueOnLine(line, updates[full])
				applied[full] = true
			else
				outLines[#outLines + 1] = line
			end
		else
			outLines[#outLines + 1] = line
			if line:match("^%s*}") and #pathStack > 0 then
				pathStack[#pathStack] = nil
			end
		end
	end
	file:close()

	local outFile = io.open(path, "w")
	if not outFile then
		print("[UpdateConfMod] impossible d'écrire " .. path)
		return false
	end
	outFile:write(table.concat(outLines, "\n"))
	outFile:close()

	return true, applied
end

-- Crée les tables roster / score d'un squad si elles manquent (valeurs d'un squad neuf,
-- identiques à UTIL_ResetCampaign). Ne touche jamais à une valeur déjà présente.
-- Retourne true si quelque chose a été créé (pour pouvoir le signaler dans le log).
function EnsureSquadRoster(unit)
	if type(unit) ~= "table" then return false end

	local repaired = false

	if type(unit.roster) ~= "table" then
		unit.roster = {}
		repaired = true
	end

	if unit.roster.ready == nil then
		unit.roster.ready = unit.number or 0				--number of airframes ready for operations
		repaired = true
	end
	if unit.roster.lost == nil then
		unit.roster.lost = 0								--number of airframes lost
		repaired = true
	end
	if unit.roster.damaged == nil then
		unit.roster.damaged = 0								--number of airframes damaged
		repaired = true
	end
	if unit.roster.trans == nil then
		unit.roster.trans = 0								--number of airframes transferred
		repaired = true
	end
	if unit.reserve and unit.roster.reserve == nil then
		unit.roster.reserve = unit.reserve
		repaired = true
	end

	if type(unit.score) ~= "table" then
		unit.score = {
			kills_air = 0,									--air kills
			kills_ground = 0,								--ground kills
			kills_ship = 0									--ship kills
		}
		repaired = true
	end

	return repaired
end


--=========================================================================
-- FUNC_File.lua : fonction LoadFileAndUpdate() COMPLETE, a remplacer telle quelle
-- dans FUNC_File.lua (de la ligne "function LoadFileAndUpdate(from)" jusqu'a son "end").
--
-- Seul ajout par rapport a la version precedente : le bloc marque
-- "formations wargame" dans la partie targetlist (voir commentaire sur place).
-- Tout le reste est identique, ligne pour ligne.
--=========================================================================

function LoadFileAndUpdate(from)

	if Debug.debug then print("START UTIL_Functions LoadFileAndUpdate() "..tostring(from).." /1/1/1/1/1/1/1///1/1 /1/1/1/1/1/1/1///1/1 /1/1/1/1/1/1/1///1/1 /1/1/1/1/1/1/1///1/1") end

    FromFile = "UTIL_Functions/LoadFileAndUpdate()" -- file name for debug

	----- unpack template mission file ----
	local minizip = require('minizip')

	local zipFile = minizip.unzOpen("Init/base_mission.miz", 'rb')

	zipFile:unzLocateFile('mission')
	local misStr = zipFile:unzReadAllCurrentFile()
	local misStrFunc = loadstring(misStr)()

	NameTheatreLower = string.lower(mission.theatre)
    NameTheatre = mission.theatre

	--util pour connaitre les warehouses utilisé lors du script DC_UpdateOOBGround.lua
	zipFile:unzLocateFile('warehouses')
	local warStr = zipFile:unzReadAllCurrentFile()
	local warStrFunc = loadstring(warStr)()

	FirstCheck_Id()
	CheckAll_Id()

	zipFile:unzClose()

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Data.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_DataMap.lua")

	IncludeOnce("UTIL_Data.lua")
	IncludeOnce("UTIL_DataMap.lua")

	if not oob_scen and Firstmission_flag then
		require("Active/oob_scen")
	end

	UpdateConfMod(nil, camp.date, "UTIL_Functions/LoadFileAndUpdate() "..debug.getinfo(1).currentline)


	--TODO risque de razer completement camp_init, pas glop, à revoir
	-- if Firstmission_flag then
		-- ModifiCampInit()
	-- end


	--****************************************************************************************
	--ajout automatique d'elements en cours de campagne: START
	--****************************************************************************************


	--********************************* targetlist ******************************************************
	dofile("Init/targetlist_init.lua")
	local targetlist_init = DeepCopy(targetlist)
	if not targetlist_init.blue[1] then
		TargetlistToNum(targetlist_init)
	end

	--formations wargame : elles appartiennent a DCE_Manager, qui les renomme a chaque generation
	--(RED_094_MECH -> RED_094_MECH_G2 -> _G3...). Un bloc present dans Init/targetlist_init.lua et
	--absent de Active/targetlist.lua n'est donc PAS un bloc manquant, c'est un bloc remplace : le
	--reinjecter ci-dessous recreerait un doublon portant le meme wargameFormationId que la version
	--a jour, et les deux se marcheraient dessus dans DC_UpdateWargame (positions imprevisibles).
	--On les retire de la copie de reference : en memoire seulement, le fichier Init n'est pas touche.
	--La premiere mission n'est pas concernee (l'Active y est une copie de l'Init).
	local nbWargameIgnored = 0
	for sideInit, targetsInit in pairs(targetlist_init) do
		if type(targetsInit) == "table" then
			for i = #targetsInit, 1, -1 do
				if type(targetsInit[i]) == "table" and targetsInit[i].wargameFormation then
					table.remove(targetsInit, i)
					nbWargameIgnored = nbWargameIgnored + 1
				end
			end
		end
	end
	if nbWargameIgnored > 0 then
		AddLog("LoadFileAndUpdate: "..nbWargameIgnored.." formation(s) wargame de targetlist_init ignoree(s) (gerees par DCE_Manager)")
	end

	targetlist = nil

	dofile("Active/targetlist.lua")
	if not targetlist.blue[1] then
		TargetlistToNum(targetlist)
	end

	local changes = CompareTargetLists(targetlist_init, targetlist)

	-- Afficher les résultats
	if Debug.debug then
		for _, added in ipairs(changes.added) do
			print("Added TargetList: Name:", added.data.name)
		end
	end
	-- for _, removed in ipairs(changes.removed) do
	-- 	print("Removed TargetList: Name:", removed.data.name)
	-- end

	-- Ajout des éléments manquants dans targetlist
	for _, added in ipairs(changes.added) do
		if not targetlist[added.side] then
			targetlist[added.side] = {}
		end
		-- Insérer l'élément à la fin de la table numérique
		table.insert(targetlist[added.side], added.data)
	end

	--patrouilles slaved : Init fait autorité sur ces 4 champs (DCE_Manager les modifie en cours de campagne).
	--CompareTargetLists n'ajoute que les cibles absentes, sans cette recopie Active garderait les anciennes valeurs.
	for sideInit, targetsInit in pairs(targetlist_init) do
		local activeByName = {}
		for _, t in pairs(targetlist[sideInit] or {}) do
			local name = t.titleName or t.name
			if name then activeByName[name] = t end
		end
		for _, tInit in pairs(targetsInit) do
			local name = tInit.titleName or tInit.name
			local tActive = name and activeByName[name]
			if tActive and (tInit.slaved or tActive.slaved) then
				tActive.slaved = tInit.slaved and DeepCopy(tInit.slaved)
				tActive.axis = tInit.axis
				tActive.threatAuto = tInit.threatAuto
				tActive.legLength = tInit.legLength
			end
		end
	end

	-- -- Suppression des éléments retirés de targetlist
	-- for _, removed in ipairs(changes.removed) do
	-- 	if targetlist[removed.side] then
	-- 		for i, target in ipairs(targetlist[removed.side]) do
	-- 			if target.name == removed.name then
	-- 				table.remove(targetlist[removed.side], i)
	-- 				break
	-- 			end
	-- 		end
	-- 	end
	-- end

	--********************************* camp_triggers ******************************************************
	-- Charger les fichiers de référence et de travail
	dofile("Init/camp_triggers_init.lua")
	local camp_triggers_init = camp_triggers

	if not IsSequentialTable(camp_triggers) then
    	camp_triggers = ConvertAlphaToNumeric(camp_triggers)
	end

	dofile("Active/camp_triggers.lua")

	-- Comparer les deux tables
	changes = CompareTableNumericTrigger(camp_triggers_init, camp_triggers)

	-- Afficher les résultats
	for _, added in ipairs(changes.added) do
		-- print("Added triggers: Name:", added.name)
	end
	for _, removed in ipairs(changes.removed) do
		-- print("Removed triggers: Name:", removed.name)
	end

	-- Ajouter les éléments manquants dans camp_triggers
	for _, added in ipairs(changes.added) do
		-- _affiche(added, "triggersAdded: ")
		table.insert(camp_triggers, added)
	end
	-- Supprimer les éléments retirés de camp_triggers
	for _, removed in ipairs(changes.removed) do
		for i, trigger in ipairs(camp_triggers) do
			if trigger.name == removed.name then
				table.remove(camp_triggers, i)
				break
			end
		end
	end



	--********************************* db_airbases ******************************************************
	-- Charger les fichiers de référence et de travail
	dofile("Init/db_airbases.lua")
	local db_airbases_init = db_airbases

	dofile("Active/db_airbases.lua")

	-- Comparer les deux tables
	changes = CompareTableAlphaNumeric(db_airbases_init, db_airbases)

	-- Afficher les résultats
	if Debug.debug then
		for _, added in ipairs(changes.added) do
			print("\nAdded db_airbases Name:", added.name)
		end
	end

	-- Ajouter les éléments manquants dans db_airbases
	for _, added in ipairs(changes.added) do
		db_airbases[added.name] = added.data
	end
	-- -- Supprimer les éléments retirés de db_airbases
	-- for _, removed in ipairs(changes.removed) do
	-- 	db_airbases[removed.name] = nil
	-- end


	--********************************* oob_air ******************************************************
	dofile("Init/oob_air_init.lua")
	local oob_air_init = oob_air

	dofile("Active/oob_air.lua")
	-- oob_air est maintenant la version active

	-- for sideN, side in pairs(DCS_Side) do
	for _, side in ipairs(DCS_Side) do
		if oob_air_init[side] and oob_air[side] then
			-- Construire un index par nom pour la table active
			local activeByName = {}
			for _, unit in pairs(oob_air[side]) do
				if unit.name then
					activeByName[unit.name] = true
				end
			end

			-- Parcourir les unités de l'init et ajouter celles absentes dans l'actif
			for _, unitInit in pairs(oob_air_init[side]) do
				if unitInit.name and not activeByName[unitInit.name] then

					-- crée roster et score d'un squad neuf (voir EnsureSquadRoster)
					EnsureSquadRoster(unitInit)

					-- Trouver le prochain index numérique libre
					local idx = #oob_air[side] + 1
					oob_air[side][idx] = unitInit
					if Debug.debug then print("Ajouté à oob_air["..side.."] : "..unitInit.name) end
				end
			end
		end
	end

	-- Réparation : un squad déjà présent dans Active/oob_air.lua mais sans roster (ajout manuel,
	-- ou écrit par un outil externe comme DCE_Manager) ferait planter DC_CampaignSettings.
	-- On crée ce qui manque avec les valeurs d'un squad neuf, et on le signale dans le log.
	-- Réparation : un squad déjà présent dans Active/oob_air.lua mais sans roster (ajout manuel,
	-- ou écrit par un outil externe comme DCE_Manager) ferait planter DC_CampaignSettings.
	-- On crée ce qui manque avec les valeurs d'un squad neuf, et on le signale UNE SEULE FOIS dans le log.
	local repairCount = { blue = 0, red = 0 }
	local repairNames = {}
	for repairSide, repairSquads in pairs(oob_air) do
		if type(repairSquads) == "table" then
			for repairN = 1, #repairSquads do
				if EnsureSquadRoster(repairSquads[repairN]) then
					repairCount[repairSide] = (repairCount[repairSide] or 0) + 1
					table.insert(repairNames, tostring(repairSquads[repairN].name))
				end
			end
		end
	end
	local repairTotal = #repairNames
	if repairTotal > 0 then
		if Debug.debug then print("LoadFileAndUpdate: roster/score manquants sur "..repairTotal.." squad(s) -> valeurs par defaut creees") end
		-- le detail (noms des squads) reste disponible en mode debug seulement
		if Debug.debug then
			print("LoadFileAndUpdate roster/score crees pour : "..table.concat(repairNames, ", "))
		end
	end


	--****************************************************************************************
	--ajout automatique d'elements en cours de campagne: FIN
	--****************************************************************************************



	-- Exécution du fichier s'il existe
	local testFile = "Init/various_table.lua"
	if FileExists(testFile) then
		dofile(testFile)
	else
		if TypeAlias then
			local _str = "TypeAlias = " .. TableSerialization(TypeAlias, 0)
			local _file = io.open("Init/various_table.lua", "w") or error("Failed to open debug file")
			_file:write(_str)
			_file:close()
		end
	end

	for planeType, value in PairsByKeys(Data_divers) do
		if value.playable then
			Playable_m[planeType] = true
		end
	end

	--si le joueur fait un saut temporel (via date dans conf_mod) on met a jour les fichiers de la campagne
	if not Firstmission_flag and TimeJump then
		if Debug.debug then
			print("UtilF jumpTime_C : "..tostring(TimeJump))
			_affiche(mission_ini.current_date, "mission_ini.current_date")
			_affiche(camp.date, "camp.date")
		end
		UpdateFilesAfterTimeJump()
	end



	--**************INITIALEMENT DANS MAIN_NextMission *****************************
	--**************INITIALEMENT DANS MAIN_NextMission *****************************
	require("Active/oob_ground")
	require("Init/conf_mod")

	-- Si Active/camp_ZoneSAR n'existe pas, on le crée, sinon on le charge
	local zoneSARFile = "../../../Missions/Campaigns/"..camp.title.."/Active/camp_ZoneSAR.lua"
	local f2 = io.open(zoneSARFile, "r")
	if f2 then
		f2:close()
		require("Active/camp_ZoneSAR")
	else
		camp_ZoneSAR = { blue = {}, red = {}, neutrals = {} }
	end

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_DataRadio.lua")
	IncludeOnce("UTIL_DataRadio.lua")

	--utilise ici le fichier Init/persistenceMP.lua s'il existe, pour facilité l'attribution des num tail/avion
	local persistPath = "../../../Missions/Campaigns/"..camp.title.."/Init/persistenceMP.lua"
	Try_dofile(persistPath)

	--reorganise la table PersistenceMP en fonction de la Task et rank
	if PersistenceMP then
		PersistenceMP_byTask = {}
		for pilotName, pilotData in pairs(PersistenceMP) do
			local task = pilotData.task or "Unknown"
			local rank = pilotData.rank or "Unknown"
			if pilotData.active then
				if not PersistenceMP_byTask[task] then
					PersistenceMP_byTask[task] = {}
				end
				if not PersistenceMP_byTask[task][rank] then
					PersistenceMP_byTask[task][rank] = {}
				end
				pilotData.name = pilotName
				PersistenceMP_byTask[task][rank] = pilotData
			end

		end
		-- s'assure que la renumerotation ne comporte pas de trou
		for task, ranks in pairs(PersistenceMP_byTask) do
			local newRanks = {}
			local rankIndex = 1
			for rank, pilotData in pairs(ranks) do
				newRanks[rankIndex] = pilotData
				rankIndex = rankIndex + 1
			end
			PersistenceMP_byTask[task] = newRanks
		end

	end

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_CampaignSettings.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Refpoints.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_AddPropAircraft.lua")
	Include("DC_CampaignSettings.lua")
	Include("DC_Refpoints.lua")
	Include("UTIL_AddPropAircraft.lua")

	 if Debug.debug then
        print("LOAD LoadFileAndUpdate() from " .. tostring(from))
    end

	--////////////////////////////////////////////////////////
	LoadModData("Mods", true)
	BuildLoadout()
	--////////////////////////////////////////////////////////

	CreateAircraftListInCampaign()

	--/////////////////////////////////////////////////////////////////////
	--/////////////////////////////////////////////////////////////////////

	InheritedFromProcessing()
	DataCompilation_DataDiscoveryA2()
	DataCompilation_TaskByPlane()

	Make_Db_Frequency()

	--remplit la table des frequences déjà utilisé dans la map ou les bases
	AssignedFrequencies()

	--supprime des mega grosse table DATA les info supperflue
	CleanDataDivers()

	if Debug.debug then

		camp_str = "Failures = " .. TableSerialization(Failures, 0)
		campFile = io.open("Debug/Failures.lua", "w") or error("Échec d'ouverture du fichier Failures")
		campFile:write(camp_str)
		campFile:close()

		camp_str = "CampaignAircraft = " .. TableSerialization(AircraftInCampaign, 0)
		campFile = io.open("Debug/AircraftInCampaign.lua", "w") or error("Échec d'ouverture du fichier Failures")
		campFile:write(camp_str)
		campFile:close()

		camp_str = "AircraftCampaignBySide = " .. TableSerialization(AircraftCampaignBySide, 0)
		campFile = io.open("Debug/AircraftCampaignBySide.lua", "w") or error("Échec d'ouverture du fichier Failures")
		campFile:write(camp_str)
		campFile:close()
	end

	Check_TaskPossibleByPlane()

	-- print('campDate A '..camp.date.year)

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Time.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_MoonPhase.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Weather.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_NavalEnvironment.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateSAR.lua")
	Include("DC_Time.lua")
	Include("UTIL_MoonPhase.lua")
	Include("DC_Weather.lua")
	Include("DC_NavalEnvironment.lua")
	Include("DC_UpdateSAR.lua")

	Include("DC_UpdateWargame.lua")

	-- print('campDate B '..camp.date.year)

	CommonRanges = DCE_FindCommonRadioRanges()	--get common radio range for all planes in campaign

	local file_str = "CommonRanges = " .. TableSerialization(CommonRanges, 0)			--make a string
	local file_File = io.open("Debug/Radio_CommonRanges.lua", "w") or error("Failed to open debug EWR_UtilDebug file")
	file_File:write(file_str)													--save new data
	file_File:close()

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_ThreatEvaluation.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateTargetlist.lua")
	Include("ATO_ThreatEvaluation.lua")
	Include("DC_UpdateTargetlist.lua")


	CheckAll_Id()
	if Debug.debug then print ("Lancement VIA UTIL_Fonction F 4884 (LoadFileAndUpdate)") end

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_CheckTriggers.lua")
	Include("DC_CheckTriggers.lua")

	if not camp.boundary then
		--creation des borders
		GetBoundary()
	end
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateTargetlist.lua")
	Include("DC_UpdateTargetlist.lua")

	if Debug.debug then print ("Lancement VIA UTIL_Fonction G 5690 (LoadFileAndUpdate)") end
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_CheckTriggers.lua")
	Include("DC_CheckTriggers.lua")


	if Debug.debug then print('campDate E '..camp.date.year) end
	--**************INITIALEMENT DANS MAIN_NextMission *****************************
	--**************INITIALEMENT DANS MAIN_NextMission *****************************

	if Debug.debug then print("FIN UTIL_Functions LoadFileAndUpdate()  /2222222222222222222222222222222222") end



end



--=========================================================================
-- ModifiCampInit
-- Recale Init/camp_init.lua sur la référence UTIL_REF_camp_init.lua (REF_camp) :
--   - REF_camp fait autorité sur la liste des variables valides, leur ordre
--     et leurs commentaires/tags @ui
--   - une variable présente dans REF_camp ET dans le local : on garde la
--     valeur locale, jamais celle de la référence
--   - une variable présente dans REF_camp mais absente du local : on prend
--     la valeur par défaut de la référence
--   - une variable locale absente de REF_camp : soit elle est connue comme
--     devant être portée vers conf_mod.lua (table MIGRATE_TO_CONFMOD),
--     soit elle est obsolète et supprimée
--=========================================================================


local REF_PATH = IncludeResolve("UTIL_REF_camp_init.lua")
if not REF_PATH then
	print("[ModifiCampInit] UTIL_REF_camp_init.lua introuvable (racine testée : " .. MOD_PATH .. ")")
end
local CAMP_INIT_PATH  = "Init/camp_init.lua"
local CONF_MOD_PATH   = "Init/conf_mod.lua"

local LOCAL_ROOT_NAME = "camp"
local REF_ROOT_NAME   = "REF_camp"

-- Anciennes variables qui ont pu traîner dans camp_init.lua et qui doivent
-- être reversées dans conf_mod.lua plutôt que simplement supprimées.
-- Table extensible : ajouter une entrée suffit, pas besoin de toucher au moteur.
local MIGRATE_TO_CONFMOD = {
	["weather.trend"]        = "mission_ini.weather.trend",
	["weather.variance"]     = "mission_ini.weather.variance",
	["weather.refTemp"]      = "mission_ini.weather.refTemp",
	["weather.instability"]  = "mission_ini.weather.instability",
	["weather.windActivity"] = "mission_ini.weather.windActivity",
	["weather.winDirection"] = "mission_ini.weather.winDirection",
}
--
-- Aplatit une table imbriquée en {["a.b.c"] = valeur}. Un tableau-liste
-- (v[1] existe) est traité comme une feuille, pas aplati plus loin.
local function flatten(t, prefix, out)
	out = out or {}
	for k, v in pairs(t) do
		local path = prefix and (prefix .. "." .. tostring(k)) or tostring(k)
		if type(v) == "table" and v[1] == nil then
			flatten(v, path, out)
		else
			out[path] = v
		end
	end
	return out
end

function serializeScalar(v)
	if type(v) == "string" then return string.format("%q", v) end
	return tostring(v)
end



-- Porte les variables retrouvées vers conf_mod.lua (une seule responsabilité :
-- ce fichier, dans son propre format, avec la même technique de substitution).
function PortLegacyFieldsToConfMod(path, portable)
	local byPath = {}
	for _, migration in ipairs(portable) do byPath[migration.toPath] = migration.value end

	local file = io.open(path, "r")
	if not file then
		-- print("[PortLegacyFieldsToConfMod] impossible d'ouvrir " .. path)
		return false
	end

	local pathStack, outLines = {}, {}
	for line in file:lines() do
		local key = line:match("^%s*([%a_][%w_]*)%s*=")
		if key and line:match("=%s*{") then
			pathStack[#pathStack + 1] = key
			outLines[#outLines + 1] = line
		elseif key then
			local full = (#pathStack > 0 and (table.concat(pathStack, ".") .. "." .. key)) or key
			if byPath[full] ~= nil then
				outLines[#outLines + 1] = setValueOnLine(line, byPath[full])
				-- print("[ModifiCampInit] porté vers conf_mod : " .. full)
			else
				outLines[#outLines + 1] = line
			end
		else
			outLines[#outLines + 1] = line
			if line:match("^%s*}") and #pathStack > 0 then
				pathStack[#pathStack] = nil
			end
		end
	end
	file:close()

	local out = io.open(path, "w")
	if not out then
		-- print("[PortLegacyFieldsToConfMod] impossible d'écrire " .. path)
		return false
	end
	out:write(table.concat(outLines, "\n"))
	out:close()
	return true
end




function ModifiCampInit()

	-- Journal écrit dans Debug/ModifiCampInit.log (la console peut être cachée quand DCE_Manager pilote)
	local logLines = {}
	local function log(msg)
		logLines[#logLines + 1] = tostring(msg)
		-- print("[ModifiCampInit] " .. tostring(msg))
	end
	local function flushLog()
		local f = io.open("Debug/ModifiCampInit.log", "w")
		if f then
			f:write(table.concat(logLines, "\n") .. "\n")
			f:close()
		end
	end

	local function run()

		-- résolu à l'appel (et non au chargement du fichier) : MOD_PATH est alors définitif
		local refPath = IncludeResolve("UTIL_REF_camp_init.lua")
		log("MOD_PATH = " .. tostring(MOD_PATH))
		log("pathScriptsMod = " .. tostring(pathScriptsMod) .. " | VersionPackageICM = " .. tostring(VersionPackageICM))
		log("REF utilisé = " .. tostring(refPath))
		log("camp_init cible = " .. CAMP_INIT_PATH)

		if not refPath then
			log("ERREUR : UTIL_REF_camp_init.lua introuvable, rien n'est modifié")
			return false
		end

		local REF_camp, refErr = loadDataFile(refPath, REF_ROOT_NAME)
		if not REF_camp then log("ERREUR " .. tostring(refErr)) return false end

		local camp, campErr = loadDataFile(CAMP_INIT_PATH, LOCAL_ROOT_NAME)
		if not camp then log("ERREUR " .. tostring(campErr)) return false end

		local refFile = io.open(refPath, "r")
		if not refFile then log("ERREUR impossible d'ouvrir " .. refPath) return false end

		local localFlat   = flatten(camp, nil, {})
		local visited     = {}
		local pathStack   = {}
		local skippingList = false
		local outLines    = {}

		local function currentPath()
			return table.concat(pathStack, ".")
		end

		local isRootLine = true -- traite la toute première ligne "REF_camp = {" à part

		for line in refFile:lines() do

			local key = line:match("^%s*([%a_][%w_]*)%s*=")

			if isRootLine and key == REF_ROOT_NAME then
				-- la ligne d'ouverture porte le nom de la référence (REF_camp) ;
				-- on la réécrit avec le nom réellement utilisé dans camp_init.lua (camp)
				outLines[#outLines + 1] = line:gsub("^(%s*)" .. REF_ROOT_NAME, "%1" .. LOCAL_ROOT_NAME)
				isRootLine = false

			elseif skippingList then
				-- on saute les lignes d'exemple d'une liste déjà régénérée
				if line:match("^%s*}") then
					outLines[#outLines + 1] = line
					pathStack[#pathStack] = nil
					skippingList = false
				end

			elseif key and line:match("=%s*{") then
				-- ouverture d'une sous-table
				pathStack[#pathStack + 1] = key
				outLines[#outLines + 1] = line

				-- ne régénère que si la donnée locale à ce chemin est un vrai
				-- tableau-liste ; sinon ce n'est qu'un conteneur (ex: pictureBrief
				-- au-dessus de blue/red), on continue la récursion normalement
				local path = currentPath()
				visited[path] = true
				local values = localFlat[path]
				if type(values) == "table" and values[1] ~= nil then
					local indent = (line:match("^(%s*)") or "") .. "\t"
					for _, picName in ipairs(values) do
						outLines[#outLines + 1] = indent .. serializeScalar(picName) .. ","
					end
					skippingList = true
				end

			elseif key then
				-- ligne "clé = valeur, -- commentaire"
				local path = currentPath() ~= "" and (currentPath() .. "." .. key) or key
				visited[path] = true
				local value = localFlat[path]
				outLines[#outLines + 1] = (value ~= nil) and setValueOnLine(line, value) or line

			else
				outLines[#outLines + 1] = line
				if line:match("^%s*}") and #pathStack > 0 then
					pathStack[#pathStack] = nil
				end
			end
		end
		refFile:close()

		-- variables locales absentes de REF_camp : à porter, ou obsolètes
		local portable = {}
		for path, value in pairs(localFlat) do
			if not visited[path] then
				local target = MIGRATE_TO_CONFMOD[path]
				if target then
					portable[#portable + 1] = { fromPath = path, toPath = target, value = value }
				else
					log("variable obsolète supprimée : " .. path)
				end
			end
		end

		local outFile = io.open(CAMP_INIT_PATH, "w")
		if not outFile then log("ERREUR impossible d'écrire " .. CAMP_INIT_PATH) return false end
		outFile:write(table.concat(outLines, "\n"))
		outFile:close()
		log("OK : " .. #outLines .. " lignes écrites dans " .. CAMP_INIT_PATH)
		log("code_loadout dans la REF : " .. tostring(REF_camp.code_loadout ~= nil) .. " | valeur locale conservée : " .. tostring(localFlat["code_loadout"]))

		if #portable > 0 then
			PortLegacyFieldsToConfMod(CONF_MOD_PATH, portable)
		end

		-- NE PAS faire dofile(CAMP_INIT_PATH) ici : ça écraserait la variable
		-- globale "camp" (état vivant de campagne : mission en cours, date, etc.)
		-- avec le template de départ de campagne. Init/camp_init.lua a été
		-- réécrit sur disque ci-dessus, c'est suffisant : il sera relu au
		-- prochain BAT_FirstMission. Ici on ne veut RIEN en mémoire.
		return true
	end

	local ok, result = pcall(run)
	if not ok then
		log("ERREUR Lua : " .. tostring(result))
		result = false
	end
	flushLog()
	return result
end



--=========================================================================
-- UpdateConfMod(setWeather, setDate, from)
--
--   setWeather : table optionnelle, ex: { trend = 20, refTemp = 15 }
--                seules les clés fournies sont modifiées.
--   setDate    : table optionnelle, ex: { day = 12, month = 8, year = 1996 }
--                mêmes règles que setWeather.
--   from       : chaîne libre indiquant l'origine de l'appel
--                ("trigger", "user", "missionGeneration"...) — sert
--                uniquement au log/traçabilité, aucune restriction de
--                droits n'est appliquée selon cette valeur pour l'instant.
--=========================================================================
local function dateToNumber(d)
    return (d.year or 0) * 10000 + (d.month or 0) * 100 + (d.day or 0)
end



function UpdateConfMod(setWeather, setDate, from)

    from = from or "unknown"

    if not setWeather and not setDate then
        -- if Debug.debug then print("[UpdateConfMod] appel depuis '" .. from .. "' sans rien à changer, ignoré") end
        return true
    end

    local updates = {}

    if setWeather then
        for field, value in pairs(setWeather) do
            updates["mission_ini.weather." .. field] = value
            -- if Debug.debug then print("[UpdateConfMod][" .. from .. "] weather." .. field .. " -> " .. tostring(value)) end
        end
    end

    if setDate then

        setDate.setDateInNextMission = false

        -- date proposée = date actuelle + les champs fournis
        local newDate = {
            day   = setDate.day   or camp.date.day,
            month = setDate.month or camp.date.month,
            year  = setDate.year  or camp.date.year,
        }

        if dateToNumber(newDate) < dateToNumber(camp.date) then
			if Debug.debug then
				print("[UpdateConfMod][" .. from .. "] REFUS date : "
					.. string.format("%04d-%02d-%02d", newDate.year, newDate.month, newDate.day)
					.. " antérieure à "
					.. string.format("%04d-%02d-%02d", camp.date.year, camp.date.month, camp.date.day)
					.. " -> changement de date ignoré, le reste est appliqué")
			end
        else
            camp.date = newDate

            for field, value in pairs(setDate) do
                updates["mission_ini.current_date." .. field] = value
                -- if Debug.debug then print("[UpdateConfMod][" .. from .. "] current_date." .. field .. " -> " .. tostring(value)) end
            end
        end
    end

    -- la date a pu être refusée et il n'y avait rien d'autre : plus rien à écrire
    if next(updates) == nil then
        -- if Debug.debug then print("[UpdateConfMod][" .. from .. "] aucune mise à jour à écrire") end
        return true
    end

    local ok, applied = applyUpdatesToFile(CONF_MOD_PATH, updates)
    if not ok then
        -- if Debug.debug then print("[UpdateConfMod][" .. from .. "] échec de l'écriture de " .. CONF_MOD_PATH) end
        return false
    end

    -- clés demandées mais introuvables dans conf_mod.lua (avertissement visible seulement en mode debug)
    if Debug.debug then
        for path in pairs(updates) do
            if not applied[path] then
                print("[UpdateConfMod][" .. from .. "] AVERTISSEMENT : clé introuvable dans conf_mod.lua : " .. path)
            end
        end
    end

    -- Le dofile ci-dessous recrée entièrement la table Debug avec les valeurs
    -- par défaut du fichier conf_mod.lua, ce qui écraserait une activation
    -- runtime du mode debug (touche "+") lors des cycles de génération suivants.
    -- On sauvegarde donc l'état courant et on le réapplique juste après.
    local savedDebugMode         = Debug.debug
    local savedAfficheFlight     = Debug.AfficheFlight

    dofile(CONF_MOD_PATH) -- recharge mission_ini en mémoire avec les nouvelles valeurs

    Debug.debug        = savedDebugMode
    Debug.AfficheFlight = savedAfficheFlight

    return true
end



function ShowBugsWindows()
	if not Debug.debug then return end
		--recherche Debug/BugList.lua
		--cette maniere de chercer la presence d un fichier evite un plantage
	local fileName = "Debug/BugList.lua"
	local testPath = io.open(fileName, "r")
	if testPath ~= nil then
		io.close(testPath)

		if DCEM_MachineMode then
			-- Piloté par DCE_Manager (fenêtre cachée) : pas de notepad, on envoie le contenu
			-- de BugList via des marqueurs lus par ScriptsModRunner_Form (onglet "Debug log")
			print("##DCEM_BUGLIST_START##")
			if BugList and type(BugList) == "table" then
				for i = 1, #BugList do
					print("##DCEM_BUGLISTITEM##" .. tostring(BugList[i]))
				end
			end
			print("##DCEM_BUGLIST_END##")
		else
			os.execute('start "BugList" "notepad.exe" "Debug/BugList.lua"')
		end
	end
end

--=========================================================================
-- A AJOUTER A LA FIN DE FUNC_File.lua
--
-- Classement du dossier Debriefing\ en un sous-dossier par mission :
--     Debriefing\Mission_01\DebriefEvents 1.lua
--     Debriefing\Mission_03\NAM-Blue 22.7_ongoing__03.miz  ...
-- Les noms de fichiers restent inchanges.
--
-- DEBRIEF_SUBFOLDERS = false  -> retour a l'ancien rangement a plat.
--
-- L'ancien rangement a plat est migre automatiquement, une seule fois par
-- session, au premier appel de DebriefFilePath(). Rien n'est jamais ecrase
-- ni supprime : un fichier dont la destination existe deja reste en place.
-- Compte rendu dans Debug/Debriefing_Migration.txt (seulement s'il y a eu
-- quelque chose a deplacer ou une erreur).
--=========================================================================

DEBRIEF_SUBFOLDERS = true

local debriefFolderDone = {}
local debriefMigrationDone = false

local function DebriefFolder(n)
	return "Debriefing/Mission_" .. string.format("%02d", n)
end

local function DebriefMkdir(folder)
	if debriefFolderDone[folder] then return end
	debriefFolderDone[folder] = true
	local winFolder = string.gsub(folder, "/", "\\")
	pcall(os.execute, 'mkdir "' .. winFolder .. '" >nul 2>&1')
end

-- Range les anciens fichiers a plat dans leur sous-dossier Mission_NN.
local function DebriefMigrateOldLayout()
	if debriefMigrationDone then return end
	debriefMigrationDone = true

	local ok, pipe = pcall(io.popen, 'dir /b /a-d "Debriefing" 2>nul')
	if not ok or not pipe then return end

	local files = {}
	for rawLine in pipe:lines() do
		local line = string.gsub(rawLine, "[\r\n]+$", "")
		if line ~= "" then files[#files + 1] = line end
	end
	pipe:close()

	local patterns = {
		"^DebriefEvents (%d+)%.lua$",
		"^Debriefing (%d+)%.txt$",
		"^DebriefTracks (%d+)%.txt$",
		"^.+_first__(%d+)%.miz$",
		"^.+_ongoing__(%d+)%.miz$",
	}

	local log = {}
	for _, name in ipairs(files) do
		local n
		for _, pat in ipairs(patterns) do
			n = string.match(name, pat)
			if n then break end
		end
		if n then
			local folder = DebriefFolder(tonumber(n))
			DebriefMkdir(folder)
			local src = "Debriefing/" .. name
			local dst = folder .. "/" .. name
			if FileExists(dst) then
				log[#log + 1] = "IGNORE (destination existe deja) : " .. src
			else
				local moved, err = os.rename(src, dst)
				if moved then
					log[#log + 1] = "OK : " .. src .. " -> " .. dst
				else
					log[#log + 1] = "ECHEC : " .. src .. " -> " .. dst .. " (" .. tostring(err) .. ")"
				end
			end
		end
	end

	if #log > 0 then
		local f = io.open("Debug/Debriefing_Migration.txt", "a")
		if f then
			f:write("---- " .. os.date("%Y-%m-%d %H:%M:%S") .. " ----\n")
			f:write(table.concat(log, "\n") .. "\n")
			f:close()
		end
	end
end

-- Renvoie le chemin (relatif au dossier de campagne) d'un fichier de debriefing.
--   n        : numero de mission (nil -> reste a plat dans Debriefing/)
--   fileName : nom du fichier, inchange par rapport a l'ancien systeme
function DebriefFilePath(n, fileName)
	if not DEBRIEF_SUBFOLDERS or not n then
		return "Debriefing/" .. fileName
	end
	DebriefMigrateOldLayout()
	local folder = DebriefFolder(n)
	DebriefMkdir(folder)
	return folder .. "/" .. fileName
end

