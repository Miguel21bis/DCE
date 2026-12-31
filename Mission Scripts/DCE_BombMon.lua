-- DCE_BombMon.lua
-- Suivi des bombardements IA (BombMon).
-- Extrait de DCE_CustomTasksScript.lua (code deplace tel quel).
-------------------------------------------------------------------------------------------------------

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
