--To evaluate the DCS debrief.log, update the campaign status files/OOBs, generate a Debriefing and initiate generation of next campaign mission
--Initiated by MissionEnd.lua running from within DCS

io.stdout:setvbuf("no")

-- Vrai uniquement quand ce script est piloté par DCE_Manager (variable posée par
-- ProcessConsoleBridge.Start côté C#). Sert à activer la ligne technique
-- ##DCEM_DEBRIEFTEXT_PATH## en fin de debrief, invisible/inutile en DOS direct.
DCEM_MachineMode = (os.getenv("DCEM_MACHINE_MODE") == "1")

------------------------------------------------------------------------------------------------------- 
if not versionDCE then versionDCE = {} end
versionDCE["DEBRIEF_Master.lua"] = "1.17.137"
-------------------------------------------------------------------------------------------------------

FromFile = "DEBRIEF_Master.lua"																	-- file name for debug

BugList = BugList or {}
Playable_m = {}
AcceptedMission = false
MissionInstance = 0
TimeAlreadyAdded = false
MissionAccepted = nil

Briefing_status = ""																		--text string to be added to next briefing (status reports are amended for each mission generation attempt until mission is succesfully generated)
Briefing_oob_text_red = ""																	--text string to be added to next briefing (red repair and reinforcements)
Briefing_oob_text_blue = ""																	--text string to be added to next briefing (blue repair and reinforcements)
Briefing_text = ""
PlayerSide = nil

-- ============================================================================
-- DEBUG DE LA BOUCLE DE GENERATION
-- Pourquoi : quand une generation echoue, il faut pouvoir dire en une seconde
-- si le passage suivant a VRAIMENT rejoue MAIN_NextMission.lua, ou s'il a
-- tourne a vide en reaffichant l'etat du passage precedent.
-- Mettre GenTrace.actif = false pour retrouver exactement l'affichage d'origine.
-- ============================================================================
GenTrace = {
	actif   = true,                        --false = plus aucune ligne [GEN] dans la console
	fichier = "Debug/Generation_Loop.log", --nil = pas d'ecriture disque
	passe   = 0,
	empreinte = nil,                       --identite de la table Playability_criterium
	chrono  = 0,
}

--vide le fichier de trace au demarrage du process
if GenTrace.fichier then
	local f = io.open(GenTrace.fichier, "w")
	if f then f:close() end
end

function GenPrint(msg)
	if not GenTrace.actif then return end
	local ligne = "[GEN] "..tostring(msg)
	print(ligne)
	if GenTrace.fichier then
		local f = io.open(GenTrace.fichier, "a")
		if f then
			f:write(ligne.."\n")
			f:close()
		end
	end
end

--compte ce qui se trouve reellement dans la table ATO (tous camps confondus)
function GenCountATO()
	local packages, vols, avions = 0, 0, 0
	if type(ATO) ~= "table" then
		return packages, vols, avions
	end
	for _, listePackages in pairs(ATO) do
		if type(listePackages) == "table" then
			for _, paquet in pairs(listePackages) do
				if type(paquet) == "table" then
					packages = packages + 1
					for _, volsDuRole in pairs(paquet) do
						if type(volsDuRole) == "table" then
							for _, vol in pairs(volsDuRole) do
								if type(vol) == "table" then
									vols = vols + 1
									avions = avions + (tonumber(vol.number) or 0)
								end
							end
						end
					end
				end
			end
		end
	end
	return packages, vols, avions
end

--compte les entrees d'une table quelconque (index numeriques ou non)
function GenCount(t)
	if type(t) ~= "table" then return 0 end
	local n = 0
	for _ in pairs(t) do n = n + 1 end
	return n
end

--liste compacte des criteres de jouabilite reellement atteints
function GenCriteriaOK()
	if type(Playability_criterium) ~= "table" then
		return "(table absente)"
	end
	local ok = {}
	for _, crit in ipairs(Playability_criterium) do
		if crit.value then
			ok[#ok + 1] = crit.key
		end
	end
	if #ok == 0 then
		return "aucun"
	end
	return table.concat(ok, ", ")
end

--a appeler JUSTE AVANT de (re)jouer MAIN_NextMission.lua
function GenPassStart()
	GenTrace.passe = GenTrace.passe + 1
	GenTrace.chrono = os.clock()
	GenTrace.empreinte = tostring(Playability_criterium)

	GenPrint("---------------------------------------------------------------")
	GenPrint("PASSE "..GenTrace.passe.."   (MissionInstance = "..tostring(MissionInstance)..")")
	GenPrint("  avant : PlayerFlight = "..tostring(PlayerFlight)
		.." | TaskRefused = "..tostring(TaskRefused)
		.." | camp.time = "..tostring(camp and camp.time))
end

--a appeler JUSTE APRES avoir (re)joue MAIN_NextMission.lua
function GenPassEnd()
	local duree = os.clock() - GenTrace.chrono
	local empreinte = tostring(Playability_criterium)

	--Playability_criterium est recree a chaque execution de ATO_Generator_C_Core.lua.
	--Si l'adresse de la table n'a pas bouge, c'est que le generateur n'a pas tourne du tout.
	if GenTrace.passe > 1 and empreinte == GenTrace.empreinte then
		GenPrint("  !! ALERTE : le generateur n'a PAS ete rejoue a cette passe.")
		GenPrint("  !! Playability_criterium est la meme table qu'au passage precedent ("..empreinte..").")
		GenPrint("  !! Cause habituelle : IncludeOnce() au lieu de Include() sur un fichier rejouable.")
	end

	local packages, vols, avions = GenCountATO()

	GenPrint(string.format("  apres : ATO = %d package(s), %d vol(s), %d avion(s)   [%.2f s]",
		packages, vols, avions, duree))
	GenPrint("  apres : PlayerFlight = "..tostring(PlayerFlight)
		.." | EndCampaign = "..tostring(EndCampaign)
		.." | StopBug = "..tostring(StopBug))
	GenPrint("  suivi : PlayerAssignFailure = "..GenCount(PlayerAssignFailure)
		.." | DraftProgress = "..GenCount(DraftProgress)
		.." | escortRejectReasons = "..GenCount(escortRejectReasons))
	GenPrint("  criteres joueur atteints : "..GenCriteriaOK())

	--Controle croise : GeneratorPass est incremente dans ATO_Generator_A_Debug.lua.
	--S'il reste bloque alors que le numero de passe augmente, ce sont les fichiers
	--ATO_Generator_* qui ne sont pas rejoues (IncludeOnce quelque part en amont).
	GenPrint("  moteur : GeneratorPass = "..tostring(GeneratorPass)
		.." (doit valoir "..GenTrace.passe..")")
end

local function acceptMission()
	local m
	repeat
		print("Actual time(DebriefMaster A): " .. FormatTime(camp.time, "hh:mm") .. ", " .. camp.date.day .. "." .. camp.date.month .. "." .. camp.date.year .. ".\n")

		print("\n\n Night or Day ? : "..Daytime)													-- info day or not
		if DCEM_MachineMode then
			print("##DCEM_DAYNIGHT##"..tostring(Daytime))
		end

		if DCEM_MachineMode then
			print("##DCEM_TIME##"..FormatTime(camp.time, "hh:mm").."|"..camp.date.day.."."..camp.date.month.."."..camp.date.year)
		end

		if DCEM_MachineMode then
            print("##DCEM_PROMPT##acceptmission")
        end
        print("\n\nAccept Mission ?:")
        print("a - Accept mission")
        print("s - Skip mission")

		m = string.lower(tostring(io.stdin:read() or ""))

		if m == "d" then
			--CORRECTIF : ouvrir le fichier debug ne doit pas accepter la mission a la place
			--du joueur. On reboucle, comme dans BAT_SkipMission/BAT_FirstMission, au lieu
			--de "return true" immediatement.
			os.execute('start "Debug" "notepad++.exe" "Debug/debugFlight' .. '.txt"')
		elseif m ~= "a" and m ~= "s" then
			print("\nInvalid entry.\n")
		end
	until m == "a" or m == "s"

	TaskRefused = (m == "s")
	MissionAccepted = (m == "a")
	return MissionAccepted
end

-- Convertit les tasks longues en codes courts lisibles console
local function taskToShort(task)

	local taskMap = {
		["Strike"] = "STR",
		["Escort"] = "ESC",
		["CAP"] = "CAP",
		["Intercept"] = "INT",
		["Fighter Sweep"] = "FS",
		["SEAD"] = "SD",
		["Anti-ship Strike"] = "ASH",
		["Runway Attack"] = "RW",
		["SAR"] = "SAR",
		["CSAR"] = "CSAR",
	}

	return taskMap[task] or task
end


-- Construit la liste compacte des tasks dispo pour un squadron
local function buildTaskString(playableFlight)

	local tasks = {}

	if playableFlight.task then
		tasks[#tasks + 1] = taskToShort(playableFlight.task)
	end

	-- évite doublons
	local already = {}
	local result = {}

	for i = 1, #tasks do
		if not already[tasks[i]] then
			already[tasks[i]] = true
			result[#result + 1] = tasks[i]
		end
	end

	return table.concat(result, " ")
end

-- Tronque une chaine à une longueur fixe pour affichage console
local function fitString(txt, maxLen)

	txt = tostring(txt or "")

	if string.len(txt) <= maxLen then
		return txt
	end

	if maxLen <= 3 then
		return string.sub(txt, 1, maxLen)
	end

	return string.sub(txt, 1, maxLen - 3).."..."
end

-- random seed -----
local seed = os.time() -- Récupérer un timestamp en secondes
math.randomseed(seed)  -- Initialiser le générateur pseudo-aléatoire

--load functions
dofile("Init/conf_mod.lua")

--load mission export files
local testNamePath = "camp_status.lua"
local testPath = io.open(testNamePath, "r")
if testPath == nil then
	local txt = "DEBUG_DebriefMission is a utility that allows you to resume the script at the end of a mission\
	But it needs the temporary mission end files, which are not present here.\
	\
	These files have not been written because:\
	- the path does not match (path.bat) \
	- or sanitizeModule is not disabled (DCE_MissionScript_Mod)\
	- or these files have been deleted by a new mission generation.\
	"
	print(txt)
	print("DCE debug")
	if not DCEM_MachineMode then
		os.execute 'pause'
	end
	if DCEM_MachineMode then
		os.exit(1)
	else
		os.exit()
	end
end

local logExport = loadfile("MissionEventsLog.lua")()											--mission events log
local scenExport = loadfile("scen_destroyed.lua")()												--destroyed scenery objects
local campExport = loadfile("camp_status.lua")()
Mission_LL_Positions = nil
local SARExport

local ll_PositionsExport = (loadfile("Mission_LL_Positions.lua") or function() return {} end)()

--camp full type A
dofile("Active/camp_status.lua")

if campL then
	--merge camp full and camp light
	for k,v in pairs(camp) do
		for kk,vv in pairs(campL) do
			if k == kk then
				v = vv
			end
		end	
	end	

	-- add keys from campL that are not in camp
	for kk,vv in pairs(campL) do
		if not camp[kk] then
			camp[kk] = vv
		end
	end
end

--zoneSAR = {
local zoneSARFile = "zoneSAR.lua"
testPath = io.open(zoneSARFile, "r")																--cette maniere de chercher la presence d un fichier evite un plantage
if testPath ~= nil then																					--check si le fichier existe dans ScriptsMod
	io.close(testPath)
	SARExport = loadfile("zoneSAR.lua")()														--zoneSAR
end


VersionPackageICM = camp.VersionPackageICM

if not VersionPackageICM or VersionPackageICM == nil then										-- modification M35.d version ScriptsMod
	VersionPackageICM = os.getenv('VersionPackageICM')											-- modification M35.c version ScriptsMod
end


dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Include.lua")
IncludeOnce("UTIL_Functions.lua")
--wargame airlift : livraisons de la mission -> Active/wargame_logistics_result.lua (lu par DCE_Manager)
--Les livraisons sont lues dans MissionEventsLog.lua (global "events", chargee plus haut) : entrees type = "airlift delivery"
--ecrites en mission par DCE_Airlift.lua dans CustomLog. Aucune entree = 0 kg partout.
--Le resultat est calcule ici mais ECRIT seulement apres acceptation du debrief (voir branche "y" plus bas).
WgAirResult = nil
do
	local wgAir = campL and campL.wargame_airlift
	if wgAir then
		local result = { mission = campL.mission, deliveries = {}, air = {} }

		for _, z in ipairs(wgAir.zones or {}) do
			result.air[z.slot] = 0
		end

		local nEv = 0
		if type(events) == "table" then
			for _, ev in ipairs(events) do
				if type(ev) == "table" and ev.type == "airlift delivery" and ev.slot then
					local kg = tonumber(ev.kg) or 0
					table.insert(result.deliveries, { slot = ev.slot, side = ev.side, kg = kg, by = ev.by, group = ev.group, t = ev.t })
					result.air[ev.slot] = (result.air[ev.slot] or 0) + kg
					nEv = nEv + 1
				end
			end
		end
		print("DEBRIEF wargame airlift: "..nEv.." livraison(s) lue(s) dans MissionEventsLog")

		WgAirResult = result
	end
end

-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Functions.lua")

--TODO ceci ne fonctionne pas
-- recherche tjs pourquoi on ne passe pas du 15 au 16
-- puis pourquoi on n'a pas les nouvelles cibles du 16

--TODO UpdateConfMod utile?
-- UpdateConfModSuite(nil, nil, "DEBRIEF_Master "..debug.getinfo(1).currentline)

--load status file to be updated
require("Active/oob_ground")																	--load ground oob
require("Active/oob_air")																		--load air oob


--affiche le type d'avion selectionné et son squadrons M55_a
local playerInfo = {
	planeBat = "",
	squadBat = "",
	countryBat = "",
	sideBAT = "",
}

-- playerSide = ""
local n_player = 0
for side, squadTL in PairsByKeys(oob_air) do
	for squad_n, squad in PairsByKeys(squadTL) do
		if squad.player then
			playerInfo.planeBAT = squad.type
			playerInfo.squadBAT = squad.name
			playerInfo.countryBAT = squad.country
			playerInfo.sideBAT = side
			n_player = n_player + 1
		end
	end
end
PlayerSide = playerInfo.sideBAT
if n_player > 1 then
	print("Warning: more than one player squadron found in OOB.")
	os.execute 'pause'
end

-- Exécution du fichier s'il existe
local testFile = "Init/various_table.lua"
if FileExists(testFile) then
    dofile(testFile)
end

require("Active/clientstats")																	--load clientstats

--camp_ZoneSAR = {
zoneSARFile = "Active/camp_ZoneSAR.lua"
testPath = io.open(zoneSARFile, "r")																--cette maniere de chercer la presence d un fichier evite un plantage
if testPath ~= nil then																					--check si le fichier existe dans ScriptsMod
	io.close(testPath)
	require("Active/camp_ZoneSAR")																--zoneSAR
end


--ne pas supprimer, utile pour le fichier statsevaluation
dofile("Active/db_airbases.lua")
dofile("Active/targetlist.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Data.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_DataMap.lua")

IncludeOnce("UTIL_Data.lua")
IncludeOnce("UTIL_DataMap.lua")


----*********** create and view Debriefing file for mission ********************************************
----*********** create and view Debriefing file for mission ********************************************
--run log evaluation and status updates
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DEBRIEF_StatsEvaluation.lua")
IncludeOnce("DEBRIEF_StatsEvaluation.lua")
dofile("Active/oob_scen.lua")
--il faut laisser cette ligne, sinon le double appel crée un pb de alive_last
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateTargetlist.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DEBRIEF_Text.lua")														--In this script the actual text is created. Script loaded after oob modifications above have been made.
IncludeOnce("DC_UpdateTargetlist.lua")
IncludeOnce("DEBRIEF_Text.lua")
IncludeOnce("DEBRIEF_ExportMap.lua")


local debriefFilePath = DebriefFilePath(tonumber(camp.mission), "Debriefing " .. camp.mission .. ".txt")

local debriefFile = io.open(debriefFilePath, "w") or error("Failed to open debug file")
debriefFile:write(Debriefing)																	--write Debriefing text into file (variable Debriefing comes from DEBRIEF_Text.lua)
debriefFile:close()

if DCEM_MachineMode then
	print("##DCEM_DEBRIEFTEXT_PATH##"..debriefFilePath)
else
	os.execute('start "Debriefing" "notepad.exe" "' .. debriefFilePath .. '"')	--open the Debriefing file with notepad
end


ResetUnitClient()
ResetBaseHumain()

local showVersion = VersionPackageICM

local changelogPath = "../../../ScriptsMod."..VersionPackageICM.."/UTIL_Changelog.lua"
local f = io.open(changelogPath, "r")
if f then
	f:close()
	dofile(changelogPath)
	if versionDCE and versionDCE["UTIL_Changelog.lua"] then
		showVersion = showVersion.." ("..versionDCE["UTIL_Changelog.lua"]..")"
	elseif versionDCE and versionDCE["UTIL_Changelog.txt"] then
		showVersion = showVersion.." ("..versionDCE["UTIL_Changelog.txt"]..")"
	end
end

-- for baseName, base in pairs(db_airbases) do
if Debug.debug then
	local foundN = 0
	local foundX = 0
	if camp.RunwayLife then
		for baseN, base in pairs(camp.RunwayLife) do
			if db_airbases[base.name] then
				foundN = foundN + 1

				if not base.pointVec3 then
					_affiche(base "base")
				end

				if db_airbases[base.name].x == base.pointVec3.x  then
					foundX = foundX + 1
				else
					-- print("DebriefMaster : "..tostring(base.name).." foundX incorrect DCE "..tostring(db_airbases[base.name].x).." DCS "..tostring(base.point.x))
				end
			else
				print("DebriefMaster : "..tostring(base.name).." not found in db_airbases")
			end
		end
	end
end



if VersionPackageICM then
	print("============================================================================================================================")
	print(" DCE CAMPAIGN GENERATOR")
	print(" "..tostring(camp.title).."   |   "..tostring(camp.version))
	print("============================================================================================================================")
	print()
	print(" Script : "..tostring(showVersion))
	print()
	print(" Player Aircraft : "..tostring(playerInfo.planeBAT))
	print(" Squadron         : "..tostring(playerInfo.squadBAT))
	print(" Country          : "..tostring(playerInfo.countryBAT))
	print()
	print(" Debug Mode       : "..(Debug.debug and "ENABLED" or "DISABLED"))
	print("============================================================================================================================")
	print()

	if DCEM_MachineMode then
		print("##DCEM_HEADER##"..tostring(camp.title).."|"..tostring(camp.version).."|"..tostring(playerInfo.planeBAT).."|"..tostring(playerInfo.squadBAT).."|"..tostring(playerInfo.countryBAT).."|"..(Debug.debug and "DEBUG ON" or ""))
	end

else
	print("= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =")
end

	--===================================================================================
	-- Ecran N 00 Choix accept result mission or not	
--ask for input to save results 

if Debug.debug or mission_ini.backupAllMissionFiles then

	local filesName = {
		"MissionEventsLog.lua",
		"scen_destroyed.lua",
		"camp_status.lua",
		"zoneSAR.lua",
		"Mission_LL_Positions.lua",
		"flightTrack.lua"
	}

	-- Créer le répertoire "mission_0n" s'il n'existe pas
	local folderName =  "Debug\\mission_" .. string.format("%02d", camp.mission)

	os.execute('md "' .. folderName .. '" > nul 2>&1') -- Utilise `md` pour Windows	
	for fileN, fileName in pairs(filesName) do
		local sourcePath = "..\\" ..camp.title .."\\".. fileName
		-- Copier fileName dans folderName
		local destinationPath = folderName .. "\\" .. fileName
		os.execute('copy "' .. sourcePath .. '" "' .. destinationPath ..  '" > nul 2>&1') -- Utilise `copy`		
	end
end

if DCEM_MachineMode then
	print("##DCEM_PROMPT##debriefaccept")
end
print("\nAccept mission results? y(es)/n(o):\n")						--ask for user confirmation


local input

repeat
	input = io.stdin:read()
	input = string.lower(input)
	if input == "y" or input == "yes" or input == "n" or input == "no" then
		break
	else
		print("\n\nInvalid entry. Respond with y(es) or n(o):\n")
	end
until input == "y" or input == "yes" or input == "n" or input == "no"

print("\n\n")

if input == "y" or input == "yes" then

		--wargame airlift : le debrief est accepte, on ecrit le resultat pour DCE_Manager
	if WgAirResult then
		local wgOut = io.open("Active/wargame_logistics_result.lua", "w")
		if wgOut then
			wgOut:write("wargame_logistics_result = " .. TableSerialization(WgAirResult, 0))
			wgOut:close()
		else
			print("DEBRIEF wargame airlift: ecriture impossible de Active/wargame_logistics_result.lua")
		end
	end
	
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/MAIN_AcceptMission.lua")
	IncludeOnce("MAIN_AcceptMission.lua")

else

	--delete mission export files
	if not Debug.debug then
		os.remove("MissionEventsLog.lua")	--DISABLE FOR DEBUG
		os.remove("scen_destroyed.lua")		--DISABLE FOR DEBUG
		os.remove("camp_status.lua")		--DISABLE FOR DEBUG
		os.remove("zoneSAR.lua")			--DISABLE FOR DEBUG
		os.remove("Mission_LL_Positions.lua")			--DISABLE FOR DEBUG
		os.remove("flightTrack.lua")
	end
	os.exit()

end
	--===================================================================================
	-- Ecran N 0 Choix next campaign mission	
--ask for input to save results and continue with campaign or disregard the last mission

if DCEM_MachineMode then
	print("##DCEM_PROMPT##yesno::Generate next mission?")
end
print("\nGenerate next campaign mission? y(es)/n(o):\n")				--ask for user confirmation

-- input
local choix1

SinglePlayer = false
if Multi == nil then
	Multi =
	{
		NbGroup = 0,
	}
end																						--user input

repeat
	input = io.stdin:read()
	input = string.lower(input)
	if input == "y" or input == "yes" or input == "n" or input == "no" then
		break
	else
		print("\n\nInvalid entry. Respond with y(es) or n(o):\n")
	end
until input == "y" or input == "yes" or input == "n" or input == "no"

print("\n\n")

if input == "y" or input == "yes" then

	repeat
		local tabIndex01 = {
			["s"] = true,
			["d"] = true,

			["df"] = true,

			["c"] = true,

			["n"] = true,
			["t"] = true,


			["y"] = true,
			["z"] = true,
			-- ["w"] = true,--ne pas le mettre pour renouveller un choix possible
		}

		repeat
			--===================================================================================
			-- Ecran N 1 Choix entre Single ou Multiplayer
			--===================================================================================

			print("--------------------------------------------------------------")
			print(" Generate next campaign mission")
			print("--------------------------------------------------------------")
			print()
			print(" [S] Singleplayer")
			-- print()
			-- print(" [C] Change aircraft type")
			-- print()
			print(" [T] Multiplayer by Target")
			print(" [N] Multiplayer by NATO package")
			-- print()
			-- print(" [O] Tools / CampaignMaker")
			print()

			choix1 = io.stdin:read()
			choix1 = string.lower(choix1)

			--[[ DEPRECATED (remplacé par les checkboxes Debug/AfficheFlight dans DCE_Manager, lues depuis conf_mod.lua)
			-- Détection du mode debug : activation avec "+", désactivation avec "-"
			if string.find(choix1, "%+") then
				Debug.debug = true
				Debug.AfficheFlight = true
				print("Debug mode activated. Logs will be more detailed and mission generation will not stop for player flight assignment issues.")
				choix1 = string.gsub(choix1, "%+", "")   -- Retirer tous les points
			elseif string.find(choix1, "%-") then
				Debug.debug = false
				Debug.AfficheFlight = false
				print("Debug mode deactivated.")
				choix1 = string.gsub(choix1, "%-", "")   -- Retirer tous les tirets
			end
			--]]

			--===================================================================================
			-- "T Multiplayer by choice of (T)arget \n"..
			-- "N multiplayer by choice of (N)ATO".."\n"..
			--===================================================================================

			if choix1 == "n" or choix1 == "t"  then
				if choix1 == "t"  then

			--===================================================================================
			-- Ecran N°2 Selection du Target 
			--===================================================================================

				-- UpdateFilesAfterTimeJump()

				-- Fonction pour afficher le menu de sélection du camp
				local function selectCamp()
					print("\n--- Select Coalition ---")
					print("1. targets in the RED camp")
					print("2. targets in the BLUE camp")
					print("3. Exit")

					local choice
					repeat
						io.write("\nEnter your choice (1-3): ")
						choice = tonumber(io.stdin:read())
					until choice == 1 or choice == 2 or choice == 3

					if choice == 1 then return "blue"
					elseif choice == 2 then return "red"
					else
						print("Exiting selection.")
						return nil
					end
				end

				-- Fonction pour afficher le menu de sélection de la mission
				local function selectMissionType()
					print("\n--- Select Mission Type ---")
					print("1. Standard targets (Strike's, Runway Attack)")
					print("2. Rescue mission (SAR/CSAR)")
					print("3. Back to coalition selection")

					local choice
					repeat
						io.write("\nEnter your choice (1-3): ")
						choice = tonumber(io.stdin:read())
					until choice == 1 or choice == 2 or choice == 3

					return choice
				end

				-- Fonction pour afficher les cibles standard (Strike, Runway Attack)
				local function showStandardTargets(targetlist, targetSide)
					local eniSide = DCS_ENI_Side[targetSide]

					--CORRECTIF : texte joueur en anglais, aligne sur BAT_SkipMission.lua/BAT_FirstMission.lua
					--(convention : commentaires en francais, texte joueur en anglais).
					print("\n--- Select a target located in the camp "..eniSide.." ---")
					if DCEM_MachineMode then
						print("##DCEM_PROMPT##targetlist")
					end

					-- Trier la table par priorité
					table.sort(targetlist[targetSide], function(a, b)
						return a.priority > b.priority
					end)

					local tabIndex = {}
					local Ckey = 0

					for key, target in ipairs(targetlist[targetSide]) do
						if target.inactive ~= true and target.ATO
						and (string.find(target.task, "Strike") or target.task == "Runway Attack" or target.task == "CAP" or target.task == "Fighter Sweep" or target.task == "Transport")
						and target.type ~= "Ejected Pilot"
						then
							Ckey = key
							io.write(Ckey.." "..eniSide.." "..tostring(target.titleName).."  "..tostring(target.alive).."%  X"..tostring(target.priority).."\n")
							tabIndex[Ckey] = target

							if DCEM_MachineMode then
								print("##DCEM_TARGET##"..Ckey.."|"..eniSide.."|"..tostring(target.titleName).."|"..tostring(target.alive).."|"..tostring(target.priority))
							end
						end
					end

					return tabIndex
				end

				-- Fonction pour afficher les cibles de type CSAR (pilotes éjectés)
				local function showCSARTargets(targetlist, targetSide)
					local eniSide = DCS_ENI_Side[targetSide]
					print("\n--- Select the pilot to be rescued, who has fallen into the "..eniSide.." side  ---")
					if DCEM_MachineMode then
						print("##DCEM_PROMPT##targetlist")
					end
					local tabIndex = {}
					-- local Ckey = 0

					-- Trier la table par priorité
					table.sort(targetlist[targetSide], function(a, b)
						return a.priority > b.priority
					end)

					for key, target in ipairs(targetlist[targetSide]) do
						if not target.inactive and target.ATO and (target.task == "CSAR" or target.task == "SAR") then
							-- Ckey = key
							local mgrsInfo = target.MGRS_Chute_1km or target.MGRS_Chute or 0
							io.write(key.." "..tostring(target.titleName).." "..tostring(mgrsInfo).."\n")
							tabIndex[key] = target

							if DCEM_MachineMode then
								print("##DCEM_CSARTARGET##"..key.."|"..tostring(target.titleName).."|"..tostring(mgrsInfo))
							end
						end
					end

					return tabIndex
				end

				-- Fonction principale pour la sélection des cibles
				local function selectTarget(targetlist)
					local targetSide = selectCamp()
					if not targetSide then return end -- Quitter si l'utilisateur choisit "Exit"

					local missionChoice = selectMissionType()

					local tabIndex = {}
					if missionChoice == 1 then
						tabIndex = showStandardTargets(targetlist, targetSide)
					elseif missionChoice == 2 then
						tabIndex = showCSARTargets(targetlist, targetSide)
					else
						return selectTarget(targetlist) -- Retourner au choix du camp
					end

					if next(tabIndex) == nil then
						print("\nNo available targets for this selection.")
						return
					end

					-- Sélection de la cible spécifique
					
					repeat
						io.write("\nEnter target number: ")
						input = tonumber(io.stdin:read())
						if not input or not tabIndex[input] then
							print("\nInvalid entry. Please enter a valid target number.")
						end
					until input and tabIndex[input]

					local selectedTarget = tabIndex[input]
					Multi.Target = Multi.Target or {}
					Multi.Target[targetSide] = selectedTarget.titleName

					print("\nSelected Target: "..selectedTarget.titleName)
				end

				-- Exécution de la sélection
				selectTarget(targetlist)

				io.write( "\n")
			end	--if choix1 == "t"  then

				--===================================================================================
				-- Ecran N°3 Selection nb of Flight
				--===================================================================================
				repeat
					print("Select number of Flight :\n")
					if DCEM_MachineMode then
						print("##DCEM_PROMPT##flightcount")
					end
					input = tonumber(io.stdin:read())
					if (input == nil or input == "") then input = 999 end
					if  (input >= 1 and  input <= 10) then
						Multi.NbGroup = input
					else
						print("\nInvalid entry.\n")
					end
				until   (input >= 1 and  input <= 10)

				--===================================================================================
				-- Ecran N°4 Selection du type d'avion Multiplayer	
				--===================================================================================
				local tabIndex = {}
				for i = 1 , Multi.NbGroup do
					local ExPlaneA = ""
					local stopLoop = false
					for nSide , oob_airSide in PairsByKeys(oob_air) do														--pour afficher l'exemple de selection du premier avion présenté
						for m , unit in PairsByKeys(oob_airSide) do
							if Playable_m[unit.type] and unit.inactive ~= true and not stopLoop then
								ExPlaneA = unit.type
								stopLoop = true
							end
						end
					end

					-- print("Choose your aircraft type for Flight n°"..i)
					-- print("(number of aircraft) (type of aircraft) (type of mission)")
					-- print("example for (4 "..ExPlaneA..": Escort): 4ae or 4AE")

					print("Select your flight:")
					if DCEM_MachineMode then
						print("##DCEM_PROMPT##flightcompose")
					end
					print("Format: [1-8 aircraft][ID][Task code]")
					print("Example: 4de = 4 aircraft, ID d, Escort mission")
					print()

					print("Task codes:")
					print("STR=Strike  ESC=Escort  CAP=CAP  INT=Intercept")
					print("FS=FighterSweep  SD=SEAD  ASH=AntiShip  RW=Runway")
					print("SAR=SAR  CSAR=CSAR")
					print()

					if not Multi.Group then Multi.Group= {} end
					if not Multi.Group[i] then Multi.Group[i]= {} end

					local playable_type = {}
					local seen = {}
					local tasks = {}
					local ti = 65 																						--char(65) == a
					local tabTaskAvailable = {}

					-- parse toutes les unités et rempli le tab tabTaskAvailable pour etre sur de proposer toutes les task proposé active 
					for nSide , oob_airSide in PairsByKeys(oob_air) do
						-- print() print(nSide..":")
						for m, unit in PairsByKeys(oob_airSide) do
							if Playable_m[unit.type] and unit.inactive ~= true then

								tabTaskAvailable[nSide] = tabTaskAvailable[nSide] or {}

								table.insert(tabTaskAvailable[nSide], {
									name = unit.name,
									type = unit.type,
									base = unit.base,
									tasks = {},
								})

								for taskStr, nbool in PairsByKeys(oob_air[nSide][m].tasks) do
									if nbool then
										taskStr = tostring(taskStr)
										table.insert(tabTaskAvailable[nSide][#tabTaskAvailable[nSide]]["tasks"],taskStr)
									end
								end

							end
						end
					end

					-- display le tableau des choix d'avion et de task
					local tabBug = {}

					for nSide, units in pairs(tabTaskAvailable) do
						print() print(nSide..":")

						--sort units par la key units.type
						table.sort(units, function(a, b)
							return a.type < b.type
						end)


						for unitN, unit in ipairs(units) do

							local indexStringType = string.lower(string.char(ti))

							playable_type[indexStringType] = playable_type[indexStringType] or {}
							playable_type[indexStringType]["type"] = unit.type
							playable_type[indexStringType]["side"] = nSide
							playable_type[indexStringType]["base"] = unit.base
							playable_type[indexStringType]["unitName"] = unit.name

							local shortTasks = {}
							local displayTasks = {}
							local machineTasks = {}

							for _, taskStr in PairsByKeys(unit.tasks) do

								if TabTask[taskStr] then

									shortTasks[#shortTasks + 1] = taskToShort(taskStr)

									displayTasks[#displayTasks + 1] =
										taskToShort(taskStr)
										.."("
										..string.lower(TabTask[taskStr])
										..")"

									machineTasks[#machineTasks + 1] =
										taskToShort(taskStr)
										..":"
										..string.lower(TabTask[taskStr])
								end
							end

							local shortTaskText = table.concat(displayTasks, " ")

							local line =
								string.format(
									"%-3s %-12s %-19s %-15s %s",
									indexStringType,
									fitString(unit.type, 12),
									fitString(AliasBaseName(unit.base), 19),
									fitString(unit.name, 15),
									-- shortTasks
									shortTaskText
								)

							if DCEM_MachineMode then
								-- Ligne technique pour DCE_Manager (capture automatique) : ne pas supprimer.
								-- Format : ##DCEM_AC##side|id|type|base|squadron|CODE1:x,CODE2:y,...
								print("##DCEM_AC##"..nSide.."|"..indexStringType.."|"..unit.type.."|"..unit.base.."|"..unit.name.."|"..table.concat(machineTasks, ","))
							else
								print(line)
							end

							for taskN, taskStr in PairsByKeys(unit.tasks) do

								if TabTask[taskStr] then

									tabIndex[tostring(1)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(2)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(3)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(4)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(5)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(6)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(7)..indexStringType..TabTask[taskStr]] = true
									tabIndex[tostring(8)..indexStringType..TabTask[taskStr]] = true

								elseif string.lower(taskStr) ~= "spotter" then

									table.insert(tabBug, taskStr)

								end
							end


							ti = ti+1
						end
					end

					io.write( "\n")

					if next(tabBug) == nil then
						-- print("La table est vide.")
					else
						for _, bug in ipairs(tabBug) do
							print("Bug with: "..bug)
						end
					end
					--===================================================================================
					-- Ecran N°5 Selection Nombre d'avion Multiplayer
					--===================================================================================
					repeat
						input = string.lower(io.stdin:read())
						if tabIndex[input] then

							Multi.Group[i] = Multi.Group[i] or {}

							Multi.Group[i].NbPlane = tonumber(string.sub (input, 1, 1))

							local inputTyp = tostring(string.sub (input, 2, 2))
							Multi.Group[i].PlaneType = playable_type[inputTyp].type
							Multi.Group[i].side = playable_type[inputTyp].side
							Multi.Group[i].base = playable_type[inputTyp].base
							Multi.Group[i].unitName = playable_type[inputTyp].unitName
							
							local result = SetUnitClient(playable_type[inputTyp].unitName)
							if not result then 
								AddLog("BatSM ECHEC to SetUnitClient() || "..playable_type[inputTyp].unitName.." || "..AliasBaseName(tostring(playable_type[inputTyp].base)))
							end

							local inputTsk = tostring(string.sub (input, 3, 4))
							Multi.Group[i].task = TabTask[inputTsk]

						else
							print("\nInvalid entry.\n")
						end
					until tabIndex[input]

					io.write( "\n")

					--========================= affiche le choix du joueurs
					print(" -------------------------------------------------------> Building your different Flight: ")
					for k=1, i do
						print(" -------------------------------------------------------> "
						..Multi.Group[k].NbPlane
						.." "..Multi.Group[k].PlaneType
						.." ("..Multi.Group[k].side ..")"
						.." "..Multi.Group[k].task
						.." "..AliasBaseName(Multi.Group[k].base)
					)
					end
					io.write( "\n")

				end
				--===================================================================================
				-- Ecran N°6 SinglePlayer
				--===================================================================================

			elseif choix1 == "s" then
				SinglePlayer = true
				local result = SetBaseHumain(playerInfo.baseBAT)
				if not result then 
					AddLog("BatFM ECHEC	 to set HumanBase " ..tostring(playerInfo.baseBAT))
				end
			elseif choix1 == "d" then
				SinglePlayer = true
				SingleWithDServer = true
				SingleWithDServerAiAir = true

			elseif choix1 == "df" then
				SinglePlayer = true
				SingleWithDServer = true
				elseif choix1 == "c" then
					-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_ChangePlane.lua")
					--Include (et non IncludeOnce) : le joueur peut revenir sur cet ecran
					--plusieurs fois de suite, le fichier doit etre rejoue a chaque fois.
					Include("UTIL_ChangePlane.lua")
				end

		until tabIndex01[choix1]

		--==========================================================

		--generate next campaign mission

		--==========================================================
		-- WARGAME : avant de generer la mission suivante, DCE_Manager joue le tour du front
		-- (pertes, combat, replis, avance). Seulement quand DCE_Manager pilote le script.
		if os.getenv("DCEM_MACHINE_MODE") == "1" then
			-- 1. le fichier doit refleter l'etat courant (resultats du debriefing deja integres)
			local tgtFile = io.open("Active/targetlist.lua", "w") or error("Failed to open targetlist.lua")
			tgtFile:write("targetlist = " .. TableSerialization(targetlist, 0))
			tgtFile:close()

			-- 2. DCE_Manager travaille sur le fichier, puis repond "ok" (ou "skip" en cas d'erreur)
			print("##DCEM_PROMPT##wargame")
			io.stdout:flush()
			local wargameAnswer = io.stdin:read()
			print("Wargame turn : " .. tostring(wargameAnswer))

			-- 3. on relit le fichier : DCE_Manager a pu retirer, deplacer ou poser des formations
			if wargameAnswer == "ok" then
				dofile("Active/targetlist.lua")
				if targetlist and targetlist.blue and not targetlist.blue[1] then TargetlistToNum(targetlist) end

				-- flags d'objectif atteint posés par le wargame (un nom par ligne)
				local fFlags = io.open("Active/wargame_flags.txt", "r")
				if fFlags then
					for line in fFlags:lines() do
						local name = line:match("^%s*(.-)%s*$")
						if name ~= "" then
							camp.flag = camp.flag or {}
							if name:sub(1, 1) == "-" then
								camp.flag[name:sub(2)] = nil
								print("Wargame flag cleared : " .. name:sub(2))
							else
								camp.flag[name] = true
								print("Wargame flag : " .. name)
							end
						end
					end
					fFlags:close()
				end
			end
		end

		PlayerFlight = false																		--variable to control mission generation loop
		Briefing_oob_text_red = Briefing_oob_text_red .. FormatTime(camp.time, "hh:mm") .. ", " .. tostring(camp.date.day) .. "." .. tostring(camp.date.month) .. "." .. tostring(camp.date.year).. ".\n"
		Briefing_oob_text_blue = Briefing_oob_text_blue .. FormatTime(camp.time, "hh:mm") .. ", " .. tostring(camp.date.day) .. "." .. tostring(camp.date.month) .. "." .. tostring(camp.date.year).. ".\n"

		repeat
			print("Generating Next Mission.\n")

			MissionInstance = MissionInstance + 1															--count the number of times the mission is generated
			if DCEM_MachineMode then
				print("##DCEM_CYCLE##"..tostring(MissionInstance))
			end
			
			--OPTION (une ligne, commentable) : chaque passe doit etre jugee sur elle-meme.
			--Sans ce reset, une passe qui ne genere aucun vol joueur herite du PlayerFlight
			--de la passe precedente et part quand meme dans acceptMission().
			PlayerFlight = false

			--mode degrade : a partir de la 5e tentative infructueuse, on assouplit portee/
			--firepower pour le draft du joueur plutot que de ne rien lui proposer (cf
			--ATO_Generator_A_Debug.lua / ATO_Generator_C_Core.lua).
			RelaxGeneration = (MissionInstance >= 5)

			GenPassStart()

			--CORRECTIF : IncludeOnce() ne rejoue PAS le fichier au 2e appel.
			--MAIN_NextMission.lua doit etre REJOUE a chaque tour de boucle, comme le
			--faisait le dofile() d'origine, sinon les passes suivantes tournent a vide
			--(aucun avion genere, meme affichage d'erreur repete a l'identique).
			-- dofile("../../../ScriptsMod."..VersionPackageICM.."/MAIN_NextMission.lua")			--generate next mission
			if type(Include) == "function" then
				Include("MAIN_NextMission.lua")
			else
				--filet de securite si UTIL_Include est une vieille version sans Include()
				GenPrint("  !! Include() introuvable, repli sur dofile()")
				dofile("../../../ScriptsMod."..VersionPackageICM.."/MAIN_NextMission.lua")
			end

			GenPassEnd()

			AcceptedMission = false

			if EndCampaign or camp.endCampaign then 																			-- debug01.b EndMission
				local EndInfo
				if EndCampaign == nil then
					EndInfo = camp.endCampaign
				else
					EndInfo = EndCampaign
				end
				print("\n This campaign is a ".. tostring(EndInfo).."  \nEND OF THE CAMPAIGN, SEE THE BRIEFING IN THE MISSION..\n")					-- end of camapaign
				break
			elseif Multi.NbGroup >= 1 and PlayerFlight then
				if acceptMission() then
					ShowBugsWindows()
					BackupFilesMission()
					print("\nMultiplayerCampaign Next mission generated.\n")								--confirmation text
					break
				end
			elseif SinglePlayer and PlayerFlight then														--mission has a player flight
				if acceptMission() then
					ShowBugsWindows()
					BackupFilesMission() 
					print("\nNext mission generated.\n")													--confirmation text
					break
				end
			elseif StopBug then																			--mission has a player flight
				print("\n\n StopBug .\n")																--confirmation text
				break
			elseif MissionInstance == 50 then														--no player flight could be assigned in 50 tries, stop it
				print("Mission Generation Error. No eligible player flight in 50 attempts. Start a new campaign.\n\n")
				if DCEM_MachineMode then
					print("##DCEM_OUTCOME##FAILED|Mission Generation Error. No eligible player flight in 50 attempts. Start a new campaign.")
				end
				break
			else																				--no player flight could be assigned, advance time and try again

				--CORRECTIF : ce bloc reimplementait a la main (et de maniere obsolete, via
				--Playability_criterium) l'affichage deja fait par PrintPlayerRejectionSP()/
				--PrintPlayerRejectionMP() dans ATO_Generator_A_Debug.lua, utilise par
				--BAT_FirstMission.lua et BAT_SkipMission.lua. PrintPlayerRejectionMP() appelle
				--deja CheckAssignments() en interne, inutile de le refaire ici.
				if SinglePlayer then
					PrintPlayerRejectionSP()
				else
					PrintPlayerRejectionMP()
				end

				GenPrint("  echec de la passe "..GenTrace.passe..", nouvelle tentative...")

				os.execute 'timeout /t 4'

			end


			if showVersion then
				print("============================================================================================================================")
				print(" DCE CAMPAIGN GENERATOR")
				print(" "..tostring(camp.title).."   |   "..tostring(camp.version))
				print("============================================================================================================================")
				print()
				print(" Script : "..tostring(showVersion))
				print()
				print(" Player Aircraft : "..tostring(playerInfo.planeBAT))
				print(" Squadron         : "..tostring(playerInfo.squadBAT))
				print(" Country          : "..tostring(playerInfo.countryBAT))
				print()
				print(" Debug Mode       : "..(Debug.debug and "ENABLED" or "DISABLED"))
				print("============================================================================================================================")
				print()

				if DCEM_MachineMode then
					print("##DCEM_HEADER##"..tostring(camp.title).."|"..tostring(camp.version).."|"..tostring(playerInfo.planeBAT).."|"..tostring(playerInfo.squadBAT).."|"..tostring(playerInfo.countryBAT).."|"..(Debug.debug and "DEBUG ON" or ""))
				end

			else
				print("= = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = = =")
			end


		until 1 == 2

		break

	until 1 == 2

	if not DCEM_MachineMode then
		os.execute 'pause'
	end


else
	-- camp.waitingNextGen = true

	----- convert tables back to strings for insertion into content files -----
	local cmpStr = "camp = " .. TableSerialization(camp, 0)
	local cmpFile = io.open("Active/camp_status.lua", "w") or error("Failed to open debug file")
	cmpFile:write(cmpStr)
	cmpFile:close()

end

if not Debug.debug then
	--delete mission export files
	os.remove("MissionEventsLog.lua")	--DISABLE FOR DEBUG
	os.remove("scen_destroyed.lua")		--DISABLE FOR DEBUG
	os.remove("camp_status.lua")		--DISABLE FOR DEBUG
	os.remove("zoneSAR.lua")			--DISABLE FOR DEBUG
	os.remove("Mission_LL_Positions.lua")			--DISABLE FOR DEBUG
	os.remove("flightTrack.lua")
end

if DCEM_MachineMode then
	os.exit(0)
else
	os.exit()
end