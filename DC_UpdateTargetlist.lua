--To update the targetlist (target position, alive precentage)
--Initiated by MAIN_NextMission.lua

if Debug.debug then
	print("START DC_UpdateTargetlist.lua")
end



--rend un côté de targetlist séquentiel (1..n) : supprime les trous, intègre les clés nommées (ex: formations wargame)
local function CompactTargetlistSide(targets)
	local numKeys, strKeys = {}, {}
	for k in pairs(targets) do
		if type(k) == "number" then
			numKeys[#numKeys + 1] = k
		else
			strKeys[#strKeys + 1] = k
		end
	end
	table.sort(numKeys)
	table.sort(strKeys, function(a, b) return tostring(a) < tostring(b) end)

	local list = {}
	for _, k in ipairs(numKeys) do
		if type(targets[k]) == "table" then
			list[#list + 1] = targets[k]
		end
	end
	for _, k in ipairs(strKeys) do
		local t = targets[k]
		if type(t) == "table" then
			if not t.name then t.name = k end
			if not t.titleName then t.titleName = k end
			list[#list + 1] = t
		end
	end

	local changed = (#list ~= #numKeys) or (#strKeys > 0)
	for k in pairs(targets) do targets[k] = nil end
	for i = 1, #list do targets[i] = list[i] end
	return changed
end

if not targetlist.blue[1] then
	TargetlistToNum(targetlist)
end

for sideName, targets in pairs(targetlist) do
	if CompactTargetlistSide(targets) then
		local txt = "DC_UT targetlist."..tostring(sideName).." avait des trous ou des clés nommées, réindexé ("..#targets.." targets)"
		print(txt)
		AddLog(txt)
	end
end

--Crée une cible SAR par squad SAR actif, sur chaque base qui n'a aucune cible SAR définie dans targetlist.
--Chaque cible demande 2 hélicos et elle est réservée à son squad (autoSarSquad, lu par ATO_Gen_30_Sorties.lua).
--Une cible SAR définie par le campaign maker, même inactive, est toujours respectée : rien n'est créé sur sa base.
local function addMissingSarTargets()

	if type(oob_air) ~= "table" or type(db_airbases) ~= "table" then return end

	for sideName, targets in pairs(targetlist) do

		--les cibles automatiques de la mission précédente sont refaites à neuf (un squad a pu changer de base)
		for i = #targets, 1, -1 do
			if targets[i].autoSarSquad then table.remove(targets, i) end
		end

		local baseDone = {}		--bases qui ont une cible SAR du campaign maker
		local nameUsed = {}
		local model				--une cible SAR existante du camp : on reprend son radius et sa priority

		for _, target in ipairs(targets) do
			nameUsed[tostring(target.titleName or target.name)] = true
			if target.task == "SAR" and target.base then
				baseDone[target.base] = true
				model = model or target
			end
		end

		for _, unit in ipairs(oob_air[sideName] or {}) do

			local base = unit.base and db_airbases[unit.base]
			local loadouts = LoadoutsList and LoadoutsList[unit.type] and LoadoutsList[unit.type]["SAR"]

			if not unit.inactive and unit.tasks and unit.tasks["SAR"] and loadouts
				and base and base.inactive ~= true and not baseDone[unit.base] then

				--le radius ne doit pas dépasser la portée du loadout SAR, sinon le vol est refusé
				local rangeMax = 0
				for _, loadout in pairs(loadouts) do
					if type(loadout) == "table" and (tonumber(loadout.range) or 0) > rangeMax then
						rangeMax = tonumber(loadout.range)
					end
				end

				if rangeMax > 0 then

					--"FARP London SAR Alert", puis "FARP London SAR Alert 2" pour le 2e squad de la base
					local targetName = unit.base.." SAR Alert"
					local n = 2
					while nameUsed[targetName] do
						targetName = unit.base.." SAR Alert "..n
						n = n + 1
					end
					nameUsed[targetName] = true

					targets[#targets + 1] = {
						name = targetName,
						titleName = targetName,
						task = "SAR",
						base = unit.base,
						autoSarSquad = unit.name,
						radius = math.min((model and tonumber(model.radius)) or 150000, rangeMax),
						priority = (model and tonumber(model.priority)) or 10,
						firepower = { min = 1, max = 2 },		--2 hélicos, ou 1 seul s'il n'en reste qu'un
						attributes = {},
						inactive = false,
						ATO = true,
					}

					--console seulement : ce n'est pas un bug, donc pas de AddLog
					if Debug.debug then
						print("DC_UT cible SAR creee : |"..targetName.."| ("..tostring(sideName)..") pour le squad |"..tostring(unit.name).."|")
					end
				end
			end
		end
	end
end

addMissingSarTargets()


if not DC_UpdateTargetlist_counter then
	DC_UpdateTargetlist_counter = 1
else
	DC_UpdateTargetlist_counter = DC_UpdateTargetlist_counter + 1
end

TemplateIndex =  {}
ListRequiredModules = {}

GroundTarget = {																				--count total and alive ground targets for each side
	["red"] = {
		total = 0,
		alive = 0,
		percent = 100,
	},
	["blue"] = {
		total = 0,
		alive = 0,
		percent = 100,
	},
}

GroundZoneTarget = {																				--count total and alive ground targets for each side
	["red"] = {},
	["blue"] = {},
}


local tabTemplates = {}



--PERF: simplified to target-level threat calc (elements too close to matter)
local oobGroupIndex = {}
local oobUnitIndex = {}
--indexation des groupName pour un acces ultraPlusRapide
for countryName, countries in pairs(oob_ground) do
	for countryN, country in pairs(countries) do
		for classname, classG in pairs(country) do
			if classname == "vehicle" or classname == "ship" or classname == "static" then
				for group_n, group in pairs(classG.group) do
					group["class"] = classname
					oobGroupIndex[group.name] = group
					for unitN, unit in pairs(group.units) do
						unit["class"] = classname
						oobUnitIndex[unit.name] = unit
					end
				end
			end
		end
	end
end


-- modification M38 : Debug Name of TargetList
local function checkBug(name, origine, category)

	if not Debug.debug then return end

	if name == nil then
		print("DC_UT checkBug "..origine.." "..category..", ATTENTION: Name is empty: "..tostring(name))
	end

	-- if Debug.checkTargetName2Space then
		local i, j = string.find(name, "  ")
		if i then
			print("DC_UT checkBug "..origine.." "..category..", ATTENTION: Name whith Double Space: "..name)
		end
	-- end

	-- if Debug.checkTargetName then
		if string.sub(name, -1) == " " then print("DC_UT "..origine.." "..category..", ATTENTION: Name ending with a space|"..name.."|") end
		if string.sub(name, 1,1) == " " then print("DC_UT "..origine.." "..category..", ATTENTION: Name beginning with a space|"..name.."|") end
	-- end
end

local function checkBug2(txt)
	-- if Debug.AfficheSol and Firstmission_flag then
	if Debug.AfficheSol then
		print("DC_UT checkBug2 "..txt)
	end
end

local function checkBug3(txt)
	if Debug.checkTargetName and DC_UpdateTargetlist_counter > 1 then
		AddLog("DC_UT checkBug3 :"..txt)
	end
end

--=====================================================================================================
-- threatAuto : position et axe des patrouilles slaved (CAP, AWACS, Refueling, AFAC) selon la menace
-- Toujours calculé depuis slaved (jamais depuis le résultat précédent) : aucune dérive, aucun hasard.
-- target.slaved et target.axis ne sont jamais modifiés ; le résultat va dans target.x/y et target.threatAxis.
--=====================================================================================================
local TA_SAM_PORTEE_MIN = 15000		-- m : SAM plus courts ignorés
local TA_SAM_MARGE = 20000			-- m gardés au-delà de la portée
local TA_ROTATION_MAX = 30			-- degrés autour du maître
local TA_DEPLACEMENT_MAX = 50000	-- m autour de la position d'origine
local TA_BASE_DIST_MAX = 600000		-- m : bases aériennes ennemies prises en compte
local TA_BRANCHE_DEFAUT = 50000		-- m : branche supposée si ni camp_zones ni legLength

local TA_TASKS = { ["CAP"] = true, ["AWACS"] = true, ["Refueling"] = true, ["AFAC"] = true }

local threatAutoLines = {}			-- une ligne par cible, le fichier est réécrit à chaque passe

local function threatAutoLog(key, msg)
	threatAutoLines[key] = msg
	local keys = {}
	for k in pairs(threatAutoLines) do keys[#keys + 1] = k end
	table.sort(keys)
	local f = io.open("Debug/ThreatAuto.log", "w")
	if f then
		for _, k in ipairs(keys) do f:write(threatAutoLines[k] .. "\n") end
		f:close()
	end
end

-- direction (degrés) d'un ensemble de points vus de p, pondérée en 1/distance² ; nil si aucune
local function threatBearing(p, points, distMax)
	local sx, sy = 0, 0
	for _, t in ipairs(points) do
		local dx, dy = t.x - p.x, t.y - p.y
		local d = math.sqrt(dx * dx + dy * dy)
		if d > 1000 and d <= distMax then
			sx = sx + dx / (d * d * d)		-- vecteur unitaire (dx/d) pondéré par 1/d²
			sy = sy + dy / (d * d * d)
		end
	end
	if sx == 0 and sy == 0 then return nil end
	return math.deg(math.atan2(sy, sx)) % 360
end

-- bases ennemies ayant au moins un escadron CAP ou Intercept avec des avions prêts
local function enemyFighterBases(enemySide)
	local list, done = {}, {}
	for _, unit in ipairs(oob_air and oob_air[enemySide] or {}) do
		local base = unit.base and db_airbases[unit.base]
		if base and not done[unit.base] and not unit.inactive and base.inactive ~= true
		and base.x and base.y and unit.roster and (unit.roster.ready or 0) > 0
		and unit.tasks and (unit.tasks["CAP"] or unit.tasks["Intercept"]) then
			done[unit.base] = true
			list[#list + 1] = base
		end
	end
	return list
end

local function enemySams(enemySide)
	local list = {}
	for _, t in pairs(groundthreats and groundthreats[enemySide] or {}) do
		if t.class == "SAM" and not t.hidden and t.x and t.y and (t.range or 0) >= TA_SAM_PORTEE_MIN then
			list[#list + 1] = t
		end
	end
	return list
end

-- distance restante entre la branche centrée sur p et la portée du SAM le plus gênant
local function samMargin(p, axis, leg, sams)
	local a = GetOffsetPoint(p, axis, leg / 2)
	local b = GetOffsetPoint(p, axis + 180, leg / 2)
	local margin, worst = math.huge, nil
	for _, s in ipairs(sams) do
		local m = GetTangentDistance(a, b, s) - s.range
		if m < margin then margin, worst = m, s end
	end
	return margin, worst
end

-- à appeler après le calcul slaved : target.x/y contient alors la position d'origine
local function applyThreatAuto(sideName, target, master)
	if target.threatAuto ~= true or not TA_TASKS[target.task] then return end
	if not groundthreats then return end	--pas de calcul de menaces (ex: debriefing) : slaved/axis tels quels

	local enemySide = DCS_ENI_Side[sideName]
	local bearing, distance = target.slaved[2], target.slaved[3]
	local origin = { x = target.x, y = target.y }
	local key = tostring(sideName) .. "|" .. tostring(target.titleName or target.name)

	local sams = enemySams(enemySide)
	local threat = threatBearing(origin, enemyFighterBases(enemySide), TA_BASE_DIST_MAX)
		or threatBearing(origin, sams, math.huge)
	if not threat then
		threatAutoLog(key, key .. " : no enemy threat, slaved/axis kept")
		return
	end

	local axis = (threat + 90) % 360
	local leg = target.patternLength or target.legLength or TA_BRANCHE_DEFAUT

	--CAP vers la menace, les autres à l'opposé
	local ideal = threat
	if target.task ~= "CAP" then ideal = threat + 180 end

	local rotMax = 0
	if distance > 0 then
		local ratio = math.min(1, TA_DEPLACEMENT_MAX / (2 * distance))
		rotMax = math.min(TA_ROTATION_MAX, math.deg(2 * math.asin(ratio)))
	end
	local wanted = (ideal - bearing + 180) % 360 - 180
	if wanted > rotMax then wanted = rotMax elseif wanted < -rotMax then wanted = -rotMax end

	--rotations essayées : la voulue, puis les autres de la plus proche à la plus éloignée
	local rotations = { wanted }
	for r = -rotMax, rotMax, 5 do rotations[#rotations + 1] = r end
	table.sort(rotations, function(a, b)
		local da, db = math.abs(a - wanted), math.abs(b - wanted)
		if da ~= db then return da < db end
		return a < b
	end)

	--recul vers le maître par pas de 5 km, seulement si aucune rotation ne convient
	local best, bestMargin, bestWorst
	local radius = distance
	repeat
		for _, rot in ipairs(rotations) do
			local p = GetOffsetPoint(master, bearing + rot, radius)
			if GetDistance(p, origin) <= TA_DEPLACEMENT_MAX + 1 then
				local margin, worst = samMargin(p, axis, leg, sams)
				if not bestMargin or margin > bestMargin then
					best, bestMargin, bestWorst = p, margin, worst
				end
				if margin >= TA_SAM_MARGE then break end
			end
		end
		radius = radius - 5000
	until (bestMargin and bestMargin >= TA_SAM_MARGE) or radius < 0 or distance - radius > TA_DEPLACEMENT_MAX

	if not best then best = origin end

	target.x, target.y = best.x, best.y
	target.threatAxis = math.floor(axis + 0.5) % 360

	local msg = key .. " : threat bearing " .. math.floor(threat) .. ", axis " .. target.threatAxis
		.. ", moved " .. math.floor(GetDistance(best, origin) / 1000 + 0.5) .. " km"
	if bestMargin and bestMargin < TA_SAM_MARGE then
		msg = msg .. " ; WARNING SAM margin " .. math.floor(bestMargin / 1000) .. " km (" .. tostring(bestWorst and bestWorst.name) .. ")"
	end
	threatAutoLog(key, msg)
end


local function checkElementXY(nameSearch, targetside)
	--pour eviter les doubles target comme base strategique
	--recherche position xy dans oob_ground

	-- local c_XY_a = os.clock()
	-- local c_XY_b = os.clock()

	local foundElement = false

	if nameSearch then

		local group = oobGroupIndex[nameSearch]
		if group then
			-- print("DcUT               MB return Found group.name")
			-- t_checkXY_a = t_checkXY_a + (os.clock() - c_XY_a)

			return group.x, group.y, group.class
		end

		if not foundElement then

			local unit = oobUnitIndex[nameSearch]
			if unit then
				-- print("DcUT               MB return Found unit.name")
				-- t_checkXY_b = t_checkXY_b + (os.clock() - c_XY_b)

				return unit.x, unit.y, unit.class
			end
		end
	end
end

local function updateAlive(target)

	local nbDead = 0
	local nbdead_last = 0
	local nbMainObjective = 0
	target.alive = 100
	target.alive_last = 0

	--si l'element comporte des nbMainObjective
	for _elementN, element in pairs(target.elements) do
		if element.mainObjective then
			nbMainObjective = nbMainObjective + 1
		end
		if element.dead and element.mainObjective then
			nbDead = nbDead + 1
		end
	end

	if nbDead > 0 then
		target.alive = 100 - (nbDead/ nbMainObjective)*100
	end


	for _elementN, element in pairs(target.elements) do
		if element.dead_last and element.mainObjective then
			nbdead_last = nbdead_last + 1
		end
	end
	if nbdead_last > 0 then
		target.alive_last =  (nbdead_last/ nbMainObjective)*100
	end


	if nbMainObjective == 0 then
		for _elementN, element in pairs(target.elements) do
			if element.dead then
				target.alive = target.alive - 100 / #target.elements
			end
		end

		for _elementN, element in pairs(target.elements) do
			if element.dead_last then
				target.alive_last = target.alive_last + 100 / #target.elements
			end
		end
	end

	if target.alive < 1 then target.alive = 0 end

	return target
end


-- -- Lua implementation of PHP scandir function
-- require "lfs"
-- function scandir(directory)
	-- local i, t, popen = 0, {}, io.popen
	-- local pfile = popen('ls -a "'..directory..'"')
	-- for filename in pfile:lines() do
		-- i = i + 1
		-- t[i] = filename
	-- end
	-- pfile:close()
	-- return t
-- end

-- tabTemplates = scandir("../Templates/")

	-- ["North Cyprus Force 2 move 1"] = {
		-- active = true,
		-- once = true,
		-- condition = 'Return.Mission() < 2 and Return.TargetAlive("North Cyprus Force 2") > 7',
		-- action = {
		-- [1] = 'Action.TemplateActive("North Cyprus Force 2 T1.stm")',
		-- [2] = 'Action.TargetActive("North Cyprus Force 2", true)',
		-- [3] = 'Action.Text("North Cyprus columns crossed the No man s land and are coming from the north of Nicosia")',
		-- },
	-- },

-- camp_triggers = {
 -- action[i]Action.TemplateActive

 -- }


local function tabFileTemplate()
	local arrayFileTemplate = {}
	if camp_triggers == nil then
		-- local arrayFileTemplate
		return arrayFileTemplate
	end

	arrayFileTemplate = {}
	local camp_triggersTemPlaTe =  camp_triggers

	for nTrigger, trigger in pairs(camp_triggersTemPlaTe) do
		if type(trigger.action) == "table" then
			-- Étape 1 : collecter et trier les clés numériques
			local sortedKeys = {}
			for k in pairs(trigger.action) do
				if type(k) == "number" then
					table.insert(sortedKeys, k)
				end
			end
			table.sort(sortedKeys)

			-- Étape 2 : créer une nouvelle table ordonnée sans "trous"
			local orderedActions = {}
			for _, k in ipairs(sortedKeys) do
				table.insert(orderedActions, trigger.action[k])
			end

			-- Étape 3 : remplacer la table d'origine par la version nettoyée
			trigger.action = orderedActions

			-- Étape 4 : ton traitement habituel
			for n = 1, #trigger.action do
				local actionStr = trigger.action[n]

				if actionStr and string.find(actionStr, "%.stm") then
					local res2 = string.match(actionStr, '%b""')
					res2 = string.gsub(res2 or "", '"', "")
					table.insert(arrayFileTemplate, res2)
				end
			end
		end
	end


	return arrayFileTemplate
end

local function buildTemplateIndex()
    for i = 1, #tabTemplates do
        dofile("Templates/" .. tabTemplates[i])

        for side, coalition in pairs(staticTemplate.coalition) do
            for _, country in pairs(coalition.country) do
                for classname, class in pairs(country) do
                    if TemplateIndex[side] and TemplateIndex[side][classname] then
                        for _, group in pairs(class.group or {}) do
                            TemplateIndex[side][classname][group.name] = true
                        end
                    end
                end
            end
        end

        -- dictionnaire
        if staticTemplate.localization
        and staticTemplate.localization.DEFAULT then
            for dictId, realName in pairs(staticTemplate.localization.DEFAULT) do
                for side in pairs(TemplateIndex) do
                    for classT in pairs(TemplateIndex[side]) do
                        TemplateIndex[side][classT][realName] = true
                    end
                end
            end
        end
    end
end

local function findInTemplates(name, side, classT)
    if not (Debug.checkTargetName and (Firstmission_flag or Skipmission_flag)) then
        return true
    end

    local sideIndex = TemplateIndex[side]
    if not sideIndex then return false end

    local classIndex = sideIndex[classT]
    if not classIndex then return false end

    return classIndex[name] == true
end




-- ["requiredModules"] =
-- {
-- 	["WWII Armour and Technics"] = "WWII Armour and Technics",
-- }, -- end of ["requiredModules"]

-- ============================================================================================
-- DC_UpdateTargetlist.lua : REMPLACE la fonction "local function checkRequiredModules()" en entier
-- (de la ligne "local function checkRequiredModules()" jusqu'a son "end" avec "return false").
-- Le commentaire "-- ["requiredModules"] = ..." au-dessus peut rester.
-- L'appel "checkRequiredModules()" juste en dessous reste identique, rien d'autre a changer.
--
-- Avant : la fonction relisait la liste LOCALE tabTemplates, vide a cet endroit du fichier
--         (elle n'est remplie que plus bas, et seulement en debug) -> les modules des templates
--         deja actives n'etaient jamais remis dans ListRequiredModules, donc plus dans le .miz.
-- Apres : on retrouve les templates ACTIVES grace a la marque groupe.templateSource laissee dans
--         oob_ground par Action.TemplateActive (elle est sauvee dans Active/oob_ground.lua, donc
--         elle survit d'une mission a l'autre), on relit le requiredModules de chaque .stm
--         (une seule lecture par fichier, gardee en cache) et on remplit ListRequiredModules.
-- ============================================================================================

-- cache : fichier template -> liste des noms de modules requis (le .stm n'est lu qu'une fois)
TemplateModulesCache = TemplateModulesCache or {}

local function readTemplateModules(file)
	local cached = TemplateModulesCache[file]
	if cached then return cached end

	local list = {}
	local oldStaticTemplate = staticTemplate			--dofile ecrase ce global : on le remet comme on l'a trouve
	staticTemplate = nil

	local ok, err = pcall(dofile, "Templates/"..file)
	if not ok then
		AddLog("DC_UT requiredModules : template |"..tostring(file).."| illisible, ses modules requis sont ignores : "..tostring(err))
	elseif type(staticTemplate) == "table" and type(staticTemplate.requiredModules) == "table" then
		for _, value in pairs(staticTemplate.requiredModules) do
			list[#list + 1] = tostring(value)
		end
		table.sort(list)
	end

	staticTemplate = oldStaticTemplate
	TemplateModulesCache[file] = list
	return list
end

local retroTagCache = {}		--fichier .stm -> { [nomDeGroupe] = true }

--noms des groupes sol d'un .stm (une seule lecture par fichier et par process)
local function readTemplateGroupNames(file)
	local cached = retroTagCache[file]
	if cached then return cached end

	local names = {}
	local oldStaticTemplate = staticTemplate
	staticTemplate = nil

	local ok, err = pcall(dofile, "Templates/"..file)
	if not ok then
		AddLog("DC_UT RetroTag : template |"..tostring(file).."| illisible, ignore : "..tostring(err))
	elseif type(staticTemplate) == "table" and type(staticTemplate.coalition) == "table" then
		for _, coalition in pairs(staticTemplate.coalition) do
			for _, country in pairs(coalition.country or {}) do
				for _, classname in ipairs({ "vehicle", "ship", "static" }) do
					local class = country[classname]
					if type(class) == "table" and type(class.group) == "table" then
						for _, group in pairs(class.group) do
							if type(group) == "table" and type(group.name) == "string" then
								names[group.name] = true
							end
						end
					end
				end
			end
		end
	end

	staticTemplate = oldStaticTemplate
	retroTagCache[file] = names
	return names
end

--fichiers .stm cites dans camp_triggers : Action.TemplateActive("a.stm") ou ({"a.stm", "b.stm"})
local function templateFilesFromTriggers()
	local files, seen = {}, {}
	if type(camp_triggers) ~= "table" then return files end

	for _, trigger in pairs(camp_triggers) do
		if type(trigger) == "table" and type(trigger.action) == "table" then
			for _, actionStr in pairs(trigger.action) do
				if type(actionStr) == "string" and string.find(actionStr, "TemplateActive", 1, true) then
					for _, quote in ipairs({ '"', "'" }) do
						for file in string.gmatch(actionStr, quote.."([^"..quote.."]-%.stm)"..quote) do
							if not seen[file] then
								seen[file] = true
								files[#files + 1] = file
							end
						end
					end
				end
			end
		end
	end

	table.sort(files)
	return files
end

function RetroTagTemplates()
	if camp.templateRetroTagDone then return end
	if type(camp_triggers) ~= "table" or type(oob_ground) ~= "table" then return end	--rien a lire : on retentera

	local files = templateFilesFromTriggers()
	if #files == 0 then
		camp.templateRetroTagDone = true
		return
	end

	--noms des groupes de la mission de base : un groupe de meme nom y est un groupe de base, pas un import
	local baseNames = {}
	if type(mission) == "table" and type(mission.coalition) == "table" then
		for _, side in pairs(mission.coalition) do
			for _, country in pairs(side.country or {}) do
				for _, class in pairs(country) do
					if type(class) == "table" and type(class.group) == "table" then
						for _, group in pairs(class.group) do
							if type(group) == "table" and group.name then baseNames[group.name] = true end
						end
					end
				end
			end
		end
	end

	local nbTagged, nbAmbiguous, nbBase = 0, 0, 0

	for sideName, side in pairs(oob_ground) do
		if type(side) == "table" then
			for _, country in pairs(side) do
				if type(country) == "table" then
					for _, classname in ipairs({ "vehicle", "ship", "static" }) do
						local class = country[classname]
						if type(class) == "table" and type(class.group) == "table" then
							for _, group in pairs(class.group) do
								if type(group) == "table" and type(group.name) == "string"
								and not group.templateSource and not group.wargameFormationId then

									--noms a chercher dans les templates : nom actuel, nom d'origine, nom sans suffixe _T2, _T3
									local wanted = { group.name }
									if group.templateOrigName then wanted[#wanted + 1] = group.templateOrigName end
									local stripped = string.gsub(group.name, "_T%d+$", "")
									if stripped ~= group.name then wanted[#wanted + 1] = stripped end

									--un nom de la mission de base (sans renommage) = groupe de base : jamais marque
									if baseNames[group.name] and not group.templateOrigName then
										local inTemplate = false
										for _, file in ipairs(files) do
											if readTemplateGroupNames(file)[group.name] then inTemplate = true break end
										end
										if inTemplate then nbBase = nbBase + 1 end
									else
										local found = {}
										for _, file in ipairs(files) do
											local names = readTemplateGroupNames(file)
											for _, w in ipairs(wanted) do
												if names[w] then found[#found + 1] = file break end
											end
										end

										if #found == 1 then
											group.templateSource = found[1]
											nbTagged = nbTagged + 1
											if Debug.debug then print("DC_UT RetroTag "..sideName.." |"..group.name.."| <- "..found[1]) end
										elseif #found > 1 then
											nbAmbiguous = nbAmbiguous + 1
											AddLog("DC_UT RetroTag AMBIGU : groupe |"..group.name.."| present dans plusieurs templates ("..table.concat(found, ", ").."), non marque")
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

	camp.templateRetroTagDone = true
	AddLog("DC_UT RetroTag : "..nbTagged.." groupe(s) marque(s) templateSource, "..nbAmbiguous.." ambigu(s), "
		..nbBase.." ignore(s) car de meme nom qu'un groupe de base_mission ("..#files.." template(s) de camp_triggers examines)")
end


local function checkRequiredModules()
	--1) fichiers des templates deja actives = ceux dont des groupes portent templateSource dans oob_ground
	local files = {}
	for _, side in pairs(oob_ground) do
		if type(side) == "table" then
			for _, country in pairs(side) do
				if type(country) == "table" then
					for _, class in pairs(country) do
						if type(class) == "table" and type(class.group) == "table" then
							for _, group in pairs(class.group) do
								if type(group) == "table" and type(group.templateSource) == "string" then
									files[group.templateSource] = true
								end
							end
						end
					end
				end
			end
		end
	end

	local sortedFiles = {}
	for file in pairs(files) do sortedFiles[#sortedFiles + 1] = file end
	table.sort(sortedFiles)

	--2) leurs modules requis -> ListRequiredModules (meme structure qu'avant : name + origine)
	for _, file in ipairs(sortedFiles) do
		for _, moduleName in ipairs(readTemplateModules(file)) do
			local origine = "Template: "..file
			if ListRequiredModules[moduleName] then
				table.insert(ListRequiredModules[moduleName].origine, origine)
			else
				ListRequiredModules[moduleName] = {
					["name"] = moduleName,
					["origine"] = { origine },
				}
			end
		end
	end

	return false
end


checkRequiredModules()

if Debug.checkTargetName and (Firstmission_flag or Skipmission_flag) then
    tabTemplates = tabFileTemplate()
end

--met a jour la structure des ejectedPilot dans le targetlist
for side, targets in pairs(targetlist)	 do
	for targetsN , target in pairs(targets) do
		if target.task and target.task == "CSAR" then
			if target["SumEjectedPilotDay"] or target["sumEjectedPilotDay"] or target.type == "ejectedPilot" then

				--met à jour la nouvelle structure des ejectedPilot
				target = PatchEjectedPilotStructure(target, "targetlist")

			end
		end
	end
end

local newTargetEjecPilot = {
	red = {},
	blue = {},
}
--change l'oganisation des ejectedPilot
for side, targets in pairs(targetlist) do
	for targetN, target in pairs(targets) do
		if target.task == "CSAR" and target.elements then

			for elementN, element in ipairs(target.elements) do
				if element and type(element) == 'table' then

					local entrie = element

					local mgrsStr
					if entrie.lat and entrie.lon then
						mgrsStr = LatLonToMGRS(entrie.lat, entrie.lon, 100)
					else
						mgrsStr = "Unknown"
					end

					entrie["ATO"] = true
					entrie["isStructure"] = false
					entrie["firepower"] =
					{
						["min"] = 1,
						["max"] = 1,
					}
					entrie["priority"] = 5
					entrie["task"] = "CSAR"
					entrie["type"] = "Ejected Pilot"
					-- entrie["selectedUnitSAR"] = "160th SOAR Det 1"
					entrie["name"] = entrie["name"]
					entrie["alive_last"] = 0
					entrie["alive"] = 100
					entrie["titleName"] = entrie["name"]
					entrie["testMGRS"] = mgrsStr
					entrie.MGRS_Chute_1km = GetFuzzyMGRS(entrie.grid, 1000)
					entrie.MGRS_Chute_10KM = GetFuzzyMGRS(entrie.grid, 10000)

					table.insert(newTargetEjecPilot[side], entrie)

				end
			end
			target.element = nil
			target.task = "CSAR_OLD"
		end
	end
end

--ajoute les nouveaux target dans la table targetList:
for side, targets in pairs(newTargetEjecPilot) do
	for i, target in ipairs(targets) do
		table.insert(targetlist[side], target)
	end
end

--supprime de la table targetlist tous les targets ayant comme task : "CSAR_OLD"
for side, targets in pairs(targetlist) do
	for i = #targets, 1, -1 do
		if targets[i].task == "CSAR_OLD" then
			table.remove(targets, i)
		end
	end
end

--ajoute dans une table Index_ejectPil, tous les ejectedPilot de la table targetlist
Index_ejectPil ={}
for side, targets in pairs(targetlist) do
	Index_ejectPil[side] = {}
	for targetN, target in pairs(targets) do
		if target.type and target.type == "Ejected Pilot" then

			Index_ejectPil[target.name] = true

		end
	end
end

if camp_ZoneSAR and camp_ZoneSAR ~= nil then
	for sideTL, targets in pairs(targetlist) do
		if camp_ZoneSAR[sideTL] then
			for zoneName, zPilots in pairs(camp_ZoneSAR[sideTL]) do

				if not zPilots[1] then
					print("DcUT Error_04 : No pilot in this SAR zone: "..tostring(zoneName).." for side "..tostring(sideTL) )
					AddLog("DcUT Error_04 : No pilot in this SAR zone: "..tostring(zoneName).." for side "..tostring(sideTL) )
					-- os.execute 'pause'
				end

				for i = 1, zPilots[1] and #zPilots or 0 do		--une zone vide ne bloque plus les zones suivantes

					if not Index_ejectPil[zPilots[i].name] then

						local ePriority = 0
						if zPilots[i].inTheEnemyCamp then
							ePriority = 5
						else
							ePriority = 10
						end

						if zPilots[i].pilotName then
							ePriority = 50
						end

						local newTarget = zPilots[i]
						newTarget.type = "Ejected Pilot"
						newTarget.x = newTarget.x or zPilots[i].pos.x
						newTarget.y = newTarget.y or zPilots[i].pos.y
						newTarget.z = newTarget.z or zPilots[i].pos.z
						newTarget.task = "CSAR"
						newTarget.priority = ePriority
						newTarget.titleName = zPilots[i].name
						newTarget.type = "Ejected Pilot"
						newTarget.firepower = {
								min = 1,
								max = 1,
							}
						newTarget.MGRS_Chute_1km = GetFuzzyMGRS(zPilots[i].grid, 1000)
						newTarget.MGRS_Chute_10KM = GetFuzzyMGRS(zPilots[i].grid, 10000)
						newTarget.selectedUnitSAR = zPilots[i].selectedUnitSAR or zPilots[1].selectedUnitSAR


						table.insert(targets,newTarget )
					end
				end
			end
		end
	end
end


--suppression des éléments inutile (rescued ou POW)
--supprime de la table targetlist tous les targets ayant comme task : "CSAR_OLD"
for side, targets in pairs(targetlist) do
	for i = #targets, 1, -1 do
		local target = targets[i]
		if target.type and target.type == "Ejected Pilot" then
			if target.status and (target.status == 'rescued' or target.status == "POW" or target.status == "error") then
				table.remove(targets, i)
			end
		end
	end
end


--supprime les pilots de targetlist s'ils n'existent pas dans camp_ZoneSAR
--(camp_ZoneSAR peut etre nil, ex: saut temporel ; dans ce cas aucun pilote n'est connu, on les retire tous)
if not camp_ZoneSAR then
	AddLog("DcUT camp_ZoneSAR est nil a ce stade (saut temporel ?), les Ejected Pilot de targetlist seront retires")
end

for side, targets in pairs(targetlist) do
	local zonesSide = camp_ZoneSAR and camp_ZoneSAR[side] or {}

	for i = #targets, 1, -1 do
		local target = targets[i]
		if target.type and target.type == "Ejected Pilot" then

			local foundPilot = false
			for zoneName, zones in pairs(zonesSide) do
				for pilotN, pilot in ipairs(zones) do
					if pilot.name == target.name then
						foundPilot = true
						break
					end
				end
				if foundPilot then break end
			end

			if not foundPilot then

				print("DcUT A no found Pilot, delete him in targetList "..tostring(target.name) )

				table.remove(targets , i)

			end
		end
	end
end

for side, targets in pairs(targetlist) do
	for targetN, target in pairs(targets) do
		if target.task == "CSAR" then
			target.radio_on = nil
			target.smokeTiming = nil
			target.radio_start = nil
			target.closeRoad = nil
			-- target.pos = nil
			target.groupSAR = nil
			target.nameId = nil
			target.unit = nil
			target.initiatorMissionID = nil
			target.createdSoldier = nil
			target.initiator = nil
			target.unitObj = nil

			if target.firepower and target.firepower.max then
				target.firepower.max = 1
			end

		end
	end
end

for sideName, targets in pairs(targetlist) do													--Iterate through all side
	for targetN, target in ipairs(targets) do												--Iterat through all targets
		local maxRange = 0
		local deadCount = 0
		if not target.name then
			target.name = target.titleName
		end

		if not target.name then
			print("DcUT no target.name , voici le target.titleName: "..tostring(target.titleName) )
			_affiche(target, "DcUT TargetNoName") os.execute 'pause'
		end

		-- checkBug(target, "targetlist", "name")
		if target.titleName then checkBug(target.titleName, "targetlist", "target.titleName") end
		if target.name then checkBug(target.name, "targetlist", "target.name") end

		target.ATO = true																	--add target to ATO boolean

		if  target.task ~= "Runway Attack" then
			target.alive = nil																--clear target alive value
		end

		local targetside = "red"															--variable which side the target is on
		if sideName == "red" then
			targetside = "blue"
		end


		--target position by refpoint
		if target.refpoint then																--target coordinates are referenced by a refpoint

			if Refpoint then																--global Refpoint is not available when UpdateTargelist is called by DEBRIEF_Master. In this case updating the target coordinates can be ignored as this is not needed for Debriefing.

				--pattern de camp_zones : efface puis relu a chaque passe
				target.patternAxis = nil
				target.patternLength = nil

				if type(target.refpoint) == "table" then									--multiple refpoints
					target.MultiPoints = {}
					for n = 1, #target.refpoint do
						local point = Refpoint[target.refpoint[n]]
						if point then
							table.insert(target.MultiPoints, { x = point.x, y = point.y })
						else
							AddLog("DC_UT : zone |"..tostring(target.refpoint[n]).."| introuvable (targetlist |"..tostring(target.titleName).."|)")
						end
					end
					if target.MultiPoints[1] then
						target.x = target.MultiPoints[1].x									--for targets with multiple points use first point as target coordinates (proforma only, not needed for tasks with multiple points)
						target.y = target.MultiPoints[1].y
					else
						target.MultiPoints = nil
					end
				else																		--only a single refoint
					if not Refpoint[target.refpoint] then
						AddLog("DCE does not find the name of this reference (of targetlist) in camp_zones.lua or baseMission.miz "..tostring(target.refpoint))
					else
						target.x = Refpoint[target.refpoint].x								--get x-coordinate
						target.y = Refpoint[target.refpoint].y								--get y-coordinate

						local zone = RefpointZone and RefpointZone[target.refpoint]
						if zone and zone.shape == "pattern" then							--hippodrome : axe et longueur
							target.patternAxis = zone.axis
							target.patternLength = zone.length
						elseif zone and zone.shape == "polygon" and target.task == "Reconnaissance" then
							--reco : un point au hasard dans le polygone, le meme pendant toute la generation
							ReconPoints = ReconPoints or {}
							local key = tostring(target.titleName or target.name).."|"..target.refpoint
							ReconPoints[key] = ReconPoints[key] or RandomPointInCampZone(zone)
							target.x = ReconPoints[key].x
							target.y = ReconPoints[key].y
						elseif zone and zone.shape == "line" then							--ligne : une suite de points
							target.MultiPoints = {}
							for n = 1, #zone.points do
								target.MultiPoints[n] = { x = zone.points[n].x, y = zone.points[n].y }
							end
						end
					end
				end
				if target.x == nil or target.y == nil then
					checkBug3(" Error_01: Refpoint '" .. tostring(target.refpoint) .. "' of target '" .. tostring(target.name) .. "' not found!")
				end
			end
		end

		target.threatAxis = nil															--axe threatAuto : recalculé à chaque passe

		--target position slaved to group/unit
		if target.slaved then															--target coordinates are slaved relative to a group/unit

			local master = target.slaved[1]
			local bearing = target.slaved[2]
			local distance = target.slaved[3]

			local master_x
			local master_y

			--find either master group or units (vehicle or ship) and get master  x-y coordinates
			for countryN, country in pairs(oob_ground[sideName] or {}) do								--go through sides(red/blue)
				if country.vehicle then													--country has vehicles
					for group_n,group in ipairs(country.vehicle.group) do				--go through groups
						if group.name == master then
							master_x = group.x
							master_y = group.y
							break
						else
							for unit_n,unit in ipairs(group.units) do
								if unit.name == master then
									master_x = unit.x
									master_y = unit.y
									break
								end
							end
						end
					end
				end

				if country.ship then
					for groupN,group in ipairs(country.ship.group) do
						if group.name == master then
							master_x = group.x
							master_y = group.y
							break
						else
							for unitN,unit in ipairs(group.units) do
								if unit.name == master then
									master_x = unit.x
									master_y = unit.y
									break
								end
							end
						end
					end
				end
			end

			if master_x and master_y then													--a master was found
				target.x = master_x + math.cos(math.rad(bearing)) * distance				--update target position relative to master position
				target.y = master_y + math.sin(math.rad(bearing)) * distance				--update target position relative to master position

				local ok, err = pcall(applyThreatAuto, sideName, target, { x = master_x, y = master_y })
				if not ok then																--en cas d'erreur, la position slaved d'origine reste
					local txt = "DC_UT threatAuto error on target '" .. tostring(target.titleName) .. "': " .. tostring(err)
					threatAutoLog(tostring(sideName) .. "|" .. tostring(target.titleName), txt)
					AddLog(txt)
				end
			else																			--no master was found
				checkBug3(" Error_02 target position slaved to group/unit : Master '" .. tostring(master) .. "' of target '" .. tostring(target.titleName) .. "' not found!")
			end
		end

		local debugTxt = ""

		if target.task == "Strike" then

			-- local c_st = os.clock()

			if target.wargameFormation then
				--formation gérée par le wargame (DCE_Manager): DC_UpdateWargame.lua (exécuté avant
				--ce fichier) a déjà réconcilié oob_ground. ScriptsMod ne fait ici QUE le minimum:
				--threat calc + alive (updateAlive est appelé plus loin, hors de ce bloc, pour tous
				--les targets ayant des elements). On ne touche ni à target.x/y, ni à element.class.

				if target.alive == nil then target.alive = 100 end
				-- if target.alive_last == nil then target.alive_last = nil end
				if target.alive_last == nil then target.alive_last = 0 end
				target.targetDead_last = nil

				local group = oobGroupIndex[target.name]
				if group then
					target.foundOobGround = true
					target.groupId = group.groupId
				elseif not target.foundOobGround then
					checkBug3(" Error_wargame_01: wargame target |"..tostring(target.name).."| (formationId "..tostring(target.wargameFormationId)..") introuvable dans oob_ground, DC_UpdateWargame.lua a peut-être échoué pour cette formation")
				end

				if GroundthreatsAll and target.elements then
					local threats = GroundthreatsAll[DCS_ENI_Side[sideName]]
					if threats then
						for _, element in pairs(target.elements) do
							if not element.dead and element.x and element.y then
								for _, threat in pairs(threats) do
									local dx = element.x - threat.x
									local dy = element.y - threat.y
									local dist = dx*dx + dy*dy

									if dist <= threat.range * threat.range then
										if threat.range > maxRange then
											maxRange = threat.range
										end
										element.range = threat.range
									end
								end
							end
						end
					end
				end
				target.range = maxRange

			elseif target.class == nil or target.class == "vehicle" or  target.class == "static"  then										--For scenery object targets

				target.alive = 100														--Introduce percentage of alive target elements
				target.x = 0															--Introduce x coordinate for target
				target.y = 0															--Introduce y coordinate for target
				target.alive_last = nil													--Introduce percentage of elements that died in last mission (for Debriefing)
				target.targetDead_last = nil

				if target.name == nil then
					_affiche(target, "target nil")
				end

				local checkGroup = {}
				checkGroup[target.name] = {
					MainObjective = true,
				}

				-- local c_additional = os.clock()

				if target.additionalGroupName then
					for checkGroupN, checkGroupName in pairs(target.additionalGroupName) do
						checkGroup[checkGroupName] = {
							MainObjective = false,
						}
					end
				end
				if target.additionalGroupName_MainObjective and target.additionalGroupName then
					for checkGroupN, checkGroupName in pairs(target.additionalGroupName) do
						checkGroup[checkGroupName] = {
							MainObjective = true,
						}
					end
				end
				if target.elements then
					for _elementN, element_ in pairs(target.elements) do
						if element_.class and element_.class == "static" then
							checkGroup[element_.name] = {
								MainObjective = true,
							}
						end
					end
				end

				-- t_additional = t_additional + (os.clock() - c_additional)

				-- local c_oob = os.clock()
				local group = oobGroupIndex[target.name]
				if group then
					target.foundOobGround = true
					if group.probability and group.probability < 1 then		--if group probability of spawn is less than 100%
						target.ATO = false									--remove target to ATO
					end
					target.alive = 100										--Introduce percentage of alive target elements
					target.groupId = group.groupId							--store target group ID
					target.x = group.x										--add x coordinate of target
					target.y = group.y										--add y coordinate of target

					--TODO revoir ça et ajouter certainement un fix&noHidden dans les param des gros SAM
					-- if target.lat and target.lon then
					-- 	group.hidden = true
					-- end

					if not target.elements then target.elements = {} end	--add elements table

					-- local tu = os.clock()

					for unit_n, unit in pairs(group.units) do				--Iterate through all units of group
						local alreadyThere = false
						for elementN, element in pairs(target.elements) do
							if unit.name == element.name then

								if not element.dead and unit.dead then
									target.targetDead_last = true
								end

								element.dead = unit.dead
								element.dead_last = unit.dead_last
								element.CheckDay = unit.CheckDay
								element.x = unit.x
								element.y = unit.y
								element.class = group.class
								element.fromGroupName = true
								element.type = unit.type
								element.mainObjective = checkGroup[group.name].MainObjective

								alreadyThere = true
								break
							end
						end

						if not alreadyThere then

							local elementTemp = {							--add new element
								name = unit.name,								--store unit name
								dead = unit.dead,								--store unit status
								dead_last = unit.dead_last,						--store unit dead_last
								CheckDay = unit.CheckDay,						-- M19 ajoute la date destruction/ravito pour les futurs check de ravitaillement
								x = unit.x,
								y = unit.y,
								class =  group.class,
								fromGroupName = true,
								type = unit.type,
								mainObjective = checkGroup[group.name].MainObjective,

							}

							table.insert(target.elements, elementTemp)
						end

					end

					--PERF: une seule passe quand tous les elements sont à jour (avant : répétée pour chaque unité)
						if GroundthreatsAll then
							local threats = GroundthreatsAll[DCS_ENI_Side[sideName]]
							if threats then
								for _, element in pairs(target.elements) do
									if not element.dead and element.x and element.y then
										for _, threat in pairs(threats) do
											local dx = element.x - threat.x
											local dy = element.y - threat.y
											local dist = dx*dx + dy*dy

											if dist <= threat.range * threat.range then
												if threat.range > maxRange then
													maxRange = threat.range
												end
												element.range = threat.range
											end
										end
									end
								end
							end
						end

					target.range = maxRange

				end

				-- local c_template = os.clock()
				if not target.foundOobGround then
					local inTemplate = findInTemplates(target.name, targetside, "vehicle")
					if inTemplate then
						target.foundOobGround = true
					end
				end

				target.range = maxRange

				if target.elements then
					--permet de rechercher les elements déjà present dans targetList, car renseigné par campaignMaker
					for elementN, element in pairs(target.elements) do
						if element.fromGroupName == nil and element.fromUnitName == nil  then

							-- local c_elemA = os.clock()
							local temp = {x=0,y=0,class=""}
							temp.x, temp.y, temp.class = checkElementXY(element.name, targetside)

							-- local c_elemB = os.clock()
							if temp.x == nil and element.name then

								temp.x, temp.y, temp.class = checkElementXY(element.name.."-1", targetside)
								if temp.x ~= nil then
									element.name = element.name.."-1"
								end
							end


							if temp.x == nil then
								element.class = "MapObject"
							else
								element.class = temp.class
								element.x = temp.x
								element.y = temp.y
							end

							if  element.x then
								target.x = element.x
								target.y = element.y
							end

						end

						if not target.inactive and (element.x == 0 or not element.x)  then
							checkBug3(" Error_05 : this targelist item was not found in oob_ground or base_mission, a space character error or -1?:  |" .. tostring(element.name) .. "|")
						end
					end
				end

				if (target.x == nil or target.x == 0) and not target.inactive then
					local totalGoodXY = 0
					local centre = {
						x=0,
						y=0,
					}
					if target.elements then
						for elementN, element in pairs(target.elements) do
							if element.x and element.y then
								centre.x = centre.x + element.x
								centre.y = centre.y + element.y
								totalGoodXY = totalGoodXY + 1
							end
						end
						if totalGoodXY > 0 then
							target.x = centre.x / totalGoodXY
							target.y = centre.y / totalGoodXY
						end
					else

						local txt = "DcUT no found xy "..tostring(target.titleName).." (normal message if it's a template activation)"
						AddLog("DC_UT checkBug_xy :"..txt)
					end
				end

			elseif target.class == "airbase" then											--target consists of aircraft on ground
				target.ATO = false														--remove target from ATO (gets reverted further down if there are ready planes at target airbase)
				-- target.alive = 0
				for n = 1, #oob_air[targetside] do										--iterate through enemy aviation units
					checkBug(oob_air[targetside][n].base, "oob_air", "airbase")
					if oob_air[targetside][n].base == target.name then						--aviation unit is on target base
						if db_airbases[target.name] then									--if the target airbase has an entry in db_airbases table
							target.foundOobGround = true
							if oob_air[targetside][n].roster.ready > 0 then					--aviation unit has ready aircraft
								target.ATO = true											--add target to ATO
								-- target.alive =  oob_air[targetside][n].roster.ready
								target.unit = {												--add entry for aviation unit at target airbase
									name = oob_air[targetside][n].name,						--name of aviation unit at target airbase
									type = oob_air[targetside][n].type,						--type of aircraft at target airbase
									number = oob_air[targetside][n].roster.ready,			--ready aircraft of aviation unit at target airbase
								}
								target.x = db_airbases[target.name].x						--add x coordinate of target
								target.y = db_airbases[target.name].y						--add y coordinate of target
								if not target.x or target.x == nil then
									checkBug3(" Error_7: this base |"..tostring(target.name).."| linked to this objective  (targetlist_ini.lua)|"..tostring(target.titleName).."| was not found in the file (db_airbase.lua)")

								end
							end
						end
					end
				end
				if not target.foundOobGround then
					checkBug3(" Error_8: this base |"..tostring(target.name).."| linked to this objective  (targetlist_ini.lua)|"..tostring(target.titleName).."| was not found in the file (db_airbase.lua)")
				end

			end

		elseif target.task == "Anti-ship Strike" then										--For ship group targets
			-- for country_n, country in pairs(oob_ground[targetside]) do						--iterate through countries
			-- 	if country.ship then
			-- 		for group_n, group in pairs(country.ship.group) do						--Iterate through groups in country.ship.group table
			-- 			checkBug(group.name, "base_mission", "ship")
					-- if group.name == target.name then									--If the target is found in group table

			local group = oobGroupIndex[target.name]
			if group then
				target.foundOobGround = true
				if group.probability and group.probability < 1 then			--if group probability of spawn is less than 100%
					target.ATO = false										--remove target to ATO
				end
				target.alive = 100											--Introduce percentage of alive target elements
				target.groupId = group.groupId								--store target group ID
				target.x = group.x											--add x coordinate of target
				target.y = group.y											--add y coordinate of target

				if target.lat and target.lon then
					group.hidden = true
				end

				target.elements = {}										--add elements table
				target.alive_last = 0										--Introduce percentage of elements that died in last mission (for Debriefing)
				for unit_n, unit in pairs(group.units) do					--Iterate through all units of group
					local temp = {x=0,y=0,class=""}
					-- temp.x, temp.y, temp.class = checkElementXY(unit, targetside)
					temp.x, temp.y, temp.class = unit.x, unit.y, group.class
					if temp.x == nil then
						temp.class = "MapObject"
					end
					target.elements[unit_n] = {								--add new element
						name = unit.name,									--store unit name
						dead = unit.dead,									--store unit status
						dead_last = unit.dead_last,							--store unit dead_last
						CheckDay = unit.CheckDay,							-- M19 ajoute la date destruction/ravito pour les futurs check de ravitaillement
						class = temp.class,
						x = temp.x,
						y = temp.y,
						type = unit.type,
						mainObjective = true,
					}
				end
				for unit_n, unit in pairs(group.units) do						--Iterate through all units of group
					if unit.dead then											--Unit is dead
						target.alive = target.alive - 100 / #target.elements	--reduce target alive percentage
					end
					if unit.dead_last then
						target.alive_last = target.alive_last + 100 / #target.elements	--add target died in last mission percentage
					end
				end
				target.alive = math.floor(target.alive)
				target.alive_last = math.floor(target.alive_last)
				-- break
			end
				-- 	end
				-- end
			-- end

			if not target.foundOobGround then
				-- local InTemplate = findInTemplates(target.name, targetside, "ship", true)
				local InTemplate = findInTemplates(target.name, targetside, "ship")
				if InTemplate then
					target.foundOobGround = true
				end
			end


			-- if not target.foundOobGround then checkBug3("DC_UT Anti-ship Strike error Not Found "..tostring(target.titleName)) end
			if not target.foundOobGround then checkBug3(" Error_9: this Ship |"..tostring(target.name).."| linked to this objective  (targetlist_ini.lua)|"..tostring(target.titleName).."| was not found in the file (base_mission.miz or template)") end

		elseif target.task == "Transport" and target.wargameLogistic == "airlift" then		--WARGAME airlift (DCE_Manager) : destination = point WG_POINT_..., PAS un aerodrome
			--Pourquoi: la branche native Transport/Nothing plus bas lit db_airbases[target.destination].x : ca plante
			--(nil index) avec un point wargame. On garde donc x/y de l'entree (= position du point de livraison)
			--et on ne touche a rien d'autre.
			--ATO=true : le generateur (WG_AirliftProcess / WG_AirliftFinalize, ATO_Generator_C_Core.lua)
			--decide ensuite : si aucun helico ne peut servir la cible, il remet lui-meme ATO=false + wargameNote.
			target.ATO = true

			if not target.x or not target.y then
				AddLog("DcUT Error_wargame_02: l'entree airlift |"..tostring(target.name).."| n'a pas de position x/y (point "..tostring(target.destination)..")")
			else
				AddLog("DcUT wargame airlift |"..tostring(target.name).."| ATO=true x="..math.floor(target.x).." y="..math.floor(target.y)
					.." load="..tostring(target.wargameLoadX)..","..tostring(target.wargameLoadY)
					.." cargo="..tostring(target.wargameCargoKg).." need="..tostring(target.wargameNeedKg).." inactive="..tostring(target.inactive))
			end

		elseif target.task == "Transport" or target.task == "Nothing" then					--For transport or ferry tasks
			if target.destination and not db_airbases[target.destination] then
				print("DcUT from targetlist/destination, no found |"..tostring(target.destination).."|  in db_airbases ")

			elseif target.destination and not db_airbases[target.destination].x then
				print("DcUT from targetlist/destination, no found |"..tostring(target.destination).."| xy position, in db_airbases ")
			end
			local destBase = target.destination and db_airbases[target.destination]
			if destBase and destBase.x and destBase.y then
				target.x = destBase.x
				target.y = destBase.y
			else																			--avant : plantage de la génération
				target.ATO = false
				AddLog("DC_UT Error_13: destination |"..tostring(target.destination).."| of target |"..tostring(target.titleName).."| unusable, target removed from ATO")
			end

		elseif target.task == "CSAR" then
			target.alive = 100
			target.alive_last = 0

			if not target.x then
				checkBug3(" Error_10: The x and y positions of this CSAR position are missing:  '" .. tostring(target.titleName) .. "!")
			end
			local nbElem = math.max(1, target.elements and #target.elements or 1)		--un pilote éjecté n'a pas d'elements
			if target.dead then															--if target element is dead
				target.alive = target.alive - 100 / nbElem							--reduce target alive percentage
			end
			if target.dead_last then
				target.alive_last = target.alive_last + 100 / nbElem				--add target died in last mission percentage
			end

			target.alive = math.floor(target.alive)
			target.alive_last = math.floor(target.alive_last)

		elseif target.task == "Runway Attack" then
			--creation des parties de Runway à bombarder, crée à partir des info runway.hdg et runway.length x et y
			-- la mise a jour du target runway se fait dans le fichier DEBRIEF_StatsEvaluation.lua
			-- en fonction du runway.life qui doit etre de 3600 point lorsqu'il est intacte.


			-- local t_ru = os.clock()

			debugTxt = debugTxt.." 0 "..tostring(target.db_airbaseName)

			if db_airbases[target.db_airbaseName] then									--if the target airbase has an entry in db_airbases table

				target.foundOobGround = true


				target.x = db_airbases[target.db_airbaseName].x						--add x coordinate of target
				target.y = db_airbases[target.db_airbaseName].y						--add y coordinate of target

				if db_airbases[target.db_airbaseName].runways and db_airbases[target.db_airbaseName].runways[1] and db_airbases[target.db_airbaseName].runways[1].hdg then
					--pour le cas particulier des runway non detecté à l'impacte bombe, il faut s appuyer sur target.element.dead et non oob_ground dead
					debugTxt = debugTxt.." A "
					if target.elements == nil   then
						debugTxt = debugTxt.." Ab "
						target.alive = 100
						-- target.alive_last = 0
						for iRunway, runway in ipairs(db_airbases[target.db_airbaseName].runways) do
							debugTxt = debugTxt.." Ac "
							if runway.x and runway.x ~= 0 then
								debugTxt = debugTxt.." Ad "
								--pour la map caucasus
								if camp.theatre and (string.lower(camp.theatre)  == "caucasus" or string.lower(camp.theatre)  == "persiangulf") then
									debugTxt = debugTxt.." Ae "
									local hdg = runway.hdg
									if not runway.true_hdg or runway.true_hdg == nil then
										hdg = runway.hdg + camp.variation
									end

									local runwayDecal  = GetOffsetPoint({x=runway.x, y=runway.y}, hdg+90, 30)
									runway.x = runwayDecal.x
									runway.y = runwayDecal.y

									local distance = 0
									local interval = runway.length / 9
									for e = 1, 8 do
										distance = distance + interval
										local newPos = GetOffsetPoint({x=runway.x, y=runway.y}, hdg, distance)
										if not target.elements then target.elements = {} end

										target.elements[#target.elements +1] = {
											name = target.db_airbaseName.." runway "..runway.name.." part "..e,
											x = newPos.x,
											y = newPos.y,
											mainObjective = true,
										}

									end

								-- elseif camp.theatre and string.lower(camp.theatre) == "syria" then
								else
									debugTxt = debugTxt.." Ad2 "
									--pour la map Syria
									local hdg = runway.hdg
									if not runway.true_hdg or runway.true_hdg == nil then
										hdg = runway.hdg + camp.variation
									end
									local distance = 0
									local interval = runway.length / 9
									for e = 1, 4 do
										distance = distance + interval
										local newPos = GetOffsetPoint({x=runway.x, y=runway.y}, hdg, distance)
										if not target.elements then target.elements = {} end

										target.elements[#target.elements +1] = {
											name = target.db_airbaseName.." runway part "..e,
											x = newPos.x,
											y = newPos.y,
											mainObjective = true,
										}

									end
									hdg = hdg + 180

									distance = 0
									for e = 5, 8 do
										distance = distance + interval
										local newPos = GetOffsetPoint({x=runway.x, y=runway.y}, hdg, distance)
										if not target.elements then target.elements = {} end

										target.elements[#target.elements +1] = {
											name = target.db_airbaseName.." runway part "..e,
											x = newPos.x,
											y = newPos.y,
											mainObjective = true,
										}

									end
								end
							end
						end
					else --si les element runway exite
						debugTxt = debugTxt.." B "
						for elementN, element in pairs(target.elements) do
							element.mainObjective = true
						end

						if target.alive and target.alive < 50 then
							target.ATO = false										--remove target to ATO
							debugTxt = debugTxt.." Ba "
							--rempli la table camp qui sera utilisé pour détruire artificiellement la piste pendant le jeux
							if not camp.runwayCratere then camp.runwayCratere = {} end
							if not camp.runwayCratere[target.titleName] then
								camp.runwayCratere[target.titleName] = target
							end
						end

						if not target.alive or target.alive == nil then
							target.alive = 100
						end


						-- --met à jour target_dead_last pour avoir le (-70%) par exemple dans le DEBRIEF_Text
						-- for e = 1, #target.elements do												--Iterate through elements of target
						-- 	if target.elements[e].dead_last then
						-- 		target.alive_last = target.alive_last + 100 / #target.elements		--add target died in last mission percentage
						-- 	end
						-- end

						-- target.alive_last = math.floor(target.alive_last)

						--met à jour target_dead_last pour avoir le (-70%) par exemple dans le DEBRIEF_Text
						--TODO revoir ça, car dead_last n'est pas utilisé pour ça
						for e = 1, #target.elements do												--Iterate through elements of target
							if target.elements[e].dead_last then
								target.alive = target.alive + 100 / #target.elements		--add target died in last mission percentage
							end
						end

						target.alive = math.floor(target.alive)
					end

				else
					local txtBug = "DcUT The information runway hdg and lenght and position runway.x, runway.y are missing in the file db_airbases.lua to create the portions to attack.\n"
					txtBug = txtBug .."DcUT Bug related to the targetlist_init.lua file in the target: : "..tostring(target.titleName).."\n"

					AddLog(txtBug)

					if mission_ini.debug then
						print(txtBug)
						print("DCE debug")  os.execute 'pause'
					end
				end

				if not target.x or target.x == nil then
					checkBug3(" Error_11: this base |"..tostring(target.db_airbaseName).."| linked to this objective  (targetlist_ini.lua)|"..tostring(target.titleName).."| was not found in the file (db_airbase.lua)")
				end
			end

			if not target.foundOobGround then
				local txt = " Error_12: this base |"..tostring(target.db_airbaseName).."| linked to this objective  (targetlist_ini.lua)|"..tostring(target.titleName).."| was not found in the file (db_airbase.lua) "..tostring(debugTxt)
				checkBug3(txt)
			end

			-- t_runway = t_runway + (os.clock() - t_ru)

		end


		if target.alive then															--target has an alive value (is a ground target)

			if target.elements then
				target = updateAlive(target)
			end

			local attribut
			if target.attributes then
				for attributN, attributName in pairs(target.attributes) do
					attributName = string.lower(attributName)

					if Attribut2Target[attributName] then
						attribut = Attribut2Target[attributName]
						break
					end
				end
				if not attribut then
					for attributN, attributName in pairs(target.attributes) do
						attributName = string.lower(attributName)

						for key , correspondanceName in pairs(Attribut2Target) do

							if string.match(correspondanceName, attributName) then
								attribut = correspondanceName
								break
							end
						end

					end
				end
			end
			if not attribut then
				attribut = "generic"
			end

			local killTargetLocal = campMod.RepairOption[DCS_ENI_Side[sideName]][attribut][2]

			if target.alive <= killTargetLocal and target.alive > 0 and attribut ~= "runway" then

				KillTarget(target.titleName, target.name)															--set target alive 0

				target.alive = 0

				--ne pas supprimer ce code, car c'est le nom des éléments qui est a supprimer dans oob_ground
				if target.elements then
					for element_n,element in pairs(target.elements) do
						KillTarget(element.name, target.titleName)
					end
				end
			end

			if target.elements then
				target = updateAlive(target)
			end

			if target.alive < 0 then													--if target alive is lower than 0 (due to rounding errors)
				target.alive = 0														--set target alive 0
			end
			if target.alive == 0 then													--target is destroyed
				target.ATO = false														--remove target from ATO
			end


			--calcul le nombre de cible encore intacte, pour stat DEBUG
			if target.inactive ~= true then													--target is active
				if 	target.task and target.task == "Strike" or target.task == "Anti-ship Strike" or target.task == "Runway Attack" then
					GroundTarget[sideName].total = GroundTarget[sideName].total + 1			--count the number of all ground targets for each side
					if target.alive > 0 then													--target is not destroyed
						GroundTarget[sideName].alive = GroundTarget[sideName].alive + 1		--count the number of all alive ground targets for each side
					end
				end
			end

			if target.inactive ~= true then													--target is active
				if 	target.zone then

					if not GroundZoneTarget[sideName][target.zone] then
						GroundZoneTarget[sideName][target.zone] = {
							total = 0,
							alive = 0,
						}
					end
					GroundZoneTarget[sideName][target.zone].total = GroundZoneTarget[sideName][target.zone].total + 1			--count the number of all ground targets for each side

					if target.alive > 0 then													--target is not destroyed
						GroundZoneTarget[sideName][target.zone].alive = GroundZoneTarget[sideName][target.zone].alive + 1		--count the number of all alive ground targets for each side
					end
				end
			end
		end
	end

	if GroundTarget[sideName].total > 0 then
		GroundTarget[sideName].percent = math.ceil(100 / GroundTarget[sideName].total * GroundTarget[sideName].alive)	--calculate percentage of alive ground targets per side
		checkBug2("DC_UT GroundTarget "..sideName.." percent "..GroundTarget[sideName].percent)
	end

	for sideString, zones in pairs(GroundZoneTarget) do
		for zoneName, zone in pairs(zones) do
			if zone.total > 0 then
				zone.percent = math.ceil(100 / zone.total * zone.alive)	--calculate percentage of alive ground targets per side
				checkBug2("DC_UT GroundZoneTarget "..sideString.." zoneName: "..zoneName.." percent "..zone.percent)
			end
		end
	end
end

--********************************************************************************************************
--Update targetList avec le fichier LL_Positions.lua
--adds GPS lat positions with the LL_Positions file, if it exists
--********************************************************************************************************

-- LL_KnownPositionsFileExit = false
-- local posFile = "Init/LL_Positions.lua"
-- local testPath = io.open(posFile, "r")
-- if  testPath ~= nil then
-- 	LL_KnownPositionsFileExit = true
-- 	io.close(testPath)
-- 	dofile(posFile) --LL_KnownPositions = {}
-- end


LL_Positions = nil
LL_PositionsFileExit = false
local posFile = "Active/LL_Positions.lua"
local testPath = io.open(posFile, "r")
if testPath ~= nil then
	LL_PositionsFileExit = true
	io.close(testPath)
	dofile(posFile) --LL_KnownPositions = {}
end


if LL_PositionsFileExit and LL_Positions then
	for campName, targets in pairs(targetlist) do
		for targetName, target in pairs(targets) do
			local foundTarget = false
			if target.x and target.x ~= 0 then
				local xKey = math.abs(math.floor(target.x))
				if LL_Positions[xKey]  then
					local testX = math.floor(target.x)
					local testY = math.floor(target.y)
					for n, llPos in pairs(LL_Positions[xKey] ) do
						if testX == llPos.x and testY == llPos.y then
							target.lat = llPos.lat
							target.lon = llPos.lon
							target.elevation = llPos.elevation
							target.elevMax = llPos.elevMax								--relief max dans 3 km (m), absent sur les anciennes entrees
							foundTarget = true
							break
						end
					end
				end

				if not foundTarget then
					local distMin = 9999999
					local pointNearest = {}
					for nPos, llPositions in pairs(LL_Positions ) do
						for n, llPos in pairs(llPositions ) do
							local dist = GetDistance(llPos, target)
							if dist < distMin then
								distMin = dist
								pointNearest = llPos
							end
						end
					end
					if distMin ~= 9999999 then
						local azimut = GetHeadingDegre(pointNearest, target)
						target.lat, target.lon = NewPosLatLon(pointNearest.lat, pointNearest.lon, distMin, azimut)
					end
				end

				if target.elements then
					for i, element in pairs(target.elements) do
						if element.x and element.x ~= 0 then

							local xKeyEl = math.abs(math.floor(element.x))
							if LL_Positions[xKeyEl]  then
								local testX = math.floor(element.x)
								local testY = math.floor(element.y)
								for n, llPos in pairs(LL_Positions[xKeyEl] ) do
									if testX == llPos.x and testY == llPos.y then
										element.lat = llPos.lat
										element.lon = llPos.lon
										element.elevation = llPos.elevation
										element.elevMax = llPos.elevMax
										break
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


--********************************************************************************************************
--creates a table of all targets' xy positions so that DCS can transform them into lat/lon GPS positions
--********************************************************************************************************


local targetPosTemp = {}
local nbPosIncompletes = 0		--entrees LL_Positions presentes mais sans lat/lon/elevation, redemandees une fois

-- une position est "connue" si LL_Positions a une entree de memes x,y qui porte lat, lon ET elevation
-- (elevMax n'est plus exige : DCE_RadioF10.lua ne le renvoie pas, et le relief vient de la grille DATA via UTIL_Relief.lua ;
--  une entree incomplete garde ce qu'elle a, on la redemande simplement)
-- rend : connue (true/false), incomplete (true si une entree de memes x,y existe mais lui manque lat, lon ou elevation)
local function PosKnown(fx, fy)
	if not LL_Positions then return false, false end
	local liste = LL_Positions[math.abs(fx)]
	if not liste then return false, false end
	local incomplete = false
	for n, p in pairs(liste) do
		if p.x == fx and p.y == fy then
			if p.lat and p.lon and p.elevation then return true, false end
			incomplete = true
		end
	end
	return false, incomplete
end

-- ajoute (x,y) a la liste a demander a DCS, sauf si deja connu (lat, lon, elevation) ou deja dans la liste
local function AddPosIfUnknown(x, y)
	if not x or not y then return end
	local fx = math.floor(x)
	local fy = math.floor(y)
	local connue, incomplete = PosKnown(fx, fy)
	if connue then return end

	local xKey = math.abs(fx)
	local liste = targetPosTemp[xKey]
	if not liste then
		liste = {}
		targetPosTemp[xKey] = liste
	else
		for n, pos in pairs(liste) do
			if pos.x == fx and pos.y == fy then return end
		end
	end
	table.insert(liste, {x = fx, y = fy})
	if incomplete then nbPosIncompletes = nbPosIncompletes + 1 end
end

-- 1) groupes et unites de oob_ground
for sideName, countries in pairs(oob_ground) do
	for countryN, country in pairs(countries) do
		if type(country) == "table" then
			for typeName, typeTable in pairs(country) do
				if (typeName == "vehicle" or typeName == "ship" or typeName == "static") and typeTable.group then
					for groupN, group in pairs(typeTable.group) do
						AddPosIfUnknown(group.x, group.y)
						if group.units then
							for unitN, unit in pairs(group.units) do
								AddPosIfUnknown(unit.x, unit.y)
							end
						end
					end
				end
			end
		end
	end
end

-- 2) targets et elements de targetlist
if targetlist then
	for campName, targets in pairs(targetlist) do
		for targetName, target in pairs(targets) do
			if target.x and target.y then
				AddPosIfUnknown(target.x, target.y)

				if target.elements then
					for i, element in pairs(target.elements) do
						if element.x and element.x ~= 0 and element.y and element.y ~= 0 then
							AddPosIfUnknown(element.x, element.y)
						end
					end
				end
			end
		end
	end
end

-- 3) templates (groupes et unites)
tabTemplates = tabFileTemplate()

if tabTemplates ~= nil then
	for i = 1 , #tabTemplates do
		dofile("Templates/"..tabTemplates[i])

		for sideName, sideTable in pairs(staticTemplate.coalition) do
			for labelCountry, countries in pairs(sideTable) do
				if type(countries) == "table" then
					for countryN, country in pairs(countries) do
						for typeName, typeTable in pairs(country) do
							if (typeName == "vehicle" or typeName == "ship" or typeName == "static") and typeTable.group then
								for groupN, group in pairs(typeTable.group) do
									AddPosIfUnknown(group.x, group.y)
									if group.units then
										for unitN, unit in pairs(group.units) do
											AddPosIfUnknown(unit.x, unit.y)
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

-- 4) aerodromes
for baseName, base in pairs(db_airbases) do
	if base.x and base.y and base.x < 999999999 and base.x > -999999999 and base.y < 999999999 and base.y > -999999999 then
		AddPosIfUnknown(base.x, base.y)
	end
end

-- 5) zones de la mission
if mission and mission.triggers and mission.triggers.zones then
	for zoneN, zone in pairs(mission.triggers.zones) do
		AddPosIfUnknown(zone.x, zone.y)
	end
end

-- 6) centres des zones de camp_zones
for name, zone in pairs(CampZones or {}) do
	AddPosIfUnknown(zone.x, zone.y)
end

do
	local nbTotal = 0
	for k, liste in pairs(targetPosTemp) do nbTotal = nbTotal + #liste end
	local txtUT = "DC_UT targetPos : "..nbTotal.." position(s) demandee(s) a DCS (lat, lon, elevation), dont "..nbPosIncompletes.." entree(s) LL_Positions incomplete(s) (sans lat, lon ou elevation)"
	if nbPosIncompletes > 0 then AddLog(txtUT) elseif Debug.debug then print(txtUT) end
end

camp.targetPos = targetPosTemp


--*********************************************************************************
--ajoute/enleve des zone de destructions pour correspondre a certaines cibles de targetlist
--DC_UpdateScen
--*********************************************************************************

-- supprime les arbres detruit
for oob_scenN, scen in pairs(oob_scen) do
	if scen.sceneryTypeName and string.find(scen.sceneryTypeName, "FOREST")  then
		oob_scen[oob_scenN] = nil
	end
	-- ["event"] = "S_EVENT_HIT",
	if scen.event and scen.event ==  "S_EVENT_HIT" then
		-- print("DC_UpdateScen_A1 (-) delete S_EVENT_HIT scen "..tostring(scen.sceneryTypeName)..tostring(scen.scenaryName))
		oob_scen[oob_scenN] = nil
	end
end

-- 1. Récupérer tous les impacts avec leur rayon
local impacts = {}
for name, scen in pairs(oob_scen) do
    if scen.event == "BOMB_IMPACT" then
        local radius = 12
        if scen.explosiveMass then
            local k = 8
            radius = math.floor(k * (scen.explosiveMass)^(1/3))
        end
        table.insert(impacts, {
            name = name,
            x = scen.x,
            y = scen.y ,
            radius = radius,
            isFused = string.find(name, "BOMB_FUSED") and true or false
        })
    end
end

-- 2. Trier par rayon décroissant
table.sort(impacts, function(a, b) return a.radius > b.radius end)

-- 3. Marquer les petits impacts à supprimer s'ils sont dans un plus grand
local toRemove = {}
for i = 1, #impacts do
    local A = impacts[i]
    for j = 1, #impacts do
        local B = impacts[j]
        if i ~= j and B.radius < A.radius and not toRemove[B.name] then
            local dist = GetDistance({x=A.x, y=A.y}, {x=B.x, y=B.y})
            if dist <= A.radius then
                toRemove[B.name] = true
            end
        end
    end
end

-- 4. Suppression effective
for name, _ in pairs(toRemove) do
    -- print("DC_UpdateScen_A2 (-) delete from BOMB_FUSED name "..name)
    oob_scen[name] = nil
end



for targetSide, targets in pairs(targetlist) do
	for targetN, target in pairs(targets) do
		if target.elements then
			for elementN, element in pairs(target.elements) do

				if element.class and element.class == "MapObject" and element.dead and not oob_scen[element.name] then

					-- print("DC_UpdateScen_B4a (+) add MapObject scen "..tostring(element.name))

					oob_scen[element.name] = {
						x = element.x,
						y = element.y,
						lifePourcent = 0,
						scenaryName = element.name,
						sceneryTypeName = element.name,
						event = "FROM_targetlist_MapObject",
					}


					for oob_scenN, scen in pairs(oob_scen) do
						if scen.x and scen.y then
							local dist = GetDistance({x=element.x, y=element.y}, {x=scen.x, y=scen.y})
							if dist < 50 then

								-- print("DC_UpdateScen_B5 (-) delete PROXY scen "..tostring(scen.sceneryTypeName))

								oob_scen[oob_scenN] = nil									--remove target from oob_scen table if it is close to a target that is not dead
							end
						end
					end

				end
			end
		end
	end
end



if Debug.debug then

	-- AddLog(string.format(
	-- 	"PERF UpdateTargetList: total=%.2fs | strike=%.2fs | additional=%.2fs |  template=%.2fs | oob=%.2fs | elements=%.2fs | elementsA=%.2fs  | elementsB=%.2fs | threats=%.2fs | units=%.2fs |runway=%.2fs | alive=%.2fs| t_checkXY_a=%.2fs | t_checkXY_b=%.2fs",
	-- 	os.clock() - t0,
	-- 	t_strike,
	-- 	t_additional,
	-- 	t_template,
	-- 	t_oob,
	-- 	t_elements,
	-- 	t_elementsA,
	-- 	t_elementsB,
	-- 	t_threats,
	-- 	t_units,
	-- 	t_runway,
	-- 	t_alive,
	-- 	t_checkXY_a,
	-- 	t_checkXY_b
	-- ))
end
