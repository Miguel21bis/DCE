--ATO_Gen_00_Debug.lua
--Sous-module de ATO_Generator : logs de debug, tracking structure des rejets et des echecs de generation (squad / player)
--Charge par ATO_Generator.lua (point d'entree), AVANT ATO_Gen_01_Eval.lua et ATO_Gen_Main.lua (ceux-ci utilisent debugLog/rejectStep/etc en globale)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_Gen_00_Debug.lua"] = "1.21.137"
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START ATO_Gen_00_Debug.lua "..versionDCE["ATO_Gen_00_Debug.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

-- Mettre a false pour couper l'affichage console de chaque echec joueur
PRINT_PLAYER_FAILURE = true

-- ============================================================================
-- ETAT PARTAGE (tables de tracking)
-- ============================================================================

-- CORRECTION 1 : Il faut déclarer la table de buffer de manière locale 
-- sinon Lua va planter dès le premier debugLog.
local debugLogs = {}

-- Cache ultra rapide des demandes joueurs MAIN
playerRequestedMainTask = {}

local playerFailureDedup = {}
-- Causes structurées d'échec de génération Player/Client
PlayerAssignFailure = {}

-- Report des échecs de génération MAIN pour les demandes joueurs
PlayerMainTaskFailure = {}

DraftProgress = {}

DraftStepIndex = {
	base = 1,
	aircraft = 2,
	task = 3,
	loadout = 4,
	weather = 5,
	target = 6,
	range = 7,
	route = 8,
	firepower = 9,
	score = 10,
	sortie = 11,
}

escortRejectReasons = {}

--Mode degrade : positionne (dans DEBRIEF_Master.lua / BAT_FirstMission.lua / BAT_SkipMission.lua)
--AVANT l'Include() de MAIN_NextMission.lua qui recharge ce fichier -- donc ne PAS l'ecraser ici
--(sinon la valeur mise par la boucle de tentatives serait perdue a chaque passe).
--Quand actif (a partir de la 5e tentative infructueuse), certaines limitations (portee,
--puissance de feu) sont ignorees pour le draft du joueur plutot que de ne rien proposer.
if RelaxGeneration == nil then
	RelaxGeneration = false
end

--Recueil des limitations ignorees grace a RelaxGeneration, par nom d'unite (squad).
--Remise a zero a chaque passe (ce fichier est rejoue a chaque tentative de generation).
RelaxedLimits = {}

--Garde-fou anti-doublon pour AnnounceRelaxedLimits() : plusieurs points du pipeline
--(processEligibleLoadout ET createATO_table) peuvent declencher l'annonce pour le meme
--squad. Remis a zero a chaque passe, comme RelaxedLimits.
RelaxAnnounced = {}

--Traduction lisible des codes de rejet produits par rejectStep()/PlayerAssignFailure.
--priority sert a choisir la raison "dominante" quand plusieurs rejets ont ete tentes
--pour le meme escadron (cf getDominantRejectReason). Plus le chiffre est haut, plus
--la raison est consideree comme parlante/utile a afficher au joueur.
--NOTE : "texte" est le message montre aux joueurs -> style compte-rendu militaire,
--court (max ~10-12 mots), pas de tournure journalistique.
RejectReasonInfo = {

	--blocages de base (rien n'a ete tente ensuite)
	inactive               = { priority = 95, texte = "Squadron currently inactive." },
	invalid_airbase        = { priority = 95, texte = "Home base non-operational." },
	no_aircraft_available  = { priority = 90, texte = "No aircraft ready at this time." },

	--route / portee
	route_not_found        = { priority = 85, texte = "No valid route to target." },
	range_too_short        = { priority = 80, texte = "Target out of range." },
	support_no_range       = { priority = 80, texte = "Target out of range for escort tasking." },
	heli_target_above_ceiling = { priority = 75, texte = "Target above helicopter service ceiling." },

	--meteo
	weather_not_eligible   = { priority = 70, texte = "Weather unsuitable for this airframe." },
	no_weatherEligible     = { priority = 70, texte = "Weather grounds all available targets." },

	--puissance de feu
	firepower_insufficient = { priority = 65, texte = "Insufficient firepower for this target." },

	--loadout / heure du jour
	loadout_day_only       = { priority = 55, texte = "Loadout restricted to daylight ops." },
	loadout_night_only     = { priority = 55, texte = "Loadout restricted to night ops." },
	HumainRequired         = { priority = 55, texte = "Tasking requires a human pilot slot." },

	--loadout / tache
	no_loadoutEligible     = { priority = 40, texte = "No eligible loadout for current conditions." },
	no_aircraft_loadout    = { priority = 40, texte = "No loadout configured for this airframe." },
	no_task_loadout        = { priority = 40, texte = "No loadout configured for this tasking." },
	no_loadout_country     = { priority = 40, texte = "No loadout configured for your coalition." },

	--cible
	no_full_target_attributes     = { priority = 25, texte = "No target meets mission requirements." },
	no_full_target_attributesCond = { priority = 25, texte = "No target meets mission conditions." },
	no_target_active               = { priority = 20, texte = "No active target for this tasking." },
	no_target_ATO                  = { priority = 20, texte = "No target assigned in the ATO." },
	["no_target.task == task"]     = { priority = 20, texte = "No target matches requested tasking." },

	--CAP / Intercept jouables mais sans opposition (flight.hostileFound == false)
	no_hostile_in_CAP_area   = { priority = 60, texte = "CAP airborne, no bandits expected in sector." },
	no_hostile_for_intercept = { priority = 60, texte = "Intercept airborne, no bogeys in range." },

	--raisons agregees multijoueur (ATO_PlayerAssign.lua)
	no_playable_flight_generated = { priority = 90, texte = "No playable flight generated this pass." },
	no_aircraft_generated        = { priority = 85, texte = "No aircraft of this type generated." },
	task_not_generated            = { priority = 60, texte = "Aircraft generated, wrong tasking assigned." },
	insufficient_aircraft         = { priority = 50, texte = "Insufficient aircraft generated for this request." },
	unknown                        = { priority = 0,  texte = "Cause undetermined." },
	
	--rejets remontes par rejectDraft() dans createATO_table (ATO_Gen_Main.lua) :
	--un 3e circuit, distinct de rejectStep/SquadGenerationStatus, qui intervient plus tard
	--dans la construction du package (apres qu'un loadout ait ete juge eligible).
	insufficient_aircraft_count   = { priority = 90, texte = "Not enough aircraft to fill this tasking." },
	insufficient_package_firepower = { priority = 65, texte = "Package firepower below required threshold." },
	insufficient_firepower_available = { priority = 65, texte = "Available aircraft can't generate required firepower." },
	loadout_firepower_too_low      = { priority = 55, texte = "Loadout firepower too low, adjust weapons load." },
}

-- ============================================================================
-- SÉCURITÉ & LOGS DE CONFIGURATION (En-tête du script)
-- ============================================================================

local logFilePath = "Debug/Generator_debugLogs.lua"
local logBufferSize = 1000  -- Nombre de lignes avant écriture disque

-- -- CORRECTION 1 : Il faut déclarer la table de buffer de manière locale 
-- -- sinon Lua va planter dès le premier debugLog.
-- local debugLogs = {} 

--Compteur de passes de generation.
--Ce fichier est rejoue a chaque tentative de generation : la variable est donc
--le moyen le plus simple de savoir combien de fois le generateur a tourne.
GeneratorPass = (GeneratorPass or 0) + 1

-- Réinitialiser le fichier au démarrage
local function initDebugLogs()
    --CORRECTION (bug 11) : avant, le fichier de log etait cree/vide a chaque chargement meme avec Debug.debug = false
    --(ecriture disque inutile en jeu normal, et ecrase le log d'une session precedente). Sans debug, on ne touche pas au fichier.
    if not Debug.debug then
        return
    end

    -- On ne vide le fichier qu'au TOUT PREMIER chargement du process.
    -- Sinon, comme ce fichier est rejoue a chaque tentative de generation,
    -- on ne garderait que les logs de la derniere passe (et donc jamais ceux
    -- de la passe qui a reellement pose probleme).
    if GeneratorPass > 1 then
        local file = io.open(logFilePath, "a")
        if file then
            file:write("\n-- ================ PASSE DE GENERATION "..GeneratorPass.." ================\n")
            file:close()
        end
        return
    end

    local file = io.open(logFilePath, "w")
    if file then
        file:write("-- ================ PASSE DE GENERATION 1 ================\n")
        file:close()
    end
end

-- Écriture sur le disque
function flushDebugLogs()
    -- SÉCURITÉ : On vérifie s'il y a des logs à écrire pour éviter d'ouvrir le fichier pour rien
    if #debugLogs == 0 then return end

    local file = io.open(logFilePath, "a")
    if file then
        file:write(table.concat(debugLogs, "\n"))
        file:write("\n")
        file:close()
    end
    debugLogs = {}  -- Vider le buffer
end

-- Ajouter un log classique au buffer
--  CORRECTION 2 : Cette fonction DOIT être déclarée SANS 'local' (donc globale) 
-- OU alors définie TOUT EN HAUT pour que ton module 'eval' (et le reste du script) puisse la voir !
function debugLog(message)
    table.insert(debugLogs, tostring(message)) -- Sécurité : force la conversion en chaîne
    if #debugLogs >= logBufferSize then
        flushDebugLogs()
    end
end

-- Forcer l'écriture immédiate (ex: avant une zone à risque ou une fin de script)
function debugLogBeforeCrash(message)
    table.insert(debugLogs, tostring(message))
    flushDebugLogs()
end

-- Initialiser le fichier au chargement du script
initDebugLogs()

-- ============================================================================
-- FONCTIONS DE TRACKING / REPORTING
-- ============================================================================

function isPlayerRelatedDraft(draft)

	if not draft then
		return false
	end

	if draft.player then
		return true
	end

	if draft.client then
		return true
	end

	if draft.unit and draft.unit.player and SinglePlayer then
		return true
	end

	if draft.unit and draft.unit.client then
		return true
	end

	if draft.main_overideMP then
		return true
	end

	--Filet de securite solo : dans createATO_table (ATO_Gen_Main.lua), l'objet "draft"
	--manipule (draftSortiesEntry) ne porte ni .unit ni .player/.client, seulement .name (nom du
	--squad). En solo, le squad du joueur est connu via playerInfo.squadBAT (deja utilise par
	--ExplainPlayerRejectionSP) : on s'en sert ici pour reconnaitre le draft du joueur a ce stade.
	if SinglePlayer and playerInfo and playerInfo.squadBAT and draft.name and draft.name == playerInfo.squadBAT then
		return true
	end

	return false
end

-- Enregistre une cause d'échec structurée limitée aux vols Player/Client
function registerPlayerFailure(data)

	if not data then
		return
	end

	local dedupKey =
		tostring(data.draftId)
		.."|"
		..tostring(data.stage)
		.."|"
		..tostring(data.reason)

	if playerFailureDedup[dedupKey] then
		return
	end

	playerFailureDedup[dedupKey] = true

	-- if not data.DraftId then
	-- 	return
	-- end

	PlayerAssignFailure[#PlayerAssignFailure + 1] = {

		draftId = data.draftId,
		unitType = data.unitType or "type_unknown",

		requestedPlane = data.requestedPlane,
		requestedTask = data.requestedTask,
		requestedNb = data.requestedNb,

		stage = data.stage,
		reason = data.reason,
		line = data.line,

		details = data.details or {},

		debugText = data.debugText or "",
	}

	--Trace immediate : on voit l'echec au moment ou il est enregistre, sans
	--attendre le tableau de fin qui, lui, arrive apres 50 tentatives.
	if PRINT_PLAYER_FAILURE then
		print("[FAIL] passe "..tostring(GeneratorPass)
			.." | draft "..tostring(data.draftId)
			.." | "..tostring(data.requestedPlane)
			.." | stage "..tostring(data.stage)
			.." | reason "..tostring(data.reason)
			.." | ligne "..tostring(data.line))

		--Detail chiffre (cible, distance, firepower, etc.) quand disponible.
		--Pourquoi: data.details vient de getRejectDetail() (donnees precises capturees
		--par rejectStep()) ou, a defaut, du simple compteur rejectStats -> generique,
		--marche pour n'importe quelle raison de rejet sans code specifique par cas.
		if type(data.details) == "table" and next(data.details) then

			local detailParts = {}

			for k, v in pairs(data.details) do
				detailParts[#detailParts + 1] = tostring(k).."="..tostring(v)
			end

			table.sort(detailParts) --ordre stable, plus facile a comparer entre passes

			print("       -> "..table.concat(detailParts, " | "))
		end
	end
end

--Enregistre qu'une limitation a ete ignoree (RelaxGeneration) pour ce squad.
--Pourquoi: garder le detail chiffre exact (cible, distance/firepower demande vs possible)
--pour pouvoir l'annoncer plus tard via AnnounceRelaxedLimits().

function AnnounceRelaxedLimits(unitName, targetName, loadoutName)

	if RelaxAnnounced[unitName] then
		return --deja annonce pour ce squad a cette passe (processEligibleLoadout ET createATO_table peuvent tous deux appeler cette fonction)
	end

	local entries = RelaxedLimits[unitName]

	if not entries or #entries == 0 then
		return
	end

	local lignes = {}

	for _, entree in ipairs(entries) do

		--ne garder que les limitations relachees pour la cible/loadout de la sortie
		--effectivement generee, pas les autres cibles essayees puis abandonnees.
		if entree.data and entree.data.target == targetName and entree.data.loadout == loadoutName then

			if entree.check == "range" then

				lignes[#lignes + 1] = string.format(
					" - Range: %d km used out of %d km possible (target %s, loadout %s)",
					math.floor((entree.data.toTarget or 0) / 1000),
					math.floor((entree.data.range or 0) / 1000),
					tostring(entree.data.target),
					tostring(entree.data.loadout)
				)

			elseif entree.check == "firepower" then

				lignes[#lignes + 1] = string.format(
					" - Firepower: %d available for %d required (target %s, loadout %s)",
					math.floor(entree.data.maxPossible or 0),
					math.floor(entree.data.required or 0),
					tostring(entree.data.target),
					tostring(entree.data.loadout)
				)

			elseif entree.check == "heliCeiling" then

				lignes[#lignes + 1] = string.format(
					" - Altitude: target at %d m, %s ceiling %d m (raised by 50%% for pilots, target %s)",
					math.floor(entree.data.alt or 0),
					tostring(entree.data.unitType),
					math.floor(entree.data.ceiling or 0),
					tostring(entree.data.target)
				)
			end
		end
	end

	if #lignes == 0 then
		return
	end

	local titre =
		"Mission generated with "..#lignes.." limitation(s) ignored for "..tostring(unitName)..":"

	--console, meme esprit que les logs [FAIL]/[GEN]
	print("[RELAX] "..titre)
	for _, ligne in ipairs(lignes) do
		print("[RELAX] "..ligne)
	end

	--briefing joueur : Briefing_text finit dans mission.descriptionText (cf DC_Briefing.lua),
	--donc lu en jeu. Doit etre ajoute AVANT que DC_Briefing.lua ne tourne dans cette meme passe.
	Briefing_text = (Briefing_text or "").."\n"..titre.."\n"..table.concat(lignes, "\n").."\n \n"

	RelaxAnnounced[unitName] = true
end

--Annonce (console + briefing joueur) qu'une sortie a ete generee en ignorant une ou
--plusieurs limitations pour ce squad. A appeler une seule fois par sortie generee.
--Pourquoi: le joueur doit savoir precisement ce qui a ete assoupli pour lui, pas juste
--"une mission a quand meme ete generee".
--Annonce (console + briefing joueur) qu'une sortie a ete generee en ignorant une ou
--plusieurs limitations pour ce squad. A appeler une seule fois par sortie generee.
--Pourquoi: le joueur doit savoir precisement ce qui a ete assoupli pour lui, pas juste
--"une mission a quand meme ete generee".
--targetName/loadoutName : la cible et le loadout de LA sortie effectivement generee/acceptee.
--Necessaire pour filtrer RelaxedLimits[unitName], qui accumule aussi les tentatives sur
--d'autres cibles essayees pendant la meme passe et jamais retenues (cf retour utilisateur :
--une mission generee ne doit annoncer QUE ce qui a permis SA generation, pas tous les essais).
function AnnounceRelaxedLimits(unitName, targetName, loadoutName)

	if RelaxAnnounced[unitName] then
		return --deja annonce pour ce squad a cette passe (processEligibleLoadout ET createATO_table peuvent tous deux appeler cette fonction)
	end

	local entries = RelaxedLimits[unitName]

	if not entries or #entries == 0 then
		return
	end

	local lignes = {}

	for _, entree in ipairs(entries) do

		--ne garder que les limitations relachees pour la cible/loadout de la sortie
		--effectivement generee, pas les autres cibles essayees puis abandonnees.
		if entree.data and entree.data.target == targetName and entree.data.loadout == loadoutName then

			if entree.check == "range" then

				lignes[#lignes + 1] = string.format(
					" - Range: %d km used out of %d km possible (target %s, loadout %s)",
					math.floor((entree.data.toTarget or 0) / 1000),
					math.floor((entree.data.range or 0) / 1000),
					tostring(entree.data.target),
					tostring(entree.data.loadout)
				)

			elseif entree.check == "firepower" then

				lignes[#lignes + 1] = string.format(
					" - Firepower: %d available for %d required (target %s, loadout %s)",
					math.floor(entree.data.maxPossible or 0),
					math.floor(entree.data.required or 0),
					tostring(entree.data.target),
					tostring(entree.data.loadout)
				)
			end
		end
	end

	if #lignes == 0 then
		return
	end

	local titre =
		"Mission generated with "..#lignes.." limitation(s) ignored for "..tostring(unitName)..":"

	--console, meme esprit que les logs [FAIL]/[GEN]
	print("[RELAX] "..titre)
	for _, ligne in ipairs(lignes) do
		print("[RELAX] "..ligne)
	end

	--briefing joueur : Briefing_text finit dans mission.descriptionText (cf DC_Briefing.lua),
	--donc lu en jeu. Doit etre ajoute AVANT que DC_Briefing.lua ne tourne dans cette meme passe.
	Briefing_text = (Briefing_text or "").."\n"..titre.."\n"..table.concat(lignes, "\n").."\n \n"

	RelaxAnnounced[unitName] = true
end

--Enregistre l'étape la plus avancée atteinte par un squad
--Pourquoi: comprendre exactement où un squad bloque
local function updateDraftProgress(ctx, stepName, rejectReason)

	if not ctx or not ctx.unit then
		return
	end

	local stepIndex = DraftStepIndex[stepName] or 0

	local current = DraftProgress[ctx.unit.name]

	if not current or stepIndex >= current.stepIndex then

	local alreadySuccess = current and current.success

		DraftProgress[ctx.unit.name] = {

			unit = ctx.unit.name,
			task = ctx.task,
			target = ctx.targetName,
			loadout = ctx.loadoutName,

			step = stepName,
			stepIndex = stepIndex,

			rejectReason = rejectReason,

			success = alreadySuccess or (stepName == "sortie"),
		}
	end
end

--Affiche le diagnostic final des squads
--Pourquoi: comprendre pourquoi un squad ne vole jamais
--Affiche le diagnostic final des squads
--Pourquoi: comprendre précisément pourquoi un squad bloque
function printDraftProgressReport(argUnitName)

	print("\n========== DRAFT PROGRESS REPORT ==========")

	for unitName, data in pairs(DraftProgress) do

        local skip = argUnitName and argUnitName ~= unitName

        if not skip and not data.success then

			local txt =
				unitName
				.." | step: "..tostring(data.step)

			if data.task then
				txt = txt.." | task: "..tostring(data.task)
			end

			if data.loadout then
				txt = txt.." | loadout: "..tostring(data.loadout)
			end

			if data.target then
				txt = txt.." | target: "..tostring(data.target)
			end

			if data.rejectReason then
				txt = txt.." | reject: "..tostring(data.rejectReason)
			end

			print(txt)
		end
	end

	print("===========================================\n")
end

--Valide une étape
--Pourquoi: suivre la progression du squad
function validateStep(ctx, stepName)

	updateDraftProgress(ctx, stepName, nil)

	return true
end

--PERF (etape A) : la table des priorites etait recreee a CHAQUE rejectStep (des milliers d'appels par passe) ; elle est maintenant creee une seule fois.
local rejectPriorityByStep = {
	task = 1,
	target = 2,
	loadout = 3,
	firepower = 4,
	weather = 5,
	range = 6,
	route = 7,
	sortie = 8,
	support = 9,
	aircraft = 10,
}

function rejectStep(draft, step, reason, data, bloc, line)

	if not draft.rejectReasons then
		draft.rejectReasons = {}
	end

	if not draft.rejectStats then
		draft.rejectStats = {}
	end

	local rejectKey =
	tostring(step) .. "|" .. tostring(reason)

	draft.rejectStats[rejectKey] =
		(draft.rejectStats[rejectKey] or 0) + 1

	draft.rejectReasons[#draft.rejectReasons + 1] = {
		step = step,
		reason = reason,
		data = data,
		line = line,
		bloc = bloc,
	}

	local currentPriority = 0

	if draft.finalReject then
		currentPriority = rejectPriorityByStep[draft.finalReject.step] or 0
	end

	local newPriority = rejectPriorityByStep[step] or 0

	if not draft.finalReject or newPriority >= currentPriority then

		draft.finalReject = {
			step = step,
			reason = reason,
			data = data,
			line = line,
			bloc = bloc,
		}
	end

end

function getDominantRejectReason(draft)

	if not draft.rejectStats then
		return nil
	end

	local bestReason
	local bestPriority = -1

	for rejectKey,_ in pairs(draft.rejectStats) do

		local reason =
			string.match(rejectKey, "|(.+)$")

		local info = RejectReasonInfo[reason]
		local p = info and info.priority or 0

		if p > bestPriority then
			bestPriority = p
			bestReason = reason
		end
	end

	return bestReason
end

--Retrouve l'entree detaillee de draftContext.rejectReasons correspondant a "reason".
--Pourquoi: getDominantRejectReason() ne renvoie qu'un code texte (ex: "range_too_short") ;
--cette fonction va rechercher les donnees chiffrees (cible, distance, firepower, etc.)
--et le numero de ligne captures au moment du rejectStep() correspondant, pour pouvoir
--les faire remonter dans registerPlayerFailure()/le log [FAIL].
--S'il y a plusieurs occurrences de la meme raison, on garde la derniere (la plus recente).
function getRejectDetail(draftContext, reason)

	if not draftContext or not draftContext.rejectReasons or not reason then
		return nil
	end

	local found

	for i = 1, #draftContext.rejectReasons do

		local entry = draftContext.rejectReasons[i]

		if entry.reason == reason then
			found = entry
		end
	end

	return found
end

-- Calcule un score représentatif d'échec
-- Pourquoi : conserver uniquement le rejet le plus significatif d'un squad
function computeRejectScore(draftContext)

	if not draftContext or not draftContext.rejectStats then
		return 0
	end

	local score = 0

	for rejectKey, count in pairs(draftContext.rejectStats) do

		--CORRECTION (bug 5) : rejectStep() range les stats sous la cle "etape|raison" (ex: "range|range_too_short"),
		--mais l'ancien code comparait cette cle entiere a "range", "weather"... : aucune comparaison ne reussissait,
		--le score restait toujours 0 et Main ne gardait que le PREMIER rejet (bestScore initial = -1, 0 > -1 une seule fois).
		--On extrait donc la raison (partie apres "|") et on compare aux VRAIS codes utilises par rejectStep().
		local reason = string.match(rejectKey, "|(.+)$") or rejectKey

		if reason == "no_loadoutEligible" then
			score = score + count * 100

		elseif reason == "range_too_short" or reason == "support_no_range" then
			score = score + count * 80

		elseif reason == "no_weatherEligible" or reason == "weather_not_eligible" then
			score = score + count * 60

		elseif reason == "loadout_day_only" then
			score = score + count * 50

		elseif reason == "loadout_night_only" then
			score = score + count * 50

		elseif reason == "no_target_active" then
			score = score + count * 1
		end
	end

	return score
end

--Ajoute une raison de rejet dans le draft
--Pourquoi: comprendre pourquoi un draft/squad/target est refusé
--Ajoute une raison de rejet au draft courant
--Pourquoi: permettre d'expliquer pourquoi un draft/squad ne passe jamais
function addRejectReason(draftContext, reason)

	if not draftContext then
		return
	end

	if not draftContext.rejectReasons then
		draftContext.rejectReasons = {}
	end

	if not draftContext.rejectCount then
		draftContext.rejectCount = {}
	end

	--CORRECTION (bug 13) : l'ancien code ecrivait ici draftContext.rejectReasons[reason] = true (cle texte),
	--alors que rejectStep() utilise la MEME table comme liste d'entrees {step, reason, data, ...}.
	--Deux usages dans une seule table : risque de collision et de confusion a la lecture. Le compteur
	--rejectCount[reason] ci-dessous suffit a savoir qu'une raison est survenue ; on n'ecrit plus de cle texte dans rejectReasons.

	--compteur détaillé
	if not draftContext.rejectCount[reason] then
		draftContext.rejectCount[reason] = 0
	end

	draftContext.rejectCount[reason] = draftContext.rejectCount[reason] + 1
end

-- Report uniquement des MAIN tasks demandées par joueur
--CORRECTION (bug 12) : cette fonction etait 'local' et n'etait appelee nulle part (PlayerMainTaskFailure restait vide,
--"echecs MAIN demandees" = 0 dans printGeneratorSummary). De plus elle lisait draftContext.draft qui n'existe pas
--(le contexte EST le draft). Elle est maintenant globale, lit les champs reels du contexte (side, unit.type, task)
--et est appelee par ATO_Gen_Main.lua quand une tache MAIN demandee par un joueur n'a pas genere de sortie.
function playerRejectReason(draftContext, reason, rejectReason)

	local draft = nil

	if draftContext and draftContext.side and draftContext.task and (draftContext.unitType or (draftContext.unit and draftContext.unit.type)) then
		draft = {
			side = draftContext.side,
			type = draftContext.unitType or draftContext.unit.type,
			task = draftContext.task,
		}
	end

	if draft and draft.type and draft.task and draft.side then

		local key =
			tostring(draft.side) .. "|" ..
			tostring(draft.type) .. "|" ..
			tostring(draft.task)

		local playerRequest = playerRequestedMainTask[key]

		if playerRequest then

			if not PlayerMainTaskFailure[key] then

				PlayerMainTaskFailure[key] = {
					side = draft.side,
					plane = draft.type,
					task = draft.task,

					totalReject = 0,
					reasons = {},
				}
			end

			local report = PlayerMainTaskFailure[key]

			report.totalReject =
				report.totalReject + 1

			if rejectReason then
				report.reasons[rejectReason] =
					(report.reasons[rejectReason] or 0) + 1
			end
		end
	end
end

--Synthese lisible de l'etat du suivi, a appeler depuis n'importe ou
--(ex: printGeneratorSummary() juste apres la generation) quand on veut savoir
--d'un coup d'oeil si le generateur a produit quelque chose a cette passe.
function printGeneratorSummary()

	local function compte(t)
		if type(t) ~= "table" then return 0 end
		local n = 0
		for _ in pairs(t) do n = n + 1 end
		return n
	end

	print("\n---------- GENERATOR SUMMARY (passe "..tostring(GeneratorPass)..") ----------")
	print(" squads suivis         : "..compte(DraftProgress))
	print(" echecs joueur         : "..compte(PlayerAssignFailure))
	print(" echecs MAIN demandees : "..compte(PlayerMainTaskFailure))
	print(" squads sans escorte   : "..compte(escortRejectReasons))

	local aucunSucces = true
	for _, data in pairs(DraftProgress) do
		if data.success then
			aucunSucces = false
			break
		end
	end

	if aucunSucces then
		print(" !! AUCUN squad n'a atteint l'etape sortie a cette passe.")
	end

	print("--------------------------------------------------------\n")
end


--Enregistre la raison de rejet d'un squad-escorte/support (une seule gardee par squad, la
--premiere rencontree, cf les appels avec "if not escortRejectReasons[...] then").
--sujet      : texte de debug brut (francais, garde pour le rapport FINAL SQUAD REPORT)
--reasonCode : cle optionnelle de RejectReasonInfo, pour un message joueur propre et court
--cause      : donnees brutes optionnelles associees (chiffres, etc.)
function AddEscortRejectReason(squadName, sujet, reasonCode, cause)
	if not escortRejectReasons[squadName] then
		escortRejectReasons[squadName] = {}
	end

	table.insert(escortRejectReasons[squadName], {
		sujet = sujet,
		reasonCode = reasonCode,
		cause = cause,
	})
end

--Cherche le flight du joueur dans l'ATO en cours (comparaison sur le nom d'escadron,
--identique a la logique de ATO_PlayerAssign.lua : flight[f].name == squadron name).
local function FindFlightByName(squadName)

	if not ATO or not squadName then
		return nil
	end

	for _, pack in pairs(ATO) do
		for p = 1, #pack do
			for _, flight in pairs(pack[p]) do
				for f = 1, #flight do
					if flight[f].name == squadName then
						return flight[f]
					end
				end
			end
		end
	end

	return nil
end

--Construit les lignes d'explication pour le joueur solo.
--1) vol genere mais volontairement exclu (CAP/Intercept sans hostile a portee)
--2) sinon, aucun vol genere du tout -> SquadGenerationStatus[squadName].bestReject
--   (circuit rejectStep, dans processEligibleLoadout)
--3) sinon, squad rejete plus tard dans la construction du package -> escortRejectReasons[squadName]
--   (circuit rejectDraft, dans createATO_table -- un point de blocage different du n°2,
--   qui intervient APRES qu'un loadout ait ete juge eligible)
--Style volontairement court/compte-rendu militaire : 1 ligne, ~10-12 mots max.
function ExplainPlayerRejectionSP(squadName)

	local msg = {}

	local flight = FindFlightByName(squadName)

	if flight and flight.playable == true then

		if flight.task == "CAP" and flight.hostileFound == false then
			msg[#msg + 1] = RejectReasonInfo.no_hostile_in_CAP_area.texte
			return msg

		elseif flight.task == "Intercept" and flight.hostileFound == false then
			msg[#msg + 1] = RejectReasonInfo.no_hostile_for_intercept.texte
			return msg

		else
			msg[#msg + 1] =
				"Flight tasked to your squadron ("
				..tostring(flight.task or "?")
				.."), not slotted as playable this pass."
			return msg
		end
	end

	local status = SquadGenerationStatus and SquadGenerationStatus[squadName]

	if status and status.bestReject then

		local bestReject = status.bestReject

		local reasonKey =
			bestReject.dominantReason
			or (bestReject.finalReject and bestReject.finalReject.reason)

		local info = RejectReasonInfo[reasonKey]

		if info then
			msg[#msg + 1] = "Cause: "..info.texte
			return msg
		end
	end

	--rien trouve via rejectStep : on tente le 2e circuit (rejectDraft/createATO_table)
	local escortReason = escortRejectReasons and escortRejectReasons[squadName] and escortRejectReasons[squadName][1]
	local escortInfo = escortReason and escortReason.reasonCode and RejectReasonInfo[escortReason.reasonCode]

	if escortInfo then
		msg[#msg + 1] = "Cause: "..escortInfo.texte
		return msg
	end

	msg[#msg + 1] = "No blocking data logged for your squadron this pass."
	return msg
end

-- ---------------------------------------------------------------- BLOC 1 ----

local playerNoFlightPath = "Debug/PlayerNoFlight.log"

--Liste "cle=valeur" des champs simples d'une table (nombres, textes, booleens), triee.
local function dumpScalars(t)
	if type(t) ~= "table" then
		return tostring(t)
	end

	local parts = {}
	for k, v in pairs(t) do
		local tv = type(v)
		if tv == "number" or tv == "string" or tv == "boolean" then
			parts[#parts + 1] = tostring(k).."="..tostring(v)
		end
	end
	table.sort(parts)

	return table.concat(parts, " | ")
end

--Ecrit dans Debug/PlayerNoFlight.log tout ce que le generateur sait sur l'echec du joueur a cette passe.
--Ne doit JAMAIS faire planter la generation : tout est dans un pcall.
function LogPlayerNoFlight(squadName)

	local ok, err = pcall(function()

		local L = {}
		local function add(txt) L[#L + 1] = txt end

		add("")
		add("================ PASSE "..tostring(GeneratorPass)
			.." | "..os.date("%Y-%m-%d %H:%M:%S")
			.." | escadrille: "..tostring(squadName)
			.." | Daytime: "..tostring(Daytime).." ================")

		--1) le message montre au joueur
		for _, line in ipairs(ExplainPlayerRejectionSP(squadName)) do
			add("Message joueur : "..line)
		end

		--2) type d'avion du joueur (premier echec enregistre, sinon variable globale connue)
		local planeType
		if PlayerAssignFailure and PlayerAssignFailure[1] then
			planeType = PlayerAssignFailure[1].requestedPlane
		end
		planeType = planeType or TypePlanePlayer
		add("Avion joueur : "..tostring(planeType))

		--3) les echecs enregistres (memes lignes que [FAIL] a la console, mais avec tous les details)
		if PlayerAssignFailure and #PlayerAssignFailure > 0 then
			for i, f in ipairs(PlayerAssignFailure) do
				add("Echec "..i.." : draft="..tostring(f.draftId)
					.." etape="..tostring(f.stage)
					.." raison="..tostring(f.reason)
					.." ligne="..tostring(f.line))
				if type(f.details) == "table" and next(f.details) then
					add("   details : "..dumpScalars(f.details))
				end
			end
		else
			add("Echec : aucun echec joueur enregistre (le draft du joueur n'a rien rejete)")
		end

		--4) loadouts connus pour cet avion (cause la plus bete : l'avion n'est pas dans db_loadouts)
		local structurel = false
		if planeType and LoadoutsList then
			local ll = LoadoutsList[planeType]
			if not ll then
				structurel = true
				add("Loadouts : LoadoutsList['"..tostring(planeType).."'] n'existe PAS")
			else
				local tasks = {}
				for task, loadouts in pairs(ll) do
					local n = 0
					if type(loadouts) == "table" then
						for _ in pairs(loadouts) do n = n + 1 end
					end
					tasks[#tasks + 1] = tostring(task).."("..n..")"
				end
				table.sort(tasks)
				add("Loadouts : taches connues = "..table.concat(tasks, ", "))
			end
		end

		--5) avions disponibles pour l'escadrille
		local av = AcftAvail and AcftAvail[squadName]
		if av then
			add("Avions : "..dumpScalars(av))
		else
			add("Avions : AcftAvail ne contient rien pour cette escadrille")
		end

		if av and type(av.prorataTask) == "table" then
			add("Parts par tache : "..dumpScalars(av.prorataTask))
		end
		if av and type(av.prorataUsed) == "table" then
			add("Parts utilisees : "..dumpScalars(av.prorataUsed))
		end

		--6) meilleur rejet retenu pour l'escadrille (circuit rejectStep)
		local st = SquadGenerationStatus and SquadGenerationStatus[squadName]
		if st and st.bestReject then
			local br = st.bestReject
			add("Rejet dominant : "..tostring(br.dominantReason))
			if br.finalReject then
				add("Dernier rejet : etape="..tostring(br.finalReject.step)
					.." raison="..tostring(br.finalReject.reason)
					.." ligne="..tostring(br.finalReject.line)
					.." bloc="..tostring(br.finalReject.bloc))
				if type(br.finalReject.data) == "table" then
					add("   details : "..dumpScalars(br.finalReject.data))
				end
			end
			if type(br.rejectStats) == "table" then
				local stats = {}
				for k, n in pairs(br.rejectStats) do
					stats[#stats + 1] = tostring(k).." x"..tostring(n)
				end
				table.sort(stats)
				add("Compteurs de rejets : "..table.concat(stats, " ; "))
			end
		else
			add("Rejet dominant : aucune donnee (l'escadrille n'a pas ete evaluee, ou a ete ecartee avant tout test)")
		end

		--7) etape la plus avancee atteinte
		local dp = DraftProgress and DraftProgress[squadName]
		if dp then
			add("Etape la plus avancee : "..dumpScalars(dp))
		end

		--8) 2e circuit de rejet (createATO_table)
		local er = escortRejectReasons and escortRejectReasons[squadName]
		if er then
			for _, e in ipairs(er) do
				add("Rejet package : "..tostring(e.sujet)
					.." (code "..tostring(e.reasonCode)..")")
			end
		end

		--9) verdict automatique quand la cause est evidente
		if structurel then
			add("VERDICT : cause STRUCTURELLE (aucun loadout pour cet avion). Le temps qui passe ne change rien, recommencer est inutile.")
		end

		--ecriture : "w" a la toute premiere passe du process, "a" ensuite
		local mode = "a"
		if (GeneratorPass or 1) <= 1 then
			mode = "w"
		end

		local file = io.open(playerNoFlightPath, mode)
		if file then
			file:write(table.concat(L, "\n"))
			file:write("\n")
			file:close()
		end
	end)

	if not ok then
		print("LogPlayerNoFlight : erreur interne ignoree : "..tostring(err))
	end
end


local squadStockPath = "Debug/SquadStock.log"

--Une ligne par escadrille : stock au moment de la generation, parts par tache, avions reellement presents dans l'ATO,
--et si elle a produit un vol. Sert a comprendre pourquoi une passe genere peu d'avions (ex : 25 au lieu de 65).
--"assigned" = avions retires du stock ; "enATO" = avions des vols reellement presents dans l'ATO. Ils devraient etre egaux.
function LogSquadStock()

	local ok, err = pcall(function()

		if not AcftAvail then
			return
		end

		--avions presents dans l'ATO, par escadrille (meme parcours que FindFlightByName)
		local enATO = {}
		local totalATO = 0
		if ATO then
			for _, pack in pairs(ATO) do
				for p = 1, #pack do
					for _, flight in pairs(pack[p]) do
						if type(flight) == "table" then
							for f = 1, #flight do
								local fl = flight[f]
								if type(fl) == "table" and fl.name then
									local n = tonumber(fl.number) or 0
									enATO[fl.name] = (enATO[fl.name] or 0) + n
									totalATO = totalATO + n
								end
							end
						end
					end
				end
			end
		end

		local names = {}
		for name in pairs(AcftAvail) do
			names[#names + 1] = name
		end
		table.sort(names)

		local L = {}
		L[#L + 1] = ""
		L[#L + 1] = "================ PASSE "..tostring(GeneratorPass)
			.." | "..os.date("%Y-%m-%d %H:%M:%S")
			.." | MissionInstance="..tostring(MissionInstance)
			.." | CampTotalTimeH="..tostring(CampTotalTimeH)
			.." ================"

		local nbVol, nbSansVol, totalAssigned = 0, 0, 0

		for _, name in ipairs(names) do

			local a = AcftAvail[name]

			if type(a) == "table" then

				local st = SquadGenerationStatus and SquadGenerationStatus[name]
				local vol = st and (st.mainGenerated or st.supportGenerated)

				if vol then nbVol = nbVol + 1 else nbSansVol = nbSansVol + 1 end

				totalAssigned = totalAssigned + (tonumber(a.assigned) or 0)

				local nbIndispo = 0
				if type(a.unavailable) == "table" then
					nbIndispo = #a.unavailable
				end

				local ligne = name
					.." | vol="..(vol and "OUI" or "non")
					.." | ready="..tostring(a.ready)
					.." serviceable="..tostring(a.serviceable)
					.." indispo="..nbIndispo
					.." available="..tostring(a.available)
					.." assigned="..tostring(a.assigned)
					.." enATO="..tostring(enATO[name] or 0)
					.." unassigned="..tostring(a.unassigned)
					.." | calcule: cycle="..tostring(a.computedAtCycle).." temps="..tostring(a.computedAtTime)

				--ecart entre le stock retire et les avions reellement dans l'ATO
				if (tonumber(a.assigned) or 0) ~= (enATO[name] or 0) then
					ligne = ligne.." | !! ECART assigned/enATO"
				end

				if type(a.prorataTask) == "table" then
					ligne = ligne.." | parts: "..dumpScalars(a.prorataTask)
				end
				if type(a.prorataUsed) == "table" and next(a.prorataUsed) then
					ligne = ligne.." | utilise: "..dumpScalars(a.prorataUsed)
				end

				L[#L + 1] = ligne
			end
		end

		L[#L + 1] = "Escadrilles avec vol: "..nbVol.." | sans vol: "..nbSansVol
		L[#L + 1] = "TOTAL avions assigned (stock retire): "..totalAssigned.." | TOTAL avions dans l'ATO: "..totalATO

		local mode = "a"
		if (GeneratorPass or 1) <= 1 then
			mode = "w"
		end

		local file = io.open(squadStockPath, mode)
		if file then
			file:write(table.concat(L, "\n"))
			file:write("\n")
			file:close()
		end
	end)

	if not ok then
		print("LogSquadStock : erreur interne ignoree : "..tostring(err))
	end
end


--A appeler depuis les lanceurs (BAT_FirstMission / BAT_SkipMission / DEBRIEF_Master) en solo.
function PrintPlayerRejectionSP()

	local squadName = playerInfo and playerInfo.squadBAT

	print("\nNo playable flight could be offered to you this pass.")

	for _, line in ipairs(ExplainPlayerRejectionSP(squadName)) do
		print(line)
	end

	print()

	--trace dans un fichier, quelle que soit la valeur de Debug.debug
	LogPlayerNoFlight(squadName)
end

--Nombre de cibles actives d'une tache (CSAR / SAR) pour un camp, d'apres la targetlist du generateur
local function countActiveTargets(sideName, task)
	local n = 0
	local list = targetlist and targetlist[sideName]
	if type(list) == "table" then
		for _, t in pairs(list) do
			if type(t) == "table" and t.task == task and not t.inactive and t.ATO then
				n = n + 1
			end
		end
	end
	return n
end

--Lignes d'explication pour UN groupe MP non servi (cause comptee par ATO_PlayerAssign + cause reelle du squad)
local function explainGroupFailureMP(failData)

	local lines = {}

	if failData.reason == "insufficient_aircraft" then
		lines[#lines + 1] = "Generated "..tostring(failData.foundAircraft or 0).." / "..tostring(failData.requestedNb or "?").." aircraft."
	else
		local info = RejectReasonInfo[failData.reason]
		if info then
			lines[#lines + 1] = info.texte
		elseif failData.reason then
			lines[#lines + 1] = "Unmapped reason code: "..tostring(failData.reason)
		else
			lines[#lines + 1] = "Cause undetermined."
		end
	end

	local task = failData.requestedTask
	if (task == "CSAR" or task == "SAR") and failData.side and countActiveTargets(failData.side, task) == 0 then
		lines[#lines + 1] = "No active "..task.." target on this side (nobody to rescue)."
	end

	--cause reelle du squad : meilleur rejet retenu par le generateur (SquadGenerationStatus)
	local status = failData.unitName and SquadGenerationStatus and SquadGenerationStatus[failData.unitName]
	local best = status and status.bestReject

	if best and best.dominantReason then

		local info = RejectReasonInfo[best.dominantReason]
		local txt = "Squadron "..tostring(failData.unitName)..": "..(info and info.texte or tostring(best.dominantReason))

		local fr = best.finalReject
		if fr and fr.reason == best.dominantReason and type(fr.data) == "table" then
			if fr.data.toTarget and fr.data.range then
				txt = txt.." (target "..tostring(fr.data.target)..": "..math.floor(fr.data.toTarget / 1000).." km, loadout range "..math.floor(fr.data.range / 1000).." km)"
			elseif fr.data.required and fr.data.maxPossible then
				txt = txt.." (firepower "..math.floor(fr.data.maxPossible).." for "..math.floor(fr.data.required).." required)"
			end
		end

		lines[#lines + 1] = txt
	end

	if failData.sarFallback then
		lines[#lines + 1] = "CSAR was replaced by SAR for this squadron, and the SAR flight was not served either."
	end

	return lines
end

--A appeler depuis les lanceurs en multijoueur.
function PrintPlayerRejectionMP()

	if not (Multi.NbGroup and not PlayerFlight) then
		return
	end

	print("Mission generation failed:\n")
	print("ID  Aircraft     Base                Squadron        Tasks")
	print("----------------------------------------------------------------")

	if not PlayerAssignFailure then
		return
	end

	for _, failData in pairs(PlayerAssignFailure) do

		local line =
			string.format(
				"%-3s %-12s %-19s %-15s %s",
				tostring(failData.id or "?"),
				tostring(failData.requestedPlane or "---"),
				tostring(failData.baseShort or "---"),
				tostring(failData.squadronShort or "---"),
				tostring(failData.generatedTasksShort or "---")
			)

		print(line)

		if failData.satisfied then
			print(" -> OK")
		else
			for _, text in ipairs(explainGroupFailureMP(failData)) do
				print(" -> "..text)
			end

			if failData.debugReason then
				print("    -> "..tostring(failData.debugReason))
			end
		end

		print()
	end

	CheckAssignments()
end

