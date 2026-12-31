--ATO_Gen_60_Package.lua
--Sous-module de ATO_Gen_Main.lua : transformation des drafts en packages de l'ATO (createATO_table : assignation des avions, des supports, des vols ; rejectDraft, validSupportIterator)
--Charge par ATO_Gen_Main.lua (Include) a la place ou le bloc se trouvait. Texte deplace tel quel ;
--seul changement : createATO_table est devenue globale (etait 'local' dans l'ancien fichier, mais Main l'appelle). rejectDraft et validSupportIterator restent locales a ce fichier.
--Ce fichier utilise les globales debuGenTxt, denom_NeDonnePasTOUT, multipackByTargetName, status_counter_ATO definies dans ATO_Gen_Main.lua AVANT cet Include, et cree la globale ATO.
-------------------------------------------------------------------------------------------------------
--MP_COMPLEMENT desactive : en multijoueur, plus aucun vol IA de la meme tache n'est ajoute au package des clients (voir MP_COMPLEMENT plus bas).
--1.21.143 : MULTIPACK_SURPLUS (2e mecanisme, voir MultipackSecondChance) : un squad sans aucun vol principal peut prendre une cible deja servie (nbPack <= 0), dans la limite de MULTIPACK_SURPLUS_MAX packages par cible.
--1.21.142 : MINSCORE_START (etape 2a du minscore adaptatif, voir MinscoreStartAdjust) : a la 1re mission, vols bas / helicos sans SAM ni AAA connu = minscore ignore ;
--           les autres vols = minscore divise par MINSCORE_START_DIV, qui remonte jusqu'a la normale en MINSCORE_START_MISSIONS missions. MINSCORE_START = false desactive tout.
--1.21.141 : MP_CIBLE_RESERVEE (pas de package IA classique sur la cible MP), complement hors plafond prorata, candidats complement = drafts sans vol cree.
--1.21.140 : trace MP (MpTrace, voir ATO_Gen_30_Sorties.lua) : decision de chaque draft sur la cible MP, vols crees, complements.
--1.21.138 : MP (client) + complement IA. Chercher "MP_SERVED" et "MP_COMPLEMENT" pour retrouver les modifications.
--  - MP_SERVED : un squad MP n'est servi qu'UNE fois par cible/tache (le draft de meilleur score gagne), jusqu'au nombre demande par le joueur
--    (avant : 1 draft par loadout x variante de route = 3 vols de 4 pour une demande de 4).
--  - MP_COMPLEMENT : si le nombre MP est inferieur au besoin de la cible, des avions IA completent le package
--    (meme squad d'abord, puis les autres squads), dans la limite du stock et de la part par tache.
--  - MP_NO_STRIKE_SUPPORT : plus de vol "Strike" de support (+4 avions) sur un vol principal MP (cause des 4 avions en trop).
--  - MP_IGNORE_STOCK (defini dans ATO_Gen_30_Sorties.lua) : le nombre demande par le client n'est plus limite par le stock.
MP_NEED_RATIO = MP_NEED_RATIO or 0.5		--besoin d'une cible en firepower pour un MP : min + (max - min) * ratio (0 = min, 1 = max)
MP_COMPLEMENT_TASKS = MP_COMPLEMENT_TASKS or { ["Strike"] = true, ["Anti-ship Strike"] = true, ["Runway Attack"] = true }	--taches ou l'IA complete le MP (sert aussi a MP_CIBLE_RESERVEE et MP_NO_STRIKE_SUPPORT)

--MP_COMPLEMENT : ajout de vols IA de la MEME tache dans le package des clients quand ils n'apportent pas assez de firepower.
--Pourquoi false : en multijoueur, le package des clients ne doit contenir que les clients pour la tache principale
--(constate : 4 F100 + 4 F clients en Strike -> +4 F100 IA et +2 A4 IA en Strike, ajoutes apres le 1er vol client, avant meme que le 2e type client rejoigne le package).
--Les supports IA (Escort, Escort Jammer, SEAD...) ne sont pas concernes. Les avions IA non pris restent disponibles pour les autres drafts.
--true = retour au comportement d'avant.
if MP_COMPLEMENT == nil then MP_COMPLEMENT = false end

--MINSCORE_START : minscore allege en debut de campagne (etape 2a ; la suite, etape 2b, utilisera camp.lossZones)
--Pourquoi: a la 1re mission le retour d'experience n'existe pas encore ; un minscore plein bloque des vols (ex: Mi-24P rouges, menace aerienne elevee) qui n'approchent aucun SAM / AAA connu.
--A ajuster ici, sans toucher au reste du fichier. Rien dans conf_mod.
if MINSCORE_START == nil then MINSCORE_START = true end		--false = aucun effet (comportement d'avant)
MINSCORE_START_DIV = MINSCORE_START_DIV or 4				--minscore divise par ce nombre a la 1re mission (4 = quart du seuil)
MINSCORE_START_MISSIONS = MINSCORE_START_MISSIONS or 4		--a la mission numero MINSCORE_START_MISSIONS, le minscore est de nouveau plein (remontee par paliers egaux)
MINSCORE_LOW_ALT = MINSCORE_LOW_ALT or 500					--m : un avion dont l'altitude de croisiere (hCruise) est <= a cette valeur est un "vol bas" (les helicos le sont toujours)
MINSCORE_GROUND_BASE = MINSCORE_GROUND_BASE or 0.5			--menace sol d'une route qui ne croise aucun SAM / AAA connu (valeur de base de draft.threatsGround)
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START ATO_Gen_60_Package.lua =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

local function rejectDraft(draft, sujet, cause, line, reasonCode)
	local tabRejected = {}
	tabRejected["sujet"] = sujet
	tabRejected["cause"] = cause
	tabRejected["ligne"] = line --SafeGetLine()

	table.insert(draft["rejected"], tabRejected)
	if HO_TRACE and HumainOnlyUnit(HoUnit(draft.name)) then
		HoLog("  DRAFT_REJETE_C id="..tostring(draft.id).." squad="..tostring(draft.name).." task="..tostring(draft.task).." cible="..tostring(draft.target_name).." code="..tostring(reasonCode).." sujet="..tostring(sujet))
	end

	--Pourquoi: rejectDraft (ici, dans createATO_table) et rejectStep/bestReject (dans processEligibleLoadout)
	--sont deux systèmes de suivi séparés qui ne communiquaient pas entre eux : un squad pouvait traverser
	--tout le pipeline avec succès puis être rejeté ICI (menace trop importante, firepower insuffisant, etc.)
	--sans que ça remonte nulle part dans le rapport final. On les raccroche au même wagon.
	--reasonCode (optionnel) : code court exploitable par ExplainPlayerRejectionSP (ATO_Gen_00_Debug.lua)
	--pour donner un message joueur propre, plutot que le texte de debug brut "sujet".
	if draft.name and not escortRejectReasons[draft.name] then
		AddEscortRejectReason(draft.name, tostring(sujet), reasonCode, cause)
	end

end

local function validSupportIterator(arg_supportTable, arg_dispoTmp)

	local result = {}

	for supportTask, supports in pairs(arg_supportTable) do

		if type(supports) == "table" then

			for supportName, support in pairs(supports) do

				if type(support) == "table"
				and support.name
				and support.number
				and arg_dispoTmp[support.name]
				and arg_dispoTmp[support.name].unassigned ~= nil then

					result[#result + 1] = {
						supportTask = supportTask,
						supportName = supportName,
						support = support,
					}
				end
			end
		end
	end

	return result
end

--=====================================================================================================
--MP_OVERDRIVE : POINT UNIQUE (a chercher ce mot pour retrouver tout ce qui concerne le forcage MP)
--=====================================================================================================
--Pourquoi: la part par tache (AcftAvail[squad].prorataTask, calculee par allocateAircraftByTask a partir de
--tasksCoef) sert a repartir equitablement le stock d'un squad entre les vols de l'IA. Un vol demande par un
--JOUEUR en multijoueur ne doit JAMAIS etre limite par cette part : le joueur a demande N avions, et si le
--generateur en fournit moins, AllCoopPossible = false et toute la generation est annulee puis relancee
--(constate : F-4E-45MC Escort demande 4, part Escort du 421st TFS = 2 sur 10 -> "Generated 2 / 4 aircraft").
--
--Retourne true si le vol (arg_Role / arg_Entry) est une demande multijoueur a forcer :
--  - role "main"   : le draft est le vol principal demande par le client (draft.main_overideMP),
--                    ou un vol Transport d'un squad declare MP Transport (cible airlift differente de la cible MP)
--  - role support  : l'entree de support a ete demandee par le client (arg_Entry.overideMP_B) ET le squad est
--                    bien declare dans multiPlaneSet pour CETTE tache de support. (La 2eme condition evite une
--                    fuite : overideMP_B est calcule dans ATO_Gen_Main.lua hors de la boucle des taches de
--                    support, il peut donc rester vrai pour une autre tache du meme squad.)
--
--Effets quand true (voir createATO_table) :
--  1) aucun plafonnement par prorataTask (draft-level + addFlight) ;
--  2) les avions pris SONT COMPTES dans prorataUsed : la part restante de l'IA sur cette tache diminue,
--     donc le MP est servi en premier et l'IA se partage le reste (pas de double distribution) ;
--  3) la limite reste le STOCK REEL (AcftAvail[squad].unassigned) : on ne cree jamais d'avion.

-- ---------------------------------------------------------------- BLOC 1 ----

--Mettre a false pour revenir au comportement d'avant (le joueur solo est plafonne par la part de sa tache)
if SP_PLAYER_IGNORE_PRORATA == nil then SP_PLAYER_IGNORE_PRORATA = true end

local function MP_Overdrive(side, draft, arg_Role, arg_Entry)

	if arg_Role == "main" then
		if draft.main_overideMP then
			return true
		end
		--Transport MP : la cible airlift n'est jamais la cible MP choisie (Multi.Target = cible Strike/CSAR), donc draft.main_overideMP
		--reste faux. Le groupe MP Transport est pourtant bien declare dans multiPlaneSet : on le force aussi (constate : C-130J demande 4, vol genere 2 ou 3).
		if draft.task == "Transport" and getMultiPlaneTask(side, draft.name, draft.type, "Transport") then
			return true
		end
		--SOLO : les drafts de l'escadrille du joueur ne sont pas plafonnes par la part par tache.
		--Le stock reel (AcftAvail[squad].unassigned) reste la limite, et les avions pris sont comptes dans prorataUsed
		--(meme effet que le multijoueur : le joueur est servi en premier, l'IA se partage le reste).
		if SP_PLAYER_IGNORE_PRORATA and SinglePlayer and isPlayerRelatedDraft(draft) then
			return true
		end
		return false
	end

	if arg_Entry and arg_Entry.overideMP_B and getMultiPlaneTask(side, arg_Entry.name, arg_Entry.type, arg_Role) then
		return true
	end

	return false
end


--=====================================================================================================
--MULTIPACK_SURPLUS (2e mecanisme) : un squad qui n'a encore aucun vol principal peut rejoindre une cible deja servie
--=====================================================================================================
--Pourquoi: nbPack (1 par defaut) bloque tout nouveau package sur une cible deja prise. Un squad dont toutes les cibles sont prises par d'autres
--(ex: Mi-24P rouges, cibles 1-1 / 1-2 prises par un MiG-27K et un Su-25) ne vole alors jamais ("MultiPACKAGE A 0").
--Regle : si MULTIPACK_SURPLUS est actif, la tache du draft est dans MULTIPACK_SURPLUS_TASKS, le squad n'a AUCUN vol principal dans l'ATO,
--et la cible a recu moins de MULTIPACK_SURPLUS_MAX packages au total, le draft est autorise malgre nbPack <= 0.
--Les constantes MULTIPACK_SURPLUS, MULTIPACK_SURPLUS_MAX, MULTIPACK_SURPLUS_TASKS sont definies dans ATO_Gen_Main.lua (valeurs par defaut ici si absentes).
local multipackExtraByTarget = {}		--packages deja crees au-dela de nbPack, par cible (remis a zero a chaque passage du fichier)

local function SquadHasMainFlight(side, squadName)
	for _, pack in ipairs(ATO[side] or {}) do
		for _, flight in ipairs(pack.main or {}) do
			if flight.name == squadName then return true end
		end
	end
	return false
end

--true si ce draft peut creer un package malgre nbPack <= 0
local function MultipackSecondChance(side, draft)

	if MULTIPACK_SURPLUS == false then return false end

	local tasks = MULTIPACK_SURPLUS_TASKS or { ["Strike"] = true, ["Anti-ship Strike"] = true, ["Runway Attack"] = true }
	if not tasks[draft.task] then return false end

	local max = MULTIPACK_SURPLUS_MAX or 3
	local extra = multipackExtraByTarget[draft.target_name] or 0
	if extra >= max - 1 then return false end

	if SquadHasMainFlight(side, draft.name) then return false end

	if Debug.debug then
		debugLog(draft.id.." AtoG MULTIPACK_SURPLUS_2 squad sans vol principal : cible deja servie acceptee ("..tostring(draft.target_name)..", extra "..extra.."/"..(max - 1)..")")
	end

	return true
end

--=====================================================================================================
--MINSCORE_START : minscore allege en debut de campagne (etape 2a du minscore adaptatif)
--=====================================================================================================
--Appelee une fois par draft dans createATO_table, juste apres la reduction par tentative (MissionInstance).
--Modifie draft.loadout.minscore (copie propre au draft : buildDraftSorties fait DeepCopy du loadout, aucun effet sur les autres drafts).
--
--1) 1re mission seulement, vol bas (helico, ou hCruise <= MINSCORE_LOW_ALT) ET aucune menace sol connue sur la route
--   (draft.threatsGround <= MINSCORE_GROUND_BASE) : minscore ignore (nil). La menace aerienne ne compte pas.
--2) tous les autres vols : minscore * facteur, avec facteur = 1/MINSCORE_START_DIV a la mission 1, qui remonte par paliers egaux
--   jusqu'a 1 a la mission MINSCORE_START_MISSIONS (DIV 4 et MISSIONS 4 : 1/4, 1/2, 3/4, 1).
--Numero de mission : 1 si Firstmission_flag (generation par BAT_FirstMission), sinon camp.mission.
--Journal (Debug.debug) : une ligne seulement quand le draft AURAIT ete refuse sans cet assouplissement (score < minscore d'avant).
local function MinscoreStartAdjust(draft)

	if not MINSCORE_START then return end

	local loadout = draft.loadout
	if not loadout or not loadout.minscore then return end

	local missionN = 1
	if not Firstmission_flag then
		missionN = (camp and tonumber(camp.mission)) or 1
	end

	local before = loadout.minscore

	--1) 1re mission : vol bas sans menace sol connue
	if missionN <= 1 then

		local hCruise = loadout.hCruise or (Data_divers and Data_divers[draft.type] and Data_divers[draft.type].hCruise)
		local isHeli = (IsHelicopter and IsHelicopter[draft.type] ~= nil) or false
		local lowFlight = isHeli or (tonumber(hCruise) ~= nil and tonumber(hCruise) <= MINSCORE_LOW_ALT)
		local noKnownGround = (tonumber(draft.threatsGround) or 0) <= MINSCORE_GROUND_BASE + 0.01

		if lowFlight and noKnownGround then
			loadout.minscore = nil

			if Debug.debug and draft.score < before then
				debugLog(draft.id.." MINSCORE_START mission "..tostring(missionN).." vol bas sans SAM/AAA connu : minscore "..tostring(before).." ignore"
					.." | score: "..tostring(draft.score).." type: "..tostring(draft.type).." hCruise: "..tostring(hCruise)
					.." heli: "..tostring(isHeli).." threatsGround: "..tostring(draft.threatsGround))
			end
			return
		end
	end

	--2) minscore allege, qui remonte avec les missions
	local div = tonumber(MINSCORE_START_DIV) or 1
	if div <= 1 then return end

	local nbMissions = tonumber(MINSCORE_START_MISSIONS) or 1
	local factor = 1

	if nbMissions > 1 then
		factor = 1 / div + (missionN - 1) * (1 - 1 / div) / (nbMissions - 1)
	elseif missionN <= 1 then
		factor = 1 / div
	end

	if factor >= 1 then return end
	if factor < 1 / div then factor = 1 / div end

	loadout.minscore = before * factor

	if Debug.debug and draft.score < before then
		debugLog(draft.id.." MINSCORE_START mission "..tostring(missionN).." minscore "..tostring(before).." -> "..tostring(loadout.minscore)
			.." (facteur "..tostring(factor)..") | score: "..tostring(draft.score).." type: "..tostring(draft.type)
			.." threatsGround: "..tostring(draft.threatsGround))
	end
end

--table to store the final ATO
ATO = {
	blue = {},
	red = {}
}

--assign draft sorties to ATO and build packages/flights
--MP_SAME_PACK : numero de package deja cree pour un vol principal MP, par camp + cible + tache
--(2e type d'appareil sur la meme cible MP -> meme package, donc memes frequences radio)
local mpPackByTarget = {}
local mpServed = {}		--MP_SERVED : avions deja servis par cle side|squad|type|tache|cible
local mpTargetFp = {}		--MP_COMPLEMENT : firepower deja apportee (client + IA) par cle side|cible|tache

function createATO_table(draftPriority)
	for side, drafts in pairs(draftPriority) do
		if drafts and drafts ~= nil then
			if Multi and Multi.Target and Multi.Target[side] then
				MpTrace("=== createATO_table side="..tostring(side).." cible MP="..tostring(Multi.Target[side]).." nb drafts dans ce tour="..tostring(#drafts))
			end

			for draftN, draft in pairs(drafts) do							--iterate through all draft sorties beginning with the highest scored

				if MemTick then MemTick("C draft") end
				draft.mpSeen = true		--MP_COMPLEMENT : ce draft a deja ete traite (ne peut plus servir de complement)

				local override_MP_C = false

				-- if draft.overideMP_B and draft.main_overideMP then
				if draft.overideMP_B then
					override_MP_C = true
				end

				local isDebugModeC =

					Debug.Generator.affiche
					and string.find(Debug.Generator.chapter, "C")
					and (
						(
							Debug.Generator.SpySquad
							and Debug.Generator.SpySquad == draft.name
							and Debug.Generator.SpyTask == draft.task
						)
						or (
							not Debug.Generator.SpySquad
							and (
								Debug.Generator.SpyTask == draft.task
								or (Debug.Generator.SpyTarget and Debug.Generator.SpyTarget == draft.target_name)
							)
						)
					)

				if isDebugModeC then
					debugLog(draft.id.." AtoG passe C_00 "..draft.type.." "..draft.task.." "..draft.score)
				end

				--diminue le minscore en fonction du nombre de tentative de generation de mission
				--evite un blocage de generation
				if draft.loadout.minscore and MissionInstance >= 2 then
					draft.loadout.minscore = draft.loadout.minscore / ((MissionInstance )/10 +1)
				end

				--MINSCORE_START (etape 2a) : minscore allege / ignore en debut de campagne (voir MinscoreStartAdjust plus haut)
				MinscoreStartAdjust(draft)

				--Pourquoi: si les escortes demandées sont là, en quantité demandée, on descend le minscore
				--pour autoriser la création du flight malgré une menace élevée. Reglage: ESCORT_MINSCORE_DISCOUNT (en tête de fichier).
				--Version un-seul-package : additionne la couverture sur toutes les tâches de support du draft
				--(Escort, SEAD, Escort Jammer, ...), pas seulement une.
				if draft.loadout.minscore and draft.support then

					local totalRequested = 0
					local totalAssigned = 0

					for sptTaskName, supportData in pairs(draft.support) do
						if type(supportData) == "table" and supportData["escort_max"] and supportData["escort_max"] > 0 then
							totalRequested = totalRequested + supportData["escort_max"]
							totalAssigned = totalAssigned + (supportData["NbTotalSupport"] or 0)
						end
					end

					if totalRequested > 0 then

						local escortCoverage = math.min(1, totalAssigned / totalRequested)

						draft.loadout.minscore = draft.loadout.minscore * (1 - ESCORT_MINSCORE_DISCOUNT * escortCoverage)

						if isDebugModeC then
							debugLog(draft.id.." AtoG passe C_00b escort coverage: "..tostring(totalAssigned).."/"..tostring(totalRequested)
								.." ("..tostring(math.floor(escortCoverage * 100)).."%) minscore ajusté: "..tostring(draft.loadout.minscore))
						end
					end
				end

				--MP_SERVED : combien d'avions le joueur a demande pour ce squad + type + tache, et combien sont deja servis.
				--Les drafts MP du meme squad sur la meme cible (un par loadout / variante de route) arrivent tries par score :
				--le premier accepte consomme la demande, les suivants sont ecartes.
				local mpKey = nil
				local mpRemainingReq = nil
				local mpAlreadyServed = false
				if draft.main_overideMP and not draft.mpConsumed then
					mpKey = tostring(side).."|"..tostring(draft.name).."|"..tostring(draft.type).."|"..tostring(draft.task).."|"..tostring(draft.target_name)
					local mpRequestedTotal = getMultiRequestedNb(side, draft.name, draft.type, draft.task, getMultiPlane(side, draft.name, draft.type))
					if mpRequestedTotal <= 0 then mpRequestedTotal = draft.number end
					mpRemainingReq = mpRequestedTotal - (mpServed[mpKey] or 0)
					if mpRemainingReq <= 0 then mpAlreadyServed = true end
				end

				if MpIsTarget(side, draft.target_name) then
					MpTrace("ATO_DRAFT id="..tostring(draft.id).." squad="..tostring(draft.name).." type="..tostring(draft.type).." task="..tostring(draft.task)
						.." loadout="..tostring(draft.loadout and draft.loadout.name).." score="..tostring(draft.score).." number="..tostring(draft.number)
						.." main_overideMP="..tostring(draft.main_overideMP).." overideMP_B="..tostring(draft.overideMP_B)
						.." mpKey="..tostring(mpKey).." deja_servi="..tostring(mpKey and mpServed[mpKey] or 0).." reste_demande="..tostring(mpRemainingReq)
						.." mpAlreadyServed="..tostring(mpAlreadyServed).." mpConsumed="..tostring(draft.mpConsumed)
						.." nbPack="..tostring(multipackByTargetName[draft.target_name] and multipackByTargetName[draft.target_name]["nbPack"])
						.." supports=["..MpTraceSupports(draft).."]")
				end

				--MP_CIBLE_RESERVEE : sur la cible choisie en multijoueur, pour une tache d'attaque, seul le package MP (+ son complement IA)
				--est cree. Les drafts IA classiques (score gonfle par les supports client) ne creent pas un 2e package.
				local mpReservedTarget = (not draft.main_overideMP) and (not draft.mpConsumed)
					and MP_COMPLEMENT_TASKS[draft.task] and MpIsTarget(side, draft.target_name)

				if draft.mpConsumed then
					--MP_COMPLEMENT : ce draft a deja fourni des avions IA au package MP de sa cible
				elseif mpReservedTarget then
					table.insert(draft["rejected"], {
						sujet = draft.id.." MP_CIBLE_RESERVEE (la cible est servie par la demande MP + complement IA)",
						cause = { tostring(draft.target_name) },
						ligne = SafeGetLine(),
					})
				elseif mpAlreadyServed then
					table.insert(draft["rejected"], {
						sujet = draft.id.." MP DEJA SERVI (un seul vol par squad/tache/cible pour la demande du joueur)",
						cause = { tostring(mpKey) },
						ligne = SafeGetLine(),
					})
				else
				if draft.loadout.minscore == nil or draft.score >= draft.loadout.minscore then					--draft sortie has no minimum score requirement or minimum score requirement is satisified

					-- if draft.multipack > 0 then											--target does not have a requirment for a specific number of packages, or still needs more packages
					--MP_MULTI_TYPE : un vol principal demande par un joueur (main_overideMP) n'est pas limite par le nombre de packages de la cible
					--(sinon le 2e type d'helico CSAR sur la meme cible est rejete : nbPack tombe a 0 apres le 1er package).
					--Les drafts IA restent bloques une fois la cible servie (nbPack <= 0).
					local multipackSecond = false
					if multipackByTargetName[draft.target_name]["nbPack"] <= 0 and not draft.main_overideMP then
						multipackSecond = MultipackSecondChance(side, draft)
					end

					if multipackByTargetName[draft.target_name]["nbPack"] > 0 or draft.main_overideMP or multipackSecond then

						if draft.target.firepower.max > 0 and draft.target.firepower.max >= draft.target.firepower.min then	--the target of this draft sortie must have a need for firepower above the minimum firepower threshold
							local available_Main = AcftAvail[draft.name].unassigned											--shortcut for available aircraft for this draft sortie

							--Pourquoi: available_Main ne reflétait que le pool GLOBAL du squad, jamais la part PAR TACHE
							--(prorataTask) -- résultat: un squad pouvait être accepté pour bien plus de packages "Strike"
							--que sa part réellement allouée, tant que le pool global (partagé avec CAP/Escort/...)
							--n'était pas totalement à sec. On clampe donc ici, AVANT toute décision d'accepter le
							--draft, pas seulement au moment de l'assignation réelle dans addFlight.
							--MP_OVERDRIVE (ex bug 16) : un vol principal demande par un joueur en multijoueur n'est pas limite par la part
							--par tache (voir MP_Overdrive plus haut).
							if AcftAvail[draft.name].prorataTask and AcftAvail[draft.name].prorataTask[draft.task] ~= nil and not MP_Overdrive(side, draft, "main", draft) then

								local usedForTask = (AcftAvail[draft.name].prorataUsed and AcftAvail[draft.name].prorataUsed[draft.task]) or 0
								--math.max : les avions MP comptes dans prorataUsed (MP_Overdrive) peuvent depasser la part -> jamais negatif
								local capRemaining = math.max(0, AcftAvail[draft.name].prorataTask[draft.task] - usedForTask)

								if capRemaining < available_Main then
									available_Main = capRemaining
								end
							end

							local request_Main_Nb = draft.number -- copie locale de travail pour éviter de modifier le draft original et provoquer des effets de bord entre validations

							local passPackmax_C
							if draft.target.firepower and draft.target.firepower.packmax and draft.target.firepower.packmax > 1 then
								if available_Main >= draft.number then
									passPackmax_C = true
								end
							end

							--enough aircraft are available to satisfy minimum firepower requirement for target
							-- if (available * draft.loadout.firepower >= draft.target.firepower.min and draft.number * draft.loadout.firepower >= draft.target.firepower.min) or passPackmax_C then
							local firepowerPackOK = (available_Main * draft.loadout.firepower >= draft.target.firepower.min ) or passPackmax_C or (MP_IGNORE_STOCK and draft.main_overideMP)

							--mode degrade : a partir de la 5e tentative infructueuse, on ignore ce manque de
							--firepower pour le draft du joueur plutot que de ne rien lui proposer (cf
							--RelaxGeneration, ATO_Gen_00_Debug.lua). available_Main > 0 : il reste au
							--moins un avion, on ne fabrique pas d'avion a partir de rien.
							if not firepowerPackOK and RelaxGeneration and isPlayerRelatedDraft(draft) and available_Main > 0 then

								recordRelaxedLimit(draft.name, "firepower", {
									required = draft.target.firepower.min,
									maxPossible = math.floor(available_Main * draft.loadout.firepower),
									target = draft.target_name,
									loadout = draft.loadout.name,
								})

								firepowerPackOK = true
							end

							if firepowerPackOK then

								--if the target has a minimum package number requirement, sufficient aircraft are available from this unit to satisfy it
								local firepowerPackMultiOK =
									draft.target.firepower.packmin == nil
									or available_Main * draft.loadout.firepower >= (draft.target.firepower.packmin - 1) * draft.target.firepower.max + draft.target.firepower.min
									or (MP_IGNORE_STOCK and draft.main_overideMP)

								if not firepowerPackMultiOK and RelaxGeneration and isPlayerRelatedDraft(draft) and available_Main > 0 then

									recordRelaxedLimit(draft.name, "firepower", {
										required = (draft.target.firepower.packmin - 1) * draft.target.firepower.max + draft.target.firepower.min,
										maxPossible = math.floor(available_Main * draft.loadout.firepower),
										target = draft.target_name,
										loadout = draft.loadout.name,
									})

									firepowerPackMultiOK = true
								end

								if firepowerPackMultiOK then

									local limitMP = true   --TODO a revoir, semble inutile

									local mpTask_Check = getMultiPlaneTask(side, draft.name, draft.type, draft.task)

									if isDebugModeC and mpTask_Check then
										debugLog(draft.id.." AtoG passe C_00_b  ".." "..draft.type
											.." available: "..tostring(available_Main)
											.." < NbPlane? ".. tostring(multiPlaneSet[side][draft.type][draft.name].NbPlane)
											.." main_overideMP?: "..tostring(draft.main_overideMP)
											.." overideMP_B?: "..tostring(draft.overideMP_B))
									end

									if (draft.flights == nil or draft.number <= available_Main or draft.main_overideMP or passPackmax_C) and limitMP then									--for targets with station time (multiple flights), continue only if sufficient aircraft are availabe. Additional lower scored sorties with less airctaft required will come later

										if request_Main_Nb > available_Main and not draft.main_overideMP then

											request_Main_Nb = available_Main

											if isDebugModeC then
												debugLog(draft.id.." AtoG passe C_00_c requestedNumber "..tostring(request_Main_Nb))
											end

										end

										--check if there are enough supports available if supports are required
										--MP_SERVED : jamais plus que ce que le joueur a demande (et pas encore servi)
										if mpRemainingReq and request_Main_Nb > mpRemainingReq then
											request_Main_Nb = mpRemainingReq
										end

										local support_available = true
										local need = {}																								--collect the total number of aircraft needed from each unit to complete the package
										need[draft.name] = request_Main_Nb
										local avail = {}																							--collect the maximal number of available aircraft from this unit (biggest number of all tasks)
										avail[draft.name] = AcftAvail[draft.name].unassigned

										--en fonction du learning des missions passé, interdit une mission si les task support ne sont pas present

										local tempInfo = " AtoG NbTotPlanePerTask CALCUL"
										local draft_availability = DeepCopy(AcftAvail)
										if camp.newTaskPerTarget then
											for tableTargetName, targetTask in pairs(camp.newTaskPerTarget) do
												if tableTargetName == draft.target_name and targetTask.tasks then

													for taskLearning, value in pairs(targetTask.tasks) do

														local nbTotPlanePerTask = 0

														for supportTask, supportPart in pairs(draft.support) do

															if supportTask == taskLearning then
																--avant d'interdire, on regarde si un squad possede la capacité du task
																local taskRequireInSide
																for squadN, squad in pairs(oob_air[side]) do
																	if not squad.inactive then
																		for task, taskValue in pairs(squad.tasks) do
																			if taskValue and task == taskLearning then
																				taskRequireInSide = true
																				break
																			end

																		end
																	end
																	if taskRequireInSide then break end
																end

																if taskRequireInSide and type(supportPart) == "table" then
																	for _plane, support in pairs(supportPart) do

																		if type(support) == "table" and draft_availability[support.name] then

																			if support.overideMP_B then
																				nbTotPlanePerTask = 9999
																			else

																				--enleve le nombre de plane du main si le meme type de plane est compté pour le support
																				tempInfo = tempInfo .."\n"..tostring(draft.name).." ==? "..tostring(support.name)
																				if draft.name == support.name then
																					draft_availability[support.name].unassigned = draft_availability[support.name].unassigned - draft.number
																					tempInfo = tempInfo .."\n AtoG NbTotPlanePerTask AA "..supportTask.." ".._plane.." "..support.name.." Need "..draft.number.." Dispo: "..draft_availability[support.name].unassigned
																				end

																				draft_availability[support.name].unassigned = draft_availability[support.name].unassigned - support.number

																				tempInfo = tempInfo .."\n AtoG NbTotPlanePerTask BB "..supportTask.." ".._plane.." "..support.name.." Need "..support.number.." Dispo: "..draft_availability[support.name].unassigned

																				if draft_availability[support.name].unassigned >= 0 then
																					nbTotPlanePerTask = nbTotPlanePerTask + support.number

																					tempInfo = tempInfo .."\nAtoG NbTotPlanePerTask CC "..supportTask.." NbTotPlanePerTask: "..nbTotPlanePerTask
																				end
																			end
																		end
																	end
																end
																if taskRequireInSide and nbTotPlanePerTask < 2 and not draft.overideMP_B then
																	support_available = false

																	tempInfo = tempInfo .."\nAtoG NbTotPlanePerTask REJETE DD "

																	local tabRejected = {}
																	tabRejected["sujet"]  = draft.id.." "..supportTask.." newTaskPerTarget  AVION TOTAL SUPPORT INSUFFISANT NbTotPlanePerTask <= 0 "
																	tabRejected["cause"] = { [1] = nbTotPlanePerTask, [2] = "newTaskPerTarget", }
																	-- tabRejected["ligne"]  = debug.getinfo(1).currentline
																	tabRejected["ligne"]  = SafeGetLine()
																	table.insert(draft["rejected"], tabRejected)
																end

															end

														end
													end
												end
											end
										end

										if isDebugModeC then
											debugLog(draft.id.." "..tempInfo)
										end

										--TODO bizarre, il s agit du nb d'avion du main, pas du support
										for unitname,_ in pairs(need) do
											if need[unitname] > avail[unitname] and not (MP_IGNORE_STOCK and draft.main_overideMP) then										--more aircraft are needed from this unit across all package tasks than are available
												support_available = false																			--not enough support available
												local tabRejected = {}
												tabRejected["sujet"]  = draft.id.." type: "..draft.type.." AVION SUPPORT?Main? INSUFFISANT()support_available if need[unitname] > avail[unitname]"
												tabRejected["cause"] = { tostring(need[unitname]), tostring(avail[unitname]) }
												tabRejected["ligne"]  = SafeGetLine()
												table.insert(draft["rejected"], tabRejected)
											end
										end

										--[[ debut du strikeOnlyWithEscorte pur]]--

										-- ATO_G_adjustment01 escort mandatory or not
										-- regarde uniquement pour les bombardiers necessitant une escorte

										if mission_ini.strikeOnlyWithEscorte and not draft.loadout.self_escort then
											if (db_loadouts[draft.type]["Anti-ship Strike"] or db_loadouts[draft.type]["Strike"])  then
												-- local break_loop = false
												for squadN, squad in pairs(oob_air[side]) do

													if isDebugModeC then
														debugLog(draft.id.." ".." AtoG III passe SWE _01 "..draft.type.." "..squad.type)
													end

													if squad.tasks then
														if draft.main_overideMP or ((squad.tasks["Anti-ship Strike"]  or squad.tasks["Strike"] ) and squad.type == draft.type) then
															local needSupport = {}																				--collect the total number of aircraft needed from each unit to complete the package							--number of main body aircraft
															local availSupport = {}																				--collect the maximal number of available aircraft from this unit (biggest number of all tasks)

															if not needSupport[draft.name] then needSupport[draft.name] = 0 end
															if not availSupport[draft.name] then availSupport[draft.name] = 0 end

															-- needSupport[draft.name] = request_Main_Nb

															--TODO comment ça marche? ça a l'air inutile....
															availSupport[draft.name] =  AcftAvail[draft.name].unassigned

															for _p,_support in pairs(draft.support) do													--iterate through support in draft sortie
																if 	type(_support) == "table" then
																	for _a,support in pairs(_support) do
																		if 	type(support) == "table" then

																			if not needSupport[support.name] then needSupport[support.name] = 0 end
																			if not availSupport[support.name] then availSupport[support.name] = 0 end

																			needSupport[support.name] =  needSupport[support.name] + support.number												--add number of support aircraft from same unit
																			availSupport[support.name] =  AcftAvail[support.name].unassigned

																		end
																	end
																end
															end

															-- --TODO encore utile ça?
															-- for Sname,_ in pairs(needSupport) do
															-- 	if needSupport[Sname] - (needSupport[Sname] * 0.25)  > availSupport[Sname] then

															-- 		support_available = false																	--not enough support available

															-- 		local sujet = draft.id.." BOMBARDIER NECESSITANT ESCORTE()support_available if needSupport[Sname] - (needSupport[Sname] * 0.15) > availSupport[Sname]"
															-- 		local cause = { [1] =  needSupport[Sname] - (needSupport[Sname] * 0.25), [2] = availSupport[Sname], }

															-- 		rejectDraft(draft, sujet, cause, SafeGetLine())
															-- 	end
															-- end
														end
													end
												end
											end
										end

										--****************************************
										--[[ debut du strikeOnlyWithEscorte pur]]--

										-- s il n y a qu un avion d escorte, on bache la mission
										--obliger de regarder la demande total du package, par rapport aux existants

										local escortDiagnostic = {
												rejected = {},
												accepted = {},
											}

										local dispoTmp = DeepCopy(AcftAvail)

										--enleve deja l effectif du main (il peut y avoir 4 F18 strike et 2f18 sead ou escorte)
										-- dispoTmp[draft.name].unassigned = dispoTmp[draft.name].unassigned - draft.number
										dispoTmp[draft.name].unassigned = dispoTmp[draft.name].unassigned - request_Main_Nb

										for _, supportData in pairs(validSupportIterator(draft.support, dispoTmp)) do

											local supportTask = supportData.supportTask
											local supportName = supportData.supportName
											local support = supportData.support

											if support.number == nil or not support.name or not dispoTmp[support.name] or dispoTmp[support.name].unassigned == nil then
												if isDebugModeC then
													debugLog(draft.id.." AtoG bugA1 supportTask|"..supportTask.."|supportName:|"..tostring(supportName).."|"..tostring(support.name).." no unassigned "..tostring(support.number))
												end
											end

											--si c'est un task d'une demande MP, on chunte la restrition plus loin
											--TODO pourquoi le coef est plus important sur d'autre élément que lorsqu'on demande notre target?
											local MPOverride_C = false
											if multiPlaneSet[side] and multiPlaneSet[side][draft.name] then
												MPOverride_C = true
											end

											-- if passPackmax then

											-- end

											if support.support_requirement and mission_ini.strikeOnlyWithEscorte and
											(support.number >= 2 and dispoTmp[support.name].unassigned < 2 and draft.task ~= supportTask)
											and not MPOverride_C and not passPackmax_C
											and supportTask ~= "Escort Jammer"
											 then

												local txt_nb = nil
												if dispoTmp[support.name].unassigned <= 0 then
													txt_nb = " 0 "
												else
													txt_nb = " single "
												end

												if isDebugModeC then
													debugLog(draft.id.." AtoG passe C_00_h  we don't accept a "..txt_nb.." aircraft as escort supportTask "..supportTask.." draft.task "..tostring(draft.task))
												end

												escortDiagnostic.rejected[#escortDiagnostic.rejected + 1] =
													support.name
													.." task:"..tostring(supportTask)
													.." need:"..tostring(support.number)
													.." dispo:"..tostring(dispoTmp[support.name].unassigned)

												support_available = false																			--not enough support available

												local sujet = support.id.." type: "..support.type.." we don't accept a "..txt_nb.." aircraft as escort "..supportName
												local cause = { "support.number: ",support.number, "unassigned:" , tostring(dispoTmp[support.name].unassigned), " available: ", tostring(dispoTmp[support.name].aircraft_available), "supportName: ", tostring(supportName), " task: ", tostring(draft.task) , " supportTask: ", tostring(supportTask) }

												-- rejectDraft(draft, sujet, cause)
												rejectDraft(draft, sujet, cause, SafeGetLine())


											else
												escortDiagnostic.accepted[#escortDiagnostic.accepted + 1] =
													support.name
													.." task:"..tostring(supportTask)
													.." assigned:"..tostring(support.number)

												dispoTmp[support.name].unassigned = dispoTmp[support.name].unassigned - support.number
											end

										end

										local function validateEscortAvailability()

											if isDebugModeC then
												debugLog(draft.id.." AtoG passe C_01_a strikeOnlyWithEscorte number "..tostring(draft.number))
											end

											for supportTask,_support in pairs(draft.support) do

												if support_available and type(_support) == "table" then

													for supportUnitType, support in pairs(_support) do

														if supportUnitType ~= "escort_max_A_" and supportUnitType ~= "NbTotalSupport" and type(support) == "table" then

														if support.name and support.number > AcftAvail[support.name].unassigned then

														support_available = false

														local sujet = support.id .." type: "
															..support.type .." (strikeOnlyWithEscorte) support.number > AcftAvail"

														local cause = {
															[1] = support.number,
															[2] = AcftAvail[support.name].unassigned,
														}

														rejectDraft(draft, sujet, cause, SafeGetLine())

														local details = {
															aircraft_need = support.number or -1,
															aircraft_disponible = AcftAvail[support.name].unassigned,
														}

														rejectStep(draft, "support", "support_no_aircraft", details, "BLOCK_C", SafeGetLine())
														end
														end
													end
												end
											end
										end

										local function validateMandatorySupports()

											if not support_available or not draft.loadout.support then
												return
											end

											for loadoutNeedTask, loadoutNeedTaskBool in pairs(draft.loadout.support) do

												if loadoutNeedTaskBool then

													local foundOnePlane = false

													if draft.support[loadoutNeedTask] then

														for planeSupport, support in pairs(draft.support[loadoutNeedTask]) do

															if planeSupport ~= "NbTotalSupport" and planeSupport ~= "escort_max"
															and type(support) == "table" and support.name then

																foundOnePlane = true
																break
															end
														end
													end

													if not foundOnePlane then

														support_available = false

														local sujet =
														draft.id
															.." type: any SUPPORT "
															..tostring(loadoutNeedTask)

														local cause = {
															[1] = tostring(loadoutNeedTask),
														}

														rejectDraft(draft, sujet, cause, SafeGetLine())

														local details = {
															loadoutNeedTask = loadoutNeedTask
														}

														rejectStep(draft, "support", "any_SUPPORT", details, "BLOCK_C", SafeGetLine())

														return
													end
												end
											end
										end

										local function validateSupportRemainingAircraft()

											if not support_available then
												return
											end

											for _,_support in pairs(draft.support) do

												if type(_support) == "table" then

													for _,support in pairs(_support) do

														if type(support) == "table" then

														if AcftAvail[support.name].unassigned <= 0 and not passPackmax_C then

														support_available = false

														local sujet =
															draft.id
															.." type: "
															..support.type
															.." SUPPORT aircraft <= 0"
														local cause = {
															[1] = AcftAvail[support.name].unassigned,
														}
														rejectDraft(draft, sujet, cause, SafeGetLine())

														local details = {
															aircraft_disponible = AcftAvail[support.name].unassigned
														}
														rejectStep(draft, "support", "support_no_aircraft", details, "BLOCK_C", SafeGetLine())

														return
														end
														end
													end
												end
											end
										end

										if support_available and not draft.main_overideMP and not passPackmax_C and mission_ini.strikeOnlyWithEscorte then

											validateEscortAvailability()

											if support_available then

												local support_available_before = support_available

												validateMandatorySupports()

											end

											if support_available then
												validateSupportRemainingAircraft()
											end
										end

										if isDebugModeC then
											debugLog(draft.id.." AtoG passe C_02b serviceable: "
												..tostring(AcftAvail[draft.name].serviceable)
												.." |available: "..tostring(AcftAvail[draft.name].available)
												.." >? "..tostring(AcftAvail[draft.name].available / denom_NeDonnePasTOUT))
										end

										-- interdit aux possible avion d'escorte de tout donner dans CAP ou Intercept

										if not override_MP_C and (draft.task == "CAP" or draft.task == "Intercept" ) then

											for n_squad, squad in pairs(oob_air[side]) do
												if squad.type == draft.type and squad.name == draft.name and ((squad.tasks["Escort"] and squad.tasks["Escort"] == true)
												or  (squad.tasks["SEAD"] and squad.tasks["SEAD"] == true) or  (squad.tasks["Strike"] and squad.tasks["Strike"] == true)  )
												then

													local test_Aircraftnumber = DeepCopy(draft.number)
													local needeMindAircraft = false

													if (AcftAvail[draft.name].unassigned - test_Aircraftnumber) >= (AcftAvail[draft.name].ready / 2) then
														-- test_Aircraftnumber = test_Aircraftnumber -2
														needeMindAircraft = true

														if isDebugModeC then
															debuGenTxt = debuGenTxt.."\n".." AtoG passe C_03_0a unassigned: "..AcftAvail[draft.name].unassigned.." - "..test_Aircraftnumber.." ready: "..AcftAvail[draft.name].ready .." /2"
															debuGenTxt = debuGenTxt.."\n".." AtoG passe C_03_0b result: "..(AcftAvail[draft.name].unassigned - test_Aircraftnumber).." <= "..(AcftAvail[draft.name].ready / 2)
														end
													elseif AcftAvail[draft.name].unassigned  > 0 then
														test_Aircraftnumber = math.floor(AcftAvail[draft.name].ready / 2)
														needeMindAircraft = true

													elseif AcftAvail[draft.name].unassigned  <= 0 then
														needeMindAircraft = false
													end

													-- draft.number = test_Aircraftnumber
													request_Main_Nb = test_Aircraftnumber

													--CORRECTION (bug 8) : test_Aircraftnumber vaut draft.number ou floor(ready/2) et ECRASE le plafonnement fait plus haut
													--(request_Main_Nb <= available_Main, qui tient compte du stock et de la part par tache). La demande pouvait donc depasser
													--le stock et rendre 'unassigned' negatif. On replafonne apres coup, comme le fait le premier plafonnement.
													if request_Main_Nb > available_Main and not draft.main_overideMP then
														request_Main_Nb = available_Main
													end

													if not needeMindAircraft then
														support_available = false

														if isDebugModeC then
															debuGenTxt = debuGenTxt.."\n"..(tostring(draft.id).." AtoG passe C_03  "..squad.type.." "..draft.task)
														end

														local tabRejected = {}
														tabRejected["sujet"]  = draft.id.." NE DONNE PAS TOUT en CAP ou Intercept ()support_available if AcftAvail[draft.name].unassigned - draft.number <= AcftAvail[draft.name].serviceable/3"
														tabRejected["cause"] = { " unassigned - draft.number: ", tostring(AcftAvail[draft.name].unassigned - draft.number), "serviceable/ denom_NeDonnePasTOUT: ", tostring(AcftAvail[draft.name].serviceable/ denom_NeDonnePasTOUT) }
														tabRejected["ligne"]  = SafeGetLine()
														table.insert(draft["rejected"], tabRejected)

													end
												end
											end
										end

										if isDebugModeC then
											debugLog(draft.id.." AtoG passe C_04  support_available "..tostring(support_available).." MPOverride_C: "..tostring(override_MP_C))
										end

										--add new package to ATO
										-- if support_available and draft.number > 0 then										--continue if no support is required or enough support is available to create package
										if support_available and request_Main_Nb > 0 then

											local pack_n = #ATO[side]

											--MP_SAME_PACK : un vol principal MP sur une cible deja servie par un package MP (meme tache)
											--rejoint ce package au lieu d'en creer un nouveau ; ses supports ont deja ete ajoutes par le 1er draft.
											local mpMergeKey = nil
											local mpMerged = false
											if draft.main_overideMP then
												mpMergeKey = tostring(side).."|"..tostring(draft.target_name).."|"..tostring(draft.task)
												local existingPack = mpPackByTarget[mpMergeKey]
												if existingPack and ATO[side][existingPack] and ATO[side][existingPack].main then
													mpMerged = true
												end
											end

											if mpMerged then
												pack_n = mpPackByTarget[mpMergeKey] - 1		--compense le pack_n = pack_n + 1 plus bas
												if Debug.debug then
													debugLog(draft.id.." AtoG MP_SAME_PACK rejoint le package "..tostring(pack_n + 1).." cle: "..mpMergeKey)
												end
											else

											ATO[side][pack_n + 1] = {
												["main"] = {},												--package main body
												["Escort"] = {},												--Fighter escort
												["SEAD"] = {},													--SEAD escort
												["Escort Jammer"] = {},											--jammer escort
												["Flare Illumination"] = {},									--illumination flare
												["Laser Illumination"] = {},									--laser illumination
												["Strike"] = {},
												["Anti-ship Strike"] = {},
											}

											-- debugLog(draft.id.." AtoG passe C_04b Task: "..tostring(draft.task).." overideMP_B: "..tostring(draft.overideMP_B).." override_MP_C: "..tostring(override_MP_C).." draft.main_overideMP?: "..tostring(draft.main_overideMP) )
											if draft.main_overideMP and draft.task == "CSAR" then
												ATO[side][pack_n + 1]["CSAR"] = {}
												-- debugLog(draft.id.." AtoG passe C_04c")
											end

											if mpMergeKey then mpPackByTarget[mpMergeKey] = pack_n + 1 end

											end	--fin if mpMerged / else

											pack_n = pack_n + 1

											--********************************************************************************************
											--********************************************************************************************
											--********************************AddFlight**********************************************
											--********************************************************************************************
											--********************************************************************************************

											--add flights of 1, 2 or 4 aircraft to package
											local function addFlight(arg_Assign, arg_Role, arg_Entry)

												if isDebugModeC then
													debugLog(draft.id.." AtoG passe C_10a |||BEFORE insert/create ATO table|||  _A_ arg_Assign: " ..tostring(arg_Assign).." \r\n _E_ arg_Role: "..tostring(arg_Role).." \r\n arg_Entry.task: "..tostring(arg_Entry.task))
												end

												local assigned
												while arg_Assign > 0 do												--loop as long as there are aircraft to assign
													assigned = nil -- reset obligatoire à chaque itération sinon une ancienne valeur peut survivre et provoquer des break ou tailles de flights incohérents

													local debugA = ""
													local debugE = " _B_ arg_Entry.main_overideMP "..tostring(arg_Entry.main_overideMP)

													--for multiple flights with station time (CAP, AWACS, Tanker etc.)
													if arg_Entry.flights then
														local flightsize = math.ceil(draft.target.firepower.max / draft.loadout.firepower)	--how many aircraft should be in each flight
														debugA = "assign: "..arg_Assign.." >=? flightsize: "..flightsize
														if arg_Assign >= flightsize then							--if there are more aircraft left to assign than the size of one flight
															assigned = flightsize									--assign one full flight
															debugA = debugA .." ||if assign >= flightsize: assigned: "..assigned
														else														--if there are less aircraft left to assign than size of one flight
															assigned = arg_Assign
															debugA = debugA .." ||else assigned: "..assigned										--assign whatever is left
														end

														if arg_Entry.task == "CAP" then
															if assigned < 2 then
																assigned = 2
															end
														else
															assigned = 1
														end

														arg_Entry.flights = arg_Entry.flights - 1											--one less flight to assign

														debugA = debugA .." ||result entry.flights: "..arg_Entry.flights

													elseif arg_Entry.task == "Escort Jammer" or arg_Entry.task == "Flare Illumination" or arg_Entry.task == "Laser Illumination" then		--for tasks with single aircraft
														assigned = 1												--assign one aircraft per flight
													elseif arg_Entry.task == "Transport" then
														-- local mpTask_Check_t = getMultiPlaneTask(side, draft.name, draft.type, arg_Entry.task)

														-- if multiPlaneSet and multiPlaneSet[side] and multiPlaneSet[side][draft.type]  and multiPlaneSet[side][draft.name][arg_Entry.task] then
														if mpTask_Check then
															assigned = arg_Assign
														else
															assigned = 1
														end

													elseif arg_Entry.task == "Intercept" then
														if arg_Assign >= 4 then											--if more than 2 aircraft are to be assigned
															assigned = 4											--assign flight of 2 aircaft
														-- if assign >= 2 then											--if more than 2 aircraft are to be assigned
														-- 	assigned = 2
														else
															assigned = 2											--else assign flight of 1 aicraft
														end
													--TODO revoir ça, pourquoi etre obligé de faire cela alors que ça devrait marcher comme les autres AWACS, pas seulement les S-3B et Hawkey?
													-- elseif arg_Entry.task == "AWACS" or arg_Entry.task == "Refueling" or arg_Entry.task == "AFAC" or arg_Entry.task == "Transport" then	--for bombers
													-- 	assigned = 1
													-- elseif (entry.type == "S-3B" or entry.type == "F-117A" or entry.type == "B-1B" or entry.type == "B-52H" or entry.type == "Tu-22M3" or entry.type == "Tu-95MS" or entry.type == "Tu-142" or entry.type == "Tu-160" or entry.type == "MiG-25RBT")
													-- and entry.task ~= "Runway Attack" then	--for bombers
													elseif (Data_divers[arg_Entry.type] and Data_divers[arg_Entry.type].flyingAlone) and arg_Entry.task ~= "Runway Attack" then	--for bombers
														assigned = 1											--assigne one aircraft per flight
													elseif arg_Entry.task == "Reconnaissance" then											--for recon
														if arg_Assign == 1 then											--if there is one aircraft left to assign
															assigned = 1											--assigne one aircraft per flight
														elseif arg_Assign >= 4 then											--if more than 4 aircraft are to be assigned
															assigned = 4											--assign flight of 4 aircaft
														elseif arg_Assign == 3 then											--if more than 3 aircraft are to be assigned
															assigned = 3											--assign flight of 3 aircaft
														else
															assigned = 2											--else assign flight of 2 aicraft
														end
													elseif (arg_Entry.task == "SAR" or arg_Entry.task == "CSAR") and not arg_Entry.main_overideMP then											--for recon
														debugE = debugE.." _C_ AtoG SAR/CSAR assigned 1, override_MP_C: "..arg_Entry.target_name
														assigned = 1
													else											--for everything else
														debugE = debugE .. " _D_ else BEFORE assigned: if assigned and assign == 1? "..arg_Assign

														if assigned and arg_Assign == 1 then										--if there is one aircraft left to assign and there was already a previous flight assigned, stop assigning (do not add leftover single-ships)
															break
														elseif arg_Assign >= 4 then											--if more than 4 aircraft are to be assigned
															assigned = 4											--assign flight of 4 aircaft
															debugE = debugE .." _E_ || elseif assign >= 4 then"
														else
															assigned = arg_Assign											--else assign flight size of what is left
														end
														debugE = debugE .. " _F_ || elseAFTER assigned: "..assigned
													end

													--CORRECTION (bug 4) : l'ancien code forcait assigned = 4 des que arg_Assign >= 4, ce qui ecrasait toutes les regles
													--precedentes (vol d'1 avion : Escort Jammer, illumination, bombardiers flyingAlone, SAR/CSAR, taches a duree de
													--station ; vol de 2 : Intercept...). Le but reel est seulement de ne jamais depasser 4 avions par vol :
													--on plafonne donc a 4 au lieu de forcer 4.
													if assigned > 4 then				--never more than 4 aircraft per flight
														assigned = 4				--cap flight at 4 aircraft
													-- else
													-- 	assigned = arg_Assign											--else assign flight size of what is left
													end

													--ATTENTION, le code plus bas est débile, et crée des flights de 6 (par exemple)
													-- if arg_Entry.main_overideMP then
													-- 	if multiPlaneSet[side][draft.type][draft.task] then
													-- 		assigned = arg_Entry.number
													-- 	end
													-- end

													--CORRECTION (bug 1) : ce plafonnement (stock du squad + part par tache PRORATA) etait fait APRES la construction
													--et l'insertion du vol dans l'ATO : flight.number et flight.firepower gardaient la valeur d'avant plafond, et si
													--assigned tombait a 0 le vol restait dans l'ATO sans qu'aucun avion soit decompte (plus d'avions en vol que de stock).
													--On plafonne maintenant AVANT de creer le vol, et on ne cree aucun vol si assigned <= 0.

													if not AcftAvail[arg_Entry.name] then
														debugLog(draft.id.." ERROR AcftAvail missing for "..tostring(arg_Entry.name))
														return
													end

													--Pourquoi: si ce squad a une répartition par tâche (tasksCoef), on plafonne "assigned" à ce qu'il
													--reste pour CETTE tâche précise, même si le pool global AcftAvail n'est pas épuisé -- sinon la
													--première tâche traitée peut engloutir tout le squad avant que les autres n'aient leur part.
													local taskForProrata = (arg_Role == "main") and draft.task or arg_Role
													local assigned_avant_clamp = assigned

													--MP_OVERDRIVE : demande multijoueur (vol principal ou support demande par le client) -> pas de plafond par la part
													--prorata, mais les avions pris sont comptes dans prorataUsed (voir MP_Overdrive plus haut).
													--Le stock reel est toujours respecte : 'assigned' ne depasse jamais AcftAvail[squad].unassigned (limite en amont).
													local mpOverdrive = MP_Overdrive(side, draft, arg_Role, arg_Entry) or arg_Entry.mpComplement

													if mpOverdrive then

														AcftAvail[arg_Entry.name].prorataUsed = AcftAvail[arg_Entry.name].prorataUsed or {}
														local usedSoFar = AcftAvail[arg_Entry.name].prorataUsed[taskForProrata] or 0
														AcftAvail[arg_Entry.name].prorataUsed[taskForProrata] = usedSoFar + assigned

														if Debug.debug then
															debugLog(draft.id.." AtoG MP_OVERDRIVE squad: "..tostring(arg_Entry.name)
																.." arg_Role: "..tostring(arg_Role)
																.." taskForProrata: "..tostring(taskForProrata)
																.." part_prorata: "..tostring(AcftAvail[arg_Entry.name].prorataTask and AcftAvail[arg_Entry.name].prorataTask[taskForProrata])
																.." deja_utilise_avant: "..tostring(usedSoFar)
																.." assigned (non plafonne): "..tostring(assigned)
																.." deja_utilise_apres: "..tostring(AcftAvail[arg_Entry.name].prorataUsed[taskForProrata]))
														end

													elseif AcftAvail[arg_Entry.name].prorataTask and AcftAvail[arg_Entry.name].prorataTask[taskForProrata] ~= nil then

														AcftAvail[arg_Entry.name].prorataUsed = AcftAvail[arg_Entry.name].prorataUsed or {}
														local usedSoFar = AcftAvail[arg_Entry.name].prorataUsed[taskForProrata] or 0
														local cap = AcftAvail[arg_Entry.name].prorataTask[taskForProrata]
														local remaining = cap - usedSoFar

														if remaining <= 0 then
															assigned = 0
														elseif assigned > remaining then
															assigned = remaining
														end

														AcftAvail[arg_Entry.name].prorataUsed[taskForProrata] = usedSoFar + assigned

														if Debug.debug then	--CORRECTION (bug 11) : ce debugLog n'etait pas protege par Debug.debug (log ecrit meme hors debug)
															debugLog(draft.id.." AtoG PRORATA squad: "..tostring(arg_Entry.name)
																.." arg_Role: "..tostring(arg_Role)
																.." taskForProrata: "..tostring(taskForProrata)
																.." cap: "..tostring(cap)
																.." deja_utilise_avant: "..tostring(usedSoFar)
																.." assigned_avant_clamp: "..tostring(assigned_avant_clamp)
																.." assigned_final: "..tostring(assigned)
																.." deja_utilise_apres: "..tostring(AcftAvail[arg_Entry.name].prorataUsed[taskForProrata]))
														end

													else
														--Pourquoi: si on arrive ICI, la part prorata n'a PAS été consultée du tout pour cet appel
														--(pas de prorataTask pour ce squad, ou taskForProrata ne correspond à aucune clé de prorataTask)
														---> assigned part sans aucune limite par tâche, uniquement limité par le pool global.
														if Debug.debug then	--CORRECTION (bug 11) : idem, protege par Debug.debug
															debugLog(draft.id.." AtoG PRORATA_SKIPPED squad: "..tostring(arg_Entry.name)
																.." arg_Role: "..tostring(arg_Role)
																.." taskForProrata: "..tostring(taskForProrata)
																.." assigned_sans_plafond: "..tostring(assigned)
																.." prorataTask_existe: "..tostring(AcftAvail[arg_Entry.name].prorataTask ~= nil))
														end
													end

													if assigned <= 0 then
														--plus de part disponible pour CETTE tâche précise (même si le pool global n'est pas vide)
														return
													end

													if isDebugModeC then
														debugLog(draft.id.." AtoG passe C_11 |||BEFORE insert/create ATO table|||  _A_"..debugA.." \r\n _E_ "..debugE.." \r\n assigned "..assigned)
													end

													local flight = {												--build ATO flight entry
														name = arg_Entry.name,
														playable = arg_Entry.playable,
														type = arg_Entry.type,
														modification = arg_Entry.modification,
														callsign = arg_Entry.callsign,
														callsignId = arg_Entry.callsignId,
														helicopter = arg_Entry.helicopter,
														number = assigned,											--number of aircraft in flight
														country = arg_Entry.country,
														livery = arg_Entry.livery,
														sidenumber = arg_Entry.sidenumber,
														liveryModex = arg_Entry.liveryModex,
														base = arg_Entry.base,
														airdromeId = arg_Entry.airdromeId,
														parking_id = arg_Entry.parking_id,
														skill = arg_Entry.skill,
														task = arg_Entry.task,
														loadout = arg_Entry.loadout,
														route = {},												--route is a table and connot be copied as a whole
														target = DeepCopy(arg_Entry.target),
														target_name = arg_Entry.target_name,
														firepower = assigned * arg_Entry.loadout.firepower,
														tot_from = arg_Entry.tot_from,
														tot_to = arg_Entry.tot_to,
														id = arg_Entry.id,
														score= draft.score,
														threatsGround = draft.threatsGround,
														threatsAir = draft.threatsAir,
													}
													for r = 1, #arg_Entry.route do												--make copy of route table
														flight.route[r] = {}
														for k,v in pairs(arg_Entry.route[r]) do
															flight.route[r][k] = v
														end
													end

			--######################################################################################################################################
			--######################################################################################################################################

			--######################################################################################################################################
			--#############"" START insert/create ATO table ##############################################################################################

													if ATO[side][pack_n][arg_Role] and ATO[side][pack_n][arg_Role] ~= nil then
														table.insert(ATO[side][pack_n][arg_Role], flight)

													if MpIsTarget(side, draft.target_name) then
														MpTrace("  VOL_CREE pack="..tostring(pack_n).." role="..tostring(arg_Role).." squad="..tostring(flight.name).." type="..tostring(flight.type)
															.." x"..tostring(flight.number).." playable="..tostring(flight.playable).." id="..tostring(flight.id)
															.." complement_IA="..tostring(arg_Entry.mpComplement == true).." draft_parent="..tostring(draft.id))
													end

														if HO_TRACE and HumainOnlyUnit(HoUnit(flight.name)) then
															HoLog("  VOL_CREE side="..tostring(side).." pack="..tostring(pack_n).." role="..tostring(arg_Role).." index="..tostring(#ATO[side][pack_n][arg_Role]).." id="..tostring(flight.id).." squad="..tostring(flight.name).." task="..tostring(flight.task).." cible="..tostring(flight.target_name).." nb_avions="..tostring(flight.number).." playable="..tostring(flight.playable).." tot_from="..tostring(flight.tot_from).." reste_a_assigner="..tostring(arg_Assign))
														end

														local squadStatus = SquadGenerationStatus[flight.name]
														-- print("create flight AAA "..flight.name.." for role "..arg_Role.." in package "..pack_n.." with "..assigned.." aircraft, total firepower: "..flight.firepower)
														if squadStatus then
															squadStatus.mainGenerated = true
															-- print("SquadGenerationStatus BBB for "..flight.name.." mainGenerated set to true")
														end

													else
														-- if isDebugModeC then
															debugLog(draft.id.." AtoG passe C_12 ERROR ATO = nil arg_Role "..arg_Role)
														-- end
													end--add flight to package role (main, SEAD or escort)

			--######################################################################################################################################
			--######################################################################################################################################

			--######################################################################################################################################

													if isDebugModeC then
														debugLog(draft.id.." AtoG passe C_13 |||AFTER insert/create ATO table||| type "..draft.type.." number "..assigned.." "..arg_Entry.task)
													end

													if draft.main_overideMP and mpTask_Check and not arg_Entry.mpComplement then

														-- multiPlaneSet[side][draft.type][draft.name].NbPlane = multiPlaneSet[side][draft.type][draft.name].NbPlane - assigned

														local mp_Data = getMultiPlane(side, draft.name, draft.type)

														if mp_Data then
															mp_Data.NbPlane = mp_Data.NbPlane - assigned
														end

														if isDebugModeC then
															debugLog(draft.id.." AtoG passe C_14 (NbPlane - assigned) "..multiPlaneSet[side][draft.type][draft.name].NbPlane)
														end
													end

													--Pourquoi: tracer précisément CHAQUE décrémentation réelle d'AcftAvail (la seule dans tout le
													--fichier), avec avant/après, pour repérer une éventuelle fuite de compteur sans avion en vol
													if Debug.debug then
														debugLog(
															draft.id.." AtoG DECREMENT_ACFTAVAIL squad: "..tostring(arg_Entry.name)
															.." role: "..tostring(arg_Role)
															.." draft.task: "..tostring(draft.task)
															.." target: "..tostring(draft.target_name)
															.." avant: "..tostring(AcftAvail[arg_Entry.name].unassigned)
															.." retire: "..tostring(assigned)
															.." apres: "..tostring(AcftAvail[arg_Entry.name].unassigned - assigned)
														)
													end

													AcftAvail[arg_Entry.name].assigned = AcftAvail[arg_Entry.name].assigned + assigned
													AcftAvail[arg_Entry.name].unassigned = AcftAvail[arg_Entry.name].unassigned - assigned		--remove assigned aircraft from total number of available aircraft for this unit
													--MP_IGNORE_STOCK : un vol client peut depasser le stock du squad ; on ramene le compteur a 0 (l'IA n'aura plus rien sur ce squad)
													if AcftAvail[arg_Entry.name].unassigned < 0 then
														if Debug.debug then
															debugLog(draft.id.." AtoG MP_STOCK_DEPASSE squad: "..tostring(arg_Entry.name).." stock negatif ramene a 0 (vol client de "..tostring(assigned).." avions)")
														end
														AcftAvail[arg_Entry.name].unassigned = 0
													end
													arg_Assign = arg_Assign - assigned													--continue loop until are aircraft are assigned

													if HO_TRACE and HumainOnlyUnit(HoUnit(arg_Entry.name)) then
														HoLog("  CONSOMME squad="..tostring(arg_Entry.name).." role="..tostring(arg_Role).." retire="..tostring(assigned).." reste_a_assigner="..tostring(arg_Assign).." | "..HoAcft(arg_Entry.name))
													end

													if isDebugModeC then
														debugLog(draft.id.." AtoG passe C_15   assign "..arg_Assign.." type: "..arg_Entry.type.." unassigned: "..AcftAvail[arg_Entry.name].unassigned)
													end

												end
											end

											if isDebugModeC then
												debugLog(draft.id.." AtoG passe C_05  |AddFlight MAIN| number "..tostring(draft.number))
											end

											--********************************************************************************************
											-- addFlight(draft.number, "main", draft)											--add main body flights to package
											local draftForFlight = DeepCopy(draft)
											draftForFlight.number = request_Main_Nb

											addFlight(request_Main_Nb, "main", draftForFlight)
											draft.atoMainAdded = true
											--********************************************************************************************

											--vol principal reellement ajoute a l'ATO : si ce package a beneficie du mode
											--degrade (RelaxGeneration), c'est le point fiable pour l'annoncer (cf le meme
											--hook au niveau du 1er circuit, processEligibleLoadout / buildDraftSorties).
											AnnounceRelaxedLimits(draft.name, draft.target_name, draft.loadout.name)

											AnnounceMpExtras(draft)		--briefing MP : SAR a la place du CSAR, escale FARP

											--MP_SERVED + MP_COMPLEMENT : le vol client est en place. On compte ce qui est servi, puis, si le nombre demande
											--ne couvre pas le besoin de la cible, des avions IA completent le package (meme squad d'abord, puis les autres).
											--MP_COMPLEMENT = false (en tete de fichier) : aucun complement IA, le package garde uniquement les clients sur cette tache.
											if mpKey then
												mpServed[mpKey] = (mpServed[mpKey] or 0) + request_Main_Nb

												local tKey = tostring(side).."|"..tostring(draft.target_name).."|"..tostring(draft.task)
												mpTargetFp[tKey] = (mpTargetFp[tKey] or 0) + request_Main_Nb * draft.loadout.firepower

												if MP_COMPLEMENT and MP_COMPLEMENT_TASKS[draft.task] and draft.target.firepower then
													local fpMin = draft.target.firepower.min or 0
													local fpMax = draft.target.firepower.max or fpMin
													local needFp = fpMin + (fpMax - fpMin) * MP_NEED_RATIO
													local remainFp = needFp - mpTargetFp[tKey]

													if Debug.debug then
														debugLog(draft.id.." AtoG MP_COMPLEMENT cible: "..tostring(draft.target_name).." besoin firepower: "..tostring(needFp)
															.." deja apporte: "..tostring(mpTargetFp[tKey]).." reste: "..tostring(remainFp))
													end

													--ajoute un vol IA issu de "entry" (draft source), limite par le stock et la part par tache
													local function addMpComplement(entry)
														local fp = entry.loadout and entry.loadout.firepower
														if not fp or fp <= 0 or not AcftAvail[entry.name] then return end

														local nb = math.ceil((remainFp - 0.0001) / fp)
														local stock = math.floor(AcftAvail[entry.name].unassigned)
														if nb > stock then nb = stock end
														if nb <= 0 then return end

														local copy = DeepCopy(entry)
														copy.mpComplement = true
														copy.main_overideMP = false
														copy.playable = false
														copy.number = nb
														if entry == draft then copy.id = tostring(draft.id).."_IA" end

														local assignedBefore = AcftAvail[copy.name].assigned
														addFlight(nb, "main", copy)
														local done = AcftAvail[copy.name].assigned - assignedBefore

														if MpIsTarget(side, draft.target_name) then
															MpTrace("  MP_COMPLEMENT essai squad="..tostring(copy.name).." demande="..tostring(nb).." stock="..tostring(stock).." fp="..tostring(fp).." reste_fp_avant="..tostring(remainFp).." ajoutes="..tostring(done))
														end

														if done > 0 then
															remainFp = remainFp - done * fp
															mpTargetFp[tKey] = mpTargetFp[tKey] + done * fp
															entry.mpConsumed = true
															if Debug.debug then
																debugLog(draft.id.." AtoG MP_COMPLEMENT +"..tostring(done).." "..tostring(copy.type).." IA squad: "..tostring(copy.name).." reste: "..tostring(remainFp))
															end
														end
													end

													local usedSquads = {}

													--1) meme squad, meme loadout que le vol client
													usedSquads[draft.name] = true
													if remainFp > 0.0001 then
														addMpComplement(draft)
														draft.mpConsumed = nil		--le draft client lui-meme n'est pas a ecarter (deja traite)
													end

													--2) autres squads : leurs drafts IA (non traites) sur la meme cible et la meme tache, les mieux notes d'abord
													if remainFp > 0.0001 and draftSorties and draftSorties[side] then
														local cands = {}
														for _, d2 in ipairs(draftSorties[side]) do
															if d2 ~= draft and not d2.main_overideMP and not d2.atoMainAdded and not d2.mpConsumed
															and d2.target_name == draft.target_name and d2.task == draft.task
															and not usedSquads[d2.name]
															and (d2.loadout.minscore == nil or d2.score >= d2.loadout.minscore) then
																cands[#cands + 1] = d2
															end
														end

														table.sort(cands, function(a, b) return (a.score or 0) > (b.score or 0) end)

														for _, d2 in ipairs(cands) do
															if remainFp <= 0.0001 then break end
															if not usedSquads[d2.name] then
																usedSquads[d2.name] = true
																addMpComplement(d2)
															end
														end
													end
												end
											end

											-- for taskSupport, supportPart in pairs(draft.support) do										--iterate through all package support
											-- Ça stabilise :
											-- l’ordre d’allocation support,
											-- la consommation avion,
											-- les résultats ATO.
											-- Tu élimines une énorme part de non-déterminisme.
											local orderedSupportTasks = {}

											for taskSupport in pairs(draft.support) do
												table.insert(orderedSupportTasks, taskSupport)
											end

											table.sort(orderedSupportTasks)

											if mpMerged then orderedSupportTasks = {} end		--MP_SAME_PACK : supports deja portes par le 1er draft du package

											--MP_NO_STRIKE_SUPPORT : un vol principal MP (Strike...) ne recoit PAS de vol "Strike" en support. Ce support (addSupportToDraft)
											--rajoutait 4 avions du meme squad client (escort_num = 4 avec overideMP_B) en plus des avions demandes par le joueur.
											--Le complement de firepower est maintenant fait par MP_COMPLEMENT (plus haut), selon le besoin reel de la cible.
											if draft.main_overideMP and MP_COMPLEMENT_TASKS[draft.task] then
												local keptSupportTasks = {}
												for _, keptTask in ipairs(orderedSupportTasks) do
													if keptTask ~= "Strike" then keptSupportTasks[#keptSupportTasks + 1] = keptTask end
												end
												orderedSupportTasks = keptSupportTasks
											end

											for _, taskSupport in ipairs(orderedSupportTasks) do
												local supportPart = draft.support[taskSupport]

												if taskSupport and type(supportPart) == "table" then
													-- for _plane, support in pairs(supportPart) do
													local orderedSupportPlanes = {}

													for planeName in pairs(supportPart) do
														table.insert(orderedSupportPlanes, planeName)
													end

													table.sort(orderedSupportPlanes)

													for _, _plane in ipairs(orderedSupportPlanes) do
														local support = supportPart[_plane]
														local number  = 0
														if type(support) == "table" and support.name then

															if isDebugModeC then
																debugLog(draft.id.." AtoG passe C_06a  |AddFlight SUPPORT?| _plane "..tostring(_plane))
															end

															if support.number >= AcftAvail[support.name].unassigned then
																number = AcftAvail[support.name].unassigned
															end
															if support.number < AcftAvail[support.name].unassigned then
																number = support.number
															end

															if isDebugModeC then
																debugLog(draft.id.." AtoG passe C_06  |AddFlight SUPPORT| numberFINAL "..tostring(number).." support_name: "..taskSupport.." unassigned: "..tostring(AcftAvail[support.name].unassigned))
															end

															--********************************************************************************************
															addFlight(number, taskSupport, support)										--add support flights to package
															--********************************************************************************************

															multipackByTargetName[draft.target_name].supporTotal = multipackByTargetName[draft.target_name].supporTotal + number

														else

														end
													end
												else
													local sujet = draft.id.." IN AddFlight type(supportPart) == table"
													local cause = { "support_available: ", tostring(support_available) }
													rejectDraft(draft, sujet, cause, SafeGetLine())
												end
											end

											--remove the firepower applied by package to target from maximum firepower of all other draft sorties to the same target
											local firepower_applied = 0															--collect the amount of firepower combined by all main body flights of this package
											for f = 1, #ATO[side][pack_n].main do													--iterate through all main body flights
												firepower_applied = firepower_applied + ATO[side][pack_n].main[f].firepower				--sum firepower
											end

											if multipackByTargetName[draft.target_name] and multipackByTargetName[draft.target_name]["nbPack"] then
												if multipackByTargetName[draft.target_name]["nbPack"] <= 0 then
													multipackExtraByTarget[draft.target_name] = (multipackExtraByTarget[draft.target_name] or 0) + 1
												end
												multipackByTargetName[draft.target_name]["nbPack"] = multipackByTargetName[draft.target_name]["nbPack"] -1
											end

											--status report
											status_counter_ATO = status_counter_ATO + 1

										else
											local sujet = draft.id.." SUPPORT IMPOSSIBLE()if support_available"
											local cause = { "support_available: ", tostring(support_available) }
											rejectDraft(draft, sujet, cause, SafeGetLine())
										end
									else
										local sujet = draft.id.." AVIONS INSUFFISANT()if draft.number <= available and limitMP {draft.number, limitMP}"
										local cause = {"draft.number: ", tostring(draft.number), "limitMP: ", tostring(limitMP)}
										rejectDraft(draft, sujet, cause, SafeGetLine(), "insufficient_aircraft_count")
									end
								else
									local sujet = draft.id.." FIREPOWER du PACKAGE INSUFFISANT()if  available * draft.loadout.firepower >= (draft.target.firepower.packmin - 1) * draft.target.firepower.max"
									local cause = { [1] = tostring(available_Main * draft.loadout.firepower), [2]  = tostring((draft.target.firepower.packmin - 1) * draft.target.firepower.max), }
									rejectDraft(draft, sujet, cause, SafeGetLine(), "insufficient_package_firepower")
								end

							else
								--available_Main == 0 : c'est le vrai "plus aucun avion", cas le plus parlant pour le joueur.
								--available_Main > 0  : il reste des avions mais leur puissance de feu cumulee ne suffit pas.
								local reasonCode = "insufficient_firepower_available"
								if available_Main <= 0 then
									reasonCode = "no_aircraft_available"
								end
								local sujet = draft.id.." "..tostring(draft.type).." AVION DISPONIBLE INSUFFISANT "..tostring(draft.name).." available: "..tostring(available_Main).." draft.loadout.firepower: "..tostring(draft.loadout.firepower.." firepowerMin: "..tostring(draft.target.firepower.min))
								local cause = { [1] = tostring(available_Main), [2]  = tostring(draft.target.firepower.min), }
								rejectDraft(draft, sujet, cause, SafeGetLine(), reasonCode)
							end
						else
							local sujet = draft.id.." FIREPOWER INSUFFISANT (a augmenter dans loadout)if draft.target.firepower.max > 0 and draft.target.firepower.max >= draft.target.firepower.min"
							local cause = { [1] = tostring(draft.target.firepower.max), [2] = tostring(draft.target.firepower.max), }
							rejectDraft(draft, sujet, cause, SafeGetLine(), "loadout_firepower_too_low")
						end
					else
						local sujet = draft.id.." MultiPACKAGE A 0 (?)if draft.multipack == nil or draft.multipack > 0 || target_name: "..tostring(draft.target_name).." || multipack: " ..tostring(draft.multipack)
						local cause = { [1] = tostring(draft.multipack), [2] = tostring(draft.multipack), }
						rejectDraft(draft, sujet, cause, SafeGetLine())
					end
				else
					local sujet = draft.id.." MENACE TROP IMPORTANTE (descendre minscore ou diminuer Menace AA AS) minscore  "..tostring(draft.loadout.minscore).." <score? "..tostring(draft.score)
					local cause = { [1] = tostring(draft.loadout.minscore), [2]  = tostring(draft.score), }
					rejectDraft(draft, sujet, cause, SafeGetLine())

				end
				end	--fin MP_SERVED / MP_COMPLEMENT (if draft.mpConsumed / elseif mpAlreadyServed / else)

				if MpIsTarget(side, draft.target_name) then
					local rejTxt = {}
					for _, rej in ipairs(draft["rejected"] or {}) do
						rejTxt[#rejTxt + 1] = tostring(rej.sujet)
					end
					MpTrace("ATO_DRAFT_FIN id="..tostring(draft.id).." vol_principal_ajoute="..tostring(draft.atoMainAdded == true).." rejets("..#rejTxt..")="..table.concat(rejTxt, " || "))
				end

				if isDebugModeC and next(escortRejectReasons) then
					for squadName, reasons in pairs(escortRejectReasons) do
						--chaque raison est une table { sujet, reasonCode, cause } : on n'affiche que le texte
						local texts = {}
						for _, reason in ipairs(reasons) do
							texts[#texts + 1] = tostring(reason.sujet)
						end
						debugLog(draft.id.." ESCORT_REJECT "..squadName.." => "..table.concat(texts, " | "))
					end
				end

			end
		end
	end
end
