-- updates the situation of the rejected pilots
-- fill in the useful tables during the game
------------------------------------------------------------------------------------------------------- 
-- last modification:  adjustement_m
if not versionDCE then versionDCE = {} end
versionDCE["DC_UpdateSAR.lua"] = "1.4.26"
-------------------------------------------------------------------------------------------------------
-- adjustement_g			(f coldAtStart)(d: enregistre les ref des circles dans la mission)(c inTheEnemyCamp)(b detect not camp_ZoneSAR.blue )(a boundary)
-- cleanCode_a
-- adjustement_l 			(capture : la 2e distance passe de 3000 a 1500 m, les regles correspondantes s'appliquent enfin)
-- adjustement_k 			(journal des ejectedPilot dans le dossier Debriefing de la mission, motif de chaque sortie)
-- adjustement_m			(les ejectedPilot marchent : DC_EjectedPilotWalk.lua avant les statuts, camp recalcule, pos non ecrasee)
-- adjustement_j 			(NAM : pilote rouge chez lui recupere apres 6 h au lieu de 2 jours)
-- debug_i 					(tirage POW : une seule fois tous les 2 jours) suppression circleSAR
-- debug_h 					(h base.x)(g aliasYear Unix time 1970)(f loss boundary)(e empty table)(d id duplicates)(c il reste des MIA)(b: camp_ZoneSAR)
-- modification M61_d		SAR	 (d theatre)
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START DC_UpdateSAR.lua "..versionDCE["DC_UpdateSAR.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end



-- camp.SAR = {
-- 	helicopter = {
-- 		[1] = "machprout",
-- 		[2] = "machprout2",
-- 	},
-- 	pilotEjected = {
-- 		[1] = {
-- 			name = "ejected1",
-- 			smokeTiming = 0,
-- 			embarked = false,
-- 			embarkAndSafe = false,
-- 		},
-- 		[2] = {
-- 			name = "ejected2",
-- 			smokeTiming = 0,
-- 			embarked = false,
-- 			embarkAndSafe = false,
-- 		},
-- 	}
-- }

--mise à jour de la structure des ejectedPilot
-- ["pos"] = 
-- {
--     ["y"] = 369606.85478994,
--     ["Vec3x"] = 22004.83531289,
--     ["z"] = 362.05462646484,
--     ["Vec3y"] = 362.05462646484,
--     ["Vec3z"] = 369606.85478994,
--     ["x"] = 22004.83531289,
-- },


if camp_ZoneSAR and camp_ZoneSAR ~= nil then
    for zoneSideName, sideSAR in pairs(camp_ZoneSAR) do
        for zoneName, zone in pairs(sideSAR) do

            for pilotN, pilot in ipairs(zone) do
                if not pilot.pos then
                    pilot = PatchEjectedPilotStructure(pilot, "updateSAR")
                end
                -- pilot = PatchEjectedPilotStructure(pilot, "updateSAR")
            end
        end
    end
end

--temporaire, transforme les variables renommé:
if camp_ZoneSAR and camp_ZoneSAR ~= nil then
    for _, sideSAR in pairs(camp_ZoneSAR) do
        for _, zone in pairs(sideSAR) do

            for _, pilot in ipairs(zone) do

                if pilot.initiatorSIDE then pilot.initiatorSIDE = nil end
                if pilot.side then
                    pilot.sideName = pilot.side
                    pilot.side = nil
                end
                if pilot.Coalition then
                    pilot.coalitionId = pilot.Coalition
                    pilot.Coalition = nil
                end
                if pilot.country then
                    pilot.countryName = pilot.country
                    pilot.country = nil
                end

                --une position deja presente fait foi : pilot.x n'est qu'une copie, souvent plus ancienne
                if pilot.x and pilot.pos and pilot.pos.x then
                    pilot.x = nil
                    pilot.y = nil
                    pilot.z = nil
                end

                if pilot.x then
                    pilot["pos"] = {
                        x = pilot.x,
                        y = pilot.y,
                        z = pilot.z,
                        Vec3x = pilot.x,
                        Vec3y = pilot.z,
                        Vec3z = pilot.y,
                    }
                    pilot.x = nil
                    pilot.y = nil
                    pilot.z = nil

                end

                if pilot.x2d then pilot.x2d = nil end
                if pilot.y2d then pilot.y2d = nil end
                if pilot.z2d then pilot.z2d = nil end
                if pilot.initiatorMissionID then pilot.initiatorMissionID = nil end
                if pilot.initiatorCountry then pilot.initiatorCountry = nil end


            end
        end
    end
end


--NAM : heures de presence d'un pilote rouge tombe chez lui, avant que ses troupes au sol le recuperent (0 : tout de suite)
local namHeuresPiloteRouge = 6

-------------------------------------------------------------------------------------------------------
-- journal des ejectedPilot : Debriefing/Mission_NN/EjectedPilot_Journal.log
-- une ligne par evenement (ENTREE, TIRAGE, SORTIE, DISPARU). journalActif = false pour le couper.
-------------------------------------------------------------------------------------------------------
local journalActif = true
local journalLines = {}

local function journal(txt)
    journalLines[#journalLines + 1] = txt
end

local function pilotText(pilot, days)
    local text = tostring(pilot.name).." ["..tostring(pilot.sideName).."] J+"..tostring(days)
    if pilot.pos and pilot.pos.x and pilot.pos.y then
        text = text..string.format(" x=%.0f y=%.0f", pilot.pos.x, pilot.pos.y)
    end
    if pilot.inTheEnemyCamp ~= nil then
        text = text..(pilot.inTheEnemyCamp and " chez l'ennemi" or " chez les siens")
    end
    return text
end

local function daysSince(pilot)
    local ok, seconds = pcall(SecondsBetween, camp.date, pilot.date)
    if ok and type(seconds) == "number" then return math.floor(seconds / 86400) end
    return "?"
end

local function saveJournal()
    if not journalActif or #journalLines == 0 then return end
    local path = "Debug/EjectedPilot_Journal.log"
    local folderMission = DebriefLogMission or tonumber(camp.mission)
    if DebriefFilePath and folderMission then
        path = DebriefFilePath(folderMission, "EjectedPilot_Journal.log")
    end
    local file = io.open(path, "a")
    if not file then
        print("DC_UpdateSAR : impossible d'ecrire "..path)
        return
    end
    local date = camp.date or {}
    file:write("=== Mission "..tostring(camp.mission).." | "..tostring(date.day).."/"..tostring(date.month).."/"..tostring(date.year)
        ..(AcceptedMission == false and " | avant acceptation (peut etre annule)" or "")
        .." | ecrit le "..os.date("%Y-%m-%d %H:%M:%S").." ===\n")
    file:write(table.concat(journalLines, "\n").."\n")
    file:close()
end

local function checkPointInPoly2(point, poly)

    local crossings = 0
	for n = 1, #poly - 1 do

         if (poly[n].y < point.y and poly[n + 1].y > point.y) or (poly[n].y > point.y and poly[n + 1].y < point.y) then

            local dx = poly[n + 1].x - poly[n].x
			local dy = poly[n + 1].y - poly[n].y
			local delta_point_y = point.y - poly[n].y
			local delta_point_x = dx / dy * delta_point_y
			if poly[n].x + delta_point_x > point.x then
				crossings = crossings + 1
			end
		end
	end

	if crossings % 2 ~= 0 then
		return true
	else
		return false
	end
end

-- calcule la distance minimale entre un point et un segment
local function distancePointToSegment(point, a, b)

    local px = point.x
    local py = point.y

    local ax = a.x
    local ay = a.y
    local bx = b.x
    local by = b.y

    local dx = bx - ax
    local dy = by - ay

    local lengthSquared = dx * dx + dy * dy

    if lengthSquared == 0 then
        -- a et b sont le même point
        local dxp = px - ax
        local dyp = py - ay
        return math.sqrt(dxp * dxp + dyp * dyp)
    end

    -- projection du point sur le segment (paramètre t)
    local t = ((px - ax) * dx + (py - ay) * dy) / lengthSquared

    -- on limite t entre 0 et 1 (segment, pas droite infinie)
    if t < 0 then
        t = 0
    elseif t > 1 then
        t = 1
    end

    -- point projeté sur le segment
    local projx = ax + t * dx
    local projy = ay + t * dy

    local distx = px - projx
    local disty = py - projy

    return math.sqrt(distx * distx + disty * disty)
end

-- retourne la distance minimale entre un point et un polygone
local function distanceToPolygonBoundary(point, poly)

    local minDist = math.huge

    for i = 1, #poly - 1 do
        local dist = distancePointToSegment(point, poly[i], poly[i + 1])
        if dist < minDist then
            minDist = dist
        end
    end

    return minDist
end

local function addSoldierAliasPilot(soldier)
    -- print("DcUS GG passe AddPilotSoldier ")
    -- [element] = {
    --     ['nameId'] = '100085',
    --     ['y'] = 779691.4375,
    --     ['x'] = -157903.609375,
    --     ['name'] = 'Pack 13 - VMA 311 - Strike 1-1',
    --     ['z'] = 806.19799804688,
    --     ['status'] = 'MIA',
    --     ['groupSAR'] = '',
    --     ['MGRS_Chute'] = '38T_MN_3_8',
    --     ['side'] = 'neutrals',
    --      ['country'] = 'USA',
    -- },

    local hidden = true
    -- if camp.debug then
    --     hidden = false
    -- end
    local addGroup = {
        ["visible"] = false,
        ["tasks"] =
        {
        }, -- end of ["tasks"]
        ["uncontrollable"] = false,
        ["task"] = "Pas de sol",
        ["taskSelected"] = true,
        ["route"] =
        {
            ["spans"] =
            {
            }, -- end of ["spans"]
            ["points"] =
            {
                [1] =
                {
                    ["alt"] = tonumber(soldier.pos.z),
                    ["type"] = "Turning Point",
                    ["ETA"] = 0,
                    ["name"] = "",
                    ["alt_type"] = "BARO",
                    ["formation_template"] = "",
                    ["y"] = tonumber(soldier.pos.y),
                    ["x"] = tonumber(soldier.pos.x),
                    ["ETA_locked"] = true,
                    ["speed"] = 0,
                    ["action"] = "Off Road",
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
                                    ["name"] = "Tir defensif",
									["number"] = 1,
									["params"] =
									{
										["action"] =
										{
											["id"] = "Option",
											["params"] =
											{
												["name"] = 0,
												["value"] = 4,
											}, -- end of ["params"]
										}, -- end of ["action"]
									}, -- end of ["params"]
								}, -- end of [2]
                                [2] =
                                {
                                    ["number"] = 2,
                                    ["auto"] = false,
                                    ["id"] = "EmbarkToTransport",
                                    ["enabled"] = true,
                                    ["params"] =
                                    {
                                        ["y"] = tonumber(soldier.pos.y),
                                        ["x"] = tonumber(soldier.pos.x),
                                        ["zoneRadius"] = 2000,
                                    }, -- end of ["params"]
                                }, -- end of [2]

                      
                            }, -- end of ["tasks"]
                        }, -- end of ["params"]
                    }, -- end of ["task"]
                    ["speed_locked"] = true,
                }, -- end of [1]
            }, -- end of ["points"]
        }, -- end of ["route"]
        ["groupId"] = GenerateIDGroup(),
        ["hidden"] = hidden,
        ["units"] =
        {
            [1] =
            {
                ["type"] = "Soldier M4",
                ["unitId"] = GenerateIDUnit(soldier.name, "Soldier M4"),
                ["livery_id"] = "winter",
                ["skill"] = "Average",
                ["y"] = tonumber(soldier.pos.y),
                ["x"] = tonumber(soldier.pos.x),
                ["name"] = soldier.name,
                ["heading"] = 0,
                ["playerCanDrive"] = false,
                ["coldAtStart"] = false,
            }, -- end of [1]
        }, -- end of ["units"]
        ["y"] = tonumber(soldier.pos.y),
        ["x"] = tonumber(soldier.pos.x),
        ["name"] = "Group_"..soldier.name,
        ["start_time"] = 0,
    }

    -- if Debug.debug then
    --     -- AddGroup["visible"] = true
    --     print("DcUsar AddSoldierAliasPilot groupId "..tostring(AddGroup.groupId).." NAME: "..tostring(AddGroup.name))
    --     print("DcUsar AddSoldierAliasPilot unitId "..tostring(AddGroup.units[1].unitId).." NAME: "..tostring(AddGroup.units[1].name))
    -- end

    for coal_name, coal in pairs(oob_ground) do
        for country_n, country in ipairs(coal) do
            if string.lower(country.name) == string.lower(soldier.countryName) then
               if country.vehicle then
                    local found = false
                    for group_n, group in ipairs(country.vehicle.group) do
                        if group.units[1].name == soldier.name then
                            found = true
                        end
                    end
                    if not found then
                        table.insert(country.vehicle.group, addGroup)
                     end
                else
                    country.vehicle = {
                            ["group"] = {
                                [1] = addGroup
                            }
                        }
                end
            end
        end
    end
end

local function deleteSoldierAliasPilot(ejectedPilot)
    local found = false
    local foundTarget = false

    for coal_name, coal in pairs(oob_ground) do
        for country_n, country in ipairs(coal) do
            if string.lower(country.name) == string.lower(ejectedPilot.countryName) then
               if country.vehicle then

                    for group_n, group in ipairs(country.vehicle.group) do
                        if group.units[1].name == ejectedPilot.name then
                            table.remove(country.vehicle.group, group_n)
                            found = true
                            break
                        end
                    end
                end
            end
            if found then break end
        end
        if found then break end
    end

    for side, targets in pairs(targetlist) do
        for i = #targets, 1, -1 do
           
            if targets[i].name == ejectedPilot.name then

                table.remove(targets, i)

            end
        end
    end


--[[        
         for side, targets in pairs(targetlist) do     
            if targets[i].elements then
                for elementN, element in ipairs(targets[i].elements) do
                    if element.name == ejectedPilot.name then

                        table.remove(targets[i].elements, elementN)
                        foundTarget = true
                        --supprime la zone SAR s'il n'y a plus d'élément dedans
                        if not targets[i].elements or not next(targets[i].elements) then
                            table.remove(targets, i)
                            
                        end


                        break
                    end
                end
            end 
            if foundTarget then break end
        end
        if foundTarget then break end
    end
]]

    return found, foundTarget
end

local function deleteAliasPilotInOobGround(ejectedPilot)
    local found = false

    for coal_name, coal in pairs(oob_ground) do
        for country_n, country in ipairs(coal) do
            if string.lower(country.name) == string.lower(ejectedPilot.countryName) then
               if country.vehicle then

                    for group_n, group in ipairs(country.vehicle.group) do
                        if group.units[1].name == ejectedPilot.name then
                            table.remove(country.vehicle.group, group_n)
                            found = true
                            break
                        end
                    end
                end
            end
            if found then break end
        end
        if found then break end
    end
    return found
end

-- pilotes connus au passage precedent mais absents de camp_ZoneSAR : retires par un autre script (saut temporel, etc.)
camp.ejectedKnown = camp.ejectedKnown or {}     -- [nom] = "suivi" ou "sorti : statut"
do
    local present = {}
    for _, sideSAR in pairs(camp_ZoneSAR or {}) do
        for _, zone in pairs(sideSAR) do
            for _, pilot in ipairs(zone) do
                present[tostring(pilot.name)] = true
            end
        end
    end
    for name, state in pairs(camp.ejectedKnown) do
        if state == "suivi" and not present[name] then
            journal("DISPARU : "..name.." absent de camp_ZoneSAR, retire hors de DC_UpdateSAR (motif inconnu)")
            camp.ejectedKnown[name] = "sorti : disparu"
        end
    end
end

-- if not camp_ZoneSAR or camp_ZoneSAR == nil or not camp_ZoneSAR.blue or camp_ZoneSAR.blue == nil  then
if not camp_ZoneSAR or not camp_ZoneSAR.blue then

    camp_ZoneSAR = {
        ["blue"] = {},
        ["red"] = {},
        ["neutrals"] = {},
    }
end

-- if not zoneSAR then
--     print("DcuSAR zoneSAR NIL ")
--     os.execute 'pause'
-- end

--ajoute les ejectedPilot du fichier temp zoneSAR au fichier camp_ZoneSAR
if zoneSAR then
    for sideN, dcs_sideName in pairs(DCS_Side) do
       for zoneName, pilots in pairs(zoneSAR) do
            for pilotN, pilot in pairs(pilots) do
                 if type(pilot) == "table" then
                    pilot = PatchEjectedPilotStructure(pilot, "updateSAR")

                    if pilot.sideName == "" then
                        pilot.sideName = "neutrals"
                    end
                    if pilot.sideName == dcs_sideName then
                        if not camp_ZoneSAR[dcs_sideName][zoneName] then
                            camp_ZoneSAR[dcs_sideName][zoneName] = {
                                [1] = pilot
                            }
                        else
                            local foundElement = false
                            for n=1, #camp_ZoneSAR[dcs_sideName][zoneName] do
                                if pilot.name == camp_ZoneSAR[dcs_sideName][zoneName][n].name then
                                   foundElement = true
                                    break
                                end
                            end
                            if not foundElement then
                                table.insert(camp_ZoneSAR[dcs_sideName][zoneName], pilot )
                           end
                        end
                    end
                end
            end
        end
    end
end

--TODO quel est l'interet de cette partie? afficher seulement si un joueur est secouru?
if zoneSAR and zoneSAR ~= nil then
    for Nside, dcs_sideName in pairs(DCS_Side)	 do
        for zoneName, pilot in pairs(zoneSAR) do
            for i = 1, #pilot do
               if pilot[i].sideName == "" then
                    pilot[i].sideName = "neutrals"
                end
                if pilot[i].sideName == dcs_sideName then
                    if not camp_ZoneSAR[dcs_sideName][zoneName] then
                        camp_ZoneSAR[dcs_sideName][zoneName] = {
                            [1] = pilot[i]
                        }
                    else
                         for n=1, #camp_ZoneSAR[dcs_sideName][zoneName] do
                            if pilot[i].name == camp_ZoneSAR[dcs_sideName][zoneName][n].name then
                                 if pilot[i].embarked == true  and  camp_ZoneSAR[dcs_sideName][zoneName][n].status ~= "rescued" then
                                     camp_ZoneSAR[dcs_sideName][zoneName][n].status = "rescued"
                                     camp_ZoneSAR[dcs_sideName][zoneName][n].reason = "embarque par un helico"

                                    if pilot[i].initiatorPilotName then
                                        print("DcUS rescued "..tostring(zoneName).." "..tostring(pilot[i].initiatorPilotName))
                                    else
                                        print("DcUS rescued "..tostring(zoneName).." "..tostring(pilot[i].name))
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

local boundaryTemp = {
        red = {},
        blue = {},
        neutral = {},
    }
local boundary = boundaryTemp

if camp.boundary then
    boundary = camp.boundary
end



-- camp_ZoneSAR = {
-- 	['neutrals'] = {
-- 	},
-- 	['blue'] = {
-- 		['SAR_37T_FH_8_6'] = {
-- 			[1] = {
-- 				['PilotName'] = 'Miguel21',
-- 				['initiatorSIDE'] = 'blue',
-- 				['SurfaceType'] = 1,
-- 				['status'] = 'MIA',
-- 				['MGRS_Chute'] = '37T_FH_8_6',
-- 				['initiatorMissionID'] = '100043',
-- 				['nameId'] = '100043',
-- 				['initiatorCountry'] = 'USA',
-- 				['initiator'] = 'Pack 6 - VF-143 - Escort 1-1',
-- 				['y'] = 571795.125,
-- 				['x'] = -204344.34375,
-- 				['CloseRoad'] = {
-- 					['y'] = 570390.09920973,
-- 					['x'] = -203542.94492411,
-- 				},
-- 				['z'] = 615.92309570313,
-- 				['side'] = 'blue',
-- 				['name'] = '1_1_160.08_Pilot_Pack 6 - VF-143 - Escort 1-1',
-- 				['groupSAR'] = '',
-- 				['country'] = 'USA',
-- 			},
-- 			[2] = {
-- 				['PilotName'] = 'Miguel21',
-- 				['initiatorSIDE'] = 'blue',
-- 				['SurfaceType'] = 1,
-- 				['status'] = 'MIA',
-- 				['MGRS_Chute'] = '37T_FH_8_6',
-- 				['initiatorMissionID'] = '100043',
-- 				['nameId'] = '100043',
-- 				['initiatorCountry'] = 'USA',
-- 				['initiator'] = 'Pack 6 - VF-143 - Escort 1-1',
-- 				['y'] = 571799.1875,
-- 				['x'] = -204350.09375,
-- 				['CloseRoad'] = {
-- 					['y'] = 570390.24834848,
-- 					['x'] = -203542.64119108,
-- 				},
-- 				['z'] = 616.72100830078,
-- 				['side'] = 'blue',
-- 				['name'] = '1_1_160.1_Pilot_Pack 6 - VF-143 - Escort 1-1',
-- 				['groupSAR'] = '',
-- 				['country'] = 'USA',
-- 			},
-- 		},
-- 	},
-- 	['red'] = {
-- 	},
-- }

--les ejectedPilot marchent : avant le calcul des statuts, qui utilise donc la nouvelle position
--(protege : un fichier absent ou en erreur ne bloque pas le reste)
--NAM : villes qui capturent les pilotes bleus quand camp_zones n'en a pas (la marche les contourne)
EjectedPilotTowns = {
    ["Hanoi"] = { x = 132610, y = 408650, distInfluence = 30000 },
    ["Haiphong"] = { x = 70023, y = 452244, distInfluence = 20000 },
    ["Vihn"] = { x = -84651.667969, y = 344113.5, distInfluence = 10000 },
}

EjectedPilotJournal = journal
do
    local walkOk, walkErr = pcall(Include, "DC_EjectedPilotWalk.lua")
    if not walkOk then
        journal("MARCHE impossible : "..tostring(walkErr))
        if AddLog then AddLog("DC_UpdateSAR : marche des pilotes impossible : "..tostring(walkErr)) end
    end
end

--selectionne la base la plus proche pour leur porter secours
--defini si le pilot est capturé ou récupérable

-- local timeActualCampaignSecond = SecondsBetween(camp.dateInit, camp.date)

if camp_ZoneSAR and camp_ZoneSAR ~= nil then
    for zoneSideName, sideSAR in pairs(camp_ZoneSAR) do
        for zoneName, zone in pairs(sideSAR) do

            for pilotN, pilot in ipairs(zone) do

                --met à jour la nouvelle structure des ejectedPilot
                pilot = PatchEjectedPilotStructure(pilot, "updateSAR")
                local mia_Since = 0

                if pilot.date then
                    mia_Since = SecondsBetween( camp.date, pilot.date) / (24 * 60 * 60)
                end

                --DCE_SAR ecrit parfois "Rescued" : sans cela le pilote reste indefiniment dans la liste
                if pilot.status == "Rescued" then
                    pilot.status = "rescued"
                    pilot.reason = pilot.reason or "declare recupere en jeu"
                end

                local name = tostring(pilot.name)
                local known = camp.ejectedKnown[name]
                if known ~= "suivi" then
                    journal((known and "REVIENT ("..known..") : " or "ENTREE : ")..pilotText(pilot, mia_Since).." statut "..tostring(pilot.status))
                    camp.ejectedKnown[name] = "suivi"
                end

                if pilot.embarked then
                    pilot.status = "rescued"
                    pilot.reason = pilot.reason or "embarque par un helico"
                end
                
                --pilote pose pres d'une base amie : il rentre par ses propres moyens (POW, dead : on ne touche pas)
                if pilot.status == "MIA" or pilot.status == "EVAC_possible" then
                    for baseName, base in pairs(db_airbases) do
                        if base.side == pilot.sideName and base.x then
                            local distance = math.sqrt(math.pow(pilot.pos.x - base.x, 2) + math.pow(pilot.pos.y - base.y, 2))
                            if distance < 5000 then
                                pilot.status = "rescued"
                                pilot.reason = "close to friendly base "..tostring(baseName).." distance: "..math.floor(distance)
                                break
                            end
                        end
                    end
                end

                --*************************************************************
                if camp.code_loadout == "NAM" then

                    if pilot.sideName == "red" then
                    
                        local enemy = DCS_ENI_Side[zoneSideName]
                        pilot.inTheEnemyCamp = checkPointInPoly2({x=pilot.pos.x,y=pilot.pos.y}, boundary[enemy])

                        if (pilot.status == "MIA" or pilot.status == "EVAC_possible")
                            and not pilot.inTheEnemyCamp and pilot.date.year and pilot.date.month and pilot.date.day then
                            --camp.time : heure en cours (camp.date.hour n'est mis a jour qu'apres ce script)
                            local hourNow = math.floor((camp.time or 0) / 3600)
                            local hoursSince = mia_Since * 24 + hourNow - (pilot.date.hour or 0)
                            if hoursSince >= namHeuresPiloteRouge then
                                pilot.status = "rescued"
                                pilot.reason = "NAM : recupere par ses troupes au sol apres "..hoursSince.." h"
                            end
                        end

                    elseif pilot.sideName == "blue" then
                        --check si trop proche des grandes villes comme Hanoi
                        --["x"] = 132610,
                        --["y"] = 408650,

                        local town = EjectedPilotTowns

                        --camp_zones a ses villes : elles remplacent la table ci-dessus (voir plus bas)
                        if HasCityZones and HasCityZones() then town = {} end

                      
                        --parse les villes pour déclarer les pilotes ejecté: capturés s'ils sont dans le cercle d'influence 
                        for townName, townData in pairs(town) do
                            local distance = math.sqrt(math.pow(pilot.pos.x - townData.x, 2) + math.pow(pilot.pos.y - townData.y, 2))
                            if distance < townData.distInfluence and (pilot.status == "MIA" or pilot.status == "EVAC_possible") then
                                -- print("DcUS SAR pilot too close from "..tostring(townName).." "..tostring(pilot.name).." set to POW")
                                pilot.status = "POW"
                                pilot.reason = string.format("capture par la ville de %s (%.1f km, rayon %.0f km)",
                                    townName, distance / 1000, townData.distInfluence / 1000)
                            end
                        end

                    end

                end

                --villes de camp_zones (type city), toutes campagnes, toutes formes
                if CapturingCity and (pilot.status == "MIA" or pilot.status == "EVAC_possible") then
                    local cityName = CapturingCity(pilot.sideName, pilot.pos)
                    if cityName then
                        pilot.status = "POW"
                        pilot.reason = "capture par la ville "..cityName
                    end
                end

                -- print("DcUS update Status A "..tostring(pilot.name).." pilot.sideName "..tostring(pilot.sideName).." zoneSideName: "..zoneSideName)

                if (pilot.status == "MIA" or pilot.status == "EVAC_possible" ) and pilot.sideName == zoneSideName and zoneSideName ~= "neutrals" then
                    -- print("DcUS update Status B ")
					local redDistance ={500, 1500, 20000, 200000}
                    -- local nbAMI_ENI = {
                    --     neutrals = {},
                    --     red = {},
                    --     blue = {},
                    -- }

                    local nbAMI_ENI = {
                        neutrals = {
                        },
                        red = {
                            [500] = 0,
                            [1500] = 0,
                            [20000] = 0,
                            [200000] = 0
                        },
                        blue = {
                            [500] = 0,
                            [1500] = 0,
                            [20000] = 0,
                            [200000] = 0
                        },
                    }

                    --defini si le pilot est capturé ou récupérable
                     --recherche le nombre d'AMI ENI proche
                    for distanceN, refD in ipairs(redDistance) do
                        for sideName, oob in pairs(oob_ground) do
                            for country_n, country in pairs(oob_ground[sideName]) do
                                if country.static then
                                    for group_n, group in pairs(country.static.group) do

                                        local distance = math.sqrt(math.pow(pilot.pos.x - group.x, 2) + math.pow(pilot.pos.y - group.y, 2))
                                        if not nbAMI_ENI[sideName][refD] then
                                            nbAMI_ENI[sideName][refD] = 0
                                        end
                                        if distance <= refD then
                                            nbAMI_ENI[sideName][refD] = nbAMI_ENI[sideName][refD] + #group.units
                                        end
                                    end
                                end
                                if country.vehicle then
                                    for group_n, group in pairs(country.vehicle.group) do
                                        if not string.find(group.name, "_Pilot_") then
                                            local distance = math.sqrt(math.pow(pilot.pos.x - group.x, 2) + math.pow(pilot.pos.y - group.y, 2))

                                            if not nbAMI_ENI[sideName][refD] then
                                                nbAMI_ENI[sideName][refD] = 0
                                            end
                                            if distance <= refD then
                                                nbAMI_ENI[sideName][refD] = nbAMI_ENI[sideName][refD] + #group.units
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                    -- nbAMI_ENI = {
                    --     neutrals = {
                    --     },
                    --     red = {
                    --         500 = 0,
                    --         1500 = 0,
                    --         20000 = 0,
                    --         200000 = 129
                    --     },
                    --     blue = {
                    --         500 = 0,
                    --         1500 = 0,
                    --         20000 = 0,
                    --         200000 = 19
                    --     },
                    -- }

                    local enemy																													--determine enemy side (opposite of unit side)
                    if zoneSideName == "blue" then
                        enemy = "red"
                    else
                        enemy = "blue"
                    end

                    --ajoute et met à jour le nb de jour depuis son ejection
                    if not pilot.dataPOW.ejectNbDay then
                        pilot.dataPOW.ejectNbDay = mia_Since
                    else
                
                        -- mia_Since = SecondsBetween( camp.date, pilot.date) / (24 * 60 * 60)
                        pilot.dataPOW.ejectNbDay = tonumber(mia_Since)

                    end

                    --un pilote qui a marche a pu changer de camp
                    if pilot.walked and pilot.dataPOW.initChoicePOW and boundary[enemy] and #boundary[enemy] >= 3 then
                        local inside = checkPointInPoly2({x=pilot.pos.x,y=pilot.pos.y}, boundary[enemy])
                        if inside ~= (pilot.inTheEnemyCamp == true) then
                            pilot.inTheEnemyCamp = inside
                            --pas de capture d'office a l'instant ou il franchit la frontiere
                            if inside and pilot.dataPOW.PowDayMax and mia_Since >= pilot.dataPOW.PowDayMax then
                                pilot.dataPOW.PowDayMax = math.floor(mia_Since) + math.random(3, 15)
                            end
                            if inside then
                                pilot.dataPOW.POW_nextDayCheck = pilot.dataPOW.POW_nextDayCheck or pilot.dataPOW.ejectNbDay
                            end
                            journal("  FRONTIERE : "..pilotText(pilot, mia_Since))

                            for _, targets in pairs(targetlist or {}) do
                                for _, target in pairs(targets) do
                                    if type(target) == "table" and target.name == pilot.name then
                                        target.inTheEnemyCamp = inside
                                        if target.priority == 5 or target.priority == 10 then
                                            target.priority = inside and 5 or 10
                                        end
                                    end
                                end
                            end
                        end
                    end

                    --cherche s'il est ejecté chez l'ENI
                    if not pilot.dataPOW.initChoicePOW or pilot.dataPOW.initChoicePOW == nil then
                        pilot.inTheEnemyCamp = checkPointInPoly2({x=pilot.pos.x,y=pilot.pos.y}, boundary[enemy])
                        pilot.dataPOW.initChoicePOW = true
                        pilot.dataPOW.PowDayMax = math.random(3, 15)
                        pilot.dataPOW.POW_nextDayCheck = pilot.dataPOW.ejectNbDay		-- premier tirage des ce passage
                        journal("  SUIVI : "..pilotText(pilot, mia_Since)
                            ..(pilot.inTheEnemyCamp and ", capture d'office apres J+"..pilot.dataPOW.PowDayMax or ", pas de tirage de capture"))

                     elseif pilot.dataPOW.initChoicePOW and pilot.inTheEnemyCamp then

                        if pilot.dataPOW.PowDayMax and pilot.date.year and pilot.date.month and pilot.date.day then
                            if mia_Since > pilot.dataPOW.PowDayMax then
                                pilot.status = "POW"
                                pilot.reason = "capture : duree maximale J+"..tostring(pilot.dataPOW.PowDayMax).." depassee"
                                -- print("DcUS update Status A10 "..tostring(pilot.name).." set to POW after max days "..tostring(pilot.dataPOW.PowDayMax))
                            end
                        end
                    end

                     pilot.distanceFromFrontline = 0 

                    if pilot.inTheEnemyCamp then
                      pilot.distanceFromFrontline = distanceToPolygonBoundary(pilot.pos, boundary[enemy])
                    end

                    --  print("DcUS update Status B2 "..tostring(pilot.inTheEnemyCamp).." pilot.dataPOW.ejectNbDay "..tostring(pilot.dataPOW.ejectNbDay).." pilot.dataPOW.POW_nextDayCheck "..tostring(pilot.dataPOW.POW_nextDayCheck) )

                    --////////////////////////////************************////////////////////
                    if pilot.status ~= "POW" and pilot.inTheEnemyCamp and (pilot.dataPOW.ejectNbDay >= pilot.dataPOW.POW_nextDayCheck) then

                        --ce script passe plusieurs fois par debriefing : un seul tirage POW tous les 2 jours,
                        --sinon le risque de capture est multiplie par le nombre de passages
                        pilot.dataPOW.POW_nextDayCheck = pilot.dataPOW.ejectNbDay + 2

                        if nbAMI_ENI[zoneSideName][500] >= 2  then
							pilot.status = "EVAC_possible"
						elseif  nbAMI_ENI[zoneSideName][500] == 0 and  nbAMI_ENI[enemy][500] >= 2  then
							pilot.status = "POW"
                            pilot.reason = "set to POW 500m ENI "
                            -- print("DcUS update Status D "..tostring(pilot.name).." set to POW 500m ENI")
						elseif nbAMI_ENI[zoneSideName][1500] >= 2  and nbAMI_ENI[enemy][1500] < 2 then
							pilot.status = "EVAC_possible"
						elseif nbAMI_ENI[zoneSideName][1500] < 2  and nbAMI_ENI[enemy][1500] >= 2 then
							pilot.status = "POW"
                            pilot.reason = "set to POW 1500m ENI "
                            -- print("DcUS update Status E "..tostring(pilot.name).." set to POW 1500m ENI")
						elseif nbAMI_ENI[zoneSideName][1500] >= 2  and nbAMI_ENI[enemy][1500] >= 2  then
							local pourcent = (nbAMI_ENI[zoneSideName][1500] / ( nbAMI_ENI[zoneSideName][1500] + nbAMI_ENI[enemy][1500]))*100
							local coef = (pilot.dataPOW.ejectNbDay*(-1) + 5) -- plus le nb de jour augmente, plus les chances d etre capturé augmente
                            if coef < 1 then coef = 1 end
                            local randomMalChance = math.random(1, 100) / coef

							if randomMalChance > pourcent then
								pilot.status = "POW"
                                pilot.reason = "set to POW 1500m both sides, randomMalChance > pourcent "..randomMalChance.." > ".. pourcent
                                -- print("DcUS update Status F "..tostring(pilot.name).." set to POW 1500m both sides")
							else
								pilot.status = "EVAC_possible"
                            end
						elseif nbAMI_ENI[zoneSideName][20000] >= 2 and nbAMI_ENI[enemy][20000] < 2 then
							pilot.status = "EVAC_possible"
						elseif nbAMI_ENI[zoneSideName][20000] < 2 and nbAMI_ENI[enemy][20000] >= 2 then

                            pilot.status = "EVAC_possible"

						elseif nbAMI_ENI[zoneSideName][20000] >= 2 and nbAMI_ENI[enemy][20000] >= 2  then

							local pourcent = (nbAMI_ENI[zoneSideName][20000] / ( nbAMI_ENI[zoneSideName][20000] + nbAMI_ENI[enemy][20000]))*100
                            local coef = (pilot.dataPOW.ejectNbDay*(-1) + 5) -- plus le nb de jour augmente, plus les chances d etre capturé augmente
                            if coef < 1 then coef = 1 end
                            local randomMalChance = math.random(1, 100)/coef
                           
							if randomMalChance > pourcent then
                                pilot.status = "POW"
                                pilot.reason = "set to POW 20000m both sides, randomMalChance > pourcent "..randomMalChance.." > ".. pourcent
                                -- print("DcUS update Status G "..tostring(pilot.name).." set to POW 20000m both sides")
							else
								pilot.status = "EVAC_possible"
                            end

						elseif nbAMI_ENI[zoneSideName][200000] >= 2 and nbAMI_ENI[enemy][200000] < 2 then
							pilot.status = "EVAC_possible"
						elseif nbAMI_ENI[zoneSideName][200000] < 2 and nbAMI_ENI[enemy][200000] >= 2 then
							pilot.status = "EVAC_possible"
						elseif nbAMI_ENI[zoneSideName][200000] >= 2 and nbAMI_ENI[enemy][200000] >= 2  then
							pilot.status = "EVAC_possible"
                        else
                            pilot.status = "EVAC_possible"
						end

                        journal(string.format("  TIRAGE : %s | amis/ennemis 500 m %d/%d, 1,5 km %d/%d, 20 km %d/%d -> %s%s",
                            pilotText(pilot, mia_Since),
                            nbAMI_ENI[zoneSideName][500], nbAMI_ENI[enemy][500],
                            nbAMI_ENI[zoneSideName][1500], nbAMI_ENI[enemy][1500],
                            nbAMI_ENI[zoneSideName][20000], nbAMI_ENI[enemy][20000],
                            pilot.status, pilot.status == "POW" and " ("..tostring(pilot.reason)..")" or ""))

                    elseif pilot.status == "POW" then
                        -- print("DcUS update Status H "..tostring(pilot.name).." remains POW")


                    elseif not pilot.inTheEnemyCamp then

                        pilot.status = "EVAC_possible"

					end

                    --////////////////////////////************************////////////////////

                    pilot.landingPossible = false		-- DCE_SAR le met a jour en jeu
                    pilot.theatreCercle = false
                    pilot.circle = nil					-- reste des anciennes sauvegardes (circleSAR)

                    --  print("DcUS update Status Z ")
                end


                --selectionne la base la plus proche pour leur porter secours
                local selectedDistance = 9999999
                local selectedUnitName = ""
                for oob_sidename, sideTab in pairs(oob_air) do
                    if oob_sidename == pilot.sideName then
                        for n, unit in pairs(sideTab) do
                            if (unit.tasks.SAR or unit.tasks.CSAR) and not unit.inactive then
                                local unitReserve = 0
                                if unit.roster and unit.roster.reserve then
                                    unitReserve = unit.roster.reserve
                                end
                                local nbRoster = unit.roster.ready + unit.roster.damaged + unitReserve
                                if nbRoster >= 1 then
                                    if not db_airbases[unit.base] or db_airbases[unit.base] == nil then
                                        print("ATTENTION this base does not exist in the database: "..unit.base.." this unit does not have the right base.: "..unit.name)
                                        print("ATTENTION ") os.execute 'pause'
                                    end

                                    if unit.base and db_airbases[unit.base] and db_airbases[unit.base].x and not db_airbases[unit.base].humainOnly then
                                        local distance = math.sqrt(math.pow(pilot.pos.x -  db_airbases[unit.base].x, 2) + math.pow(pilot.pos.y -  db_airbases[unit.base].y, 2))
                                        if distance <= selectedDistance then
                                            selectedDistance = distance
                                            selectedUnitName = unit.name

                                        end
                                    end
                                end
                            end
                        end
                    end
                end
                -- if selectedUnitName ~= "" then
                    pilot.selectedUnitSAR = selectedUnitName
                -- end

            end
        end
    end
end

-- Supprime de oob_ground ET de camp_ZoneSAR les ejectedPilot capturés ou sauvés
if camp_ZoneSAR then
    for zone_sideName, sideTab in pairs(camp_ZoneSAR) do
        for zoneName, zone in pairs(sideTab) do
            -- Parcours à l'envers pour supprimer sans bug d'index
            for pilotN = #zone, 1, -1 do
                local pilot = zone[pilotN]
                if pilot.status == "rescued" or pilot.status == "POW" or pilot.status == "error" or pilot.status == "dead" then
                    local result, resultTarget = deleteSoldierAliasPilot(pilot)
                    -- if not result and not resultTarget and Debug.debug then
                    --     print("DcUS GG (rescued or POW) Unable to delete this pilot "..pilot.status.." // "..tostring(pilot.name))
                    -- end

                    if Debug.debug then
                        print("DcUS remove ejectedPilot from UpdateSAR "..pilot.name.." status: "..tostring(pilot.status).." Reason?: "..tostring(pilot.reason))
                        -- _affiche(pilot, "pilot: ")
                    end

                    local days = daysSince(pilot)
                    local reason = pilot.reason or (pilot.status == "dead" and "mort signalee par le jeu" or "statut recu sans motif")
                    journal("SORTIE : "..pilotText(pilot, days).." | "..tostring(pilot.status).." : "..tostring(reason))
                    camp.ejectedKnown[tostring(pilot.name)] = "sorti : "..tostring(pilot.status)

                    -- Suppression du pilote dans camp_ZoneSAR
                    table.remove(zone, pilotN)

                    
                    -- Supprimer la zone si elle est vide
                    if not next(zone) then
                        if Debug.debug then
                            print("DcUS GH Supprimer la zone si elle est vide zoneName "..tostring(zoneName))
                        end
                       
                        sideTab[zoneName] = nil

                    end

                end
            end
        end
    end
end


--mis à jour des status des pilotes ejecté en fonction de leur récuperation
-- SAR = {
-- 	helicopter = {
-- 		[1] = "machprout",
-- 		[2] = "machprout2",
-- 	},
-- 	pilotEjected = {
-- 		[1] = {
-- 			name = "ejected1",
-- 			smokeTiming = 0,
-- 			embarked = false,
-- 			embarkAndSafe = false,
-- 		},
-- 		[2] = {
-- 			name = "ejected2",
-- 			smokeTiming = 0,
-- 			embarked = false,
-- 			embarkAndSafe = false,
-- 		},
-- 	}
-- }
--mis à jour des status des pilotes ejecté en fonction de leur récuperation
-- if camp.SAR and camp.SAR.pilotEjected then
--     for N_Pilot, uPilot in ipairs(camp.SAR.pilotEjected) do

--         if uPilot.embarked then 

--             if camp_ZoneSAR and camp_ZoneSAR ~= nil then
--                 for sideName, sideSAR in pairs(camp_ZoneSAR) do
--                     for ZoneName, zone in pairs(sideSAR) do
--                         for Nelement, element in ipairs(zone) do
--                             -- if element.name == uPilot.name and element.status == "MIA" then
--                             if element.name == uPilot.name and element.status == "EVAC_possible" then


--                                 if uPilot.embarkAndSafe then 
--                                     element.status = "OK"
--                                 else
--                                     element.status = "KIA"
--                                 end
--                             end
--                         end
--                     end
--                 end
--             end
--         end
--     end
-- end

camp.SAR = {}
camp.SAR.pilotEjected = {}

-- if not camp.SAR then camp.SAR = {} end
-- camp.SAR.pilotEjected = {}

--creation table de la liste des pilote ejecté à utiliser dans le game DC_StaticAircraft
--UTIL pour calculer en temps réel la distance séparant ces pilotes des helico pour déclencher le fumigene
if camp_ZoneSAR and camp_ZoneSAR ~= nil then   -- and camp_ZoneSAR.blue ????
    for zone_sideName, sideTab in pairs(camp_ZoneSAR) do
        for zoneName, zone in pairs(sideTab) do
            for pilotN, pilot in ipairs(zone) do

				-- land.pos.surfaceType 
				-- LAND             1
				-- SHALLOW_WATER    2
				-- WATER            3 
				-- ROAD             4
				-- RUNWAY           5

                -- supprime d'abord le soldat existant, pour actualiser sa position et son status
                local result = deleteAliasPilotInOobGround(pilot)
                    if not result then
                        -- print("DcUS GG (maj) aliasPilot cannot be found and deleted in oob_ground "..tostring(pilot.name))
                    else
                    --    print("DcUS GG Deleted pilot: "..tostring(result))
                    end

                -- print("DcUS G1 (maj) pilot.status "..pilot.status.." // "..tostring(pilot.name))

                if pilot.status == "EVAC_possible" and pilot.pos.surfaceType ~= 5  then --RUNWAY           5

                    local addPilot = pilot
                    -- addPilot.smokeTiming = 0
                    addPilot.embarked = false
                    addPilot.embarkAndSafe = false
                    addPilot.landingPossible = pilot.landingPossible
                    addPilot.inTheEnemyCamp = pilot.inTheEnemyCamp
                    addPilot.radio_on  = false
                    addPilot.radio_start = 0
                    pilot.MGRS_Chute_10KM = pilot.MGRS_Chute_10KM or nil

                    table.insert(camp.SAR.pilotEjected, addPilot)

                    --ne spawn pas dans l'eau (pas encore)
                    -- if pilot.pos.surfaceType ~= 3 then
                        addSoldierAliasPilot(pilot)
                    -- end
                end
           end
        end
    end
end


camp.SAR.alertSAR = {
		["blue"] = {
			base = {},
			assigned = {},
		},
		["red"] = {
			base = {},
			assigned = {},
		},
	}
camp.SAR.Flag = 600

-- if camp_ZoneSAR then
-- 	local ZoneSAR_str = "camp_ZoneSAR = " .. TableSerialization(camp_ZoneSAR, 0)					--make a string
-- 	local ZoneSARFile = io.open("Debug/camp_ZoneSAR_B.lua", "w")										--open ZoneSAR file
-- 	ZoneSARFile:write(ZoneSAR_str)																	--save new data
-- 	ZoneSARFile:close()
-- end


if Debug.debug then
	local camp_str = "camp_ZoneSAR = " .. TableSerialization(camp_ZoneSAR, 0)
	local campFile = io.open("Debug/camp_ZoneSAR_UpdateSAR.lua", "w") or error("Échec d'ouverture du fichier camp_ZoneSAR")
	campFile:write(camp_str)
	campFile:close()
end

saveJournal()
EjectedPilotJournal = nil



