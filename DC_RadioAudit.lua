--DC_RadioAudit.lua
--Audit des frequences radio de la mission generee -> Debug/RadioAudit.log
--Charge par MAIN_NextMission.lua juste apres DC_Briefing.lua (les vols, les radios des clients et Db_Frequency sont alors definitifs).
--Lecture seule : ne modifie rien dans la mission. Mettre RADIO_AUDIT = false (avant le chargement) pour le couper.
--
--Contenu du log :
--  1) contexte (mission, cote du joueur, type du joueur, ordre des bandes)
--  2) plages utilisables : RadioPlayerWaveRanges et RadioWaveCommon
--  3) Db_Frequency des types presents (clients + vols IA)
--  4) tous les vols avec leur frequence, leur bande, et le verdict vis-a-vis des clients
--  5) resume : anomalies (frequence IA que des clients ne peuvent pas regler)
-------------------------------------------------------------------------------------------------------

if RADIO_AUDIT == nil then RADIO_AUDIT = true end

local LOG_FILE = "Debug/RadioAudit.log"

--==========================  outils d'ecriture  ==========================

local function fmtF(f)
	f = tonumber(f)
	if not f then return "nil" end
	return string.format("%.3f", f)
end

--une plage {min=,max=} ou une liste de plages -> "225.000-399.975 | 116.000-151.975"
local function fmtRanges(r)
	if type(r) ~= "table" then return "(aucune)" end

	if r.min and r.max then
		return fmtF(r.min) .. "-" .. fmtF(r.max)
	end

	local t = {}
	for _, x in ipairs(r) do
		if type(x) == "table" and x.min and x.max then
			t[#t + 1] = fmtF(x.min) .. "-" .. fmtF(x.max)
		end
	end
	if #t == 0 then return "(aucune)" end
	return table.concat(t, " | ")
end

--nom de la bande d'une frequence (HF, LVHF, VHF, UHF) d'apres RADIO_WAVES
local function bandeDe(freq)
	freq = tonumber(freq)
	if not freq then return "?" end
	if type(RADIO_WAVES) == "table" then
		for name, w in pairs(RADIO_WAVES) do
			if type(w) == "table" and w.min and w.max and freq >= w.min and freq <= w.max then
				return tostring(name)
			end
		end
	end
	return "hors-bande"
end

--=====================  acces aux donnees radio d'un type  =====================

--numeros des radios du type "t" qui acceptent la frequence (structure Db_Frequency[t].radio produite par DCE_FindCommonRadioRanges)
local function radiosAcceptant(typeName, freq)
	local db = Db_Frequency and Db_Frequency[typeName]
	if not db then return nil end

	local res = {}
	for n, radio in ipairs(db.radio or {}) do
		for _, rg in ipairs(radio.range or {}) do
			if rg.min and rg.max and freq >= rg.min and freq <= rg.max then
				res[#res + 1] = n
				break
			end
		end
	end
	return res
end

local function resumeDb(typeName)
	local db = Db_Frequency and Db_Frequency[typeName]
	if not db then return "ABSENT de Db_Frequency" end

	local lignes = {}

	local hr = db.HumanRadio
	if hr then
		if hr.rangeFrequency then
			lignes[#lignes + 1] = "HumanRadio rangeFrequency " .. fmtRanges(hr.rangeFrequency)
		else
			lignes[#lignes + 1] = "HumanRadio " .. fmtF(hr.minFrequency) .. "-" .. fmtF(hr.maxFrequency)
		end
	else
		lignes[#lignes + 1] = "HumanRadio : aucune"
	end

	if db.panelRadio then
		for n, r in pairs(db.panelRadio) do
			lignes[#lignes + 1] = "panelRadio[" .. tostring(n) .. "] " .. tostring(r.name) .. " " .. fmtRanges(r.range)
		end
	end

	for n, r in ipairs(db.radio or {}) do
		lignes[#lignes + 1] = "radio[" .. n .. "] " .. tostring(r.name) .. " (" .. tostring(r.source) .. ", "
			.. tostring(r.nbCanal) .. " canaux) " .. fmtRanges(r.range)
	end

	return table.concat(lignes, "\n         ")
end

--==========================  collecte des vols  ==========================

local function collecteVols()
	local liste = {}

	if not (mission and mission.coalition) then return liste end

	for sideName, side in pairs(mission.coalition) do
		for _, country in pairs(side.country or {}) do
			for _, cat in ipairs({ "plane", "helicopter" }) do
				local c = country[cat]
				if type(c) == "table" and type(c.group) == "table" then
					for _, g in ipairs(c.group) do
						local u1 = g.units and g.units[1]
						if u1 then
							local client = false
							for _, u in ipairs(g.units) do
								if u.skill == "Client" or u.skill == "Player" then client = true end
							end

							liste[#liste + 1] = {
								side   = tostring(sideName),
								g      = g,
								type   = tostring(u1.type),
								client = client,
								task   = tostring(g.task),
								name   = tostring(g.name),
								freq   = tonumber(g.frequency),
								mod    = g.modulation,
							}
						end
					end
				end
			end
		end
	end

	--ordre fixe : le log est comparable d'une passe a l'autre
	table.sort(liste, function(a, b)
		if a.side ~= b.side then return a.side < b.side end
		return a.name < b.name
	end)

	return liste
end

--la frequence est-elle posee dans un canal d'une radio des unites du groupe client ?
local function frequencePoseeChezClient(g, freq)
	for _, u in ipairs(g.units or {}) do
		if type(u.Radio) == "table" then
			for _, radio in pairs(u.Radio) do
				for _, ch in pairs(radio.channels or {}) do
					if tonumber(ch) and math.abs(tonumber(ch) - freq) < 0.0005 then
						return true
					end
				end
			end
		end
	end
	return false
end

--======================  ecriture du rapport complet  ======================

local function EcrireAudit(f)
	local function w(txt) f:write(txt .. "\n") end

	local vols = collecteVols()

	w("==============================================================================")
	w("RADIO AUDIT - " .. tostring(camp and camp.title) .. " - mission " .. tostring(camp and camp.mission)
		.. " - passe " .. tostring(RadioAuditPasse) .. " - " .. os.date("%Y-%m-%d %H:%M:%S"))
	w("==============================================================================")

	----------------------------------------------------------------
	-- 1) contexte
	----------------------------------------------------------------
	w("")
	w("[1] CONTEXTE")
	w("  PlayerSide                 = " .. tostring(PlayerSide))
	w("  SidePlayer                 = " .. tostring(SidePlayer))
	w("  CurrentPlayerAircraftType  = " .. tostring(CurrentPlayerAircraftType))
	w("  TypePlanePlayer            = " .. tostring(TypePlanePlayer))

	if type(WavePriority) == "table" then
		for sideName, p in pairs(WavePriority) do
			local pl = (type(p) == "table" and type(p.plane) == "table") and table.concat(p.plane, ", ") or "?"
			local he = (type(p) == "table" and type(p.heli) == "table") and table.concat(p.heli, ", ") or "?"
			w("  WavePriority[" .. tostring(sideName) .. "]  avion : " .. pl .. "   |   helico : " .. he)
		end
	end

	----------------------------------------------------------------
	-- 2) plages utilisables
	----------------------------------------------------------------
	w("")
	w("[2] PLAGES UTILISABLES")
	w("  RadioPlayerWaveRanges (module joueur) : " .. fmtRanges(RadioPlayerWaveRanges))

	if type(RadioWaveCommon) == "table" then
		for _, sideName in ipairs({ "blue", "red" }) do
			local sc = RadioWaveCommon[sideName]
			if type(sc) == "table" then
				local noms = {}
				for wave in pairs(sc) do noms[#noms + 1] = tostring(wave) end
				table.sort(noms)
				if #noms == 0 then
					w("  RadioWaveCommon[" .. sideName .. "] : VIDE")
				end
				for _, wave in ipairs(noms) do
					w("  RadioWaveCommon[" .. sideName .. "][" .. wave .. "] = " .. fmtRanges(sc[wave]))
				end
			else
				w("  RadioWaveCommon[" .. sideName .. "] : nil")
			end
		end
	else
		w("  RadioWaveCommon : nil")
	end

	----------------------------------------------------------------
	-- 3) Db_Frequency des types presents
	----------------------------------------------------------------
	w("")
	w("[3] Db_Frequency DES TYPES PRESENTS")
	local typesVus, typesListe = {}, {}
	for _, v in ipairs(vols) do
		if not typesVus[v.type] then
			typesVus[v.type] = true
			typesListe[#typesListe + 1] = v.type
		end
	end
	table.sort(typesListe)
	for _, t in ipairs(typesListe) do
		local role = {}
		for _, v in ipairs(vols) do
			if v.type == t then
				local r = v.side .. (v.client and "/client" or "/IA")
				local deja = false
				for _, x in ipairs(role) do if x == r then deja = true end end
				if not deja then role[#role + 1] = r end
			end
		end
		w("  " .. t .. "  [" .. table.concat(role, ", ") .. "]")
		w("         " .. resumeDb(t))
	end

	----------------------------------------------------------------
	-- types de clients par cote (reference pour le verdict)
	----------------------------------------------------------------
	local clientTypes = { blue = {}, red = {} }
	local clientGroups = { blue = {}, red = {} }
	for _, v in ipairs(vols) do
		if v.client and clientTypes[v.side] then
			clientTypes[v.side][v.type] = true
			clientGroups[v.side][#clientGroups[v.side] + 1] = v
		end
	end

	----------------------------------------------------------------
	-- 4) tous les vols
	----------------------------------------------------------------
	w("")
	w("[4] VOLS (cote | groupe | type | tache | frequence | bande | modulation | verdict)")

	local anomalies = {}

	for _, v in ipairs(vols) do
		local verdict = {}

		if not v.freq then
			verdict[#verdict + 1] = "pas de frequence"
		else
			--1) la frequence est-elle reglable par le propre type du vol ?
			if v.type and Db_Frequency and Db_Frequency[v.type] and FreqCapabilityNG1
				and not FreqCapabilityNG1(v.freq, v.type) then
				verdict[#verdict + 1] = "HORS plage de son propre type"
			end

			--2) pour un vol IA : est-elle reglable par TOUS les types de clients du meme cote ?
			if not v.client and clientTypes[v.side] then
				local ko = {}
				for ct in pairs(clientTypes[v.side]) do
					local r = radiosAcceptant(ct, v.freq)
					if r == nil then
						ko[#ko + 1] = ct .. "(sans Db_Frequency)"
					elseif #r == 0 then
						ko[#ko + 1] = ct
					end
				end
				table.sort(ko)
				if #ko > 0 then
					local msg = "NON reglable par client : " .. table.concat(ko, ", ")
					verdict[#verdict + 1] = msg
					anomalies[#anomalies + 1] = v.side .. " | " .. v.name .. " | " .. v.type .. " | " .. v.task
						.. " | " .. fmtF(v.freq) .. " (" .. bandeDe(v.freq) .. ") -> " .. msg
				end
			end

			--3) pour un groupe client : sa propre frequence de package est-elle posee dans ses radios ?
			if v.client and not frequencePoseeChezClient(v.g, v.freq) then
				verdict[#verdict + 1] = "frequence de package ABSENTE des canaux du client"
			end
		end

		w(string.format("  %-5s | %-42s | %-14s | %-12s | %9s | %-5s | mod %s | %s",
			v.side, v.name, v.type, v.task, fmtF(v.freq), bandeDe(v.freq), tostring(v.mod),
			#verdict > 0 and table.concat(verdict, " ; ") or "ok"))
	end

	----------------------------------------------------------------
	-- 5) resume
	----------------------------------------------------------------
	w("")
	w("[5] RESUME")
	w("  vols audites : " .. #vols)
	for _, sideName in ipairs({ "blue", "red" }) do
		local noms = {}
		for ct in pairs(clientTypes[sideName]) do noms[#noms + 1] = ct end
		table.sort(noms)
		if #noms > 0 then
			w("  clients " .. sideName .. " : " .. #clientGroups[sideName] .. " groupe(s), types " .. table.concat(noms, ", "))
		end
	end
	w("  ANOMALIES (frequence IA que des clients ne peuvent pas regler) : " .. #anomalies)
	for _, a in ipairs(anomalies) do
		w("    - " .. a)
	end
	w("")

	return #anomalies
end

--=============================  point d'entree  =============================

function DCE_RadioAudit()
	if not RADIO_AUDIT then return end

	RadioAuditPasse = (RadioAuditPasse or 0) + 1

	--"w" a la 1ere passe du process, "a" ensuite : toutes les passes restent lisibles
	local f = io.open(LOG_FILE, RadioAuditPasse == 1 and "w" or "a")
	if not f then
		if AddLog then AddLog("RadioAudit : impossible d'ouvrir " .. LOG_FILE) end
		return
	end

	local ok, res = pcall(EcrireAudit, f)
	if not ok then
		f:write("\n!! RadioAudit en erreur : " .. tostring(res) .. "\n")
	end
	f:close()

	--une ligne dans la BugList si le probleme est present
	if ok and type(res) == "number" and res > 0 and AddLog then
		AddLog("RadioAudit : " .. res .. " vol(s) IA avec une frequence que des clients ne peuvent pas regler (voir " .. LOG_FILE .. ")")
	end
end

DCE_RadioAudit()
