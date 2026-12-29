--ATO_RG_10_Threats.lua
--Réglages, géométrie des frontières, contexte de menaces, caches et menaces par segment
--Chargé par ATO_RouteGenerator.lua (ne pas charger seul, l'ordre des fichiers compte)
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RG_10_Threats.lua"] = "1.1.0"
-------------------------------------------------------------------------------------------------------

-- REGLAGES (partagés par tous les fichiers ATO_RG_ via la table RouteGen)
RouteGen.assemblePlanePtDist = 20000		-- point Assemble à 20 km de la base (avions)
RouteGen.assembleHeliPtDist  = 2000		-- point Assemble à 2 km de la base (hélicos)
RouteGen.planeJoinMinDist    = 15000		-- distance mini base -> Join / Split (avions)
RouteGen.heliJoinMinDist     = 5000		-- idem hélicos
RouteGen.heliJoinMaxDist     = 8000		-- distance maxi base -> Join / Split (hélicos, la montée est courte)
RouteGen.planeOverflyLimit   = 15000		-- au dela de ce standoff, la cible n'est pas survolée (avions)
RouteGen.heliOverflyLimit    = 3000		-- idem hélicos : canon/roquettes (~2 km) survolent, missiles à allonge non
RouteGen.heliRunOutSeconds   = 30			-- secondes de dégagement après le tir avant l'Egress (hélicos, 90 s pour les avions)
RouteGen.heliEgressClearance = 3500	-- hélicos : le retour Egress->base doit passer au moins à cette distance de la cible (m)
RouteGen.heliEgressStep      = 1000	-- hélicos : pas d'allongement de la distance d'Egress (cap fixe à 90 deg) (m)
RouteGen.heliEgressMaxDist   = 20000	-- hélicos : distance d'Egress maximale (m)
RouteGen.attackAfterIpDist   = 2000		-- m : le point Attack est placé à cette distance après l'IP (loadouts sans standoff, cible survolée)
RouteGen.heliEscortHoldDist  = 2000		-- hélicos en escorte de Transport : cercle d'attente (Egress) à cette distance de la destination (m)

local floor = math.floor


-- Checks if two lines intersect (or line segments if seg is true)
local function findIntersect(l1p1, l1p2, l2p1, l2p2)
	local l1p1x, l1p1y, l1p2x, l1p2y = l1p1.x, l1p1.y, l1p2.x, l1p2.y
	local l2p1x, l2p1y, l2p2x, l2p2y = l2p1.x, l2p1.y, l2p2.x, l2p2.y

	local a1, b1 = l1p2y - l1p1y, l1p1x - l1p2x
	local a2, b2 = l2p2y - l2p1y, l2p1x - l2p2x
	local c1 = a1 * l1p1x + b1 * l1p1y
	local c2 = a2 * l2p1x + b2 * l2p1y

	local det = a1 * b2 - a2 * b1
	if det == 0 then return false, "The lines are parallel." end

	local x = (b2 * c1 - b1 * c2) / det
	local y = (a1 * c2 - a2 * c1) / det

	local min, max = math.min, math.max
	if not (min(l1p1x, l1p2x) <= x and x <= max(l1p1x, l1p2x) and min(l1p1y, l1p2y) <= y and y <= max(l1p1y, l1p2y))
	or not (min(l2p1x, l2p2x) <= x and x <= max(l2p1x, l2p2x) and min(l2p1y, l2p2y) <= y and y <= max(l2p1y, l2p2y)) then
		return false, "The lines don't intersect."
	end

	return x, y
end


-- Détecte si le segment [A, B] croise la frontière ennemie (polygone ou liste de polygones)
function CheckENY_BorderCrossPoint(A, B, enemyBoundary)
	-- enemyBoundary peut être un polygone (table de points) ou une liste de polygones
	local function checkPoly(poly)
		for i = 1, #poly do
			local p1 = poly[i]
			local p2 = poly[i % #poly + 1] -- boucle sur le dernier segment
			local x, y = findIntersect(A, B, p1, p2)
			if x and y then
				return {x = x, y = y}
			end
		end
		return nil
	end

	-- Si c'est une liste de polygones
	if type(enemyBoundary[1]) == "table" and enemyBoundary[1].x == nil then
		for _, poly in ipairs(enemyBoundary) do
			local cross = checkPoly(poly)
			if cross then
				return cross
			end
		end
	else
		-- Un seul polygone
		return checkPoly(enemyBoundary)
	end

	return nil
end


-- Copie indépendante d'une liste de menaces (les listes en cache sont partagées et ne doivent jamais être modifiées)
local function copyThreatTable(src)
	local dst = {}
	for i = 1, #src do
		local t = src[i]
		dst[i] = {
			class = t.class,
			x = t.x,
			y = t.y,
			range = t.range,
			level = t.level,
			SEAD_offset = t.SEAD_offset,
			approachfactor = t.approachfactor,
			poly = t.poly,
		}
	end
	return dst
end


-------------------------------------------------------------------------------------------------------
-- CONTEXTE DE MENACES
-- Tout ce qui ne dépend que du camp ennemi, du jour/nuit, de hélico oui/non, de EWR évitées et des deux
-- altitudes (croisière / attaque) est calculé une seule fois puis conservé d'un GetRoute à l'autre :
-- table des menaces, menaces par segment, routes de contournement. Si les bases de menaces changent
-- (nombre, position, portée), le contexte est refait tout seul. RouteGenResetCache() force la remise à zéro.
-------------------------------------------------------------------------------------------------------
local routeContexts = {}
local routeContextCount = 0
local routeContextMax = 80

function RouteGenResetCache()
	routeContexts = {}
	routeContextCount = 0
end

-- horizon radar, mémorisé (même couple élévation/altitude = même résultat)
local horizonMemo = {}
local function radarHorizon(h1, h2)
	local byH1 = horizonMemo[h1]
	if not byH1 then
		byH1 = {}
		horizonMemo[h1] = byH1
	end
	local v = byH1[h2]
	if v then return v end

	local r = 8500000											--radius of earth (actual value 6371000 currected for refraction of radio waves)
	local d1 = math.sqrt((r + h1) * (r + h1) - r * r)			--distance from radar height to earth tangent point
	local d2 = math.sqrt((r + h2) * (r + h2) - r * r)			--distance from target altitude to earth tangent point
	local alpha1 = math.deg(math.atan(d1 / r))
	local alpha2 = math.deg(math.atan(d2 / r))
	local u1 = 2 * r * math.pi / 360 * alpha1
	local u2 = 2 * r * math.pi / 360 * alpha2
	v = u1 + u2													--total ground distance from radar to target
	byH1[h2] = v
	return v
end

-- empreinte des bases de menaces : détecte un changement entre deux générations
local function threatFingerprint(enemySide)
	local n, a, b = 0, 0, 0
	for _, t in pairs(groundthreats[enemySide]) do
		n = n + 1
		a = a + t.x + t.range
		b = b + t.y + (t.level or 0)
	end
	for _, t in pairs(EWR_DB[enemySide]) do
		n = n + 1
		a = a + t.x + t.range
		b = b + t.y
	end
	for _, t in pairs(Fighterthreats[enemySide]) do
		n = n + 1
		a = a + t.x + t.range
		b = b + t.y + (t.level or 0)
	end
	return n .. "/" .. a .. "/" .. b
end

-- menace sol vue à une altitude donnée : TOUJOURS une nouvelle table (portée et niveau dépendent de l'altitude)
local function groundThreatAt(threat, alt)
	local entry = {
		class = threat.class,
		SEAD_offset = threat.SEAD_offset,
		x = threat.x,
		y = threat.y,
		range = threat.range,
		type = threat.type,
		level = threat.level,
		max_alt = threat.max_alt,
	}
	local maxrange = radarHorizon(threat.elevation, alt + 100)		--maximal range due to radar horizon (alt +100 m for safety)
	if maxrange < entry.range then
		entry.range = maxrange
	end
	if alt <= 100 then
		entry.level = threat.level / 2								--only 50% of threat level is applied as low level clutter bonus
	end
	return entry
end

local function newRouteContext(enemySide, time, is_helicopter, hCruise, hAttack, avoidEWR, fingerprint)
	local ctx = {
		fingerprint = fingerprint,
		gtRef = groundthreats[enemySide],
		ewrRef = EWR_DB[enemySide],
		fighters = Fighterthreats[enemySide],
		hCruise = hCruise,
		hAttack = hAttack,
		avoidEWR = avoidEWR,
		ground = {},		--menaces sol par altitude
		ewr = {},			--EWR/AWACS par altitude
		legFine = {},		--menaces par segment (précision 50 m)
		legCoarse = {},		--menaces par segment (précision 100 m, recherche de chemin)
		ewrPairs = {},		--couples EWR / chasseurs dépendants, par altitude
		paths = {},			--routes de contournement déjà trouvées
	}

	--M28 les helicoptere peuvent voir toutes les défense, meme celles hidden
	ctx.ground[hCruise] = {}
	ctx.ground[hAttack] = {}
	for threat_n, threat in pairs(groundthreats[enemySide]) do
		if (time == "day" or threat.night == true) and (not threat.hidden or is_helicopter) then
			if threat.min_alt <= hCruise and threat.max_alt >= hCruise then		--threat covers cruise alt
				table.insert(ctx.ground[hCruise], groundThreatAt(threat, hCruise))
			end
			if hCruise ~= hAttack then											--attack alt is different than cruise alt
				if threat.min_alt <= hAttack and threat.max_alt >= hAttack then	--threat covers attack alt
					table.insert(ctx.ground[hAttack], groundThreatAt(threat, hAttack))
				end
			end
		end
	end

	--zones d'exclusion en polygone (camp_zones / base_mission)
	AddAvoidPolygonsTo(ctx, enemySide)

	ctx.ewr[hCruise] = {}
	ctx.ewr[hAttack] = {}
	for threat_n, threat in pairs(EWR_DB[enemySide]) do
		local cruisethreatentry = {
			class = threat.class,
			x = threat.x,
			y = threat.y,
			range = threat.range,
		}
		if threat.min_alt <= hCruise and threat.max_alt >= hCruise then
			local maxrange = radarHorizon(threat.elevation, hCruise + 100)
			if maxrange < threat.range then
				cruisethreatentry.range = maxrange
			end
			table.insert(ctx.ewr[hCruise], cruisethreatentry)
		end
		local attackthreatentry = {
			class = threat.class,
			x = threat.x,
			y = threat.y,
			range = threat.range,
		}
		--même altitude : ne pas insérer l'EWR deux fois
		if hCruise ~= hAttack and threat.min_alt <= hAttack and threat.max_alt >= hAttack then
			local maxrange = radarHorizon(threat.elevation, hAttack + 100)
			if maxrange < threat.range then
				attackthreatentry.range = maxrange
			end
			table.insert(ctx.ewr[hAttack], attackthreatentry)
		end
	end

	return ctx
end

local function getRouteContext(enemySide, time, is_helicopter, hCruise, hAttack, avoidEWR)
	local fp = threatFingerprint(enemySide)
	local key = enemySide .. "|" .. tostring(time) .. "|" .. (is_helicopter and "H" or "P") .. "|" .. (avoidEWR and "E" or "-") .. "|" .. hCruise .. "|" .. hAttack
	local ctx = routeContexts[key]

	if ctx and ctx.fingerprint == fp and ctx.gtRef == groundthreats[enemySide]
	and ctx.ewrRef == EWR_DB[enemySide] and ctx.fighters == Fighterthreats[enemySide] then
		return ctx
	end

	if not ctx then
		routeContextCount = routeContextCount + 1
		if routeContextCount > routeContextMax then			--garde-fou mémoire
			RouteGenResetCache()
			routeContextCount = 1
		end
	end

	ctx = newRouteContext(enemySide, time, is_helicopter, hCruise, hAttack, avoidEWR, fp)
	routeContexts[key] = ctx
	return ctx
end


-------------------------------------------------------------------------------------------------------
-- CLES DE CACHE NUMERIQUES (pas de chaînes de caractères : plus rapide, pas d'allocation)
-------------------------------------------------------------------------------------------------------
local function pointCode(p, q)
	return (floor(p.x / q) + 50000) * 100000 + (floor(p.y / q) + 50000)
end

local function pointKey(p)
	return floor(p.x + 0.5) .. "," .. floor(p.y + 0.5)
end

-- cache par segment (A->B == B->A), par altitude, avec une précision de q mètres
local function cachedLeg(cache, q, p1, p2, alt, compute, ctx)
	local c1, c2 = pointCode(p1, q), pointCode(p2, q)
	if c1 > c2 then c1, c2 = c2, c1 end

	local byAlt = cache[alt]
	if not byAlt then
		byAlt = {}
		cache[alt] = byAlt
	end
	local byC1 = byAlt[c1]
	if not byC1 then
		byC1 = {}
		byAlt[c1] = byC1
	end
	local v = byC1[c2]
	if v == nil then
		v = compute(ctx, p1, p2, alt)
		byC1[c2] = v
	end
	return v
end

-- retourne true si ce segment (ordonné p1->p2, altitude, instance) a déjà été exploré, sinon le marque
local function markExplored(cache, p1, p2, alt, instance)
	local c1, c2 = pointCode(p1, 100), pointCode(p2, 100)

	local byInst = cache[instance]
	if not byInst then
		byInst = {}
		cache[instance] = byInst
	end
	local byAlt = byInst[alt]
	if not byAlt then
		byAlt = {}
		byInst[alt] = byAlt
	end
	local byC1 = byAlt[c1]
	if not byC1 then
		byC1 = {}
		byAlt[c1] = byC1
	end
	if byC1[c2] then return true end
	byC1[c2] = true
	return false
end


-------------------------------------------------------------------------------------------------------
-- MENACES SUR UN SEGMENT
-- Retourne une liste de menaces {class,x,y,range,level,SEAD_offset,approachfactor}.
-- La liste est PARTAGEE (cache) : ne jamais la modifier, utiliser copyThreatTable() si besoin.
-------------------------------------------------------------------------------------------------------

-- couples (EWR, chasseurs qui en dépendent et dont les zones se recoupent), calculés une fois par altitude
local function ewrFighterPairs(ctx, leg_alt)
	local list = ctx.ewrPairs[leg_alt]
	if list then return list end

	list = {}
	local ewrs = ctx.ewr[leg_alt]
	local fighters = ctx.fighters
	for e = 1, #ewrs do
		local ewr = ewrs[e]
		if ewr.class == "EWR" then										--only EWR, ignore AWACS (too large area to avoid)
			local dependents = {}
			for f = 1, #fighters do
				local fg = fighters[f]
				local ewr_required = false
				if fg.class == "CAP" then
					if leg_alt >= 3000 then
						ewr_required = false							--CAP does not need ewr at high altitude
					elseif fg.LDSD then
						ewr_required = false							--look down/shoot down capable
					else
						ewr_required = true
					end
				elseif fg.class == "Intercept" then
					ewr_required = true									--needs early warning to take off
				end
				if ewr_required and GetDistance(ewr, fg) < ewr.range + fg.range then
					dependents[#dependents + 1] = fg
				end
			end
			if #dependents > 0 then
				list[#list + 1] = {ewr = ewr, fighters = dependents}
			end
		end
	end

	ctx.ewrPairs[leg_alt] = list
	return list
end

local function legThreatsRaw(ctx, p1, p2, leg_alt)
	local tbl = {}

	-- boîte englobante du segment : une menace dont le cercle ne la touche pas ne peut pas être sur le segment
	local minx, maxx, miny, maxy = p1.x, p2.x, p1.y, p2.y
	if minx > maxx then minx, maxx = maxx, minx end
	if miny > maxy then miny, maxy = maxy, miny end

	--check ground threats
	local ground = ctx.ground[leg_alt]
	for t = 1, #ground do
		local th = ground[t]
		local r = th.range
		if th.x + r >= minx and th.x - r <= maxx and th.y + r >= miny and th.y - r <= maxy then
			local d = GetTangentDistance(p1, p2, th)
			if d < r then															--route passes threat
				tbl[#tbl + 1] = {
					class = th.class,
					x = th.x,
					y = th.y,
					range = r,
					level = th.level,
					SEAD_offset = th.SEAD_offset,
					poly = th.poly,
					approachfactor = 1 - d / r,										--factor how close route passes to threat (1 = on top)
				}
			end
		end
	end

	--check EWR threats (only if loadout should avoid them)
	if ctx.avoidEWR then
		local pairsList = ewrFighterPairs(ctx, leg_alt)
		for i = 1, #pairsList do
			local ewr = pairsList[i].ewr
			local dependents = pairsList[i].fighters
			local bestFactor, bestLevel = 0, nil
			local dEwr = nil
			for f = 1, #dependents do
				local fg = dependents[f]
				if GetTangentDistance(p1, p2, fg) < fg.range then					--route leg is in range of fighterthreat
					dEwr = dEwr or GetTangentDistance(p1, p2, ewr)
					if dEwr < ewr.range then										--route leg is in range of ewr
						local approachfactor = 1 - dEwr / ewr.range
						if approachfactor > bestFactor then
							bestFactor = approachfactor
							bestLevel = fg.level									--capability level of fighter becomes threat level of EWR station
						end
					end
				end
			end
			if bestFactor > 0 then
				tbl[#tbl + 1] = {
					class = ewr.class,
					x = ewr.x,
					y = ewr.y,
					range = ewr.range,
					level = bestLevel,
					approachfactor = bestFactor,
				}
			end
		end
	end

	return tbl
end

local function legThreats(ctx, p1, p2, leg_alt)
	return cachedLeg(ctx.legFine, 50, p1, p2, leg_alt, legThreatsRaw, ctx)
end

local function legThreatsCoarse(ctx, p1, p2, leg_alt)
	return cachedLeg(ctx.legCoarse, 100, p1, p2, leg_alt, legThreatsRaw, ctx)
end


-- partagé avec les autres fichiers ATO_RG_
RouteGen.copyThreatTable = copyThreatTable
RouteGen.getRouteContext = getRouteContext
RouteGen.pointKey = pointKey
RouteGen.markExplored = markExplored
RouteGen.legThreats = legThreats
RouteGen.legThreatsCoarse = legThreatsCoarse
