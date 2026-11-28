--ATO_Gen_95_CsarTrace.lua
--TRACE CSAR (debug) : pourquoi un pilote ejecte n'a pas (ou peu) de mission CSAR.
--Charge par ATO_Generator.lua avec IncludeOptional : si ce fichier est supprime, rien ne casse.
--Pour couper sans rien supprimer : CSAR_TRACE = false (ligne ci-dessous).
--
--Ne modifie AUCUNE fonction existante :
--  - enveloppe rejectStep pour compter les refus qui concernent la tache CSAR
--  - a la fin de la generation (CsarTrace.Report, appele par ATO_Generator.lua), lit en lecture seule :
--    camp_ZoneSAR, targetlist, oob_air, AcftAvail, draftSorties, multipackByTargetName, ATO
--Sortie : Debug/CSAR_Trace.txt (ecrase a la 1re passe de generation, complete aux passes suivantes)
--Un bloc par pilote : 1 camp_ZoneSAR / 2 targetlist / 3 escadrilles CSAR / 4 drafts / 5 ATO / VERDICT
-------------------------------------------------------------------------------------------------------

CSAR_TRACE = false

if not CSAR_TRACE then
	CsarTrace = nil
	return
end

CsarTrace = CsarTrace or { pass = 0 }
local T = CsarTrace
T.pass = T.pass + 1
T.rejects = {}		--T.rejects[nomPilote][nomSquad]["etape|raison"] = { n = nombre, data = donnees du 1er refus }
T.noTarget = {}		--refus CSAR sans cible connue : T.noTarget[nomSquad]["etape|raison"] = nombre


-------------------------------------------------------------------------------------------------------
-- 1) capture des refus CSAR (enveloppe de rejectStep)
-------------------------------------------------------------------------------------------------------
local function record(ctx, step, reason, data)

	local squad = (ctx.unit and ctx.unit.name) or ctx.name or "?"
	local key = tostring(step) .. "|" .. tostring(reason)

	local tgt
	if type(data) == "table" and data.target then
		tgt = tostring(data.target)
	else
		tgt = ctx.targetName or ctx.target_name
	end

	if tgt then
		T.rejects[tgt] = T.rejects[tgt] or {}
		local bySquad = T.rejects[tgt][squad]
		if not bySquad then
			bySquad = {}
			T.rejects[tgt][squad] = bySquad
		end
		local e = bySquad[key]
		if e then
			e.n = e.n + 1
		else
			bySquad[key] = { n = 1, data = data }
		end
	else
		T.noTarget[squad] = T.noTarget[squad] or {}
		T.noTarget[squad][key] = (T.noTarget[squad][key] or 0) + 1
	end
end

--rejectStep est redefini a chaque chargement de ATO_Gen_00_Debug.lua : on l'enveloppe une seule fois par chargement
if rejectStep and rejectStep ~= T.wrapper then
	local orig = rejectStep
	T.wrapper = function(ctx, step, reason, data, bloc, line)
		orig(ctx, step, reason, data, bloc, line)
		if type(ctx) == "table" and ctx.task == "CSAR" then
			pcall(record, ctx, step, reason, data)		--la trace ne doit jamais casser la generation
		end
	end
	rejectStep = T.wrapper
end


-------------------------------------------------------------------------------------------------------
-- 2) petits outils
-------------------------------------------------------------------------------------------------------
local function fmt(v)
	if type(v) == "number" then
		if v == math.floor(v) then return tostring(v) end
		return string.format("%.2f", v)
	end
	return tostring(v)
end

--donnees d'un refus sur une ligne (seulement les valeurs simples)
local function dataTxt(data)
	if type(data) ~= "table" then
		if data == nil then return "" end
		return tostring(data)
	end
	local t = {}
	for k, v in pairs(data) do
		if type(v) ~= "table" then
			t[#t + 1] = tostring(k) .. "=" .. fmt(v)
		end
	end
	table.sort(t)
	return table.concat(t, " ")
end

--portee max des loadouts CSAR du type (nil si inconnue)
local function squadMaxRange(unit)
	local list = LoadoutsList and LoadoutsList[unit.type] and LoadoutsList[unit.type]["CSAR"]
	if not list and db_loadouts and db_loadouts[unit.type] then
		list = db_loadouts[unit.type]["CSAR"]
	end
	if type(list) ~= "table" then return nil end

	local best
	for _, l in pairs(list) do
		if type(l) == "table" and l.range and (not best or l.range > best) then
			best = l.range
		end
	end
	return best
end

--meme regle que RecomputeSelectedUnitSAR (ATO_Gen_Main.lua) : rend true/false + la raison
local function squadCheck(unit, target)
	if unit.inactive then return false, "escadrille inactive" end

	local ready = (unit.roster and unit.roster.ready) or 0
	if ready < 1 then return false, "aucun appareil pret (roster.ready=" .. tostring(ready) .. ")" end

	if HumainOnlyUnit and HumainOnlyUnit(unit) then return false, "humainOnly" end

	local base = unit.base and db_airbases[unit.base]
	if not (base and base.inactive ~= true and base.x and base.y) then
		return false, "base absente ou inactive (" .. tostring(unit.base) .. ")"
	end

	if HeliSquadCanReach and not HeliSquadCanReach(unit, "CSAR", target) then
		return false, "pilote au-dessus du plafond"
	end

	return true, "candidate"
end


-------------------------------------------------------------------------------------------------------
-- 3) rapport (appele a la fin de ATO_Generator.lua)
-------------------------------------------------------------------------------------------------------
function T.ReportBody()

	--== liste des pilotes : camp_ZoneSAR + cibles CSAR de targetlist ==
	local pilots, order = {}, {}
	local function getP(name)
		if not pilots[name] then
			pilots[name] = { name = name }
			order[#order + 1] = name
		end
		return pilots[name]
	end

	local emptyZones = {}
	for side, zones in pairs(camp_ZoneSAR or {}) do
		if type(zones) == "table" then
			for zoneName, zone in pairs(zones) do
				if type(zone) == "table" then
					if not zone[1] then
						emptyZones[#emptyZones + 1] = tostring(side) .. " / " .. tostring(zoneName)
					end
					for _, zp in ipairs(zone) do
						if type(zp) == "table" and zp.name then
							local p = getP(zp.name)
							p.zp = zp
							p.zone = zoneName
							p.zoneSide = side
						end
					end
				end
			end
		end
	end

	for side, targets in pairs(targetlist or {}) do
		if type(targets) == "table" then
			for _, tg in pairs(targets) do
				if type(tg) == "table" and tg.task == "CSAR" then
					local name = tg.titleName or tg.name
					if name then
						local p = getP(name)
						p.tl = tg
						p.tlSide = side
					end
				end
			end
		end
	end

	--== vols CSAR de l'ATO, par camp et par cible ==
	local atoBy = {}
	for side, packs in pairs(ATO or {}) do
		atoBy[side] = {}
		if type(packs) == "table" then
			for pN, pack in pairs(packs) do
				if type(pack) == "table" then
					for role, flights in pairs(pack) do
						if type(flights) == "table" then
							for _, fl in ipairs(flights) do
								if type(fl) == "table" and fl.task == "CSAR" and fl.target_name then
									local l = atoBy[side][fl.target_name] or {}
									atoBy[side][fl.target_name] = l
									l[#l + 1] = { txt = "pack " .. tostring(pN) .. " " .. tostring(role) .. " : " .. tostring(fl.name) .. " x" .. tostring(fl.number) .. " " .. tostring(fl.type), squad = fl.name }
								end
							end
						end
					end
				end
			end
		end
	end

	--== drafts CSAR, par camp et par cible ==
	local draftBy = {}
	for side, drafts in pairs(draftSorties or {}) do
		draftBy[side] = {}
		if type(drafts) == "table" then
			for _, d in ipairs(drafts) do
				if type(d) == "table" and d.task == "CSAR" and d.target_name then
					local l = draftBy[side][d.target_name] or {}
					draftBy[side][d.target_name] = l
					l[#l + 1] = d
				end
			end
		end
	end

	--== escadrilles CSAR, par camp ==
	local csarSquads = {}
	for side, squads in pairs(oob_air or {}) do
		csarSquads[side] = {}
		if type(squads) == "table" then
			for _, u in pairs(squads) do
				if type(u) == "table" and u.name and u.tasks and u.tasks["CSAR"] then
					table.insert(csarSquads[side], u)
				end
			end
		end
	end

	--== un bloc par pilote ==
	local load = {}			--load[squad] = { pilots = n, missions = n }
	local function L(squad)
		load[squad] = load[squad] or { pilots = 0, missions = 0 }
		return load[squad]
	end

	local verdictCount = {}
	local nbMission, nbTarget = 0, 0
	local blocks = {}

	for _, name in ipairs(order) do
		local p = pilots[name]
		local zp, tg = p.zp, p.tl
		local side = p.tlSide or p.zoneSide or (zp and zp.sideName) or "?"
		local b = {}
		local function bw(s) b[#b + 1] = s end
		local verdict

		if tg then nbTarget = nbTarget + 1 end

		bw("PILOTE " .. tostring(name) .. "  (camp " .. tostring(side) .. ")")

		--1 camp_ZoneSAR
		if zp then
			bw("  1 camp_ZoneSAR : zone=" .. tostring(p.zone) .. " status=" .. tostring(zp.status)
				.. (zp.reason and (" raison=" .. tostring(zp.reason)) or "")
				.. " surface=" .. tostring((zp.pos and zp.pos.surfaceType) or zp.SurfaceType)
				.. " campEnnemi=" .. tostring(zp.inTheEnemyCamp)
				.. " ATO=" .. tostring(zp.ATO))
		else
			bw("  1 camp_ZoneSAR : ABSENT")
		end

		--2 targetlist
		if tg then
			bw("  2 targetlist   : ATO=" .. tostring(tg.ATO) .. " inactive=" .. tostring(tg.inactive)
				.. " priority=" .. tostring(tg.priority) .. " x/y=" .. (tg.x and "ok" or "MANQUANT")
				.. " status=" .. tostring(tg.status)
				.. " selectedUnitSAR(debrief)='" .. tostring(tg.selectedUnitSAR) .. "'")
		else
			bw("  2 targetlist   : ABSENT")
		end

		if not tg then
			if zp and zp.status ~= "EVAC_possible" and zp.status ~= "MIA" then
				verdict = "statut " .. tostring(zp.status) .. " : pilote sorti du circuit (normal)"
			elseif zp then
				verdict = "ABSENT de targetlist alors que status=" .. tostring(zp.status) .. " (DC_UpdateTargetlist : voir zones vides en tete)"
			else
				verdict = "pilote inconnu"
			end
		elseif tg.inactive then
			verdict = "cible inactive"
		elseif not tg.x then
			verdict = "pas de position x/y"
		end

		--3 escadrilles CSAR du camp
		local list = csarSquads[side] or {}
		local bestName, bestDist = "", math.huge
		local selectedRejects

		if tg and tg.x then
			local lines = {}
			for _, u in ipairs(list) do
				local okC, why = squadCheck(u, tg)
				local base = u.base and db_airbases[u.base]
				local dist = (base and base.x and base.y) and GetDistance(base, tg) or nil
				local rng = squadMaxRange(u)
				local av = AcftAvail and AcftAvail[u.name]

				local line = "     - " .. u.name .. " (" .. tostring(u.type) .. ", " .. tostring(u.base) .. ") : " .. why
					.. " | ready=" .. tostring(u.roster and u.roster.ready)
					.. " | dispo=" .. tostring(av and av.available) .. " assigne=" .. tostring(av and av.assigned)
					.. " | dist=" .. (dist and (math.floor(dist / 1000) .. " km") or "?")
					.. " | portee max=" .. (rng and (math.floor(rng / 1000) .. " km") or "?")
				if dist and rng and dist > rng then line = line .. "  TROP LOIN" end
				lines[#lines + 1] = line

				local rj = T.rejects[name] and T.rejects[name][u.name]
				if rj then
					for key, e in pairs(rj) do
						lines[#lines + 1] = "         refus " .. key .. " x" .. e.n .. "  " .. dataTxt(e.data)
					end
				end

				if okC and dist and dist < bestDist then
					bestDist = dist
					bestName = u.name
				end
			end

			bw("  3 escadrilles CSAR du camp : " .. #list .. " | plus proche candidate (info, CSAR_SELECTED_UNIT_ONLY=" .. tostring(CSAR_SELECTED_UNIT_ONLY) .. ") : '" .. bestName .. "'"
				.. ((bestName ~= "") and (" a " .. math.floor(bestDist / 1000) .. " km") or ""))
			for _, l in ipairs(lines) do bw(l) end

			--refus captes pour des escadrilles absentes de la liste (au cas ou)
			for squadName, rj in pairs(T.rejects[name] or {}) do
				local inList = false
				for _, u in ipairs(list) do
					if u.name == squadName then inList = true break end
				end
				if not inList then
					for key, e in pairs(rj) do
						bw("     - " .. tostring(squadName) .. " (hors liste) refus " .. key .. " x" .. e.n .. "  " .. dataTxt(e.data))
					end
				end
			end

			if bestName ~= "" then
				L(bestName).pilots = L(bestName).pilots + 1
				selectedRejects = T.rejects[name] and T.rejects[name][bestName]
			end

			if not verdict then
				if #list == 0 then
					verdict = "aucune escadrille avec la tache CSAR dans oob_air[" .. tostring(side) .. "]"
				elseif bestName == "" then
					verdict = "aucune escadrille CSAR candidate (raisons ci-dessus)"
				end
			end
		end

		--4 drafts
		local dl = (draftBy[side] and draftBy[side][name]) or {}
		bw("  4 drafts CSAR crees : " .. #dl)
		for _, d in ipairs(dl) do
			bw("     - " .. tostring(d.id) .. " squad=" .. tostring(d.name) .. " nb=" .. tostring(d.number)
				.. " score=" .. fmt(d.score) .. " minscore=" .. tostring(d.loadout and d.loadout.minscore)
				.. " prio=" .. tostring(d.targetPriority) .. " ajouteATO=" .. tostring(d.atoMainAdded)
				.. (d.csarDistKm and (" dist=" .. tostring(d.csarDistKm) .. " km coefProxi=" .. fmt(d.csarProxiCoef)) or ""))
			if type(d.rejected) == "table" then
				local seen, n = {}, 0
				for _, r in ipairs(d.rejected) do
					local s = tostring(r.sujet)
					if not seen[s] and n < 6 then
						seen[s] = true
						n = n + 1
						bw("         rejet : " .. s .. ((r.cause ~= nil) and (" | " .. dataTxt(r.cause)) or ""))
					end
				end
			end
		end
		local mp = multipackByTargetName and multipackByTargetName[name]
		if mp then bw("     nbPack restant=" .. tostring(mp.nbPack)) end

		--5 ATO
		local al = atoBy[side] and atoBy[side][name]
		if al then
			local t = {}
			for _, a in ipairs(al) do
				t[#t + 1] = a.txt
				if a.squad then L(a.squad).missions = L(a.squad).missions + 1 end
			end
			bw("  5 ATO : " .. table.concat(t, " ; "))
			nbMission = nbMission + 1
			verdict = "MISSION GENEREE"
		else
			bw("  5 ATO : aucun vol CSAR")
		end

		if not verdict and tg and tg.ATO ~= true then
			--le generateur ne range dans targetNamePrio / targetListPrio que les cibles ATO=true
			verdict = "ATO=" .. tostring(tg.ATO) .. " dans targetlist : cible ignoree par le generateur (" .. #dl .. " draft(s))"
		end

		if not verdict then
			if #dl == 0 then
				local first
				if selectedRejects then
					for key, e in pairs(selectedRejects) do
						first = (first and (first .. ", ") or "") .. key .. " x" .. e.n
					end
				end
				verdict = "aucun draft cree" .. (first and (" (escadrille choisie refusee : " .. first .. ")") or " (voir refus des escadrilles)")
			else
				verdict = "drafts crees mais non retenus (voir rejets : priorite, nbPack, stock partage)"
			end
		end

		bw("  VERDICT : " .. verdict)
		bw("")

		--compteur par cause (texte avant la premiere parenthese / les deux-points)
		local cause = string.match(verdict, "^([^%(:]+)") or verdict
		cause = string.gsub(cause, "%s+$", "")
		verdictCount[cause] = (verdictCount[cause] or 0) + 1

		blocks[#blocks + 1] = table.concat(b, "\n")
	end

	--== ecriture ==
	local out = {}
	local function w(s) out[#out + 1] = s end

	w("==================== CSAR TRACE - passe " .. tostring(T.pass) .. " - " .. os.date("%Y-%m-%d %H:%M:%S") .. " ====================")
	w("pilotes connus : " .. #order .. " | cibles CSAR dans targetlist : " .. nbTarget .. " | pilotes avec mission : " .. nbMission)
	w("")
	w("VERDICTS :")
	local vk = {}
	for k in pairs(verdictCount) do vk[#vk + 1] = k end
	table.sort(vk, function(a, b) return verdictCount[a] > verdictCount[b] end)
	for _, k in ipairs(vk) do w("   " .. verdictCount[k] .. " x " .. k) end
	w("")

	w("CHARGE DES ESCADRILLES CSAR (pilotes dont elle est la plus proche / appareils prets / missions generees) :")
	for side, list in pairs(csarSquads) do
		for _, u in ipairs(list) do
			local l = load[u.name] or { pilots = 0, missions = 0 }
			local av = AcftAvail and AcftAvail[u.name]
			w("   " .. tostring(side) .. " " .. u.name .. " (" .. tostring(u.type) .. ") : " .. l.pilots .. " pilote(s) / ready=" .. tostring(u.roster and u.roster.ready)
				.. " dispo=" .. tostring(av and av.available) .. " / " .. l.missions .. " mission(s)" .. (u.inactive and "  [inactive]" or ""))
		end
	end
	w("")

	if #emptyZones > 0 then
		w("ATTENTION zones de camp_ZoneSAR sans pilote [1] : DC_UpdateTargetlist (Error_04) fait 'break' et ignore les zones SUIVANTES du camp :")
		for _, z in ipairs(emptyZones) do w("   " .. z) end
		w("")
	end

	local hasNoTarget = false
	for squad, keys in pairs(T.noTarget) do
		if not hasNoTarget then
			w("REFUS CSAR SANS CIBLE CONNUE (avant le choix de la cible) :")
			hasNoTarget = true
		end
		for key, n in pairs(keys) do w("   " .. tostring(squad) .. " : " .. key .. " x" .. n) end
	end
	if hasNoTarget then w("") end

	w("-------------------- DETAIL PAR PILOTE --------------------")
	w("")
	for _, blk in ipairs(blocks) do w(blk) end

	local mode = "a"
	if T.pass == 1 then mode = "w" end
	local f = io.open("Debug/CSAR_Trace.txt", mode)
	if f then
		f:write(table.concat(out, "\n") .. "\n\n")
		f:close()
	end

	if AddLog then
		AddLog("CSAR_TRACE passe " .. tostring(T.pass) .. " : " .. #order .. " pilote(s), " .. nbTarget .. " cible(s) CSAR, " .. nbMission .. " mission(s) -> Debug/CSAR_Trace.txt")
	end
end

function T.Report()
	local ok, err = pcall(T.ReportBody)
	if not ok then
		local txt = "CSAR_TRACE erreur (la generation n'est pas touchee) : " .. tostring(err)
		if AddLog then AddLog(txt) end
		print(txt)
	end
end
