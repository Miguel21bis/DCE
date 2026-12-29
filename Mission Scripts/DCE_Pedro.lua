-- initie par MAIN_NextMission
-- auteur : Miguel21
-- Garde l'helicoptere de plane guard proche du CV, malgre les changements de cap
-- Keeps the plane guard helicopter close to the CV, in spite of course changes.
-------------------------------------------------------------------------------------------------------
-- Le plane guard est reconnu a campL.groupInfo["<nom du groupe>"].planeGuard = "<nom de l'unite porte-avions>".
-- Son nom est cosmetique : on ne le decoupe jamais. A la relance : "<nom d'origine> R2", "R3"...
-------------------------------------------------------------------------------------------------------

-- [nom du groupe] = { cv, baseName, rotation, countryId, model, relaunched }
PlaneGuardByGroup = {}

local function loadPlaneGuards()
	local groupInfo = campL.groupInfo
	if not groupInfo then
		env.info("DCE_PlaneGuard ERROR campL.groupInfo absent, aucun plane guard")
		return
	end

	-- env.mission ne sert qu'au modele (type, emports, livree) et au pays
	for _, coal in pairs(env.mission.coalition) do
		for _, countryTab in pairs(coal.country or {}) do
			local heli = countryTab.helicopter
			if heli and heli.group then
				for _, group in pairs(heli.group) do
					local entry = groupInfo[group.name]
					local cvName = entry and entry.planeGuard
					local unit1 = group.units and group.units[1]

					if cvName ~= nil then
						if type(cvName) == "string" and type(group.name) == "string" and unit1 then
							PlaneGuardByGroup[group.name] = {
								cv = cvName,
								baseName = group.name,
								rotation = 1,
								countryId = countryTab.id,
								model = {
									type = unit1.type,
									payload = unit1.payload,
									livery_id = unit1.livery_id,
								},
							}
						else
							env.info("DCE_PlaneGuard ERROR campL.groupInfo.planeGuard inexploitable, groupe " .. tostring(group.name))
						end
					end
				end
			end
		end
	end
end

local okLoad, errLoad = pcall(loadPlaneGuards)
if not okLoad then env.info("DCE_PlaneGuard ERROR lecture env.mission : " .. tostring(errLoad)) end


-- helico de plane guard vivant de ce CV (celui en vol en priorite) : retourne nom du groupe, unite
function GetPlaneGuardUnit(cvName)
	local foundName, foundUnit

	for groupName, info in pairs(PlaneGuardByGroup) do
		if info.cv == cvName then
			local group = Group.getByName(groupName)
			local unit = group and group:getUnit(1)
			if unit and unit:isExist() then
				if unit:inAir() then
					return groupName, unit
				end
				foundName, foundUnit = groupName, unit
			end
		end
	end

	return foundName, foundUnit
end


local function followTask(gCVId, nbWaypointCV)
	return {
		["id"] = "ComboTask",
		["params"] = {
			["tasks"] = {
				[1] = {
					["enabled"] = true,
					["auto"] = false,
					["id"] = "Follow",
					["number"] = 1,
					["params"] = {
						["lastWptIndexFlagChangedManually"] = true,
						["groupId"] = tonumber(gCVId),
						["lastWptIndex"] = tonumber(nbWaypointCV),
						["lastWptIndexFlag"] = true,
						["pos"] = { ["x"] = -50, ["y"] = 0, ["z"] = -100 },
					},
				},
			},
		},
	}
end


local function injectRoute(arg)
	local pt_start = arg[1]
	local pt_dest = arg[2]

	local current_time = timer.getTime() + 1
	local speed = 13.9		-- v = m/s

	local distance01 = math.sqrt(math.pow(pt_start.x - pt_dest.x, 2) + math.pow(pt_start.y - pt_dest.y, 2))

	local uCVUnit = Unit.getByName(pt_start.cvName)
	local group = Group.getByName(pt_start.groupName)
	if not uCVUnit or not uCVUnit:isExist() or not group then return end

	local gCVId = uCVUnit:getGroup():getID()

	local nbWaypointCV
	for _, coal in pairs(env.mission.coalition) do
		for _, countryTab in ipairs(coal.country) do
			if countryTab.ship then
				for _, shipGroup in ipairs(countryTab.ship.group) do
					if pt_start.cvName == shipGroup.units[1].name then
						nbWaypointCV = #shipGroup.route.points
					end
				end
			end
		end
	end

	local route = {
		[1] = {
			["alt"] = 25,
			["action"] = "From Parking Area Hot",
			["type"] = "TakeOffParkingHot",
			["alt_type"] = "BARO",
			["speed"] = speed,
			["task"] = followTask(gCVId, nbWaypointCV),
			["ETA"] = current_time,
			["ETA_locked"] = true,
			["x"] = pt_start.x,
			["y"] = pt_start.y,
			["name"] = "",
			["formation_template"] = "",
			["speed_locked"] = true,
		},
		[2] = {
			["alt"] = 25,
			["action"] = "Turning Point",
			["type"] = "Turning Point",
			["alt_type"] = "BARO",
			["speed"] = speed,
			["task"] = followTask(gCVId, nbWaypointCV),
			["ETA"] = (distance01 / speed) + current_time,
			["ETA_locked"] = false,
			["x"] = pt_dest.x,
			["y"] = pt_dest.y,
			["name"] = "",
			["formation_template"] = "",
			["speed_locked"] = true,
		},
	}

	local mission = { id = 'Mission', params = { route = { points = route } } }

	if campL.debug then
		local cleanName = pt_start.groupName:gsub('[%p%c%s]', '_')
		local logFile = io.open(PathDCE .. "Debug\\" .. cleanName .. "_injectRoutePlaneGuard.lua", "w")
		if logFile then
			logFile:write("injectPlaneGuard = " .. TableSerialization(mission, 0))
			logFile:close()
		else
			env.info("DCE_PlaneGuard ERROR ouverture du fichier debug (route)")
		end
	end

	Controller.setTask(group:getController(), mission)
end


local function createPlaneGuard(info)
	local cvName = info.cv
	local unitCV = Unit.getByName(cvName)
	if not unitCV or not unitCV:isExist() then return end		-- CV coule : plus de relance

	local rotation = info.rotation + 1
	local groupName = info.baseName .. " R" .. tostring(rotation)

	--TODO ajouter ici une condition de distance pour n'annoncer le spawn qu'aux joueurs proches du CV
	trigger.action.outText("Plane guard helicopter launching from " .. cvName, 30)

	local pointCV = unitCV:getPoint()
	local pt_start = {
		x = pointCV.x,
		y = pointCV.z,
		groupName = groupName,
		cvName = cvName,
	}

	local current_time = timer.getTime() + 1

	local position = unitCV:getPosition()
	local headingCV = math.atan2(position.x.z, position.x.x)
	if headingCV < 0 then
		headingCV = headingCV + 2 * math.pi
	end

	local pt_dest = GetOffsetPoint(pt_start, headingCV, 300)

	local groupData = {
		["visible"] = false,
		["taskSelected"] = true,
		["route"] = { [1] = {} },
		["tasks"] = {},
		["hidden"] = false,
		["units"] = {
			[1] = {
				["type"] = info.model.type,
				["skill"] = "High",
				["x"] = pt_start.x,
				["y"] = pt_start.y,
				["name"] = groupName .. "-1",
				["heading"] = 0,
				["alt"] = 60,
				["alt_type"] = "BARO",
				["livery_id"] = info.model.livery_id,
				["speed"] = 20,
				["psi"] = 0,
				["payload"] = info.model.payload,
				["onboard_num"] = tostring(math.random(700, 710)),
			},
		},
		["x"] = pt_start.x + 150,
		["y"] = pt_start.y + 150,
		["name"] = groupName,
		["start_time"] = current_time,
		["task"] = "Transport",
		["communication"] = true,
		["frequency"] = 243,
	}

	if campL.debug then
		local cleanName = groupName:gsub('[%p%c%s]', '_')
		local logFile = io.open(PathDCE .. "Debug\\" .. cleanName .. "_createPlaneGuard_" .. current_time .. ".lua", "w")
		if logFile then
			logFile:write("Mission = " .. TableSerialization(groupData, 0))
			logFile:close()
		else
			env.info("DCE_PlaneGuard ERROR ouverture du fichier debug (groupe)")
		end
	end

	-- nom nouveau : on recopie l'entree d'origine (tache, pack, planeGuard)
	campL.groupInfo[groupName] = campL.groupInfo[info.baseName]

	coalition.addGroup(info.countryId, Group.Category.HELICOPTER, groupData)

	-- le nouveau groupe est a son tour un plane guard, donc relancable
	PlaneGuardByGroup[groupName] = {
		cv = cvName,
		baseName = info.baseName,
		rotation = rotation,
		countryId = info.countryId,
		model = info.model,
	}

	timer.scheduleFunction(function()
		local ok, err = pcall(injectRoute, { pt_start, pt_dest })
		if not ok then env.info("DCE_PlaneGuard ERROR route " .. groupName .. " : " .. tostring(err)) end
	end, nil, timer.getTime() + 1)
end


function NeedPedro(info)
	timer.scheduleFunction(function()
		local ok, err = pcall(createPlaneGuard, info)
		if not ok then env.info("DCE_PlaneGuard ERROR relance " .. tostring(info.baseName) .. " : " .. tostring(err)) end
	end, nil, timer.getTime() + 30)
end


-- appelee a l'appontage (EventsTracker) : relance si le groupe pose est un plane guard
function RelaunchPlaneGuard(unit)
	local group = unit and unit:getGroup()
	local info = group and PlaneGuardByGroup[group:getName()]
	if not info or info.relaunched then return end		-- S_EVENT_LAND peut etre emis 2 fois

	info.relaunched = true
	NeedPedro(info)
end

-- ===== TEST TEMPORAIRE (debut) : a supprimer apres le test =====
local function testPlaneGuard(relaunch)
	local nb = 0
	for groupName, info in pairs(PlaneGuardByGroup) do
		nb = nb + 1
		local group = Group.getByName(groupName)
		local unit = group and group:getUnit(1)
		if unit and unit:isExist() then
			env.info("DCE_TEST " .. groupName .. " | CV " .. info.cv .. " | present, en vol : " .. tostring(unit:inAir()))
			if relaunch then RelaunchPlaneGuard(unit) end
		else
			env.info("DCE_TEST " .. groupName .. " | CV " .. info.cv .. " | groupe absent en jeu")
		end
	end
	if nb == 0 then env.info("DCE_TEST aucun plane guard reconnu (campL.groupInfo.planeGuard)") end
end

-- relance forcee a 120 s, puis controle a 200 s (le " R2" doit etre present)
timer.scheduleFunction(function()
	local ok, err = pcall(testPlaneGuard, true)
	if not ok then env.info("DCE_TEST ERROR " .. tostring(err)) end
end, nil, timer.getTime() + 120)

timer.scheduleFunction(function()
	env.info("DCE_TEST controle apres relance")
	local ok, err = pcall(testPlaneGuard, false)
	if not ok then env.info("DCE_TEST ERROR " .. tostring(err)) end
end, nil, timer.getTime() + 200)
-- ===== TEST TEMPORAIRE (fin) =====
