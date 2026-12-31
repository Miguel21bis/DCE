--ATO_Gen_30_Sorties.lua
--Sous-module de ATO_Gen_Main.lua : construction des drafts de sortie (getMultiPlane, getMultiPlaneTask, buildDraftSorties, processEligibleLoadout)
--Charge par ATO_Gen_Main.lua (Include) a la place ou se trouvait le bloc. Texte deplace tel quel ; la ligne 'local bias' vient de ATO_Gen_Main.lua (utilisee seulement ici).
--seul changement de code : processEligibleLoadout est devenue globale (etait 'local', mais Main l'appelle). buildDraftSorties et pendingPackages restent locales a ce fichier.
--Utilise les globales de Main : multiPlaneSet, draftSorties, baseFARP, priorityMaxValue, targetAssignedFirepower, status_counter_sorties ; et celles de ATO_Gen_20_Eligibility.lua.
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_Gen_30_Sorties.lua"] = "1.21.142"
--1.21.140 : MP, un seul draft par (squad, loadout, variante) avec TOUT le nombre demande par le joueur (avant : boucle par paquets de 4 -> 6 demandes = 6 + 2 avions),
--           nombre force EXACTEMENT a la demande, sans limite de stock (MP_IGNORE_STOCK). Les drafts MP ne comptent plus dans targetAssignedFirepower
--           (le complement IA est calcule dans ATO_Gen_60_Package.lua, MP_COMPLEMENT). Chercher "MP_ONE_DRAFT" / "MP_IGNORE_STOCK".
if MP_IGNORE_STOCK == nil then MP_IGNORE_STOCK = true end

--CSAR : un pilote ejecte est une cible comme les autres (chercher "CSAR_PROXI" et "CSAR_SELECTED_UNIT_ONLY").
--  Avant : une seule escadrille par pilote (selectedUnitSAR, la plus proche), toutes les autres refusees (csar_not_selected_unit).
--  Si cette escadrille n'avait plus d'appareil (pris par une tache plus prioritaire), le pilote n'avait aucune mission.
--  Maintenant : toutes les escadrilles CSAR a portee font leur draft ; la plus proche est preferee par le score (CSAR_PROXI_KM).
--CSAR_SELECTED_UNIT_ONLY = true : retour a l'ancien comportement (exclusion des autres escadrilles).
--CSAR_PROXI_KM : score CSAR multiplie par CSAR_PROXI_KM / (CSAR_PROXI_KM + distance base-pilote en km)
--  (100 : 37 km -> x0.73, 107 km -> x0.48, 281 km -> x0.26). 0 = pas de preference de distance.
if CSAR_SELECTED_UNIT_ONLY == nil then CSAR_SELECTED_UNIT_ONLY = false end
if CSAR_PROXI_KM == nil then CSAR_PROXI_KM = 100 end

--HELI_REFUEL_AI = true : les helicos IA profitent aussi des escales. false : joueurs / clients seulement.
--ATTENTION : en jeu, l'IA ne fait que survoler LandRefuel tant que DCE_InGame ne la detruit / recree pas sur place.
if HELI_REFUEL_AI == nil then HELI_REFUEL_AI = true end

--Journal du ravitaillement helico : Campaigns\<campagne>\Debug\HeliRefuel.log
--Ecrase au 1er passage, complete aux passes suivantes. HELI_REFUEL_LOG = false pour couper.
if HELI_REFUEL_LOG == nil then HELI_REFUEL_LOG = true end

local heliRefuelSeen = {}	--une meme ligne n'est ecrite qu'une fois par passe

function HeliRefuelLog(msg)
	if not HELI_REFUEL_LOG or heliRefuelSeen[msg] then return end
	heliRefuelSeen[msg] = true

	local f = io.open("Debug/HeliRefuel.log", HeliRefuelLogStarted and "a" or "w")
	if f then
		HeliRefuelLogStarted = true
		f:write(msg.."\n")
		f:close()
	end
end

HeliRefuelLog("=== passe "..tostring(GeneratorPass).." | "..os.date("%H:%M:%S").." | portee jamais doublee | escales IA : "..tostring(HELI_REFUEL_AI).." ===")

local function km(distance)
	return math.floor((distance or 0) / 1000 + 0.5).." km"
end

--Anciennes traces MP supprimees : ATO_Gen_60_Package.lua appelle encore ces deux fonctions, elles sont vides.
function MpTrace() end
function MpTraceSupports() return "" end

--true si ce nom de cible est la cible MP choisie par le joueur pour ce camp
function MpIsTarget(sideName, targetName)
	return Multi ~= nil and Multi.Target ~= nil and Multi.Target[sideName] ~= nil and Multi.Target[sideName] == targetName
end

-------------------------------------------------------------------------------------------------------
--1.21.139 : MP, le nombre d'avions demande par le joueur (Multi.Group[k].NbPlane) etait compare a multiPlaneSet[..].NbPlane,
--           qui vaut 0 des l'initialisation (ATO_Gen_Main.lua) : le relevement ne se faisait jamais (UH-1H CSAR x3 -> 1, C-130J Transport x4 -> 2 ou 3).
--           Nouvelle fonction getMultiRequestedNb() ; chercher "MP_REQUESTED" pour retrouver les 2 endroits modifies.
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START ATO_Gen_30_Sorties.lua "..versionDCE["ATO_Gen_30_Sorties.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

local bias = 4 -- Pondération pour target.firepower : plus grand = plus proche de `min

--Retourne la config MP d'un side/type/task si elle existe
--Pourquoi: éviter les cascades de if et les accès nil dangereux
--Retourne la config MP d'un side/type/squad/task si elle existe
--Pourquoi: éviter les mélanges aléatoires entre plusieurs squads d'un même appareil
function getMultiPlaneTask(sideName, squadName, planeType, task)

	if not multiPlaneSet then
		return nil
	end

	if not multiPlaneSet[sideName] then
		return nil
	end

	if not multiPlaneSet[sideName][planeType] then
		return nil
	end

	if not multiPlaneSet[sideName][planeType][squadName] then
		return nil
	end

	if not multiPlaneSet[sideName][planeType][squadName][task] then
		return nil
	end

	return multiPlaneSet[sideName][planeType][squadName][task]
end

function getMultiPlane(sideName, squadName, planeType)

	if not multiPlaneSet then
		return nil
	end

	if not multiPlaneSet[sideName] then
		return nil
	end

	if not multiPlaneSet[sideName][planeType] then
		return nil
	end

	if not multiPlaneSet[sideName][planeType][squadName] then
		return nil
	end

	return multiPlaneSet[sideName][planeType][squadName]
end

--MP_REQUESTED : nombre d'avions demande par le joueur pour ce squad + ce type + cette tache.
--Pourquoi: multiPlaneSet[side][type][squad].NbPlane est initialise a 0 dans ATO_Gen_Main.lua et ne sert que de compteur
--(addSupportToDraft le decremente) ; ce n'est PAS le nombre demande. Le nombre demande est dans Multi.Group[k].NbPlane
--(precis : une ligne par groupe et par tache), ou a defaut dans InitNbPlane (somme de toutes les taches du squad).
--Retourne 0 si aucune demande MP ne correspond.
--SAR_FALLBACK : un groupe demande en CSAR et remplace par un SAR (group.sarFallback) compte comme une demande SAR.
function getMultiRequestedNb(sideName, squadName, planeType, task, mp_Data)

	local total = 0

	if Multi and Multi.Group then
		for kGroup, group in pairs(Multi.Group) do
			if type(group) == "table"
				and group.side == sideName
				and (group.squad or group.unitName) == squadName
				and (group.plane or group.PlaneType) == planeType
				and (group.task == task
					or (task == "SAR" and group.task == "CSAR" and group.sarFallback)) then

				total = total + (group.NbPlane or 0)
			end
		end
	end

	if total == 0 and mp_Data and mp_Data.InitNbPlane then
		total = mp_Data.InitNbPlane
	end

	return total
end

-------------------------------------------------------------------------------------------------------
--ESCALE DE RAVITAILLEMENT SUR FARP (helicopteres) + SAR_FALLBACK
-------------------------------------------------------------------------------------------------------
--Portee des helicos : la portee du loadout n'est jamais multipliee. Pour aller plus loin, l'helico se ravitaille
--sur un FARP (de preference) ou une base amie : waypoint LandRefuel ajoute par PlanRefuelStops.
--Un point humainOnly ne sert qu'aux joueurs / clients.

--SAR_FALLBACK : squads qui volent en SAR a la place du CSAR demande par un client. [side][squad] = true
--(rempli par ATO_Gen_Main.lua a chaque passe, lu par processEligibleLoadout et AnnounceMpExtras)
SarFallbackSquad = SarFallbackSquad or {}

--true si le draft est celui d'un humain : MP = vol demande par un client (overideMP_A), solo = squad du joueur.
--Un FARP humainOnly n'est utilisable que par un humain.
function FarpHumainDraft(draftContext, unit)
	if draftContext and draftContext.overideMP_A then return true end
	if Multi and Multi.NbGroup and Multi.NbGroup >= 1 then return false end
	return (unit and (unit.player or unit.client)) and true or false
end

--Points de ravitaillement du camp : liste 1 = FARP (prioritaires), liste 2 = bases amies (ni navire, ni base virtuelle)
local refuelPointsCache = {}

local function getRefuelPoints(sideName)

	if refuelPointsCache[sideName] then return refuelPointsCache[sideName] end

	local farps, bases = {}, {}

	for _, farp in pairs((baseFARP and baseFARP[sideName]) or {}) do
		if farp.x and farp.y and farp.inactive ~= true then
			farps[#farps + 1] = farp
		end
	end

	for baseName, base in pairs(db_airbases) do
		if base.side == sideName and base.x and base.y and base.inactive ~= true and not base.unitname and not base.BaseAirStart
			and base.type ~= "FARP" and not (type(baseName) == "string" and string.find(baseName, "FARP", 1, true)) then

			bases[#bases + 1] = {x = base.x, y = base.y, h = base.elevation or 0, name = baseName, humainOnly = base.humainOnly}
		end
	end

	refuelPointsCache[sideName] = {farps, bases}
	return refuelPointsCache[sideName]
end

--Test rapide avant le calcul de route : point d'escale a portee de la base (range * 2) et a portee de la cible (range).
--Retourne le point et sa distance a la cible, ou nil et toTarget.
function FindStopoverFARP(sideName, basePoint, target, toTarget, range, humain)

	if not (humain or HELI_REFUEL_AI) then return nil, toTarget end

	for _, list in ipairs(getRefuelPoints(sideName)) do
		local best, bestDist = nil, toTarget
		for _, point in ipairs(list) do
			local fromBase = GetDistance(basePoint, point)
			if (humain or not point.humainOnly) and fromBase > 1000 and fromBase <= range * 2 then
				local pointToTarget = GetDistance(point, target)
				if pointToTarget <= range and pointToTarget < bestDist then
					best, bestDist = point, pointToTarget
				end
			end
		end
		if best then return best, bestDist end
	end

	return nil, toTarget
end

--Ajoute a la route (trop longue) l'escale aller, et l'escale retour si besoin, sur le meme point.
--budget = autonomie entre deux pleins (range * 2). Chaque troncon doit tenir dans le budget.
--Retourne le point et le nombre d'escales (1 ou 2), ou nil + motif du refus (route inchangee).
--Une IA n'a droit qu'a une seule escale (aller) ; seul un humain peut aussi en avoir une au retour.
function PlanRefuelStops(sideName, route, budget, humain)

	local nbWp = #route
	if nbWp < 3 or not route.lenght then return nil, "route incomplete" end

	--l'escale aller se place apres Join, a defaut apres Departure, a defaut apres le depart
	local after = 1
	for n = 1, nbWp - 2 do
		if route[n].id == "Join" then
			after = n
			break
		elseif route[n].id == "Departure" then
			after = n
		end
	end

	local cumul = {[1] = 0}
	for n = 2, nbWp do
		cumul[n] = cumul[n - 1] + GetDistance(route[n - 1], route[n])
	end

	--l'escale retour ne peut etre placee qu'apres l'objectif
	local firstBack = after + 1
	for n = after + 1, nbWp - 1 do
		if route[n].id == "Target" or route[n].id == "Attack" then firstBack = n end
	end

	local nbPoints = 0
	for _, list in ipairs(getRefuelPoints(sideName)) do
		local best, bestTotal, bestBack = nil, math.huge, nil
		nbPoints = nbPoints + #list

		for _, point in ipairs(list) do
			local legA = cumul[after] + GetDistance(route[after], point)

			if (humain or not point.humainOnly) and legA <= budget and GetDistance(route[1], point) > 1000 then
				local toNext = GetDistance(point, route[after + 1])
				local rest = toNext + cumul[nbWp] - cumul[after + 1]		--escale -> atterrissage
				if rest <= budget then
					if legA + rest < bestTotal then
						best, bestTotal, bestBack = point, legA + rest, nil
					end
				elseif humain then
					for k = firstBack, nbWp - 1 do		--escale retour entre les points k et k + 1
						local legB = toNext + cumul[k] - cumul[after + 1] + GetDistance(route[k], point)
						local legC = GetDistance(point, route[k + 1]) + cumul[nbWp] - cumul[k + 1]
						if legB <= budget and legC <= budget and legA + legB + legC < bestTotal then
							best, bestTotal, bestBack = point, legA + legB + legC, k
						end
					end
				end
			end
		end

		if best then
			if bestBack then		--le retour d'abord : l'index "after" reste valable
				table.insert(route, bestBack + 1, {x = best.x, y = best.y, id = "LandRefuel", alt = best.h, humainOnly = best.humainOnly, debug = "refuel retour " .. tostring(best.name)})
			end
			table.insert(route, after + 1, {x = best.x, y = best.y, id = "LandRefuel", alt = best.h, humainOnly = best.humainOnly, debug = "refuel aller " .. tostring(best.name)})
			route.lenght = route.lenght + bestTotal - cumul[nbWp]
			return best, (bestBack and 2 or 1)
		end
	end

	return nil, nbPoints.." FARP / base(s) amie(s), aucun ne permet des troncons de "..km(budget).." au plus"..(humain and "" or " avec une seule escale")
end

--Annonce dans le briefing (une seule fois par squad / tache / cible) : SAR a la place du CSAR, escale FARP.
--A appeler quand le vol principal d'un client est ajoute a l'ATO (ATO_Gen_60_Package.lua).
local mpExtraAnnounced = {}

local function mpAddBriefing(line)
	Briefing_text = Briefing_text or ""
	if not string.find(Briefing_text, line, 1, true) then
		Briefing_text = Briefing_text.."\n"..line.."\n \n"
	end
end

function AnnounceMpExtras(draft)

	if not draft or not draft.main_overideMP then return end

	local key = tostring(draft.name).."|"..tostring(draft.task).."|"..tostring(draft.target_name)
	if mpExtraAnnounced[key] then return end
	mpExtraAnnounced[key] = true

	if draft.task == "SAR" and SarFallbackSquad and SarFallbackSquad[draft.side] and SarFallbackSquad[draft.side][draft.name] then
		mpAddBriefing("CSAR requested but no pilot can be reached: "..tostring(draft.name).." flies SAR instead.")
	end

	if draft.viaFARPName then
		local when = draft.refuelStops == 2 and "on the way out and on the way back" or "on the way out"
		mpAddBriefing("Refuel stop for "..tostring(draft.name)..": land at "..tostring(draft.viaFARPName).." (waypoint LandRefuel) "..when..".")
	end
end

-- --packages collaboratifs
-- --Pourquoi: permettre à plusieurs squads de cumuler leur firepower sur une même cible
local pendingPackages = {}

--Construit les draft sorties pour une combinaison valide
--Pourquoi: sortir le bloc de génération de sortie du pipeline principal et réduire fortement l'indentation
local function buildDraftSorties(
				draftContext,
				sideName,
				task,
				target,
				currentLoadout,
				flights_requested,
				multipack,
				unit,
				mpConfig,
				draftId,
				isDebugModeA3
			)

	repeat

		local idTemp = "id"..#draftSorties[sideName]+1

		if isDebugModeA3 then
			debugLog( "draftId"..draftId .." AtoG BUILD_SORTIE "
				..idTemp .." aircraft_assign: " ..tostring(draftContext.state.futureAircraftAssign)
			)
		end

		--firepower apportee par cette sortie
		--Pourquoi: cumuler plusieurs squads sur une meme cible
		local firepowerContribution = draftContext.state.futureAircraftAssign * currentLoadout.firepower

		if not pendingPackages[target.titleName] then
			pendingPackages[target.titleName] = {
				firepower = 0,
				required = target.firepower.min,
				sorties = {},
				completed = false,
			}
		end

		pendingPackages[target.titleName].firepower = pendingPackages[target.titleName].firepower + firepowerContribution

		local draftSortiesEntry = {
			name = unit.name,
			playable = draftContext.clientPlayer,
			side = draftContext.side,
			type = unit.type,
			modification = unit.modification,
			callsign = unit.callsign,
			callsignId = unit.callsignId,
			helicopter = unit.helicopter,
			number = draftContext.state.futureAircraftAssign,
			flights = flights_requested,
			country = unit.country,
			livery = unit.livery,
			sidenumber = unit.sidenumber,
			liveryModex = unit.liveryModex,
			base = unit.base,
			airdromeId = db_airbases[unit.base].airdromeId,
			parking_id = unit.parking_id,
			skill = unit.skill,
			task = task,
			tasks = unit.tasks,
			loadout = DeepCopy(currentLoadout),
			target = DeepCopy(target),
			target_name = target.titleName,
			targetPriority = DeepCopy(target.priority),
			-- priorityIni = DeepCopy(target.priority),
			route = draftContext.state.route,
			tot_from = draftContext.state.tot_from,
			tot_to = draftContext.state.tot_to,
			support = {
				["Escort"] = {},
				["SEAD"] = {},
				["Escort Jammer"] = {},
				["Flare Illumination"] = {},
				["Laser Illumination"] = {},
				["Strike"] = {},
			},
			multipack = multipack,
			threatsGround = draftContext.state.route.threats.ground_total,
			threatsAir = draftContext.state.route.threats.air_total,
			id = "DraftId"..draftId.."_id"..#draftSorties[sideName]+1,
			rejected = {},
			main_overideMP = draftContext.overideMP_A,
			viaFARPName = draftContext.state.viaFARP and draftContext.state.viaFARP.name or nil,
			refuelStops = draftContext.state.viaFARP and draftContext.state.refuelStops or nil,
			remainingFirepower = draftContext.state.remainingFirepower,
			firepowerContribution = firepowerContribution,
			packageTarget = target.titleName,
			-- multiPlaneSet_B = multiPlaneSet,
			baseScore = 0,
			finalScore = 0,
		}

		draftSortiesEntry.target.titleName = target.titleName

		draftSortiesEntry.scoreAdd = 0.000011
		draftSortiesEntry.scoreCoef = 1

		local route_threat = draftContext.state.route.threats.ground_total
			+ draftContext.state.route.threats.air_total

		if task == "CAP" or task == "Intercept" or task == "SAR" then
			draftSortiesEntry.score = target.priority
		else
			draftSortiesEntry.score = target.priority / route_threat
		end

		--CSAR_PROXI : l'escadrille la plus proche du pilote est preferee (score plus haut), sans exclure les autres
		if task == "CSAR" and CSAR_PROXI_KM and CSAR_PROXI_KM > 0 then
			local csarBase = db_airbases[unit.base]
			if csarBase and csarBase.x and csarBase.y and target.x and target.y then
				local distKm = GetDistance(csarBase, target) / 1000
				local proxiCoef = CSAR_PROXI_KM / (CSAR_PROXI_KM + distKm)
				draftSortiesEntry.score = draftSortiesEntry.score * proxiCoef
				draftSortiesEntry.csarDistKm = math.floor(distKm)		--lu par la trace CSAR (ATO_Gen_95_CsarTrace.lua)
				draftSortiesEntry.csarProxiCoef = proxiCoef
			end
		end

		if unit.player then
			-- draftSortiesEntry.score = draftSortiesEntry.score * 1.5
			draftSortiesEntry.score = draftSortiesEntry.score * 500
			draftSortiesEntry.scoreCoef = 500

			if Debug.debug then
				debugLog("draftId"..draftId.." AtoG PLAYER_SCORE_INIT "..unit.name
					.." target.priority: "..tostring(target.priority)
					.." route_threat: "..tostring(route_threat)
					.." score_apres_coef: "..tostring(draftSortiesEntry.score)
					.." scoreCoef: "..tostring(draftSortiesEntry.scoreCoef)
				)
			end
		end

		if draftContext.overideMP_A then

			if draftSortiesEntry.score < 100 then
				draftSortiesEntry.scoreAdd = draftSortiesEntry.score + 100

				draftSortiesEntry.score = draftSortiesEntry.score + 100
			end

			if not target.newPriority then

				local maxVal = priorityMaxValue[draftSortiesEntry.side]
				local coef = (maxVal / target.priority) + 0.1

                -- Si la priorite etait deja superieure ou egale au max, on s'assure que le coef soit au moins > 1
                if coef <= 1 then coef = 1.1 end

                -- Application du coefficient
                target.priority = target.priority * coef + 1
				target.newPriority = true
				draftSortiesEntry.targetPriority = draftSortiesEntry.targetPriority * coef + 1

				-- target.newPriority = true
				-- target.priority = target.priority * 6
				-- draftSortiesEntry.targetPriority = draftSortiesEntry.targetPriority * 6
			end
		end

		draftSortiesEntry.baseScore = draftSortiesEntry.score
		draftSortiesEntry.finalScore = draftSortiesEntry.score

		--Pourquoi (v1.21.138): draftContext.rejectReasons grandit a chaque rejet du squad (tous ses couples
		--cible/loadout/variante) ; le DeepCopy en entier a CHAQUE draft donnait un cout qui grossit au carre
		--(~420 Ko par draft, ~600 Mo en tout, memoire ET temps). Plus rien ne lit ce champ en dehors du debug :
		--on ne garde que le nombre total et les 10 derniers rejets, SANS copie (references partagees).
		local rejectList = draftContext.rejectReasons or {}
		local rejectRecent = {}
		for i = math.max(1, #rejectList - 9), #rejectList do
			rejectRecent[#rejectRecent + 1] = rejectList[i]
		end
		for rejectKey, rejectValue in pairs(rejectList) do
			if type(rejectKey) == "string" then
				rejectRecent[rejectKey] = rejectValue
			end
		end

		draftSortiesEntry.debugContext = {
			rejectReasons = rejectRecent,
			rejectReasonsTotal = #rejectList,
			overideMP_A = draftContext.overideMP_A,
			passPackmax = draftContext.passPackmax,
		}

		if not draftSorties[sideName] then
			draftSorties[sideName] = {}
		end

		draftSorties[sideName][#draftSorties[sideName] + 1] = draftSortiesEntry
		if MemTick then MemTick("A draft") end

		table.insert(
			pendingPackages[target.titleName].sorties,
			draftSortiesEntry.id
		)

		local packageData = pendingPackages[target.titleName]

		if packageData.firepower >= packageData.required then

			packageData.completed = true

			if isDebugModeA3 then
				debugLog(
					"draftId"..draftId
					.." A_10_E PACKAGE COMPLETE "
					..target.titleName
					.." packageData.firepower/packageData.required: "
					..math.floor(packageData.firepower)
					.."/"
					..math.floor(packageData.required)
				)
			end

		else

			if isDebugModeA3 then
				debugLog(
					"draftId"..draftId
					.." A_10_C PACKAGE PENDING "
					..target.titleName
					.." firepower: "
					..math.floor(packageData.firepower)
					.."/"
					..math.floor(packageData.required)
				)
			end
		end

		-- draftContext.generatedSortie = true
		draftContext.generatedSortie = true
		draftContext.anyMissionGenerated = true

		--annonce (console + briefing) si cette sortie a ete obtenue grace a RelaxGeneration ;
		--relaxAnnounced evite de repeter l'annonce a chaque tour de la boucle repeat ci-dessous.
		if not draftContext.relaxAnnounced then
			draftContext.relaxAnnounced = true
			AnnounceRelaxedLimits(unit.name, target.titleName, currentLoadout.name)
		end

		validateStep(draftContext, "sortie")

		if task == "AWACS" or task == "Refueling" or task == "AFAC" then
			draftContext.state.futureAircraftAssign = draftContext.state.futureAircraftAssign - 1

		elseif draftContext.overideMP_A then

			--MP_ONE_DRAFT : un seul draft porte tout le nombre demande par le joueur (addFlight le decoupe ensuite en vols de 4 maximum).
			--Avant : paquets de 4 -> une demande de 6 donnait un draft de 6 puis un draft de 2.
			draftContext.state.futureAircraftAssign = 0
		else
			draftContext.state.futureAircraftAssign = 0
		end

	until draftContext.state.futureAircraftAssign <= 0
end


--Traite un loadout entièrement validé jusqu'à la génération des sorties
--Pourquoi: supprimer une énorme profondeur d'indentation du pipeline principal
function processEligibleLoadout(draftContext, sideName, task, target, target_name, unit, currentLoadout, Daytime, airbasePoint, draftId, isDebugModeA3, i_timmer01 )

	validateStep(draftContext, "loadout")

	--attention, overideMP_A garde une ancienne valeur a true
	draftContext.overideMP_A = false

	--cible SAR créée automatiquement : réservée à son squad
	if task == "SAR" and target.autoSarSquad and target.autoSarSquad ~= unit.name then return end

	if ( target.base and  ((task == "Intercept" and target.base == unit.base) or (task == "SAR" and target.base == unit.base) ) or (task == "Transport" and target.base == unit.base) or (task == "Nothing" and target.base == unit.base)
		) or (task ~= "Intercept" and task ~= "Transport" and task ~= "Nothing" and task ~= "SAR") then
		--intercept and transport missions are only assigned to units of a certain base as per targetlist

		TrackPlayability(unit.player, "target")													--track playabilty criterium has been met

		local mpTask_Check = getMultiPlaneTask(sideName, unit.name, unit.type, task)
		local mp_Data = getMultiPlane(sideName, unit.name, unit.type)

        local debugMulti = ""

		if mpTask_Check and mp_Data then

			if Multi.Target and Multi.Target[sideName] then
				debugMulti = debugMulti.."\n"..("AtoG passe A_AAe Multi.Target[side] "..tostring(Multi.Target[sideName]) .. " ==? target_name? " .. tostring(target_name))
				if Multi.Target[sideName] == target_name  then
					debugMulti = debugMulti.."\n"..("AtoG passe A_AAf Multi.Target[side] "..tostring(Multi.Target[sideName]) .. " ==? target_name? " .. tostring(target_name).." "..unit.type.." "..tostring(task))
					draftContext.overideMP_A = true
					if target.powerfire and target.powerfire.max then
						if target.powerfire.max < mp_Data.NbPlane then
							target.powerfire.max = mp_Data.NbPlane + 1
						end
					end
				end
			else
				debugMulti = debugMulti.."\n"..("AtoG passe A_AAg ==? target_name? " .. tostring(target_name).." "..unit.type.." "..tostring(task))

				--CORRECTION (bug 7) : on arrive ici aussi quand Multi.Target existe deja mais n'a pas d'entree pour CE camp ;
				--l'ancien 'Multi.Target = {}' effacait alors la cible deja memorisee pour l'autre camp. On ne cree la table que si elle manque.
				Multi.Target = Multi.Target or {}
				Multi.Target[sideName] = target_name
				draftContext.overideMP_A = true
			end

			draftContext.clientPlayer = true
		end

		--SAR_FALLBACK : le client a demande un CSAR impossible (voir ATO_Gen_Main.lua) : ce squad vole en SAR pour lui.
		--SarFallbackSquad n'est PAS dans multiPlaneSet : on ne touche donc ni a Multi.Target ni aux supports MP.
		if task == "SAR" and SarFallbackSquad and SarFallbackSquad[sideName] and SarFallbackSquad[sideName][unit.name] then
			draftContext.overideMP_A = true
			draftContext.clientPlayer = true
		end

		if isDebugModeA3 then
			debugLog("draftId"..draftId.." "..debugMulti)
		end

		if isDebugModeA3 then
			debugLog("draftId"..draftId.." AtoG passe A_11 overRideMP_A? "..tostring(draftContext.overideMP_A).." Befor firepower Condition".." || "..target_name
			.." "..unit.type
			.." firepower.min? "..target.firepower.min
			.." <= aircraft_available: ".. AcftAvail[unit.name].available
			.." * firepower "..currentLoadout.firepower
			)
		end

		--squad humainOnly OU base/FARP humainOnly (voir HumainOnlyUnit) : ses vols ne doivent exister que pour un humain.
		--Multi : seul le vol demande par le joueur (draftContext.overideMP_A, pose plus haut) est autorise.
		--         Avant, le test "unit.player or unit.client" laissait passer TOUS les vols du squad
		--         des qu'un joueur l'avait choisi, donc des vols IA apparaissaient.
		--Solo  : on laisse passer le squad du joueur (il doit pouvoir choisir parmi ses vols).
		--         (pas de retrait automatique des vols IA non choisis : PruneHumainOnlyAI n'existe pas pour l'instant)
		local passHumain = true
		if HumainOnlyUnit(unit) then
			if Multi and Multi.NbGroup and Multi.NbGroup >= 1 then
				passHumain = (draftContext.overideMP_A == true)
			else
				passHumain = (unit.player or unit.client) and true or false
			end
		end

		--firepower individuelle apportée par ce squad
		--Pourquoi: permettre les packages collaboratifs
		local squadFirepower = AcftAvail[unit.name].available * currentLoadout.firepower

		local firepowerValid = false

		--cas normal: le squad peut satisfaire seul la cible
		if passHumain and squadFirepower >= target.firepower.min then
			firepowerValid = true
		end

		--cas MP joueur
		if draftContext.overideMP_A then
			firepowerValid = true
		end

		--package collaboratif
		--Pourquoi: autoriser les squads insuffisants seuls mais utiles collectivement
		if not firepowerValid and target.firepower.packmax and target.firepower.packmax > 1 then

			firepowerValid = true
			draftContext.passPackmax = true

		end

		--mode degrade : a partir de la 5e tentative infructueuse, on ignore ce manque de
		--firepower pour le draft du joueur plutot que de ne rien lui proposer (cf RelaxGeneration,
		--ATO_Gen_00_Debug.lua). L'ecart exact est garde pour etre annonce plus tard.
		if not firepowerValid and RelaxGeneration and isPlayerRelatedDraft(draftContext) then

			recordRelaxedLimit(unit.name, "firepower", {
				required = target.firepower.min,
				availableAircraft = AcftAvail[unit.name].available,
				loadoutFirepower = currentLoadout.firepower,
				maxPossible = AcftAvail[unit.name].available * currentLoadout.firepower,
				target = target.titleName,
				loadout = currentLoadout.name,
			})

			firepowerValid = true
		end

		if isDebugModeA3 then
			debugLog("draftId"..draftId.." AtoG passe A_11b passPackmax? "..tostring(draftContext.passPackmax).." ||target.firepower.packmax: "..tostring(target.firepower.packmax).." passHumain? "..tostring(passHumain).." firepowerValid? "..tostring(firepowerValid))
		end

		repeat

			if not passHumain then
				rejectStep( draftContext, "passHumain", "HumainRequired", nil, "BLOCK_A", SafeGetLine())	--CORRECTION (bug 14) : bloc et ligne manquaient (comme tous les autres rejectStep), le rapport ne pouvait pas localiser ce rejet
				break
			end

			if not firepowerValid then
				rejectStep( draftContext, "firepower", "firepower_insufficient",
					{
						required = target.firepower.min,
						availableAircraft = AcftAvail[unit.name].available,
						loadoutFirepower = currentLoadout.firepower,
						maxPossible = AcftAvail[unit.name].available * currentLoadout.firepower,
						target = target.titleName,
						loadout = currentLoadout.name,
					},
					"BLOCK_A",
					SafeGetLine()
				)

				break
			end

			if isDebugModeA3 then debugLog("draftId"..draftId.." AtoG passe A_13  Befor weather Condition  || "..target_name) end

			TrackPlayability(unit.player, "target_firepower")											--track playabilty criterium has been met

			local weatherEligible = checkWeatherEligibility(draftContext, currentLoadout, isDebugModeA3)

			if not weatherEligible then
				rejectStep( draftContext, "weather", "weather_not_eligible",
					{
						target = target.titleName,
						loadout = currentLoadout.name,
						daytime = Daytime,

					},
					"BLOCK_A",
					SafeGetLine()
				)
			end

			--CSAR_SELECTED_UNIT_ONLY (false par defaut) : ancienne regle, une seule escadrille (selectedUnitSAR) par pilote ejecte.
			--Desactivee : toutes les escadrilles CSAR a portee font leur draft, la plus proche est preferee par le score (CSAR_PROXI_KM, buildDraftSorties).
			local proxiCSAR = true
			if CSAR_SELECTED_UNIT_ONLY and task == "CSAR" and target.selectedUnitSAR and target.selectedUnitSAR ~= "" then
				if unit.name ~= target.selectedUnitSAR then
					proxiCSAR = false
				end
			end

			if draftContext.overideMP_A or unit.player or unit.client then
				proxiCSAR = true
			end

			--ETAPE 2 (diagnostic) : ce refus etait silencieux (aucun rejectStep), donc invisible dans le FINAL SQUAD REPORT.
			--Il n'arrete rien ici (le test "weatherEligible and proxiCSAR" plus bas fait le travail), il laisse juste une trace.
			if not proxiCSAR then
				rejectStep( draftContext, "csar", "csar_not_selected_unit",
					{
						target = target.titleName,
						selectedUnitSAR = target.selectedUnitSAR,
						unit = unit.name,
					},
					"BLOCK_A",
					SafeGetLine()
				)
			end

			if isDebugModeA3 then
				debugLog("draftId"..draftId.." AtoG passe A_13__C ".." proxiCSAR "..tostring(proxiCSAR).." ".. tostring(unit.name).." selectedUnitSAR: "..tostring(target.selectedUnitSAR).." target.name: "..tostring(target.name))
				debugLog("draftId"..draftId.." AtoG passe A_13__D weatherEligible? "..tostring(weatherEligible).." overideMP_A? "..tostring(draftContext.overideMP_A))
			end

			if (weatherEligible and proxiCSAR) then													--continue of this loadout is eligible for weather

				if isDebugModeA3 then
					debugLog("draftId"..draftId.." AtoG passe A_14 ".." After weatherEligible Condition "..target_name)
				end

				validateStep(draftContext, "weather")

				TrackPlayability(unit.player, "weather")											--track playabilty criterium has been met

				-- --get airbase position
				-- local airbasePoint = {															--get the x-y coordinates of the airbase where the unit is located
				-- 	x = db_airbases[unit.base].x,
				-- 	y = db_airbases[unit.base].y,
				-- 	h = db_airbases[unit.base].elevation,
				-- 	BaseAirStart = db_airbases[unit.base].BaseAirStart,
				-- 	-- name = db_airbases[unit.base].base,
				-- 	name = unit.base,
				-- }

				local multipack = 1
				if target.firepower.packmax  then	--and unit_loadouts[l].MaxAttackOffset								--target has a requirement for multiple packages and loadout is multipack capable (defined maximum attack offset)
					multipack = target.firepower.packmax											--create draft sorties for this target for the requested amount of packages
				end

				if isDebugModeA3 then
					debugLog("draftId"..draftId.." AtoG passe A_15 multipack "..tostring(multipack).." FOR multipack Boucle "..target_name)
				end

				--determine route variants depending on Daytime
				-- local variant
				if Daytime == "day" then
					draftContext.state.variant = 1
				elseif Daytime == "night" then
					draftContext.state.variant = 2
				elseif Daytime == "night-day" then
					draftContext.state.variant = 3
				elseif Daytime == "day-night" then
					draftContext.state.variant = 4
				end

				if isDebugModeA3 then
					debugLog("draftId"..draftId.." AtoG passe A_16 "..tostring(draftContext.state.varian).." "..tostring(Daytime).." Befor variant Condition "..target_name)
				end

				--create draft sortie for this target, loadout and route variant
				while draftContext.state.variant > 0 do
					if draftContext.state.variant ~= 1 then
						draftId = draftId + 1
					end
					if isDebugModeA3 then
						debugLog("draftId"..draftId.." AtoG passe A_18 ".." After variant Condition "..target_name)
					end

					local tempDebug = ""

					i_timmer01 = i_timmer01 +1
					if i_timmer01 >= 10  then io.write(".") i_timmer01 = 0 end
					--determine route
					status_counter_sorties = status_counter_sorties + 1									--status report

					draftContext.state.route = {}
					draftContext.state.viaFARP = nil		--renseigne seulement si une escale est ajoutee a la route
					draftContext.state.refuelStops = nil

					if task == "Intercept" then															--intercept task only get a stub route
						draftContext.state.route = {
							[1] = {
								['y'] = airbasePoint.y,
								['x'] = airbasePoint.x,
								['alt'] = 0,
								['id'] = 'Intercept',
							},
							threats = {
								SEAD_offset = 0,
								ground_total = 0.5,
								air_total = 0.5
							},
							['lenght'] = target.radius * 2,												--interception task radius *2 because below it is compared with range *2
						}
					elseif task == "SAR" then															--intercept task only get a stub route
						--helico : un rayon de zone SAR plus grand que la portee ne doit pas faire refuser l'alerte
						local sarRadius = target.radius
						if IsHelicopter[unit.type] then sarRadius = math.min(sarRadius, currentLoadout.range) end
						draftContext.state.route = {
							[1] = {
								['y'] = airbasePoint.y,
								['x'] = airbasePoint.x,
								['alt'] = 0,
								['id'] = 'SAR',
							},
							threats = {
								SEAD_offset = 0,
								ground_total = 0.5,
								air_total = 0.5
							},
							['lenght'] = sarRadius * 2,												--interception task radius *2 because below it is compared with range *2
						}
					else																				--all other tasks than intercept
						local toTarget = 9999999
						if not airbasePoint.x then print("AtoG No Airbase position "..tostring(unit.base)) os.execute 'pause' end
						if not target.x then
							-- print("AtoG No target position "..tostring(target_name))
						else
							toTarget = GetDistance(airbasePoint, target)								--direct distance to target

							--trop loin en direct : un humain peut passer par une escale (le waypoint est ajoute apres le calcul de route)
							if IsHelicopter[unit.type] and toTarget > currentLoadout.range then
								local humain = FarpHumainDraft(draftContext, unit)
								local farpFound, farpDist = FindStopoverFARP(sideName, airbasePoint, target, toTarget, currentLoadout.range, humain)
								if humain or HELI_REFUEL_AI then
									HeliRefuelLog((humain and "HUMAIN" or "IA").." | DIRECT trop loin | "..tostring(unit.name).." "..tostring(unit.type).." "..tostring(task).." -> "..tostring(target_name)
										.." | distance "..km(toTarget).." > portee "..km(currentLoadout.range)
										.." | "..(farpFound and ("escale possible : "..tostring(farpFound.name)) or "REFUS : aucune escale possible"))
								end
								if farpFound then toTarget = farpDist end
							end
						end

						if isDebugModeA3 then
							debugLog("draftId"..draftId.." AtoG passe A_25 "..tostring(toTarget).." || LoadoutUnitRange: "..tostring(currentLoadout.range).." "..tostring(currentLoadout.name)
							.."\n".."______________toTarget "..tostring(toTarget).." <=? "..tostring(currentLoadout.range)
							)
						end

						tempDebug = "\n"..("AtoG passe A_26                    AtoG toTarget "..tostring(toTarget).." <=?? currentLoadout.range: "..tostring(currentLoadout.range) )

						local rangeOK = toTarget <= currentLoadout.range

						--mode degrade : a partir de la 5e tentative infructueuse, on ignore le
						--depassement de portee pour le draft du joueur plutot que de ne rien
						--lui proposer (cf RelaxGeneration, ATO_Gen_00_Debug.lua).
						--CORRECTION (bug 15) : GetRoute() calcule un cap entre la base et la cible (GetHeadingDegre) : sans coordonnees x/y
						--il plante ("arithmetic on field 'x' (a nil value)", FUNC_Geometry.lua:58). Une cible sans position (ex: zone, cible
						--wargame) donne toTarget = 9999999 donc rangeOK = false, et c'est le mode degrade (RelaxGeneration, actif a partir de
						--la 5e tentative) qui forcait rangeOK = true et envoyait cette cible sans position dans GetRoute. On ne relache donc
						--la portee que si la cible ET la base ont une position.
						if not rangeOK and RelaxGeneration and isPlayerRelatedDraft(draftContext)
							and target.x and target.y and airbasePoint.x and airbasePoint.y then

							recordRelaxedLimit(unit.name, "range", {
								toTarget = math.floor(toTarget),
								range = math.floor(currentLoadout.range),
								target = target.titleName,
								loadout = currentLoadout.name,
							})

							rangeOK = true
						end

						if rangeOK then		--basic feasibility check of range before performance intensive route calculations are done

							validateStep(draftContext, "range")

							tempDebug = tempDebug.."\n"..("                    AtoG variant" )
							if draftContext.state.variant == 1 or draftContext.state.variant == 4 then
								tempDebug = tempDebug.."\n"..("AtoG passe  A_27a day")
													-- GetRoute(basePoint, target, profile,		sideName,	task, time,	multipackn,	multipackmax, unit,	viaFARP)
								draftContext.state.route = GetRoute(airbasePoint, target, currentLoadout, sideName, task, "day", math.random(1,multipack), multipack,    unit)	or {}

							elseif draftContext.state.variant == 2 or draftContext.state.variant == 3 then
								tempDebug = tempDebug.."\n"..("AtoG passe  A_27b night")
								draftContext.state.route = GetRoute(airbasePoint, target, currentLoadout, sideName, task, "night", math.random(1,multipack), multipack,    unit)	or {}
							end

							if draftContext.state.route and draftContext.state.route.lenght then
								validateStep(draftContext, "route")
							else
										rejectStep( draftContext, "route", "route_not_found",
											{
												target = target.titleName,
												loadout = currentLoadout.name,
												variant = draftContext.state.variant,
											},
											"BLOCK_A",
											SafeGetLine()
										)
							end

						else
							rejectStep( draftContext, "range", "range_too_short",
								{
									toTarget = math.floor(toTarget),
									range = math.floor(currentLoadout.range),
									target = target.titleName,
									loadout = currentLoadout.name,
									unit = unit.name,
								},
								"BLOCK_A",
								SafeGetLine()
							)
						end

						DebugRoute = false
					end

					local altiPass = true
					if currentLoadout.hHover and target.z and target.z > currentLoadout.hHover then
						altiPass = false
					end

					if isDebugModeA3 then
						debugLog(tempDebug..draftId.."\n".."AtoG passe A_28d "
						.."\n".."______________route.lenght "..tostring(draftContext.state.route.lenght).." <=? "..tostring(currentLoadout.range * 2)
						.."\n".."______________altiPass? "..tostring(altiPass)
						.."\n".."______________altiPass? target.z "..tostring(target.z).." >? hHover "..tostring(currentLoadout.hHover))
					end

					--if sortie route lenght is within range of aircraft-loadout
					local routeLenOk = draftContext.state.route and draftContext.state.route.lenght and draftContext.state.route.lenght <= currentLoadout.range * 2

					--helico d'un humain, route trop longue : on ajoute le(s) ravitaillement(s), meme si la distance directe passait
					if not routeLenOk and altiPass and IsHelicopter[unit.type] and (HELI_REFUEL_AI or FarpHumainDraft(draftContext, unit))
						and draftContext.state.route and draftContext.state.route.lenght then

						local humain = FarpHumainDraft(draftContext, unit)
						local point, stops = PlanRefuelStops(sideName, draftContext.state.route, currentLoadout.range * 2, humain)
						--si point == nil, "stops" contient le motif du refus
						HeliRefuelLog((humain and "HUMAIN" or "IA").." | ROUTE | "..tostring(unit.name).." "..tostring(unit.type).." "..tostring(task).." -> "..tostring(target_name)
							.." | autonomie "..km(currentLoadout.range * 2).." | route "..km(draftContext.state.route.lenght)
							.." | "..(point and (stops.." escale(s) a "..tostring(point.name)) or ("REFUS : "..tostring(stops))))
						if point then
							draftContext.state.viaFARP = point
							draftContext.state.refuelStops = stops
							routeLenOk = true
						end
					end

					if routeLenOk and altiPass then
						if isDebugModeA3 then
							debugLog("draftId"..draftId.." AtoG passe A_29_A After Range Condition | firepower.max: "..tostring(target.firepower.max).." / currentLoadout.firepower "..tostring(currentLoadout.firepower))
						end

						TrackPlayability(unit.player, "target_range")												--track playabilty criterium has been met

						--firepower restante nécessaire pour ce target
						--Pourquoi: éviter l'overkill par accumulation de squads
						local assignedFirepower = targetAssignedFirepower[target_name] or 0

						local remainingFirepowerNeeded = target.firepower.max - assignedFirepower

						--CSAR_PROXI : plusieurs escadrilles font maintenant un draft pour le meme pilote. Des la 2e, remainingFirepowerNeeded
						--tombe a 0 puis en negatif : GetWeightedRandom(min, <min) peut rendre <= 0 et donc un draft a 0 appareil.
						--Pour le CSAR, chaque draft demande au moins le minimum (1 helico) ; le package (nbPack = 1) n'en gardera qu'un.
						if task == "CSAR" and remainingFirepowerNeeded < target.firepower.min then
							remainingFirepowerNeeded = target.firepower.min
						end

						--SAR : chaque draft demande le nombre complet (un seul package par cible, donc pas de surplus)
						if task == "SAR" then remainingFirepowerNeeded = target.firepower.max end

						local firepowerRequest = GetWeightedRandom( target.firepower.min, remainingFirepowerNeeded, bias )
						draftContext.aircraft_requested = firepowerRequest / currentLoadout.firepower

						if task == "Transport" then
							--MP_REQUESTED : nombre demande par le joueur (avant : compare a mp_Data.NbPlane qui vaut 0 -> jamais applique)
							local mpRequestedNb = 0
							if mpTask_Check then
								mpRequestedNb = getMultiRequestedNb(sideName, unit.name, unit.type, task, mp_Data)
							end

							if mpRequestedNb > 0
							and draftContext.aircraft_requested < mpRequestedNb
							then
								draftContext.aircraft_requested = mpRequestedNb
								if draftContext.aircraft_requested > 4 then draftContext.aircraft_requested = 4 end
							end
						elseif task == "Strike" and draftContext.aircraft_requested < 2 then
							draftContext.aircraft_requested = 2
						end

						local flights_requested
						if task == "AWACS" or task == "Refueling" or task == "AFAC" then									--multiple flights are required to continously cover a station for the duration of the mission
							if not currentLoadout.tStation then print("this variable <<tStation>> is missing  in this aircraft's "..task.." loadout "..unit.type) os.execute 'pause' end
							flights_requested = math.ceil((draftContext.state.tot_to - draftContext.state.tot_from) / currentLoadout.tStation) + 1			--how many flights are needed to keep continous coverage of station, plus 1 for on station before mission start
							draftContext.aircraft_requested = draftContext.aircraft_requested * flights_requested									--total number of requested aircraft is number of aircraft needed to statisfy firepower requirement of station * number of flights needed for continous coverage
						end
						if task == "CAP"  then									--multiple flights are required to continously cover a station for the duration of the mission
							if not currentLoadout.tStation then print("this variable <<tStation>> is missing in this aircraft's "..task.." loadout "..unit.type) os.execute 'pause' end

							local station = currentLoadout.tStation * 0.75
							flights_requested = math.ceil((draftContext.state.tot_to - draftContext.state.tot_from) / station)
							draftContext.aircraft_requested = draftContext.aircraft_requested * flights_requested									--total number of requested aircraft is number of aircraft needed to statisfy firepower requirement of station * number of flights needed for continous coverage

							if draftContext.aircraft_requested < 2  then
								draftContext.aircraft_requested = 2
							end

						end

						if task == "AWACS" or task == "Refueling" or task == "Transport" or task == "Nothing" or task == "Reconnaissance" or task == "AFAC" then
							draftContext.aircraft_requested = math.ceil(draftContext.aircraft_requested)
						-- elseif (unit.type == "S-3B" or unit.type == "F-117A" or unit.type == "B-1B" or unit.type == "B-52H" or unit.type == "Tu-22M3" or unit.type == "Tu-95MS" or unit.type == "Tu-142" or unit.type == "Tu-160" or unit.type == "MiG-25RBT")
						-- 	and task ~= "Runway Attack"	then
						-- 	aircraft_requested = math.ceil(aircraft_requested)
						elseif (Data_divers[unit.type] and Data_divers[unit.type].flyingAlone) and task ~= "Runway Attack"	then

							draftContext.aircraft_requested = math.ceil(draftContext.aircraft_requested)
						else
							--aircraft_requested = math.ceil(aircraft_requested / 2) * 2							--round up to an even number
							draftContext.aircraft_requested = math.ceil(draftContext.aircraft_requested)
						end

						-- local aircraft_assign
						local logTmp = ""
						if draftContext.aircraft_requested > AcftAvail[unit.name].available then
							draftContext.state.futureAircraftAssign = math.floor(AcftAvail[unit.name].available)
							logTmp = logTmp .. " a "
						else
							draftContext.state.futureAircraftAssign = math.floor(draftContext.aircraft_requested)
							logTmp = logTmp .. " /b "
						end

						--garde en memoire remainingFirepower pour ajouter (ou non) un strike support
						draftContext.state.remainingFirepower = target.firepower.max - ( currentLoadout.firepower * draftContext.state.futureAircraftAssign)
						if draftContext.state.remainingFirepower < 0 then draftContext.state.remainingFirepower = 0 end

						-- local debugMulti = ""
						debugMulti = ""

						if draftContext.overideMP_A then

							debugMulti = debugMulti.."\n"..("AtoG_overideMP_A passe B "..tostring(task).." "..unit.type.." aircraft_assign:"..tostring(draftContext.state.futureAircraftAssign))

							--TODO a regarder si c'etait utile
							if draftContext.state.futureAircraftAssign > 4 and ( task == "CAP" ) then
								draftContext.state.futureAircraftAssign = 4
								logTmp = logTmp .. " /c "
							end

							--M11.z
							--MP_REQUESTED : on force le nombre demande par le joueur (avant : compare a mp_Data.NbPlane qui vaut 0 -> jamais applique).
							--Stock : voir MP_IGNORE_STOCK en tete de fichier (true = le client n est pas limite par le stock).
							local mpRequestedNb = getMultiRequestedNb(sideName, unit.name, unit.type, task, mp_Data)
							if mpRequestedNb > 0 then
								--MP_IGNORE_STOCK : le nombre demande par le client est applique tel quel (ni plus, ni moins) ; le complement IA est fait plus tard
								if MP_IGNORE_STOCK then
									draftContext.state.futureAircraftAssign = mpRequestedNb
								else
									draftContext.state.futureAircraftAssign = math.min(mpRequestedNb, math.floor(AcftAvail[unit.name].available))
								end
								logTmp = logTmp .. " /d "
								debugMulti = debugMulti.."\n"..("AtoG_overideMP_A passe C MP_REQUESTED "..unit.type.." demande: "..tostring(mpRequestedNb).." aircraft_assign: "..tostring(draftContext.state.futureAircraftAssign))
							end

						end

						debugMulti = debugMulti.."\n"..("AtoG_overideMP_A passe D "..unit.type.." aircraft_assign: "..tostring(draftContext.state.futureAircraftAssign))

						if isDebugModeA3 then
							debugLog("draftId"..draftId.." "..debugMulti)
						end

						--self escort
						if currentLoadout.self_escort then														--if the loadout is capable of self-escort
							draftContext.state.route.threats.air_total = draftContext.state.route.threats.air_total / 2										--reduce the fighter threat by half
							if draftContext.state.route.threats.air_total < 0.5 then
								draftContext.state.route.threats.air_total = 0.5
							end
						end

						local assignedAircraft = draftContext.state.futureAircraftAssign

						buildDraftSorties(
							draftContext,
							sideName,
							task,
							target,
							currentLoadout,
							flights_requested,
							multipack,
							unit,
							mp_Data,
							draftId,
							isDebugModeA3
						)
						--mémorise la firepower déjà assignée à ce target
						--Pourquoi: empêcher les squads suivants de surcharger le target
						local generatedFirepower = currentLoadout.firepower * assignedAircraft

						--TODO ici, il ne faut mettre que les targets qui ont un packMax
						--les drafts MP ne comptent pas ici (1 par loadout/variante = cumul faux) ; leur firepower est suivie dans createATO_table (mpTargetFp)
						if not draftContext.overideMP_A then
							targetAssignedFirepower[target_name] = (targetAssignedFirepower[target_name] or 0) + generatedFirepower
						end

						if isDebugModeA3 then
							debugLog(
								"draftId"..draftId.." AtoG passe A_30 = = = = = = = = = = = = >>>>>> buildDraftSorties()  "
								.." draftContext.state.futureAircraftAssign: "..draftContext.state.futureAircraftAssign
								.." logTmp : "..tostring(logTmp)

						)


							debugLog(
								"draftId"..draftId.." AtoG passe A_30 = = = = = = = = = = = = >>>>>>  buildDraftSorties() PACKAGE COMPLETE "
								..target_name.." targetAssignedFirepower/target.firepower.max: "
								..tostring(targetAssignedFirepower[target_name] or 0) .."/" ..target.firepower.max
							)
						end

					end

					draftContext.state.variant = draftContext.state.variant - 2													--determines if while-loop does another route variant depending on Daytime
				end

			end
		until true
	end
end
