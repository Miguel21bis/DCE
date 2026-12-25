-- DCE_Markers
-- Pose en jeu, comme marqueurs F10, les objets "marqueur" écrits par DCE_Manager dans le calque
-- "Author" des dessins du .miz (env.mission.drawings.layers).
--
-- Objets lus : ceux dont le nom commence par DCEM_MK_ (marqueur de la mission) ou DCEC_MK_
-- (marqueur de la campagne, écrit dans base_mission). Format du nom : DCEM_MK_<camp>_<numéro>,
-- camp = blue | red | common. Tout objet sans ce préfixe (objets de l'auteur de la mission) est ignoré.
--   blue   -> trigger.action.markToCoalition(..., coalition.side.BLUE, ...)
--   red    -> trigger.action.markToCoalition(..., coalition.side.RED, ...)
--   common -> trigger.action.markToAll(...)
--
-- L'objet du calque Author n'est qu'un porteur (DCS ne l'affiche pas en jeu) : le marqueur visible,
-- c'est ce script qui le crée. Une seule pose par mission (garde-fou contre un double chargement).
--
-- Identifiants : DCE_Markers.base (9 000 000) + ordre de lecture. DCE_Markers.ids[id] = nom de l'objet.
-- Les autres scripts qui réagissent aux S_EVENT_MARK_* (CG_ArtySpotter) testent DCE_Markers.ids[event.idx]
-- pour ne jamais prendre ces marqueurs pour une commande de joueur.
--
-- Sécurités : tout est sous pcall, un marqueur invalide n'empêche pas les autres, rien n'est lu dans campL.
-- Ne dépend d'aucun autre fichier du projet.
-------------------------------------------------------------------------------------------------------

if DCE_Markers and DCE_Markers.started then
	return
end

-------------------------------------------------------------------------------------------------------
-- RÉGLAGES : on ne modifie que ces lignes
-------------------------------------------------------------------------------------------------------
local ID_BASE     = 9000000 -- premier identifiant de marqueur (plage réservée, loin des autres scripts)
local START_DELAY = 3       -- s : délai entre le chargement du script et la pose (les autres scripts sont chargés)
local READ_ONLY   = true    -- true = les joueurs ne peuvent pas supprimer ces marqueurs
local EMPTY_TEXT  = "."     -- texte posé quand le texte de l'objet est vide (DCS accepte mal un texte vide)
local LAYER_NAME  = "Author"-- nom du calque qui porte les marqueurs
local LAYER_INDEX = 5       -- index habituel de ce calque (si ce n'est pas lui, on cherche par le nom)
local CHECK_DELAY_M = 2       -- s : délai du contrôle "les marqueurs sont-ils bien dans DCS ?" (log seulement)
local LOG_EVENTS  = true    -- true = écrit dans dcs.log les S_EVENT_MARK_* reçus pour NOS marqueurs
                            --        (phase de test : répond à "la pose déclenche-t-elle S_EVENT_MARK_ADDED ?")

DCE_Markers = { started = true, done = false, base = ID_BASE, ids = {}, count = 0 }

local TAG = "DCE_Markers: "

local function log(msg)
	if env and env.info then
		pcall(env.info, TAG .. tostring(msg))
	end
end

-------------------------------------------------------------------------------------------------------
-- Petits outils
-------------------------------------------------------------------------------------------------------

-- vrai nombre raisonnable : ni nil, ni NaN, ni infini, ni valeur délirante
local function isNum(v)
	return type(v) == "number" and v == v and v > -1e8 and v < 1e8
end

-- clés d'une table triées dans l'ordre numérique (l'ordre de pairs n'est pas garanti)
local function sortedKeys(t)
	local keys = {}
	for k in pairs(t) do
		keys[#keys + 1] = k
	end
	table.sort(keys, function(a, b)
		return (tonumber(a) or 0) < (tonumber(b) or 0)
	end)
	return keys
end

-- Le calque qui porte les marqueurs : celui d'index LAYER_INDEX s'il s'appelle bien LAYER_NAME
-- (clé nombre ou chaîne), sinon le premier calque qui porte ce nom. Renvoie calque, clé ; ou nil.
local function findLayer(layers)
	local l = layers[LAYER_INDEX] or layers[tostring(LAYER_INDEX)]
	if type(l) == "table" and l.name == LAYER_NAME then
		return l, LAYER_INDEX
	end
	for k, v in pairs(layers) do
		if type(v) == "table" and v.name == LAYER_NAME then
			return v, k
		end
	end
	return nil, nil
end

-------------------------------------------------------------------------------------------------------
-- Pose d'un marqueur
-------------------------------------------------------------------------------------------------------

-- Renvoie le camp ("blue", "red", "common", "?") quand c'est posé, nil + la raison sinon.
local function placeMarker(obj, id)
	local name = obj.name

	local side = string.match(name, "^DCE[MC]_MK_([^_]+)")
	if side then
		side = string.lower(side)
	end
	if side ~= "blue" and side ~= "red" and side ~= "common" then
		return nil, "camp invalide (" .. tostring(side) .. ")"
	end

	-- mapX / mapY sont déjà des coordonnées monde DCS : x = mapX, z = mapY (mapY va dans z, pas dans y)
	if not (isNum(obj.mapX) and isNum(obj.mapY)) then
		return nil, "coordonnées invalides (mapX=" .. tostring(obj.mapX) .. ", mapY=" .. tostring(obj.mapY) .. ")"
	end
	local okH, height = pcall(land.getHeight, { x = obj.mapX, y = obj.mapY })
	if not okH or not isNum(height) then
		height = 0
	end
	local pos = { x = obj.mapX, y = height, z = obj.mapY }

	local text = obj.text
	if type(text) == "number" then
		text = tostring(text)
	end
	if type(text) ~= "string" or not string.find(text, "%S") then
		text = EMPTY_TEXT
	end

	-- l'id est noté AVANT l'appel : si DCS envoie S_EVENT_MARK_ADDED tout de suite, les autres scripts le reconnaissent
	DCE_Markers.ids[id] = name

	local ok, err
	if side == "common" then
		ok, err = pcall(trigger.action.markToAll, id, text, pos, READ_ONLY)
	elseif side == "blue" then
		ok, err = pcall(trigger.action.markToCoalition, id, text, pos, coalition.side.BLUE, READ_ONLY)
	else
		ok, err = pcall(trigger.action.markToCoalition, id, text, pos, coalition.side.RED, READ_ONLY)
	end
	if not ok then
		DCE_Markers.ids[id] = nil
		return nil, "erreur DCS : " .. tostring(err)
	end

	log("posé id=" .. id .. " " .. name .. " camp=" .. side .. " texte=\"" .. text .. "\" x=" .. math.floor(pos.x)
		.. " y=" .. math.floor(pos.y) .. " z=" .. math.floor(pos.z))
	return side
end

-------------------------------------------------------------------------------------------------------
-- Lecture du calque et pose de tous les marqueurs
-------------------------------------------------------------------------------------------------------

local function summary(posed, nBlue, nRed, nCommon, ignored)
	log("DCE_Manager markers : " .. posed .. " posés (blue " .. nBlue .. ", red " .. nRed .. ", common " .. nCommon
		.. "), " .. ignored .. " ignorés")
end

-- Contrôle (log seulement) : nos marqueurs sont-ils bien connus de DCS ?
local function check()
	local ok, err = pcall(function()
		if type(world.getMarkPanels) ~= "function" then
			log("contrôle impossible : world.getMarkPanels absente")
			return
		end
		local panels = world.getMarkPanels()
		local found = 0
		if type(panels) == "table" then
			for _, p in pairs(panels) do
				if type(p) == "table" and DCE_Markers.ids[p.idx] then
					found = found + 1
				end
			end
		end
		local level = ""
		if found ~= DCE_Markers.count then
			level = "ATTENTION "
		end
		log("contrôle : " .. level .. found .. "/" .. DCE_Markers.count .. " marqueurs retrouvés dans world.getMarkPanels()")
	end)
	if not ok then
		log("contrôle ERREUR : " .. tostring(err))
	end
	return nil
end

local function run()
	if DCE_Markers.done then
		return
	end
	DCE_Markers.done = true

	local posed, nBlue, nRed, nCommon, ignored = 0, 0, 0, 0, 0

	local drawings = nil
	if type(env) == "table" and type(env.mission) == "table" then
		drawings = env.mission.drawings
	end
	if type(drawings) ~= "table" or type(drawings.layers) ~= "table" then
		log("env.mission.drawings.layers illisible (drawings : " .. type(drawings) .. ")")
		summary(posed, nBlue, nRed, nCommon, ignored)
		return
	end

	-- noms des calques : sert à vérifier en jeu que l'index et le nom sont bien ceux attendus
	local names = {}
	for _, k in ipairs(sortedKeys(drawings.layers)) do
		local l = drawings.layers[k]
		local lname = l
		if type(l) == "table" then
			lname = l.name
		end
		names[#names + 1] = type(k) .. ":" .. tostring(k) .. "=" .. tostring(lname)
	end
	log("calques lus : " .. table.concat(names, ", "))

	local layer, key = findLayer(drawings.layers)
	if not layer then
		log("calque " .. LAYER_NAME .. " introuvable, rien à poser")
		summary(posed, nBlue, nRed, nCommon, ignored)
		return
	end
	if key ~= LAYER_INDEX then
		log("ATTENTION : le calque " .. LAYER_NAME .. " est à l'index " .. type(key) .. ":" .. tostring(key) .. " et non " .. LAYER_INDEX)
	end
	if type(layer.objects) ~= "table" then
		log("calque " .. LAYER_NAME .. " sans objets, rien à poser")
		summary(posed, nBlue, nRed, nCommon, ignored)
		return
	end

	local n = 0
	for _, k in ipairs(sortedKeys(layer.objects)) do
		local obj = layer.objects[k]
		if type(obj) == "table" and type(obj.name) == "string" and string.find(obj.name, "^DCE[MC]_MK_") then
			local id = ID_BASE + n
			n = n + 1
			local ok, side, reason = pcall(placeMarker, obj, id)
			if not ok then
				reason = side
				side = nil
			end
			if side then
				posed = posed + 1
				if side == "blue" then
					nBlue = nBlue + 1
				elseif side == "red" then
					nRed = nRed + 1
				else
					nCommon = nCommon + 1
				end
			else
				ignored = ignored + 1
				DCE_Markers.ids[id] = nil
				log("IGNORÉ " .. obj.name .. " : " .. tostring(reason))
			end
		end
	end

	DCE_Markers.count = posed
	summary(posed, nBlue, nRed, nCommon, ignored)

	if posed > 0 then
		local okSched, errSched = pcall(timer.scheduleFunction, check, nil, timer.getTime() + CHECK_DELAY_M)
		if not okSched then
			log("contrôle non planifié : " .. tostring(errSched))
		end
	end
end

-- Fonction appelée par le timer : une erreur ici ne doit jamais gêner les autres scripts
local function runSafe(arg, time)
	local ok, err = pcall(run)
	if not ok then
		log("ERREUR à la pose : " .. tostring(err))
	end
	return nil -- ne pas se replanifier
end

-------------------------------------------------------------------------------------------------------
-- Phase de test : trace les S_EVENT_MARK_* reçus pour nos marqueurs (jamais pour ceux des joueurs)
-------------------------------------------------------------------------------------------------------
local function registerEventLog()
	local handler = {}
	function handler:onEvent(event)
		local ok, err = pcall(function()
			if type(event) ~= "table" or not event.idx or not DCE_Markers.ids[event.idx] then
				return
			end
			local label
			if event.id == world.event.S_EVENT_MARK_ADDED then
				label = "S_EVENT_MARK_ADDED"
			elseif event.id == world.event.S_EVENT_MARK_CHANGE then
				label = "S_EVENT_MARK_CHANGE"
			elseif event.id == world.event.S_EVENT_MARK_REMOVED then
				label = "S_EVENT_MARK_REMOVED"
			else
				return
			end
			log(label .. " reçu pour id=" .. tostring(event.idx) .. " " .. tostring(DCE_Markers.ids[event.idx])
				.. " coalition=" .. tostring(event.coalition) .. " initiator=" .. tostring(event.initiator))
		end)
		if not ok then
			log("événement ERREUR : " .. tostring(err))
		end
	end
	world.addEventHandler(handler)
end

-------------------------------------------------------------------------------------------------------
-- Démarrage
-------------------------------------------------------------------------------------------------------
local function init()
	if LOG_EVENTS then
		registerEventLog()
	end
	timer.scheduleFunction(runSafe, nil, timer.getTime() + START_DELAY)
	log("chargé, pose des marqueurs dans " .. START_DELAY .. " s")
end

local ok, err = pcall(init)
if not ok then
	log("ERREUR au chargement : " .. tostring(err))
end
