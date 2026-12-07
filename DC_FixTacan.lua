-- DC_FixTacan.lua
-- Doublons de TACAN (numero + lettre X/Y) : on corrige les FARP, jamais les aerodromes ni les navires.
-- Corrige la mission (ActivateBeacon), oob_ground (pour que la correction survive aux missions suivantes)
-- et db_airbases[].TACAN. Impossible a corriger = AddLog + print en debug.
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

-- frequence en Hz d'un canal TACAN (formule MOOSE)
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

local function tacanIsFarpUnit(unit)
	if type(unit) ~= "table" then return false end
	return unit.category == "Heliports" or (type(unit.type) == "string" and string.find(unit.type, "FARP", 1, true) ~= nil)
end

-- retrouve les taches ActivateBeacon TACAN d'un groupe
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

-- cherche le groupe de meme nom dans oob_ground pour y recopier la correction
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

	-- 1) inventaire : un element par proprietaire (nom du FARP / navire / aerodrome)
	local items = {}			-- nom -> {name, farp, num, letter, params = {...}, side, group}
	local order = {}

	for sideName, side in pairs(mission.coalition) do
		for _, country in pairs(side.country or {}) do
			for catName, cat in pairs(country) do
				if type(cat) == "table" and cat.group and catName ~= "plane" and catName ~= "helicopter" then
					for _, group in ipairs(cat.group) do
						local beacons = tacanBeaconsOfGroup(group)
						if #beacons > 0 then
							local isFarp = false
							local owner = group.name
							for i, u in ipairs(group.units or {}) do
								if i == 1 and u.name then owner = u.name end		--FARP, navire ou aerodrome : meme nom que dans db_airbases
								if tacanIsFarpUnit(u) then isFarp = true; owner = u.name or owner; break end
							end
							local it = items[owner]
							if not it then
								it = {name = owner, farp = isFarp, params = {}, side = sideName, group = group.name}
								items[owner] = it
								table.insert(order, owner)
							end
							for _, p in ipairs(beacons) do
								table.insert(it.params, p)
								it.num = it.num or tonumber(p.channel)
								it.letter = it.letter or string.upper(tostring(p.modeChannel or "X"))
							end
						end
					end
				end
			end
		end
	end

	-- entrees de db_airbases (FARP sans balise dans la mission comprises)
	if db_airbases then
		for name, base in pairs(db_airbases) do
			local n, l = tacanParse(type(base) == "table" and base.TACAN)
			if n then
				local it = items[name]
				if not it then
					local isFarp = (base.category == "Heliports") or (string.find(string.upper(name), "FARP", 1, true) ~= nil)
					it = {name = name, farp = isFarp, params = {}}
					items[name] = it
					table.insert(order, name)
				end
				if not it.num then it.num, it.letter = n, l end
				it.inDb = true
			end
		end
	end

	-- 2) ordre de priorite : non-FARP d'abord, puis FARP, puis nom (deterministe)
	table.sort(order, function(a, b)
		local fa, fb = items[a].farp and 1 or 0, items[b].farp and 1 or 0
		if fa ~= fb then return fa < fb end
		return a < b
	end)

	local used = {}
	local nFixed, nImpossible = 0, 0

	local function freeChannel(letter)
		for ch = 1, tacanMaxChannel do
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
			elseif it.farp then
				local firstOwner = used[key]
				local newNum = freeChannel(it.letter)
				if newNum then
					local oldNum = it.num
					for _, p in ipairs(it.params) do
						p.channel = newNum
						p.frequency = tacanFrequency(newNum, it.letter)
					end
					for _, p in ipairs(tacanFindOobBeacons(it.side, it.group)) do
						p.channel = newNum
						p.frequency = tacanFrequency(newNum, it.letter)
					end
					local base = db_airbases and db_airbases[name]
					if type(base) == "table" and base.TACAN then
						local s, c = string.gsub(base.TACAN, "^%s*%d+%s*[XYxy]", newNum..it.letter, 1)
						base.TACAN = (c > 0) and s or (newNum..it.letter)
					end
					used[newNum..it.letter] = name
					it.num = newNum
					nFixed = nFixed + 1
					tacanLog("FARP |"..name.."| TACAN en doublon avec |"..firstOwner.."| : "..oldNum..it.letter.." -> "..newNum..it.letter, true)
				else
					nImpossible = nImpossible + 1
					tacanLog("FARP |"..name.."| TACAN "..key.." en doublon avec |"..used[key].."| : aucun canal "..it.letter.." libre, NON CORRIGE", true)
				end
			else
				nImpossible = nImpossible + 1
				tacanLog("|"..name.."| (hors FARP, non modifiable) TACAN "..key.." en doublon avec |"..used[key].."|, NON CORRIGE", true)
			end
		end
	end

	-- 3) synchro db_airbases <- mission pour les FARP dont les deux valeurs divergent
	for _, name in ipairs(order) do
		local it = items[name]
		local base = db_airbases and db_airbases[name]
		if it.farp and it.num and type(base) == "table" and base.TACAN then
			local n, l = tacanParse(base.TACAN)
			if n ~= it.num or l ~= it.letter then
				tacanLog("FARP |"..name.."| db_airbases.TACAN "..tostring(base.TACAN).." aligne sur la mission : "..it.num..it.letter, true)
				local s, c = string.gsub(base.TACAN, "^%s*%d+%s*[XYxy]", it.num..it.letter, 1)
				base.TACAN = (c > 0) and s or (it.num..it.letter)
			end
		end
	end

	tacanLog("controle termine : "..nFixed.." corrige(s), "..nImpossible.." impossible(s)", false)
end

FixDuplicateTacan()
