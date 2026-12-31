--To generate a new mission file. Unzips template mission, defines content of next missions and packs a new mission file
--Initiated by Debrief_Master.lua, BAT_FirstMission.lua or BAT_RedoMission.lua
-------------------------------------------------------------------------------------------------------

----- MESURE MEMOIRE (etape 2 : on mesure seulement, rien d'autre ne change) -----
-- Ecrit des lignes [MEM] dans la console ET dans Debug/Memory.log (ligne par ligne : le fichier survit a un plantage).
-- Utile a CHAQUE passe, planteuse ou non : on compare les passes entre elles.
--   MemMark("texte")      une ligne : memoire Lua utilisee, ecart depuis la ligne precedente
--   MemSnapshot("texte")  nettoyage complet (GC) puis : dechets liberes, memoire de luae.exe, plus gros globaux
-- Reglages dans MemTrace (actif = false coupe tout).
if not MemTrace then
	MemTrace = {
		actif   = false,				--false = plus aucune ligne [MEM]
		fichier = "Debug/Memory.log",	--log DEDIE a la memoire (uniquement des lignes [MEM]) ; nil = pas d'ecriture disque
		console = true,					--false = rien dans la console, tout reste dans le fichier
		top     = 12,					--nb de gros globaux listes dans un snapshot (0 = pas de liste, plus rapide)
		systeme = true,					--lit aussi la memoire de luae.exe (commande Windows tasklist)
		tickEvery = 100,				--MemTick() ecrit une ligne tous les N appels (suivi de la boucle du generateur)
		limiteObjets = 1500000,			--MemSize/MemProbe : on arrete de compter apres N objets (le comptage lui-meme consomme de la memoire)
		gcPause = nil,					--nil = reglage Lua par defaut (200). Essai : 100 = le ramasse-miettes se declenche plus tot (voir etape 2)
		passe   = 0,
		ticks   = 0,
		dernierSys = 0,
		dernier = 0,					--derniere valeur mesuree (Ko), pour l'ecart
		pic     = 0,					--plus haute valeur vue dans la passe (Ko)
		picLabel = "",
	}

	if MemTrace.gcPause then
		collectgarbage("setpause", MemTrace.gcPause)
	end

	--vide le fichier au demarrage du process (les passes suivantes completent)
	if MemTrace.fichier then
		local f = io.open(MemTrace.fichier, "w")
		if f then f:close() end
	end
end

do
	local function mo(ko)
		return string.format("%.1f", ko / 1024)
	end

	--estimation en octets d'une table et de tout ce qu'elle contient (cycles geres par "vus")
	local function taille(racine, vus)
		local total = 0
		local pile = { racine }
		local n = 1
		local nbObjets = 0
		local tronque = false

		while n > 0 do
			if nbObjets > MemTrace.limiteObjets then
				tronque = true
				break
			end
			local t = pile[n]
			pile[n] = nil
			n = n - 1
			total = total + 56								--l'en-tete d'une table
			nbObjets = nbObjets + 1

			for k, v in pairs(t) do
				total = total + 40							--une entree
				for _, x in ipairs({ k, v }) do
					local tx = type(x)
					if tx == "table" then
						if not vus[x] then
							vus[x] = true
							n = n + 1
							pile[n] = x
						end
					elseif tx == "string" then
						if not vus[x] then
							vus[x] = true
							total = total + 24 + #x
							nbObjets = nbObjets + 1
						end
					elseif tx == "function" then
						total = total + 32
					end
				end
			end
		end

		return total, tronque
	end

	--liste les plus gros globaux (estimation : un sous-tableau partage n'est compte que pour le 1er global rencontre)
	local function topGlobaux(nbMax)
		local vus = {}
		for _, nom in ipairs({ "_G", "package", "string", "table", "math", "os", "io", "debug", "coroutine", "MemTrace" }) do
			if type(_G[nom]) == "table" then vus[_G[nom]] = true end
		end

		local noms = {}
		for nom, valeur in pairs(_G) do
			if type(valeur) == "table" and not vus[valeur] then
				table.insert(noms, nom)
			end
		end
		table.sort(noms, function(a, b) return tostring(a) < tostring(b) end)		--ordre fixe : resultats comparables d'une passe a l'autre

		local liste = {}
		local somme = 0
		for _, nom in ipairs(noms) do
			if not vus[_G[nom]] then
				vus[_G[nom]] = true
				local o = taille(_G[nom], vus)
				somme = somme + o
				table.insert(liste, { nom = tostring(nom), octets = o })
			end
		end
		table.sort(liste, function(a, b) return a.octets > b.octets end)

		MemLine(string.format("   plus gros globaux (estimation, total des globaux ~ %s Mo) :", mo(somme / 1024)))
		for i = 1, math.min(nbMax, #liste) do
			MemLine(string.format("   %2d. %-30s ~ %8s Mo", i, liste[i].nom, mo(liste[i].octets / 1024)))
		end
	end

	--memoire de luae.exe vue par Windows (Ko), ou nil. Plusieurs luae : on garde le plus gros.
	local function memSysteme()
		if not MemTrace.systeme then return nil end
		local p = io.popen('tasklist /FI "IMAGENAME eq luae.exe" /FO CSV /NH 2>nul')
		if not p then return nil end

		local meilleur
		for ligne in p:lines() do
			local dernier = string.match(ligne, '"([^"]*)"%s*$')		--derniere colonne : "123 456 Ko"
			if dernier then
				local n = tonumber((string.gsub(dernier, "%D", "")))
				if n and (not meilleur or n > meilleur) then meilleur = n end
			end
		end
		p:close()
		return meilleur
	end

	function MemLine(msg)
		if not MemTrace or not MemTrace.actif then return end
		local ligne = "[MEM] "..tostring(msg)
		if MemTrace.console then print(ligne) end
		if MemTrace.fichier then
			local f = io.open(MemTrace.fichier, "a")
			if f then
				f:write(ligne.."\n")
				f:close()
			end
		end
	end

	function MemMark(label)
		if not MemTrace or not MemTrace.actif then return end
		local ko = collectgarbage("count")
		if ko > MemTrace.pic then
			MemTrace.pic = ko
			MemTrace.picLabel = tostring(label)
		end
		MemLine(string.format("passe %d | %-38s | %8s Mo | %+7.1f Mo", MemTrace.passe, tostring(label), mo(ko), (ko - MemTrace.dernier) / 1024))
		MemTrace.dernier = ko

		--memoire vue par Windows : a chaque nouveau palier de +200 Mo de memoire Lua (pas a chaque ligne : tasklist est lent)
		if MemTrace.systeme and ko - MemTrace.dernierSys > 200 * 1024 then
			MemTrace.dernierSys = ko
			local sys = memSysteme()
			MemLine(string.format("   luae.exe vu par Windows : %s Mo pour %s Mo de memoire Lua", sys and mo(sys) or "inconnu", mo(ko)))
		end
	end

	--une ligne tous les MemTrace.tickEvery appels : a placer DANS une boucle pour voir la courbe de la memoire
	function MemTick(label)
		if not MemTrace or not MemTrace.actif then return end
		MemTrace.ticks = MemTrace.ticks + 1
		if MemTrace.ticks % MemTrace.tickEvery == 0 then
			MemMark(tostring(label or "tick").." #"..MemTrace.ticks)
		end
	end

	--taille estimee (Mo) d'une table, pour les variables locales que topGlobaux ne voit pas
	function MemSize(t)
		if type(t) ~= "table" then return 0 end
		return (taille(t, {})) / 1024 / 1024
	end

	--"sonde" : memoire AVANT et APRES nettoyage complet (donc : dechets ou donnees vivantes ?),
	--puis la taille de chaque table donnee { nom = table, ... }. A placer a un endroit precis du code.
	function MemProbe(label, tables)
		if not MemTrace or not MemTrace.actif then return end

		local ok, err = pcall(function()
			MemMark(tostring(label).." (avant nettoyage)")
			local avant = collectgarbage("count")
			collectgarbage("collect")
			collectgarbage("collect")
			local apres = collectgarbage("count")
			MemLine(string.format("   SONDE %s : %s Mo avant nettoyage -> %s Mo VIVANTS apres (%s Mo de dechets)",
				tostring(label), mo(avant), mo(apres), mo(avant - apres)))

			if tables then
				local noms = {}
				for nom in pairs(tables) do table.insert(noms, nom) end
				table.sort(noms)

				local vus = {}
				for _, nom in ipairs(noms) do
					if type(tables[nom]) == "table" then
						local o, tronque = taille(tables[nom], vus)
						MemLine(string.format("      %-28s ~ %8s Mo%s", tostring(nom), mo(o / 1024), tronque and " (comptage tronque : au moins)" or ""))
					end
				end
			end

			MemTrace.dernier = collectgarbage("count")
			MemTrace.dernierSys = MemTrace.dernier
		end)

		if not ok then
			MemLine("sonde en erreur : "..tostring(err))
		end
	end

	--qui pese quoi DANS les elements d'une liste (ex. draftSorties.blue) : taille estimee par champ, puis par sous-champ,
	--sur un echantillon de max "echantillon" elements repartis dans la liste, extrapolee a toute la liste.
	--Un objet partage entre plusieurs elements n'est compte qu'une fois (donc les vraies copies ressortent).
	function MemFields(label, liste, echantillon)
		if not MemTrace or not MemTrace.actif then return end

		local ok, err = pcall(function()
			if type(liste) ~= "table" or #liste == 0 then
				MemLine("   CHAMPS "..tostring(label).." : liste vide")
				return
			end

			local nb = #liste
			local ech = echantillon or 150
			if ech > nb then ech = nb end
			local pas = nb / ech

			local vus = {}
			local parChamp = {}
			local tronque = false

			for i = 1, ech do
				local el = liste[math.floor((i - 1) * pas) + 1]
				if type(el) == "table" then
					vus[el] = true
					for k, v in pairs(el) do
						if type(v) == "table" then
							local o, tr = taille(v, vus)
							if tr then tronque = true end
							local cle = tostring(k)
							parChamp[cle] = (parChamp[cle] or 0) + o

							--un niveau de plus pour voir ce qu'il y a dedans
							for k2, v2 in pairs(v) do
								if type(v2) == "table" then
									local o2 = taille(v2, {})
									local cle2 = cle.."."..tostring(k2)
									parChamp[cle2] = (parChamp[cle2] or 0) + o2
								end
							end
						end
					end
				end
			end

			local noms = {}
			for nom in pairs(parChamp) do noms[#noms + 1] = nom end
			table.sort(noms, function(a, b) return parChamp[a] > parChamp[b] end)

			local coef = nb / ech
			MemLine(string.format("   CHAMPS %s : %d elements, echantillon %d (extrapole x%.1f)%s",
				tostring(label), nb, ech, coef, tronque and " [comptage tronque]" or ""))
			for i = 1, math.min(14, #noms) do
				local o = parChamp[noms[i]]
				MemLine(string.format("      %-34s ~ %8s Mo au total  (%6.1f Ko par element)", noms[i], mo(o * coef / 1024), o / ech / 1024))
			end
		end)

		if not ok then
			MemLine("MemFields en erreur : "..tostring(err))
		end
	end

	function MemSnapshot(label)
		if not MemTrace or not MemTrace.actif then return end

		local ok, err = pcall(function()
			local avant = collectgarbage("count")
			collectgarbage("collect")
			collectgarbage("collect")
			local apres = collectgarbage("count")

			local sys = memSysteme()
			MemLine(string.format("passe %d | SNAPSHOT %s", MemTrace.passe, tostring(label)))
			MemLine(string.format("   Lua : %s Mo avant nettoyage, %s Mo apres (donnees vivantes) -> %s Mo de dechets liberes",
				mo(avant), mo(apres), mo(avant - apres)))
			MemLine("   luae.exe vu par Windows : "..(sys and (mo(sys).." Mo") or "inconnu"))

			if MemTrace.top > 0 then
				topGlobaux(MemTrace.top)
			end

			MemTrace.dernier = collectgarbage("count")
			MemTrace.dernierSys = MemTrace.dernier
		end)

		if not ok then
			MemLine("snapshot en erreur : "..tostring(err))
		end
	end
end

--une ligne apres chaque Include() de cette passe (le wrapper est retire en fin de MAIN_NextMission)
if not MemOrigInclude and type(Include) == "function" then
	MemOrigInclude = Include
end
if MemOrigInclude and MemTrace.actif then
	Include = function(fichier, ...)
		local a, b, c = MemOrigInclude(fichier, ...)
		MemMark("apres "..tostring(fichier))
		return a, b, c
	end
end

MemTrace.passe = MemTrace.passe + 1
MemTrace.pic = 0
MemTrace.ticks = 0
MemTrace.dernierSys = 0
MemSnapshot("debut de passe (avant chargement de base_mission)")

local t0 = os.clock()
local t_miz  = 0
local t_lua2File = 0
local t_lua2miz = 0
local t_backup = 0

PlacePA = {}
AltitudeCruise = 5400			--for plane without hcruise
AirbasesCarrier = {}


--Check_TaskPossibleByPlane
----- unpack template mission file ----
local minizip = require('minizip')
local zipFile = minizip.unzOpen("Init/base_mission.miz", 'rb')
local old_miz = minizip.unzOpen("Init/base_mission.miz", 'rb')
local existing_files = {}
local tab_aDoScriptFile = {}

if old_miz then
    old_miz:unzGoToFirstFile()
    repeat
        local filename = old_miz:unzGetCurrentFileName()
        if filename:match("^l10n/DEFAULT/") then  -- Filtrer les fichiers sous l10n/DEFAULT
            local file_content = old_miz:unzReadAllCurrentFile()
            existing_files[filename] = file_content
        end
    until not old_miz:unzGoToNextFile()
    old_miz:unzClose()
end


zipFile:unzLocateFile('mission')
local misStr = zipFile:unzReadAllCurrentFile()
local misStrFunc = loadstring(misStr)()
--déjà appeler par LoadFileAndUpdate(), et ceci ecrase le mission["start_time"]
--attention, pour que la mission ne démarre pas a l'heure de base_mission, il faut ça:
mission["start_time"] = camp.time							--set mission start time


zipFile:unzLocateFile('options')
local optStr = zipFile:unzReadAllCurrentFile()
local optStrFunc = loadstring(optStr)()

zipFile:unzLocateFile('warehouses')
local warStr = zipFile:unzReadAllCurrentFile()
local warStrFunc = loadstring(warStr)()

zipFile:unzLocateFile('l10n/DEFAULT/dictionary')
local dicStr = zipFile:unzReadAllCurrentFile()
local dicStrFunc = loadstring(dicStr)()

zipFile:unzLocateFile('l10n/DEFAULT/mapResource')
local resStr = zipFile:unzReadAllCurrentFile()
loadstring(resStr)()
local oldMapResource = DeepCopy(mapResource)

zipFile:unzClose()

if mission.version < 19 then --19ok 18bad
	local msg = "(MainNM) ATTENTION: BaseMission.miz is too old. (prior to DCS version 2.7.0) try to save it again with the mission editor. Or ask the creator of this campaign to provide an update."

	Attention(msg)

	os.execute 'pause'

	if Debug.debug then
	else
		os.exit()
	end

end

--parse la table original trigrules pour reperer les a_do_script_file
-- et ainsi garde en mémoire les fichiers à remettre, exemple: ["file"] = "ResKey_Action_34"
for trigN, trig in pairs(mission.trigrules) do
	if trig and trig.actions then
		for actionN, action in pairs(trig.actions) do
			if action and action.predicate == "a_do_script_file" and action.file then
				if oldMapResource[action.file] then
					local entrie = {
						resKey = action.file,
						file = oldMapResource[action.file],
					}
					table.insert(tab_aDoScriptFile, entrie )
				end
			end
		end
	end
end


local scenaryTrigN = #mission.trigrules + 1

---- add trigger to destory scenery objects -----
mission.trig.flag[scenaryTrigN] = true
-- mission.trig.conditions[trig_n] = "return(true)"
mission.trig.conditions[scenaryTrigN] = "return(c_time_after(300) )"
mission.trig.actions[scenaryTrigN] = ""
-- mission.trig.funcStartup[trig_n] = "if mission.trig.conditions["..trig_n.."]() then mission.trig.actions["..trig_n.."]() end"
mission.trig.func[scenaryTrigN] = "if mission.trig.conditions["..scenaryTrigN.."]() then mission.trig.actions["..scenaryTrigN.."]() end"
mission.trigrules[scenaryTrigN] = {
	-- ["rules"] = {},
	["rules"] =
		{
			[1] =
			{
				["predicate"] = "c_time_after",
				["seconds"] = 300,
			}, -- end of [1]
		}, -- end of ["rules"]
	["eventlist"] = "",
	["actions"] = {},
	["comment"] = "Scenery Destruction",
	-- ["predicate"] = "triggerStart",
	["predicate"] = "triggerOnce",
}

List_zoneId = {}

if mission.triggers.zones then
	for zoneN, zone in pairs(mission.triggers.zones) do
		if zone and zone.zoneId and not List_zoneId[zone.zoneId] then
			List_zoneId[zone.zoneId] = true
		end
	end
end


--recherche un zoneId libre
local function GetFreeZoneId()
	local zoneId = 1
	local maxZoneId = 1000
	while List_zoneId[zoneId] do
		zoneId = zoneId + 1
		if zoneId > maxZoneId then
			error("MainNM GetFreeZoneId: No free zoneId found after " .. maxZoneId .. " attempts")
		end
	end
	List_zoneId[zoneId] = true
	return zoneId
end


--attention, ne pas activer ici oob_scen, sinon cela ne prend pas en compte son update
-- require("Active/oob_scen")
local addTriggersZOne
local destN = 0
for scen_name, scen in pairs(oob_scen) do									--iterate through destroyed scenery objects
	if destN <= 5 and scen.x and scen.y then															--destroyed scenery object has x and z coordinates

		local isForest = false
		if scen.sceneryTypeName and string.find(scen.sceneryTypeName, "FOREST")  then
			isForest = true
		end

		local txDestruction = 100
		local radius = 12

        if scen.explosiveMass then
            -- Calcul du rayon de destruction total (en mètres) selon la masse d'explosif (TNT)
            local k = 8 -- coefficient empirique pour destruction totale
            radius = math.floor(k * (scen.explosiveMass)^(1/3))
            -- print("Destruction totale pour "..tostring(scen_name).." : rayon = "..radius.." m (masse TNT = "..scen.explosiveMass.." kg)")
        end

		if not isForest then
			addTriggersZOne = true
			local zoneId = GetFreeZoneId()

			--add trigger zone
			local dataZone = {
				["x"] = scen.x,
				["y"] = scen.y,
				["radius"] = radius,
				["zoneId"] = zoneId,
				["color"] =
				{
					[1] = 1,
					[2] = 1,
					[3] = 1,
					[4] = 0.15,
				},
				["hidden"] = true,
				-- ["name"] = "ScenKillZone_" .. (#mission.trigrules[trig_n].actions + 1).."_"..tostring(scen_name),
				["name"] = "SceneryDestroyZone" .. zoneId,
			}

			table.insert(mission.triggers.zones, dataZone)

			--add trigger
			mission.trig.actions[scenaryTrigN] = mission.trig.actions[scenaryTrigN] ..  "a_scenery_destruction_zone(" .. zoneId .. ", ".. txDestruction..");"

			mission.trigrules[scenaryTrigN].actions[#mission.trigrules[scenaryTrigN].actions + 1] = {
				["ai_task"] = {
					[1] = "",
					[2] = "",
				},
				["predicate"] = "a_scenery_destruction_zone",
				["destruction_level"] = txDestruction,
				["zone"] = zoneId,
				["type"] = 0,
			}

			destN = destN + 1
		end
	end

end

if addTriggersZOne then
	mission.trig.actions[scenaryTrigN] = mission.trig.actions[scenaryTrigN]  ..' mission.trig.func[' .. scenaryTrigN .. ']=nil;'
end
-----------------------------------------------------------------------
mapResource =
{
} -- end of mapResource


for nFile, data in pairs(tab_aDoScriptFile) do
	mapResource[data.resKey] = data.file
end

----- prepare triggers to run files in mission -----
-- local trig_n = 1
local function addFileTrigger(filename, cond0, predicate1, predicate2)

	--attention, les sons sont à telecharger de cette maniere
	--	[4] = "a_out_sound_c(21, getValueResourceByKey(\"ResKey_Action_2\"), 0);a_out_sound_c(8, getValueResourceByKey(\"ResKey_Action_3\"), 0);",
-- 	["rules"] =
-- 	{
-- 	}, -- end of ["rules"]
-- 	["comment"] = "Sounds",
-- 	["eventlist"] = "",
-- 	["predicate"] = "triggerStart",
-- 	["actions"] =
-- 	{
-- 		[1] =
-- 		{
-- 			["file"] = "ResKey_Action_2",
-- 			["countrylist"] = 21,
-- 			["predicate"] = "a_out_sound_c",
-- 			["ai_task"] =
-- 			{
-- 				[1] = "",
-- 				[2] = "",
-- 			}, -- end of ["ai_task"]
-- 		}, -- end of [1]
-- 		[2] =
-- 		{
-- 			["countrylist"] = 8,
-- 			["file"] = "ResKey_Action_3",
-- 			["predicate"] = "a_out_sound_c",
-- 			["ai_task"] =
-- 			{
-- 				[1] = "",
-- 				[2] = "",
-- 			}, -- end of ["ai_task"]
-- 		}, -- end of [2]
-- 	}, -- end of ["actions"]
-- }, -- end of [4]

	local cond = ""
	local rule = nil
	if not cond0 then
		cond = "return(true)"
		rule = nil
	else
		cond = "return(c_time_after("..tostring(cond0)..") )"
		rule = {
			['predicate'] = 'c_time_after',
			['seconds'] = cond0,
		}
	end

	local predicate = ""
	if not predicate1 then
		predicate1 = "triggerStart"
	end

	if not predicate2 then
		predicate2 = 'a_do_script_file'
	end

	local idCountry = 2

	mission.maxDictId = mission.maxDictId + 1
	-- trig_n = trig_n + 1
	local trig_n =  #mission.trigrules + 1										--next available trigger number
	mapResource["ResKey_Action_" .. mission.maxDictId] = filename
	mission.trig.funcStartup[trig_n] = "if mission.trig.conditions[" .. trig_n .. "]() then mission.trig.actions[" .. trig_n .. "]() end"
	mission.trig.flag[trig_n] = true
	mission.trig.conditions[trig_n] = cond																				--"return(true)"
	--							[1] = "a_do_script_file(getValueResourceByKey(\"ResKey_Action_6\"));",
	if predicate2 == "a_out_sound_c" then
		mission.trig.actions[trig_n] = "a_out_sound_c(\"\", getValueResourceByKey(\"ResKey_Action_" .. mission.maxDictId .. "\"), 0);"
	else
		mission.trig.actions[trig_n] = "a_do_script_file(getValueResourceByKey(\"ResKey_Action_" .. mission.maxDictId .. "\"));"
	end

	mission.trigrules[trig_n] = {
		['rules'] = { rule },
		['eventlist'] = '',
		['comment'] = 'Trigger ' .. trig_n,
		['predicate'] = predicate1,
		['actions'] = {
			[1] = {
				['file'] = 'ResKey_Action_' .. mission.maxDictId,
				['predicate'] = predicate2,
				['ai_task'] = {
					[1] = '',
					[2] = '',
				},
			},
		},
	}

	if predicate2 == "a_out_sound_c" then
		mission.trigrules[trig_n]["countrylist"] = idCountry
	end
end


----- prepare triggers to run files in mission with tempo-----
function AddFileTriggerTempo(arg_filename, arg_time, arg_predicat0, arg_actionPredicate0)
	-- print("AddFileTriggerTempo called with filename: "..tostring(arg_filename)..", time: "..tostring(arg_time)..", predicate: "..tostring(arg_predicat0))
	mission.maxDictId = mission.maxDictId +1
	local table_trigrulesAction = {}
	-- local trig_n =  #mission.trig.actions + 1										--next available trigger number
	local trig_n =  #mission.trigrules + 1										--next available trigger number
	local s = ""

	for key, value in ipairs(arg_actionPredicate0) do
		local  trigrulesAction = {}

		if value.Predicate == "a_do_script_file" then
			trigrulesAction = {
				["file"] = 'ResKey_Action_' .. mission.maxDictId,
				["predicate"] = 'a_do_script_file',
			}

		elseif value.Predicate == "a_do_script"   then
			trigrulesAction = {
				-- ref: ["text"] = "ctld.JTACAutoLase('JTAC1', 1688, true,\"all\",1)",
				["text"] = "ctld.JTACAutoLase('"..value.NameJTAC.."', 1688, true,\\\"all\\\",1)",
				["predicate"] = "a_do_script",
				["ai_task"] =
				{
					[1] = "",
					[2] = "",
				}
			}
			--ref:		a_do_script(\"ctld.JTACAutoLase('JTAC1', 1688, true,\\\"all\\\",1)\");a_do_script(\"ctld.JTACAutoLase(
			s = s.."a_do_script(\\\"ctld.JTACAutoLase(\\\\'"..value.NameJTAC.."\\\\', 1688, true,\\\"all\\\",1));"
		end

		table.insert(table_trigrulesAction, trigrulesAction)
	end


	if arg_filename and arg_filename ~= "" then

		mapResource["ResKey_Action_" .. mission.maxDictId] = arg_filename
		--							[1] = "a_do_script_file(getValueResourceByKey(\"ResKey_Action_6\"));",
		mission.trig.actions[trig_n] = "a_do_script_file(getValueResourceByKey('ResKey_Action_"..mission.maxDictId.."')); mission.trig.func[" .. trig_n .. "]=nil;"

	else
		--[3] = "a_do_script(\"ctld.JTACAutoLase('JTAC1', 1688, false,\\\"all\\\")\"); mission.trig.func[3]=nil;",
		mission.trig.actions[trig_n] = s..' mission.trig.func[' .. trig_n .. ']=nil;'

	end

	mission.trig.func[trig_n] = "if mission.trig.conditions[" .. trig_n .. "]() then mission.trig.actions[" .. trig_n .. "]() end"
	mission.trig.flag[trig_n] = true
	mission.trig.conditions[trig_n] = "return(c_time_after(" .. arg_time .. ") )"

	mission.trigrules[trig_n] = {
		['rules'] = {
			[1] = {
				["seconds"] = arg_time,
				["predicate"] = "c_time_after",
			},
		},
		['eventlist'] = '',
		['comment'] = 'Trigger ' .. trig_n,
		['predicate'] = arg_predicat0,

	}
	mission.trigrules[trig_n]['actions'] = table_trigrulesAction

	-- table.insert(mission.trigrules[trig_n]['actions'], trigrulesAction)
end




--ajoutes les restrictions de loadout dans la table PayloadRestricted
local function makePayloadRestricted()
	local restrictedPathActive = "Active/PayloadRestricted.lua"
	local testPath = io.open(restrictedPathActive, "r")

	if testPath ~= nil then
		io.close(testPath)
		dofile(restrictedPathActive)
	end

	if not PayloadRestricted or next(PayloadRestricted) == nil then
		PayloadRestricted = {}

		local restrictedPath = "Init/restricted_loadout.miz"
		testPath = io.open(restrictedPath, "r")

		if testPath ~= nil then
			io.close(testPath)

			local zipFileResticted = minizip.unzOpen(restrictedPath, 'rb')
			zipFileResticted:unzLocateFile('mission')

			local misRestricted = zipFileResticted:unzReadAllCurrentFile()

			-- Création d'un environnement vide pour éviter d'affecter `mission`
			local env = {}
			local func = loadstring(misRestricted)
			if func then
				setfenv(func, env) -- Exécute dans un environnement isolé
				func()
			end

			-- La mission extraite est maintenant stockée dans env.mission
			if env.mission then
				for _, side in pairs(env.mission.coalition) do
					for _, country in pairs(side.country) do
						for _, groups in pairs(country) do
							if type(groups) == "table" and groups["group"] then
								for _, group in pairs(groups["group"]) do
									for _, unit in pairs(group.units) do
										if unit.payload and unit.payload.restricted then
											PayloadRestricted[unit.type] = unit.payload.restricted
										end
									end
								end
							end
						end
					end
				end
			end
		end
	end
	return PayloadRestricted
end



-- Reglages internes (modifies par DCE_Manager, pas dans conf_mod)
SCAN_RELIEF = false								-- true : DCE_ScanRelief.lua est injecte et lance au debut de la mission (il ecrase DATA\DCE_ReliefData_<theatre>.lua)
INJECT_RELIEF_IN_MIZ = true						-- true : ancien fichier de relief injecte dans le .miz (DCE_Altitude l'y lit encore) ; passer a false apres validation, puis supprimer les lignes protegees ci-dessous

addFileTrigger("DCE_Util_Common.lua")							-- Chantier A DCE InGame : utilitaires génériques (avant tout le reste)
addFileTrigger("DCE_Altitude.lua")								-- Custom_Altitude (sorti de DCE_CustomTasksScript), dépend de DCE_Util_Common

if os.getenv("DCEM_SCAN_RELIEF") == "1" then SCAN_RELIEF = true end

if SCAN_RELIEF then
	addFileTrigger("DCE_ScanRelief.lua")							-- outil de creation de la grille : lance a MISSION START, ecrit dans DATA
end

--relief : donnees du theatre (DCE_ReliefData_<theatre>.lua), injectees seulement si le fichier existe dans Mission Scripts
--ReliefDataFile reste nil si le theatre n'a pas de fichier : ni trigger, ni ajout au .miz, aucune erreur
ReliefDataFile = nil
if INJECT_RELIEF_IN_MIZ then		--ancien chemin : a supprimer en entier quand INJECT_RELIEF_IN_MIZ passe a false
	local theatreName = mission.theatre				--nom DCS d'origine, avec majuscule ("Caucasus", "Kola") : meme ecriture que les noms de fichiers
	if type(theatreName) == "string" and theatreName ~= "" then
		local fileName = "DCE_ReliefData_"..theatreName..".lua"
		local f = io.open("../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/"..fileName, "rb")
		if f then
			f:close()
			ReliefDataFile = fileName
		end
	end
end
if ReliefDataFile then addFileTrigger(ReliefDataFile) end

addFileTrigger("DCE_Convoys.lua")       -- Logistics wargame : spawn convois depuis campL.wargame_convoys
addFileTrigger("camp_status.lua")
addFileTrigger("DCE_Airlift.lua")       -- Logistics wargame : logistique aerienne (zones, stationnaire IA, menu F10 joueur)
addFileTrigger("DCE_RadioF10.lua")														-- Renomme depuis AddCommandRadioF10.lua
addFileTrigger("DCE_Background.lua")														-- Chantier B2 DCE InGame : sous-systèmes tâche de fond (avoidArea, EWR, CarrierDeckMonitor...)
addFileTrigger("DCE_EventsTracker.lua")
addFileTrigger("Fuel_Check.lua")																			-- Norman99 Modification	M57
addFileTrigger("ATC_ShutUp_GENERIC.lua")													-- Psyko Modification		M59
addFileTrigger("GCIdata.lua")
addFileTrigger("DCE_GCIscript.lua")
addFileTrigger("DCE_ARM_Defence_Script.lua")
addFileTrigger("DCE_BombMon.lua")							-- sorti de DCE_CustomTasksScript : avant lui
addFileTrigger("DCE_Attack.lua")							-- attaques Custom...Attack (idem)
addFileTrigger("DCE_AFAC.lua")								-- AFAC (idem)
addFileTrigger("DCE_CustomTasksScript.lua")
addFileTrigger("DCE_Refuel.lua")							-- escale helico LandRefuel : apres DCE_CustomTasksScript et DCE_Altitude
addFileTrigger("DCE_CarrierIntoWindScript.lua")
addFileTrigger("DCE_Pedro.lua")
addFileTrigger("DCE_SAR.lua")
-- addFileTrigger("DCE_Cercle_City.lua")						-- systeme Cercle City arrete pour l'instant (voir aussi le zipAddFile plus bas)
addFileTrigger("DCE_AirGroundAttackScript.lua")
addFileTrigger("DCE_bombOnRunway.lua")
addFileTrigger("beacon.ogg", nil, nil, "a_out_sound_c")
addFileTrigger("beaconsilent.ogg", nil, nil, "a_out_sound_c")
-- AddFileTrigger("CG_ArtySpotter.lua")										--https://www.digitalcombatsimulator.com/fr/files/3339128/



AddFileTriggerTempo("CG_ArtySpotter.lua", 2, "triggerOnce", { [1] = {["Predicate"] = "a_do_script_file"}})

if mission_ini.load_mist then
	AddFileTriggerTempo("mist.lua", 2, "triggerOnce", { [1] = {["Predicate"] = "a_do_script_file"}})	-- modification M60 CTLD
end
if mission_ini.load_CTLD then
	AddFileTriggerTempo("CTLD.lua", 4, "triggerOnce", { [1] = {["Predicate"] = "a_do_script_file"}})	-- modification M60 CTLD
end

if not mission_ini  or mission_ini == nil  then
	dofile("Init/conf_mod.lua")
end

local jammerOnBoard = {}
for planeType, plane in pairs(Data_divers) do
	if plane and plane.jammer then
		jammerOnBoard[planeType] = plane.jammer

	end
end

--weather
mission.weather = WeatherParams

camp.SC_FullPlaneOnDeck = mission_ini.SC_FullPlaneOnDeck															-- modification M37.d SuperCarrier
camp.CV_Vmax = Data_configuration.CV_Vmax													-- modification M37.d SuperCarrier
camp.CV_windDeck = Data_configuration.CV_windDeck													-- modification M37.d SuperCarrier
camp.CV_despawnAfterLanding = Data_configuration.CV_despawnAfterLanding												-- modification M18.e despawn (e: option confMod)
camp.SC_CarrierIntoWind = string.lower(mission_ini.SC_CarrierIntoWind)												-- modification M36.d	MenuRadio request manual TurnIntoWind
camp.debug = Debug.debug
-- camp.makeCampaign = Debug.makeCampaign
camp.debugInGamePopup = Debug.debugInGamePopup
camp.theatre = NameTheatreLower
camp.EjectedPilotFrequency = EjectedPilotFrequency
camp.EWR_frequency = EWR_DB
camp.spotter = mission_ini.spotter
camp.spotterAircraft = ListSpotterAircraft()
camp.jammerOnBoard = jammerOnBoard
camp.unitSystem = mission_ini.unitSystem
camp.MinPercentDestroyed = MinPercentDestroyed

if not camp.missionHistory then camp.missionHistory = {} end
camp.missionHistory[camp.mission] = camp.date

local nbTotalClient = 0
for k=1, Multi.NbGroup do
	nbTotalClient = nbTotalClient + Multi.Group[k].NbPlane
end


-- applique silenceATC si true et si auto (multi >= 2)																---- Psyko modification M59_a			silences the tower
if mission_ini.silenceATC and type(mission_ini.silenceATC) == "boolean" then
	camp.silenceATC = true
elseif  mission_ini.silenceATC == "auto" and nbTotalClient >= 2 then
	camp.silenceATC = true
else
	camp.silenceATC = false
end


local verScriptsModPath = "../../../ScriptsMod."..VersionPackageICM.."/UTIL_Changelog.lua"
local testPath = io.open(verScriptsModPath, "r")
if testPath ~= nil then
	io.close(testPath)
	dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Changelog.lua")
	camp.ScriptsMod = versionDCE["UTIL_Changelog.lua"]

end

if not camp.path or camp.path == nil then
	camp.path = os.getenv('pathSavedGames')
	camp.path = string.gsub(camp.path, "\\", "/")
end

if not camp.pathDCS or camp.pathDCS == nil then
	camp.pathDCS = os.getenv('pathDCS')
	camp.pathDCS = string.gsub(camp.pathDCS, "\\", "/")
end

-- modification M35.d (d: info log) version ScriptsMod
camp["VersionPackageICM"] = VersionPackageICM

if Firstmission_flag then
	camp["MissionFilename"] =  camp.title.."_first.miz"
else
	camp["MissionFilename"] =  camp.title.."_ongoing.miz"
end

for planeType, value in PairsByKeys(Data_divers) do
	if value.EPLRS_Capacity then
		EPLRS_Capacity[planeType] = true
	end
end

-- --assign les callsign par squad west
AssignCallnameSquad()



-- Appel de la fonction principale
CheckAndFixAllIds()

MemMark("apres CheckAndFixAllIds")

--ajoute des zones en cours de campagne
--si le fichier add_zones.lua existe, on l'ouvre et on ajoute ses informations à la table mission.zones déjà existante
add_zones = nil   -- même nom, même casse

local addZonesPath = "Init/add_zones.lua"
testPath = io.open(addZonesPath, "r")

if testPath ~= nil then
	-- print("DCE_Debug MainNM B : Additional zones found, loading zones from "..addZonesPath)
	io.close(testPath)

	dofile(addZonesPath)

	-- print("DCE_Debug MainNM C : Merging additional zones into mission triggers add_zones: "..tostring(add_zones))

	if add_zones and type(add_zones) == "table" then

		local count = 0
		for _ in pairs(add_zones) do
			count = count + 1
		end

		-- print("DCE_Debug MainNM D : Found "..count.." additional zones to add")

		for _, zone in pairs(add_zones) do
			-- print("DCE_Debug MainNM E : Adding zone "..tostring(zone.name).." with ID "..tostring(zone.zoneId))
			table.insert(mission.triggers.zones, zone)
		end
	end
end


-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_MissionScore.lua")
	Include("DC_MissionScore.lua")

if MissionInstance >= 2 then
	if Debug.debug then
		print("MissionInstance "..MissionInstance)
		print("LOAD DC_Time from "..tostring("MAIN_NextMission "..debug.getinfo(1).currentline))
	end

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Time.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_MoonPhase.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Weather.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_NavalEnvironment.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateSAR.lua")

	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_ThreatEvaluation.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateTargetlist.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_CheckTriggers.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateTargetlist.lua")
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_CheckTriggers.lua")

	Include("DC_Time.lua")
	Include("UTIL_MoonPhase.lua")
	Include("DC_Weather.lua")
	Include("DC_NavalEnvironment.lua")
	Include("DC_UpdateSAR.lua")

	Include("DC_UpdateWargame.lua")

	Include("ATO_ThreatEvaluation.lua")
	Include("DC_UpdateTargetlist.lua")
	Include("DC_CheckTriggers.lua")
	Include("DC_UpdateTargetlist.lua")
	Include("DC_CheckTriggers.lua")

end

Include("UTIL_Relief.lua")
LoadRelief(camp.theatre)										--une fois par generation, avant tout calcul d'altitude ; absent = journal + replis, jamais d'altitude inventee

PayloadRestricted = makePayloadRestricted()


-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_ThreatEvaluation.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_UpdateOOBGround.lua")		-- add oob_ground in mission.coalition..... don't forget ^^
Include("ATO_ThreatEvaluation.lua")
Include("DC_UpdateOOBGround.lua")
Include("DC_FixTacan.lua")


if ArgTools == "KillTarget" then
	-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Divers.lua")
	Include("UTIL_Divers.lua")
end

-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_RouteGenerator.lua")

-- -- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_Generator.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_Generator_A_Debug.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_Generator_B_Eval.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_Generator_C_Core.lua")

-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_PlayerAssign.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/ATO_Timing.lua")

-- dofile("../../../ScriptsMod." .. VersionPackageICM .. "/ATO_FlightPlan.lua")

   CheckHumanLoadoutsOrStop()	--bloque proprement si le joueur / un client a un avion sans loadout dans cette campagne (voir FUNC_Loadout.lua)

   Include("ATO_RouteGenerator.lua")
   Include("ATO_Generator.lua")	--point d'entree : charge les fichiers du dossier ATO_Generator\

	Include("ATO_PlayerAssign.lua")

	if HoDumpATO then HoDumpATO("APRES ATO_PlayerAssign : VERDICT (IA / joueur / client)", true) end

	Include("ATO_Timing.lua")
	Include("ATO_FlightPlan.lua")


if mission.drawings and not mission.drawings.layers[4].objects then
	mission.drawings.layers[4].objects = {}
end

local targetListRequired = {}

if camp.client then
    for clientN, client in pairs(camp.client) do
        if client.target and client.target.attributes and client.target.attributes[1] and client.target.attributes[1] == "Structure" then
			table.insert(targetListRequired, client.target.name)
        end
    end
elseif camp.player then
    if camp.player.target and camp.player.target.attributes and camp.player.target.attributes[1] and camp.player.target.attributes[1] == "Structure" then
		table.insert(targetListRequired, camp.player.target.name)
    end
end

if mission.drawings then
	mission.drawings.layers[4].objects = AddIconLayer(mission.drawings.layers[4].objects, targetListRequired)
end


-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_StaticAircraft.lua")
-- dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_Prune.lua")
-- dofile("../../../ScriptsMod." .. VersionPackageICM .. "/DC_Briefing.lua")
-- dofile("../../../ScriptsMod." .. VersionPackageICM .. "/DC_Final_steps.lua")
Include("DC_StaticAircraft.lua")
Include("DC_Prune.lua")
Include("DC_Briefing.lua")
Include("DC_RadioAudit.lua")   -- audit radio -> Debug/RadioAudit.log
Include("DC_Final_steps.lua")

--trace des vols : signale une valeur inconnue (ici, avant l'ecriture de Debug/BugList.lua)
if mission_ini.flightTrack and mission_ini.flightTrack ~= true and mission_ini.flightTrack ~= "all" then
	AddLog("MainNM WARNING: unknown flightTrack value in conf_mod (" .. tostring(mission_ini.flightTrack) .. "), no track recorded")
end

-- Écrit toujours le fichier (jamais de suppression) pour éviter tout état
-- ambigu si un programme externe (antivirus, indexeur, sync) a brièvement
-- verrouillé le fichier au moment d'un os.remove().
local bugFile = io.open("Debug/BugList.lua", "w") or error("Failed to open debug file")
if BugList and type(BugList) == "table" and #BugList >= 1 then
	local table_Str = "BugList = " .. TableSerialization(BugList, 0)
	bugFile:write(table_Str)
else
	bugFile:write("BugList = {}")
end
bugFile:close()


-- dofile("../../../ScriptsMod."..VersionPackageICM.."/UTIL_Debug.lua")
Include("UTIL_Debug.lua")

camp["groundthreats"] = groundthreats


mission.currentKey = 1500000											--not clear how this works but is required for multiplyer clients to be available for selection on mission start

--########   1   ##############
--########   1   ##############
--check les doublons de name, groupId et unitId
--########   1   ##############
--########   1   ##############

--unite "piste" (FARP, heliport) : son unitId est aussi l'airdromeId de db_airbases et la cle de son warehouse.
-- Principe : rien n'est supprime. Les doublons sont corriges PAR GROUPE (par reference, plus par nom) :
--   la 1ere occurrence (ordre fixe : cote, pays, categorie) garde son id / son nom, les suivantes sont
--   incrementees : groupId = max+1, max+2...  ;  nom = "<nom>_2", "<nom>_3"...
--   Les pistes (FARP, heliports) et les unites qui ont un warehouse gardent leur unitId : c'est l'autre
--   unite qui est renumerotee. Les noms des pistes et des navires ne sont jamais renommes.
-- Les locals groupId / uniId / name sont conserves : le bloc "########   2" juste apres les reaffecte.
--=====================================================================================================
--unite "piste" (FARP, heliport) : son unitId est aussi l'airdromeId de db_airbases et la cle de son warehouse.
--Il ne doit jamais etre change : en cas de doublon, c'est l'AUTRE unite qui est renumerotee.
function IsPisteUnit(unit)
	return unit.category == "Heliports" or string.find(tostring(unit.type), "FARP", 1, true) ~= nil
end

local groupId = {}
local uniId = {}
local name = {}

do
	--cles triees : meme resultat a chaque passe (pairs() n'a pas d'ordre fixe)
	local function sortedKeys(t)
		local keys = {}
		for k in pairs(t) do keys[#keys + 1] = k end
		table.sort(keys, function(a, b)
			if type(a) == "number" and type(b) == "number" then return a < b end
			return tostring(a) < tostring(b)
		end)
		return keys
	end

	--unite dont l'id ne doit pas changer : piste, ou unite qui a un warehouse
	local function IsProtected(unit)
		if IsPisteUnit(unit) then return true end
		return warehouses and warehouses.warehouses and warehouses.warehouses[unit.unitId] ~= nil
	end

	--liste a plat de tous les groupes de la mission
	local groups = {}
	for _, sideName in ipairs(sortedKeys(mission.coalition)) do
		local side = mission.coalition[sideName]
		for _, countryN in ipairs(sortedKeys(side.country)) do
			local country = side.country[countryN]
			for _, catName in ipairs(sortedKeys(country)) do
				local cat = country[catName]
				if type(cat) == "table" and type(cat.group) == "table" then
					for _, g in ipairs(cat.group) do
						groups[#groups + 1] = { g = g, cat = catName, side = sideName }
					end
				end
			end
		end
	end

	local nbGroupId, nbGroupName, nbUnitId, nbUnitName = 0, 0, 0, 0
	local parCat = {}
	local function compte(cat) parCat[cat] = (parCat[cat] or 0) + 1 end
	local function trace(msg) if Debug and Debug.debug then print(msg) end end

	-----------------------------------------------------------------------------------------------
	-- groupId
	-----------------------------------------------------------------------------------------------
	local takenG, seenG, maxG = {}, {}, 0
	for _, e in ipairs(groups) do
		local id = e.g.groupId
		if type(id) == "number" then
			takenG[id] = true
			if id > maxG then maxG = id end
		end
	end
	for _, e in ipairs(groups) do
		local g = e.g
		if type(g.groupId) ~= "number" or seenG[g.groupId] then
			local old = g.groupId
			repeat maxG = maxG + 1 until not takenG[maxG]
			takenG[maxG] = true
			g.groupId = maxG
			nbGroupId = nbGroupId + 1
			compte(e.cat)
			trace("MainNM groupId en double renumerote : |"..tostring(g.name).."| "..tostring(old).." -> "..tostring(g.groupId).." ("..e.side.."."..e.cat..")")
		end
		seenG[g.groupId] = true
	end

	-----------------------------------------------------------------------------------------------
	-- noms de groupes
	-----------------------------------------------------------------------------------------------
	local takenN, seenN = {}, {}
	for _, e in ipairs(groups) do
		if type(e.g.name) == "string" then takenN[e.g.name] = true end
	end
	for _, e in ipairs(groups) do
		local g = e.g
		if type(g.name) == "string" then
			if seenN[g.name] then
				local old, n, cand = g.name, 2, nil
				repeat cand = old.."_"..n; n = n + 1 until not takenN[cand]
				takenN[cand] = true
				g.name = cand
				nbGroupName = nbGroupName + 1
				compte(e.cat)
				trace("MainNM nom de groupe en double renomme : |"..old.."| -> |"..cand.."| ("..e.side.."."..e.cat..")")
			end
			seenN[g.name] = true
		end
	end

	-----------------------------------------------------------------------------------------------
	-- unitId (les pistes / warehouses d'abord : ils gardent leur id)
	-----------------------------------------------------------------------------------------------
	local takenU, seenU, maxU = {}, {}, 0
	for _, e in ipairs(groups) do
		for _, u in ipairs(e.g.units or {}) do
			if type(u.unitId) == "number" then
				takenU[u.unitId] = true
				if u.unitId > maxU then maxU = u.unitId end
			end
		end
	end
	for _, e in ipairs(groups) do
		for _, u in ipairs(e.g.units or {}) do
			if IsProtected(u) then
				if seenU[u.unitId] then
					print("MainNM ATTENTION: unitId de piste/warehouse en double |"..tostring(u.name).."| id "..tostring(u.unitId).." (deja porte par une autre piste)")
				end
				seenU[u.unitId] = true
			end
		end
	end
	for _, e in ipairs(groups) do
		for _, u in ipairs(e.g.units or {}) do
			if not IsProtected(u) then
				if type(u.unitId) ~= "number" or seenU[u.unitId] then
					local old = u.unitId
					repeat maxU = maxU + 1 until not takenU[maxU]
					takenU[maxU] = true
					u.unitId = maxU
					nbUnitId = nbUnitId + 1
					compte(e.cat)
					trace("MainNM unitId en double renumerote : |"..tostring(u.name).."| (groupe |"..tostring(e.g.name).."|) "..tostring(old).." -> "..tostring(u.unitId))
				end
				seenU[u.unitId] = true
			end
		end
	end

	-----------------------------------------------------------------------------------------------
	-- noms d'unites (pistes et navires : jamais renommes, d'autres tables les referencent par nom)
	-----------------------------------------------------------------------------------------------
	local takenUN, seenUN = {}, {}
	for _, e in ipairs(groups) do
		for _, u in ipairs(e.g.units or {}) do
			if type(u.name) == "string" then takenUN[u.name] = true end
		end
	end
	for _, e in ipairs(groups) do
		for _, u in ipairs(e.g.units or {}) do
			if type(u.name) == "string" then
				if seenUN[u.name] and not IsProtected(u) and e.cat ~= "ship" then
					local old, n, cand = u.name, 2, nil
					repeat cand = old.."_"..n; n = n + 1 until not takenUN[cand]
					takenUN[cand] = true
					u.name = cand
					nbUnitName = nbUnitName + 1
					compte(e.cat)
					trace("MainNM nom d'unite en double renomme : |"..old.."| -> |"..cand.."| (groupe |"..tostring(e.g.name).."|, "..e.side.."."..e.cat..")")
				end
				seenUN[u.name] = true
			end
		end
	end

	-----------------------------------------------------------------------------------------------
	-- resume (visible dans la BugList si quelque chose a ete corrige)
	-----------------------------------------------------------------------------------------------
	local total = nbGroupId + nbGroupName + nbUnitId + nbUnitName
	if total > 0 then
		local cats = {}
		for _, c in ipairs(sortedKeys(parCat)) do cats[#cats + 1] = c.."="..parCat[c] end
		AddLog("MainNM doublons corriges dans la mission : groupId "..nbGroupId..", nom de groupe "..nbGroupName
			..", unitId "..nbUnitId..", nom d'unite "..nbUnitName.." (par categorie : "..table.concat(cats, ", ")..")")
	end
end

--controle final des ids de pistes : db_airbases doit pointer sur les unitId REELS de la mission (a faire avant l'ecriture
--de Active/db_airbases.lua, plus bas). WargameFarpCheckIds est definie dans DC_CheckTriggers.lua (absente a la 1re mission).
if WargameFarpCheckIds then
	WargameFarpCheckIds()
end

--########   2   ##############
--check les doublons de name, groupId et unitId
groupId = {}
uniId = {}
name = {}

for _, side in pairs(mission.coalition) do															--iterate through sides
	for _, country_ in pairs(side.country) do															--iterate through countries
		for _, categorie_ in pairs(country_) do
			if type(categorie_) == "table" and categorie_.group then
				for _, group in pairs(categorie_) do
					for _, group_ in pairs(group) do

						if not  name[group_.name] then
							name[group_.name] = group_.name
						else
							-- print("MainNM error, duplicate of name |"..categorie.."| |".. name[group_.name] .."| and |"..tostring(group_.name))
							-- print("DCE debug") os.execute 'pause'
						end

						if not  groupId[group_.groupId] then
							-- GroupId[group_.groupId] = group_.groupId
							groupId[group_.groupId] = group_.name
						else
							-- print("MainNM error, duplicate of GroupId |"..categorie.."| |".. GroupId[group_.groupId].."| and |"..tostring(group_.name))
							-- print("DCE debug") os.execute 'pause'
						end

						for unitN, unit in ipairs(group_.units) do

							if not  uniId[unit.unitId] then
								-- uniId[unit.unitId] = unit.unitId
								uniId[unit.unitId] = unit.name
							else
								if Debug.debug then
									-- print("MainNM error debug, duplicate of unitId |"..tostring(categorie).."| Clone1: |"..unit.unitId.." |unitId| ".. tostring(uniId[unit.unitId]) .."| Clone2: |"..tostring(unit.name))
									-- print("DCE debug") os.execute 'pause'
								end
							end
						end
					end
				end
			end
		end
	end
end

--supprime les informations de DCE dans le fichier mission

if Debug.allUnhide then
	for _, side in pairs(mission.coalition) do															--iterate through sides
		for _, country_ in pairs(side.country) do															--iterate through countries
			for _, categorie_ in pairs(country_) do
				if type(categorie_) == "table" and categorie_.group then
					for _, groups in pairs(categorie_) do
						for _, group in pairs(groups) do

							if group.hidden then
								group.hidden = false
							end

						end
					end
				end
			end
		end
	end
end

--met à jour ce lien dans le fichier mission
--FARP-Paphos-Beacon etc example
for _, side in pairs(mission.coalition) do
	for _, country in pairs(side.country) do
		if type(country) == "table" then
			for _, chapter in pairs(country) do
				if type(chapter) == "table" then
					for _, group in ipairs(chapter.group) do
						if group.route.points[1]  and group.route.points[1].task then
							if group.route.points[1].task.params.tasks then
								for _, task in ipairs(group.route.points[1].task.params.tasks) do
									if task.params and task.params.action and task.params.action.id and task.params.action.id == "TransmitMessage" then

										if oldMapResource[task.params.action.params.file] == "beacon.ogg" then
											mission.maxDictId = mission.maxDictId + 1
											task.params.action.params.subtitle = "DictKey_subtitle_"..mission.maxDictId
											dictionary["DictKey_subtitle_" .. mission.maxDictId] = ""

											mission.maxDictId = mission.maxDictId + 1
											task.params.action.params.file = "ResKey_advancedFile_"..mission.maxDictId

											mapResource["ResKey_advancedFile_" .. mission.maxDictId] = "beacon.ogg"


										else
											--garde le nom du fichier autre que beacon
											local tempOldFile = DeepCopy(oldMapResource[task.params.action.params.file])

											-- _affiche(tempOldFile, "tempOldFile: ")

											mission.maxDictId = mission.maxDictId + 1
											task.params.action.params.subtitle = "DictKey_subtitle_"..mission.maxDictId
											mission.maxDictId = mission.maxDictId + 1
											task.params.action.params.file = "ResKey_advancedFile_"..mission.maxDictId

											mapResource["ResKey_advancedFile_" .. mission.maxDictId] = tempOldFile

										end

									end
								end
							end
						end
					end
				end
			end
		end
	end
end


camp.waitingNextGen = false

if not (EndCampaign or camp.endCampaign )then
	dofile("../../../ScriptsMod."..VersionPackageICM.."/DC_EndCampaign.lua")
end

if PlayerFlight then

	if ListRequiredModules then
		local infoShow = false
		for _, module in pairs(ListRequiredModules) do

			if module and module ~= nil then

				if not infoShow then
					print("Note that this mission requires these modules:")
					infoShow = true
				end
				print("\n - "..tostring(module.name))

				for n, origine in pairs(module.origine) do
					print(" - -------==> from: "..tostring(origine))

				end
			end
		end
	end
end

--cree la table AirbasesCarrier
for baseName, base in pairs(db_airbases) do
	if base.unitname then
		AirbasesCarrier[base.unitname] = true
	end

end

--ajoute dans la table campL.Aircraft_Carriers.side
-- les noms des CV, CVN et CLA, tout porte aéronef
Aircraft_Carriers = {
	red = {},
	blue = {},
}
for side, coal in pairs(mission.coalition) do
	for _, country in pairs(coal.country) do
		if country.ship then
			for _, shipGroup in pairs(country.ship.group) do
				for _, shipUnit in pairs(shipGroup.units) do
					if shipUnit.name and AirbasesCarrier[shipUnit.name] then

						if Aircraft_Carriers[side] then
							Aircraft_Carriers[side] = {}
						end
						table.insert(Aircraft_Carriers[side], shipUnit.name)

						-- --ajoute le lien pedro <-> porte avions
						-- if pedroLinkCV[shipUnit.name] == nil then
						-- 	pedroLinkCV[shipUnit.name] = {}
						-- end
						-- pedroLinkCV[shipUnit.name].side = side
						-- pedroLinkCV[shipUnit.name].groupName = shipGroup.name
						-- pedroLinkCV[shipUnit.name].unitName = shipUnit.name

					end
				end
			end
		end
	end
end


-- AAA_Barrage = nil
-- --ajoute le preset AAA_Barrage s'il a été activé
-- if mission_ini.preset_AAA_Barrage and type(mission_ini.preset_AAA_Barrage) == "number" then
-- 	if mission_ini.preset_AAA_Barrage > 0 then
-- 		if Preset_AAA and Preset_AAA[mission_ini.preset_AAA_Barrage] then
-- 			AAA_Barrage = Preset_AAA[mission_ini.preset_AAA_Barrage]
-- 		end
-- 	end
-- end

-- if AAA_Barrage then
-- 	-- print("AAA_Barrage A : Adding trigger for AAA Barrage preset "..tostring(mission_ini.preset_AAA_Barrage))
-- 	AddFileTriggerTempo("AAA_barrage.lua", 1.5, "triggerOnce", { [1] = {["Predicate"] = "a_do_script_file"}})
-- end

AAA_Barrage = nil

local function loadAAAPreset(indexOpt)
    if indexOpt and type(indexOpt) == "number" and indexOpt > 0 and Preset_AAA and Preset_AAA[indexOpt] then
        return Preset_AAA[indexOpt]
    end
    return nil
end

local aaaBlue = loadAAAPreset(mission_ini.preset_AAA_Barrage_BLUE)
local aaaRed  = loadAAAPreset(mission_ini.preset_AAA_Barrage_RED)

if aaaBlue or aaaRed then
    AAA_Barrage = { BLUE = aaaBlue, RED = aaaRed }
    AddFileTriggerTempo("AAA_barrage.lua", 1.5, "triggerOnce", { [1] = {["Predicate"] = "a_do_script_file"}})
end

--wargame airlift : donnees pour la mission (zones, vols IA, charges) -> campL.wargame_airlift
WG_AirliftData = nil
if WG_AirliftBuildData then
	local okWG, errWG = pcall(WG_AirliftBuildData)
	if not okWG then
		AddLog("WG_AirliftBuildData ERREUR: "..tostring(errWG))
		WG_AirliftData = nil
	end
end

--wargame airlift : les zones Load / Drop sont ecrites dans le .miz (trigger zones visibles dans l'editeur)
--wargame airlift : les zones Load / Drop sont ecrites dans le .miz (trigger zones visibles dans l'editeur)
--DCE_Airlift.lua les relit par leur nom avec trigger.misc.getZone
--Les noms portent SCPT (proprietaire = scriptsMod) : WG_LOAD_SCPT_<slot> / WG_DROP_SCPT_<slot>
if WG_AirliftData and mission.triggers and mission.triggers.zones then
	for _, z in ipairs(WG_AirliftData.zones) do
		z.zoneName = "WG_"..string.upper(z.kind).."_SCPT_"..z.slot
		table.insert(mission.triggers.zones, {
			["x"] = z.x,
			["y"] = z.y,
			["radius"] = z.radius,
			["zoneId"] = GetFreeZoneId(),
			["color"] = (z.kind == "load") and { [1] = 0, [2] = 0.6, [3] = 1, [4] = 0.2 } or { [1] = 1, [2] = 0.5, [3] = 0, [4] = 0.2 },
			["hidden"] = false,
			["name"] = z.zoneName,
		})
	end

	--wargame airlift : degagement des points de chargement / depose (arbres et batiments).
	--Zones cachees WG_CLEAR_SCPT_<LOAD|DROP>_<slot> + les memes actions DCS que celles d'une mission faite a la main :
	--  arbres    : a_remove_scene_objects(zone, masque)        -> trigger "triggerStart" (au demarrage)
	--  batiments : a_scenery_destruction_zone(zone, 100)       -> trigger "triggerOnce" apres WG_AIRLIFT_CLEAR_DESTROY_S secondes
	--(meme ecriture que le bloc "Scenery Destruction" plus haut dans ce fichier)
	local clearList = WG_AirliftData.clear
	if clearList and #clearList > 0 then
		local clearIds = {}
		for _, c in ipairs(clearList) do
			local zoneId = GetFreeZoneId()
			c.zoneName = "WG_CLEAR_SCPT_"..string.upper(c.kind).."_"..c.slot
			table.insert(mission.triggers.zones, {
				["x"] = c.x,
				["y"] = c.y,
				["radius"] = c.radius,
				["zoneId"] = zoneId,
				["color"] = { [1] = 1, [2] = 0.2, [3] = 0.2, [4] = 0.1 },
				["hidden"] = true,
				["name"] = c.zoneName,
			})
			clearIds[#clearIds + 1] = zoneId
		end

		--arbres : au demarrage de la mission
		if WG_AIRLIFT_CLEAR_TREES then
			local mask = WG_AIRLIFT_CLEAR_TREES_MASK or 1
			local trigN = #mission.trigrules + 1
			local actionsStr = ""
			local actionsRules = {}
			for _, zoneId in ipairs(clearIds) do
				actionsStr = actionsStr.."a_remove_scene_objects("..zoneId..", "..mask..");"
				actionsRules[#actionsRules + 1] = {
					["objects_mask"] = mask,
					["predicate"] = "a_remove_scene_objects",
					["zone"] = zoneId,
				}
			end
			mission.trig.flag[trigN] = true
			mission.trig.conditions[trigN] = "return(true)"
			mission.trig.actions[trigN] = actionsStr
			mission.trig.funcStartup[trigN] = "if mission.trig.conditions["..trigN.."]() then mission.trig.actions["..trigN.."]() end"
			mission.trigrules[trigN] = {
				["rules"] = {},
				["eventlist"] = "",
				["actions"] = actionsRules,
				["predicate"] = "triggerStart",
				["comment"] = "WG airlift : remove trees",
			}
		end

		--batiments : apres un court delai
		if WG_AIRLIFT_CLEAR_BUILDINGS then
			local delay = WG_AIRLIFT_CLEAR_DESTROY_S or 5
			local trigN = #mission.trigrules + 1
			local actionsStr = ""
			local actionsRules = {}
			for _, zoneId in ipairs(clearIds) do
				actionsStr = actionsStr.."a_scenery_destruction_zone("..zoneId..", 100);"
				actionsRules[#actionsRules + 1] = {
					["type"] = 0,
					["destruction_level"] = 100,
					["zone"] = zoneId,
					["predicate"] = "a_scenery_destruction_zone",
					["ai_task"] = {
						[1] = "",
						[2] = "",
					},
				}
			end
			mission.trig.flag[trigN] = true
			mission.trig.conditions[trigN] = "return(c_time_after("..delay..") )"
			mission.trig.actions[trigN] = actionsStr.." mission.trig.func["..trigN.."]=nil;"
			mission.trig.func[trigN] = "if mission.trig.conditions["..trigN.."]() then mission.trig.actions["..trigN.."]() end"
			mission.trigrules[trigN] = {
				["rules"] = {
					[1] = {
						["predicate"] = "c_time_after",
						["seconds"] = delay,
					},
				},
				["eventlist"] = "",
				["predicate"] = "triggerOnce",
				["actions"] = actionsRules,
				["comment"] = "WG airlift : destroy buildings",
			}
		end

		AddLog("WG airlift: "..#clearList.." zone(s) de degagement ecrites (arbres="..tostring(WG_AIRLIFT_CLEAR_TREES)..", batiments="..tostring(WG_AIRLIFT_CLEAR_BUILDINGS)..")")
	end
end

--création d'un camp pour camp_status InGame nettement plus leger
--zones aaa de camp_zones : gardees dans camp pour la carte de debrief (DEBRIEF_ExportMap)
camp.AAA_Zones = AaaZonesForMission()

local campL = {

	debug = Debug.debug,
	debugInGamePopup = Debug.debugInGamePopup,
	debugTraceability = Debug.debugTraceability,                           --??? utile
	path = camp.path,
	title = camp.title,
	DCEManagerExe = os.getenv("DCEM_EXE_PATH") or "",	--vide si la mission n'a pas été générée par DCE_Manager
	mission = camp.mission,
	ScriptsMod = camp.ScriptsMod,
	version = camp.version,
	VersionPackageICM = camp.VersionPackageICM,
	Briefing_text = camp.Briefing_text,                           --??? utile

	date = camp.date,
	--weather
	weather = WeatherParams,

	SC_FullPlaneOnDeck = mission_ini.SC_FullPlaneOnDeck,										-- modification M37.d SuperCarrier
	CV_Vmax = Data_configuration.CV_Vmax,													-- modification M37.d SuperCarrier
	CV_windDeck = Data_configuration.CV_windDeck,													-- modification M37.d SuperCarrier
	CV_despawnAfterLanding = Data_configuration.CV_despawnAfterLanding,												-- modification M18.e despawn (e: option confMod)
	SC_CarrierIntoWind = string.lower(mission_ini.SC_CarrierIntoWind),												-- modification M36.d	MenuRadio request manual TurnIntoWind

	theatre = NameTheatreLower,
	EjectedPilotFrequency = EjectedPilotFrequency,
	EWR_frequency = EWR_DB,
	spotter = mission_ini.spotter,
	spotterAircraft = ListSpotterAircraft(),
	jammerOnBoard = jammerOnBoard,
	unitSystem = mission_ini.unitSystem,
	MinPercentDestroyed = MinPercentDestroyed,
	groundthreats = groundthreats,
	-- player = camp.player,
	-- camp.player.side
	-- camp.player.pack_n
	playerSide = (camp.player and camp.player.side) or "blue",
	playerPackN = (camp.player and camp.player.pack_n) or 1,
	targetPos = camp.targetPos,
	TableTransportPilotNames = camp.TableTransportPilotNames,
	silenceATC = camp.silenceATC,
	runwayCrateres = camp.runwayCraters,
	MissionFilename = camp.MissionFilename,
	boundary = camp.boundary,
	SAR = camp.SAR,
	ShipDamagedLast = camp.ShipDamagedLast,
	ShipHealth = camp.ShipHealth,
	ShipHealth0 = camp.ShipHealth0,
	BaseAirStart = camp.BaseAirStart,
	Aircraft_Carriers = Aircraft_Carriers,
	AAA_Barrage = AAA_Barrage,
	AAA_Zones = camp.AAA_Zones,		--zones aaa de camp_zones pour AAA_barrage.lua
	MsgForPlayerInMsn = MsgForPlayerInMsn,
	wargame_convoys = WG_ConvoysData or nil,	--convois logistiques wargame pour cette mission (nil si absent/non activé)
	wargame_airlift = WG_AirliftData or nil,	--logistique aerienne wargame (zones, vols IA, charges) pour cette mission
	flightTrack = (mission_ini.flightTrack == true or mission_ini.flightTrack == "all"),	--trace des vols (conf_mod) : lu par DCE_InGame
	flightTrackMode = (mission_ini.flightTrack == true and "players") or (mission_ini.flightTrack == "all" and "all") or "none",	--"none" | "players" | "all"
	-- if not camp.missionHistory then camp.missionHistory = {} end
	-- camp.missionHistory[camp.mission] = camp.date
}

--infos des vols pour DCE_InGame : campL.groupInfo[nom du groupe] = { task, pack, target, planeGuard }
--le nom du groupe est cosmetique : en jeu, c'est cette table qui donne la tache et le n° de pack (propre a chaque camp)
--target = nom de la cible du vol, lu par DEBRIEF_StatsEvaluation (DC_Final_steps retire DCE_targetName des groupes)
do
	local flightByName = {}
	for _, packs in pairs(ATO or {}) do
		for packN, pack in pairs(packs) do
			for _, flights in pairs(pack) do
				if type(flights) == "table" then
					for _, flight in pairs(flights) do
						if type(flight) == "table" and flight.groupName then
							--escales helico (LandRefuel) : positions lues par DEBRIEF_StatsEvaluation
							local stops
							for _, pt in ipairs(flight.route or {}) do
								if pt.id == "LandRefuel" then
									stops = stops or {}
									table.insert(stops, { x = pt.x, y = pt.y })
								end
							end
							flightByName[flight.groupName] = { task = flight.task, pack = packN, target = flight.target_name, refuel = stops }
						end
					end
				end
			end
		end
	end

	campL.groupInfo = {}
	for _, side in pairs(mission.coalition) do
		for _, country in pairs(side.country) do
			for _, category in ipairs({ "plane", "helicopter" }) do
				for _, group in pairs(country[category] and country[category].group or {}) do
					--un groupe de recuperation MP porte le nom de son vol precede de "Recovery "
					local flightName = string.gsub(group.name, "^Recovery ", "")
					local info = flightByName[flightName]
					if info then
						campL.groupInfo[group.name] = { task = info.task, pack = info.pack, target = info.target, planeGuard = group.DCE_planeGuard, refuel = info.refuel }
					end
					--DC_Final_steps retire briefing_name de tous les WP : DCE_Refuel en a besoin sur l'escale
					--(seulement si le WP est bien un atterrissage, voir refuelStopFix)
					for _, point in ipairs(group.route and group.route.points or {}) do
						if point.name == "LandRefuel" and point.type == "LandingReFuAr" then
							point.briefing_name = "LandRefuel"
						end
					end
				end
			end
		end
	end
end



local c_lua2miz = os.clock()

-- if not camp.date.CampTotalTimeS then
-- 	camp.date.CampTotalTimeS = CampTotalTimeS
-- end
CampTotalTimeS = SecondsBetween(camp.dateInit, camp.date)
CampTotalTimeH = CampTotalTimeS /3600
camp.date.CampTotalTimeS = CampTotalTimeS
camp.date.CampTotalTimeH = CampTotalTimeH

--fiabilise la date ecrite dans le .miz : base_mission.miz est recharge au debut de ce fichier,
--ce qui remet mission.date a la date du miz de base (cas du saut temporel, 1ere passe).
--camp.date est la reference (c'est elle qui alimente camp_status, conf_mod et les triggers).
if camp.date and camp.date.day and camp.date.month and camp.date.year then
	if not mission.date then mission.date = {} end

	if mission.date.Day ~= camp.date.day or mission.date.Month ~= camp.date.month or mission.date.Year ~= camp.date.year then
		AddLog("MainNM date du .miz corrigee : "..tostring(mission.date.Day).."."..tostring(mission.date.Month).."."..tostring(mission.date.Year)
			.." -> "..camp.date.day.."."..camp.date.month.."."..camp.date.year.." (TimeJump="..tostring(TimeJump)..")")
	end

	mission.date.Day = camp.date.day
	mission.date.Month = camp.date.month
	mission.date.Year = camp.date.year
else
	AddLog("MainNM ATTENTION: camp.date incomplete, date du .miz non corrigee")
end

--change la boundary de la mission en fonction du camp
SetBoundaryFromCamp()

-- met à jour la date de camp dans conf_mod.lua
--TODO UpdateConfMod utile?
-- UpdateConfModSuite(nil, camp.date, "MAIN_NextMission "..debug.getinfo(1).currentline)
UpdateConfMod(nil, camp.date, "MAIN_NextMission "..debug.getinfo(1).currentline)


--on traite tous les fichiers uniquement si ça vaut le coup
--bref, si DCE à trouver un siege au joueur
if PlayerFlight then

	local c_miz = os.clock()

	MemMark("avant serialisation mission (.miz)")


	----- create temporary content files of new mission file -----
	misStr = "mission = " .. TableSerialization(mission, 0)
	local misFile = io.open("misFile.lua", "w") or error("Failed to open debug file")																	--mission
	misFile:write(misStr)
	misFile:close()

	optStr = "options = " .. TableSerialization(options, 0)
	local optFile = io.open("optFile.lua", "w") or error("Failed to open debug file")																	--options
	optFile:write(optStr)
	optFile:close()

	warStr = "warehouses = " .. TableSerialization(warehouses, 0)
	local warFile = io.open("warFile.lua", "w") or error("Failed to open debug file")																	--warehouses
	warFile:write(warStr)
	warFile:close()

	dicStr = "dictionary = " .. TableSerialization(dictionary, 0)
	local dicFile = io.open("dicFile.lua", "w") or error("Failed to open debug file")																	--dictionary
	dicFile:write(dicStr)
	dicFile:close()

	resStr = "mapResource = " .. TableSerialization(mapResource, 0)
	local resFile = io.open("resFile.lua", "w")	 or error("Failed to open debug file")																	--mapResource
	resFile:write(resStr)
	resFile:close()

	local gciStr = "GCI = " .. TableSerialization(GCI, 0)
	local gciFile = io.open("GCIdata.lua", "w") or error("Failed to open debug file")																	--GCI data file (EWR radars, AWACS, interceptors)
	gciFile:write(gciStr)
	gciFile:close()

	local cmpStr = "camp = " .. TableSerialization(camp, 0)
	local cmpFile = io.open("Active/camp_status.lua", "w") or error("Failed to open debug file")																--campaign status file
	cmpFile:write(cmpStr)
	cmpFile:close()

	local cmpL_Str = "campL = " .. TableSerialization(campL, 0)
	local cmpL_File = io.open("campL.lua", "w") or error("Failed to open debug file")																	--campaign status file
	cmpL_File:write(cmpL_Str)
	cmpL_File:close()

	t_lua2miz = t_lua2miz + (os.clock() - c_lua2miz)

	----- create new mission file and add content files -----

	-- numero de la mission archivee (nil en mode "__Old" : un seul fichier, a plat)
	local nbNum = nil
	local NbMission
	if mission_ini.backupAllMissionFiles and mission_ini.backupAllMissionFiles == true then
		nbNum = camp.mission
		if not Firstmission_flag then
			nbNum = camp.mission - 1
			if Skipmission_flag then nbNum = nbNum + 1 end
		end
		NbMission = string.format("__%02d", nbNum)
	else
		NbMission = "__Old"
	end

	local miz
	if Firstmission_flag then
		local archName = camp.title .. "_first" .. NbMission .. ".miz"
		local archPath = "../" .. camp.title .. "/" .. DebriefFilePath(nbNum, archName)
		if not (mission_ini.backupAllMissionFiles and mission_ini.backupAllMissionFiles == true) then
			os.remove(archPath)
		end
		os.rename("../" .. camp.title .. "_first.miz", archPath)
		miz = minizip.zipCreate("../" .. camp.title .. "_first.miz")
	else
		local archName = camp.title .. "_ongoing" .. NbMission .. ".miz"
		local archPath = "../" .. camp.title .. "/" .. DebriefFilePath(nbNum, archName)
		if Skipmission_flag then
			os.remove(archPath)
		end
		local res = os.rename("../" .. camp.title .. "_ongoing.miz", archPath)
		miz = minizip.zipCreate("../" .. camp.title .. "_ongoing.miz")
	end


	for filename, content in pairs(existing_files) do
		if content then
			if filename:match("mapResource") or filename:match("dictionary") then
				-- Ajouter directement dans le .miz sans sauvegarde sur disque
				-- miz:zipAddFileFromString(filename, content)
			else
				-- Extraire uniquement le nom du fichier (supprimer "l10n/DEFAULT/")
				local temp_filename = filename:match("[^/]+$")

				-- Écrire dans le répertoire courant
				local temp_file = io.open(temp_filename, "wb")
				if temp_file then
					temp_file:write(content)
					temp_file:close()

					-- Ajouter au fichier .miz avec son chemin original
					miz:zipAddFile(filename, temp_filename)

					-- Supprimer le fichier temporaire
					os.remove(temp_filename)
				else
					print("Impossible d'écrire le fichier temporaire : " .. temp_filename)
				end
			end
		else
			print("Contenu vide ou nil pour le fichier : " .. filename)
		end
	end


	miz:zipAddFile("mission", "misFile.lua")
	miz:zipAddFile("options", "optFile.lua")
	miz:zipAddFile("warehouses", "warFile.lua")
	miz:zipAddFile("l10n/DEFAULT/dictionary", "dicFile.lua")
	miz:zipAddFile("l10n/DEFAULT/mapResource", "resFile.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_EventsTracker.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_EventsTracker.lua")
	miz:zipAddFile("l10n/DEFAULT/GCIdata.lua", "GCIdata.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_GCIscript.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_GCIscript.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_ARM_Defence_Script.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_ARM_Defence_Script.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_BombMon.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_BombMon.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_Attack.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Attack.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_AFAC.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_AFAC.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_CustomTasksScript.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_CustomTasksScript.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_Refuel.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Refuel.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_AirGroundAttackScript.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_AirGroundAttackScript.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_CarrierIntoWindScript.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_CarrierIntoWindScript.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_Util_Common.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Util_Common.lua")					-- Chantier A DCE InGame
	miz:zipAddFile("l10n/DEFAULT/DCE_Altitude.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Altitude.lua")
	if SCAN_RELIEF then
		miz:zipAddFile("l10n/DEFAULT/DCE_ScanRelief.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_ScanRelief.lua")
	end
	if ReliefDataFile then
		miz:zipAddFile("l10n/DEFAULT/"..ReliefDataFile, "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/"..ReliefDataFile)
	end
	miz:zipAddFile("l10n/DEFAULT/DCE_Convoys.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Convoys.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_Airlift.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Airlift.lua")
	miz:zipAddFile("l10n/DEFAULT/DCE_RadioF10.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_RadioF10.lua")					-- Renomme depuis AddCommandRadioF10.lua (Modification M29)
	miz:zipAddFile("l10n/DEFAULT/DCE_Background.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Background.lua")					-- Chantier B2 DCE InGame
	miz:zipAddFile("l10n/DEFAULT/Fuel_Check.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/Fuel_Check.lua")								-- Norman99 modification M57_a
	miz:zipAddFile("l10n/DEFAULT/ATC_ShutUp_GENERIC.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/ATC_ShutUp_GENERIC.lua")				-- Psyko modification M59_a
	miz:zipAddFile("l10n/DEFAULT/DCE_Pedro.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Pedro.lua")									-- Pedro TEST
	-- miz:zipAddFile("l10n/DEFAULT/camp_status.lua", "Active/camp_status.lua")
	miz:zipAddFile("l10n/DEFAULT/camp_status.lua", "campL.lua")
	-- miz:zipAddFile("l10n/DEFAULT/FlightPlan_Generator_Debug.txt", "Debug/FlightPlan_Generator_Debug.txt")
	miz:zipAddFile("l10n/DEFAULT/DCE_SAR.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_SAR.lua")

	--systeme Cercle City arrete pour l'instant : DCE_Cercle_City.lua n'est plus ajoute au .miz (ni charge, voir plus haut)
	-- if camp.theatre  == "Caucasus" then
	-- 	miz:zipAddFile("l10n/DEFAULT/DCE_Cercle_City.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_Cercle_City.lua")
	-- end

	miz:zipAddFile("l10n/DEFAULT/DCE_bombOnRunway.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/DCE_bombOnRunway.lua")
	miz:zipAddFile("l10n/DEFAULT/CG_ArtySpotter.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/CG_ArtySpotter.lua")

	if AAA_Barrage then
		miz:zipAddFile("l10n/DEFAULT/AAA_barrage.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/AAA_barrage.lua")
	end

	if not existing_files["l10n/DEFAULT/beacon.ogg"] then
		miz:zipAddFile("l10n/DEFAULT/beacon.ogg", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/beacon.ogg")
	end

	miz:zipAddFile("l10n/DEFAULT/beaconsilent.ogg", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/beaconsilent.ogg")
	miz:zipAddFile("l10n/DEFAULT/ejectionRadioBeacon.ogg", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/ejectionRadioBeacon.ogg")

	if mission_ini.load_mist then
		miz:zipAddFile("l10n/DEFAULT/mist.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/mist.lua")							-- modification M60 CTLD
	end
	if mission_ini.load_CTLD then
		miz:zipAddFile("l10n/DEFAULT/CTLD.lua", "../../../ScriptsMod."..VersionPackageICM.."/Mission Scripts/CTLD.lua")							-- modification M60 CTLD
	end


	local screenTemp = {}
	local findValue

	for _, filename in ipairs(BriefingImagesB) do
		findValue = false

		for _, fileTemp in ipairs(screenTemp) do
			if filename == fileTemp then
				findValue = true
				break
			end
		end

		if not findValue then
			table.insert(screenTemp, filename)
		end
	end



	for _,  filename in ipairs(BriefingImagesR) do
		findValue = false

		for _, fileTemp in ipairs(screenTemp) do
			if filename == fileTemp then
				findValue = true
				break
			end
		end

		if not findValue then
			table.insert(screenTemp, filename)
		end
	end

	-- Fonction de similarité (basique, mais efficace pour ce cas)
	local function areSimilar(str1, str2)
		if #str1 == #str2 then
			return true
		elseif math.abs(#str1 - #str2) <= 3 then -- Tolérance sur la longueur
			return true
		end
		return false
	end

	for _, filename in ipairs(screenTemp) do
		if type(filename) == "string" and string.len(filename) > 0 then
			local file_path = "Images/" .. filename

			-- Vérification d'existence du fichier
			local file = io.open(file_path, "rb")
			if file then
				file:close()

				-- On extrait juste le nom du fichier sans le chemin
				local actual = file_path:sub(8) -- Supprime "Images/"
				local expected = filename

				-- Vérification uniquement si les noms semblent similaires
				if areSimilar(expected, actual) and expected ~= actual then
					print("  Potential problem with encoding or invisible characters :")
					print(" -> Expected name : " .. expected)
					print(" -> Real name    : " .. actual)
					print(" -> Bytes expected:", string.byte(expected, 1, #expected))
					print(" -> Bytes real   :", string.byte(actual, 1, #actual))
				end

				-- Ajout au zip si tout va bien
				miz:zipAddFile("l10n/DEFAULT/" .. filename, file_path)
			else
				-- print("  File not found : " .. file_path)
				AddLog("Warning: Briefing image file not found: " .. file_path)
			end
		end
	end



	if HumainInterceptor then
		miz:zipAddFile("l10n/DEFAULT/alarme.wav" , "Sounds/alarme.wav")
	end

	miz:zipClose()

	MemMark("apres creation du .miz")

	t_miz = t_miz + (os.clock() - c_miz)

end -- PlayerFlight onverture/fermeture du fichier .miz


local c_lua2File = os.clock()

----- remove temporary content files -----
os.remove("misFile.lua")
os.remove("optFile.lua")
os.remove("warFile.lua")
os.remove("dicFile.lua")
os.remove("resFile.lua")
os.remove("GCIdata.lua")
os.remove("campL.lua")

if not Debug.debug then
	--delete mission temporary files
	os.remove("../"..camp.title.."/Debug/FlightPlan_FLIGHT_Debug.txt")
end


if Debug.debug then
	local data_str = "campL = " .. TableSerialization(campL, 0)							--make a string
	local dataFile = io.open("Debug/campL.lua", "w") or error("Failed to open debug file")
	dataFile:write(data_str)											--save new data
	dataFile:close()

	data_str = "mapResource = " .. TableSerialization(mapResource, 0)									--make a string
	dataFile = io.open("Debug/mapResource.lua", "w") or error("Failed to open debug file")
	dataFile:write(data_str)											--save new data
	dataFile:close()
end

----- save updated status files  -----
table.sort(oob_air.blue, function(a, b) return a.type:upper() < b.type:upper() end)
table.sort(oob_air.red, function(a, b) return a.type:upper() < b.type:upper() end)

local air_str = "oob_air = " .. TableSerialization(oob_air, 0)							--make a string
local airFile = io.open("Active/oob_air.lua", "w") or error("Failed to open debug file")
airFile:write(air_str)											--save new data
airFile:close()

local ground_str = "oob_ground = " .. TableSerialization(oob_ground, 0)							--make a string
local groundFile = io.open("Active/oob_ground.lua", "w") or error("Failed to open debug file")
groundFile:write(ground_str)											--save new data
groundFile:close()

local tgt_str = "targetlist = " .. TableSerialization(targetlist, 0)							--make a string
local tgtFile = io.open("Active/targetlist.lua", "w") or error("Failed to open debug file")
tgtFile:write(tgt_str)											--save new data
tgtFile:close()

local scen_str = "oob_scen = " .. TableSerialization(oob_scen, 0)									--make a string
local scenFile = io.open("Active/oob_scen.lua", "w") or error("Failed to open debug file")
scenFile:write(scen_str)											--save new data
scenFile:close()

local trigStr = "camp_triggers = " .. TableSerializationAG_triggers(camp_triggers, 0)
local trigFile = io.open("Active/camp_triggers.lua", "w") or error("Failed to open debug file")
trigFile:write(trigStr)
trigFile:close()

local miss_str = "last_Mission = " .. TableSerialization(mission, 0, { writeNumericTable = true })							--make a string
local missFile = io.open("Active/last_Mission.lua", "w") or error("Failed to open debug file")
missFile:write(miss_str)											--save new data
missFile:close()

local loadout_str = "Loadouts_archive = " .. TableSerialization(LoadoutsList, 0)	--make a string
local loadoutFile = io.open("Active/Loadouts_archive.lua", "w") or error("Failed to open debug file")
loadoutFile:write(loadout_str)											--save new data
loadoutFile:close()

if DbgBaseTrace then DbgBaseTrace("MAIN_NextMission: avant ecriture Active/db_airbases") end	-- DIAG

local airbases_Str = "db_airbases = " .. TableSerialization(db_airbases, 0)
trigFile = io.open("Active/db_airbases.lua", "w") or error("Failed to open debug file")
trigFile:write(airbases_Str)
trigFile:close()

if camp_ZoneSAR then
	local ZoneSAR_str = "camp_ZoneSAR = " .. TableSerialization(camp_ZoneSAR, 0)							--make a string
	local ZoneSARFile = io.open("Active/camp_ZoneSAR.lua", "w") or error("Failed to open debug file")
	ZoneSARFile:write(ZoneSAR_str)											--save new data
	ZoneSARFile:close()
end

t_lua2File = t_lua2File + (os.clock() - c_lua2File)

MemMark("apres ecriture Active/*.lua")

--reset TimeJump pour eviter les erreurs de mission suivante
TimeJump = false



----------------------------------------------------------------
-- Crée un dossier s'il n'existe pas (Windows, Lua 5.1, DCS safe)
-- Pourquoi : mkdir ne génère pas d'erreur si le dossier existe
----------------------------------------------------------------
local function ensureDir(path)
    if not path or path == "" then
        return
    end
    os.execute('mkdir "' .. path .. '" >nul 2>nul')
end


----------------------------------------------------------------
-- Liste les fichiers d'un dossier (sans sous-dossiers)
-- Pourquoi : nécessaire pour copie récursive en Lua pur
----------------------------------------------------------------
local function listFiles(path)
    local p = io.popen('dir "' .. path .. '" /b /a-d')
    if not p then
        return {}
    end

    local t = {}
    for file in p:lines() do
        t[#t + 1] = file
    end
    p:close()
    return t
end


----------------------------------------------------------------
-- Liste les sous-dossiers d'un dossier
-- Pourquoi : permet la récursion de copyDir
----------------------------------------------------------------
local function listDirs(path)
    local p = io.popen('dir "' .. path .. '" /b /ad')
    if not p then
        return {}
    end

    local t = {}
    for dir in p:lines() do
        t[#t + 1] = dir
    end
    p:close()
    return t
end


----------------------------------------------------------------
-- Copie un fichier binaire
-- Pourquoi : copie fiable des .miz et fichiers Active
----------------------------------------------------------------
local function copyFile(src, dst)
    local f1 = io.open(src, "rb")
    if not f1 then
        return
    end

    local data = f1:read("*all")
    f1:close()

    local parentDir = dst:match("^(.*)\\[^\\]+$")
    ensureDir(parentDir)

    local f2 = io.open(dst, "wb")
    if not f2 then
        error("Failed to open destination file : " .. tostring(dst))
    end

    f2:write(data)
    f2:close()
end


----------------------------------------------------------------
-- Copie récursive d'un dossier
-- Pourquoi : remplacement propre de xcopy /E
----------------------------------------------------------------
local function copyDir(src, dst)
    ensureDir(dst)

    for _, file in ipairs(listFiles(src)) do
        copyFile(src .. "\\" .. file, dst .. "\\" .. file)
    end

    for _, dir in ipairs(listDirs(src)) do
        copyDir(src .. "\\" .. dir, dst .. "\\" .. dir)
    end
end


----------------------------------------------------------------
-- Sauvegarde Debug / Backup mission
-- Pourquoi : archivage sûr, exécuté UNE fois par mission
----------------------------------------------------------------
local c_backup = os.clock()

function BackupFilesMission()
	if (Debug.debug or mission_ini.backupAllMissionFiles) and PlayerFlight then

		local fileName
		local folderName = "Debug"

		if Firstmission_flag then
			fileName   = camp.title .. "_first.miz"
			folderName = folderName .. "\\mission_01"
		else
			fileName   = camp.title .. "_ongoing.miz"
			folderName = folderName .. "\\mission_" .. string.format("%02d", camp.mission)
		end

		ensureDir(folderName)

		-- Copie du .miz
		copyFile("..\\" .. fileName, folderName .. "\\" .. fileName)

		-- Copie du dossier Active
		copyDir("Active", folderName .. "\\Active")
	end
end

t_backup = t_backup + (os.clock() - c_backup)



	-- print("MAIN_NM test start")

	-- print(string.format(
	-- 	"PERF MainNM: total=%.2fs | t_miz=%.2fs | t_lua2miz=%.2fs | t_lua2File=%.2fs |  t_backup=%.2fs | ",
	-- 	os.clock() - t0,
	-- 	t_miz,
	-- 	t_lua2File,
	-- 	t_lua2miz,
	-- 	t_backup
	-- ))

	-- print("MAIN_NM test fin")

	MemSnapshot("fin de passe")
MemLine(string.format("passe %d | PIC observe : %.1f Mo (%s)", MemTrace.passe, MemTrace.pic / 1024, tostring(MemTrace.picLabel)))
if MemOrigInclude then Include = MemOrigInclude end		--retire le wrapper de mesure

