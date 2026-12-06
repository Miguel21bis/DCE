--To generate a flight route from base to target, evading as much threats as possible
--Returns route points, route lenght and route threat level (unavoided threats)
--Initiated by Main_NextMission.lua
-------------------------------------------------------------------------------------------------------
-- 3.0.1 : reprend les changements 2.9.2 dans la version découpée
-- 3.0.0 : découpage en 5 fichiers dans ATO_RouteGenerator\
-- 2.9.2 : escortes hélicos : point avant atterrissage jamais au dela du dernier point ; escorte de Transport :
--         Split proche de la base et attente à 2 km de la destination (escortes avions inchangées)
-- 2.9.1 : - menaces sol : une entrée distincte par altitude (portée / niveau croisière et attaque ne s'écrasent plus)
--         - EWR non dupliqués si altitude de croisière = altitude d'attaque
--         - recherche de chemin : la liste des points n'est plus partagée entre branches ; route basse volée basse (frappes)
--         - altitude de croisière arrondie à 500 m (contexte de menaces réutilisé)
--         - évaluation des menaces : une seule liste par segment, segments hauts pris en compte
--         - points de descente / montée limités à leur segment (trace Debug/RouteGen.log)
--         - escortes : point Assemble côté package, index décalé corrigé, plus de retour en arrière après la jonction
-- 2.9.0 : - hélicoptères : seuil de survol de la cible abaissé (heliOverflyLimit), Egress plus proche,
--           Egress à 90 deg fixe (pas de balayage 5 deg), distance allongée jusqu'à sortir de la menace de la cible
--           et ne plus repasser sur elle,
--           points Assemble / Join / Split moins loin de la base (constantes heli* ci-dessous)
--         - ancien relevé d'altitude hélico (AltiHelicoMap / createPolyAltiHelico) retiré : ne tournait jamais
--         - PERF : contexte de menaces partagé entre les appels (caches conservés d'un GetRoute à l'autre),
--           clés de cache numériques, rejet rapide par boîte englobante, pas de copie de tables à chaque lecture
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["ATO_RouteGenerator.lua"] = "3.0.1"
-------------------------------------------------------------------------------------------------------

if Debug.debug then
	print("START ATO_RouteGenerator.lua "..versionDCE["ATO_RouteGenerator.lua"].." =-=-=-=-=-=-=-=-=-=-=-=-=-=-=")
end

RouteGen = {}		--fonctions et réglages partagés entre les fichiers ATO_RG_

--L'ORDRE COMPTE : chaque fichier utilise ce que les précédents ont mis dans RouteGen.
Include("ATO_RouteGenerator/ATO_RG_10_Threats.lua")		--réglages, contexte de menaces, caches, menaces par segment
Include("ATO_RouteGenerator/ATO_RG_20_Path.lua")		--recherche de chemin (contournement des menaces)
Include("ATO_RouteGenerator/ATO_RG_30_Strike.lua")		--routes d'attaque : IP, Attack, Egress, descente / montée
Include("ATO_RouteGenerator/ATO_RG_40_Route.lua")		--GetRoute : autres tâches, bordures, menaces de la route
Include("ATO_RouteGenerator/ATO_RG_50_Escort.lua")		--GetEscortRoute
