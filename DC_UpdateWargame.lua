--Synchronise les formations gérées par le wargame (DCE_Manager) depuis targetlist vers oob_ground.
--Initiated by MAIN_NextMission.lua, AVANT le premier DC_UpdateTargetlist.lua du cycle
--(pour que oobGroupIndex retrouve les groupes fraichement créés/déplacés dès CE cycle).
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["DC_UpdateWargame.lua"] = "1.2.1"
-------------------------------------------------------------------------------------------------------
-- ScriptsMod ne décide jamais rien pour une formation wargame (position, force, vie/mort...) :
-- ce fichier ne fait QUE réconcilier oob_ground avec ce que targetlist contient déjà.
-- Ne touche JAMAIS un groupe qui n'a pas wargameFormationId.
--
-- Corrélation element <-> unité de template : par NOM EXACT (element.templateUnitName), fourni par
-- DCE_Manager. Un template peut contenir plusieurs country/category/group : chaque groupe-template
-- engendre un groupe oob_ground distinct, nommé target.name (1er groupe rencontré en parcourant le
-- template) puis target.name.."#"..n (suivants). Cf mémoire "DCE wargame sync" pour l'historique.
--
-- Section 3 : lit Active/wargame_logistics.lua (écrit par DCE_Manager) et construit le global
-- WG_ConvoysData, consommé par MAIN_NextMission.lua pour injecter campL.wargame_convoys.
-- DCE_InGame lit campL et spawne dynamiquement les convois 5s après le démarrage de la mission.
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START DC_UpdateWargame.lua "..versionDCE["DC_UpdateWargame.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

--log a la fois visible en console (pour debug immediat) ET conserve dans BugList (comme le reste du code)
local function dcuwLog(msg)
	print(msg)
	AddLog(msg)
end

--ordre fixe et arbitraire (mais déterministe) de parcours des catégories d'un country du template
--sert uniquement à numéroter les groupes de façon stable d'un cycle à l'autre, PAS à la corrélation des unités
local WARGAME_CATEGORY_ORDER = {"static", "vehicle", "ship"}

--cache des templates déjà chargés/analysés dans ce cycle (plusieurs formations peuvent partager un template)
local templateDataCache = {}

--aplatit le template dans un ordre déterministe : country[1..N] -> category fixe -> group[1..M]
--retourne une liste ordonnée de {country=, category=, group=}
local function flattenTemplateGroups(loadedTemplate, targetside)
	local flat = {}

	if not loadedTemplate.coalition or not loadedTemplate.coalition[targetside] then
		return flat
	end

	local countries = loadedTemplate.coalition[targetside].country
	if not countries then return flat end

	--les index de country[] dans un template ne sont PAS contigus à partir de 1 : ils reprennent la
	--numérotation d'origine de la liste de countries de la mission de base (seuls les countries
	--réellement présents dans le template ont une entrée). #countries / for=1,#countries est donc FAUX
	--ici (peut renvoyer 0 si country[1] n'existe pas) -> on trie les clés numériquement à la place,
	--pour garder malgré tout un ordre de parcours déterministe d'un chargement à l'autre.
	local countryKeys = {}
	for countryN, _ in pairs(countries) do
		table.insert(countryKeys, countryN)
	end
	table.sort(countryKeys)

	for _, countryN in ipairs(countryKeys) do
		local country = countries[countryN]
		for _, category in ipairs(WARGAME_CATEGORY_ORDER) do
			if country[category] and country[category].group then
				local groups = country[category].group
				for groupN = 1, #groups do
					table.insert(flat, {
						country = country,
						category = category,
						group = groups[groupN],
					})
				end
			end
		end
	end

	return flat
end

--tente de charger un fichier .stm depuis Templates/wargame_<side>/, sans logguer d'erreur
--(les échecs "attendus" - ex: tentative sur le mauvais côté - sont gérés par l'appelant)
local function tryLoadTemplateFile(side, fileName)
	local path = "Init/Wargame/Templates_"..side.."/"..tostring(fileName)
	local ok, err = pcall(dofile, path)

	if not ok or not staticTemplate then
		return nil
	end

	local loaded = staticTemplate
	staticTemplate = nil					--evite qu'un dofile suivant (hors wargame) ne retrouve une valeur perimee par erreur
	return loaded
end

--charge (ou récupère du cache) un template wargame pour une formation donnée : essaie d'abord le
--côté attendu (celui de la formation dans targetlist), puis l'autre côté en repli SILENCIEUX.
--Ce repli est actuellement nécessaire pendant la transition côté DCE_Manager sur la convention de
--rangement des formations wargame dans targetlist (cf mémoire "DCE wargame sync... targetside
--mapping") : une même campagne peut temporairement contenir des formations rangées selon l'ancienne
--ET la nouvelle convention. Ne logue une ERREUR que si les DEUX côtés échouent.
--Retourne templateData (flatGroups + unitIndex) ET le côté réellement résolu (peut différer de expectedSide).
local function getWargameTemplateData(expectedSide, fileName)
	local otherSide = (expectedSide == "red") and "blue" or "red"

	for _, side in ipairs({expectedSide, otherSide}) do
		local cacheKey = side.."|"..tostring(fileName)

		if templateDataCache[cacheKey] == nil then
			local loaded = tryLoadTemplateFile(side, fileName)

			if not loaded then
				templateDataCache[cacheKey] = false
			else
				local flatGroups = flattenTemplateGroups(loaded, side)

				if #flatGroups == 0 then
					templateDataCache[cacheKey] = false		--fichier trouvé mais rien d'exploitable pour ce côté (coalition[side] vide)
				else
					local unitIndex = {}
					for ordinal, entry in ipairs(flatGroups) do
						for _, unit in ipairs(entry.group.units) do
							if unitIndex[unit.name] then
								dcuwLog("DcUW ATTENTION: nom d'unite en double dans le template |Templates/wargame_"..side.."/"..tostring(fileName).."| : |"..tostring(unit.name).."| (occurrences suivantes ignorées)")
							else
								unitIndex[unit.name] = {
									ordinal = ordinal,
									unit = unit,
									group = entry.group,
									country = entry.country,
									category = entry.category,
								}
							end
						end
					end

					templateDataCache[cacheKey] = { flatGroups = flatGroups, unitIndex = unitIndex }
				end
			end
		end

		if templateDataCache[cacheKey] then
			return templateDataCache[cacheKey], side
		end
	end

	--échec sur les deux côtés: là, c'est une vraie erreur
	dcuwLog("DcUW ERREUR: impossible de charger le template wargame |"..tostring(fileName).."|  (essayé sous Templates/wargame_"..expectedSide.."/ et Templates/wargame_"..otherSide.."/)")
	return nil, nil
end

--indexe tous les (sous-)groupes wargame déjà présents dans oob_ground,
--par wargameFormationId puis par wargameGroupOrdinal (lecture seule, utilisé pour l'upsert)
local function indexExistingWargameGroups()
	local index = {}
	for sideName, countries in pairs(oob_ground) do
		for countryN, country in pairs(countries) do
			for category, classG in pairs(country) do
				if (category == "vehicle" or category == "static" or category == "ship") and type(classG) == "table" and classG.group then
					for _, group in pairs(classG.group) do
						if group.wargameFormationId then
							index[group.wargameFormationId] = index[group.wargameFormationId] or {}
							index[group.wargameFormationId][group.wargameGroupOrdinal or 1] = group
						end
					end
				end
			end
		end
	end
	return index
end

--retrouve ou crée le country cible dans oob_ground[targetside], calqué sur le country déclaré dans le template
local countryIndexCache = {}
local function getOrCreateCountryGroupList(targetside, templateCountry, category)
	if not countryIndexCache[targetside] then
		countryIndexCache[targetside] = {}
		for countryN, country in pairs(oob_ground[targetside]) do
			if country.name then
				countryIndexCache[targetside][country.name] = countryN
			end
		end
	end

	local countryIndex = countryIndexCache[targetside]
	local countryN = countryIndex[templateCountry.name]

	if not countryN then
		local maxCountryN = 0
		for n, _ in pairs(oob_ground[targetside]) do
			if n > maxCountryN then maxCountryN = n end
		end
		countryN = maxCountryN + 1

		oob_ground[targetside][countryN] = {
			["id"] = templateCountry.id,
			["name"] = templateCountry.name,
			[category] = {
				["group"] = {},
			}
		}
		countryIndex[templateCountry.name] = countryN
	end

	if not oob_ground[targetside][countryN][category] then
		oob_ground[targetside][countryN][category] = {
			["group"] = {},
		}
	end

	return oob_ground[targetside][countryN][category].group
end

--reconstruit entièrement les units d'un groupe oob_ground depuis un paquet d'elements
--(ceux dont le templateUnitName pointe vers CE groupe de template précis)
--corrélation par NOM EXACT (element.templateUnitName -> unitIndex), plus d'index/ordre
local function rebuildUnitsFromBucket(group, elements, unitIndex)
	group.units = {}

	for _, element in ipairs(elements) do
		local entry = unitIndex[element.templateUnitName]
		local templateUnit = entry and entry.unit

		if templateUnit then
			local newUnit = DeepCopy(templateUnit)

			newUnit.dead = nil							--defensif : DeepCopy part du template, qui ne porte normalement pas ces champs
			newUnit.CheckDay = nil

			newUnit.name = element.name
			newUnit.x = element.x
			newUnit.y = element.y
			if element.heading then						--sinon on garde le heading du template (repli)
				newUnit.heading = element.heading
			end

			if UnitByName[newUnit.name] then
				newUnit.unitId = UnitByName[newUnit.name]			--meme nom => meme unite d'un cycle a l'autre, on garde son id
			else
				newUnit.unitId = GenerateIDUnit(newUnit.name, newUnit.type)
			end

			table.insert(group.units, newUnit)
		end
	end
end

--=====================================================================================================
-- 0) une formation ne doit exister qu'UNE fois dans targetlist
--    DCE_Manager renomme ses formations a chaque generation (RED_094_MECH -> _G2 -> _G3...). Si un
--    ancien nom revient dans l'Active (par exemple reinjecte depuis Init/targetlist_init.lua), deux
--    cibles portent alors le meme wargameFormationId : l'upsert ci-dessous tournerait deux fois sur
--    le meme groupe oob_ground et la position finale dependrait de l'ordre de parcours de pairs().
--    On ne garde donc que la generation la plus recente, et on retire les autres de targetlist.
--=====================================================================================================

--numero de generation d'un nom de formation : suffixe _G<n>, un nom sans suffixe valant 1
local function wargameGeneration(name)
	local n = string.match(tostring(name), "_G(%d+)$")
	return tonumber(n) or 1
end

for sideName, targets in pairs(targetlist) do
	if type(targets) == "table" then

		--generation la plus haute trouvee pour chaque formationId
		local bestKey = {}				--formationId -> cle (dans targets) de la cible gardee
		local bestGen = {}				--formationId -> generation de cette cible

		for target_key, target in pairs(targets) do
			if type(target) == "table" and target.wargameFormation and target.wargameFormationId then
				local gen = wargameGeneration(target.name or target_key)

				if not bestGen[target.wargameFormationId] or gen > bestGen[target.wargameFormationId] then
					bestKey[target.wargameFormationId] = target_key
					bestGen[target.wargameFormationId] = gen
				end
			end
		end

		--tout ce qui n'est pas la generation gardee est retire : une cle texte est mise a nil, une
		--cle numerique est retiree en ordre decroissant pour ne pas decaler les cles suivantes
		local numericToRemove = {}

		for target_key, target in pairs(targets) do
			if type(target) == "table" and target.wargameFormation and target.wargameFormationId
				and bestKey[target.wargameFormationId] ~= target_key then

				local keptKey = bestKey[target.wargameFormationId]
				local keptName = (targets[keptKey] and targets[keptKey].name) or keptKey

				dcuwLog("DcUW doublon de formation: |"..tostring(target.name or target_key).."| (formationId "
					..tostring(target.wargameFormationId)..") retire de targetlist, generation |"..tostring(keptName).."| gardee")

				if type(target_key) == "number" then
					table.insert(numericToRemove, target_key)
				else
					targets[target_key] = nil
				end
			end
		end

		table.sort(numericToRemove, function(a, b) return a > b end)
		for _, idx in ipairs(numericToRemove) do
			table.remove(targets, idx)
		end
	end
end

--=====================================================================================================
-- 1) upsert: crée ou met à jour chaque (sous-)groupe de chaque formation wargame présente dans targetlist
--=====================================================================================================

local existingWargameGroups = indexExistingWargameGroups()
local wargameFormationSeen = {}				--[formationId][groupOrdinal] = true si toujours produit ce cycle

local dbgFormationsFound = 0					--nb de targets avec wargameFormation==true rencontrés dans targetlist
local dbgGroupsUpserted = 0					--nb de (sous-)groupes oob_ground créés ou mis à jour
local dbgGroupsRemoved = 0					--nb de (sous-)groupes oob_ground retirés

for sideName, targets in pairs(targetlist) do
	for target_key, target in pairs(targets) do
		if target.wargameFormation and target.wargameFormationId then

			dbgFormationsFound = dbgFormationsFound + 1

			--a ce point du cycle, targetlist n'a pas encore été passé par TargetlistToNum()
			--(1er appel de DC_UpdateTargetlist.lua, APRES ce fichier) : target.name/titleName
			--peuvent donc ne pas encore exister, seule la clé du dictionnaire est fiable
			if not target.name then target.name = target_key end
			if not target.titleName then target.titleName = target_key end

			--côté attendu, d'après la convention actuelle de rangement dans targetlist (cf mémoire
			--"DCE wargame sync... targetside mapping"). getWargameTemplateData essaiera aussi
			--l'autre côté en repli silencieux si besoin, et renverra le côté réellement résolu.
			local expectedSide = sideName

			local templateData, targetside = getWargameTemplateData(expectedSide, target.wargameTemplate)

			if not templateData then
				--erreur déjà loguée par getWargameTemplateData (échec sur les deux côtés)

			else
				--regroupe les elements du target par groupe-template d'origine (via templateUnitName)
				local buckets = {}				--ordinal -> liste d'elements

				if target.elements then
					for _, element in pairs(target.elements) do
						local key = element.templateUnitName

						if not key then
							dcuwLog("DcUW ERREUR: element |"..tostring(element.name).."| (formation |"..tostring(target.name).."|) n'a pas de templateUnitName, element ignoré")
						else
							local entry = templateData.unitIndex[key]
							if not entry then
								dcuwLog("DcUW ERREUR: templateUnitName |"..tostring(key).."| (element |"..tostring(element.name).."|, formation |"..tostring(target.name).."|) introuvable dans le template |"..tostring(target.wargameTemplate).."|")
							else
								buckets[entry.ordinal] = buckets[entry.ordinal] or {}
								table.insert(buckets[entry.ordinal], element)
							end
						end
					end
				end

				local mainGroupFound = false

				for groupOrdinal, templateEntry in ipairs(templateData.flatGroups) do
					local bucketElements = buckets[groupOrdinal]

					if bucketElements and #bucketElements > 0 then

						local templateGroup = templateEntry.group
						local templateCountry = templateEntry.country
						local category = templateEntry.category

						local oobGroupName = target.name
						if groupOrdinal > 1 then
							oobGroupName = target.name.."#"..groupOrdinal
						end

						local group = existingWargameGroups[target.wargameFormationId]
							and existingWargameGroups[target.wargameFormationId][groupOrdinal]

						if not group then
							--nouveau (sous-)groupe: on clone la structure du groupe du template (route, heading, task...)
							group = DeepCopy(templateGroup)
							group.groupId = GenerateIDGroup(oobGroupName)
							group.taskSelected = true								--convention reprise de Action.TemplateActive

							local groupList = getOrCreateCountryGroupList(targetside, templateCountry, category)
							table.insert(groupList, group)

							existingWargameGroups[target.wargameFormationId] = existingWargameGroups[target.wargameFormationId] or {}
							existingWargameGroups[target.wargameFormationId][groupOrdinal] = group
						end

						group.name = oobGroupName
						group.wargameFormationId = target.wargameFormationId
						group.wargameGroupOrdinal = groupOrdinal
						group.wargameTemplateGroupName = templateGroup.name		--traçabilité/debug: nom du groupe d'origine dans le .stm

						--un groupe reutilise d'un cycle a l'autre ne doit pas rester marque mort par une
						--ancienne destruction : pour une formation wargame, c'est DCE_Manager qui decide
						--de la vie et de la mort, par la presence ou l'absence de la formation dans targetlist
						group.dead = nil
						group.CheckDay = nil
						group.hidden = templateGroup.hidden		--la destruction (UTIL_Functions) pose aussi hidden = true : on revient a la valeur d'origine du template

						--position du groupe = position du 1er element du paquet
						local firstElement = bucketElements[1]
						group.x = firstElement.x
						group.y = firstElement.y

						if group.route and group.route.points and group.route.points[1] then
							group.route.points[1].x = group.x
							group.route.points[1].y = group.y
						end

						--heading du groupe = heading du 1er element du paquet (meme convention que x/y ci-dessus).
						--Uniquement si le groupe porte deja un heading de groupe (cas des groupes "static", qui
						--n'ont qu'une unite) : les groupes "vehicle" n'en ont pas dans le template, on ne
						--rajoute pas artificiellement un champ que DCS n'attend pas sur ces groupes-la.
						if group.heading and firstElement.heading then
							group.heading = firstElement.heading
						end

						rebuildUnitsFromBucket(group, bucketElements, templateData.unitIndex)

						dbgGroupsUpserted = dbgGroupsUpserted + 1

						wargameFormationSeen[target.wargameFormationId] = wargameFormationSeen[target.wargameFormationId] or {}
						wargameFormationSeen[target.wargameFormationId][groupOrdinal] = true

						if groupOrdinal == 1 then
							mainGroupFound = true
						end
					end
				end

				if mainGroupFound then
					target.foundOobGround = true		--le groupe #1 (nommé target.name) porte le lien principal utilisé par oobGroupIndex[target.name]
				else
					dcuwLog("DcUW ERREUR: formation |"..tostring(target.name).."| n'a produit aucun groupe principal (aucun element corrélé au 1er groupe du template ?)")
				end
			end
		end
	end
end

--=====================================================================================================
-- 2) retire d'oob_ground les (sous-)groupes qui ne sont plus produits ce cycle
--    (formation supprimée, ou groupe-template devenu vide côté targetlist)
--=====================================================================================================

for sideName, countries in pairs(oob_ground) do
	for countryN, country in pairs(countries) do
		for category, classG in pairs(country) do
			if (category == "vehicle" or category == "static" or category == "ship") and type(classG) == "table" and classG.group then
				for groupN = #classG.group, 1, -1 do
					local group = classG.group[groupN]
					if group.wargameFormationId then
						local seenGroups = wargameFormationSeen[group.wargameFormationId]
						local stillPresent = seenGroups and seenGroups[group.wargameGroupOrdinal or 1]

						if not stillPresent then
							if Debug.debug then
								print("DcUW retrait sous-groupe wargame disparu, formationId "..tostring(group.wargameFormationId).." ordinal "..tostring(group.wargameGroupOrdinal).." nom "..tostring(group.name))
							end
							table.remove(classG.group, groupN)
							dbgGroupsRemoved = dbgGroupsRemoved + 1
						end
					end
				end
			end
		end
	end
end

if Debug.debug then
	print("DcUW synthese: "..dbgFormationsFound..' formation(s) wargame trouvee(s) dans targetlist, '..dbgGroupsUpserted..' (sous-)groupe(s) cree(s)/mis a jour, '..dbgGroupsRemoved..' groupe(s) retire(s)')
end

--=====================================================================================================
-- 3) construit WG_ConvoysData depuis Active/wargame_logistics.lua (écrit par DCE_Manager)
--    Ce global est consommé par MAIN_NextMission.lua -> campL.wargame_convoys -> DCE_InGame
--=====================================================================================================

WG_ConvoysData = nil		--reset explicite : si la section sort tôt (fichier absent ou vide), le global reste nil

local wgLogisticsPath = "Active/wargame_logistics.lua"

if not FileExists(wgLogisticsPath) then
	if Debug.debug then
		print("DcUW wargame_logistics: fichier absent ("..wgLogisticsPath.."), WG_ConvoysData = nil")
	end
else
	--chargement sûr : sauvegarde/nil/restaure du global wargame_logistics
	--pattern repris de loadDataFile (FUNC_File.lua), qui est LOCAL et non accessible ici
	local wgPrev = wargame_logistics
	wargame_logistics = nil

	local ok, err = pcall(dofile, wgLogisticsPath)

	local wgLoaded = wargame_logistics
	wargame_logistics = wgPrev		--restaure systématiquement (même en cas d'erreur)

	if not ok then
		dcuwLog("DcUW ERREUR: échec lecture "..wgLogisticsPath.." : "..tostring(err))
	elseif not wgLoaded or type(wgLoaded) ~= "table" then
		dcuwLog("DcUW ERREUR: "..wgLogisticsPath.." ne définit pas la table wargame_logistics")
	elseif not wgLoaded.convoys or type(wgLoaded.convoys) ~= "table" then
		if Debug.debug then
			print("DcUW wargame_logistics: pas de table convoys, WG_ConvoysData = nil")
		end
	else
		--indexe les supplyPoints par nom pour récupérer le polygone associé à chaque convoi
		local supplyPointByName = {}
		if type(wgLoaded.supplyPoints) == "table" then
			for _, sp in ipairs(wgLoaded.supplyPoints) do
				if sp.name then
					supplyPointByName[sp.name] = sp
				end
			end
		end

		local convoys = wgLoaded.convoys
		local builtCount = 0
		local skippedCount = 0
		local result = {}

		for i = 1, #convoys do
			local c = convoys[i]

			--validation minimale : liste vehicles non vide
			local hasVehicles = (type(c.vehicles) == "table" and #c.vehicles > 0)

			if not hasVehicles then
				dcuwLog("DcUW wargame_logistics convoi["..i.."]: vehicles vide ou absent, convoi ignoré (slot="..tostring(c.slot)..")")
				skippedCount = skippedCount + 1
			else
				--polygone : récupéré depuis le supply point cible (si disponible)
				local polygon = nil
				local sp = supplyPointByName[c.supplyPoint]
				if sp and type(sp.polygon) == "table" then
					polygon = DeepCopy(sp.polygon)
				end

				local entry = {
					name        = c.name,
					slot        = c.slot,
					side        = c.side,
					country     = c.country,
					countryId   = c.countryId,
					priority    = c.priority,
					attributes  = c.attributes and DeepCopy(c.attributes) or nil,
					vehicles    = DeepCopy(c.vehicles),
					from        = c.from and DeepCopy(c.from) or nil,
					fromZone    = c.fromZone,
					to          = c.to and DeepCopy(c.to) or nil,
					toZone      = c.toZone,
					supplyPoint = c.supplyPoint,
					destination = c.destination and DeepCopy(c.destination) or nil,
					route       = c.route and DeepCopy(c.route) or nil,
					polygon     = polygon,
				}

				table.insert(result, entry)
				builtCount = builtCount + 1
			end
		end

		if builtCount > 0 then
			WG_ConvoysData = result
		end
		--si builtCount == 0 (tous skippes), WG_ConvoysData reste nil : campL.wargame_convoys sera absent

		if Debug.debug then
			print("DcUW wargame_logistics: "..builtCount.." convoi(s) injecte(s) dans WG_ConvoysData, "..skippedCount.." ignore(s)")
		end
		
	end
end
