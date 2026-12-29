


-- Fonction pour convertir les degrés en radians
function deg_to_rad(deg)
    return deg * (math.pi / 180)
end

-- Fonction pour convertir les radians en degrés
function rad_to_deg(rad)
    return rad * (180 / math.pi)
end



-- Fonction pour convertir les degrés en radians
function toRadians(degrees)
    return degrees * math.pi / 180
end

-- Fonction pour convertir les radians en degrés
function toDegrees(radians)
    return radians * 180 / math.pi
end

-- Implémentation de atan2 manuelle
function atan2(y, x)
    if x > 0 then
        return math.atan(y / x)
    elseif x < 0 and y >= 0 then
        return math.atan(y / x) + math.pi
    elseif x < 0 and y < 0 then
        return math.atan(y / x) - math.pi
    elseif x == 0 and y > 0 then
        return math.pi / 2
    elseif x == 0 and y < 0 then
        return -math.pi / 2
    else
        return 0
    end
end


--function to return heading between two vector2 points
-- return une valeur en degré par rapport au nord géographique (pas le cercle trigonometrique)
function GetHeadingDegre(p1, p2, debug)

	if debug then
		if not p1 or not p1.x or not p1.y then
			_affiche(debug, "debug p1 GetHeading")
		end
		if not p2 or not p2.x or not p2.y then
			_affiche(debug, "debug p2 GetHeading")
		end
	end


	local deltax = p2.x - p1.x
	local deltay = p2.y - p1.y
	local result
	if (deltax > 0) and (deltay == 0) then
		result =  0
	elseif (deltax > 0) and (deltay > 0) then
		result =  math.deg(math.atan(deltay / deltax))
	elseif (deltax == 0) and (deltay > 0) then
		result =  90
	elseif (deltax < 0) and (deltay > 0) then
		result =  90 - math.deg(math.atan(deltax / deltay))
	elseif (deltax < 0) and (deltay == 0) then
		result =  180
	elseif (deltax < 0) and (deltay < 0) then
		result =  180 + math.deg(math.atan(deltay / deltax))
	elseif (deltax == 0) and (deltay < 0) then
		result =  270
	elseif (deltax > 0) and (deltay < 0) then
		result =  270 - math.deg(math.atan(deltax / deltay))
	else
		result =  0
	end

	return result

end

--https://github.com/mrSkortch/MissionScriptingTools/releases
--- Returns heading of given unit.
-- @tparam Unit unit unit whose heading is returned.
-- @param rawHeading
-- @treturn number heading of the unit, in range
-- of 0 to 2*pi.
function GetHeadingByPos(unit)
	local unitpos = unit:getPosition()
	if unitpos then
		local Heading = math.atan2(unitpos.x.z, unitpos.x.x)
		if Heading < 0 then
			Heading = Heading + 2*math.pi	-- put heading in range of 0 to 2*pi
		end
		return Heading
	end
end

function HeadingDegToRad(angle)
	angle = angle % 360 							-- garde le reste de 360
	return angle * 0.0174532925				-- 0,0174532925
end


--function to return the angle between two headings
function GetDeltaHeading(h1, h2)
	local delta = h2 - h1
	if delta > 180 then
		delta = delta - 360
	elseif delta <= -180 then
		delta = delta + 360
	end
	return delta
end




--function to return distance between two vector2 points
-- PERF : GetDistance est appelée des millions de fois par le générateur de routes.
-- Les anciens chronomètres os.clock() (test de perf) ont été retirés : un appel système
-- par distance coûtait plus cher que le calcul lui-même. math.pow(x,2) remplacé par x*x
-- (math.pow n'existe plus en Lua 5.4). T_GetD / T_GetTD restent déclarés (UTIL_Functions) mais ne bougent plus.
function GetDistance(p1, p2)

	local x1, y1, x2, y2 = p1.x, p1.y, p2.x, p2.y

	if not x1 or not y1 then
		_affiche(p1, "p1")
	end

	if not x2 or not y2 then
		_affiche(p2, "p2")
	end

	local deltax = x2 - x1
	local deltay = y2 - y1

	return math.sqrt(deltax * deltax + deltay * deltay)
end




--function to return a new point offset from an initial point
function GetOffsetPoint(point, heading, distance, show)
	return {
		x = point.x + math.cos(math.rad(heading)) * distance,
		y = point.y + math.sin(math.rad(heading)) * distance
	}
end



-- Retourne la distance minimale entre un point (p3) et un segment (p1-p2),
-- afin d’évaluer rapidement si un trajet intersecte une zone de menace.
--https://www.geeksforgeeks.org/dsa/minimum-distance-from-a-point-to-the-line-segment-using-vectors/
-- Cette version utilise la projection vectorielle pour calculer la
-- distance minimale d’un point à un segment. Cela remplace les calculs
-- d’angles et de trigonométrie (atan2/sin) par une formule directe, ce
-- qui réduit fortement le coût CPU tout en donnant un résultat équivalent.
-- PERF : chronomètres os.clock() retirés (et la ligne "t_GetTD = T_GetTD + ..." qui n'accumulait rien : t minuscule).

function GetTangentDistance(p1, p2, p3)

    -- zone d\'exclusion en polygone (voir DC_Refpoints.lua)
    if p3.poly then return PolygonThreatDistance(p1, p2, p3) end

    local x1, y1 = p1.x, p1.y
    local x2, y2 = p2.x, p2.y
    local x3, y3 = p3.x, p3.y

    local dx = x2 - x1
    local dy = y2 - y1

    local len2 = dx * dx + dy * dy
    if len2 == 0 then
        -- p1 et p2 confondus : distance point à point
        return math.sqrt((x3 - x1) * (x3 - x1) + (y3 - y1) * (y3 - y1))
    end

    -- Projection du point p3 sur la droite p1-p2 (paramètre t)
    local t = ((x3 - x1) * dx + (y3 - y1) * dy) / len2

    if t < 0 then
        -- Projection avant p1
        return math.sqrt((x3 - x1) * (x3 - x1) + (y3 - y1) * (y3 - y1))
    elseif t > 1 then
        -- Projection après p2
        return math.sqrt((x3 - x2) * (x3 - x2) + (y3 - y2) * (y3 - y2))
    else
        -- Distance perpendiculaire au segment
        local projx = x1 + t * dx
        local projy = y1 + t * dy
        return math.sqrt((x3 - projx) * (x3 - projx) + (y3 - projy) * (y3 - projy))
    end
end


--function to return lenght of a line from p1 to p2 that is within a circle c with radius r
function GetTangentLenght(p1, p2, pc, r)
	local p1_pc = GetDistance(p1, pc)
	local p2_pc = GetDistance(p2, pc)
	local p1_p2 = GetDistance(p1, p2)

	if (p1.x == pc.x and p1.y == pc.y) or (p2.x == pc.x and p2.y == pc.y) then			--p1 or p2 are the center of the circle
		if p1_p2 > r then															--the other point is outside of the circle
			return r																--return the circle radius
		else																		--the other point is inside the cicle
			return p1_p2															--return distance from p1 to p2
		end
	elseif p1_pc < r and p2_pc < r then												--p1 and p2 are in circle
		return p1_p2																--return distance from p1 to p2
	elseif p1_pc < r then															--only p1 is in circle
		local p1_p2_heading = GetHeadingDegre(p1, p2)								--heading from p1 to p2
		local p1_pc_heading = GetHeadingDegre(p1, pc)								--heading from p1 to pc
		local alpha = math.abs(p1_p2_heading - p1_pc_heading)						--angle in deg		
		local a = r
		local b = p1_pc
		local beta = math.deg(math.asin(b * math.sin(math.rad(alpha)) / a))
		local gamma = 180 - alpha - beta
		local c = a * math.sin(math.rad(gamma)) / math.sin(math.rad(alpha))
		return math.abs(c)
	elseif p2_pc < r then															--only p2 is in circle
		local p2_p1_heading = GetHeadingDegre(p2, p1)								--heading from p2 to p1
		local p2_pc_heading = GetHeadingDegre(p2, pc)								--heading from p2 to pc
		local alpha = math.abs(p2_p1_heading - p2_pc_heading)						--angle in deg		
		local a = r
		local b = p2_pc
		local beta = math.deg(math.asin(b * math.sin(math.rad(alpha)) / a))
		local gamma = 180 - alpha - beta
		local c = a * math.sin(math.rad(gamma)) / math.sin(math.rad(alpha))
		return math.abs(c)
	else																			--neither p1 or p2 is in circle
		local t = GetTangentDistance(p1, p2, pc)
		return 2 * math.sqrt(r * r - t * t)
	end
end


--function to check if point is in polygon
--function repris de Mbot dans DC_NavalEnvironment
function CheckPointInPolygonINIT(point, poly)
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

--https://stackoverflow.com/questions/31730923/check-if-point-lies-in-polygon-lua
function CheckPointInPolygon(point, polygon, show)
    local oddNodes = false
    local j = #polygon
    for i = 1, #polygon do

        if (polygon[i].y < point.y
		and polygon[j].y >= point.y
		or polygon[j].y < point.y
		and polygon[i].y >= point.y) then
            if (polygon[i].x + ( point.y - polygon[i].y ) / (polygon[j].y - polygon[i].y) * (polygon[j].x - polygon[i].x) < point.x) then
                oddNodes = not oddNodes;
            end
        end
        j = i;
    end
    return oddNodes
end

