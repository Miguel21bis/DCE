-- --To provide custom AI Attack Tasks 
--Script attached to mission and executed via trigger
--Functions accessed via LUA Run Script on waypoint
------------------------------------------------------------------------------------------------------- 

GroupStateMemory = GroupStateMemory or {}


local selectedTransport = 0			--util pour embarked
local SAR_HOVER_ONLY = true -- true = recuperation en stationnaire uniquement (pas d'atterrissage)
local attackCounter	= {}
-- Etape 2 (leader) : delai (s) avant le push de la tache d'attaque sur le controleur du GROUPE (leader), dans CustomMixClassAttack.
-- Hypothese : pousse pendant l'action Script du waypoint, la tache du leader peut etre ecrasee. 0 = push immediat (ancien comportement).
local LEADER_PUSH_DELAY = 0
-- Etape 3 (altitude) : l'IA ajoute elle-meme l'altitude du terrain de la cible a l'altitude de la tache Bombing (mesure sur 3 vols).
-- false = on passe l'altitude du WP Attack telle quelle. true = ancien comportement (RADIO -> ASL en ajoutant le terrain).
local ATTACK_ALT_ADD_TERRAIN = false
local falseCycleCount = {}												--table to count how many flights have already attacked and distribute subsequent attacks accordingly

-- ====================================================================================
-- BOMBMON BEGIN  (monitoring des attaques Custom*Attack ; bloc entierement supprimable)
-- ------------------------------------------------------------------------------------
-- RETRAIT   : supprimer tout ce bloc (de "BOMBMON BEGIN" a "BOMBMON END").
--             Les lignes finissant par "--BOMBMON" dans les fonctions sont inoffensives sans ce bloc
--             (if BombMon then ...) : on peut les supprimer ensuite pour faire propre.
-- COUPER    : BombMon.enabled = false
-- SORTIES   : dcs.log, filtre  DCE_BOMBMON|
--             + un rapport par avion : PathDCE.."Debug\\BombMon_<vol>_<n>.lua" (ecrase a chaque evenement)
--
-- MODES (BombMon.mode) :
--   "off"   : rien
--   "light" : PRODUCTION. Aucun fichier, pas d'echantillonnage serre : un suivi toutes les LITE_STEP s (10 s)
--             + evenements DCS. Ecrit seulement des lignes dcs.log destinees a DCE_Manager (format ci-dessous).
--   "full"  : DEBUG. Comportement complet (rapports .lua, PLAN/PUSH/START/PASS/DROP..., early[], samples[])
--   "auto"  : "full" si campL.debug, sinon "light"  (valeur par defaut)
--
-- FORMAT LIGHT (une ligne dcs.log = champs separes par '|'; apres le 5e champ : cle=valeur) :
--   DCE_BOMBMON|LITE_PUSH|<vol>|u<n>|<type>|tag=|tasks=|plan=|miss=|cmdAlt=|wpAlt=|wpType=|bombes=|spd=|agl=|hdg=|d1=|heli=
--   DCE_BOMBMON|LITE_REAC|<vol>|u<n>|<type>|ok=1/0|dSpd=|dHdg=|dAgl=|t=          (1 fois, ~10 s apres le push)
--   DCE_BOMBMON|LITE_DROP|<vol>|u<n>|<type>|t=|agl=|asl=|spd=|d=|src=shot/ammo  (1er largage ; src=ammo = approximatif)
--   DCE_BOMBMON|LITE_END |<vol>|u<n>|<type>|why=|t=|bombes=<debut>><fin>|shots=|passes=|dMin=|minSpd=|maxVz=|dropAGL=|dropT=|lost=|flags=
--   DCE_BOMBMON|LITE_FLIGHT|<vol>|bombes=<larguees>/<total>|units=<n>|flags=         (quand tous les avions du vol sont termines)
--   flags (separes par ',', ou '-') : NO_BOMBS NO_TASK TARGETS_MISSING NO_REACTION NO_DROP PARTIAL_DROP REPASS
--             SLOW(vit<SLOW_SPD en vol >300 m AGL) ZOOM(vz>ZOOM_VZ) LOST_<evt> EARLY_LOSS DAMAGED
-- ====================================================================================
BombMon = {
	enabled   = true,
	mode      = "light",		-- "off" | "light" | "full" | "auto" (voir plus haut)
	report    = true,		-- (mode full) ecrit le rapport par avion (dossier PathDCE.."Debug_InGame\\" necessaire)
	LITE_STEP = 10,			-- s : pas du suivi en mode light
	SLOW_SPD  = 120,		-- m/s : en dessous (en vol, > 300 m AGL) = drapeau SLOW (risque de decrochage)
	ZOOM_VZ   = 60,			-- m/s : vitesse verticale au-dela = drapeau ZOOM (chandelle)
	REAC_SPD  = 3,			-- m/s : variation de vitesse minimale pour dire "l'avion a reagi a la tache"
	REAC_HDG  = 3,			-- deg : variation de cap minimale
	REAC_AGL  = 15,			-- m   : variation de hauteur minimale
	R_IN      = 4000,		-- m : sous cette distance de la cible la plus proche = "en passe"
	R_OUT     = 6000,		-- m : au-dela = passe terminee
	R_NEAR    = 15000,		-- m : debut du comptage des virages
	R_LEFT    = 40000,		-- m : au-dela (apres etre venu) = "a quitte la zone"
	POLL_NEAR = 1,			-- s : pas d'echantillonnage pres de la cible
	POLL_FAR  = 5,			-- s : pas d'echantillonnage loin
	MAX_TIME  = 2400,		-- s : duree max de suivi par avion
	EARLY_TIME = 90,		-- s : duree de la trace precoce apres la pose de la tache (AJOUT ICI)
	EARLY_STEP = 5,			-- s : pas de la trace precoce (AJOUT ICI)
	flights   = {},			-- [flightName] = { recs = {[unitName]=rec}, check = ..., wp = ... }
	units     = {},			-- [unitName]   = rec
}

do
	local MON = BombMon

	---------------------------------------------------------------- utilitaires
	local function J(...)
		local t = {}
		for i = 1, select('#', ...) do t[i] = tostring((select(i, ...))) end
		return table.concat(t, "|")
	end
	local function log(...) env.info("DCE_BOMBMON|" .. J(...)) end
	local function r(v, d)
		if type(v) ~= "number" then return v end
		local m = 10 ^ (d or 0)
		return math.floor(v * m + 0.5) / m
	end

	-- munitions : liste complete + total "bombes" (Weapon.Category 3) + total autres
	local function readAmmo(unit)
		local list, bombs, other = {}, 0, 0
		local ammo = unit:getAmmo()
		if ammo then
			for i = 1, #ammo do
				local a = ammo[i]
				local d = a.desc or {}
				local n = a.count or 0
				list[#list + 1] = { name = d.typeName or d.displayName or "?", n = n, cat = d.category }
				if d.category == 3 then bombs = bombs + n else other = other + n end
			end
		end
		return list, bombs, other
	end

	-- nombre d'objets du decor (MapObject) dans un rayon autour de x,y
	local function sceneryCount(x, y, radius)
		local h = land.getHeight({ x = x, y = y })
		local n, names = 0, {}
		local vol = { id = world.VolumeType.SPHERE, params = { point = { x = x, y = h, z = y }, radius = radius } }
		world.searchObjects(Object.Category.SCENERY, vol, function(o)
			n = n + 1
			if n <= 3 then
				local ok, d = pcall(function() return o:getDesc() end)
				names[#names + 1] = (ok and d and (d.typeName or d.displayName)) or "?"
			end
			return true
		end)
		return n, names, h
	end

	-- points cibles reellement presents dans le ComboTask pousse a l'avion
	local function targetsFromTasks(comboTask)
		local pts, nBomb, cmdAlt = {}, 0, nil
		local tasks = comboTask and comboTask.params and comboTask.params.tasks
		local nTasks = 0
		if tasks then
			nTasks = #tasks
			for i = 1, #tasks do
				local t = tasks[i]
				if t.id == "Bombing" or t.id == "AttackUnit" or t.id == "AttackMapObject" then
					nBomb = nBomb + 1
					local p = t.params
					if p then
						local x, y = tonumber(p.x), tonumber(p.y)
						if x and y then pts[#pts + 1] = { x = x, y = y } end
						if cmdAlt == nil then cmdAlt = tonumber(p.altitude) end
					end
				end
			end
		end
		return pts, nBomb, cmdAlt, nTasks
	end

	-- waypoint "Attack" du plan de vol d'origine (altitude et type d'altitude)
	local function attackWpInfo(flightName)
		local mg = MissGroupByName and MissGroupByName[flightName]
		local pts = mg and mg.route and mg.route.points
		if pts then
			for w = 1, #pts do
				if pts[w].name == "Attack" then
					return { num = w, alt = pts[w].alt, alt_type = pts[w].alt_type, speed = pts[w].speed }
				end
			end
		end
		return nil
	end

	-- les cibles prevues existent-elles ? (une seule fois par vol)
	local function checkPlanned(tag, tl)
		local rep = { planned = 0, missing = 0, lines = {} }
		local function add(ok, label)
			rep.planned = rep.planned + 1
			if not ok then rep.missing = rep.missing + 1 end
			rep.lines[#rep.lines + 1] = (ok and "OK " or "MISSING ") .. label
		end
		local function scen(x, y, label)
			x, y = tonumber(x), tonumber(y)
			if not x or not y then
				add(false, label .. " xy invalide")
				return
			end
			local n, names, h = sceneryCount(x, y, 40)
			add(n > 0, label .. " xy=" .. r(x) .. "," .. r(y) .. " terrainH=" .. r(h) .. " decor40m=" .. n .. " " .. table.concat(names, "/"))
		end
		if type(tl) == "string" then
			local g = Group.getByName(tl)
			add(g and g:isExist() and #g:getUnits() > 0, "groupe " .. tl)
		elseif type(tl) == "table" then
			for i = 1, #tl do
				local e = tl[i]
				if tag == "Mix" then
					local name, class = e[1], e[2]
					if class == "static" then
						add(StaticObject.getByName(name) ~= nil or StaticObject.getByName(tostring(name) .. "-1") ~= nil, "static " .. tostring(name))
					elseif class == "MapObject" or class == nil or class == "nil" then
						scen(e[3], e[4], "mapobject " .. tostring(name))
					else
						add(Unit.getByName(name) ~= nil, "unit " .. tostring(name))
					end
				elseif tag == "Static" then
					add(StaticObject.getByName(e) ~= nil or StaticObject.getByName(tostring(e) .. "-1") ~= nil, "static " .. tostring(e))
				elseif tag == "MapObj" then
					scen(e.x, e.y, "mapobject #" .. i)
				end
			end
		end
		return rep
	end

	local function nearest(pts, x, y)
		local best, bi = nil, 0
		for i = 1, #pts do
			local dx, dy = pts[i].x - x, pts[i].y - y
			local d = math.sqrt(dx * dx + dy * dy)
			if not best or d < best then best, bi = d, i end
		end
		return best, bi
	end

	-- distance horizontale a un point {x,y} (nil si pas de point) -- AJOUT ICI
	local function dist(pt, x, y)
		if not pt then return nil end
		local dx, dy = pt.x - x, pt.y - y
		return math.sqrt(dx * dx + dy * dy)
	end

	-- l'avion a-t-il reagi a la tache poussee ? (vitesse, cap ou hauteur ont change depuis la pose)
	local function reacted(st, spd, hdg, agl)
		local dS = spd - st.spd
		local dH = ((hdg - st.hdg + 540) % 360) - 180
		local dA = agl - st.agl
		local ok = math.abs(dS) >= MON.REAC_SPD or math.abs(dH) >= MON.REAC_HDG or math.abs(dA) >= MON.REAC_AGL
		return ok, r(dS, 1), r(dH), r(dA)
	end

	local finishLite -- defini plus bas (mode light)

	local function hasTask(unit, n)
		local ok, res = pcall(function()
			local c
			if n == 1 then c = unit:getGroup():getController() else c = unit:getController() end
			return c:hasTask()
		end)
		if ok then return res end
		return "?"
	end

	local function bestPass(rec)
		local b
		for i = 1, #rec.passes do
			if not b or rec.passes[i].dMin < b.dMin then b = rec.passes[i] end
		end
		if rec.cur and (not b or rec.cur.dMin < b.dMin) then b = rec.cur end
		return b
	end

	---------------------------------------------------------------- verdict
	local function verdict(rec)
		local f = {}
		local nPass = #rec.passes
		if rec.cur then nPass = nPass + 1 end
		local dropped = rec.bombs0 - rec.bombs

		if rec.bombs0 == 0 then f[#f + 1] = "NO_BOMBS_AT_START(autres munitions=" .. rec.other0 .. ")" end
		if rec.nBombTasks == 0 then f[#f + 1] = "NO_ATTACK_TASK(aucune cible valide dans le plan)" end
		if rec.check and rec.check.missing > 0 then f[#f + 1] = "TARGETS_MISSING(" .. rec.check.missing .. "/" .. rec.check.planned .. ")" end
		if rec.nBombTasks > 0 and #rec.pts == 0 then f[#f + 1] = "NO_XY_IN_TASKS(distance non mesurable)" end
		if nPass == 0 and #rec.pts > 0 then f[#f + 1] = "NEVER_NEAR_TARGET(dMin=" .. tostring(r(rec.dMin)) .. "m)" end

		local b = bestPass(rec)
		if b then
			if b.dMin > 1500 then f[#f + 1] = "PASS_TOO_FAR(dMin=" .. r(b.dMin) .. "m)" end
			-- altitude reelle : celle du 1er largage s'il y en a un, sinon celle du point de passe le plus proche
			local ref, src = b, "passe"
			if rec.drops[1] then ref, src = rec.drops[1], "largage" end
			-- l'IA vole a (altitude de la tache) au-dessus du terrain de la cible : on compare a cette hauteur-la
			local aglCible = ref.asl - (rec.tgtHmin or 0)
			if rec.cmdAlt and math.abs(aglCible - rec.cmdAlt) > 200 then
				f[#f + 1] = "ALT_MISMATCH(cmd=" .. r(rec.cmdAlt) .. " aglCible=" .. r(aglCible) .. " reelASL=" .. r(ref.asl) .. " reelAGL=" .. r(ref.agl) .. " terrainCible=" .. r(rec.tgtHmin) .. " src=" .. src .. ")"
			end
			if b.agl < 150 then f[#f + 1] = "LOW_AGL(" .. r(b.agl) .. "m a dMin)" end
		end

		if dropped > 0 then
			f[#f + 1] = "DROPPED " .. dropped .. "/" .. rec.bombs0
		elseif rec.bombs0 > 0 and nPass >= 1 then
			f[#f + 1] = "PASSED_NO_DROP(passes=" .. nPass .. ")"
		end
		if rec.shots > 0 and dropped == 0 then f[#f + 1] = "SHOT_EVENT_BUT_AMMO_UNCHANGED(" .. rec.shots .. ")" end
		-- la tache poussee a-t-elle eu un effet ? (compare le depart a la trace precoce, ~6 s apres)
		local e2 = rec.early[2]
		if e2 and rec.start and rec.nBombTasks > 0 then
			local ok, dS, dH, dA = reacted(rec.start, e2.spd, e2.hdg, e2.agl)
			if not ok then f[#f + 1] = "NO_REACTION(t+" .. e2.t .. "s dVit=" .. dS .. " dCap=" .. dH .. " dAGL=" .. dA .. ")" end
		end
		if rec.minSpd and rec.minSpd < MON.SLOW_SPD then f[#f + 1] = "SLOW(vitMin=" .. r(rec.minSpd) .. "m/s en vol)" end
		if rec.maxVz and rec.maxVz > MON.ZOOM_VZ then f[#f + 1] = "ZOOM(vzMax=" .. r(rec.maxVz) .. "m/s)" end
		if rec.bombs > 0 then f[#f + 1] = "WARN_BOMBS_NOT_DROPPED(reste " .. rec.bombs .. "/" .. rec.bombs0 .. ")" end

		if rec.death then
			f[#f + 1] = "LOST(" .. rec.death.ev .. " AGL=" .. tostring(r(rec.death.agl)) .. " vit=" .. tostring(r(rec.death.spd)) .. " distCible=" .. tostring(r(rec.death.d)) .. " distCible1=" .. tostring(r(rec.death.d1)) .. " bombes=" .. rec.bombs .. ")" -- AJOUT ICI : distCible1
			if rec.death.t and rec.death.t <= MON.EARLY_TIME then f[#f + 1] = "EARLY_LOSS(t+" .. rec.death.t .. "s, voir early[] du rapport)" end -- AJOUT ICI
		end
		if rec.lifeMin < 0.99 then
			local who = {}
			for i = 1, #rec.hits do who[#who + 1] = rec.hits[i].by .. "/" .. rec.hits[i].wpn end
			f[#f + 1] = "DAMAGED(vie min " .. r(rec.lifeMin * 100) .. "% par " .. (#who > 0 and table.concat(who, ", ") or "inconnu: collision/sol/ou aucun HIT event") .. ")"
		end
		f[#f + 1] = "TURNS(demi-tours=" .. math.floor(rec.turnDeg / 180) .. " cap cumule=" .. r(rec.turnDeg) .. "deg)"
		f[#f + 1] = "PASSES(" .. nPass .. ")"
		return table.concat(f, " ; ")
	end

	---------------------------------------------------------------- rapport fichier
	local function writeReport(rec)
		if not MON.report then return end
		if not (io and io.open and PathDCE and TableSerialization) then
			if not MON.reportWarned then
				MON.reportWarned = true
				log("WARN", "writeReport", "io / PathDCE / TableSerialization indisponible")
			end
			return
		end
		local ok, err = pcall(function()
			local dir = PathDCE .. "Debug_InGame\\"
			if lfs and lfs.mkdir then lfs.mkdir(dir) end
			local fname = rec.flight:gsub("[%p%c%s]", "_")
			local path = dir .. "BombMon_" .. fname .. "_" .. rec.n .. ".lua"
			local f, e = io.open(path, "w")
			if f then
				f:write("BombMon_report = " .. TableSerialization(rec, 0))
				f:close()
				log("REPORT", path)
			else
				log("ERR", "writeReport io.open", tostring(path) .. " : " .. tostring(e))
			end
		end)
		if not ok then log("ERR", "writeReport", err) end
	end

	local function finish(rec, reason, t)
		if rec.done then return end
		if rec.lite then return finishLite(rec, reason, t) end
		rec.done = true
		rec.endReason = reason
		rec.tEnd = t
		rec.verdict = verdict(rec)
		log("VERDICT", rec.flight, "u" .. rec.n, rec.unit, "fin=" .. reason, "t+" .. r(t - rec.t0) .. "s", rec.verdict)
		writeReport(rec)

		local fl = MON.flights[rec.flight]
		if fl then
			local all, tot0, tot = true, 0, 0
			for _, rr in pairs(fl.recs) do
				if not rr.done then all = false end
				tot0 = tot0 + rr.bombs0
				tot = tot + rr.bombs
			end
			if all then
				log("FLIGHT_SUMMARY", rec.flight, "bombes larguees " .. (tot0 - tot) .. "/" .. tot0, (tot > 0) and "WARN_BOMBS_NOT_DROPPED" or "ok")
			end
		end
	end

	---------------------------------------------------------------- suivi periodique
	local function poll(rec, t)
		if rec.done then return nil end
		local unit = Unit.getByName(rec.unit)
		if not unit or not unit:isExist() then
			finish(rec, "UNIT_GONE", t)
			return nil
		end

		local p = unit:getPoint()
		local h = land.getHeight({ x = p.x, y = p.z })
		local agl = p.y - h
		local v = unit:getVelocity()
		local spd = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
		local pos = unit:getPosition()
		local hdg = math.deg(math.atan2(pos.x.z, pos.x.x)) % 360

		local d, ti = nil, 0
		if #rec.pts > 0 then d, ti = nearest(rec.pts, p.x, p.z) end
		if d and (not rec.dMin or d < rec.dMin) then rec.dMin = d end
		local d1 = dist(rec.pts[1], p.x, p.z) -- AJOUT ICI : distance a la 1re cible de l'avion

		-- bombes restantes / largage
		local _, bombs = readAmmo(unit)
		if bombs < rec.bombs then
			local drop = { t = r(t - rec.t0, 1), n = rec.bombs - bombs, d = r(d), agl = r(agl), asl = r(p.y), spd = r(spd), x = r(p.x), y = r(p.z) }
			rec.drops[#rec.drops + 1] = drop
			rec.bombs = bombs
			log("DROP", rec.flight, "u" .. rec.n, rec.unit, "n=" .. drop.n, "reste=" .. bombs, "distCible=" .. tostring(drop.d), "AGL=" .. drop.agl, "ASL=" .. drop.asl, "vit=" .. drop.spd)
			writeReport(rec)
		end

		-- virages (cumul des variations de cap, une fois proche de la zone)
		if d and d < MON.R_NEAR and not rec.nearSince then rec.nearSince = t end
		if rec.nearSince and rec.lastHdg then
			local dh = ((hdg - rec.lastHdg + 540) % 360) - 180
			rec.turnDeg = rec.turnDeg + math.abs(dh)
		end
		rec.lastHdg = hdg

		-- passes (hysteresis R_IN / R_OUT)
		if d then
			if not rec.cur and d < MON.R_IN then
				rec.cur = { t = r(t - rec.t0, 1), bombsIn = bombs, dMin = d, agl = agl, asl = p.y, spd = spd, vs = v.y, tgt = ti, tmin = t }
			elseif rec.cur then
				if d < rec.cur.dMin then
					rec.cur.dMin, rec.cur.agl, rec.cur.asl, rec.cur.spd, rec.cur.vs, rec.cur.tgt, rec.cur.tmin = d, agl, p.y, spd, v.y, ti, t
				end
				if d > MON.R_OUT then
					local c = rec.cur
					c.bombsOut = bombs
					c.hasTask = hasTask(unit, rec.n)
					c.dMin, c.agl, c.asl, c.spd, c.vs = r(c.dMin), r(c.agl), r(c.asl), r(c.spd), r(c.vs)
					rec.passes[#rec.passes + 1] = c
					rec.cur = nil
					log("PASS", rec.flight, "u" .. rec.n, rec.unit, "passe#" .. #rec.passes, "dMin=" .. c.dMin, "AGL=" .. c.agl, "ASL=" .. c.asl, "vit=" .. c.spd, "vz=" .. c.vs,
						"bombes " .. c.bombsIn .. "->" .. c.bombsOut, "cibleTaskRestante=" .. tostring(c.hasTask), "cmdAlt=" .. tostring(rec.cmdAlt))
					writeReport(rec)
				end
			end
		end

		-- degats
		local life, life0 = unit:getLife(), rec.life0
		if life0 and life0 > 0 then
			local ratio = life / life0
			if ratio < rec.lifeMin - 0.01 then
				rec.lifeMin = ratio
				log("DAMAGE", rec.flight, "u" .. rec.n, rec.unit, "vie=" .. r(ratio * 100) .. "%", "AGL=" .. r(agl), "distCible=" .. tostring(r(d)))
				writeReport(rec)
			end
		end

		-- trace compacte pres de la cible
		if d and d < 8000 and #rec.samples < 300 then
			rec.samples[#rec.samples + 1] = { t = r(t - rec.t0, 1), d = r(d), agl = r(agl), spd = r(spd), hdg = r(hdg), b = bombs }
		end
		-- AJOUT ICI (debut) : trace precoce, sans condition de distance
		local te = t - rec.t0
		if te <= MON.EARLY_TIME and t >= (rec.nextEarly or 0) then
			rec.nextEarly = t + MON.EARLY_STEP - 0.5
			rec.early[#rec.early + 1] = { t = r(te, 1), d1 = r(d1), d = r(d), agl = r(agl), asl = r(p.y), spd = r(spd), hdg = r(hdg), vz = r(v.y), b = bombs }
		end
		-- AJOUT ICI (fin)
		rec.last = { t = t, d = d, d1 = d1, agl = agl, spd = spd } -- AJOUT ICI : d1
		-- vitesse mini en vol (> 300 m AGL) et vz maxi : detection decrochage / chandelle (pas pour les helicos)
		if not rec.heli and agl > 300 and (t - rec.t0) > 20 and (not rec.minSpd or spd < rec.minSpd) then rec.minSpd = spd end
		if (t - rec.t0) > 5 and (not rec.maxVz or v.y > rec.maxVz) then rec.maxVz = v.y end

		-- a quitte la zone (RTB) : on previent une fois
		if d and rec.nearSince and d > MON.R_LEFT and not rec.leftWarned then
			rec.leftWarned = true
			log("LEFT_AREA", rec.flight, "u" .. rec.n, rec.unit, "bombes " .. rec.bombs .. "/" .. rec.bombs0, (rec.bombs > 0) and "WARN_BOMBS_NOT_DROPPED" or "ok", "passes=" .. #rec.passes)
			writeReport(rec)
		end

		-- fins
		if not unit:inAir() and (t - rec.t0) > 60 then
			finish(rec, "LANDED", t)
			return nil
		end
		if (t - rec.t0) > MON.MAX_TIME then
			finish(rec, "TIMEOUT", t)
			return nil
		end
		if d and d < MON.R_NEAR * 0.7 then return t + MON.POLL_NEAR end
		return t + MON.POLL_FAR
	end

	---------------------------------------------------------------- mode LIGHT (production)
	local function fmt(v) return tostring(r(v)) end

	local function isHeli(unit)
		local heli = false
		pcall(function()
			local dd = unit:getDesc()
			heli = (dd and dd.category == ((Unit.Category and Unit.Category.HELICOPTER) or 1))
		end)
		return heli
	end

	-- 1er largage constate (src = "shot" : evenement DCS, exact ; "ammo" : constat au suivi, approximatif)
	local function liteDrop(rec, src)
		if rec.drop1 then return end
		local unit = Unit.getByName(rec.unit)
		if not unit or not unit:isExist() then return end
		local p = unit:getPoint()
		local v = unit:getVelocity()
		local agl = p.y - land.getHeight({ x = p.x, y = p.z })
		local spd = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
		local d
		if #rec.pts > 0 then d = nearest(rec.pts, p.x, p.z) end
		local now = timer.getTime()
		rec.drop1 = { t = now - rec.t0, agl = agl, asl = p.y, spd = spd, d = d, src = src }
		rec.dropT = now
		log("LITE_DROP", rec.flight, "u" .. rec.n, rec.utype, "t=" .. fmt(now - rec.t0), "agl=" .. fmt(agl), "asl=" .. fmt(p.y), "spd=" .. fmt(spd), "d=" .. fmt(d), "src=" .. src)
	end

	local function liteFlags(rec)
		local f = {}
		local dropped = rec.bombs0 - rec.bombs
		if rec.bombs0 == 0 then f[#f + 1] = "NO_BOMBS" end
		if rec.nBombTasks == 0 then f[#f + 1] = "NO_TASK" end
		if rec.check and rec.check.missing > 0 then f[#f + 1] = "TARGETS_MISSING" end
		if rec.reac and not rec.reac.ok and rec.nBombTasks > 0 then f[#f + 1] = "NO_REACTION" end
		if rec.bombs0 > 0 and dropped == 0 then f[#f + 1] = "NO_DROP" end
		if rec.bombs > 0 and dropped > 0 then f[#f + 1] = "PARTIAL_DROP" end
		if rec.nPass >= 2 then f[#f + 1] = "REPASS" end
		if rec.minSpd and rec.minSpd < MON.SLOW_SPD then f[#f + 1] = "SLOW" end
		if rec.maxVz and rec.maxVz > MON.ZOOM_VZ then f[#f + 1] = "ZOOM" end
		if rec.death then
			f[#f + 1] = "LOST_" .. rec.death.ev
			if rec.death.t and rec.death.t <= MON.EARLY_TIME then f[#f + 1] = "EARLY_LOSS" end
		end
		if rec.lifeMin < 0.99 then f[#f + 1] = "DAMAGED" end
		return f
	end

	finishLite = function(rec, reason, t)
		if rec.done then return end
		rec.done = true
		-- munitions restantes : derniere lecture possible
		local unit = Unit.getByName(rec.unit)
		if unit and unit:isExist() then
			pcall(function()
				local _, b = readAmmo(unit)
				rec.bombs = b
			end)
		end
		local fl = liteFlags(rec)
		local lost = "-"
		if rec.death then
			lost = rec.death.ev .. "(agl=" .. fmt(rec.death.agl) .. ",spd=" .. fmt(rec.death.spd) .. ",d=" .. fmt(rec.death.d) .. ")"
		end
		log("LITE_END", rec.flight, "u" .. rec.n, rec.utype, "why=" .. reason, "t=" .. fmt(t - rec.t0),
			"bombes=" .. rec.bombs0 .. ">" .. rec.bombs, "shots=" .. rec.shots, "passes=" .. rec.nPass,
			"dMin=" .. fmt(rec.dMin), "minSpd=" .. fmt(rec.minSpd), "maxVz=" .. fmt(rec.maxVz),
			"dropAGL=" .. fmt(rec.drop1 and rec.drop1.agl), "dropT=" .. fmt(rec.drop1 and rec.drop1.t),
			"lost=" .. lost, "flags=" .. (#fl > 0 and table.concat(fl, ",") or "-"))

		local f = MON.flights[rec.flight]
		if f then
			local all, tot0, tot, n = true, 0, 0, 0
			local ff = {}
			for _, rr in pairs(f.recs) do
				n = n + 1
				if not rr.done then all = false end
				tot0 = tot0 + rr.bombs0
				tot = tot + rr.bombs
				if rr.lite and rr.done then
					local x = liteFlags(rr)
					for i = 1, #x do ff[x[i]] = true end
				end
			end
			if all then
				local names = {}
				for k in pairs(ff) do names[#names + 1] = k end
				table.sort(names)
				log("LITE_FLIGHT", rec.flight, "bombes=" .. (tot0 - tot) .. "/" .. tot0, "units=" .. n, "flags=" .. (#names > 0 and table.concat(names, ",") or "-"))
			end
		end
	end

	-- suivi leger : toutes les LITE_STEP s. Aucun fichier, aucune table qui grossit.
	local function pollLite(rec, t)
		if rec.done then return nil end
		local unit = Unit.getByName(rec.unit)
		if not unit or not unit:isExist() then
			finish(rec, "UNIT_GONE", t)
			return nil
		end
		local te = t - rec.t0
		local p = unit:getPoint()
		local agl = p.y - land.getHeight({ x = p.x, y = p.z })
		local v = unit:getVelocity()
		local spd = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)

		-- l'avion a-t-il reagi a la tache ? (une seule fois, au 1er suivi, ~LITE_STEP s apres la pose)
		if not rec.reac then
			local pos = unit:getPosition()
			local hdg = math.deg(math.atan2(pos.x.z, pos.x.x)) % 360
			local ok, dS, dH, dA = reacted(rec.start, spd, hdg, agl)
			rec.reac = { ok = ok }
			log("LITE_REAC", rec.flight, "u" .. rec.n, rec.utype, "ok=" .. (ok and 1 or 0), "dSpd=" .. tostring(dS), "dHdg=" .. tostring(dH), "dAgl=" .. tostring(dA), "t=" .. fmt(te))
		end

		-- distance a la cible la plus proche, passes (hysteresis R_IN / R_OUT)
		local d
		if #rec.pts > 0 then d = nearest(rec.pts, p.x, p.z) end
		if d then
			if not rec.dMin or d < rec.dMin then rec.dMin = d end
			if d < MON.R_NEAR then rec.near = true end
			if not rec.inPass and d < MON.R_IN then
				rec.inPass = true
				rec.nPass = rec.nPass + 1
			elseif rec.inPass and d > MON.R_OUT then
				rec.inPass = false
			end
		end

		-- vitesse mini en vol, vz maxi (pas pour les helicos)
		if not rec.heli and agl > 300 and te > 20 and (not rec.minSpd or spd < rec.minSpd) then rec.minSpd = spd end
		if te > 5 and (not rec.maxVz or v.y > rec.maxVz) then rec.maxVz = v.y end

		-- degats (sans ligne de log : le minimum sort dans LITE_END)
		if rec.life0 and rec.life0 > 0 then
			local ratio = unit:getLife() / rec.life0
			if ratio < rec.lifeMin then rec.lifeMin = ratio end
		end

		-- munitions : 1 lecture sur 3 (getAmmo construit des tables)
		rec.k = rec.k + 1
		if rec.k % 3 == 0 then
			local _, bombs = readAmmo(unit)
			if bombs < rec.bombs then
				rec.bombs = bombs
				rec.dropT = t
				if not rec.drop1 then liteDrop(rec, "ammo") end
			end
		end
		rec.last = { t = t, d = d, agl = agl, spd = spd }

		-- fins
		if not unit:inAir() and te > 60 then
			finish(rec, "LANDED", t)
			return nil
		end
		if rec.near and d and d > MON.R_LEFT then
			finish(rec, "LEFT_AREA", t)
			return nil
		end
		if rec.bombs0 > 0 and rec.bombs == 0 and not rec.inPass and rec.dropT and (t - rec.dropT) > 60 then
			finish(rec, "DONE", t)
			return nil
		end
		if te > MON.MAX_TIME then
			finish(rec, "TIMEOUT", t)
			return nil
		end
		return t + MON.LITE_STEP
	end

	local function pushLite(flightName, n, comboTask, tag, targetList, unit, uname, now)
		local pts, nBomb, cmdAlt, nTasks = targetsFromTasks(comboTask)
		local fl = MON.flights[flightName]
		if not fl then
			fl = { recs = {}, tag = tag, t0 = now, wp = attackWpInfo(flightName), check = checkPlanned(tag, targetList) }
			MON.flights[flightName] = fl
		end
		local _, bombs = readAmmo(unit)
		local sp, sv, spos = unit:getPoint(), unit:getVelocity(), unit:getPosition()
		local start = {
			asl = r(sp.y),
			agl = r(sp.y - land.getHeight({ x = sp.x, y = sp.z })),
			spd = r(math.sqrt(sv.x * sv.x + sv.y * sv.y + sv.z * sv.z)),
			hdg = r(math.deg(math.atan2(spos.x.z, spos.x.x)) % 360),
		}
		local d1
		if pts[1] then d1 = dist(pts[1], sp.x, sp.z) end
		local heli = isHeli(unit)
		local rec = {
			lite = true, flight = flightName, n = n, unit = uname, utype = unit:getTypeName(), tag = tag,
			t0 = now, nTasks = nTasks, nBombTasks = nBomb, check = fl.check, pts = pts, cmdAlt = cmdAlt,
			bombs0 = bombs, bombs = bombs, life0 = unit:getLife0(), lifeMin = 1, hits = {}, shots = 0,
			start = start, k = 0, nPass = 0, heli = heli,
		}
		MON.units[uname] = rec
		fl.recs[uname] = rec
		local wp = fl.wp or {}
		log("LITE_PUSH", flightName, "u" .. n, rec.utype, "tag=" .. tag, "tasks=" .. nTasks, "plan=" .. fl.check.planned, "miss=" .. fl.check.missing,
			"cmdAlt=" .. fmt(cmdAlt), "wpAlt=" .. tostring(wp.alt), "wpType=" .. tostring(wp.alt_type), "bombes=" .. bombs,
			"spd=" .. tostring(start.spd), "agl=" .. tostring(start.agl), "hdg=" .. tostring(start.hdg), "d1=" .. fmt(d1), "heli=" .. (heli and 1 or 0))
		timer.scheduleFunction(pollLite, rec, now + MON.LITE_STEP)
	end

	---------------------------------------------------------------- point d'entree des hooks
	-- BombMon.Push(flightName, n, comboTask, tag, targetList)
	local function push(flightName, n, comboTask, tag, targetList)
		if not MON.enabled then return end
		local grp = Group.getByName(flightName)
		local unit = grp and grp:getUnit(n)
		if not unit then
			log("PUSH", flightName, "u" .. tostring(n), "ERR unite introuvable")
			return
		end
		local now = timer.getTime()
		local uname = unit:getName()

		local old = MON.units[uname]
		if old and not old.done then finish(old, "REPUSH", now) end

		-- choix du mode (auto : full si campL.debug, sinon light)
		local mode = MON.mode
		if mode == "auto" then mode = (campL and campL.debug) and "full" or "light" end
		if mode == "off" then return end
		if mode == "light" then
			pushLite(flightName, n, comboTask, tag, targetList, unit, uname, now)
			return
		end

		local pts, nBomb, cmdAlt, nTasks = targetsFromTasks(comboTask)

		local fl = MON.flights[flightName]
		if not fl then
			fl = { recs = {}, tag = tag, t0 = now, wp = attackWpInfo(flightName), check = checkPlanned(tag, targetList) }
			MON.flights[flightName] = fl
			log("PLAN", flightName, "tag=" .. tag, "cibles prevues=" .. fl.check.planned, "absentes=" .. fl.check.missing)
			for i = 1, #fl.check.lines do log("PLAN", flightName, fl.check.lines[i]) end
			if fl.wp then
				log("PLAN", flightName, "wp Attack #" .. fl.wp.num, "alt=" .. tostring(fl.wp.alt), "alt_type=" .. tostring(fl.wp.alt_type), "vit=" .. tostring(fl.wp.speed))
			else
				log("PLAN", flightName, "wp Attack introuvable (nom different ?)")
			end
		end

		local ammoList, bombs, other = readAmmo(unit)
		local hMin, hMax
		for i = 1, #pts do
			local hh = land.getHeight({ x = pts[i].x, y = pts[i].y })
			if not hMin or hh < hMin then hMin = hh end
			if not hMax or hh > hMax then hMax = hh end
		end
		local pl = nil
		if unit.getPlayerName then pl = unit:getPlayerName() end

		-- AJOUT ICI (debut) : etat de l'avion a la pose de la tache
		local sp = unit:getPoint()
		local sv = unit:getVelocity()
		local spos = unit:getPosition()
		local start = {
			x = r(sp.x), y = r(sp.z), asl = r(sp.y),
			agl = r(sp.y - land.getHeight({ x = sp.x, y = sp.z })),
			spd = r(math.sqrt(sv.x * sv.x + sv.y * sv.y + sv.z * sv.z)),
			hdg = r(math.deg(math.atan2(spos.x.z, spos.x.x)) % 360),
		}
		if pts[1] then
			local dx, dy = pts[1].x - sp.x, pts[1].y - sp.z
			start.d1 = r(math.sqrt(dx * dx + dy * dy))
			start.brg1 = r(math.deg(math.atan2(dy, dx)) % 360)
		end
		-- AJOUT ICI (fin)

		local rec = {
			flight = flightName, n = n, unit = uname, utype = unit:getTypeName(), tag = tag, player = pl,
			t0 = now, nTasks = nTasks, nBombTasks = nBomb, nPlanned = fl.check.planned,
			pts = pts, cmdAlt = cmdAlt, tgtHmin = hMin, tgtHmax = hMax, wp = fl.wp, check = fl.check,
			ammo0 = ammoList, bombs0 = bombs, other0 = other, bombs = bombs,
			life0 = unit:getLife0(), lifeMin = 1,
			passes = {}, drops = {}, hits = {}, samples = {}, shots = 0,
			start = start, early = {}, -- AJOUT ICI
			turnDeg = 0, heli = isHeli(unit),
		}
		MON.units[uname] = rec
		fl.recs[uname] = rec

		local am = {}
		for i = 1, #ammoList do am[#am + 1] = ammoList[i].n .. "x" .. ammoList[i].name .. "(cat" .. tostring(ammoList[i].cat) .. ")" end
		log("PUSH", flightName, "u" .. n, uname, rec.utype, "tag=" .. tag, "tasks=" .. nTasks, "tachesAttaque=" .. nBomb .. "/" .. fl.check.planned,
			"cmdAlt=" .. tostring(cmdAlt), "terrainCible=" .. tostring(r(hMin)) .. ".." .. tostring(r(hMax)), "bombes=" .. bombs, "autres=" .. other)
		log("AMMO", flightName, "u" .. n, table.concat(am, " ; "))
		log("START", flightName, "u" .. n, uname, "pos=" .. start.x .. "," .. start.y, "AGL=" .. start.agl, "ASL=" .. start.asl, "vit=" .. start.spd, "cap=" .. start.hdg,
			"cible1 dist=" .. tostring(start.d1), "gisement=" .. tostring(start.brg1)) -- AJOUT ICI
		if nBomb == 0 then log("WARN", flightName, "u" .. n, "AUCUNE TACHE D'ATTAQUE dans le ComboTask (cibles absentes ?)") end
		if bombs == 0 then log("WARN", flightName, "u" .. n, "AUCUNE BOMBE (cat 3) detectee dans getAmmo, voir ligne AMMO") end

		timer.scheduleFunction(poll, rec, now + 1)
	end

	function MON.Push(...)
		local ok, err = pcall(push, ...)
		if not ok then env.info("DCE_BOMBMON|ERR|Push|" .. tostring(err)) end
	end

	---------------------------------------------------------------- evenements DCS
	local function unitName(o)
		if not o then return nil end
		local ok, nm = pcall(function() return o:getName() end)
		if ok then return nm end
		return nil
	end
	local function typeName(o)
		if not o then return "?" end
		local ok, nm = pcall(function() return o:getTypeName() end)
		if ok and nm then return nm end
		return "?"
	end

	local function onEvent(e)
		if not MON.enabled or not e then return end
		local E = world.event
		local id = e.id

		if id == E.S_EVENT_HIT then
			local rec = MON.units[unitName(e.target) or ""]
			if rec and not rec.done and not rec.lite then
				local h = { t = r(timer.getTime() - rec.t0, 1), by = (unitName(e.initiator) or "?") .. "[" .. typeName(e.initiator) .. "]", wpn = typeName(e.weapon) }
				rec.hits[#rec.hits + 1] = h
				log("HIT", rec.flight, "u" .. rec.n, rec.unit, "par=" .. h.by, "arme=" .. h.wpn, "t+" .. h.t)
			end

		elseif id == E.S_EVENT_SHOT then
			local rec = MON.units[unitName(e.initiator) or ""]
			if rec and not rec.done then
				if rec.lite then
					-- light : on ne compte que les bombes (les missiles air-air ne comptent pas), 1re ligne seulement
					local okc, wd = pcall(function() return e.weapon:getDesc() end)
					if okc and wd and wd.category == 3 then
						rec.shots = rec.shots + 1
						if rec.shots == 1 then liteDrop(rec, "shot") end
					end
				else
					rec.shots = rec.shots + 1
					log("SHOT", rec.flight, "u" .. rec.n, rec.unit, "arme=" .. typeName(e.weapon), "t+" .. r(timer.getTime() - rec.t0, 1))
				end
			end

		elseif id == E.S_EVENT_CRASH or id == E.S_EVENT_DEAD or id == E.S_EVENT_PILOT_DEAD or id == E.S_EVENT_EJECTION then
			local rec = MON.units[unitName(e.initiator) or ""]
			if rec and not rec.done then
				local evn = (id == E.S_EVENT_CRASH and "CRASH") or (id == E.S_EVENT_DEAD and "DEAD") or (id == E.S_EVENT_PILOT_DEAD and "PILOT_DEAD") or "EJECTION"
				local l = rec.last or {}
				rec.death = { ev = evn, t = r(timer.getTime() - rec.t0, 1), agl = l.agl, spd = l.spd, d = l.d, d1 = l.d1 } -- AJOUT ICI : d1
				finish(rec, evn, timer.getTime())
			end

		elseif id == E.S_EVENT_LAND then
			local rec = MON.units[unitName(e.initiator) or ""]
			if rec and not rec.done and (timer.getTime() - rec.t0) > 30 then
				finish(rec, "LAND_EVENT", timer.getTime())
			end
		end
	end

	local handler = {}
	function handler:onEvent(e)
		local ok, err = pcall(onEvent, e)
		if not ok then env.info("DCE_BOMBMON|ERR|onEvent|" .. tostring(err)) end
	end
	if not MON.handlerAdded then
		MON.handlerAdded = true
		world.addEventHandler(handler)
	end

	env.info("DCE_BOMBMON|READY|monitoring bombardement actif (BombMon.enabled=" .. tostring(MON.enabled) .. " mode=" .. tostring(MON.mode) .. ")")
end
-- ====================================================================================
-- BOMBMON END
-- ====================================================================================

-- cherche un statique par son nom, sinon par nom.."-1" (nom du groupe -> nom de l'unite)
local function getStaticByName(name)
	local o = StaticObject.getByName(name)
	if not o then o = StaticObject.getByName(tostring(name) .. "-1") end
	return o
end

--TODO encore utile?
local baseFullName =
{
	["Sukhumi"]  = "Sukhumi-Babushara";
	["Anapa"]  = "Anapa-Vityazevo";
	["Maykop"]  = "Maykop-Khanskaya";
	["Sochi"]  = "Sochi-Adler";
	["Senaki"]  = "Senaki-Kolkhi";
	["Mineralnye"]  = "Mineralnye Vody";
	["Tbilisi"]  = "Tbilisi-Lochini";
}

-- AJOUT ICI (debut) : helper altitude RADIO -> ASL, a placer AVANT la fonction (ex: juste avant "----- attack group -----")
--DCS attend une altitude barometrique (ASL) pour la tache Bombing. Si le waypoint "Attack" est en RADIO (AGL), on ajoute l'altitude du terrain a la cible
local attackAltIsRadio = {} -- cache [flightName] = true/false
local function AttackAltASL(flightName, x, y, attackAlt)
	local alt = tonumber(attackAlt)
	if not alt then return nil end
	if not ATTACK_ALT_ADD_TERRAIN then return alt end -- AJOUT ICI (etape 3) : l'IA ajoute deja le terrain de la cible

	local isRadio = attackAltIsRadio[flightName]
	if isRadio == nil then
		isRadio = false
		local mg = MissGroupByName[flightName]
		local pts = mg and mg.route and mg.route.points
		if pts then
			for w = 1, #pts do
				if pts[w].name == "Attack" then
					isRadio = (pts[w].alt_type == "RADIO")
					break
				end
			end
		end
		attackAltIsRadio[flightName] = isRadio
	end

	if isRadio then
		local px, py = tonumber(x), tonumber(y)
		if px and py then
			return alt + land.getHeight({ x = px, y = py })
		end
	end
	return alt
end
-- AJOUT ICI (fin)

----- attack group -----
--allows each wingman of a flight to attack its own target in a vahicle/ship group simultaneously, then proceed to Egress point to join up (flight would not climb during egress if wingmen would joing leader imediately after attack)
function CustomGroupAttack(flightName, targetName, expend, weaponType, attackType, attackAlt, taskId)
	
	env.info("DCE_CustomGroupAttack start| "..tostring(flightName))


	-- Weapon.Category
	-- SHELL     0
	-- MISSILE   1
	-- ROCKET    2
	-- BOMB      3

	local function execute(arg)
		local arg2_Cntrl = arg[1]
		local arg2_ComboTask = arg[2]
		local arg2_n = arg[3]
		local current_time = timer.getTime()

        if campL.debug then
            --export custom mission log
            local logStr = "ComboTask = " .. TableSerialization(arg2_ComboTask, 0)
            local flightNameClean = flightName:gsub('[%p%c%s]', '_')
            local logFile = io.open(
            PathDCE ..
            "Debug\\" .. flightNameClean .. "_" .. arg2_n ..
            "_" .. "CustomGroupAttack" .. "_" .. tostring(current_time) .. ".lua", "w")
            if logFile then
                logFile:write(logStr)
                logFile:close()
            else
                env.info("DCE_CustomGroupAttack: Failed to open log file for writing.")
            end
        end
		
		if BombMon then BombMon.Push(flightName, arg2_n, arg2_ComboTask, "Mix", targetName) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)

		arg2_Cntrl:pushTask(arg2_ComboTask)									--push task to front of task list	

		env.info("DCE_CustomGroupAttack | fin")
	end

	local targetGroup = Group.getByName(targetName)						--get target group
    if targetGroup then                          --target group exists
        local idTypeStrike = "Bombing"
        -- if (weaponType == 4161536 or weaponType == 14) and id_task == "CAS" then	-- Guided bombs or ASM M54_a
        if taskId == "CAS" or taskId == "Pinpoint Strike" then --  M54_a		
            idTypeStrike = "AttackUnit"
        else
            idTypeStrike = "Bombing"
        end

        if attackCounter[targetName] then                    --counter with number of flights that have already attacked this target
            attackCounter[targetName] = attackCounter[targetName] + 1 --increase counter by one
        else                                                 --no flight has attacked this target yet
            attackCounter[targetName] = 1                    --set to one
        end
        local attackN = attackCounter[targetName]

        local target = targetGroup:getUnits() --get target units

        if attackType ~= "Dive" then
            attackType = nil
        end

        local flight = Group.getByName(flightName) --get group of attacking flight
        local wingman = flight:getUnits()    --get list of units from attacking flights

		local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER
		env.info("DCE_ATTACK_ALT|Group|" .. tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))

        local egressWP

        local flightPlan = MissGroupByName[flightName].route.points
        for w = 1, #flightPlan do        --iterate through all group waypoints
            if string.find(flightPlan[w].name, "Egress") then
                egressWP = flightPlan[w] --store Egress waypoint
                break
            end
        end

        for n = 1, #wingman do         --iterate through all aircraft in flight
            local cntrl
            if n == 1 then             --for leader
                cntrl = flight:getController() --get controller of group
            else                       --for wingmen
                cntrl = wingman[n]:getController() --get controller of individual aircraft in flight
                -- cntrl:resetTask()					
                -- cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
            end


            local comboTask = { --define combo task to hold multiple attack tasks
                id = 'ComboTask',
                params = {
                    tasks = {},
                },
            }

            for t = #target, 1, -1 do --iterate thourgh targets
                if not target[t]:isExist() then
                    -- env.info("DCE_CustomGroupAttack |"..tostring(t))
                    table.remove(target, t)
                end
            end

            for t = 1, #target do --iterate thourgh targets
                --each wingman gets one attack task for each target
                local num = t + math.ceil((n - 1) * (#target / #wingman)) --distribute target numbers across flight
                num = num + attackN - 1                       --increase target number to adjust for previous attacks
                while num > #target do
                    num = num - #target
                end

				local targetTempPos = {
					x = target[num]:getPoint().x,
					y = target[num]:getPoint().z,
				}

                -- env.info("DCE_CustomGroupAttack num? |"..tostring(num))

                local task_entry = { --define attack task
                    ["enabled"] = true,
                    ["auto"] = false,
                    ["id"] = "Bombing",
                    ["number"] = #comboTask.params.tasks + 1,
                    ["params"] = {
						["x"] = targetTempPos.x,
						["y"] = targetTempPos.y,
                        ["expend"] = expend,
                        ["weaponType"] = tonumber(weaponType),
                        ["groupAttack"] = false,
                        ["attackType"] = attackType,
                        ["attackQtyLimit"] = false,
                        ["attackQty"] = 1,
                        -- ["altitudeEdited"] = true,
						["altitudeEnabled"] = not isHelo,
						-- ["altitude"] = (not isHelo) and tonumber(attackAlt) or nil,
						["altitude"] = (not isHelo) and AttackAltASL(flightName, targetTempPos.x, targetTempPos.y, attackAlt) or nil, -- AJOUT ICI (remplace tonumber(attackAlt) : RADIO -> ASL)
                        ["directionEnabled"] = false,
                        ["direction"] = 0,
                    },
                }

				if (not isHelo) and (tonumber(attackAlt) or 0) > 0 then
					task_entry.altitudeEnabled = true
				end

                --auto expend
                if ((expend == "Auto" or target[num]:getDesc().category == 3) and idTypeStrike == "AttackUnit") or idTypeStrike == "AttackUnit" then --if auto expend or target unit is a ship
                    local existId = tonumber(target[num]:getID())
                    env.info("DCE_CustomGroupAttack existId? |" .. tostring(existId))
                    if existId then
                        task_entry.id = "AttackUnit" --attack unit instead of bombing task
                        task_entry.params.unitId = existId
                    end

                    -- if existId ~= nil and existId ~= false  then
                    -- 	env.info("DCE_CustomGroupAttack: passe G2 ")
                    -- end
                end

                if expend == "All" and t > 1 and weaponType ~= "ASM" then
                    -- env.info("DCE_CustomGroupAttack: passe G3 ")
                    break
                end

                env.info("DCE_CustomGroupAttack |" .. tostring(flightName) .. "| |" .. tostring(task_entry["id"]))

                table.insert(comboTask.params.tasks, task_entry)
            end

			if n > 1 and egressWP and egressWP.x then             --for all wingmen
                local missionTask = { --mission task to store go-to Egress waypoint task for wingmen (wingmen need to fly to Egress individually, otherwise out-of-formation flight will not climb during egress)
                    id = 'Mission',
                    params = {
                        route = {
                            points = {}
                        }
                    }
                }
                table.insert(missionTask.params.route.points, egressWP)                                  --add egress waypoint into MissionTask
                missionTask.params.route.points[1].x = missionTask.params.route.points[1].x +
                math.random(-500, 500)                                                                   --add some randomness to egress waypoint location to prevent all aircraft in flight converging on same point
                missionTask.params.route.points[1].y = missionTask.params.route.points[1].y + math.random(-500, 500)
                missionTask.params.route.points[1].alt = missionTask.params.route.points[1].alt + math.random(-100, 100)
                table.insert(comboTask.params.tasks, missionTask) --add mission task fly to Egress waypoint individually, where the task will end and the wingmen will join their leader
            end

            -- local nextSecond = math.ceil(timer.getTime()) + 1
            -- if AgendaSeconde[nextSecond] then
            -- 	local i = 1
            -- 	repeat
            -- 		nextSecond = nextSecond + 1
            -- 		i = i + 1
            -- 	until not AgendaSeconde[nextSecond] or i > 1000
            -- 	AgendaSeconde[nextSecond] = true
            -- else
            -- 	AgendaSeconde[nextSecond] = true
            -- end
            -- timer.scheduleFunction(execute, {cntrl, comboTask, n} ,nextSecond)

			execute({ cntrl, comboTask, n })
        end
    end

end


----- attack multiple static objects -----
--allows each wingman of a flight to attack its own individual target simultaneously, then proceed to Egress point to join up (flight would not climb during egress if wingmen would joing leader imediately after attack)
function CustomStaticAttack(flightName, targetList, expend, weaponType, attackType, attackAlt, id_task)
	
	env.info("DCE_CustomStaticAttack | start| "..tostring(flightName))

	local function execute(arg)
		local cntrl = arg[1]
		local comboTask = arg[2]
		local n = arg[3]
		local current_time = timer.getTime()

		if campL.debug then
			--export custom mission log
			local logStr = "ComboTask = " .. TableSerialization(comboTask, 0)
			local FlightNameClean = flightName:gsub('[%p%c%s]', '_')
			local logFile = io.open(PathDCE.."Debug\\"..FlightNameClean.."_"..n.."_".. "CustomStaticAttack_"..tostring(current_time)..".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				env.info("DCE_CustomStaticAttack: Failed to open log file for writing.")
			end
		end

        if BombMon then BombMon.Push(flightName, n, comboTask, "Mix", targetList) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)
		
		cntrl:pushTask(comboTask)									--push task to front of task list	

		env.info("DCE_CustomStaticAttack | fin")
	end

	local idTypeStrike  = "Bombing"
	if id_task == "CAS" then												--  M54_a		
		idTypeStrike  = "AttackUnit"
	else
		idTypeStrike  = "Bombing"
	end

	if attackCounter[targetList[1]] then									--counter with number of flights that have already attacked this target
		attackCounter[targetList[1]] = attackCounter[targetList[1]] + 1		--increase counter by one
	else																	--no flight has attacked this target yet
		attackCounter[targetList[1]] = 1									--set to one
	end
	local AttackN = attackCounter[targetList[1]]

	env.info("DCE_CustomStaticAttack : AttackN "..tostring(AttackN))

	if attackType ~= "Dive" then
		attackType = nil
	end

	local flight = Group.getByName(flightName)						--get group of attacking flight
	local wingman = flight:getUnits()								--get list of units from attacking flights

	local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER
	env.info("DCE_ATTACK_ALT|Group|" .. tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))
		
	local EgressWP
	for coalition_name,coal in pairs(env.mission.coalition) do
		local stop = false
		for country_n,country in pairs(coal.country) do
			if country.plane then
				for group_n,group in pairs(country.plane.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if country.helicopter then
				for group_n,group in pairs(country.helicopter.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if stop then
				break
			end
		end
		if stop then
			break
		end
	end

	for n = 1, #wingman do											--iterate through all aircraft in flight
		local cntrl
		if n == 1 then												--for leader
			cntrl = flight:getController()							--get controller of group
		else														--for wingmen
			cntrl = wingman[n]:getController()						--get controller of individual aircraft in flight
			cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
		end

		local ComboTask = {											--define combo task to hold multiple attack tasks
			id = 'ComboTask',
			params = {
				tasks = {},
			},
		}

		for t = 1, #targetList do									--iterate thourgh targets

			--each wingman gets one attack task for each target	
			local num = t + math.ceil((n - 1) * (#targetList / #wingman))	--distribute target numbers across flight
			num = num + AttackN - 1											--increase target number to adjust for previous attacks
			while num > #targetList do
				num = num - #targetList
			end

			local staticName = targetList[num]
			local staticTemp = false

			env.info("DCE_CustomStaticAttack :StaticName AA |"..tostring(staticName).."|")

			if  StaticObject.getByName(staticName) then
				staticTemp = StaticObject.getByName(staticName)
				env.info("DCE_CustomStaticAttack found BB |"..tostring(staticName).."|")
			else
				staticName = staticName.."-1"
				staticTemp = StaticObject.getByName(staticName)
				if staticTemp then
					env.info("DCE_CustomStaticAttack found CC-1 |"..tostring(staticName).."|")
				end
			end

			if staticTemp then							--make sure that static object still exists
			
				local targetTempPos = {
					x = staticTemp:getPoint().x,
					y = staticTemp:getPoint().z,
				}

				-- local targetID = StaticObject.getByName(TargetList[num]):getID()	--get static object ID
				local targetID = staticTemp:getID()	--get static object ID

				local task_entry = {									--define attack task
					["enabled"] = true,
					["auto"] = false,
					["id"] = idTypeStrike,
					["number"] = #ComboTask.params.tasks + 1,
					["params"] = {
						["x"] = targetTempPos.x,
						["y"] = targetTempPos.y,
						["expend"] = expend,
						["weaponType"] = tonumber(weaponType),
						["groupAttack"] = false,
						["attackType"] = attackType,
						["attackQtyLimit"] = false,
						["attackQty"] = 1,
						-- ["altitudeEdited"] = true,
						["altitudeEnabled"] = not isHelo,
                        -- ["altitude"] = (not isHelo) and tonumber(attackAlt) or nil,
						["altitude"] = (not isHelo) and AttackAltASL(flightName, targetTempPos.x, targetTempPos.y, attackAlt) or nil, -- AJOUT ICI (remplace tonumber(attackAlt) : RADIO -> ASL)
						["directionEnabled"] = false,
						["direction"] = 0,
					},
				}

				--auto expend
				if  idTypeStrike == "AttackUnit" then
					task_entry["id"] = "AttackUnit"
					task_entry.params["unitId"] = tonumber(targetID)
					task_entry.params["attackQtyLimit"] = false
					task_entry.params["x"] = nil
					task_entry.params["y"] = nil
				end

				-- ["stopCondition"] = 
				-- {
				-- 	["time"] = tonumber(UntilTime),
				-- 	-- ["duration"] = tonumber(var_duration),
				-- }

				env.info("DCE_CustomStaticAttack: CustomStaticAttack DD |"..tostring(flightName).."| |"..tostring(task_entry["id"]))

				table.insert(ComboTask.params.tasks, task_entry)

			end
		end

		local nextSecond = math.ceil(timer.getTime()) + 1
		if AgendaSeconde[nextSecond] then
			local i = 1
			repeat
				nextSecond = nextSecond + 1
				i = i + 1
			until not AgendaSeconde[nextSecond] or i > 1000
			AgendaSeconde[nextSecond] = true
		else
			AgendaSeconde[nextSecond] = true
		end

		timer.scheduleFunction(execute, {cntrl, ComboTask, n} , nextSecond)

	end
end

-- AJOUT ICI (debut) : reglages CustomMixClassAttack (selection des cibles, nombre de taches)
local MIX_SELECT = {
	enabled  = true,	-- false = ancien comportement (toutes les cibles de la liste)
	radius   = 3000,	-- m : rayon du groupe de cibles autour de l'ancre
	minKeep  = 6,		-- nombre mini de cibles gardees
	perPlane = 2,		-- cibles gardees par avion (garde = max(minKeep, perPlane x nb avions))
}
local MAX_TASKS_ALL = 2	-- expend "All" : nb max de taches Bombing par avion (0 = pas de limite)

-- position {x,y} d'une entree {nom, classe, x, y} si la cible est encore la, sinon nil
local function mixTargetPos(e)
	local name, class = e[1], e[2]
	if class == "static" then
		local o = getStaticByName(name)
		if o and o:isExist() and o:getLife() > 0 then
			local p = o:getPoint()
			return p.x, p.z
		end
	elseif class == "MapObject" or class == nil or class == "nil" then
		local x, y = tonumber(e[3]), tonumber(e[4])
		if x and y then return x, y end		-- objet du decor : etat non verifiable, on le garde
	else
		local o = Unit.getByName(name)
		if o and o:isExist() and o:getLife() > 0 then
			local p = o:getPoint()
			return p.x, p.z
		end
	end
	return nil
end

-- garde un groupe de cibles intactes autour de la cible la plus proche du leader, tirees au hasard
local function mixSelectTargets(flightName, targetList, leader, nPlanes)
	if not MIX_SELECT.enabled or not leader then return targetList end

	local lp = leader:getPoint()
	local valid = {}
	for i = 1, #targetList do
		local x, y = mixTargetPos(targetList[i])
		if x then
			local dx, dy = x - lp.x, y - lp.z
			valid[#valid + 1] = { e = targetList[i], x = x, y = y, dLead2 = dx * dx + dy * dy }
		end
	end
	if #valid == 0 then
		env.info("DCE_BOMBMON|SELECT|" .. tostring(flightName) .. "|aucune cible intacte sur " .. #targetList)
		return {}	-- liste vide : aucune tache, comme avant
	end

	-- ancre = cible intacte la plus proche du leader
	local anchor = valid[1]
	for i = 2, #valid do
		if valid[i].dLead2 < anchor.dLead2 then anchor = valid[i] end
	end
	for i = 1, #valid do
		local dx, dy = valid[i].x - anchor.x, valid[i].y - anchor.y
		valid[i].dAnc = math.sqrt(dx * dx + dy * dy)
	end
	table.sort(valid, function(a, b) return a.dAnc < b.dAnc end)

	-- nombre de cibles dans le rayon (la liste est triee, l'ancre est la 1re)
	local inR = 0
	for i = 1, #valid do
		if valid[i].dAnc <= MIX_SELECT.radius then inR = i else break end
	end

	-- tirage au hasard parmi les cibles du rayon (melange des inR premieres)
	for i = inR, 2, -1 do
		local j = math.random(1, i)
		valid[i], valid[j] = valid[j], valid[i]
	end
	-- si le groupe est trop petit, les cibles suivantes (les plus proches de l'ancre) completent

	local nKeep = math.max(MIX_SELECT.minKeep, MIX_SELECT.perPlane * nPlanes)
	local sel, dMax = {}, 0
	for i = 1, math.min(nKeep, #valid) do
		sel[i] = valid[i].e
		if valid[i].dAnc > dMax then dMax = valid[i].dAnc end
	end

	env.info("DCE_BOMBMON|SELECT|" .. tostring(flightName) .. "|gardees=" .. #sel .. "/" .. #targetList
		.. "|intactes=" .. #valid .. "|dansRayon=" .. inR .. "|rayon=" .. MIX_SELECT.radius
		.. "|ancre=" .. tostring(anchor.e[1]) .. "|distLeaderAncre=" .. math.floor(math.sqrt(anchor.dLead2) + 0.5)
		.. "|ecartMax=" .. math.floor(dMax + 0.5))
	return sel
end
-- AJOUT ICI (fin)

----- attack multiple all class objects -----
--allows each wingman of a flight to attack its own individual target simultaneously, then proceed to Egress point to join up (flight would not climb during egress if wingmen would joing leader imediately after attack)
function CustomMixClassAttack(flightName, targetList, expend, weaponType, attackType, attackAlt, id_task)
	env.info("DCE_CustomMixClassAttack | start| " .. tostring(flightName))


	--{cntrl, comboTask, n}
	local function execute(arg)
		local cntrl = arg[1]
		local comboTask = arg[2]
		local n = arg[3]
		local current_time = timer.getTime()

		if campL.debug then
			--export custom mission log
			local logStr = "ComboTask = " .. TableSerialization(comboTask, 0)
			local flightNameClean = flightName:gsub('[%p%c%s]', '_')
			local logFile = io.open(
			PathDCE .. "Debug\\" ..
			flightNameClean .. "_" .. n .. "_" .. "CustomMixClasscAttack_" .. tostring(current_time) .. ".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				-- env.info("DCE_CustomMixClassAttack: Failed to open log file for writing.")
			end
		end

		if BombMon then BombMon.Push(flightName, n, comboTask, "Mix", targetList) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)

		cntrl:pushTask(comboTask)                                               --push task to front of task list

		-- env.info("DCE_CustomMixClassAttack | fin")
	end

	-- AJOUT ICI (etape 2) : version protegee, utilisee pour le push differe du leader
	local function executeSafe(arg)
		local ok, err = pcall(execute, arg)
		if not ok then env.info("DCE_CustomMixClassAttack | push differe leader ERR | " .. tostring(flightName) .. " | " .. tostring(err)) end
		return nil
	end

	local idTypeStrike = "Bombing"
	-- if id_task == "CAS" then										--  M54_a
	-- 	idTypeStrike  = "AttackUnit"  --TODO a confirmer que cela fonctionne sur un static
	-- end

	if attackCounter[targetList[1]] then                          --counter with number of flights that have already attacked this target
		attackCounter[targetList[1]] = attackCounter[targetList[1]] + 1 --increase counter by one
	else                                                          --no flight has attacked this target yet
		attackCounter[targetList[1]] = 1                          --set to one
	end
	local AttackN = attackCounter[targetList[1]]

	-- env.info("DCE_CustomMixClassAttack : AttackN "..tostring(AttackN))

	if attackType ~= "Dive" then
		attackType = nil
	end

	local flight = Group.getByName(flightName) --get group of attacking flight
	local wingman = flight:getUnits()       --get list of units from attacking flights

	targetList = mixSelectTargets(flightName, targetList, wingman[1], #wingman) -- AJOUT ICI (garde quelques cibles intactes proches du leader)

	local EgressWP
	for coalition_name, coal in pairs(env.mission.coalition) do
		local stop = false
		for country_n, country in pairs(coal.country) do
			if country.plane then
				for group_n, group in pairs(country.plane.group) do
					-- if flightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do --iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w] --store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if country.helicopter then
				for group_n, group in pairs(country.helicopter.group) do
					-- if flightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do --iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w] --store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if stop then
				break
			end
		end
		if stop then
			break
		end
	end

	local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER

	env.info("DCE_ATTACK_ALT|" ..
	tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))

	for n = 1, #wingman do                                          --iterate through all aircraft in flight
		local cntrl
		if n == 1 then                                              --for leader
			cntrl = flight:getController()                          --get controller of group
		else                                                        --for wingmen
			cntrl = wingman[n]:getController()                      --get controller of individual aircraft in flight
			cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) --set to evade fire again, as controller for individual unit does not take over options from parent group
		end

		local comboTask = { --define combo task to hold multiple attack tasks
			id = 'ComboTask',
			params = {
				tasks = {},
			},
		}

		for t = 1, #targetList do                                         --iterate thourgh targets
			if expend == "All" and MAX_TASKS_ALL > 0 and #comboTask.params.tasks >= MAX_TASKS_ALL then break end -- AJOUT ICI (limite des taches en "All")
			--each wingman gets one attack task for each target
			local num = t + math.ceil((n - 1) * (#targetList / #wingman)) --distribute target numbers across flight
			num = num + AttackN - 1                                       --increase target number to adjust for previous attacks
			while num > #targetList do
				num = num - #targetList
			end

			local targetName = targetList[num][1]
			local targetClass = targetList[num][2]
			local targetX = tonumber(targetList[num][3])
			local targetY = tonumber(targetList[num][4])
			local targetTemp = false
			local targetTempPos = {}
			local targetID

			-- env.info("DCE_CustomMixClassAttack :targetName AA |"..tostring(targetName).."|targetClass: "..tostring(targetClass))

			if targetClass == "static" then
				targetTemp = getStaticByName(targetName)
				if targetTemp then
					targetTempPos = {
						x = targetTemp:getPoint().x,
						y = targetTemp:getPoint().z,
					}
					-- idTypeStrike  = "AttackUnit"
					-- targetID = targetTemp:getID()

					idTypeStrike  = "Bombing"

					-- env.info("DCE_CustomMixClassAttack static found BB1 |"..tostring(targetName).."|")
					-- _affiche(targetTemp, "targetName StaticObject.getByName")
				end
			elseif (targetClass == "MapObject" or targetClass == nil or targetClass == "nil") then
				targetTempPos = {
					x = targetX,
					y = targetY,
				}
				targetTemp    = true
				idTypeStrike  = "Bombing"

				-- env.info("DCE_CustomMixClassAttack MapObject found BB2 |"..tostring(targetName).."|")
			elseif targetClass == "nil" then
				targetTempPos = {
					x = targetX,
					y = targetY,
				}
				targetTemp    = true
				idTypeStrike  = "Bombing"

				-- env.info("DCE_CustomMixClassAttack MapObject found BB22 |"..tostring(targetName).."|")
			else --if targetClass == "vehicle" then
				targetTemp = Unit.getByName(targetName)
				if targetTemp then
					targetTempPos = {
						x = targetTemp:getPoint().x,
						y = targetTemp:getPoint().z,
					}
					-- idTypeStrike  = "AttackUnit"
					-- targetID = targetTemp:getID()

					idTypeStrike  = "Bombing"

					-- env.info("DCE_CustomMixClassAttack vehicle found BB3 |"..tostring(targetName).."|")
				end
			end

			if targetTemp then --make sure that static object still exists
				-- env.info("DCE_CustomMixClassAttack: DD1 ")

				local task_entry = { --define attack task
					["enabled"] = true,
					["auto"] = false,
					["id"] = idTypeStrike,
					["number"] = #comboTask.params.tasks + 1,
					["name"] = "task: " .. tostring(id_task) .. " class: " .. tostring(targetClass),
					["params"] = {
						["x"] = targetTempPos.x,
						["y"] = targetTempPos.y,
						["expend"] = expend,
						["weaponType"] = tonumber(weaponType),
						["groupAttack"] = false,
						["attackType"] = attackType,
						["attackQtyLimit"] = false,
						["attackQty"] = 1,
						-- ["altitudeEdited"] = true,
						["altitudeEnabled"] = not isHelo,
						["altitude"] = (not isHelo) and AttackAltASL(flightName, targetTempPos.x, targetTempPos.y, attackAlt) or nil,                                 -- AJOUT ICI (remplace tonumber(attackAlt) : RADIO -> ASL)
						["directionEnabled"] = false,
						["direction"] = 0,
					},
				}

				--auto expend
				if idTypeStrike == "AttackUnit" then
					task_entry["id"] = "AttackUnit"
					task_entry.params["unitId"] = tonumber(targetID)
					task_entry.params["attackQtyLimit"] = false
					task_entry.params["x"] = nil
					task_entry.params["y"] = nil
				end

				-- ["stopCondition"] =
				-- {
				-- 	["time"] = tonumber(UntilTime),
				-- 	-- ["duration"] = tonumber(var_duration),
				-- }

				-- env.info("DCE_CustomMixClassAttack: CustomStaticAttack DD |"..tostring(flightName).."| |"..tostring(task_entry["id"]))

				table.insert(comboTask.params.tasks, task_entry)
			end
		end

		if n == 1 and LEADER_PUSH_DELAY > 0 then -- AJOUT ICI (etape 2) : leader = controleur du groupe, push differe
			timer.scheduleFunction(executeSafe, { cntrl, comboTask, n }, timer.getTime() + LEADER_PUSH_DELAY)
		else
			execute({ cntrl, comboTask, n })
		end
	end
end


----- attack multiple map objects -----
--allows each wingman of a flight to attack its own individual target simultaneously, then proceed to Egress point to join up (flight would not climb during egress if wingmen would joing leader imediately after attack)
function CustomMapObjectAttack(flightName, targetList, expend, weaponType, attackType, attackAlt, id_task)
	
	env.info("DCE_CustomMapObjectAttack:  | start| "..tostring(flightName))

	local idTypeStrike  = "Bombing"

	local function execute(arg)
		local cntrl = arg[1]
		local comboTask = arg[2]
		local n = arg[3]
		local current_time = timer.getTime()

		if campL.debug then
			--export custom mission log
			local logStr = "ComboTask = " .. TableSerialization(comboTask, 0)
			local FlightNameClean = flightName:gsub('[%p%c%s]', '_')
			local logFile = io.open(PathDCE.."Debug\\"..FlightNameClean.."_"..n.."_CustomMapObjectAttack_"..tostring(current_time)..".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				env.info("DCE_CustomMapObjectAttack: Failed to open log file for writing.")
			end
		end

		if BombMon then BombMon.Push(flightName, n, comboTask, "Mix", targetList) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)

		cntrl:pushTask(comboTask)									--push task to front of task list	

		env.info("DCE_CustomMapObjectAttack | fin")
	end


	-- if id_task == "CAS" then
	-- 	idTypeStrike  = "Bombing"											--  M54_a
	-- end

	if attackCounter[targetList[1].x .. targetList[1].y] then															--counter with number of flights that have already attacked this target
		attackCounter[targetList[1].x .. targetList[1].y] = attackCounter[targetList[1].x .. targetList[1].y] + 1		--increase counter by one
	else																												--no flight has attacked this target yet
		attackCounter[targetList[1].x .. targetList[1].y] = 1															--set to one
	end
	local AttackN = attackCounter[targetList[1].x .. targetList[1].y]

	if attackType ~= "Dive" then
		attackType = nil
	end

	local flight = Group.getByName(flightName)						--get group of attacking flight
	local wingman = flight:getUnits()								--get list of units from attacking flights

	local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER
	env.info("DCE_ATTACK_ALT|Group|" .. tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))

	local EgressWP
	for coalition_name,coal in pairs(env.mission.coalition) do
		local stop = false
		for country_n,country in pairs(coal.country) do
			if country.plane then
				for group_n,group in pairs(country.plane.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if country.helicopter then
				for group_n,group in pairs(country.helicopter.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if stop then
				break
			end
		end
		if stop then
			break
		end
	end

	for n = 1, #wingman do											--iterate through all aircraft in flight
		local cntrl
		if n == 1 then												--for leader
			cntrl = flight:getController()							--get controller of group
		else														--for wingmen
			cntrl = wingman[n]:getController()						--get controller of individual aircraft in flight
			cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
		end

		local ComboTask = {											--define combo task to hold multiple attack tasks
			id = 'ComboTask',
			params = {
				tasks = {},
			},
		}

		for t = 1, #targetList do									--iterate thourgh targets

			--each wingman gets one attack task for each target
			local num = t + math.ceil((n - 1) * (#targetList / #wingman))	--distribute target numbers across flight
			num = num + AttackN - 1											--increase target number to adjust for previous attacks
			while num > #targetList do
				num = num - #targetList
			end

			local targetTempPos = {
				x = targetList[num].x,
				y = targetList[num].y,
			}

			local task_entry = {									--define attack task
				["enabled"] = true,
				["auto"] = false,
				["id"] = idTypeStrike,
				["number"] = #ComboTask.params.tasks + 1,
				["params"] = {
					["x"] = targetTempPos.x,
					["y"] = targetTempPos.y,
					["expend"] = expend,
					["weaponType"] = tonumber(weaponType),
					["groupAttack"] = false,
					["attackType"] = attackType,
					-- ["attackQtyLimit"] = false,
					["attackQty"] = 1,
					["altitudeEdited"] = not isHelo,
					["altitudeEnabled"] = not isHelo,
                    -- ["altitude"] = (not isHelo) and tonumber(attackAlt) or nil,
					["altitude"] = (not isHelo) and AttackAltASL(flightName, targetTempPos.x, targetTempPos.y, attackAlt) or nil, -- AJOUT ICI (remplace tonumber(attackAlt) : RADIO -> ASL)
					["directionEnabled"] = false,
					["direction"] = 0,
				},
			}

			--auto expend
			if expend == "Auto" and id_task ~= "CAS" then
				task_entry["id"] = "AttackMapObject"
				-- task_entry.params["attackQtyLimit"] = false		-- + CTS_debug12 strike ASM B52 , bizarrement, lorsque attackQtyLimit=true cela permet de tirer tous les missiles d'un coup
			end

			if expend == "All" and #ComboTask.params.tasks == 1 then
				env.info("DCE_CustomMapObjectAttack: All break "..tostring(#ComboTask.params.tasks))
				break
			elseif expend == "Half" and #ComboTask.params.tasks == 2 then
				env.info("DCE_CustomMapObjectAttack: Half break "..tostring(#ComboTask.params.tasks))
				break
			end

			env.info("DCE_CustomMapObjectAttack |"..tostring(flightName).."| |"..tostring(task_entry["id"]).."|#tasks|"..tostring(#ComboTask.params.tasks))

			table.insert(ComboTask.params.tasks, task_entry)
		end


		local nextSecond = math.ceil(timer.getTime()) + 1
		if AgendaSeconde[nextSecond] then
			local i = 1
			repeat
				nextSecond = nextSecond + 1
				i = i + 1
			until not AgendaSeconde[nextSecond] or i > 1000
			AgendaSeconde[nextSecond] = true
		else
			AgendaSeconde[nextSecond] = true
		end

		timer.scheduleFunction(execute, {cntrl, ComboTask, n} , nextSecond)


	end
end


----- attack aircraft on ground -----
--allows each wingman of a flight to attack its own target aircraft on ground simultaneously, then proceed to Egress point to join up (flight would not climb during egress if wingmen would joing leader imediately after attack)
function CustomAirbaseAttack(flightName, targetPos, expend, weaponType, attackType, attackAlt)
	
	if attackCounter[targetPos.x .. targetPos.y] then													--counter with number of flights that have already attacked this target
		attackCounter[targetPos.x .. targetPos.y] = attackCounter[targetPos.x .. targetPos.y] + 1		--increase counter by one
	else																								--no flight has attacked this target yet
		attackCounter[targetPos.x .. targetPos.y] = 1													--set to one
	end
	local AttackN = attackCounter[targetPos.x .. targetPos.y]

	if attackType ~= "Dive" then
		attackType = nil
	end

	local flight = Group.getByName(flightName)						--get group of attacking flight
	local wingman = flight:getUnits()								--get list of units from attacking flights

	local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER
	env.info("DCE_ATTACK_ALT|Group|" .. tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))
	
	local EgressWP
	for coalition_name,coal in pairs(env.mission.coalition) do
		local stop = false
		for country_n,country in pairs(coal.country) do
			if country.plane then
				for group_n,group in pairs(country.plane.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if country.helicopter then
				for group_n,group in pairs(country.helicopter.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if stop then
				break
			end
		end
		if stop then
			break
		end
	end

	--search for aircraft on ground and build target list
	local targetList = {}

	local function Found(u)
		if u:getCoalition() ~= wingman[1]:getCoalition() then								--unit is hostile
			local desc = u:getDesc()														--get unit description
			if desc.category == 0 or desc.category == 1 then								--unit is an aircraft or helicopter
				if u:inAir() == false then													--aircraft is on ground
					local uV = u:getVelocity()												--get aircraft speed
					if (desc.category == 0 and uV.x == 0 and uV.y == 0 and uV.z == 0) or desc.category == 1 then	--aircraft is stationary/parked	(doesn't work for helicopters because for helos getVelocity returns IAS not absolute speed)	
						local uPvec3 = u:getPoint()												--get aircraft point
						table.insert(targetList, {x = uPvec3.x, y = uPvec3.z})						--insert x-y coordinates into targetlist
					end
				end
			end
		end
		return true																			--continue search
	end

	local searchArea = {
		id = world.VolumeType.SPHERE,
		params = {
			point = {
				x = targetPos.x,
				y = land.getHeight({ x = targetPos.x, y = targetPos.y }),
				z = targetPos.y,
			},
			radius = 4500
		}
	}
	world.searchObjects(Object.Category.UNIT, searchArea, Found)

	if #targetList > 0 then												--if there is a target
		for n = 1, #wingman do											--iterate through all aircraft in flight
			local cntrl
			if n == 1 then												--for leader
				cntrl = flight:getController()							--get controller of group
			else														--for wingmen
				cntrl = wingman[n]:getController()						--get controller of individual aircraft in flight
				cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
			end

			local comboTask = {											--define combo task to hold multiple attack tasks
				id = 'ComboTask',
				params = {
					tasks = {},
				},
			}

			local num = 1 + math.ceil((n - 1) * (#targetList / #wingman))	--distribute target numbers across flight
			num = num + AttackN - 1											--increase target number to adjust for previous attacks
			while num > #targetList do
				num = num - #targetList
			end

			local targetTempPos = {
				x = targetList[num].x,
				y = targetList[num].y,
			}

			local task_entry = {									--define attack task
				["enabled"] = true,
				["auto"] = false,
				["id"] = "Bombing",
				["number"] = #comboTask.params.tasks + 1,
				["params"] = {
					["x"] = targetTempPos.x,
					["y"] = targetTempPos.y,
					["expend"] = expend,
					["weaponType"] = weaponType,
					["groupAttack"] = false,
					["attackType"] = attackType,
					-- ["attackQtyLimit"] = true,
					["attackQty"] = 1,
					["altitudeEdited"] = not isHelo,
					["altitudeEnabled"] = not isHelo,
                    -- ["altitude"] = (not isHelo) and attackAlt or nil,
					["altitude"] = (not isHelo) and AttackAltASL(flightName, targetTempPos.x, targetTempPos.y, attackAlt) or nil, -- AJOUT ICI (remplace tonumber(attackAlt) : RADIO -> ASL)
					["directionEnabled"] = false,
					["direction"] = 0,
				},
			}

			table.insert(comboTask.params.tasks, task_entry)

			if n > 1 then												--for all wingmen
				local MissionTask = {									--mission task to store go-to Egress waypoint task for wingmen (wingmen need to fly to Egress individually, otherwise out-of-formation flight will not climb during egress)
					id = 'Mission',
					params = {
						route = {
							points = {}
						}
					}
				}
				table.insert(MissionTask.params.route.points, EgressWP)	--add egress waypoint into MissionTask
				MissionTask.params.route.points[1].x = MissionTask.params.route.points[1].x + math.random(-500, 500)	--add some randomness to egress waypoint location to prevent all aircraft in flight converging on same point
				MissionTask.params.route.points[1].y = MissionTask.params.route.points[1].y + math.random(-500, 500)
				MissionTask.params.route.points[1].alt = MissionTask.params.route.points[1].alt + math.random(-100, 100)
				table.insert(comboTask.params.tasks, MissionTask)		--add mission task fly to Egress waypoint individually, where the task will end and the wingmen will join their leader
			end

			if campL.debug then
				local logStr = "ComboTask = " .. TableSerialization(comboTask, 0)
				local FlightNameClean = flightName:gsub('[%p%c%s]', '_')
				local logFile = io.open(PathDCE.."Debug\\"..FlightNameClean.."_"..n.."_".. "CustomAirbaseAttack.lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				else
					env.info("DCE_CustomAirbaseAttack: Failed to open log file for writing.")
				end
			end

            if BombMon then BombMon.Push(flightName, n, comboTask, "Mix", targetList) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)
			
			cntrl:pushTask(comboTask)									--push task to front of task list
		end
	end
end


----- rejoin flight -----
--resets tasks of individual wingmen to rejoin the flight
function CustomRejoin(FlightName)
	

	-- local test = true
	-- if test then return end

	env.info("DCE_CustomRejoin | start| "..tostring(FlightName))

	local function execute(cntrl)
		cntrl:resetTask()												--reset task (wingman will rejoin with leader)

		if campL.debug then

			env.info("DCE_CustomRejoin | execute | cntrl:resetTask()| "..tostring(cntrl).." actualtime: "..tostring(timer.getTime()))
			_affiche(cntrl, "DCE_CustomRejoin cntrl")

		end
	end

	local flight = Group.getByName(FlightName)						--get group of attacking flight
	local wingman = flight:getUnits()								--get list of units from attacking flights
	-- for n = 2, #wingman do
	for n = 2, #wingman do											--iterate through wingmen in flight
		local cntrl = wingman[n]:getController()					--get controller of individual aircraft in flight

		local nextSecond = math.ceil(timer.getTime()) + 1
		if AgendaSeconde[nextSecond] then
			local i = 1
			repeat
				nextSecond = nextSecond + 1
				i = i + 1
			until not AgendaSeconde[nextSecond] or i > 1000
			AgendaSeconde[nextSecond] = true
		else
			AgendaSeconde[nextSecond] = true
		end
		env.info("DCE_CustomRejoin: | next_execute| "..tostring(FlightName).." wingman: "..n.." actualtime: "..tostring(timer.getTime()).." nextSecond: "..tostring(nextSecond))
		timer.scheduleFunction(execute, cntrl, nextSecond)
	end

end

----- target illumination with flares -----
function CustomFlareAttack(flightName, tgt_x, tgt_y, grp_name, expend, weaponType, attackType, attackAlt)
	
	if attackType ~= "Dive" then
		attackType = nil
	end
	if tgt_x == "n/a" and tgt_y == "n/a" then						--if the coordinates are n/a, then the target is a vehicle/ship group
		local tgt_grp = Group.getByName(grp_name)					--get target group
		local tgt_units = tgt_grp:getUnits()						--get target units 
		local tgt_p_vec3 = tgt_units[1]:getPoint()						--get group leader point
		tgt_x = tgt_p_vec3.x
		tgt_y = tgt_p_vec3.z
	end

	local flight = Group.getByName(flightName)						--get group of attacking flight
	local wingman = flight:getUnits()								--get list of units from attacking flights


	local isHelo = wingman[1] and wingman[1]:getDesc().category == Unit.Category.HELICOPTER
	env.info("DCE_ATTACK_ALT|Group|" .. tostring(flightName) .. "|helo=" .. tostring(isHelo) .. "|attackAlt=" .. tostring(attackAlt))

	local EgressWP
	for coalition_name,coal in pairs(env.mission.coalition) do
		local stop = false
		for country_n,country in pairs(coal.country) do
			if country.plane then
				for group_n,group in pairs(country.plane.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if country.helicopter then
				for group_n,group in pairs(country.helicopter.group) do
					-- if FlightName == env.getValueDictByKey(group.name) then								--find group in env.mission
					if flightName == group.name then
						for w = 1, #group.route.points do												--iterate through all group waypoints
							-- if string.find(env.getValueDictByKey(group.route.points[w].name), "Egress") then		--find egress waypoint
							if string.find(group.route.points[w].name, "Egress") then
								EgressWP = group.route.points[w]										--store Egress waypoint
								stop = true
								break
							end
						end
					end
					if stop then
						break
					end
				end
			end
			if stop then
				break
			end
		end
		if stop then
			break
		end
	end

	for n = 1, #wingman do											--iterate through all aircraft in flight
		local cntrl
		if n == 1 then												--for leader
			cntrl = flight:getController()							--get controller of group
		else														--for wingmen
			cntrl = wingman[n]:getController()						--get controller of individual aircraft in flight
			cntrl:setOption(AI.Option.Air.id.REACTION_ON_THREAT, 2) 	--set to evade fire again, as controller for individual unit does not take over options from parent group
		end

		local comboTask = {											--define combo task to hold multiple attack tasks
			id = 'ComboTask',
			params = {
				tasks = {
					[1] = {											--define attack task
						["number"] = 1,
						["auto"] = false,
						["id"] = "Bombing",
						["enabled"] = true,
						["params"] =
						{
							["x"] = tgt_x,
							["y"] = tgt_y,
							["direction"] = 0,
							["attackQtyLimit"] = false,
							["attackQty"] = 1,
							["expend"] = expend,
							["altitudeEdited"] = not isHelo,
							["altitudeEnabled"] = not isHelo,
							["altitude"] = (not isHelo) and attackAlt or nil,
							["directionEnabled"] = false,
							["groupAttack"] = false,
							["weaponType"] = weaponType,
							["attackType"] = attackType,
						},
					}
				},
			},
		}

		if n > 1 then												--for all wingmen
			local MissionTask = {									--mission task to store go-to Egress waypoint task for wingmen (wingmen need to fly to Egress individually, otherwise out-of-formation flight will not climb during egress)
				id = 'Mission',
				params = {
					route = {
						points = {}
					}
				}
			}
			table.insert(MissionTask.params.route.points, EgressWP)	--add egress waypoint into MissionTask
			MissionTask.params.route.points[1].x = MissionTask.params.route.points[1].x + math.random(-500, 500)	--add some randomness to egress waypoint location to prevent all aircraft in flight converging on same point
			MissionTask.params.route.points[1].y = MissionTask.params.route.points[1].y + math.random(-500, 500)
			MissionTask.params.route.points[1].alt = MissionTask.params.route.points[1].alt + math.random(-100, 100)
			table.insert(comboTask.params.tasks, MissionTask)		--add mission task fly to Egress waypoint individually, where the task will end and the wingmen will join their leader
		end

		if BombMon then BombMon.Push(flightName, n, comboTask, "Mix", grp_name) end -- AJOUT ICI (monitoring, inoffensif si le bloc BombMon est absent)
		
		cntrl:pushTask(comboTask)									--push task to front of task list
	end
end


----- target laser/fumigene illumination -----
function CustomLaserDesignation(FlightName, target, class, laserCode)
	
	local laser														--variable to hold the laser spot

	if laserCode and laserCode ~= "nil" then


		if class == "vehicle" then										--target is a vehicle/ship group

			local function designationCycle()							--laser designation cycle function
				if laser and laser ~= nil then											--if there is already an existing laser spot
					laser:destroy()										--destroy it
					env.info("DCE_CustomLaserDesignation laser/destroy ")
				end

				local group = Group.getByName(target)					--get target group
				local units = group:getUnits()							--get target units

				local flight = Group.getByName(FlightName)				--get group of designating flight
				if flight then
					local wingman = flight:getUnits()						--get list of units from designating flights

					if wingman[1] and units[1] then							--if target group has a leader unit left
						local posVec3 = units[1]:getPoint()						--get target position
						laser = Spot.createLaser(wingman[1], nil, posVec3, laserCode)	--start laser spot
					end
				end

				if laser and laser ~= nil then											--if there is a new laser spot
					return timer.getTime() + 2							--repeat designation cylce in 2 seconds
				else													--if no laser spot was created
					return												--stop designation cycle
				end
			end
			timer.scheduleFunction(designationCycle, nil, timer.getTime() + 1)	--start designation cylce

		elseif class == "static" then									--targets are static objects
			local u = 0													--TargetList counter

			local function designationCycle()							--laser designation cycle function
				if laser and laser ~= nil then											--if there is already an existing laser spot
					laser:destroy()										--destroy it
					env.info("DCE_CustomLaserDesignation designationCycle static/laser/destroy ")
				end

				repeat
					u = u + 1											--iterate through all target elements
				until StaticObject.getByName(target[u]) or u == #target		--repeat until first alive static object is found in TargetList or end of TargetList is reached

				local static = StaticObject.getByName(target[u])		--get static object

				local flight = Group.getByName(FlightName)				--get group of designating flight
				local wingman = flight:getUnits()						--get list of units from designating flights

				if wingman[1] and static then							--if flight leader and static object are alive
					local posVec3 = static:getPoint()						--get target position
					laser = Spot.createLaser(wingman[1], nil, posVec3, laserCode)	--start laser spot
				end

				if laser and laser ~= nil then											--if there is a new laser spot
					return timer.getTime() + 2							--repeat designation cylce in 2 seconds
				else													--if no laser spot was created
					return												--stop designation cycle
				end
			end
			timer.scheduleFunction(designationCycle, nil, timer.getTime() + 1)	--start designation cylce

		elseif class == "scenery" then									--targets are scenery objects
			local u = 0													--TargetList counter

			local function designationCycle()							--laser designation cycle function
				if laser and laser ~= nil then											--if there is already an existing laser spot
					laser:destroy()										--destroy it
					env.info("DCE_CustomLaserDesignation designationCycle scenerylaser/destroy ")
				end

				repeat
					u = u + 1											--iterate through all target elements

					local scenery
					local function IfFound(obj)							--function to run if scenery object is found
						scenery = obj									--store scenery object
					end

					local SearchArea = {								--scenery object search area centered on target position
						id = world.VolumeType.SPHERE,
						params = {
							point = {
								x = target[u].x,
								y = land.getHeight({x = target[u].x, y = target[u].y}),
								z = target[u].y
							},
							radius = 1
						}
					}
					world.searchObjects(Object.Category.SCENERY, SearchArea, IfFound)	--search for scenery object at target position
				until scenery or u == #target							--repeat until first alive scenery object is found in TargetList or end of TargetList is reached

				local flight = Group.getByName(FlightName)				--get group of designating flight
				local wingman = flight:getUnits()						--get list of units from designating flights

				if wingman[1]	then									--if flight leader is alive
					local pos = {										--get target position
						x = target[u].x,
						y = land.getHeight({x = target[u].x, y = target[u].y}),
						z = target[u].y
					}
					laser = Spot.createLaser(wingman[1], nil, pos, laserCode)	--start laser spot
				end

				if laser and laser ~= nil  then											--if there is a new laser spot
					return timer.getTime() + 2							--repeat designation cylce in 2 seconds
				else													--if no laser spot was created
					return												--stop designation cycle
				end
			end
			timer.scheduleFunction(designationCycle, nil, timer.getTime() + 1)	--start designation cylce
		end
	end



end

----- CustomDesignationAFAC -----
function CustomDesignationAFAC_OLD(afacFlightName, refX, refY, laserCode)
	

	-- local function distanceVisibilite(altitude)
	-- 	local k = 60 / math.sqrt(7620)  -- Coefficient basé sur la première donnée
	-- 	return k * math.sqrt(altitude)
	-- end

	local function distanceVisibilite(altitude_avion, altitude_terrain)
		-- Vérifie que l'altitude de l'avion est au-dessus du terrain
		if altitude_avion <= altitude_terrain then
			return 0  -- Si l'avion est au sol ou en dessous du terrain, il ne voit rien
		end

		local hauteur_effective = altitude_avion - altitude_terrain
		local k = 60000 / math.sqrt(7620)  -- Conversion en mètres (60 km -> 60000 m)

		return k * math.sqrt(hauteur_effective)
	end

	env.info("DCE_AFAC() AA : START "..tostring(afacFlightName))
	trigger.action.outText("AFAC : START "..tostring(afacFlightName), 15)

	local laser														--variable to hold the laser spot
	local smokeDuration = 300

	local flightGroup = Group.getByName(afacFlightName)
	local coalitionId = flightGroup:getCoalition()
	local unitsAFAC = flightGroup:getUnits()
	local unitAFAC = unitsAFAC[1]

	if unitAFAC and unitAFAC:isExist() then
		AFAC_available[afacFlightName] = {
				["unitAFAC"] = unitAFAC,
				-- ["gpGid"] = 0,
			}
			env.info("DCE_AFAC() AAb : unitAFAC:isExist "..tostring(afacFlightName))
	else
		AFAC_available[afacFlightName] = nil
		env.info("DCE_AFAC() AAc : else AFAC_available = nil "..tostring(afacFlightName))
	end

	local afacPosVec3 = unitAFAC:getPoint()
	local afacAlt = afacPosVec3.y
	local terrainAlt = land.getHeight({x = afacPosVec3.x, y = afacPosVec3.z})
	local distVisibility = distanceVisibilite(afacAlt, terrainAlt)
	-- env.info("DCE_AFAC() BB : afacFlightName "..tostring(afacFlightName).." afacAlt: "..tostring(afacAlt).." terrainAlt: "..tostring(terrainAlt).." distVisibility: "..tostring(distVisibility))

	--recupere les dynamique ****
	local groundGroups = coalition.getGroups(CoalitionIdToENI_Id[coalitionId], Group.Category.GROUND)
	local unitGroundSelected_A = {}
	local unitGroundSelected_B = {}

	for i, gp in pairs(groundGroups) do
		local gpName = Group.getName(gp)
		local groundUnits = gp:getUnits()

		for n=1, #groundUnits do

			local grndUnit = groundUnits[n]
			if  grndUnit:isActive()  then

				local description = grndUnit:getDesc()

				local life = description.life
				local unitPosVec3 = grndUnit:getPoint()
				-- local gpGid = Group.getID(gp)
				local UnitId = Unit.getID(grndUnit)
				-- local unitCallsign = grndUnit:getCallsign()
				local unitTypeName = grndUnit:getTypeName()

				local distance = math.floor(math.sqrt(math.pow(unitPosVec3.x - refX, 2) + math.pow(unitPosVec3.z - refY, 2)))

				if distance < distVisibility then

					local item = {
						unitGround = grndUnit,
						unitTypeName = unitTypeName,
						unitPosVec3 = unitPosVec3,
						desc = description,
						distance = distance,
						life = life,
						UnitId = UnitId,
						isStatic = false,

					}

					table.insert(unitGroundSelected_A, item)

				end
			end
		end
	end



	--recupere les static ****
	local statics = coalition.getStaticObjects(CoalitionIdToENI_Id[coalitionId])
	-- _affiche(statics, "DCE_AFAC () statics ")

	for _, static in pairs(statics) do
		local stName = Object.getName(static)

		local stLife = static:getLife()
		if stLife > 0 then

			local desc = static:getDesc()
			-- _affiche(desc , "CTS_desc ")

			--typeName: Camouflage04
			--["type"] = "Camouflage04",

			-- 2025-03-17 17:46:19.194 INFO    SCRIPTING (Main): DCE_AFAC() AA : START Pack 22 - 504th FAC - AFAC 1
			-- 2025-03-17 17:46:19.194 INFO    SCRIPTING (Main): DCE_AFAC() BB : afacFlightName Pack 22 - 504th FAC - AFAC 1 afacAlt: 593.51824187668 distVisibility: 16.745217794847
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description life: 2
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description _origin: Massun92-Assetpack
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description category: 4
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description displayName: M92 Camouflage 04
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description typeName: Camouflage04
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description box:
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description   min:
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     y: -1
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     x: -7.0383772850037
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     z: -5.4064841270447
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description   max:
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     y: 3.2793908119202
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     x: 7.0352449417114
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description     z: 5.4133296012878
			-- 2025-03-17 17:46:19.198 INFO    SCRIPTING (Main): CTS_description life: 2

			local life = desc.life
			local unitPosVec3 = static:getPoint()
			local UnitId = static:getID()
			local unitTypeName = static:getTypeName()

			local distance = math.floor(math.sqrt(math.pow(unitPosVec3.x - refX, 2) + math.pow(unitPosVec3.z - refY, 2)))

			-- if category ~= "Fortifications" and distance < 50000 then
			if distance < distVisibility and not string.find(string.lower(desc.typeName) , "sandbag") then

				local lineOfSight = land.isVisible(afacPosVec3, unitPosVec3)

				if lineOfSight then
					local item = {
						unitGround = static,
						unitTypeName = unitTypeName,
						name = stName,
						unitPosVec3 = unitPosVec3,
						desc = desc,
						distance = distance,
						life = life,
						UnitId = UnitId,
						isStatic = true,

					}

					table.insert(unitGroundSelected_A, item)
				else
					-- env.info("DCE_AFAC () :EEc lineOfSight OFF  "..tostring(unitTypeName).." lineOfSight: "..tostring(lineOfSight))
				end

			end
		end
	end

	table.sort(unitGroundSelected_A, function(a,b) return a.distance < b.distance  end)

	for i = 1, 60 do
		table.insert(unitGroundSelected_B, unitGroundSelected_A[i])
	end
	unitGroundSelected_A = nil

	env.info("DCE_AFAC () :FF nb of unitGroundSelected_B: "..tostring(#unitGroundSelected_B))

	-- for _, target in pairs(unitGroundSelected_B) do
	-- 	_affiche(target, "DCE_AFAC () target_B.target ")
	-- end

	local actuelTarget = 0
	local designUnitId = 0


	local function designationCycle()							--laser/Smoke designation cycle function

		local timerDesignate = 0

		-- _affiche(AFAC_available, "DCE_AFAC () available ")

		-- if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then
		-- 	env.info("DCE_AFAC () :GG1 ")
		-- 	trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC : passe GG1", 15, false)	
		-- end


		if unitAFAC and unitAFAC:isExist() then

			local gpGid
			if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then
				gpGid = AFAC_available[afacFlightName]["gpGid"]
			end
			--detecte si l'AFAC rentre:
			local distAFAC_Pattern = math.floor(math.sqrt(math.pow(afacPosVec3.x - refX, 2) + math.pow(afacPosVec3.z - refY, 2)))

			-- env.info("DCE_AFAC () :GG2 distAFAC_Pattern "..tostring(distAFAC_Pattern))
			-- trigger.action.outText("AFAC : passe GG2 distance: "..tostring(distAFAC_Pattern), 15)

			if distAFAC_Pattern < 150000 then

				for i, target in pairs(unitGroundSelected_B) do

					if i >= #unitGroundSelected_B then

						-- env.info("DCE_AFAC () :II plus aucune cible dans la table ")

						-- if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then
						-- 	trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC : plus aucune cible dans la table", 15, false)
						-- end

						if AFAC_available[afacFlightName] and AFAC_available[afacFlightName] then
							trigger.action.outTextForGroup(AFAC_available[afacFlightName],"AFAC : plus aucune cible dans la table", 15, false)
						end

						if laser and laser ~= nil  then
							laser:destroy()
							-- env.info("DCE_CustomLaserDesignation CustomDesignationAFAC ")
							designUnitId = 0
						end

						return

					elseif not target.isStatic and (not target.unitGround:isExist() or not target.unitGround:isActive() or target.unitGround:getLife() <= 0) then

						env.info("DCE_AFAC () cette cible notStatic est déjà détruite :JJa "..tostring(unitGroundSelected_B[i].unitTypeName).." "..tostring(unitGroundSelected_B[i].UnitId))

					elseif target.isStatic and (not Object.isExist(target.unitGround) or target.unitGround:getLife() <= 0) then

						env.info("DCE_AFAC () cette cible isStatic est déjà détruite :JJb "..tostring(unitGroundSelected_B[i].unitTypeName).." "..tostring(unitGroundSelected_B[i].UnitId))

					else

						if unitGroundSelected_B[i].UnitId == designUnitId then

							env.info("DCE_AFAC () :JJJ_2  meme cible "..tostring(unitGroundSelected_B[i].unitTypeName).." "..tostring(unitGroundSelected_B[i].UnitId) )

							if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then

								trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC Same Target : "..tostring(unitGroundSelected_B[i].unitTypeName).." laserCode: "..tostring(laserCode), 15, false)

								if unitGroundSelected_B[i].LLpos then
									trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC Target Position: "..tostring(unitGroundSelected_B[i].LLpos), 15, false)
								end
							end

							break

						elseif unitGroundSelected_B[i].UnitId ~= designUnitId then
							-- nextTarget = i
							actuelTarget = i

							env.info("DCE_AFAC () :JJJ_3  nouvelle cible UnitId "..tostring(unitGroundSelected_B[i].unitTypeName).." "..tostring(unitGroundSelected_B[i].UnitId).." ~= ? designUnitId"..tostring(designUnitId))
							if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then
								trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC NEW Target : "..tostring(unitGroundSelected_B[i].unitTypeName), 15, false)
							end

							break
						else
							env.info("DCE_AFAC () :JJJ_4  ELSE BUG i "..i)
							-- _affiche(unitGroundSelected_B[i], "unitGroundSelected_B[i] bug ")
							trigger.action.outText("AFAC BUG detecté", 15)
							break
						end
					end


				end


				-- --TODO pour test seulement, à supprimer en prod
				-- if laser and laser ~= nil and unitGroundSelected_B[actuelTarget].UnitId and unitGroundSelected_B[actuelTarget].TimeLase and (unitGroundSelected_B[actuelTarget].TimeLase +120) > timer.getTime() then

				-- 	local nbActifTarget = {}
				-- 	for n, target in pairs(unitGroundSelected_B) do	
				-- 		if not target.isStatic and (not target.unitGround:isExist() or not target.unitGround:isActive() or target.unitGround:getLife() <= 0) then

				-- 		elseif target.isStatic and ( not Object.isExist(target.unitGround) or target.unitGround:getLife() <= 0) then

				-- 		else
				-- 			table.insert(nbActifTarget, n)
				-- 		end
				-- 	end

				-- 	if nbActifTarget and #nbActifTarget > 0 then
				-- 		for r = 1, 8 do
				-- 			local rand = math.random(1, #nbActifTarget)

				-- 			env.info("DCE_AFAC () r: "..r.." :rand A "..tostring(rand).." nbActifTarget[rand]: "..tostring(nbActifTarget[rand]))

				-- 			unitGroundSelected_B[nbActifTarget[rand]].unitGround:destroy()

				-- 			env.info("DCE_AFAC () :kill pour test B "..unitGroundSelected_B[nbActifTarget[rand]].UnitId)
				-- 			trigger.action.outText("AFAC kill pour test "..unitGroundSelected_B[nbActifTarget[rand]].UnitId, 15)
				-- 		end
				-- 	else
				-- 		env.info("DCE_AFAC () :kill pour test C "..unitGroundSelected_B[actuelTarget].UnitId)
				-- 		unitGroundSelected_B[actuelTarget].unitGround:destroy()
				-- 	end

				-- 	unitGroundSelected_B[actuelTarget].TimeLase = timer.getTime()
				-- end



				if unitAFAC then

					if unitGroundSelected_B[actuelTarget] and designUnitId == nil then
						local pos = unitGroundSelected_B[actuelTarget].unitPos

						if laserCode and laserCode ~= "nil" and laser == nil then
							laser = Spot.createLaser(unitAFAC, nil, pos, laserCode)	--start laser spot
						elseif laserCode == "nil" then
							trigger.action.smoke(pos, SmokeColor_TargetDesignation)
							timerDesignate = timer.getTime()
							env.info("DCE_AFAC () K create smokeColor.Red ")
							trigger.action.outTextForGroup(AFAC_available[afacFlightName][gpGid],"DCE_AFAC () K nextUnit create smokeColor.Red ", 15, false)
						end


						designUnitId = unitGroundSelected_B[actuelTarget].UnitId
						local LLposNstring, LLposEstring = LLtool.LLstrings(pos)
						local LLpos = ' N ' .. LLposNstring .. '   E ' .. LLposEstring
						unitGroundSelected_B[actuelTarget]["LLpos"] = LLpos
						unitGroundSelected_B[actuelTarget]["TimeLase"] = timer.getTime()

						if laserCode and laserCode ~= "nil" and gpGid then
							env.info("DCE_AFAC () : LL createLaser laserCode: "..tostring(laserCode))
							trigger.action.outTextForGroup(gpGid,"AFAC createLaser laserCode: "..tostring(laserCode), 30, false)
						end

						if gpGid then
							trigger.action.outTextForGroup(gpGid,"AFAC target position: "..tostring(LLpos), 30, false)
						end

					elseif unitGroundSelected_B[actuelTarget] and designUnitId ~= unitGroundSelected_B[actuelTarget].UnitId then

						local pos = unitGroundSelected_B[actuelTarget].unitPos

						if laserCode and laserCode ~= "nil" then
							laser:setPoint(pos)
						else
							trigger.action.smoke(pos, SmokeColor_TargetDesignation)
							timerDesignate = timer.getTime()
							env.info("DCE_AFAC () M create smokeColor.Red ")
							if gpGid then
								trigger.action.outTextForGroup(gpGid,"DCE_AFAC () M nextUnit create smokeColor.Red ", 15, false)
							end
						end

						designUnitId = unitGroundSelected_B[actuelTarget].UnitId

						local LLposNstring, LLposEstring = LLtool.LLstrings(pos)
						local LLpos = ' N ' .. LLposNstring .. '   E ' .. LLposEstring
						unitGroundSelected_B[actuelTarget]["LLpos"] = LLpos
						unitGroundSelected_B[actuelTarget]["TimeLase"] = timer.getTime()

						env.info("DCE_AFAC () : LL setPoint laserCode: "..tostring(laserCode))

						if gpGid then
							if laserCode and laserCode ~= "nil" then
								trigger.action.outTextForGroup(gpGid,"AFAC setPoint laserCode: "..tostring(laserCode), 30, false)
							end
							trigger.action.outTextForGroup(gpGid,"AFAC target position: "..tostring(LLpos), 30, false)
						end
					end
				end



			else --if distAFAC_Pattern < 150000 then

				-- _affiche(unitAFAC, "unitAFAC ")
				env.info("DCE_AFAC () :ZZ  Reaper  Trop loin, fin du laser distAFAC_Pattern > 150km? "..tostring(distAFAC_Pattern))
				if gpGid then
					trigger.action.outTextForGroup(gpGid,"AFAC DCE_CD_AFAC() :ZZ  AFAC Trop loin, fin du laser distAFAC_Pattern > 150km? "..tostring(distAFAC_Pattern), 15, false)
				end
				if laser and laser ~= nil  then
					laser:destroy()
					designUnitId = 0

					env.info("DCE_AFAC () :ZZ2  laser:destroy	 ")

				end
			end

		else	--if unitAFAC and unitAFAC:isExist()  then


			env.info("DCE_AFAC () :ZZ  Reaper Dead  ")
			if AFAC_available[afacFlightName] and AFAC_available[afacFlightName]["gpGid"] then
				trigger.action.outTextForGroup(AFAC_available[afacFlightName]["gpGid"],"AFAC DCE_CD_AFAC() :ZZ  Reaper Dead or not isExist ", 15, false)
			end
			if laser and laser ~= nil  then
				laser:destroy()
				designUnitId = 0
				env.info("DCE_AFAC () :ZZ2  laser:destroy	 ")
			end

			if AFAC_available[afacFlightName]  then
				env.info("DCE_AFAC () :ZZ3 AFAC_available = nil "..tostring(afacFlightName))
				AFAC_available[afacFlightName] = nil
			end
			return

		end



		if laser and laser ~= nil then											--if there is a new laser spot
			env.info("DCE_AFAC () :Z return Laser timer  ")
			return timer.getTime() + 60							--repeat designation cylce in 60 seconds										--stop designation cycle
		end

		if timer.getTime() > timerDesignate + smokeDuration then
			env.info("DCE_AFAC () :Z return smoke timer  ")
			return timer.getTime() + 60
		end
	end

	timer.scheduleFunction(designationCycle, nil, timer.getTime() + 15)	--start designation cylce

	env.info("DCE_CustomDesignationAFAC : FIN "..tostring(afacFlightName))
	trigger.action.outText("AFAC : FIN "..tostring(afacFlightName), 15)

end


-----************** CustomDesignationAFAC ************-----
-----************** CustomDesignationAFAC ************-----
------************** CustomDesignationAFAC ************-----
---	-- Contient toutes les unités sol par coalition
-- AFAC_groundCache = {
-- 	[1] = {}, -- RED
-- 	[2] = {}, -- BLUE
-- }

AFAC_lastCacheUpdate = 0
AFAC_CACHE_PERIOD = 600 -- secondes entre 2 reconstructions
AFAC_MaxRange = 10000 -- portée max de détection des cibles par l'AFAC

-- Empêche les AFAC de relancer une désignation trop souvent
AFAC_lastRun = {}   -- [afacName] = time
AFAC_isRunning = {} -- [afacName] = true/false
AFAC_COOLDOWN = 120 -- secondes entre 2 désignations (120)

AFAC_RouteCache = {} -- [afacName] = stationRoutePart

-- Taille d’une cellule en mètres
AFAC_GRID_SIZE = 10000 -- 10 km

-- Cache spatial
AFAC_groundGrid = {}
AFAC_groundGridStamp = -math.huge

AFAC_DEBUG_FORCE_KILL = false -- true pour activer
AFAC_DEBUG_KILL_PERIOD = 35   -- secondes
AFAC_DEBUG_lastKill = {}



local function afacGetCell(x)
    return math.floor(x / AFAC_GRID_SIZE)
end

-- AFAC_UpdateGroundCache()
-- Sert à reconstruire périodiquement la liste des unités sol et statics pour AFAC
-- Pourquoi : remplacer coalition.getGroups() + getStaticObjects() dans CustomDesignationAFAC()
function AFAC_UpdateGroundCache()

	local now = timer.getTime()
	if now - AFAC_groundGridStamp < AFAC_CACHE_PERIOD then
		return
	end
	AFAC_groundGridStamp = now

	AFAC_groundGrid = {}

	for side = 1, 2 do
		local groups = coalition.getGroups(side, Group.Category.GROUND)
		for _, group in ipairs(groups) do
			local units = group:getUnits()
			for _, unit in ipairs(units) do
				if unit:isExist() then
					local p = unit:getPoint()
					local cx = afacGetCell(p.x)
					local cy = afacGetCell(p.z)

					AFAC_groundGrid[cx] = AFAC_groundGrid[cx] or {}
					AFAC_groundGrid[cx][cy] = AFAC_groundGrid[cx][cy] or {}

					AFAC_groundGrid[cx][cy][#AFAC_groundGrid[cx][cy] + 1] = {
						unit = unit,
						x = p.x,
						y = p.z,
                        alt = p.y,
						side = side
					}
				end
			end
		end
	end

	if campL.debug then
		local logStr = "AFAC_groundGrid = " .. TableSerialization(AFAC_groundGrid, 0)
		local logFile = io.open(PathDCE .. "Debug\\AFAC_groundGrid.lua", "w")
		if logFile then
			logFile:write(logStr)
			logFile:close()
		else
			env.info("DCE_AFAC : Failed to open log AFAC_groundGrid file for writing.")
		end
	end


end



function AFAC_DebugTick(afacName, flagName)
    if not AFAC_DEBUG_FORCE_KILL then return end

    local t = timer.getTime()
    local last = AFAC_DEBUG_lastKill[afacName] or 0

    if t - last > AFAC_DEBUG_KILL_PERIOD then
        AFAC_DEBUG_lastKill[afacName] = t
        trigger.action.setUserFlag(flagName, 1)
        env.info("DCE_AFAC DEBUG : fake target destroyed for " .. afacName)
    end
end

local function extractStationPart(route)
	for i = 1, #route do
		if route[i].briefing_name == "Station" then
			local t = {}
			for j = i, #route do
				t[#t + 1] = route[j]
			end
			return t
		end
	end
	return nil
end


local function distanceVisibilite(altitude_avion, altitude_terrain)
	-- Vérifie que l'altitude de l'avion est au-dessus du terrain
	if altitude_avion <= altitude_terrain then
		return 0  -- Si l'avion est au sol ou en dessous du terrain, il ne voit rien
	end

	local hauteur_effective = altitude_avion - altitude_terrain
	local k = 60000 / math.sqrt(7620)  -- Conversion en mètres (60 km -> 60000 m)

	return k * math.sqrt(hauteur_effective)
end

function CustomDesignationAFAC(afac_Name, refX, refY, laserCode)

	local now = timer.getTime()

	-- Si l'AFAC est déjà en train de gérer un target, on bloque
	if AFAC_isRunning[afac_Name] then
		return
	end

	-- Cooldown temporel
	if AFAC_lastRun[afac_Name] and (now - AFAC_lastRun[afac_Name]) < AFAC_COOLDOWN then
		return
	end

	-- On verrouille cet AFAC (SEULEMENT après avoir passé le cooldown)
	AFAC_isRunning[afac_Name] = true
	AFAC_lastRun[afac_Name] = now


	-- Met à jour le cache AFAC si nécessaire
	-- Pourquoi : éviter de rescanner la carte à chaque appel AFAC
	AFAC_UpdateGroundCache()
	

	local laser														--variable to hold the laser spot
	local flightGroup = Group.getByName(afac_Name)
	local coalitionId = flightGroup:getCoalition()
	local unitsAFAC = flightGroup:getUnits()
	local unitAFAC = unitsAFAC[1]

	if unitAFAC and unitAFAC:isExist() then

		coalitionId = unitAFAC:getCoalition()

		AFAC_available[afac_Name] = {
				["unitAFAC"] = unitAFAC,
				["sideNum"] = coalitionId,
			}

	else
		AFAC_available[afac_Name] = nil
		AFAC_isRunning[afac_Name] = false
		return
	end

	local afacPosVec3 = unitAFAC:getPoint()
	local afacAlt = afacPosVec3.y
	-- local terrainAlt = land.getHeight({x = afacPosVec3.x, y = afacPosVec3.z})
	-- local distVisibility = distanceVisibilite(afacAlt, terrainAlt)

	-- local unitGroundSelected_A = {}
	local unitGroundSelected_B = {}

	local ax = afacPosVec3.x
	local ay = afacPosVec3.z
	local range = AFAC_MaxRange
	local cellRadius = math.ceil(range / AFAC_GRID_SIZE)

	local cx = afacGetCell(ax)
	local cy = afacGetCell(ay)

	local range2 = range * range
	local best = {}
	local bestCount = 0
	local MAX_PRESELECT = 50   -- ne jamais dépasser


	for gx = cx - cellRadius, cx + cellRadius do
		local col = AFAC_groundGrid[gx]
		if col then
			for gy = cy - cellRadius, cy + cellRadius do
				local cell = col[gy]
				if cell then
					for ic = 1, #cell do
						local u = cell[ic]

						if u.side ~= coalitionId then

							local dx = u.x - ax
							local dy = u.y - ay
							local dist2 = dx*dx + dy*dy

							if dist2 < range2 then
								bestCount = bestCount + 1
								best[bestCount] = { u = u, d2 = dist2 }

								if bestCount > MAX_PRESELECT then
									-- on jette le plus loin
									local worst = 1
									for k = 2, bestCount do
										if best[k].d2 > best[worst].d2 then
											worst = k
										end
									end
									best[worst] = best[bestCount]
									bestCount = bestCount - 1
								end
							end
						end
					end
				end
			end
		end
	end

	for i = 1, bestCount do
		local u = best[i].u
		local obj = u.unit

		local unitPosVec3 = { x = u.x, y = u.alt, z = u.y }

		if land.isVisible(afacPosVec3, unitPosVec3) then
			local desc = obj:getDesc()
			if desc then
				local typeName = desc.typeName or ""
				if not string.find(typeName:lower(), "sandbag") then
					unitGroundSelected_B[#unitGroundSelected_B+1] = {
						unitGround = obj,
						unitTypeName = typeName,
						unitPosVec3 = unitPosVec3,
						desc = desc,
						distance = math.sqrt(best[i].d2),
						life = desc.life or 0,
						UnitId = obj:getID(),
						isStatic = (Object.getCategory(obj) == Object.Category.STATIC),
					}
				end
			end
		end
	end

	-- env.info("DCE_AFAC() DCE_INFO #unitGroundSelected_B " .. tostring(#unitGroundSelected_B))

	--**** choisi THE target ^^ ****
	local target = next(unitGroundSelected_B) and unitGroundSelected_B[next(unitGroundSelected_B)] or nil

	if not target then
		-- Libère le verrou si aucune cible trouvée
		AFAC_isRunning[afac_Name] = false
		return
	end

	-- set la partie FLAG du target pour suivre son etat et déclencher l'arret de l orbit et le passage au target suivant
	trigger.action.setUserFlag("targetDestroyed_Flag_"..target.UnitId, 0)
	AFAC_targetStatus[target.UnitId] = target

	local gpGid
	if AFAC_available[afac_Name] and AFAC_available[afac_Name]["gpGid"] then
		gpGid = AFAC_available[afac_Name]["gpGid"]
	end

	local targetPosVec3 = target.unitPosVec3

	if laserCode and laserCode ~= "nil" and laser == nil then
		-- env.info("DCE_AFAC () : J createLaser laserCode: "..tostring(arg_LaserCode))
		laser = Spot.createLaser(unitAFAC, nil, targetPosVec3, laserCode)	--start laser spot
	else
		trigger.action.smoke(targetPosVec3, SmokeColor_TargetDesignation)
		-- env.info("DCE_AFAC () K create smokeColor.Red ")

		AFAC_available[afac_Name]["smokeData"] = {
			time = timer.getTime(),
			targetPosVec3 = targetPosVec3,
			sideNum = coalitionId,
		}

	end

	local LLposNstring, LLposEstring = LLtool.LLstrings(targetPosVec3)
	local LLpos = ' N ' .. LLposNstring .. '   E ' .. LLposEstring
	target["LLpos"] = LLpos

	if gpGid then
		if laserCode and laserCode ~= "nil"  then
			trigger.action.outTextForGroup(gpGid,"AFAC createLaser laserCode: "..tostring(laserCode), 30, false)
		end

		if target.LLpos then
			trigger.action.outTextForGroup(gpGid,"AFAC Target Position: "..tostring(target.LLpos), 30, false)
		end
	end


	--************///////////////////////////////////////////////////////////////////////////////////////////////////////////////
	local ctr = flightGroup:getController() -- Récupère le contrôleur du GROUPE (sinon, l injectrion de task sur l unit leader fait planter DCS)
	local descAfac = unitAFAC:getDesc()


	if not AFAC_RouteCache[afac_Name] then
		local group = MissGroupByName[afac_Name]
		if group then
			AFAC_RouteCache[afac_Name] = extractStationPart(group.route.points) or {}
		end
	end

	local modFPlan = Deepcopy(AFAC_RouteCache[afac_Name])

    if not modFPlan then
		AFAC_isRunning[afac_Name] = false
		return
	end

	local targetDestroyed_Flag = "targetDestroyed_Flag_"..target.UnitId
	local current_time = timer.getTime()

	local new_way = {
		[1] = {
			['y'] = afacPosVec3.z,
			['x'] = afacPosVec3.x,
			['speed'] = descAfac.speedMax * 2/3,
			['action'] = 'Turning Point',
			['alt'] = afacPosVec3.y,

			['type'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['formation_template'] = '',
			['ETA_locked'] = true,
			["name"] = "AFAC_WPT1",
			['ETA'] = current_time + 1,
			['task'] = {
				['id'] = 'ComboTask',
				['params'] = {
					['tasks'] = {
						[1] =
						{
							["auto"] = true,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["name"] = "INTERDIRE emergency jettison: TRUE (Departure/Spawn)",
							["number"] = 1,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Option",
									["params"] =
									{
										["name"] = 15,
										["value"] = true,
									},
								},
							},
						},
						[2] =
						{
							["auto"] = true,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["name"] = "reaction to threats  avoidance of fire (Departure/Spawn)",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Option",
									["params"] =
									{
										["name"] = 1,
										["value"] = 2,
									},
								},
							},
						},
						-- [3] = 
						-- {
						-- 	["auto"] = true,
						-- 	["enabled"] = false,
						-- 	["id"] = "FAC",
						-- 	["number"] = 3,
						-- 	["params"] = 
						-- 	{
						-- 		["callname"] = 1,
						-- 		["datalink"] = true,
						-- 		-- ["designation"] = "Auto",
						-- 		["frequency"] = 267000000,
						-- 		["modulation"] = 0,
						-- 		["number"] = 4,
						-- 	},
						-- },
					},
				},
			},
		},
		[2] = {
			['alt'] = afacPosVec3.y,
			['type'] = 'Turning Point',
			['action'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['y'] = targetPosVec3.z ,
			['x'] = targetPosVec3.x ,
			['formation_template'] = '',
			['speed'] = descAfac.speedMax * 2/3,
			['ETA_locked'] = false,
			["name"] = "AFAC_WPT2",
			["task"] =
			{
				["id"] = "ComboTask",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "env.info(\"DCE_AFAC_Mission WPT2 C \")",
										["command"] = string.format("AFAC_DebugTick(%q, %q)", tostring(afac_Name), tostring(targetDestroyed_Flag)), -- %q : nom protege

									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
						[2] =
						{
							["number"] = 2,
							["auto"] = false,
							["id"] = "ControlledTask",
							["name"] = "orbit Ancre marqueur 222 est on",
							["enabled"] = true,
							["params"] =
							{
								-- ["task"] =
								-- {
								-- 	["id"] = "Orbit",
								-- 	["params"] =
								-- 	{
								-- 		["altitude"] = afacPos.y,
								-- 		["pattern"] = "Circle",
								-- 		["speed"] = descAfac.speedMax * 2/3,
								-- 		["speedEdited"] = true,
								-- 	}, -- end of ["params"]
								-- }, -- end of ["task"]
								-- ["stopCondition"] =
								-- {
								-- 	["duration"] = 300,
								-- }, -- end of ["stopCondition"]

								["task"] =
								{
									["id"] = "Orbit",
									["params"] =
									{
										["altitude"] = afacPosVec3.y,
										["pattern"] = "Anchored",
										["hotLegDir"] = 2.6354471705114,
										["speed"] = descAfac.speedMax * 2/3,
										["legLength"] = 5550,
										["clockWise"] = true,
										["width"] = 1850,
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["userFlag"] = targetDestroyed_Flag,
									["userFlagValue"] = true,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[3] =
						{
							["number"] = 3,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT2 D \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
					},
				},
			},

			['ETA'] = current_time + 60,
		},
		[3] = {
			['alt'] = afacPosVec3.y,
			['type'] = 'Turning Point',
			['action'] = 'Turning Point',
			['alt_type'] = 'BARO',
			['speed_locked'] = true,
			['y'] = tonumber(refY) ,
			['x'] = tonumber(refX) ,
			['formation_template'] = '',
			['speed'] = descAfac.speedMax * 2/3,
			['ETA_locked'] = false,
			['ETA'] = current_time + 300,
			["name"] = "AFAC_WPT3",
			["task"] =
			{
				["id"] = "ComboTask",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Ea getUserFlag \"..trigger.misc.getUserFlag( "..targetDestroyed_Flag.. ")\")",
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Ea getUserFlag \" .. trigger.misc.getUserFlag(\""..targetDestroyed_Flag.. "\"))",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]




						[2] =
						{
							["number"] = 2,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 Eb \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
						[3] =
						{
							["auto"] = false,
							["enabled"] = true,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										--afacFlightName, refX, refY
										["command"] = string.format("CustomDesignationAFAC(%q, %q, %q, 'nil')", tostring(afac_Name), tostring(refX), tostring(refY)), -- %q : nom protege
									},
								},
							},
						},
						[4] =
						{
							["number"] = 4,
							["auto"] = false,
							["id"] = "WrappedAction",
							["name"] = "partie script",
							["enabled"] = true,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = "env.info(\"DCE_AFAC_Mission WPT3 F \")",
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [1]
					},
				},
			},

		},

	}

	local newRoute = {} -- Nouvelle table

	-- Ajouter les éléments de new_way en premier
	for j = 1, #new_way do
		newRoute[j] = new_way[j]
	end

	-- ajoute les anciens wpt aux nouveau
	local startIndex = #new_way +1
	for _, v in ipairs(modFPlan) do
		newRoute[startIndex] = v
		startIndex = startIndex + 1
	end


	-- recalcul les ETA
	local i = 1
	while newRoute[i] do

		if i >= 5 then  -- Arrêter la boucle après le 3ème enregistrement
			break
		end

		if i >= 2 then
			local deltaTime = newRoute[i]["ETA"] - newRoute[i-1]["ETA"]
			local deltaDist = GetDistance(
				{x = newRoute[i].x, y = newRoute[i].y },
				{x = newRoute[i-1].x, y = newRoute[i-1].y }
			)

			local eta_Minimum
			if deltaDist and descAfac.speedMax then
				eta_Minimum = deltaDist / (descAfac.speedMax * 2/3)
			else
				-- Sortir uniquement de la boucle, mais pas de la fonction
				env.info("DCE_AFAC () passe O6 DCE_ERROR BREAK ")
				break
			end

			if eta_Minimum and deltaTime < eta_Minimum then
				newRoute[i]["ETA"] = newRoute[i-1]["ETA"] + eta_Minimum + 300
			end
		end

		i = i + 1
	end


	local newMission = {
			id = 'Mission',
			params = {
				airborne = true,
				route = {
					points = newRoute
				},
			}
		}

	-- if campL.debug then
	-- 	local logStr = "afac = " .. TableSerialization(newMission, 0)
	-- 	local flightNameClean = afac_Name:gsub('[%p%c%s]', '_')
	-- 	local logFile = io.open(PathDCE.."Debug\\"..flightNameClean.."_AFAC_"..current_time..".lua", "w")
	-- 	if logFile then
	-- 		logFile:write(logStr)
	-- 		logFile:close()
	-- 	else
	-- 		env.info("DCE_AFAC : Failed to open log file for writing.")
	-- 	end
	-- end

	ctr:resetTask() 			-- Efface les tâches existantes
	ctr:setTask(newMission)

	-- LastInjectAFAC[afac_Name] = timer.getTime() 	--update last injection time

	-- Libère l'AFAC pour la prochaine désignation
	AFAC_isRunning[afac_Name] = false

end


function CustomSearchThenEngage(groupName, radius, targetType, searchTime)
	
	-- simple, friendly version with a small cache to avoid calling getDesc()/getPlayerName() every loop
	
	local MIN_SEARCH_RADIUS = 30000
	local HELICOPTER_ZONE_RADIUS = 15000
	local ENGAGE_DURATION = 25	--50
	local RECHECK_INTERVAL = 30	--60
	local CACHE_TTL = 60 -- seconds: don't re-call heavy APIs more often than this

	radius = tonumber(radius) or MIN_SEARCH_RADIUS
	if radius < MIN_SEARCH_RADIUS then radius = MIN_SEARCH_RADIUS end

	env.info("DCE_CustomSearchThenEngage A called for " .. tostring(groupName) .. " with radius " .. tostring(radius) .. " and targetType " .. tostring(targetType))

	if CustomSearchThenEngageActive == nil then CustomSearchThenEngageActive = {} end
	if CustomSearchThenEngageActive[groupName] then
		env.info("DCE_CustomSearchThenEngage B return: already active for " .. tostring(groupName))
		return
	end
	CustomSearchThenEngageActive[groupName] = true

	-- per-unit cache kept by the closure
    local unitCache = {} -- unitId -> { playerName, desc, lastUpdate }
	
	-- cache de l'unité active (évite getUnits() en boucle)
	local activeUnit = nil
	
	-- cache état et position
	local lastAirCheck = 0
	local lastInAir = false

	local lastPosTime = 0
	local lastPos = nil

	local AIR_CHECK_INTERVAL = 10
	local POSITION_UPDATE_INTERVAL = 20

	-- Rafraîchit le cache d'une unité (infos statiques + joueur)
	-- Objectif : éviter pcall() et appels DCS coûteux répétés
	local function refreshUnitCache(u)

		-- garde-fous DCS suffisants (pcall inutile ici)
		if not u or not u.isExist or not u:isExist() then return nil end

		local id = u:getID()
		if not id then return nil end

		local now = timer.getTime()
		local c = unitCache[id]

		if not c then
			c = { static = false, dynamic = false }
			unitCache[id] = c
		end

		-- ===== STATIC (getDesc) : une seule fois par unité =====
		if c.static == false then
			local desc = u:getDesc()
			c.static = desc or nil
		end

		-- ===== DYNAMIC (playerName) : une seule fois =====
		if c.dynamic == false then
			local pname = u:getPlayerName()
			c.dynamic = pname or nil
		end

		return {
			playerName = c.dynamic,
			desc = c.static,
			lastUpdate = now
		}
	end


	local function buildTask(isHelo, x, y, rad)
		local zone = isHelo and HELICOPTER_ZONE_RADIUS or rad
		return {
			id = 'ControlledTask',
			params = {
				task = {
					enabled = true,
					auto = false,
					id = 'EngageTargetsInZone',
					number = 1,
					params = {
						targetTypes = { targetType },
						x = x,
						y = y,
						priority = 0,
						zoneRadius = zone,
					}
				},
				stopCondition = { duration = ENGAGE_DURATION }
			}
		}
	end

	-- retourne l'unité active sans rescanner si possible
	local function getActiveUnit(flight)
		if activeUnit then
			if activeUnit:isExist() and activeUnit:isActive() then
				return activeUnit
			end
			activeUnit = nil
		end

		local units = flight:getUnits()
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() and u:isActive() then
				activeUnit = u
				return u
			end
		end

		return nil
	end

	-- loop called by timer
    local function loop(_, t)
		
        local next_time = nil
        local flight = Group.getByName(groupName)

		if campL.debug then env.info("DCE_CustomSearchThenEngage loop C tick for " .. tostring(groupName) .. " at time " .. tostring(t)) end

        if flight and type(flight.isExist) == 'function' and flight:isExist() then

			local element = getActiveUnit(flight)

			if campL.debug then env.info("DCE_CustomSearchThenEngage loop D active unit for " .. tostring(groupName) .. " is " .. tostring(element and element:getName())) end

            if element then
				if campL.debug then env.info("DCE_CustomSearchThenEngage loop E check landing for " .. tostring(groupName)) end
                -- if group is landing stop the loop
                if SatusGroupAircraft and SatusGroupAircraft[groupName] and SatusGroupAircraft[groupName]["landing"] then
                    -- env.info("DCE_CustomSearchThenEngage RETURN landing " .. tostring(groupName))
					if campL.debug then env.info("DCE_CustomSearchThenEngage loop F landing detected for " .. tostring(groupName) .. ", stopping loop.") end
                    CustomSearchThenEngageActive[groupName] = nil
                    next_time = nil
                else
                   local now = timer.getTime()

					if now - lastAirCheck > AIR_CHECK_INTERVAL then
						lastInAir = element:inAir()
						lastAirCheck = now
					end

					if campL.debug then env.info("DCE_CustomSearchThenEngage loop G inAir for " .. tostring(groupName) .. " is " .. tostring(lastInAir)) end

					if lastInAir then

						if campL.debug then env.info("DCE_CustomSearchThenEngage loop H in air, checking cache for " .. tostring(groupName)) end

                        -- refresh cached infos (playerName, desc) but cache limits calls
                        local cached = refreshUnitCache(element)
                        if not (cached and cached.playerName) then
                            local cntrl = flight:getController()

							if campL.debug then env.info("DCE_CustomSearchThenEngage loop I no playerName, got controller for " .. tostring(groupName) .. ": " .. tostring(cntrl)) end
                            if cntrl then
                                -- local pos = element:getPoint()
								if not lastPos or (now - lastPosTime > POSITION_UPDATE_INTERVAL) then
									lastPos = element:getPoint()
									lastPosTime = now
								end

                                local pos = lastPos
								local elementId = element:getID()
								local catEntry = elementId and Cache_UnitCategoryByGetID[elementId]
								local isHelo = (catEntry and catEntry.category == Unit.Category.HELICOPTER)
                                local task = buildTask(isHelo, pos.x, pos.z, radius)

								if campL.debug then env.info("DCE_CustomSearchThenEngage loop J built task for " .. tostring(groupName) .. ": " .. TableSerialization(task, 0)) end

								if isHelo then
									if campL.debug then env.info("DCE_CustomSearchThenEngage J2 : isHelo: " .. tostring(groupName)) end
								end

                                cntrl:setOption(AI.Option.Air.id.PROHIBIT_AG, true)
                                local okPush, errPush = pcall(function() cntrl:pushTask(task) end)
                                if not okPush then
                                    if campL.debug then env.info("DCE_CustomSearchThenEngage J3: pushTask failed: " .. tostring(errPush)) end
                                end

                                next_time = t + RECHECK_INTERVAL
                            else
                                next_time = t + RECHECK_INTERVAL
                            end
                        else
                            -- player onboard, recheck later
                            next_time = t + RECHECK_INTERVAL
                        end
                    else
                        -- not in air, recheck later
                        next_time = t + RECHECK_INTERVAL
                    end
                end
            else
                -- no active element found, recheck later
                next_time = t + RECHECK_INTERVAL
            end
        else
            -- flight gone -> cleanup
            CustomSearchThenEngageActive[groupName] = nil
            next_time = nil
        end

		return next_time
    end
	
	timer.scheduleFunction(loop, nil, timer.getTime() + 1)
end



----------------------------------------------------------------------------------------------------
----- CustomIntercept (etape 1 : fiabilite, CAP limitee dans le temps, retour base)
----------------------------------------------------------------------------------------------------
-- Appele par le waypoint W2 de GCIscript : CustomIntercept(cible, inter, camp, vitesse, xCAP, yCAP)
-- Etats : INTERCEPT -> CAP (CAP_DURATION s, repart de zero apres chaque engagement) -> RTB
-- 13/12/2026 : la route de CAP = position actuelle -> point de CAP (orbite limitee) -> atterrissage (voir goCAP)
-- Des qu'un avion du vol s'est pose, le script n'envoie plus aucun ordre au groupe : DCS gere les restants.
-- LOGS : "DCE_CINT" dans dcs.log, seulement si la mission est en debug (campL.debug) ET CINT_LOG = true
--        (les erreurs restent toujours visibles)
do
	local CINT_LOG = true

	local MAX_INTERCEPT_RANGE = 100000 -- m
	local KEEP_TARGET_DIST = 10000  -- m : sous cette distance on garde la meme cible
	local REEVAL_INTERVAL = 15      -- s
	local CAP_DURATION = 600        -- s
	local CAP_ALT = 6000            -- m
	local CAP_SPEED = 200           -- m/s
	local RTB_SPEED = 220           -- m/s
	local RTB_LAND_ALT = 2000       -- m
	local RTB_WINGMAN_ROUTE = false  -- 14/12/2026 (TEST) : au RTB, route d'atterrissage propre a chaque ailier (bases a terre seulement). false = ancien comportement
	local RTB_WING_STEP = 2         -- s : decalage entre l'ordre au groupe et chaque ordre d'ailier
	local CAP_ACTIF = false         -- 16/12/2026 (TEST) : false = plus de CAP : sans cible, le vol rentre directement (RTB). true = ancien comportement
	local CINT_TEST_RTB_IMMEDIAT = true -- 17/12/2026 (TEST) : RTB des que tout le vol est en l'air et regroupe, sans engagement ni CAP. false = jeu normal
	local RTB_PAR_SWITCH = true      -- 17/12/2026 : RTB par SwitchWaypoint vers le W4 du plan GCI (le vol entier garde le meme plan). false = ancien setTask
    local GCI_WP_LAND = 4            -- numero du point Land (W4) dans le plan GCI (DCE_GCIscript)
	local GCI_WP_FROM = 2           -- 17/12/2026 : troncon en cours au moment du RTB : W2 -> W3 (CustomIntercept demarre au W2)
	local CINT_TEST_SANS_BINGO = true -- 17/12/2026 (TEST) : aucun bingo pour les intercepteurs (ni le notre, ni celui de DCE_RadioF10). false = jeu normal
	
	local MAX_ERRORS = 5            -- erreurs consecutives avant abandon de la surveillance

	local interceptors = {}         -- [nom du groupe] = etat

	local function clog(txt)
		if CINT_LOG and campL and campL.debug then env.info("DCE_CINT " .. txt) end
	end

	local function cerr(txt)
		env.info("DCE_CINT ERREUR " .. txt)
	end

	-- export du plan de vol / de la tache, seulement en debug
	local function dumpDebug(name, label, data)
		if not (campL and campL.debug and io and PathDCE and TableSerialization) then return end
		local clean = name:gsub('[%p%c%s]', '_')
		local f = io.open(
		PathDCE .. "Debug\\" .. clean .. "_Intercept_" .. label .. "_" .. tostring(timer.getTime()) .. ".lua", "w")
		if f then
			f:write("params = " .. TableSerialization(data, 0))
			f:close()
		end
	end

	local function setMemory(name, value)
		GroupStateMemory = GroupStateMemory or {}
		GroupStateMemory[name] = value
	end

	-- premiere unite en vol d'un groupe (nil sinon)
	local function airUnit(group)
		if not group or not group:isExist() then return nil end
		local u = group:getUnit(1)
		if u and u:isExist() then
			if u:inAir() then return u end
			return nil
		end
		local units = group:getUnits()
		for i = 1, #units do
			u = units[i]
			if u and u:isExist() and u:inAir() then return u end
		end
		return nil
	end

	local function dist2D(a, b)
		local dx, dz = a.x - b.x, a.z - b.z
		return math.sqrt(dx * dx + dz * dz)
	end

	-- choix de cible : meme logique qu'avant (sera revu aux etapes 2 et 3)
	local function chooseTarget(st, interPos)
		if st.targetName then
			local group = Group.getByName(st.targetName)
			local u = airUnit(group)
			if not u then
				st.targetName = nil
			elseif dist2D(u:getPoint(), interPos) < KEEP_TARGET_DIST then
				return st.targetName
			end
		end

		local enemy = (st.side == "red") and coalition.side.BLUE or coalition.side.RED
		local categories = { Group.Category.AIRPLANE, Group.Category.HELICOPTER }
		local bestName, bestScore = nil, math.huge

		for c = 1, #categories do
			local groups = coalition.getGroups(enemy, categories[c]) or {}
			for i = 1, #groups do
				local u = airUnit(groups[i])
				if u then
					local p = u:getPoint()
					local d = dist2D(p, interPos)
					if d < MAX_INTERCEPT_RANGE then
						local v = u:getVelocity()
						local approaching = (p.x - interPos.x) * v.x + (p.z - interPos.z) * v.z < 0
						local score = approaching and d * 0.6 or d
						if score < bestScore then
							bestName, bestScore = groups[i]:getName(), score
						end
					end
				end
			end
		end
		return bestName
	end

	local function engage(st, targetName)
		st.state = "INTERCEPT"
		st.targetName = targetName
		st.lastTarget = targetName	-- 14/12/2026 : derniere cible, pour le diagnostic AILIER
		st.capStart = nil
		setMemory(st.name, "INTERCEPT")
		clog(st.name .. " INTERCEPT cible " .. targetName .. " | carbu " .. tostring(st.fuel))

		timer.scheduleFunction(function()
			-- l'etat a pu changer pendant le delai
			if interceptors[st.name] ~= st or st.noOrder or st.state ~= "INTERCEPT" or st.targetName ~= targetName then return end
			local ok, err = pcall(function()
				local group = Group.getByName(st.name)
				local target = Group.getByName(targetName)
				if not (group and group:isExist() and target and target:isExist()) then return end
				local task = {
					id = 'EngageGroup',
					params = {
						visible = false,
						groupId = target:getID(),
						priority = 1,
						weaponType = 1069547520,
					},
				}
				group:getController():pushTask(task)
				dumpDebug(st.name, "pushTask", task)
			end)
			if not ok then cerr(st.name .. " engagement : " .. tostring(err)) end
		end, nil, timer.getTime() + 1.5)
	end

	-- base de retour : donnees GCI du vol, sinon dernier waypoint "Land" du plan d'origine
	local function findHome(st)
		local tpl = MissGroupByName and MissGroupByName[st.name]
		local pts = tpl and tpl.route and tpl.route.points
		local side = GCI and GCI.Interceptor and GCI.Interceptor[st.side]
		local flight = side and side.assigned and side.assigned[st.name]

		if flight and flight.airdromeId then
			local ab = flight.baseName and Airbase.getByName(flight.baseName)
			if ab and ab:isExist() then
				local desc = ab:getDesc()
				if desc and desc.category == Airbase.Category.SHIP then
					-- porte-avions : position actuelle ; airdromeId de GCIdata = unitId du navire
					local p = ab:getPoint()
					return { x = p.x, y = p.z, linkUnit = flight.airdromeId, label = flight.baseName }
				end
			end
			-- navire introuvable (coule) : son unitId ne doit pas etre pris pour un aerodrome
			local fromShip = pts and pts[1] and pts[1].linkUnit
			if flight.x and flight.y and not fromShip then
				return { x = flight.x, y = flight.y, airdromeId = flight.airdromeId, label = tostring(flight.baseName) }
			end
		end

		local last = pts and pts[#pts]
		if last and last.type == "Land" then
			return { x = last.x, y = last.y, airdromeId = last.airdromeId, linkUnit = last.linkUnit, label =
			"plan d'origine" }
		end
		return nil
	end

	-- point d'atterrissage pour une base trouvee par findHome (aucun numero de parking impose)
	local function landPointFor(home)
		local landPoint = {
			type = "Land",
			action = "Landing",
			x = home.x,
			y = home.y,
			alt = RTB_LAND_ALT,
			alt_type = "BARO",
			speed = RTB_SPEED,
			speed_locked = true,
			ETA_locked = false,
			task = { id = "ComboTask", params = { tasks = {} } },
		}
		if home.linkUnit then
			landPoint.linkUnit = home.linkUnit
			landPoint.helipadId = home.linkUnit
		else
			landPoint.airdromeId = home.airdromeId
		end
		return landPoint
	end

	-- 13/12/2026 : la route de CAP commence par la position actuelle.
	-- Avant : une route d'UN seul point (le point de CAP). DCS prend le 1er point d'une route pour le point de depart :
	-- route "deja finie" -> le leader rentrait se poser aussitot (MiG-25 du Pack 6 et du Pack 8, log du 13/12),
	-- et l'ailier, reste seul, partait tout droit.
	-- Maintenant : WP1 = position actuelle, WP2 = point de CAP (orbite limitee a CAP_DURATION s), WP3 = atterrissage a la base.
	-- Le vol rentre donc tout seul a la fin de la CAP, meme si le script n'envoie plus d'ordre (un avion du vol deja pose).
	local function goCAP(st, group, leader)
		local p = leader:getPoint()
		local capX = st.capX or p.x
		local capY = st.capY or p.z

		local points = {
			[1] = {
				type = "Turning Point",
				action = "Turning Point",
				x = p.x,
				y = p.z,
				alt = p.y,
				alt_type = "BARO",
				speed = CAP_SPEED,
				speed_locked = true,
				ETA_locked = false,
				task = { id = "ComboTask", params = { tasks = {} } },
			},
			[2] = {
				type = "Turning Point",
				action = "Turning Point",
				x = capX,
				y = capY,
				alt = CAP_ALT,
				alt_type = "BARO",
				speed = CAP_SPEED,
				speed_locked = true,
				ETA_locked = false,
				task = {
					id = "ComboTask",
					params = {
						tasks = {
							[1] = {
								number = 1,
								id = 'EngageTargets',
								auto = false,
								enabled = true,
								params = {
									targetTypes = { "Air" },
									priority = 0,
									maxDist = 150000,
									maxDistEnabled = true,
								},
							},
							[2] = {
								number = 2,
								id = 'ControlledTask',
								auto = false,
								enabled = true,
								params = {
									task = {
										id = 'Orbit',
										params = {
											pattern = 'Circle',
											speed = CAP_SPEED,
											altitude = CAP_ALT,
										},
									},
									stopCondition = {
										duration = CAP_DURATION,
									},
								},
							},
							[3] = {
								number = 3,
								auto = false,
								id = "WrappedAction",
								name = "BINGO RTB: ignorer le ravito Vol WPT1",
								enabled = true,
								params = {
									action = {
										id = "Option",
										params = { value = 2, name = 6 },
									},
								},
							},
						},
					},
				},
			},
		}
		local home = findHome(st)
		if home then
			points[3] = landPointFor(home)
		end

		local capMission = {
			id = 'Mission',
			params = {
				route = {
					points = points,
				},
			},
		}

		local ctr = group:getController()
		-- ctr:resetTask()	-- 15/12/2026 : retire, setTask remplace deja la tache ; le reset laissait le controleur sans tache -> RTB du leader
		ctr:setTask(capMission)

		-- fin de CAP vue par la surveillance : trajet jusqu'au point de CAP + CAP_DURATION (+ 60 s de marge)
		local dx, dz = capX - p.x, capY - p.z
		local transit = math.sqrt(dx * dx + dz * dz) / CAP_SPEED

		st.state = "CAP"
		st.targetName = nil
		st.capStart = timer.getTime()
		st.capEnd = st.capStart + transit + CAP_DURATION + 60
		setMemory(st.name, "CAP")
		clog(st.name .. " CAP pour " .. CAP_DURATION .. " s (trajet " .. math.floor(transit) .. " s), retour " .. (home and home.label or "non defini") .. " | carbu " .. tostring(st.fuel))
		dumpDebug(st.name, "CAP", capMission)
	end

	-- 14/12/2026 (TEST) : base a terre seulement (pas de porte-avions : linkUnit) : chaque ailier en vol recoit
	-- sa propre route d'atterrissage, sur le controleur de SON unite (jamais celui du groupe).
	-- Appele au RTB du vol, puis de nouveau quand un avion du vol s'est pose.
	-- Log du 15/12 : apres l'atterrissage du leader, l'ailier garde cap, altitude (1200-1300 m) et vitesse constants et s'eloigne
	-- de la base en ligne droite : il reste bloque dans le circuit d'attente d'atterrissage, qui n'a plus de fin.
	-- Envois decales de RTB_WING_STEP s entre eux (injections simultanees mal prises en compte).
	local function sendWingmenHome(st, group, leader, home, why)
		if not (RTB_WINGMAN_ROUTE and home and not home.linkUnit) then return end
		local units = group:getUnits()
		local n = 0
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() and u:inAir() and u ~= leader and not u:getPlayerName() then
				n = n + 1
				local uName = u:getName()
				timer.scheduleFunction(function()
					local ok, err = pcall(function()
						local wu = Unit.getByName(uName)
						if not (wu and wu:isExist() and wu:inAir()) then return end
						local wp = wu:getPoint()
						local wMission = {
							id = 'Mission',
							params = {
								route = {
									points = {
										[1] = {
											type = "Turning Point",
											action = "Turning Point",
											x = wp.x,
											y = wp.z,
											alt = wp.y,
											alt_type = "BARO",
											speed = RTB_SPEED,
											speed_locked = true,
											ETA_locked = false,
											task = { id = "ComboTask", params = { tasks = {} } },
										},
										[2] = landPointFor(home),
									},
								},
							},
						}
						wu:getController():setTask(wMission)
						clog(st.name .. " " .. why .. " ailier " .. uName .. " : route propre vers " .. home.label)
					end)
					if not ok then cerr(st.name .. " " .. why .. " ailier " .. tostring(uName) .. " : " .. tostring(err)) end
				end, nil, timer.getTime() + RTB_WING_STEP * n)
			end
		end
	end

	-- 17/12/2026 : RTB par SwitchWaypoint vers le W4 (Land) du plan GCI, au lieu d'un setTask.
	-- Test du 17/12 : un setTask en vol ne remplace la mission que pour le leader ; l'ailier garde sa copie
	-- du plan GCI et, une fois le leader pose, il la reprend (retour vers le W3 a l'altitude du W3).
	-- SwitchWaypoint ne remplace pas la mission : tout le vol reste sur le meme plan GCI.
	-- Numerotation : la meme que DCE_RadioF10 (bingo), 1 = premier point du plan.
	-- Le setTask d'avant reste en secours : RTB_PAR_SWITCH = false.
	local function sendRTB(st, group, leader, why)
		st.state = "RTB"
		st.targetName = nil
		st.capStart = nil
		st.capEnd = nil
		setMemory(st.name, "RTB")

		local home = findHome(st)
		local ctr = group:getController()

		if RTB_PAR_SWITCH then
			ctr:setCommand({
				id = 'SwitchWaypoint',
				params = {
					fromWaypointIndex = GCI_WP_FROM,
					goToWaypointIndex = GCI_WP_LAND,
				},
			})
			clog(st.name ..
			" RTB (" ..
			why .. ") : SwitchWaypoint vers W" .. GCI_WP_LAND .. " (Land du plan GCI) | carbu " .. tostring(st.fuel))

			-- controle (debug) : 30 s plus tard, le leader doit avoir pris le cap de sa base
			if CINT_LOG and campL and campL.debug and home then
				local leaderName = leader:getName()
				timer.scheduleFunction(function()
					local ok, err = pcall(function()
						local u = Unit.getByName(leaderName)
						if not (u and u:isExist() and u:inAir()) then return end
						local p = u:getPoint()
						local v = u:getVelocity()
						local cap = math.floor(math.deg(math.atan2(v.z, v.x)) % 360 + 0.5)
						local hp = { x = home.x, z = home.y }
						local capBase = math.floor(math.deg(math.atan2(hp.z - p.z, hp.x - p.x)) % 360 + 0.5)
						local d = math.abs(cap - capBase) % 360
						if d > 180 then d = 360 - d end
						clog(st.name ..
							" CONTROLE SwitchWaypoint +30 s : leader cap " ..
							cap .. ", cap vers " .. tostring(home.label) .. " " .. capBase
							.. " (ecart " ..
							math.floor(d + 0.5) .. ", base a " .. math.floor(dist2D(p, hp) / 1000) .. " km)"
							.. (d < 45 and " -> OK" or " -> PAS VERS LA BASE"))
					end)
					if not ok then cerr(st.name .. " controle SwitchWaypoint : " .. tostring(err)) end
				end, nil, timer.getTime() + 30)
			end
			return
		end

		if not home then
			cerr(st.name .. " RTB (" .. why .. ") : base introuvable, mission actuelle conservee")
			return
		end

		local p = leader:getPoint()
		local mission = {
			id = 'Mission',
			params = {
				route = {
					points = {
						[1] = {
							type = "Turning Point",
							action = "Turning Point",
							x = p.x,
							y = p.z,
							alt = p.y,
							alt_type = "BARO",
							speed = RTB_SPEED,
							speed_locked = true,
							ETA_locked = false,
							task = { id = "ComboTask", params = { tasks = {} } },
						},
						[2] = landPointFor(home),
					},
				},
			},
		}

		ctr:setTask(mission)
		clog(st.name .. " RTB (" .. why .. ") vers " .. home.label .. " | carbu " .. tostring(st.fuel))
		dumpDebug(st.name, "RTB", mission)

		sendWingmenHome(st, group, leader, home, "RTB")
	end

	-- nombre d'avions du groupe declares bingo (table remplie par DCE_RadioF10)
	local function countBingo(groupId)
		local t = BingoPlaneTab and BingoPlaneTab[groupId]
		local n = 0
		if t then
			for _ in pairs(t) do n = n + 1 end
		end
		return n
	end

	-- 14/12/2026 : DIAGNOSTIC (debug seulement)
	-- carburant de chaque avion du vol, ex. "1-1:0.62 1-2:0.80(sol)"
	local function fuelTxt(units)
		local t = {}
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() then
				local nm = u:getName()
				local court = string.match(nm, "(%d+%-%d+)$") or nm
				t[#t + 1] = court .. ":" .. string.format("%.2f", u:getFuel() or -1) .. (u:inAir() and "" or "(sol)")
			end
		end
		return table.concat(t, " ")
	end

	-- cap (degres) de a vers b, positions DCS (x nord, z est)
	local function capVers(a, b)
		return math.floor(math.deg(math.atan2(b.z - a.z, b.x - a.x)) % 360 + 0.5)
	end

	-- ecart (degres, 0 a 180) entre le cap suivi et un cap vers un point
	local function ecart(c1, c2)
		local d = math.abs(c1 - c2) % 360
		if d > 180 then d = 360 - d end
		return math.floor(d + 0.5)
	end

	-- AILIER : apres l'atterrissage d'un avion du vol, une ligne par avion encore en vol a chaque passage (15 s), 40 max.
	-- Pour savoir ou il va : ecart entre son cap et le cap vers la base, le point de CAP, la derniere cible, le dernier avion pose.
	-- (Controller.hasTask n'est pas utilise : d'apres la communaute DCS, il renvoie toujours false ou toujours true)
	-- ecart proche de 0 = il va vers ce point ; aucun ecart faible et cap constant = il part tout droit.
	local function diagAilier(st, group, units)
		if not (CINT_LOG and campL and campL.debug) then return end
		st.diagCount = (st.diagCount or 0) + 1
		if st.diagCount > 40 then return end
		local home = findHome(st)
		local tgtPos
		if st.lastTarget then
			local tg = Group.getByName(st.lastTarget)
			local tu = airUnit(tg)
			if tu then tgtPos = tu:getPoint() end
		end
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() and u:inAir() then
				local p = u:getPoint()
				local v = u:getVelocity()
				local vit = math.sqrt(v.x * v.x + v.z * v.z)
				local cap = math.floor(math.deg(math.atan2(v.z, v.x)) % 360 + 0.5)
				local sol = land.getHeight({ x = p.x, y = p.z })
				local txt = "AILIER " .. u:getName() .. " | carbu=" .. string.format("%.2f", u:getFuel() or -1)
					.. " alt=" .. math.floor(p.y) .. " sol=" .. math.floor(p.y - sol) .. " vit=" .. math.floor(vit) .. " cap=" .. cap
				if home then
					local hp = { x = home.x, z = home.y }
					txt = txt .. " | base " .. math.floor(dist2D(p, hp) / 1000) .. "km ecart=" .. ecart(cap, capVers(p, hp))
				end
				if st.capX and st.capY then
					local cp = { x = st.capX, z = st.capY }
					txt = txt .. " | pointCAP " .. math.floor(dist2D(p, cp) / 1000) .. "km ecart=" .. ecart(cap, capVers(p, cp))
				end
				if tgtPos then
					txt = txt .. " | cible " .. tostring(st.lastTarget) .. " " .. math.floor(dist2D(p, tgtPos) / 1000) .. "km ecart=" .. ecart(cap, capVers(p, tgtPos))
				elseif st.lastTarget then
					txt = txt .. " | cible " .. tostring(st.lastTarget) .. " absente"
				end
				if st.landedPos then
					txt = txt .. " | posee " .. math.floor(dist2D(p, st.landedPos) / 1000) .. "km ecart=" .. ecart(cap, capVers(p, st.landedPos))
				end
				clog(st.name .. " " .. txt)
			end
		end
	end

	-- retourne false quand la surveillance doit s'arreter
	local function interceptStep(st)
		local group = Group.getByName(st.name)
		if not group or not group:isExist() or group:getID() ~= st.groupId then
			clog(st.name .. " FIN : groupe disparu")
			return false
		end

		local units = group:getUnits()
		local leader = nil
		local nAlive = 0
		local landed = false
		for i = 1, #units do
			local u = units[i]
			if u and u:isExist() then
				nAlive = nAlive + 1
				if u:getPlayerName() then
					clog(st.name .. " FIN : groupe avec joueur, jamais pilote par le script")
					return false
				end
				local uName = u:getName()
				if u:inAir() then
					st.flew[uName] = true
					if not leader then leader = u end
				elseif st.flew[uName] then
					landed = true -- a vole et se retrouve au sol
					if not st.landedPos then st.landedPos = u:getPoint() end
				end
			end
		end
		if nAlive == 0 then
			clog(st.name .. " FIN : plus d'avion")
			return false
		end
		if not leader then
			if st.airborne then
				clog(st.name .. " FIN : pose")
				return false
			end
			return true -- pas encore decolle
		end
		st.airborne = true

		if CINT_LOG and campL and campL.debug then st.fuel = fuelTxt(units) end
		if landed and not st.noOrder then
			st.noOrder = true
			clog(st.name .. " un avion du vol s'est pose : plus aucun ordre envoye au groupe | etat " .. tostring(st.state)
				.. " | carbu " .. tostring(st.fuel) .. " | derniere cible " .. tostring(st.lastTarget))
			-- 15/12/2026 (TEST) : ordre aux ailiers encore en vol, sur leur propre controleur (le groupe n'est pas touche)
			sendWingmenHome(st, group, nil, findHome(st), "POSE")
		end
		if st.noOrder then
			diagAilier(st, group, units)
			return true
		end

		if CINT_TEST_SANS_BINGO then
			-- 17/12/2026 (TEST) : chaque avion est declare "deja bingo" dans la table de DCE_RadioF10,
			-- qui saute alors cet avion (pas de resetTask ni de SwitchWaypoint de sa part) ; notre propre bingo est saute aussi
			BingoPlaneTab = BingoPlaneTab or {}
			BingoPlaneTab[st.groupId] = BingoPlaneTab[st.groupId] or {}
			for i = 1, #units do
				local u = units[i]
				if u and u:isExist() then
					local cs = u:getCallsign()
					if cs then BingoPlaneTab[st.groupId][cs] = true end
				end
			end
		else
			local nBingo = countBingo(st.groupId)
			if nBingo > st.bingoSeen then
				-- au bingo, DCE_RadioF10 change aussi la tache : on (re)pose notre route de retour
				st.bingoSeen = nBingo
				sendRTB(st, group, leader, "bingo")
				return true
			end
		end
		if st.state == "RTB" then return true end

		-- 17/12/2026 (TEST) : retour a la base sans engagement ni CAP.
		-- On attend que tout le vol soit en l'air (l'ailier decolle jusqu'a 4 min apres le leader), plus 90 s pour qu'il rejoigne.
		-- Securite : RTB au plus tard 480 s apres le debut de la surveillance.
		if CINT_TEST_RTB_IMMEDIAT then
			local now = timer.getTime()
			st.testT0 = st.testT0 or now
			local nAir = 0
			for i = 1, #units do
				local u = units[i]
				if u and u:isExist() and u:inAir() then nAir = nAir + 1 end
			end
			if nAir == nAlive then st.testAllAir = st.testAllAir or now end
			if (st.testAllAir and now - st.testAllAir >= 90) or now - st.testT0 >= 480 then
				env.info("DCE_CINT_TEST " ..
				st.name ..
				" : RTB immediat (en vol " ..
				nAir .. "/" .. nAlive .. ", " .. math.floor(now - st.testT0) .. " s apres le debut)")
				sendRTB(st, group, leader, "TEST RTB immediat")
			end
			return true
		end

		local targetName = chooseTarget(st, leader:getPoint())
		if targetName then
			if st.state ~= "INTERCEPT" or st.targetName ~= targetName then
				engage(st, targetName)
			end
		elseif not CAP_ACTIF then
			-- 16/12/2026 (TEST) : plus de CAP, retour direct a la base
			sendRTB(st, group, leader, "plus de cible (CAP desactivee)")
		elseif st.state ~= "CAP" then
			goCAP(st, group, leader)
		elseif timer.getTime() >= (st.capEnd or (st.capStart + CAP_DURATION)) then
			sendRTB(st, group, leader, "fin de CAP")
		end
		return true
	end

	local function interceptLoop(st)
		if interceptors[st.name] ~= st then return nil end -- remplace par un nouveau groupe

		local ok, res = pcall(interceptStep, st)
		if not ok then
			st.errors = st.errors + 1
			cerr(st.name .. " (" .. st.errors .. "/" .. MAX_ERRORS .. ") : " .. tostring(res))
			res = (st.errors < MAX_ERRORS)
		else
			st.errors = 0
		end

		if res then return timer.getTime() + REEVAL_INTERVAL end
		interceptors[st.name] = nil
		setMemory(st.name, nil)
		return nil
	end

	function CustomIntercept(argTargetName, argInterName, argFriendSide, argSpeed, argPosX, argPosY)
		local group = Group.getByName(argInterName)
		if not group or not group:isExist() then return end

		local groupId = group:getID()
		local old = interceptors[argInterName]
		if old and old.groupId == groupId then return end -- deja surveille

		local st = {
			name = argInterName,
			groupId = groupId,
			side = argFriendSide,
			capX = tonumber(argPosX),
			capY = tonumber(argPosY),
			airborne = false,
			flew = {},
			bingoSeen = 0,
			errors = 0,
		}
		interceptors[argInterName] = st
		setMemory(argInterName, nil)
		clog(argInterName .. " debut de surveillance (cible initiale " .. tostring(argTargetName) .. ")")

		timer.scheduleFunction(interceptLoop, st, timer.getTime() + 1)
	end
end



----------------------------------------------------------------------------------------------------
----- ForceToLand -----
----------------------------------------------------------------------------------------------------
function Custom_ForceToLand(argGroupName, argSpeed, argAltLanding, argLandingX, argLandingY, argLinkUnit)
    

	env.info( "DCE_Custom_ForceToLand A0 argFlightName |"..tostring(argGroupName).."| argLandingX |"..tostring(argLandingX).."| argLandingY |"..tostring(argLandingY).."| argLinkUnit |"..tostring(argLinkUnit))

	env.info("DCE_Custom_ForceToLand A1 start func() " .. tostring(argGroupName) )

	local groupObj = Group.getByName(argGroupName)
	if groupObj and groupObj:isExist() then
		-- local leaderObj = groupObj:getUnit(1)
	
		-- local units = groupObj:getUnits()
		-- for _, unitObj in ipairs(units) do
        -- if unit and unit:isExist() and unit:isActive() and unit:inAir() then
		
		local unitObj = groupObj:getUnit(1)
		if unitObj and unitObj:isExist() then
			local leaderPosVec3 = unitObj:getPoint()

			local landingPos = { x = argLandingX, y = argLandingY }
			local curPos = { x = leaderPosVec3.x, y = leaderPosVec3.z }
			local initLinkUnit = nil

			if landingPos.x and curPos.y then

				local dist = GetDistance(curPos, landingPos)

				if SatusGroupAircraft and SatusGroupAircraft[argGroupName] then
					local oldRoute = SatusGroupAircraft[argGroupName]["waypoints"]
					initLinkUnit = #oldRoute > 0 and oldRoute[#oldRoute].linkUnit or nil
					SatusGroupAircraft[argGroupName]["forcedLanding"] = true
				else
					env.info(string.format("DCE_Custom_ForceToLand B BUG NO SatusGroupAircraft with " ..
					tostring(argGroupName)))
				end
				local varLinkUnit = argLinkUnit or initLinkUnit

				-- forcer l'atterrissage et marquer

				env.info(string.format("DCE_Custom_ForceToLand C forced landing for %s (dist=%.0f)", argGroupName,
				dist))

				-- Construire une mission simple : WP courant (Turning Point) -> WP atterrissage (Land)
				local newRoute = {
					id = 'Mission',
					params = {
						route = {
							points = {
								[1] = {
									action = "Turning Point",
									type = "Turning Point",
									x = curPos.x,
									y = curPos.y,
									alt = leaderPosVec3.y or 500,
									alt_type = "BARO",
									speed = argSpeed or 230,
									ETA_locked = false,
									task = { id = "ComboTask", params = { tasks = {} } },
								},
								[2] = nil -- on remplira ci-dessous selon landingWp
							}
						}
					}
				}

				-- Si landingWp contient un linkUnit (base/ship), on le réutilise pour avoir un "vrai" landing
				local landPoint = {
					action = "Landing",
					type = "Land",
					alt = argAltLanding or 0,
					alt_type = "RADIO",
					speed = argSpeed or 230,
					x = landingPos.x,
					y = landingPos.y,
					ETA_locked = false,
					task = { id = "ComboTask", params = { tasks = {} } },
				}

				if varLinkUnit then
					landPoint.linkUnit = varLinkUnit
					landPoint.helipadId = varLinkUnit
				end

				newRoute.params.route.points[2] = landPoint

				-- Appliquer en remplaçant la mission : Controller.setTask
				local ctrl = groupObj:getController()
				if ctrl then
                    -- On utilise pcall pour éviter crash si API différente
					
					-- local ok, err = pcall(function()
					-- 	Controller.setTask(ctrl, newRoute)
                    -- end)
					
                    Controller.setTask(ctrl, newRoute)
					
					-- if not ok then
					-- 	env.info("DCE_Custom_ForceToLand D Controller.setTask failed: " .. tostring(err))
					-- 	return false
					-- end
					env.info("DCE_Custom_ForceToLand E  mission d'atterrissage appliquée pour " .. tostring(groupObj:getName()))
					return true
				end



				if campL.debug then
					--export custom mission log
					local current_time = timer.getTime()
					local logStr = "newRoute = " .. TableSerialization(newRoute, 0)
					local flightNameClean = argGroupName:gsub('[%p%c%s]', '_')
					local logFile = io.open(
					PathDCE .. "Debug\\" .. flightNameClean .. "_" .. "Custom_ForceToLand" .. "_" .. tostring(current_time) .. ".lua", "w")
					if logFile then
						logFile:write(logStr)
						logFile:close()
					else
						env.info("DCE_Custom_ForceToLand F Failed to open log file for writing.")
					end
				end
				-- break
			else
				env.info("DCE_Custom_ForceToLand Z ERROR missing landingPos or curPos")
				_affiche(landingPos, "DCE_Custom_ForceToLand C landingPos")
				_affiche(curPos, "DCE_Custom_ForceToLand D curPos")
			end
		end
	end
end


----------------------------------------------------------------------------------------------------
----- orbit position task -----
----------------------------------------------------------------------------------------------------

--lets flight orbit at the current position the task was applied (regardless of waypoints)
function OrbitPosition(arg_FlightName, arg_Alt, arg_Speed, arg_UntilTime)
	
	local flight = Group.getByName(arg_FlightName)							--get group
	local current_time0 = timer.getTime()
	-- env.info(
	-- 	"DCE_Orbit A, grpname |"..tostring(arg_FlightName).."|Alt|"..tostring(arg_Alt).."|Speed|"
	-- 	..tostring(arg_Speed).."|UntilTime|"..tostring(arg_UntilTime).."|current_time0|"..tostring(current_time0)
	-- )

	local function execute()
		-- env.info("DCE_Orbit B ")

		if flight then														--group still exists

			local current_time = timer.getTime()
			env.info( "DCE_Orbit C "..tostring(arg_FlightName).." "..tostring(current_time))

			-- local var_duration = tonumber(UntilTime) - current_time

			local leader = flight:getUnit(1)								--get first unit in group
			local cntrl = flight:getController()							--get controller of group
			local posVec3 = leader:getPoint()									--get position

			local task_entry = {
				["enabled"] = true,
				["auto"] = false,
				["id"] = "ControlledTask",
				["number"] = 1,
				["params"] =
				{
					["task"] =
					{
						["id"] = "Orbit",
						["params"] =
						{
							["altitude"] = arg_Alt,
							["pattern"] = "Circle",
							["speed"] = arg_Speed,
							["point"] = { x = posVec3.x, y = posVec3.z},
						},
					},
					["stopCondition"] =
					{
						["time"] = tonumber(arg_UntilTime),
						-- ["duration"] = tonumber(var_duration),
					}
				}
			}
			cntrl:pushTask(task_entry)										--set task for group

			-- if campL.debug then
			-- 	local logStr = "OrbitPosition = " .. TableSerialization(task_entry, 0)
			-- 	local flightNameClean = arg_FlightName:gsub('[%p%c%s]', '_')
			-- 	local logFile = io.open(PathDCE.."Debug\\"..flightNameClean.."_".. "OrbitPosition_"..current_time..".lua", "w")
			-- 	if logFile then
			-- 		logFile:write(logStr)
			-- 		logFile:close()
			-- 	else
			-- 		env.info("DCE_OrbitPosition: Failed to open log file for writing.")
			-- 	end
			-- end
		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 2)

end


----------------------------------------------------------------------------------------------------
------------------------------------ RTB task ------------------------------------------------------
----------------------------------------------------------------------------------------------------

--actualizes the xy position of the CV/base to assign a correct position to WPT landing
function Custom_RTB_2_Base(grpname, BaseName, speed, alt)
	
	env.info( "Custom_RTB_2_Base A, grpname |"..tostring(grpname).."|"..tostring(BaseName).."|"..tostring(speed).."|"..tostring(alt))

	local function execute()

		local flight = Group.getByName(grpname)								--get Group
		local gpGid = Group.getID(flight)
		local leader = flight:getUnit(1)									--get first unit in group
		local base = Unit.getByName(BaseName)								--trouve le CV si c'en est un

		if not base or base == nil then
			base = Airbase.getByName(BaseName)								--trouve la base si c'est un Airbase

			if not base or base == nil then									--trouve la base si le nom est incomplet
				if  baseFullName[BaseName] then
					BaseName =  baseFullName[BaseName]
					base = Airbase.getByName(BaseName)
					env.info( "Custom_RTB_2_Base B, BaseName |"..tostring(BaseName).."| base |"..tostring(base))
				end
			end

			env.info( "Custom_RTB_2_Base C, BaseName |"..tostring(BaseName).."| base |"..tostring(base))
			-- _affiche(base, "Custom_RTB_2_Base D base")
		end

		if leader and base  then													--unit still exists

			-- env.info( "Custom_RTB_2_Base, PASSE if flight and Base ")
			-- trigger.action.outText( "Custom_RTB_2_Base, PASSE if flight and Base ", 30)

			local posFlightVec3 = leader:getPoint()									--get position
			local pt_start = {
				x = posFlightVec3.x,
				y = posFlightVec3.z,
				z = posFlightVec3.y,
			}

			local posBaseVec3 = base:getPoint()										--get position	
			local uId = base:getID()
			local pt_landing = {
				x = posBaseVec3.x,
				y = posBaseVec3.z,
				z = posBaseVec3.y,
				Id = uId,
			}

			local current_time = timer.getTime()
			local distance01 = math.sqrt(math.pow(pt_start.x - pt_landing.x, 2) + math.pow(pt_start.y - pt_landing.y, 2))

			local route = {}
			route = {
					[1] =
					{
						["alt"] = tonumber(pt_start.z + 100),
						["action"] = "Turning Point",
						["type"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = speed,
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["ETA"] = current_time + 1 ,
						["ETA_locked"] = true,
						["y"] = pt_start.y,
						["x"] = pt_start.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					}, -- end of [1]  
				[2] =
				{
					["alt"] = tonumber((pt_start.z + pt_landing.z + 100) / 2),
					["action"] = "Landing",
					["alt_type"] = "BARO",
					["speed"] = speed,
					["task"] =
					{
						["id"] = "ComboTask",
						["params"] =
						{
							["tasks"] =
							{
							}, -- end of ["tasks"]
						}, -- end of ["params"]
					}, -- end of ["task"]
					["type"] = "Land",
					["ETA"] = (distance01 / speed) + current_time,
					["ETA_locked"] = false,
					["y"] = pt_landing.y,
					["x"] = pt_landing.x,
					["name"] = "",
					["formation_template"] = "",
					["speed_locked"] = true,
					['linkUnit'] = pt_landing.Id,
					['helipadId'] = pt_landing.Id,
				}
			}

			local Mission = {
				id = 'Mission',
				params = {
					route = {
						points = route
					}
				}
			}

			if campL.debug then
				local logStr = "Custom_RTB_2_Base = " .. TableSerialization(Mission, 0)
				local grpnameClean = grpname:gsub('[%p%c%s]', '_')
				local logFile = io.open(PathDCE.."Debug\\"..grpnameClean.."_".. "Custom_RTB_2_Base.lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				else
					env.info("DCE_Custom_RTB_2_Base: Failed to open log file for writing.")
				end
			end
			env.info( "Custom_RTB_2_Base M,  setTask ")

			--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
			LastInjectFlightPlan[gpGid] = Mission

			local ctr = flight:getController()
			Controller.setTask(ctr, Mission)


		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)

end	--Custom_RTB_2_Base


----------------------------------------------------------------------------------------------------
------------------------------------ Custom_AddWptSAR task ------------------------------------------
----------------------------------------------------------------------------------------------------

--ajoute des wpt lorsqu'il trouve un EjectedPilot en plus
--04/12/2026 : retour CSAR sans repasser par la zone de ramassage d'origine (voir le bloc "CSAR" plus bas)
--13/12/2026 : les commandes de waypoint sont construites avec string.format("%q") : un nom avec apostrophe (base Tha'lah, groupe...) ne casse plus la commande
function Custom_AddWptSAR(grpname, baseName, mgrsChute, speed, alt)
	local current_time = timer.getTime()
	env.info("current_time: " ..
	tostring(current_time) ..
	" Custom_AddWptSAR A, grpname |" ..
	tostring(grpname) .. "|" .. tostring(baseName) .. "|" .. tostring(speed) .. "|" .. tostring(alt))

	--rayon (m) de la zone de ramassage d'origine autour du point "Attack" : les points dedans (Attack, Target, Egress...) sont deja faits
	local SAR_ZONE_RAMASSAGE = 1000

	--fin de route de retour memorisee par groupe (sert si "Attack" n'est plus trouvable)
	if not CSAR_RouteRetour then CSAR_RouteRetour = {} end

	--tache "Script" a coller dans un ComboTask de waypoint
	local function scriptTask(num, cmd)
		return
		{
			["enabled"] = true,
			["auto"] = false,
			["id"] = "WrappedAction",
			["number"] = num,
			["params"] =
			{
				["action"] =
				{
					["id"] = "Script",
					["params"] =
					{
						["command"] = cmd,
					},
				},
			},
		}
	end

	--numero du point nomme "Attack" dans une liste de waypoints (0 si absent)
	local function findAttackPoint(pts)
		if pts then
			for Npoint, point in ipairs(pts) do
				if point.name == "Attack" then
					return Npoint
				end
			end
		end
		return 0
	end

	--le point est-il dans la zone de ramassage d'origine ? (jamais vrai pour un point d'atterrissage)
	local function dansZone(p, ax, ay)
		if type(p) ~= "table" or p.type == "Land" then return false end
		local px, py = tonumber(p.x), tonumber(p.y)
		if not (px and py and ax and ay) then return false end
		return (px - ax) ^ 2 + (py - ay) ^ 2 < SAR_ZONE_RAMASSAGE ^ 2
	end

	--retire d'un waypoint les scripts qui ne doivent plus tourner au retour :
	--Custom_SAR / Custom_AddWptSAR (ramassage non voulu) et Custom_Altitude (numero de tag de l'ancienne route, faux ici)
	local function retireScripts(pt)
		local t = pt and pt.task and pt.task.params and pt.task.params.tasks
		if type(t) ~= "table" then return end
		local garde = {}
		local keys = {}
		for k, _ in pairs(t) do
			if type(k) == "number" then keys[#keys + 1] = k end
		end
		table.sort(keys)
		for _, k in ipairs(keys) do
			local tk = t[k]
			if type(tk) == "table" then
				local cmd = tk.params and tk.params.action and tk.params.action.params and
				tk.params.action.params.command
				cmd = cmd and tostring(cmd)
				if not (cmd and (string.find(cmd, "Custom_SAR(", 1, true) or string.find(cmd, "Custom_AddWptSAR(", 1, true)
						or string.find(cmd, "Custom_Altitude(", 1, true))) then
					garde[#garde + 1] = tk
					tk.number = #garde
				end
			end
		end
		pt.task.params.tasks = garde
	end

	local function execute()
		local flight = Group.getByName(grpname)
		if not flight or not flight:isExist() then
			return
		end

		local coalitionId = tostring(flight:getCoalition()) --obligé pour le string, car 0 est impossible en numerotation de table
		local leader = flight:getUnit(1)
		local base = Unit.getByName(baseName)         --trouve le CV si c'en est un
		local gpGid = Group.getID(flight)

		if not base or base == nil then
			base = Airbase.getByName(baseName) --trouve la base si c'est un Airbase

			if not base or base == nil then --trouve la base si le nom est incomplet
				if baseFullName[baseName] then
					baseName = baseFullName[baseName]
					base = Airbase.getByName(baseName)
				end
			end
		end

		if leader and base then
			local posFlightVec3 = leader:getPoint()
			local pt_start = {
				x = posFlightVec3.x,
				y = posFlightVec3.z,
				z = posFlightVec3.y,
			}
			local pt_dest = {
				x = 0,
				y = 0,
				z = 0,
				Id = 0,
			}
			local fuelPercent = Unit.getFuel(leader)

			local posBaseVec3 = base:getPoint()
			local uId = base:getID()

			local pt_landing = {
				x = posBaseVec3.x,
				y = posBaseVec3.z,
				z = posBaseVec3.y,
				Id = uId,
			}

			current_time = timer.getTime()
			local distanceLanding = math.sqrt(math.pow(pt_start.x - pt_landing.x, 2) +
			math.pow(pt_start.y - pt_landing.y, 2))
			local selectedDistance = 999999
			local nb_survivor = 0

			for MGRS_Chute, zone in pairs(ZoneSAR) do
				for N_Pilot, uPilot in ipairs(zone) do
					if string.lower(uPilot.sideName) == CoalitionIdAlphaToName[coalitionId] then
						if uPilot.name and uPilot.embarked ~= true and (uPilot.status == "MIA" or uPilot.status == "EVAC_possible") and uPilot.pos then
							local distance = math.sqrt(math.pow(pt_start.x - uPilot.pos.x, 2) +
								math.pow(pt_start.y - uPilot.pos.y, 2))
							if distance < selectedDistance then
								selectedDistance = distance
								pt_dest = {
									x = uPilot.pos.x,
									y = uPilot.pos.y,
									z = land.getHeight({
										x = uPilot.pos.x,
										y =
											uPilot.pos.y
									}),
									Id = 0
								}
								nb_survivor = nb_survivor + 1
							end
						end
					end
				end
			end

			local newRoute = {}
			if nb_survivor >= 1 and fuelPercent >= 0.5 and selectedDistance < 15001 then
				local distance01 = math.sqrt(math.pow(pt_start.x - pt_dest.x, 2) + math.pow(pt_start.y - pt_dest.y, 2))
				local heading = GetHeading({ x = pt_dest.x, y = pt_dest.y }, { x = pt_landing.x, y = pt_landing.y })
				local pt_inter = GetOffsetPoint({ x = pt_dest.x, y = pt_dest.y }, heading, 1000)

				pt_inter.alti = land.getHeight({ x = pt_inter.x, y = pt_inter.y })

				newRoute = {
					[1] =
					{
						["alt"] = tonumber(pt_start.z + 100),
						["action"] = "Turning Point",
						["type"] = "Turning Point",
						["alt_type"] = "BARO",
						["name"] = "if nb_survivor >= 1",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(1,
										string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["ETA"] = current_time,
						["ETA_locked"] = true,
						["y"] = pt_start.y,
						["x"] = pt_start.x,
						["formation_template"] = "",
						["speed_locked"] = true,
					}, -- end of [1]
					[2] =
					{
						["alt"] = tonumber(pt_dest.z + 100),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = current_time + 1,
						["ETA_locked"] = false,
						["y"] = pt_dest.y,
						["x"] = pt_dest.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[3] =
					{
						["alt"] = tonumber(pt_dest.z + 100),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(1,
										-- %q : un nom de base avec apostrophe (ex. Tha'lah) cassait la commande (log du 12/12)
										string.format("Custom_SAR(%q, %q, %q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName),
											tostring(pt_landing.x), tostring(pt_landing.y), tostring(mgrsChute), tostring(speed), tostring(alt))),
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = (distance01 / speed) + current_time,
						["ETA_locked"] = false,
						["y"] = pt_dest.y,
						["x"] = pt_dest.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[4] =
					{
						["alt"] = tonumber(pt_inter.alti + 250),
						["action"] = "Turning Point",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
									[1] = scriptTask(2,
										string.format("Custom_Altitude(%q, '  nil  ', '4')", tostring(grpname))), -- %q : nom protege
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Turning Point",
						["ETA"] = current_time + 1,
						["ETA_locked"] = false,
						["y"] = pt_inter.y,
						["x"] = pt_inter.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
					},
					[5] =
					{
						["alt"] = tonumber((pt_dest.z + pt_landing.z + 100) / 2),
						["action"] = "Landing",
						["alt_type"] = "BARO",
						["speed"] = tonumber(speed),
						["task"] =
						{
							["id"] = "ComboTask",
							["params"] =
							{
								["tasks"] =
								{
								}, -- end of ["tasks"]
							}, -- end of ["params"]
						}, -- end of ["task"]
						["type"] = "Land",
						["ETA"] = (distanceLanding / speed) + current_time,
						["ETA_locked"] = false,
						["y"] = pt_landing.y,
						["x"] = pt_landing.x,
						["name"] = "",
						["formation_template"] = "",
						["speed_locked"] = true,
						['linkUnit'] = tonumber(pt_landing.Id),
						['helipadId'] = tonumber(pt_landing.Id),
					}
				}
			else --si rien d'autre, on rentre à la base
				--CSAR : retour par la FIN de la route originale (ce qui suit la zone de ramassage : Split, Land...), jamais en ligne droite.
				--La route d'origine est cherchee en premier dans MissGroupByName, car Custom_SAR a ecrase LastInjectFlightPlan avec sa propre
				--route, qui ne contient plus "Attack".
				--04/12/2026 :
				--  * les points de la zone de ramassage d'origine (a moins de SAR_ZONE_RAMASSAGE m du point "Attack" : Attack, Target, Egress...)
				--    ne sont plus recopies : apres un detour vers un 2e pilote, l'helico ne repasse plus par le 1er ;
				--  * ces points sont aussi RETIRES du plan de vol original (MissGroupByName) ;
				--  * la fin de route gardee est memorisee (CSAR_RouteRetour) : si "Attack" n'est plus trouvable, on la reprend.
				--  Le 1er point du retour = position actuelle avec Custom_Altitude tag 1 : le trajet est recalcule par les vallees.
				local copyRoute = nil
				if string.find(grpname, "CSAR") then
					local src
					local attackPoint = 0

					local mg = MissGroupByName and MissGroupByName[grpname]
					src = mg and mg.route and mg.route.points
					attackPoint = findAttackPoint(src)

					if attackPoint == 0 then
						local lastPlan = LastInjectFlightPlan and LastInjectFlightPlan[gpGid]
						src = lastPlan and lastPlan.params and lastPlan.params.route and lastPlan.params.route.points
						attackPoint = findAttackPoint(src)
					end

					local suite = nil --points du retour, apres la zone de ramassage
					if attackPoint > 0 then
						local copie = Deepcopy(src)
						local ax, ay = tonumber(copie[attackPoint].x), tonumber(copie[attackPoint].y)

						suite = {}
						local nRetire = 0
						for i = attackPoint + 1, #copie do
							if dansZone(copie[i], ax, ay) then
								nRetire = nRetire + 1
							else
								suite[#suite + 1] = copie[i]
							end
						end

						--retire la zone de ramassage (Attack compris) du plan de vol original
						if mg and mg.route and src == mg.route.points and ax and ay then
							local garde = {}
							for _, p in ipairs(mg.route.points) do
								if not dansZone(p, ax, ay) then garde[#garde + 1] = p end
							end
							env.info("DCE_Custom_AddWptSAR CSAR " ..
								tostring(grpname) .. " : zone de ramassage retiree du plan original ("
								.. tostring(#mg.route.points) .. " -> " .. tostring(#garde) .. " points)")
							mg.route.points = garde
						end

						if #suite > 0 then
							CSAR_RouteRetour[grpname] = Deepcopy(suite)
						end
						env.info("DCE_Custom_AddWptSAR CSAR " .. tostring(grpname) .. " : retour = " .. tostring(#suite)
							.. " points d'origine, " .. tostring(nRetire) .. " points de ramassage sautes")
					elseif CSAR_RouteRetour[grpname] then
						suite = Deepcopy(CSAR_RouteRetour[grpname])
						env.info("DCE_Custom_AddWptSAR CSAR " ..
						tostring(grpname) .. " : Attack introuvable, fin de route memorisee reprise")
					end

					if suite and #suite > 0 then
						for i = 1, #suite do
							retireScripts(suite[i])
						end

						--point de depart = position actuelle ; son Custom_Altitude (tag 1) lance le calcul du retour par les vallees
						copyRoute = {
							[1] =
							{
								["alt"] = tonumber(pt_start.z + 100),
								["action"] = "Turning Point",
								["type"] = "Turning Point",
								["alt_type"] = "BARO",
								["name"] = "Retour CSAR",
								["speed"] = tonumber(speed) or tonumber(suite[1].speed) or 55,
								["task"] =
								{
									["id"] = "ComboTask",
									["params"] =
									{
										["tasks"] =
										{
											[1] = scriptTask(1,
												string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
										}, -- end of ["tasks"]
									}, -- end of ["params"]
								}, -- end of ["task"]
								["ETA"] = current_time,
								["ETA_locked"] = true,
								["y"] = pt_start.y,
								["x"] = pt_start.x,
								["formation_template"] = "",
								["speed_locked"] = true,
							},
						}
						for i = 1, #suite do
							copyRoute[#copyRoute + 1] = suite[i]
						end
					end
				end

				if copyRoute then
					newRoute = copyRoute
				else --pas de CSAR, ou pas de route d'origine exploitable : route generique (depart avec tag 1, puis Landing)
					newRoute = {
						[1] =
						{
							["alt"] = tonumber(pt_start.z + 100),
							["action"] = "Turning Point",
							["type"] = "Turning Point",
							["alt_type"] = "BARO",
							["name"] = "ELSE SAR&Autre",
							["speed"] = tonumber(speed),
							["task"] =
							{
								["id"] = "ComboTask",
								["params"] =
								{
									["tasks"] =
									{
										[1] = scriptTask(1,
											string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname))), -- %q : nom protege
									}, -- end of ["tasks"]
								}, -- end of ["params"]
							}, -- end of ["task"]
							["ETA"] = current_time + 1,
							["ETA_locked"] = true,
							["y"] = pt_start.y,
							["x"] = pt_start.x,
							["formation_template"] = "",
							["speed_locked"] = true,
						}, -- end of [1]
						[2] =
						{
							["alt"] = tonumber((pt_dest.z + pt_landing.z + 100) / 2),
							["action"] = "Landing",
							["alt_type"] = "BARO",
							["speed"] = tonumber(speed),
							["task"] =
							{
								["id"] = "ComboTask",
								["params"] =
								{
									["tasks"] =
									{
									}, -- end of ["tasks"]
								}, -- end of ["params"]
							}, -- end of ["task"]
							["type"] = "Land",
							["ETA"] = (distanceLanding / speed) + current_time,
							["ETA_locked"] = false,
							["y"] = pt_landing.y,
							["x"] = pt_landing.x,
							["name"] = "",
							["formation_template"] = "",
							["speed_locked"] = true,
							['linkUnit'] = tonumber(pt_landing.Id),
							['helipadId'] = tonumber(pt_landing.Id),
						}
					}
				end --if copyRoute
			end --if nb_survivor >= 1 and fuelPercent >= 0.5 and selectedDistance < 15001

			local Mission = {
				id = 'Mission',
				params = {
					route = {
						points = newRoute
					}
				}
			}

			if campL.debug then
				local logStr = "Custom_AddWptSAR = " .. TableSerialization(Mission, 0)
				local grpnameClean = grpname:gsub('[%p%c%s]', '_')
				local logFile = io.open(PathDCE .. "Debug\\" .. grpnameClean ..
				"_Custom_AddWptSAR_" .. current_time .. ".lua", "w")
				if logFile then
					logFile:write(logStr)
					logFile:close()
				end
			end

			--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
			LastInjectFlightPlan[gpGid] = Mission
			local ctr = flight:getController()
			Controller.setTask(ctr, Mission)
		end
	end

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)
end --Custom_AddWptSAR



----------------------------------------------------------------------------------------------------
-------------------------------------------- SAR task ----------------------------------------------
----------------------------------------------------------------------------------------------------

--Makes a personalized approach depending on the presence of a landing point or a soldier or the sea 
function Custom_SAR(grpname, baseName, baseNameX, baseNameY, mgrsChute, speed, alt)
	
    local current_time = timer.getTime()
	local t0
	
    local function execute()
	
		current_time = timer.getTime()
		local flight = Group.getByName(grpname)								--get Group
		local leader = flight:getUnit(1)									--get first unit in group
		local base = Unit.getByName(baseName)								--get unit
		local grpCoalitionId = tostring(flight:getCoalition())
		local gpGid = Group.getID(flight)

		local posFlightVec3 = leader:getPoint()									--get position
		local currentPos = {
			x = posFlightVec3.x,
			y = posFlightVec3.z,
			z = posFlightVec3.y,
		}

		-- local uSAR_Speed = speed /2 *3
		local pt_dest = {
			x = 0,
			y = 0,
			z = 0,
			Id = 0,
			SoldierGroupID = 0,
			landingPossible = false,
			uPilotName = "",
		}

		local posBaseVec3
		local uId
		local baseNameZ = land.getHeight({x = baseNameX, y = baseNameY})
		local pt_landing = {
			x = baseNameX,
			y = baseNameY,
			z = baseNameZ,
		}

		--TODO CV est aussi une base, il faut donc lui coller l'alti, ici aussi

		if base then
			posBaseVec3 = base:getPoint()
			uId = base:getID()

			pt_landing.x = posBaseVec3.x
			pt_landing.y = posBaseVec3.z
			pt_landing.Id = uId

		end

		--TODO ajouter la distinction par camp (???)
		local posEjectPilotVec3

		local selected_distance = 9999999
		local selectedEjection = {}

		--13/12/2026 : le pilote vise (5e argument : nom du pilote, ou nom de la zone MGRS) est choisi en priorite, sans limite de distance.
		--Utile quand Custom_SAR est lance juste apres le decollage (WP2 pres de la base) : le pilote peut etre a plus de 15 km.
		--S'il n'est pas (ou plus) eligible : le plus proche a moins de 15 km, comme avant.
		local wanted = tostring(mgrsChute or "")
		local bestWanted = nil		-- meilleur candidat parmi les pilotes vises (sans limite de distance)
		local bestNear = nil		-- meilleur candidat a moins de 15 km

		for MGRS_Chute, zone in pairs(ZoneSAR) do
			for N_Pilot, uPilot in ipairs(zone) do
				if  string.lower(uPilot.sideName) ==  CoalitionIdAlphaToName[grpCoalitionId]  then
					local authorisesRescue = true
					local wrongSide = false
					local eny_Side = DCS_ENI_Side[uPilot.sideName]
					if not string.find(grpname, "CSAR") and campL.boundary and campL.boundary[eny_Side] and campL.boundary[eny_Side] ~= nil then
						wrongSide =  CheckPointInPoly_XY_2({x=uPilot.pos.x,y=uPilot.pos.y} , campL.boundary[eny_Side])
						if wrongSide  then
							authorisesRescue = false
						end
					end

					if authorisesRescue and uPilot.name and uPilot.name ~= nil and not uPilot.embarked then

						local unitPilot = Unit.getByName(uPilot.name)
						local temp_x, temp_y, temp_z = 0, 0, 0
						local distance = 0
						local temp_SoldierGroupID = 0
						local temp_landingPossible = uPilot.landingPossible

						if uPilot.pos.surfaceType == 3 then												--dans l'eau: pas de soldat
							temp_x, temp_y, temp_z = uPilot.pos.x, uPilot.pos.y, uPilot.pos.z
							temp_SoldierGroupID = 0
						elseif unitPilot and unitPilot ~= nil then
							posEjectPilotVec3 = unitPilot:getPoint()
							temp_x, temp_y, temp_z = posEjectPilotVec3.x, posEjectPilotVec3.z, posEjectPilotVec3.y
							temp_SoldierGroupID = unitPilot:getGroup():getID()
							-- temp_landingPossible = unitPilot.landingPossible

						end

						--pas de soldat et pas dans l eau : position inconnue (0,0), pilote ignore
						if not (temp_x == 0 and temp_y == 0) then
							distance = math.sqrt(math.pow(currentPos.x - temp_x, 2) + math.pow(currentPos.y - temp_y, 2))

							local cand = {
								distance = distance,
								x = temp_x, y = temp_y, z = temp_z,
								landingPossible = temp_landingPossible,
								SoldierGroupID = temp_SoldierGroupID,
								uPilot = uPilot,
							}
							if wanted ~= "" and (uPilot.name == wanted or MGRS_Chute == wanted) then
								if not bestWanted or distance < bestWanted.distance then bestWanted = cand end
							end
							if distance <= 15000 and (not bestNear or distance < bestNear.distance) then
								bestNear = cand
							end
						end
					end
				end
			end
		end

		local chosen = bestWanted or bestNear
		if chosen then
			selected_distance = chosen.distance
			pt_dest.x = chosen.x
			pt_dest.y = chosen.y
			pt_dest.z = chosen.z
			pt_dest.landingPossible = chosen.landingPossible
			pt_dest.SoldierGroupID = chosen.SoldierGroupID
			pt_dest.uPilotName = chosen.uPilot.name
			selectedEjection = chosen.uPilot
			if campL and campL.debug then
				env.info("DCE_Custom_SAR: " .. tostring(grpname) .. " -> " .. tostring(pt_dest.uPilotName) .. " a " .. math.floor(selected_distance) .. " m ("
					.. (chosen == bestWanted and "pilote vise" or "le plus proche a moins de 15 km") .. ")")
			end
		end

		-- si pas de présence de soldat, simulant le piloteEjecté: on sort (cas des ejected en mer, par exemple)
		if pt_dest.x == 0 then
			env.info("DCE_Custom_SAR: aucun pilote eligible pour " .. tostring(grpname) .. " (pilote vise : " .. wanted .. ") -> route conservee")
			return
		end

		local distanceLanding = math.sqrt(math.pow(currentPos.x - pt_landing.x, 2) + math.pow(currentPos.y - pt_landing.y, 2))
		local headingRTB = GetHeading({x=pt_dest.x, y=pt_dest.y} , {x=pt_landing.x, y=pt_landing.y} )
		-- local distanceRTB = distanceLanding/2
		local distanceRTB = 1500
		local pointRTB = GetOffsetPoint({x=pt_dest.x, y=pt_dest.y}, headingRTB, distanceRTB)
		local pointRTBz = land.getHeight({x =pointRTB.x, y = pointRTB.y})
		local pt50m
		selectedTransport = 1

		--test tous les cas: landing or not
		if pt_dest.SoldierGroupID == 0 or pt_dest.theatreCercle == false then
			-- si pas Id soldier: ejectedPilot sur l eau, on ne se pose pas
			pt_dest.landingPossible = false

		elseif pt_dest.landingPossible then

			--on tente la position  50m plus loin que l'ejectedPilot pour ne par lui tomber dessus
			pt50m = GetOffsetPoint({x=pt_dest.x, y=pt_dest.y}, 0, 50 )

			local certitudeLand  = true     --on est sur que le terrain n'est pas en partie, de l'eau
			local altiMax = 0
			local altiMin = 999999
			for angle = 0, 360, 45 do

				local sondagePt = GetOffsetPoint({x=pt50m.x, y=pt50m.y}, angle, 25 )
				local sondageAlti = land.getHeight({x =sondagePt.x, y = sondagePt.y})
				local typeLand = land.getSurfaceType({x =sondagePt.x, y = sondagePt.y})
				if typeLand ~= 1 then
					certitudeLand = false
				end
				if sondageAlti > altiMax then
					altiMax = sondageAlti
				end
				if sondageAlti < altiMin then
					altiMin = sondageAlti
				end
			end
			local testDeniv = altiMax - altiMin

			if testDeniv < 5 and certitudeLand then
				-- si le denivelé est faible, on se pose
				pt_dest.landingPossible = true
			else
				-- si le denivelé est faible, on se pose
				pt_dest.landingPossible = false
			end

		end

        if SAR_HOVER_ONLY then pt_dest.landingPossible = false end
		
		-- le debut de la route, identique pour tous
		local route = {
			[1] =
				{
					["alt"] = currentPos.z,
					["action"] = "Turning Point",
					["type"] = "Turning Point",
					["alt_type"] = "BARO",
					["speed"] = tonumber(speed),
					["task"] =
					{
						["id"] = "ComboTask",
						["params"] =
						{
							["tasks"] =
							{
								[1] = {
									["enabled"] = true,
									["auto"] = false,
									["id"] = "WrappedAction",
									["number"] = 1,
									["params"] = {
										["action"] = {
											["id"] = "Script",
											["params"] = {
												["command"] = string.format("Custom_Altitude(%q, '  nil  ', '1')", tostring(grpname)) } -- %q : nom protege
										}
									},
								},
							}, -- end of ["tasks"]
						}, -- end of ["params"]
					}, -- end of ["task"]
					["ETA"] = current_time ,
					["ETA_locked"] = true,
					["y"] = currentPos.y,
					["x"] = currentPos.x,
					["name"] = "Custom_SAR() A",
					["formation_template"] = "",
					["speed_locked"] = true,
				}, -- end of [1]  
			[2] =
			{
				["alt"] = pt_dest.z + 150 ,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (selected_distance / speed) + current_time ,
				["ETA_locked"] = false,
				["y"] = pt_dest.y,
				["x"] = pt_dest.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},
			[3] =
			{
				["alt"] = pt_dest.z + 150,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (selected_distance / speed) + current_time + 2 ,
				["ETA_locked"] = false,
				["y"] = pt_dest.y,
				["x"] = pt_dest.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},	--[3] = 
			[4] =
			{
				["alt"] = pointRTBz + 150 ,
				["action"] = "Turning Point",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						[1] =
							{
								["enabled"] = true,
								["auto"] = false,
								["id"] = "WrappedAction",
								["number"] = 1,
								["params"] =
								{
									["action"] =
									{
										["id"] = "Script",
										["params"] =
										{
											["command"] = string.format("Custom_Altitude(%q, '  nil  ', '4')", tostring(grpname)), -- %q : nom protege
										},
									},
								},
							}, -- end of [1]
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Turning Point",
				["ETA"] =  (distanceRTB / speed) + current_time ,
				["ETA_locked"] = false,
				["y"] = pointRTB.y,
				["x"] = pointRTB.x,
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
			},
			[5] =
			{
				["alt"] = tonumber(pt_landing.z + 100),
				["action"] = "Landing",
				["alt_type"] = "BARO",
				["speed"] = tonumber(speed),
				["task"] =
				{
					["id"] = "ComboTask",
					["params"] =
					{
						["tasks"] =
						{
						}, -- end of ["tasks"]
					}, -- end of ["params"]
				}, -- end of ["task"]
				["type"] = "Land",
				["ETA"] = (distanceLanding / speed) + current_time,
				["ETA_locked"] = false,
				["y"] = tonumber(pt_landing.y),
				["x"] = tonumber(pt_landing.x),
				["name"] = "",
				["formation_template"] = "",
				["speed_locked"] = true,
				['linkUnit'] = tonumber(pt_landing.Id),
				['helipadId'] = tonumber(pt_landing.Id),
			},
		}


		if pt_dest.SoldierGroupID == 0 and pt_dest.landingPossible then

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() B",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "ControlledTask",
							["enabled"] = true,
							["params"] =
							{
								["task"] =
								{
									["id"] = "Orbit",
									["params"] =
									{
										["speedEdited"] = true,
										["pattern"] = "Circle",
										["speed"] = 0,		--["speed"] = 0.27777777777778,
										["altitude"] = pt_dest.z + 80,
										["altitudeEdited"] = true,
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["duration"] = 90,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [2]
						-- [3] = 
						-- {
						-- 	["enabled"] = true,
						-- 	["auto"] = false,
						-- 	["id"] = "WrappedAction",
						-- 	["number"] = 3,
						-- 	["params"] = 
						-- 	{
						-- 		["action"] = 
						-- 		{
						-- 			["id"] = "Script",
						-- 			["params"] = 
						-- 			{
						-- 				["command"] = "Custom_Altitude('" .. grpname .. "',  '  nil  ', '" .."3".. "')",
						-- 			},
						-- 		},
						-- 	},
						-- }, -- end of [3]
					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}


		elseif pt_dest.landingPossible then

			env.info( "Custom_SAR Z  ")

			selectedTransport = selectedTransport + 1

			-- env.info( "Custom_SAR M selectedTransport "..tostring(selectedTransport))

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() C",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "Embarking",
							["number"] = 1,
							["params"] =
							{
								["selectedTransport"] = tonumber(selectedTransport),
								["distributionFlag"] = false,
								["groupsForEmbarking"] =
								{
									[1] = tonumber(pt_dest.SoldierGroupID),
								}, -- end of ["groupsForEmbarking"]
								["durationFlag"] = true,
								["y"] = pt50m.y,
								["x"] = pt50m.x,
								["distribution"] =
									{
										[tonumber(selectedTransport)] =
										{
											[1] = tonumber(pt_dest.SoldierGroupID),
										}, -- end of [1]
									}, -- end of ["distribution"]
									["duration"] = 800,
							}, -- end of ["params"]
						}, -- end of [1]
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "DespawnSoldierAliasPilot('" .. pt_dest.uPilotName .. "')",
										["command"] = string.format("local g = Group.getByName(%q) local u = g and g:getUnit(1) if u and u:isExist() then DespawnSoldierAliasPilot({%q, true, nil, u:getName()}) end", tostring(grpname), tostring(pt_dest.uPilotName)), -- %q : noms proteges ; 14/12/2026 : rien si l helico a disparu
									},
								},
							},

						},
						[3] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
																				["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [3]
						-- [4] = 
						-- {
						-- 	["enabled"] = true,
						-- 	["auto"] = false,
						-- 	["id"] = "WrappedAction",
						-- 	["number"] = 4,
						-- 	["params"] = 
						-- 	{
						-- 		["action"] = 
						-- 		{
						-- 			["id"] = "Script",
						-- 			["params"] = 
						-- 			{
						-- 				["command"] = "Custom_Altitude('" .. grpname .. "',  '  nil  ', '" .."3".. "')",
						-- 			},
						-- 		},
						-- 	},
						-- }, -- end of [4]
					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}	--route[3]["task"]

			-- env.info( "Custom_SAR N testDeniv < 5 landingPossible? (norm OUI) "..tostring(selectedEjection.landingPossible))


		elseif not pt_dest.landingPossible then
			-- testDeniv > 5  ( le denivellé est trop important, l helico se pose pas)

			route[3]["task"] =
			{
				["id"] = "ComboTask",
				["name"] = "Custom_SAR() D",
				["params"] =
				{
					["tasks"] =
					{
						[1] =
						{
							["number"] = 1,
							["auto"] = false,
							["id"] = "ControlledTask",
							["enabled"] = true,
							["params"] =
							{
								["task"] =
								{
									["id"] = "Follow",
									["params"] =
									{
										["lastWptIndexFlagChangedManually"] = true,
										["groupId"] = tonumber(pt_dest.SoldierGroupID),
										["lastWptIndexFlag"] = false,
										["pos"] =
										{
											["y"] = 60,
											["x"] = 0,
											["z"] = 0,
										}, -- end of ["pos"]
									}, -- end of ["params"]
								}, -- end of ["task"]
								["stopCondition"] =
								{
									["duration"] = 150,
								}, -- end of ["stopCondition"]
							}, -- end of ["params"]
						},
						[2] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 2,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										-- ["command"] = "DespawnSoldierAliasPilot('" .. pt_dest.uPilotName .. "')",
										["command"] = string.format("local g = Group.getByName(%q) local u = g and g:getUnit(1) if u and u:isExist() then DespawnSoldierAliasPilot({%q, false, nil, u:getName()}) end", tostring(grpname), tostring(pt_dest.uPilotName)), -- %q : noms proteges ; 14/12/2026 : rien si l helico a disparu
									},
								},
							},

						},
						[3] =
						{
							["enabled"] = true,
							["auto"] = false,
							["id"] = "WrappedAction",
							["number"] = 3,
							["params"] =
							{
								["action"] =
								{
									["id"] = "Script",
									["params"] =
									{
										["command"] = string.format("Custom_AddWptSAR(%q, %q, %q, %q, %q)", tostring(grpname), tostring(baseName), tostring(mgrsChute), tostring(speed), tostring(alt)) -- %q : noms avec apostrophe acceptes,
									}, -- end of ["params"]
								}, -- end of ["action"]
							}, -- end of ["params"]
						}, -- end of [2]

					}, -- end of ["tasks"]
				}, -- end of ["params"]

			}	--route[3]["task"]

			if not pt_dest.SoldierGroupID or pt_dest.SoldierGroupID == 0 then

				route[3]["task"]["params"]["tasks"][1]["params"]["task"] =
				{
					["id"] = "Orbit",
					["params"] =
					{
						["speedEdited"] = true,
						["name"] = "Custom_SAR() E",
						["pattern"] = "Circle",
						["speed"] = 0,		--["speed"] = 0.27777777777778,
						["altitude"] = 10,
						["altitudeEdited"] = true,
					}, -- end of ["params"]
				}

			end

			selectedEjection.landingPossible = false
			-- env.info( "Custom_SAR O testDeniv > 5 landingPossible? (norm NON) "..tostring(selectedEjection.landingPossible))

		end

		local mission = {
			id = 'Mission',
			params = {
				route = {
					points = route
				}
			}
		}

		if campL.debug then
			local logStr = "Custom_SAR = " .. TableSerialization(mission, 0)
			local grpnameClean = grpname:gsub('[%p%c%s]', '_')
			local logFile = io.open(PathDCE.."Debug\\"..grpnameClean.."_".. "Custom_SAR_"..current_time..".lua", "w")
			if logFile then
				logFile:write(logStr)
				logFile:close()
			else
				env.info("DCE_Custom_SAR_: Failed to open log file for writing.")
			end
		end
		-- env.info( "Custom_SAR, PASSE setTask PathDCE: "..tostring(PathDCE))

		--ajoute le plan de vol dans db, pour utiliser plus tard si necessaire, car DCS ne garde pas en env.mission les plan de vol ajouté à l'arrache
		LastInjectFlightPlan[gpGid] = mission

		local ctr = flight:getController()
		Controller.setTask(ctr, mission)

	end     --fin execute

	timer.scheduleFunction(execute, nil, timer.getTime() + 1)

end	--Custom_SAR

