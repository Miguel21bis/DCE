
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["DCEM_Function.lua"] = "1.4.2"
-------------------------------------------------------------------------------------------------------


--function type DCS, ne pas changer la casse
function aircraft_task(taskName)
	return taskName
end



pathScriptsMod = pathScriptsMod or  "C:/Users/miguel/Saved Games/DCS/Mods/tech/DCE/ScriptsMod.NG"
-- pathCampaign = pathCampaign or  "C:/Users/miguel/Saved Games/DCS/Mods/tech/DCE/Missions/Campaigns/Hot War in The Cold - Fishbed"

-- print("debug pathCampaign "..tostring(pathCampaign))
-- Si UTIL_Include.lua est déjà chargé (cas DCE_Manager, qui passe par
-- DCEM_Bootstrap.lua), on utilise IncludeOnce : le fichier est trouvé où qu'il
-- soit rangé, et il n'est pas rechargé s'il l'est déjà - ce qui évite au passage
-- de déclencher un faux avertissement de compatibilité via le relais resté à la
-- racine. Sinon (chaîne .bat -> luae.exe), on garde l'appel historique.
-- Écrit pour rester valable en Lua 5.1 comme en 5.4.
if type(IncludeOnce) == "function" then
	IncludeOnce("UTIL_Data.lua")
else
	dofile(pathScriptsMod.."/UTIL_Data.lua")
end

dofile(pathCampaign.."/Init/oob_air_init.lua")

local debugTab = {}

-- Applique l'heritage (inheritedFrom) AVANT de lire Data_divers : sinon un type qui n'est jouable que par
-- heritage (SA342M ...) est absent de Playable_m et de TabSquad. Les anomalies vont dans Debug/DCEM_debugTab.lua.
-- pcall : un souci d'heritage ne doit jamais empecher DCE_Manager de demarrer.
do
	local okInh, inhResult = pcall(InheritedFromProcessing)
	if okInh then
		if type(inhResult) == "table" and #inhResult > 0 then
			debugTab["inheritance"] = inhResult
		end
	else
		debugTab["inheritanceError"] = tostring(inhResult)
	end
end


--function to turn a table into a string
local function TableSerialization(t, i)

	local text = "{\n"
	local tab = ""
	for n = 1, i + 1 do															--controls the indent for the current text line
		tab = tab .. "\t"
	end
	for k,v in pairs(t) do
		if type(k) == "string" then
			text = text .. tab .. "['" .. k .. "'] = "
		else
			text = text .. tab .. "[" .. k .. "] = "
		end
		if type(v) == "string" then
			text = text .. "'" .. v .. "',\n"
		elseif type(v) == "number" then
			text = text .. v .. ",\n"
		elseif type(v) == "table" then
			text = text .. TableSerialization(v, i + 1)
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
	for n = 1, i do																--indent for closing bracket is one less then previous text line
		tab = tab .. "\t"
	end
	if i == 0 then
		text = text .. tab .. "}\n"												--the last bracket should not be followed by an comma
	else
		text = text .. tab .. "},\n"											--all brackets with indent higher than 0 are followed by a comma
	end
	return text
end


-- récupère le chemin du script actuel (UTIL_Functions.lua)
local currentScript = debug.getinfo(1).source:sub(2)
local baseDir = currentScript:match("(.*/)") or "./"

function mergeTablesDeep(target, source)
    for k, v in pairs(source) do
        if type(v) == "table" then
            target[k] = target[k] or {}
            mergeTablesDeep(target[k], v)
        else
            target[k] = v
        end
    end
end


-- Charge les mods d'un dossier, exécute chaque fichier dans un env isolé
-- relativeFolder = "../../../Missions/Campaigns/"..camp.title.."/Mods" par exemple
-- ACCEPT_NEW_TABLES = true --toutes les tables créées par le mod seront ajoutées à _G
function LoadModData(relativeFolder, ACCEPT_NEW_TABLES)

    ACCEPT_NEW_TABLES = not not ACCEPT_NEW_TABLES

    for _, fullpath in ipairs(modFiles or {}) do
        if fullpath:match("%.lua$") then

            -- print("DCE : Chargement MOD -> " .. fullpath)

            -- environnement isolé mais qui écrit dans _G directement
            local env = setmetatable({}, { __index = _G, __newindex = _G })

            -- chargement du fichier UNE SEULE FOIS
            local chunk, loadErr = loadfile(fullpath, "t", env)

            if not chunk then
                print("DCE ERROR : loadfile failed for " .. fullpath .. " : " .. tostring(loadErr))
            else
                local ok, execErr = pcall(chunk)

                if not ok then
                    print("DCE ERROR : execution failed for " .. fullpath .. " : " .. tostring(execErr))
                else
                    -- OPTION : si tu veux limiter aux tables uniquement
                    if ACCEPT_NEW_TABLES then
                        for k, v in pairs(env) do
                            if type(k) == "string" and type(v) == "table" then
                                _G[k] = v
                            end
                        end
                    end
                end
            end

        end
    end

end

-- LoadModData("Mods", true)

-- if Data_divers["a_37_dragonfly"] then
-- 	print(" a_37_dragonfly FOUND !!!! ")
-- else
-- 	print(" a_37_dragonfly BUUUUG !!!! ")
-- end

-- os.execute 'pause'
--******************************************************************--
--******************************************************************--
--********* Function qui return les Task possible par type d'avion
--******************************************************************--
--******************************************************************--

local taskByPlane = {}

-- taskByPlane est rempli plus bas (après la lecture des entry.lua, qui sert aussi aux radios) :
-- tâches de TOUS les types connus, noms de squad ("Strike", "Anti-ship Strike" ...), avec avertissements.


--******************************************************************--
--******************************************************************--
--********* Function qui return les avions playable
--******************************************************************--
--******************************************************************--

local Playable_m = {}
for planeType, value in pairs(Data_divers) do
    if value.playable then
        Playable_m[planeType] = true
    end
end

local Playable_Num = {}
for planeType, value in pairs(Data_divers) do
    if value.playable then
        Playable_Num[#Playable_Num + 1] = planeType
    end
end
table.sort(Playable_Num)


--******************************************************************--
--******************************************************************--
--********* Function qui retourne tous les avions/helicopter
--******************************************************************--
--******************************************************************--

-- types qui servent de base a d'autres (heritage) et ne sont pas jouables : jamais proposes dans l'editeur
local isBaseOnly = {}
for _, value in pairs(Data_divers) do
    if type(value) == "table" then
        for _, key in ipairs({ "inheritedFrom", "inherited_APA_From", "inherited_All_Mod_From" }) do
            local parent = value[key]
            if parent and Data_divers[parent] and not Data_divers[parent].playable then
                isBaseOnly[parent] = true
            end
        end
    end
end
-- un type qui se designe lui-meme comme parent (ex. F-14B) est un vrai type
for planeType, value in pairs(Data_divers) do
    if type(value) == "table" and value.inherited_All_Mod_From == planeType then
        isBaseOnly[planeType] = nil
    end
end

local all_PlaneHeli = {}
for planeType in pairs(Data_divers) do
    if not isBaseOnly[planeType] then
        all_PlaneHeli[#all_PlaneHeli + 1] = planeType
    end
end

table.sort(all_PlaneHeli)

--******************************************************************--
--******************************************************************--
--********* Function qui retourne tous all_Country
--******************************************************************--
--******************************************************************--

local all_Country = {}
for n, value in pairs(DataCountry) do
    all_Country[#all_Country + 1] = value.name
end

table.sort(all_Country)

--******************************************************************--
--******************************************************************--
--********* Function qui retourne tous all_callsign_west
--******************************************************************--
--******************************************************************--

local all_callsign_west = {}

for typeFct, callSigns in pairs(Callsign_west) do
    if type(callSigns) == "table" then

        all_callsign_west[typeFct] = {}  --  IMPORTANT

        for k, value in pairs(callSigns) do
            if value ~= nil then
                all_callsign_west[typeFct][k] = value
            end
        end
    end
end


--******************************************************************--
--******************************************************************--
--********* Function qui retourne tous all_specific_callsigns
--******************************************************************--
--******************************************************************--

local all_specific_callsigns = {}

for aircraft, countries in pairs(SpecificCallnames) do
    if type(countries) == "table" then

        all_specific_callsigns[aircraft] = {}

        for country, callSigns in pairs(countries) do
            if type(callSigns) == "table" then

                all_specific_callsigns[aircraft][country] = {}

                -- for _, value in pairs(callSigns) do
                --     if value ~= nil then
                --         all_specific_callsigns[aircraft][country][#all_specific_callsigns[aircraft][country] + 1] = value
                --     end
                -- end

                for id, value in pairs(callSigns) do
                    if value ~= nil then
                        all_specific_callsigns[aircraft][country][id] = value
                    end
                end

            end
        end
    end
end

--******************************************************************--
--******************************************************************--
--********* Function qui return un string Type/NameSquad/base
--      Pour le clonage de campaign
--******************************************************************--
--******************************************************************--

-- local oldSquadName = ""
-- local newSquadName = ""

-- local playerSide = "blue"
local playerSide

--affiche le type d'avion selectionné et son squadrons
for side, squadTL in  pairs(oob_air) do
	for squad_n, squad in  pairs(squadTL) do
		if squad.player then
			-- playerPlane = squad.type
			-- playerSquad = squad.name
			-- playerCountry = squad.country
			playerSide = side
		end
	end
end

debugTab["playerSide"] = playerSide

--TIPS sort (attention suite à un tri, la boucle doit etre fait avec ipairs)
local oobAirSide = oob_air[playerSide]
table.sort(oobAirSide, function(a, b) return a.type:upper() < b.type:upper() end)

local nType = 1
local tabSquad = {}

debugTab["A"] = {}
debugTab["B"] = {}
for m , unit in ipairs(oobAirSide) do

    table.insert(debugTab["A"],unit.type)

	if Playable_m[unit.type] then
        table.insert(debugTab["B"],unit.type)
		table.insert(tabSquad, nType, unit.type.." | "..unit.name.." | "..unit.base)
        -- table.insert(tabSquad, unit.type.." | "..unit.name.." | "..unit.base)

		nType = nType + 1
	end
end



debugTab["C"] = nType

--******************************************************************--
--******************************************************************--
--********* Function qui retourne les plages de fréquence utilisables
--          par module, RADIO PAR RADIO (pas de fusion pour la campagne)
--
--  radioRanges[module] = {
--      default = false,            -- true : aucune donnée radio trouvée pour ce module
--                                  --        (plage 100-156 par défaut, à traiter comme "inconnu")
--      radios  = {
--          { name = "UHF", source = "panelRadio", nbCanal = 20,
--            ranges = { { min = 225, max = 399.975 } } },
--          ...
--      },
--  }
--  Fréquences en MHz.
--  source : "panelRadio" | "HumanRadio" | "default"
--
--  radioData[module] = { panelRadio = {...}, HumanRadio = {...} } : les données brutes de DCS
--  (panelRadio avec name / range / channels{name,default,modulation,connect}, HumanRadio),
--  même forme que dans entry.lua. Absent du tableau = aucune donnée trouvée pour ce module.
--
--  radioInfo : diagnostic (dcsRoot, dcsRootSource, savedGames, scanned, files, missing, modules,
--  withData, seconds, error) pour que DCE_Manager sache si la lecture a marché.
--  Chaque Debug/RadioRangeModule_<module>.lua commence par une ligne de diagnostic.
--******************************************************************--
--******************************************************************--

-- Liste de plages {min,max} depuis { min, max } ou { {min,max}, ... } ou { {min=,max=}, ... }
-- (les tables avec metatable sont les "stubs" du bac à sable de DataDiscoveryA2 : on les ignore)
local function ToRangeList(r)
    local list = {}
    if type(r) ~= "table" or getmetatable(r) then return list end

    local function add(a, b)
        if type(a) == "number" and type(b) == "number" and b > a then
            list[#list + 1] = { min = a, max = b }
        end
    end

    if type(r[1]) == "number" then
        add(r[1], r[2])
    elseif type(r.min) == "number" then
        add(r.min, r.max)
    else
        for i = 1, #r do
            local e = r[i]
            if type(e) == "table" and not getmetatable(e) then
                if type(e[1]) == "number" then
                    add(e[1], e[2])
                else
                    add(e.min, e.max)
                end
            end
        end
    end
    return list
end

-- Radios d'une entrée de Data_divers : panelRadio en priorité, sinon HumanRadio
local function RadiosOfModule(m)
    local radios = {}

    local panel = m.panelRadio
    if type(panel) == "table" and not getmetatable(panel) then
        local idx = {}
        for k, _ in pairs(panel) do
            if type(k) == "number" then idx[#idx + 1] = k end
        end
        table.sort(idx)

        for _, k in ipairs(idx) do
            local p = panel[k]
            if type(p) == "table" and not getmetatable(p) then
                local ranges = ToRangeList(p.range)
                if #ranges > 0 then
                    local nb = 0
                    if type(p.channels) == "table" and not getmetatable(p.channels) then
                        nb = #p.channels
                    end
                    radios[#radios + 1] = {
                        name    = (type(p.name) == "string") and p.name or ("Radio " .. k),
                        source  = "panelRadio",
                        nbCanal = nb,
                        ranges  = ranges,
                    }
                end
            end
        end
    end

    local h = m.HumanRadio
    if #radios == 0 and type(h) == "table" and not getmetatable(h) then
        local ranges = ToRangeList(h.rangeFrequency)
        if #ranges == 0 and type(h.minFrequency) == "number" and type(h.maxFrequency) == "number"
           and h.maxFrequency > h.minFrequency then
            ranges = { { min = h.minFrequency, max = h.maxFrequency } }
        end
        if #ranges > 0 then
            radios[1] = { name = "HumanRadio", source = "HumanRadio", nbCanal = 0, ranges = ranges }
        end
    end

    return radios
end

-- Copie "propre" d'une table radio : garde chaînes / nombres / booléens / sous-tables,
-- jette les fonctions et les stubs du bac à sable (tables avec metatable).
local function CleanCopy(v, depth)
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" then return v end
    if t ~= "table" or getmetatable(v) or depth > 6 then return nil end
    local out = {}
    for k, x in pairs(v) do
        if type(k) == "string" or type(k) == "number" then
            local c = CleanCopy(x, depth + 1)
            if c ~= nil then out[k] = c end
        end
    end
    return out
end

-- Données radio brutes d'un module : { panelRadio = {...}, HumanRadio = {...} } ou nil
local function RawRadioOf(m)
    local p = CleanCopy(m.panelRadio, 0)
    local h = CleanCopy(m.HumanRadio, 0)
    if type(p) ~= "table" or next(p) == nil then p = nil end
    if type(h) ~= "table" or next(h) == nil then h = nil end
    if p or h then return { panelRadio = p, HumanRadio = h } end
    return nil
end

-- Sérialisation Lua lisible, clés triées (fichier identique d'un lancement à l'autre),
-- chaînes protégées par %q (une apostrophe dans un nom de radio ne casse plus le fichier)
local function SerializeRadio(v, indent)
    local t = type(v)
    if t == "number" then return string.format("%.15g", v) end
    if t == "boolean" then return tostring(v) end
    if t == "string" then return string.format("%q", v) end
    if t ~= "table" then return "nil" end

    local nums, strs = {}, {}
    for k, _ in pairs(v) do
        if type(k) == "number" then nums[#nums + 1] = k else strs[#strs + 1] = k end
    end
    table.sort(nums)
    table.sort(strs)

    local tab = string.rep("\t", indent + 1)
    local lines = { "{" }
    for _, k in ipairs(nums) do
        lines[#lines + 1] = tab .. "[" .. k .. "] = " .. SerializeRadio(v[k], indent + 1) .. ","
    end
    for _, k in ipairs(strs) do
        lines[#lines + 1] = tab .. "[" .. string.format("%q", k) .. "] = " .. SerializeRadio(v[k], indent + 1) .. ","
    end
    lines[#lines + 1] = string.rep("\t", indent) .. "}"
    return table.concat(lines, "\n")
end

-- Dossier d'installation DCS (avec "CoreMods/aircraft/") : variable globale posée par
-- DCE_Manager (pathDCS), sinon variable d'environnement, sinon emplacements habituels.
local function FindDcsRoot()
    local function ok(root)
        if type(root) ~= "string" or root == "" then return false end
        if not root:find("[/\\]$") then root = root .. "/" end
        local f = io.open(root .. "CoreMods/aircraft/A-10/entry.lua", "r")
        if f then f:close() return root end
        return false
    end

    local r = ok(pathDCS) if r then return r, "pathDCS (global)" end
    r = ok(os.getenv("pathDCS")) if r then return r, "pathDCS (env)" end

    -- registre Windows (écrit par l'installeur DCS) : donne le vrai dossier, quel que soit le disque
    if io.popen then
        for _, key in ipairs({ "DCS World OpenBeta", "DCS World" }) do
            local okp, p = pcall(io.popen, 'reg query "HKCU\\Software\\Eagle Dynamics\\' .. key .. '" /v Path 2>nul')
            if okp and p then
                local out = p:read("*a") or ""
                p:close()
                local path = out:match("REG_SZ%s+([^\r\n]+)")
                if path then
                    r = ok((path:gsub("\\", "/")))
                    if r then return r, "registre (" .. key .. ")" end
                end
            end
        end
    end

    -- emplacements habituels, sur les disques C à H
    local suffixes = {
        "Program Files/Eagle Dynamics/DCS World OpenBeta/",
        "Program Files/Eagle Dynamics/DCS World/",
        "Eagle Dynamics/DCS World OpenBeta/",
        "Eagle Dynamics/DCS World/",
        "DCS World OpenBeta/",
        "DCS World/",
        "Games/DCS World OpenBeta/",
        "Games/DCS World/",
        "Program Files (x86)/Steam/steamapps/common/DCS World OpenBeta/",
        "Program Files (x86)/Steam/steamapps/common/DCS World/",
        "SteamLibrary/steamapps/common/DCS World OpenBeta/",
        "SteamLibrary/steamapps/common/DCS World/",
        "Steam/steamapps/common/DCS World OpenBeta/",
        "Steam/steamapps/common/DCS World/",
    }
    for _, drive in ipairs({ "C", "D", "E", "F", "G", "H" }) do
        for _, s in ipairs(suffixes) do
            r = ok(drive .. ":/" .. s)
            if r then return r, "emplacement habituel" end
        end
    end
    return nil, "introuvable"
end

local radioData = {}
local radioDetail = {}
local entryTasks = {}	-- Tasks lues dans les entry.lua (sans toucher à Data_divers), exploitées plus bas
local radioRanges = {}
local radioInfo = { modules = 0, withData = 0 }
local radioClock = os.clock()

local okRadio, errRadio = pcall(function()

    -- Saved Games\DCS\ déduit de pathScriptsMod si la variable d'environnement n'est pas posée
    local savedGames = os.getenv("pathSavedGames")
    if not savedGames then
        local p = (tostring(pathScriptsMod):gsub("\\", "/"))
        savedGames = p:match("^(.*/DCS[^/]*/)Mods/")
    end

    local dcsRoot, dcsSource = FindDcsRoot()
    radioInfo.dcsRootSource = dcsSource

    -- lit les entry.lua de TOUS les modules connus (pas seulement ceux de la campagne),
    -- sans toucher à Tasks ni Failures
    DataCompilation_DataDiscoveryA2({
        allModules     = true,
        radioOnly      = true,
        pathSavedGames = savedGames,
        pathDCS        = dcsRoot,
        stats          = radioInfo,
        detail         = radioDetail,
        tasksInfo      = entryTasks,
    })

    for planeType, m in pairs(Data_divers) do
        radioInfo.modules = radioInfo.modules + 1

        local radios = RadiosOfModule(m)

        -- pas de donnée propre : on tente le parent (inheritedFrom), sans modifier Data_divers
        local depth = 0
        local parent = m.inheritedFrom and Data_divers[m.inheritedFrom]
        while #radios == 0 and parent and depth < 5 do
            radios = RadiosOfModule(parent)
            parent = parent.inheritedFrom and Data_divers[parent.inheritedFrom]
            depth = depth + 1
        end

        -- données brutes (panelRadio + HumanRadio, canaux compris), parent si pas de donnée propre
        local raw = RawRadioOf(m)
        local rawDepth = 0
        local rawParent = m.inheritedFrom and Data_divers[m.inheritedFrom]
        while not raw and rawParent and rawDepth < 5 do
            raw = RawRadioOf(rawParent)
            rawParent = rawParent.inheritedFrom and Data_divers[rawParent.inheritedFrom]
            rawDepth = rawDepth + 1
        end
        if raw then radioData[planeType] = raw end

        local isDefault = (#radios == 0)
        if isDefault then
            -- même défaut que Make_Db_Frequency (FUNC_Radio.lua)
            radios = { { name = "Default", source = "default", nbCanal = 0, ranges = { { min = 100, max = 156 } } } }
        else
            radioInfo.withData = radioInfo.withData + 1
        end

        radioRanges[planeType] = { default = isDefault, radios = radios }
    end
end)

if not okRadio then
    radioInfo.error = tostring(errRadio)
end

-- Un fichier Debug/RadioRangeModule_<module>.lua par module, avec les données radio brutes
-- telles que DCS les décrit (panelRadio avec ses canaux, HumanRadio). Module sans donnée :
-- "panelRadio = nil / HumanRadio = nil". Réécrit seulement si le contenu change.
local function WriteIfChanged(path, text)
    local f = io.open(path, "r")
    if f then
        local old = f:read("*a")
        f:close()
        if old == text then return false end
    end
    f = io.open(path, "w")
    if not f then return nil end
    f:write(text)
    f:close()
    return true
end

-- Interrupteur : true = écrit un Debug/RadioRangeModule_<module>.lua par module (diagnostic). false = rien n'est écrit ni relu (plus rapide).
local WRITE_RADIO_MODULE_FILES = false

radioInfo.moduleFiles = 0
radioInfo.moduleFilesWritten = 0
radioInfo.moduleFilesFailed = 0
radioInfo.modulesWithRawData = 0

local okFiles, errFiles = pcall(function()
    if not WRITE_RADIO_MODULE_FILES then return end
    for planeType, _ in pairs(radioRanges) do
        local raw = radioData[planeType]
        local text
        if raw then
            radioInfo.modulesWithRawData = radioInfo.modulesWithRawData + 1
            text = "panelRadio = " .. (raw.panelRadio and SerializeRadio(raw.panelRadio, 0) or "nil")
                .. "\nHumanRadio = " .. (raw.HumanRadio and SerializeRadio(raw.HumanRadio, 0) or "nil") .. "\n"
        else
            text = "panelRadio = nil\nHumanRadio = nil\n"
        end

        -- diagnostic de lecture en tête de fichier (chemin essayé, fichier lu, avions trouvés)
        if radioDetail[planeType] then
            text = "-- " .. (tostring(radioDetail[planeType]):gsub("[\r\n]+", " ")) .. "\n" .. text
        elseif Data_divers[planeType] and not Data_divers[planeType].folderModName then
            text = "-- pas de folderModName dans Data_divers : rien à lire pour ce module\n" .. text
        end

        local name = (tostring(planeType):gsub("[^%w%-%._]", "_"))
        local res = WriteIfChanged(pathCampaign .. "/Debug/RadioRangeModule_" .. name .. ".lua", text)
        radioInfo.moduleFiles = radioInfo.moduleFiles + 1
        if res == true then
            radioInfo.moduleFilesWritten = radioInfo.moduleFilesWritten + 1
        elseif res == nil then
            radioInfo.moduleFilesFailed = radioInfo.moduleFilesFailed + 1
        end
    end
end)
if not okFiles then
    radioInfo.filesError = tostring(errFiles)
end

radioInfo.seconds = os.clock() - radioClock

debugTab["radioSeconds"] = radioInfo.seconds

--******************************************************************--
--******************************************************************--
--********* taskByPlane[planeType] = liste des tâches possibles, avec les noms de SQUAD
--          (ceux de oob_air / TabTask : "Strike", "Anti-ship Strike", "CAP", ...)
--
--  Pour chaque type de Data_divers, l'union de :
--    1) TaskByPlane statique (UTIL_Data.lua)
--    2) les Tasks lues dans l'entry.lua du module (DataDiscoveryA2, opts.tasksInfo) ; à défaut,
--       les Tasks écrites à la main dans Data_divers[type].Tasks
--    3) Data_divers[type].addTasks
--  = ce que DataCompilation_TaskByPlane() fournit à Check_TaskPossibleByPlane() à la génération.
--  Aucune table du scriptsMod n'est modifiée (Data_divers, TaskByPlane restent intacts).
--
--  Noms : CAS / Ground Attack / Pinpoint Strike -> "Strike" ; "Antiship Strike" -> "Anti-ship Strike" ;
--  Transport d'un hélico -> SAR + CSAR + Transport. Nom inconnu -> ignoré et listé dans tasksInfo.unknownTasks.
--
--  tasksInfo : { error, seconds, types, entryTypes, dataTypes, noneTypes,
--                source[type] = "entry" | "data" | "none",
--                warnings = { { type, level, kind, playable, parentOnly, message } },
--                   level "ACTION" = aucune tâche : ajouter Tasks / addTasks à la main dans Data_divers
--                   level "CHECK"  = entry.lua non lu (module absent ?), tâches issues de Data uniquement
--                unknownTasks = { "type | tâche" },
--                mixedSupport[type] = { tâches } : types qui cumulent AWACS / Refueling et d'autres tâches }
--******************************************************************--
--******************************************************************--

local tasksInfo = { types = 0, entryTypes = 0, dataTypes = 0, noneTypes = 0, source = {}, entryStatus = {}, warnings = {}, unknownTasks = {}, mixedSupport = {} }
-- où DCS a été cherché / trouvé (même source que les radios) : pour comprendre un module "non lu"
tasksInfo.dcsRoot = radioInfo.dcsRoot
tasksInfo.dcsRootSource = radioInfo.dcsRootSource
tasksInfo.savedGames = radioInfo.savedGames
tasksInfo.entryScanned = radioInfo.scanned
tasksInfo.entryFilesRead = radioInfo.files
tasksInfo.entryFilesMissing = radioInfo.missing
local tasksClock = os.clock()

local squadNameOfTask = {
    ["CAS"] = "Strike",
    ["Ground Attack"] = "Strike",
    ["Pinpoint Strike"] = "Strike",
    ["Antiship Strike"] = "Anti-ship Strike",
}

local okTasks, errTasks = pcall(function()
    local result = {}
    local unknownSeen = {}
    local isParent = {}

    local function noteUnknown(planeType, name)
        local key = tostring(planeType) .. " | " .. tostring(name)
        if not unknownSeen[key] then
            unknownSeen[key] = true
            tasksInfo.unknownTasks[#tasksInfo.unknownTasks + 1] = key
        end
    end

    -- ajoute une tâche (nom DCS ou nom de squad) à la liste, sans doublon
    local function addTask(list, seen, planeType, name)
        if type(name) ~= "string" then
            noteUnknown(planeType, "<" .. type(name) .. ">")
            return
        end
        if name == "Nothing" then return end
        if not (TaskByPlane[name] or (type(TabTask) == "table" and TabTask[name])) then
            noteUnknown(planeType, name)
            return
        end
        local squad = squadNameOfTask[name] or name
        if squad == "Transport" and IsHelicopter[planeType] then
            if not seen["SAR"] then seen["SAR"] = true list[#list + 1] = "SAR" end
            if not seen["CSAR"] then seen["CSAR"] = true list[#list + 1] = "CSAR" end
        end
        if not seen[squad] then
            seen[squad] = true
            list[#list + 1] = squad
        end
    end

    for _, m in pairs(Data_divers) do
        if type(m) == "table" then
            for _, key in ipairs({ "inheritedFrom", "inherited_APA_From", "inherited_All_Mod_From" }) do
                if m[key] then isParent[m[key]] = true end
            end
        end
    end

    local names = {}
    for planeType in pairs(Data_divers) do names[#names + 1] = planeType end
    table.sort(names)

    local function warn(planeType, m, level, kind, message)
        tasksInfo.warnings[#tasksInfo.warnings + 1] = {
            type = planeType,
            level = level,
            kind = kind,
            playable = (m.playable == true),
            parentOnly = (isParent[planeType] == true and m.playable ~= true),
            message = message,
        }
    end

    if not tasksInfo.dcsRoot then
        tasksInfo.warnings[#tasksInfo.warnings + 1] = {
            type = "(all)", level = "ACTION", kind = "DCS_NOT_FOUND", playable = false, parentOnly = false,
            message = "DCS install folder not found (pathDCS, registry, usual folders): no entry.lua could be read, tasks come from Data only. Set pathDCS."
        }
    end

    for _, planeType in ipairs(names) do
        local m = Data_divers[planeType]
        if type(m) == "table" then
            local list, seen = {}, {}

            -- 1) TaskByPlane statique
            for task, data in pairs(TaskByPlane) do
                if type(data) == "table" and data[planeType] then
                    addTask(list, seen, planeType, task)
                end
            end

            -- 2) Tasks de l'entry.lua, sinon Tasks manuelles de Data_divers
            local info = entryTasks[planeType]
            local fromEntry = (info ~= nil and type(info.tasks) == "table" and #info.tasks > 0)
            local main = fromEntry and info.tasks or m.Tasks
            if type(main) == "table" then
                for _, task in ipairs(main) do addTask(list, seen, planeType, task) end
            end

            -- 3) addTasks
            if type(m.addTasks) == "table" then
                for _, task in ipairs(m.addTasks) do addTask(list, seen, planeType, task) end
            end

            table.sort(list)

            -- pourquoi l'entry.lua n'a rien donné (seulement si le module en a un)
            local reason = nil
            if m.folderModName and not fromEntry then
                if info == nil then
                    reason = "entry.lua not scanned (DCS path unknown?)"
                elseif not info.fileRead then
                    reason = "entry.lua missing or unreadable (" .. tostring(info.err) .. ")"
                elseif not info.found then
                    -- reason = "aircraft '" .. tostring(m.inherited_All_Mod_From or planeType) .. "' not found in entry.lua"
                    reason = "aircraft '" .. tostring(m.inherited_All_Mod_From or planeType) .. "' not found in entry.lua" .. (info.err and (" | " .. tostring(info.err)) or "")
                end
            end

            -- journal : ce qui s'est passé pour ce module
            if fromEntry then
                tasksInfo.entryStatus[planeType] = "entry.lua read, " .. #info.tasks .. " tasks"
            elseif reason then
                tasksInfo.entryStatus[planeType] = reason
            elseif m.folderModName then
                tasksInfo.entryStatus[planeType] = "entry.lua read, no Tasks declared"
            else
                tasksInfo.entryStatus[planeType] = "no folderModName (not read)"
            end

            local source
            if fromEntry then
                source = "entry"
                tasksInfo.entryTypes = tasksInfo.entryTypes + 1
            elseif #list > 0 then
                source = "data"
                tasksInfo.dataTypes = tasksInfo.dataTypes + 1
            else
                source = "none"
                tasksInfo.noneTypes = tasksInfo.noneTypes + 1
            end
            tasksInfo.source[planeType] = source

            if #list == 0 then
                warn(planeType, m, "ACTION", "NO_TASKS",
                    "No task found" .. (reason and (" - " .. reason) or (m.folderModName and " - entry.lua has no Tasks" or " - no folderModName"))
                    .. ". Add Tasks = { aircraft_task(CAP), ... } or addTasks in Data_divers[\"" .. planeType .. "\"] (UTIL_Data.lua).")
            elseif reason then
                warn(planeType, m, "CHECK", "ENTRY_NOT_READ",
                    "Tasks come from Data only (static TaskByPlane / Tasks / addTasks): " .. reason
                    .. ". Check them, or add Tasks in Data_divers[\"" .. planeType .. "\"] (UTIL_Data.lua).")
            end

            if #list > 0 then
                result[planeType] = list
                tasksInfo.types = tasksInfo.types + 1
                if seen["AWACS"] or seen["Refueling"] then
                    if #list > 1 then tasksInfo.mixedSupport[planeType] = list end
                end
            end
        end
    end

    -- tout est prêt : on publie d'un seul coup (jamais de résultat partiel)
    for planeType, list in pairs(result) do taskByPlane[planeType] = list end
end)

if not okTasks then
    tasksInfo.error = tostring(errTasks)
    -- repli : seulement le TaskByPlane statique, mêmes noms de squad (comportement d'avant)
    pcall(function()
        for planeType in pairs(Data_divers) do
            local list, seen = {}, {}
            for task, data in pairs(TaskByPlane) do
                if type(data) == "table" and data[planeType] and task ~= "Nothing" then
                    local name = squadNameOfTask[task] or task
                    if name == "Transport" and IsHelicopter[planeType] then
                        if not seen["SAR"] then seen["SAR"] = true list[#list + 1] = "SAR" end
                        if not seen["CSAR"] then seen["CSAR"] = true list[#list + 1] = "CSAR" end
                    end
                    if not seen[name] then seen[name] = true list[#list + 1] = name end
                end
            end
            if #list > 0 then
                table.sort(list)
                taskByPlane[planeType] = list
            end
        end
    end)
end

tasksInfo.seconds = os.clock() - tasksClock
debugTab["tasksSeconds"] = tasksInfo.seconds

--******************************************************************--
--******************************************************************--
--********* LoadoutTasks[planeType][task] : les tâches qui ont au moins un
--          loadout utilisable dans CETTE campagne (l'éditeur de squad grise les autres)
--
--  true             : au moins un loadout, ouvert à tous les pays
--  { "USA", ... }   : loadouts réservés à ces pays (noms comme DataCountry, triés)
--  nil              : aucun loadout utilisable -> tâche à griser
--  Les tâches de loadoutFreeTasks (aucun loadout dans DCE) sont toujours true.
--
--  Mêmes règles que BuildLoadout() / ATO_Gen_Main (FUNC_Loadout.lua), SANS ses effets de bord :
--    - base : ScriptsMod\db_loadouts\*.lua fusionnés (MergeTablesDeep), puis le dossier Mods de la
--      campagne qui a le dernier mot (un loadout de même nom est remplacé EN ENTIER)
--      ... ou Init/db_loadouts.lua seul si conf_mod a campMod.selectLoadout = "init"
--    - filtre code_loadout (codes_match) avec le code de la campagne : camp_status, sinon
--      Init/camp_init.lua, sinon détection par le titre (campaigns_code_loadout), SANS rien écrire
--    - filtre pays : même règle que ATO_Gen_Main (pas de champ country = tous ; "all" = tous)
--    - PAS de filtre restrictedCondition (un loadout débloqué par AuthorizedLoadout compte comme disponible)
--    - PAS de plane_match sur oob_air : on veut TOUS les types, pas seulement ceux déjà dans la campagne
--    - aucun filtre de date n'existe dans BuildLoadout / ATO_Gen_Main (seul le jour/nuit est testé
--      à la génération) : rien à reproduire ici
--  Les fichiers lus (db_loadouts, Mods, conf_mod, camp_status...) sont exécutés dans un environnement
--  isolé : aucune globale n'est posée, Data_divers / TaskByPlane / oob_air ne sont jamais modifiés.
--
--  CallsignFamily[planeType] = "AWACS" | "tanker" | "generic" : valeur PAR DEFAUT d'un type : AWACS / tanker
--  seulement si c'est sa SEULE tâche (type dédié), sinon generic. La vraie famille dépend
--  des tâches COCHÉES du squad (UTIL_Functions) puis de la tâche du vol (ATO_FP_30_Identity), pas du type.
--
--  loadoutInfo : diagnostic { error, seconds, types, tasks, selectLoadout, codeLoadout, codeSource,
--  dbFiles, modFiles, loadoutsTotal, loadoutsKept, unmatched, ambiguous, warnings }.
--  En cas d'échec : loadoutTasks = nil et loadoutInfo.error rempli (le C# ne grise rien).
--******************************************************************--
--******************************************************************--

-- Tâches qui n'utilisent aucun loadout dans DCE : ATO_Gen_Main teste LoadoutsList pour TOUTES les tâches de
-- MAIN_TASKS (y compris AWACS, Refueling, Transport, SAR, CSAR, AFAC : leurs loadouts portent tStation, etc.)
-- et ignore seulement "Spotter" (AtoG error_B / FUNC_Loadout.findLoadoutProblem).
local loadoutFreeTasks = { ["Spotter"] = true }

local loadoutTasks = nil
local callsignFamily = nil
local loadoutInfo = { types = 0, tasks = 0 }
local loadoutClock = os.clock()

--BEGIN LOADOUTTASKS
local okLoadout, errLoadout = pcall(function()

    if type(pathCampaign) ~= "string" or pathCampaign == "" then
        error("pathCampaign is not set")
    end

    local campPath = (pathCampaign:gsub("[/\\]+$", ""))
    local isLua51 = (_VERSION == "Lua 5.1")
    local warnings = {}

    local function warn(msg)
        if #warnings < 30 then warnings[#warnings + 1] = tostring(msg) end
    end

    -- Copie profonde (cycles gérés) : sert uniquement à isoler les tables globales que les fichiers Mods
    -- pourraient modifier (Data_divers, TaskByPlane, oob_air...)
    local function deepCopyTable(v, seen)
        if type(v) ~= "table" then return v end
        if seen[v] then return seen[v] end
        local c = {}
        seen[v] = c
        for k, x in pairs(v) do c[deepCopyTable(k, seen)] = deepCopyTable(x, seen) end
        return c
    end

    local protectedNames = {
        Data_divers = true, TaskByPlane = true, oob_air = true, IsHelicopter = true,
        DataCountry = true, Callsign_west = true, SpecificCallnames = true,
    }
    local protectedCopies = {}

    -- Exécute un fichier .lua dans un environnement isolé. Lecture : shared (tables des fichiers précédents,
    -- comme LoadModData(acceptNewTables)), puis _G (les tables protégées sont lues en COPIE).
    -- Écriture : dans l'environnement seulement. Renvoie env, ou nil + raison ("missing" si absent).
    local function loadInEnv(path, shared)
        local f = io.open(path, "r")
        if not f then return nil, "missing" end
        f:close()

        local env = setmetatable({}, { __index = function(_, k)
            if shared then
                local s = shared[k]
                if s ~= nil then return s end
            end
            if protectedNames[k] then
                local c = protectedCopies[k]
                if c == nil then
                    c = deepCopyTable(_G[k], {})
                    protectedCopies[k] = c
                end
                return c
            end
            return _G[k]
        end })

        local chunk, err
        if isLua51 then
            chunk, err = loadfile(path)
            if chunk then setfenv(chunk, env) end
        else
            chunk, err = loadfile(path, "t", env)
        end
        if not chunk then return nil, tostring(err) end

        local ok, execErr = pcall(chunk)
        if not ok then return nil, tostring(execErr) end

        -- comme LoadModData : si la table existe déjà (fichier Mods précédent), on FUSIONNE (MergeTablesDeep),
        -- sinon elle est posée telle quelle. Deux fichiers Mods qui définissent db_loadouts se complètent.
        if shared then
            local function mergeShared(target, source)
                for k, v in pairs(source) do
                    if type(v) == "table" then
                        if type(target[k]) ~= "table" then target[k] = {} end
                        mergeShared(target[k], v)
                    else
                        target[k] = v
                    end
                end
            end
            for k, v in pairs(env) do
                if type(k) == "string" and type(v) == "table" then
                    if type(shared[k]) == "table" then
                        mergeShared(shared[k], v)
                    else
                        shared[k] = v
                    end
                end
            end
        end
        return env
    end

    -- Liste des .lua d'un dossier (même méthode que ListLuaFiles : dir /b, Windows)
    local function listLuaFiles(folder)
        local files = {}
        if not io.popen then return files, "io.popen unavailable" end
        local clean = folder:gsub("[/\\]+$", "")
        local winPath = clean:gsub("/", "\\")
        local p = io.popen('dir "' .. winPath .. '\\*.lua" /b 2>nul')
        if not p then return files, "io.popen failed" end
        for name in p:lines() do
            if name:match("%.lua$") then files[#files + 1] = clean .. "/" .. name end
        end
        p:close()
        return files
    end

    -- Identique à MergeTablesDeep (FUNC_Loadout.lua)
    local function deepMerge(target, source)
        for k, v in pairs(source) do
            if type(v) == "table" then
                if type(target[k]) ~= "table" then target[k] = {} end
                deepMerge(target[k], v)
            else
                target[k] = v
            end
        end
    end

    -- Fusion de deux fichiers db : comme MergeTablesDeep(final, db), mais sans copier les loadouts qui n'existent
    -- pas encore (stores, pylônes... inutiles ici) : on garde la référence. Résultat identique.
    local function mergeDb(final, db)
        for plane, tasks in pairs(db) do
            if type(tasks) == "table" then
                local fp = final[plane]
                if type(fp) ~= "table" then fp = {} final[plane] = fp end
                for task, loadouts in pairs(tasks) do
                    if type(loadouts) == "table" then
                        local ft = fp[task]
                        if type(ft) ~= "table" then ft = {} fp[task] = ft end
                        for name, l in pairs(loadouts) do
                            if type(l) == "table" and type(ft[name]) == "table" then
                                deepMerge(ft[name], l)
                            else
                                ft[name] = l
                            end
                        end
                    end
                end
            end
        end
    end

    -- Les loadouts des Mods ont le dernier mot : à nom identique, remplacés EN ENTIER (LoadAllLoadouts)
    local function applyMods(final, mods)
        for plane, tasks in pairs(mods) do
            if type(tasks) == "table" then
                if type(final[plane]) ~= "table" then final[plane] = {} end
                for task, loadouts in pairs(tasks) do
                    if type(loadouts) == "table" then
                        if type(final[plane][task]) ~= "table" then final[plane][task] = {} end
                        for name, l in pairs(loadouts) do
                            if type(l) == "table" then final[plane][task][name] = l end
                        end
                    end
                end
            end
        end
    end

    -- Identique à codes_match (BuildLoadout)
    local function codesMatch(value, campaignCode)
        if not value.code_loadout or value.code_loadout == "" then return true end
        if not campaignCode or campaignCode == "" then return true end
        if type(value.code_loadout) == "string" then
            return string.lower(value.code_loadout) == string.lower(campaignCode) or string.lower(value.code_loadout) == "all"
        end
        if type(value.code_loadout) == "table" then
            for _, code in pairs(value.code_loadout) do
                if string.lower(tostring(code)) == string.lower(campaignCode) or string.lower(tostring(code)) == "all" then
                    return true
                end
            end
        end
        return false
    end

    -- Identique à ReadCodeLoadoutFromCampInit (FUNC_Loadout.lua), mais avec le chemin de la campagne
    local function readCodeFromCampInit()
        local f = io.open(campPath .. "/Init/camp_init.lua", "r")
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

    -- Identique à la détection par le titre de BuildLoadout (campaigns_code_loadout), SANS SaveCodeLoadoutToCampInit
    local function detectCodeFromTitle(title, codes)
        local function wordCount(input)
            local count = 0
            for _ in string.gmatch(input, "%S+") do count = count + 1 end
            return count
        end

        local bestMatch = nil
        local bestMatchCount = 0
        local lowTitle = string.lower(title)

        for codeName, prefixS in pairs(codes) do
            if type(prefixS) == "table" then
                local matchCount = 0
                for _, prefix in ipairs(prefixS) do
                    if string.find(lowTitle, string.lower(prefix)) then
                        matchCount = matchCount + 1
                    end
                end
                if matchCount > bestMatchCount then
                    bestMatch = codeName
                    bestMatchCount = matchCount
                end
            else
                if string.find(lowTitle, string.lower(prefixS)) then
                    local numberOfWords = wordCount(prefixS)
                    if numberOfWords > bestMatchCount then
                        bestMatch = codeName
                        bestMatchCount = 1
                    elseif prefixS == title then
                        bestMatch = codeName
                        bestMatchCount = 100
                    end

                    if bestMatchCount < 1 then
                        bestMatch = codeName
                        bestMatchCount = 1
                    end
                end
            end
        end
        return bestMatch
    end

    ---------------------------------------------------------------------------
    -- 1) réglages de la campagne : selectLoadout (conf_mod), camp (camp_status)
    ---------------------------------------------------------------------------
    local selectLoadout = nil
    local confEnv, confErr = loadInEnv(campPath .. "/Init/conf_mod.lua")
    if confEnv then
        local campMod = rawget(confEnv, "campMod")
        if type(campMod) == "table" then selectLoadout = campMod.selectLoadout end
    elseif confErr ~= "missing" then
        warn("conf_mod.lua not read: " .. tostring(confErr))
    end
    loadoutInfo.selectLoadout = tostring(selectLoadout)

    local campStatus = nil
    local statusEnv, statusErr = loadInEnv(campPath .. "/Active/camp_status.lua")
    if statusEnv then
        local c = rawget(statusEnv, "camp")
        if type(c) == "table" then campStatus = c end
    elseif statusErr ~= "missing" then
        warn("camp_status.lua not read: " .. tostring(statusErr))
    end

    ---------------------------------------------------------------------------
    -- 2) la base de loadouts
    ---------------------------------------------------------------------------
    local final = {}
    local campaignsCode = nil

    if selectLoadout == "init" then
        -- require("Init/db_loadouts") : la base de la campagne remplace tout (ni base centrale, ni Mods)
        local e, err = loadInEnv(campPath .. "/Init/db_loadouts.lua")
        local db = e and rawget(e, "db_loadouts")
        if type(db) ~= "table" then
            error("Init/db_loadouts.lua unusable: " .. tostring(err))
        end
        final = db
        campaignsCode = rawget(e, "campaigns_code_loadout")
        loadoutInfo.dbFiles = 1
        loadoutInfo.modFiles = 0
    else
        local root = MOD_PATH or ((pathScriptsMod:gsub("[/\\]+$", "")) .. "/")
        local files, listErr = listLuaFiles(root .. "db_loadouts")
        if #files == 0 then
            error("no .lua file found in " .. root .. "db_loadouts" .. (listErr and (" (" .. listErr .. ")") or ""))
        end

        local dbFiles = 0
        for _, path in ipairs(files) do
            local e, err = loadInEnv(path)
            if not e then
                warn("db file skipped: " .. path .. " : " .. tostring(err))
            else
                local db = rawget(e, "db_loadouts")
                if type(db) == "table" then
                    mergeDb(final, db)
                    dbFiles = dbFiles + 1
                end
                local codes = rawget(e, "campaigns_code_loadout")
                if type(codes) == "table" then campaignsCode = codes end
            end
        end
        loadoutInfo.dbFiles = dbFiles

        -- dossier Mods de la campagne : chaque fichier voit les tables des précédents (acceptNewTables)
        local modFiles, modErr = listLuaFiles(campPath .. "/Mods")
        if modErr then warn("Mods folder not listed: " .. modErr) end
        local shared = {}
        local nbMods = 0
        for _, path in ipairs(modFiles) do
            local e, err = loadInEnv(path, shared)
            if not e then
                warn("mod file skipped: " .. path .. " : " .. tostring(err))
            else
                nbMods = nbMods + 1
            end
        end
        loadoutInfo.modFiles = nbMods
        if type(shared.db_loadouts) == "table" then applyMods(final, shared.db_loadouts) end
    end

    if campaignsCode == nil and type(_G.campaigns_code_loadout) == "table" then
        campaignsCode = _G.campaigns_code_loadout
    end

    ---------------------------------------------------------------------------
    -- 3) code_loadout de la campagne (même ordre de priorité que BuildLoadout, sans écriture)
    ---------------------------------------------------------------------------
    local code, codeSource = nil, "none"
    if campStatus and campStatus.code_loadout and campStatus.code_loadout ~= "" then
        code, codeSource = campStatus.code_loadout, "camp_status"
    else
        local initCode = readCodeFromCampInit()
        if initCode then
            code, codeSource = initCode, "camp_init"
        elseif campaignsCode then
            local title = campStatus and campStatus.title
            if type(title) ~= "string" or title == "" then
                title = campPath:match("([^/\\]+)$") or campPath
            end
            code = detectCodeFromTitle(title, campaignsCode)
            if code then codeSource = "title" end
        end
    end
    loadoutInfo.codeLoadout = tostring(code)
    loadoutInfo.codeSource = codeSource

    ---------------------------------------------------------------------------
    -- 4) UN seul passage sur la base : agg[plane][task] = { all = bool, set = { pays = true } }
    ---------------------------------------------------------------------------
    local canonCountry = {}
    for _, c in pairs(DataCountry) do
        if type(c) == "table" and type(c.name) == "string" then canonCountry[string.lower(c.name)] = c.name end
    end

    local agg = {}
    local total, kept = 0, 0

    for plane, tasks in pairs(final) do
        if type(tasks) == "table" then
            for task, loadouts in pairs(tasks) do
                if type(loadouts) == "table" then
                    for _, l in pairs(loadouts) do
                        if type(l) == "table" then
                            total = total + 1
                            if codesMatch(l, code) then
                                kept = kept + 1

                                local byTask = agg[plane]
                                if not byTask then byTask = {} agg[plane] = byTask end
                                local a = byTask[task]
                                if not a then a = { all = false, set = {} } byTask[task] = a end

                                -- règle de pays d'ATO_Gen_Main : pas de champ = tous ; "all" = tous ; table vide = personne
                                local country = l.country
                                if country == nil then
                                    a.all = true
                                else
                                    if type(country) ~= "table" then country = { country } end
                                    for _, label in pairs(country) do
                                        local s = tostring(label)
                                        local low = string.lower(s)
                                        if low == "all" then
                                            a.all = true
                                        else
                                            a.set[canonCountry[low] or s] = true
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
    loadoutInfo.loadoutsTotal = total
    loadoutInfo.loadoutsKept = kept

    ---------------------------------------------------------------------------
    -- 5) résultat, avec les noms de tâches EXACTS de taskByPlane
    ---------------------------------------------------------------------------
    local result = {}
    local family = {}
    local ambiguous = {}
    local unmatched = {}
    local nbTypes, nbTasks = 0, 0

    for planeType, list in pairs(taskByPlane) do
        local entry = {}
        local byTask = agg[planeType]
        local known = {}
        local distinct = {}
        local hasAwacs, hasTanker = false, false

        for _, task in ipairs(list) do
            known[task] = true
            if not distinct[task] then
                distinct[task] = true
                distinct[#distinct + 1] = task
            end
            if task == "AWACS" then hasAwacs = true end
            if task == "Refueling" then hasTanker = true end

            if loadoutFreeTasks[task] then
                entry[task] = true
            else
                local a = byTask and byTask[task]
                if a then
                    if a.all then
                        entry[task] = true
                    else
                        local names = {}
                        for name in pairs(a.set) do names[#names + 1] = name end
                        if #names > 0 then
                            table.sort(names)
                            entry[task] = names
                        end
                    end
                end
            end
        end

        for _ in pairs(entry) do nbTasks = nbTasks + 1 end
        nbTypes = nbTypes + 1
        result[planeType] = entry

        -- famille d'indicatifs par défaut (priorité de AssignCallnameSquad : AWACS, puis Refueling)
        -- AWACS / tanker seulement pour un type DÉDIÉ (cette seule tâche) : un A-4 qui peut porter une nacelle
        -- Refueling reste "generic" (pas de Shell / Texaco pour un avion de combat)
        if hasAwacs and #distinct == 1 then family[planeType] = "AWACS"
        elseif hasTanker and #distinct == 1 then family[planeType] = "tanker"
        else family[planeType] = "generic" end

        -- types qui cumulent AWACS / Refueling et d'autres tâches (famille ambiguë)
        if (hasAwacs or hasTanker) and #distinct > 1 then
            ambiguous[#ambiguous + 1] = planeType .. " : " .. table.concat(distinct, ", ")
        end

        -- clés de tâche présentes dans la base mais absentes de taskByPlane (faute de nom ?)
        if byTask then
            for task in pairs(byTask) do
                if not known[task] then unmatched[#unmatched + 1] = planeType .. " | " .. tostring(task) end
            end
        end
    end

    table.sort(ambiguous)
    table.sort(unmatched)
    local unmatchedCount = #unmatched
    while #unmatched > 40 do unmatched[#unmatched] = nil end

    loadoutInfo.types = nbTypes
    loadoutInfo.tasks = nbTasks
    loadoutInfo.ambiguous = ambiguous
    loadoutInfo.unmatched = unmatched
    loadoutInfo.unmatchedCount = unmatchedCount
    loadoutInfo.warnings = warnings

    -- tout est prêt : on publie d'un seul coup (jamais de résultat partiel)
    loadoutTasks = result
    callsignFamily = family
end)
--END LOADOUTTASKS

if not okLoadout then
    loadoutTasks = nil
    callsignFamily = nil
    loadoutInfo.error = tostring(errLoadout)
end

loadoutInfo.seconds = os.clock() - loadoutClock

debugTab["loadoutSeconds"] = loadoutInfo.seconds

local camp_str = "debugTab = " .. TableSerialization(debugTab, 0)						--make a string
local campFile = io.open(pathCampaign.."/".."Debug/DCEM_debugTab.lua", "w")	 or error("Failed to open debug file")
campFile:write(camp_str)																--save new data
campFile:close()

camp_str = "tabSquad = " .. TableSerialization(tabSquad, 0)						--make a string
campFile = io.open(pathCampaign.."/".."Debug/DCEM_tabSquad.lua", "w")	 or error("Failed to open debug file")
campFile:write(camp_str)																--save new data
campFile:close()

camp_str = "Playable_m = " .. TableSerialization(Playable_m, 0)						--make a string
campFile = io.open(pathCampaign.."/".."Debug/DCEM_Playable_m.lua", "w")	 or error("Failed to open debug file")
campFile:write(camp_str)																--save new data
campFile:close()

camp_str = "RadioRanges = " .. TableSerialization(radioRanges, 0) .. "\nRadioRangesInfo = " .. TableSerialization(radioInfo, 0)
campFile = io.open(pathCampaign.."/".."Debug/DCEM_RadioRanges.lua", "w")	 or error("Failed to open debug file")
campFile:write(camp_str)																--save new data
campFile:close()

-- EntryPathByType[type] = fichier où l'avion a été trouvé (lu ET trouvé, même sans Tasks), avec des "/"
local entryPathByType = {}
for planeType, info in pairs(entryTasks) do
	if info.fileRead and info.found and type(info.entryPath) == "string" then
		entryPathByType[planeType] = (info.entryPath:gsub("\\", "/"))
	end
end

-- Debug/DCEM_Tasks.lua : tâches par type, source (entry / data / none) et avertissements. Un échec d'écriture ne doit jamais bloquer DCE_Manager.
pcall(function()
	local text = "taskByPlane = " .. TableSerialization(taskByPlane, 0) .. "\nTasksInfo = " .. TableSerialization(tasksInfo, 0)
		-- SerializeRadio : protège les apostrophes dans les chemins et trie les clés
		.. "\nEntryPathByType = " .. SerializeRadio(entryPathByType, 0) .. "\n"
	local f = io.open(pathCampaign.."/".."Debug/DCEM_Tasks.lua", "w")
	if f then
		f:write(text)
		f:close()
	end
end)

-- Debug/DCEM_LoadoutTasks.lua : pour comprendre un grisage inattendu. Un échec d'écriture ne doit jamais bloquer DCE_Manager.
pcall(function()
	local text = "LoadoutTasks = " .. (loadoutTasks and TableSerialization(loadoutTasks, 0) or "nil\n")
		.. "\nCallsignFamily = " .. (callsignFamily and TableSerialization(callsignFamily, 0) or "nil\n")
		.. "\nLoadoutInfo = " .. TableSerialization(loadoutInfo, 0)
	local f = io.open(pathCampaign.."/".."Debug/DCEM_LoadoutTasks.lua", "w")
	if f then
		f:write(text)
		f:close()
	end
end)

--******************************************************************--
--******************************************************************--
--*********
--******************************************************************--
--******************************************************************--

return {
    taskByPlane = taskByPlane,
    TasksInfo = tasksInfo,
    Playable_m = Playable_Num,
	TabSquad = tabSquad,
	all_PlaneHeli = all_PlaneHeli,
    Country = all_Country,
    CallsignWest = all_callsign_west,
    SpecificCallnames = all_specific_callsigns,
    RadioRanges = radioRanges,
    RadioData = radioData,
    RadioRangesInfo = radioInfo,
    LoadoutTasks = loadoutTasks,
    LoadoutInfo = loadoutInfo,
    CallsignFamily = callsignFamily,
    EntryPathByType = entryPathByType,
}
