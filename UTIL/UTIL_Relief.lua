--=======================================================================================
-- UTIL_Relief.lua  (charge par MAIN_NextMission.lua, avant ATO_FlightPlan.lua)
-- Grille de relief du theatre : fichier commun DATA\DCE_ReliefData_<theatre>.lua, fabrique par DCE_ScanRelief.lua
-- (ne pas modifier le fichier a la main). Lu ici (generation) et par DCE_Altitude.lua (en jeu).
--   LoadRelief(theatre)                      charge le fichier une fois ; rend true si la grille est disponible
--   ReliefAround(theatre, x, y, r, useMin)   relief MAX (ou MIN si useMin) des cellules couvertes par le rayon r autour de (x, y)
--                                            nil = hors grille, cellule "ff", ou theatre sans fichier : ne jamais deviner
-- Coordonnees .miz : x = nord, y = est.
--=======================================================================================

ReliefDataFolder = "../../../ScriptsMod." .. tostring(VersionPackageICM) .. "/DATA/"

local reliefDecoded = {}		-- lignes deja decodees : reliefDecoded["<cle>_max"][i][k]
local reliefMissingLogged = {}

-- cle reelle du theatre dans DCE_ReliefData (le fichier ecrit "Caucasus", camp.theatre peut etre en minuscules)
local function ReliefKey(theatre)
	if not DCE_ReliefData or not theatre then return nil end
	if DCE_ReliefData[theatre] then return theatre end
	local low = string.lower(tostring(theatre))
	for key in pairs(DCE_ReliefData) do
		if string.lower(tostring(key)) == low then return key end
	end
	return nil
end

function LoadRelief(theatre)
	if ReliefKey(theatre) then return true end
	if not theatre then return false end

	-- le nom du fichier garde la casse ecrite par le scanner ; Windows ne fait pas la difference
	local path = ReliefDataFolder .. "DCE_ReliefData_" .. tostring(theatre) .. ".lua"
	local f = loadfile(path)
	if not f then
		if not reliefMissingLogged[theatre] then
			reliefMissingLogged[theatre] = true
			AddLog("UTIL_Relief : relief absent pour " .. tostring(theatre) .. " (" .. path .. "), replis habituels, aucune altitude inventee")
		end
		return false
	end

	local ok, err = pcall(f)
	if not ok then
		AddLog("UTIL_Relief : erreur de lecture de " .. path .. " : " .. tostring(err))
		return false
	end

	return ReliefKey(theatre) ~= nil
end

function ReliefAround(theatre, x, y, r, useMin)
	local key = ReliefKey(theatre)
	local d = key and DCE_ReliefData[key]
	local src = d and (useMin and d.rowsMin or d.rows)
	if not src or not x or not y then return nil end

	local cacheKey = key .. (useMin and "_min" or "_max")
	reliefDecoded[cacheKey] = reliefDecoded[cacheKey] or {}
	local cache = reliefDecoded[cacheKey]

	local i0 = math.floor((x - r - d.x0) / d.cell)
	local i1 = math.floor((x + r - d.x0) / d.cell)
	local j0 = math.floor((y - r - d.z0) / d.cell)
	local j1 = math.floor((y + r - d.z0) / d.cell)

	local best = nil
	for i = i0, i1 do
		if i < 0 or i >= d.nx then return nil end
		local row = cache[i]
		if not row then
			row = {}
			local s = src[i]
			for k = 0, d.nz - 1 do
				row[k] = tonumber(string.sub(s, 2 * k + 1, 2 * k + 2), 16)
			end
			cache[i] = row
		end
		for j = j0, j1 do
			local v = (j >= 0 and j < d.nz) and row[j] or 255
			if v == 255 then return nil end
			local h = v * d.q
			if not best or (useMin and h < best) or (not useMin and h > best) then best = h end
		end
	end
	return best
end