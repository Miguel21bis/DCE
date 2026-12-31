-- DCE_Attack.lua
-- Taches d'attaque Custom*, flare, designation laser.
-- Extrait de DCE_CustomTasksScript.lua (code deplace tel quel).
-------------------------------------------------------------------------------------------------------

local attackCounter	= {}
-- Etape 2 (leader) : delai (s) avant le push de la tache d'attaque sur le controleur du GROUPE (leader), dans CustomMixClassAttack.
-- Hypothese : pousse pendant l'action Script du waypoint, la tache du leader peut etre ecrasee. 0 = push immediat (ancien comportement).
local LEADER_PUSH_DELAY = 0
-- Etape 3 (altitude) : l'IA ajoute elle-meme l'altitude du terrain de la cible a l'altitude de la tache Bombing (mesure sur 3 vols).
-- false = on passe l'altitude du WP Attack telle quelle. true = ancien comportement (RADIO -> ASL en ajoutant le terrain).
local ATTACK_ALT_ADD_TERRAIN = false


-- cherche un statique par son nom, sinon par nom.."-1" (nom du groupe -> nom de l'unite)
local function getStaticByName(name)
	local o = StaticObject.getByName(name)
	if not o then o = StaticObject.getByName(tostring(name) .. "-1") end
	return o
end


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
