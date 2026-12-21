-- DC_FixTacan.lua
-- Doublons de TACAN (numero + lettre X/Y). Seules les balises de FARP (ActivateBeacon dans la mission) sont corrigees.
-- Regles :
--  * navires : seule l'unite numero 1 du groupe (celle de l'unitId de la balise) porte TACAN et ICLS ; les autres ne comptent pas
--  * FARP : la balise ActivateBeacon (TACAN, avec un "channel" : un homing n'en a pas) est sur l'heliport ou sur un vehicule
--    dont le nom commence par la racine du nom du FARP ("FARP-London-TACAN" -> "FARP London"). Jamais de rattachement par distance.
--  * ALIAS : une base de db_airbases peut avoir un aliasName (ex. Kiruna = "Udorn" dans une campagne Vietnam jouee sur Kola).
--    La balise de la mission porte le nom alias ("Udorn-TACAN") : la racine de l'alias renvoie donc vers la cle db_airbases
--    (sinon on aurait deux proprietaires pour la meme base, et de faux doublons)
--  * entrees db_airbases "inactive" : ignorees pour les doublons
--  * doublon sur un FARP avec balise dans la mission : on change channel + frequency (mission + oob_ground) et db_airbases[].TACAN
--  * FARP de la mission sans aucune balise TACAN mais avec un TACAN dans db_airbases : ce TACAN est supprime de db_airbases (fausse annonce)
--    (BugList seulement si ce TACAN n'est pas partage avec une autre base : FARP collee a un aerodrome = meme balise, normal)
--  * doublon non modifiable : BugList seulement s'il y a une vraie balise dans la mission ; une entree db_airbases seule reste en debug
-- Appel : Include("DC_FixTacan.lua") juste apres Include("DC_UpdateOOBGround.lua")

local tacanMaxChannel = 126

local function tacanLog(msg, isProblem)
	if isProblem and AddLog then
		AddLog("DcFixTacan : "..msg)
	end
	if isProblem or (Debug and Debug.debug) then
		print("DcFixTacan : "..msg)
	end
end

-- frequence en Hz d'un canal TACAN (meme regle que ATO_FP_60_Loop : Y = 1087 MHz + canal ; X = 961 MHz + canal)
local function tacanFrequency(channel, letter)
	local mhz
	if letter == "Y" then
		if channel < 64 then mhz = 1088 + channel - 1 else mhz = 1025 + channel - 64 end
	else
		if channel < 64 then mhz = 962 + channel - 1 else mhz = 1151 + channel - 64 end
	end
	return mhz * 1000000
end

-- "107X-116.00" -> 107, "X"
local function tacanParse(str)
	if type(str) ~= "string" then return nil end
	local n, l = string.match(str, "^%s*(%d+)%s*([XYxy])")
	if not n then return nil end
	return tonumber(n), string.upper(l)
end

-- remplace le debut "NNX" d'une chaine TACAN en gardant le suffixe ("-116.00", " / CVN")
local function tacanReplace(str, num, letter)
	local s, c = string.gsub(str, "^%s*%d+%s*[XYxy]", num..letter, 1)
	if c > 0 then return s end
	return num..letter
end

local function tacanIsFarpUnit(unit)
	if type(unit) ~= "table" then return false end
	return unit.category == "Heliports" or (type(unit.type) == "string" and string.find(unit.type, "FARP", 1, true) ~= nil)
end

-- racine d'un nom : minuscules, tirets/underscores en espaces, sans les mots farp / tacan / beacon / tcn
-- "FARP-London-TACAN" -> "london" ; "Da-Nang-TACAN" -> "da nang" ; "Outpost-Dallas-FARP" -> "outpost dallas"
local function tacanRoot(name)
	if type(name) ~= "string" then return "" end
	local words = {}
	for w in string.gmatch(string.lower((string.gsub(name, "[%-_]", " "))), "%S+") do
		if w ~= "farp" and w ~= "tacan" and w ~= "beacon" and w ~= "tcn" then table.insert(words, w) end
	end
	return table.concat(words, " ")
end

-- taches ActivateBeacon TACAN (sol) d'un groupe
local function tacanBeaconsOfGroup(group)
	local found = {}
	local points = group.route and group.route.points
	if type(points) ~= "table" then return found end
	for _, pt in ipairs(points) do
		local tasks = pt.task and pt.task.params and pt.task.params.tasks
		if type(tasks) == "table" then
			for _, t in ipairs(tasks) do
				local a = t.params and t.params.action
				if a and a.id == "ActivateBeacon" and type(a.params) == "table"
					and tonumber(a.params.channel) and not a.params.AA then
					table.insert(found, a.params)
				end
			end
		end
	end
	return found
end

-- unite du groupe qui porte la balise (unitId de la balise, sinon unite 1)
local function tacanCarrierUnit(group, beaconParams)
	for _, u in ipairs(group.units or {}) do
		if beaconParams.unitId and u.unitId == beaconParams.unitId then return u end
	end
	return (group.units or {})[1]
end

-- groupes de meme nom dans oob_ground : on y recopie la correction (sinon elle reviendrait a la mission suivante)
local function tacanFindOobBeacons(sideName, groupName)
	local res = {}
	if not (oob_ground and oob_ground[sideName]) then return res end
	for _, country in pairs(oob_ground[sideName]) do
		if type(country) == "table" then
			for _, cat in pairs(country) do
				if type(cat) == "table" and cat.group then
					for _, g in ipairs(cat.group) do
						if g.name == groupName then
							for _, p in ipairs(tacanBeaconsOfGroup(g)) do table.insert(res, p) end
						end
					end
				end
			end
		end
	end
	return res
end

function FixDuplicateTacan()
	if not (mission and mission.coalition) then return end

	-- 1) racines de noms : FARP de la mission (cle = nom du groupe heliport = cle db_airbases), cles de db_airbases et alias
	local farpKeys = {}		-- nom du groupe heliport -> true
	local roots = {}		-- racine -> cle (le FARP de la mission l'emporte sur db_airbases)
	for _, side in pairs(mission.coalition) do
		for _, country in pairs(side.country or {}) do
			for catName, cat in pairs(country) do
				if type(cat) == "table" and cat.group and catName ~= "plane" and catName ~= "helicopter" then
					for _, group in ipairs(cat.group) do
						for _, u in ipairs(group.units or {}) do
							if tacanIsFarpUnit(u) then
								farpKeys[group.name] = true
								local r = tacanRoot(group.name)
								if r ~= "" then roots[r] = group.name end
								break
							end
						end
					end
				end
			end
		end
	end
	if db_airbases then
		for key in pairs(db_airbases) do
			local r = tacanRoot(key)
			if r ~= "" and not roots[r] then roots[r] = key end
		end
		-- alias : "Udorn-TACAN" (nom de la mission) -> cle db_airbases "Kiruna"
		for key, base in pairs(db_airbases) do
			if type(base) == "table" and type(base.aliasName) == "string" then
				local r = tacanRoot(base.aliasName)
				if r ~= "" and not roots[r] then roots[r] = key end
			end
		end
	end

	-- cle (FARP ou aerodrome) dont la racine est le debut du nom de la balise ; la racine la plus longue gagne
	local function ownerByName(...)
		local best, bestLen
		for _, nm in ipairs({...}) do
			local r = tacanRoot(nm)
			if r ~= "" then
				for root, key in pairs(roots) do
					if (r == root or string.sub(r, 1, #root + 1) == root.." ") and (not bestLen or #root > bestLen) then
						best, bestLen = key, #root
					end
				end
			end
		end
		return best
	end

	-- 2) inventaire : un element par proprietaire (FARP / unite 1 du navire / autre)
	local items = {}		-- nom -> {name, farp, num, letter, params = {...}, groups = {{side, name}}, inDb}
	local order = {}
	local skip = {}			-- navires : unites 2..n d'un groupe, ne portent ni TACAN ni ICLS

	for sideName, side in pairs(mission.coalition) do
		for _, country in pairs(side.country or {}) do
			for catName, cat in pairs(country) do
				if type(cat) == "table" and cat.group and catName ~= "plane" and catName ~= "helicopter" then
					for _, group in ipairs(cat.group) do
						local beacons = tacanBeaconsOfGroup(group)
						for _, p in ipairs(beacons) do
							local owner, isFarp
							local carrier = tacanCarrierUnit(group, p)

							if catName == "ship" then
								owner = carrier and carrier.name or group.name
								for _, u in ipairs(group.units or {}) do
									if u ~= carrier and u.name then skip[u.name] = true end
								end
							else
								for _, u in ipairs(group.units or {}) do
									if tacanIsFarpUnit(u) then owner = group.name; break end
								end
								if not owner then
									owner = ownerByName(carrier and carrier.name, group.name)
									if owner and farpKeys[owner] then
										tacanLog("balise de |"..tostring(carrier and carrier.name).."| rattachee au FARP |"..owner.."| (racine du nom)", false)
									end
								end
								isFarp = owner ~= nil and farpKeys[owner] or false
								if not owner then owner = carrier and carrier.name or group.name end
							end

							local it = items[owner]
							if not it then
								it = {name = owner, farp = isFarp and true or false, params = {}, groups = {}}
								items[owner] = it
								table.insert(order, owner)
							end
							if isFarp then it.farp = true end
							table.insert(it.params, p)
							table.insert(it.groups, {side = sideName, name = group.name})
							it.num = it.num or tonumber(p.channel)
							it.letter = it.letter or string.upper(tostring(p.modeChannel or "X"))
						end
					end
				end
			end
		end
	end

	local nRemoved = 0

	-- TACAN identique porte par une autre base de db_airbases (FARP collee a un aerodrome : meme balise, normal)
	local function tacanSharedInDb(name, n, l)
		for key, b in pairs(db_airbases) do
			if key ~= name and type(b) == "table" and not b.inactive then
				local n2, l2 = tacanParse(b.TACAN)
				if n2 == n and l2 == l then return key end
			end
		end
		return nil
	end

	-- 3) db_airbases : valeurs presentes sans balise dans la mission (comptent dans les doublons, mais non modifiables)
	if db_airbases then
		for name, base in pairs(db_airbases) do
			if not skip[name] then
				local n, l = tacanParse(type(base) == "table" and base.TACAN)
				if n and farpKeys[name] and not items[name] then
					--FARP present dans la mission, sans aucune balise TACAN : l'annonce de db_airbases est fausse (briefing, canaux tankers)
					local shared = tacanSharedInDb(name, n, l)
					if shared then
						tacanLog("FARP |"..name.."| db_airbases.TACAN "..tostring(base.TACAN).." supprime : aucune balise dans la mission (meme TACAN que |"..shared.."|, normal)", false)
					else
						tacanLog("FARP |"..name.."| db_airbases.TACAN "..tostring(base.TACAN).." supprime : aucune balise TACAN dans la mission", true)
					end
					base.TACAN = nil
					base.tacan = nil
					nRemoved = nRemoved + 1
				elseif n and not base.inactive then
					local it = items[name]
					if not it then
						it = {name = name, farp = false, params = {}, groups = {}}
						items[name] = it
						table.insert(order, name)
					end
					if not it.num then it.num, it.letter = n, l end
					it.inDb = true
				end
			end
		end
	end

	-- 4) priorite : non modifiables d'abord, puis FARP avec balise, puis nom (deterministe)
	local function canFix(it) return it.farp and #it.params > 0 end
	local function rank(it)
		if canFix(it) then return 2 end			--FARP modifiable : cede sa place
		if #it.params > 0 then return 0 end		--aerodrome, navire... avec balise dans la mission
		return 1								--entree db_airbases seule
	end
	table.sort(order, function(a, b)
		local ra, rb = rank(items[a]), rank(items[b])
		if ra ~= rb then return ra < rb end
		return a < b
	end)

	local used = {}			-- "39X" -> nom
	local usedNum = {}		-- 39 -> true (toutes lettres : evite aussi les canaux choisis au hasard pour les tankers, en nombre seul)
	local nFixed, nImpossible = 0, 0

	for _, name in ipairs(order) do
		local it = items[name]
		if it.num then usedNum[it.num] = true end
	end

	local function freeChannel(letter)
		for ch = 64, tacanMaxChannel do				--d'abord 64-126 : les tankers tirent entre 1 et 63
			if not usedNum[ch] then return ch end
		end
		for ch = 1, 63 do
			if not usedNum[ch] then return ch end
		end
		for ch = 1, tacanMaxChannel do				--en dernier recours : meme numero mais autre lettre
			if not used[ch..letter] then return ch end
		end
		return nil
	end

	for _, name in ipairs(order) do
		local it = items[name]
		local key = it.num and (it.num..it.letter)
		if key then
			if not used[key] then
				used[key] = name
			elseif canFix(it) then
				local firstOwner = used[key]
				local newNum = freeChannel(it.letter)
				if newNum and used[newNum..it.letter] then newNum = nil end
				if newNum then
					local oldNum = it.num
					local newFreq = tacanFrequency(newNum, it.letter)
					for _, p in ipairs(it.params) do
						p.channel = newNum
						p.frequency = newFreq
					end
					for _, g in ipairs(it.groups) do
						for _, p in ipairs(tacanFindOobBeacons(g.side, g.name)) do
							p.channel = newNum
							p.frequency = newFreq
						end
					end
					local base = db_airbases and db_airbases[name]
					if type(base) == "table" and base.TACAN then
						base.TACAN = tacanReplace(base.TACAN, newNum, it.letter)
					end
					used[newNum..it.letter] = name
					usedNum[newNum] = true
					it.num = newNum
					nFixed = nFixed + 1
					tacanLog("FARP |"..name.."| TACAN en doublon avec |"..firstOwner.."| : "..oldNum..it.letter.." -> "..newNum..it.letter.." (frequency "..newFreq..")", true)
				else
					nImpossible = nImpossible + 1
					tacanLog("FARP |"..name.."| TACAN "..key.." en doublon avec |"..used[key].."| : aucun canal libre, NON CORRIGE", true)
				end
			else
				nImpossible = nImpossible + 1
				if #it.params > 0 then
					tacanLog("|"..name.."| (hors FARP, non modifiable) TACAN "..key.." en doublon avec |"..used[key].."|, NON CORRIGE", true)
				else
					--entree db_airbases seule : aucune balise reelle dans la mission, rien d'emis -> debug seulement
					tacanLog("|"..name.."| (entree db_airbases sans balise dans la mission) TACAN "..key.." en doublon avec |"..used[key].."|", false)
				end
			end
		end
	end

	-- 5) db_airbases aligne sur la mission pour les FARP avec balise dont les deux valeurs divergent
	for _, name in ipairs(order) do
		local it = items[name]
		local base = db_airbases and db_airbases[name]
		if canFix(it) and it.num and type(base) == "table" and base.TACAN then
			local n, l = tacanParse(base.TACAN)
			if n ~= it.num or l ~= it.letter then
				tacanLog("FARP |"..name.."| db_airbases.TACAN "..tostring(base.TACAN).." aligne sur la mission : "..it.num..it.letter, true)
				base.TACAN = tacanReplace(base.TACAN, it.num, it.letter)
			end
		end
	end

	-- 6) non FARP : la balise de la mission est celle qui emet vraiment ; on signale sans modifier si db_airbases dit autre chose
	for _, name in ipairs(order) do
		local it = items[name]
		local base = db_airbases and db_airbases[name]
		if not it.farp and #it.params > 0 and type(base) == "table" and base.TACAN and it.num then
			local n, l = tacanParse(base.TACAN)
			if n and (n ~= it.num or l ~= it.letter) then
				local alias = (type(base.aliasName) == "string") and (" (alias "..base.aliasName..")") or ""
				tacanLog("|"..name.."|"..alias.." balise mission "..it.num..it.letter.." mais db_airbases.TACAN "..tostring(base.TACAN).." (non modifie)", true)
			end
		end
	end

	tacanLog("controle termine : "..nFixed.." corrige(s), "..nImpossible.." impossible(s), "..nRemoved.." TACAN fantome(s) supprime(s)", false)
end

FixDuplicateTacan()
