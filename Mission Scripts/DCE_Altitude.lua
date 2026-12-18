-- DCE_Altitude.lua
-- Adapte l'altitude des helicos aux chaines montagneuses (Custom_Altitude).
-- Fichier initie par MAIN_NextMission (DOIT etre charge APRES DCE_Util_Common.lua).
-- Appele par nom depuis les waypoints "Script" injectes par DCE_CustomTasksScript.lua
-- (Custom_AddWptSAR, Custom_SAR) et par DCE_SAR.lua.
-- Dependances (globales) : LastInjectFlightPlan, MissGroupByName, Deepcopy, GetOffsetPoint,
--                          GetHeading, TableSerialization, campL, PathDCE
-- Etape 1 : deplacement depuis DCE_CustomTasksScript.lua (ancien algo inchange).
-- Etape 2 (1.1.0) : mesure (PERF, ROUTE_IN, PLAN_OLD, TLM) + calcul "SHADOW" du nouvel algo, sans effet sur les vols.
-- Etape 3 (1.2.0) : le nouvel algo INJECTE le plan de vol (DCE_ALTI.MODE = "NEW", defaut), avec demi-tour si l'objectif depasse le
--                   plafond du type, plans injectes par morceaux (limite 75 waypoints) et repli sur l'ancien algo en cas de probleme.
--                   Voir DCE_ALTI.MODE.
-- Etape 4 (1.3.0) : la grille de relief est lue sur disque (Saved Games\DCS\Mods\tech\DCE\ScriptsMod.NG\DATA\DCE_ReliefData_<theatre>.lua),
--                   donc plus d'injection dans le .miz (repli : table deja chargee par l'ancienne injection). Controle au demarrage
--                   (START, RELIEF_OK / RELIEF_ABSENT / RELIEF_ERREUR + message a l'ecran), BILAN periodique, ALERTE_SOL, PERTE, FIN_GROUPE.
-- 1.3.1 : groupe present des t=0 (ex. CSAR en vol) : si MissGroupByName n'est pas encore construit, Custom_Altitude est reporte
--         de 1 s (5 fois max, log REPORT). Lecture de la route protegee (log ERREUR au lieu d'une erreur Lua).
-- 1.4.0 : plus de route par le bord de la carte. La grille DCE_ReliefData_<theatre>.lua marque "ff" (interdit) les cellules hors du terrain
--         reel + une bande de 10 km : la recherche de chemin (A*) n'y entre jamais. Si la grille n'a aucune cellule ff (ancien fichier),
--         START/RELIEF_OK indique bord=NON et une ligne BORD_ABSENT est ecrite dans dcs.log.
--         Mode production : DCE_ALTI.PROD = true (journal dedie, telemetrie, BILAN et message ecran coupes ; dcs.log ne recoit plus que
--         ERREUR, NEW_HORS (demi-tours), NEW_SKIP, NEW_REPLI, REPORT, START, RELIEF_*, BORD_ABSENT).
-- 1.4.1 : plus AUCUNE limite d'altitude par type d'helicoptere (plafonds retires : AltiMaxHeli vide, "cap" retire de DCE_ALTI_PROFIL).
--         Plus de demi-tour pour cause de plafond, la recherche de chemin ne refuse plus de cellule pour son altitude.
--         Les plafonds (par type et par chargement) seront fournis plus tard par ScriptsMod ; "cap" peut alors etre remis dans le profil.
-- 1.4.2 : route de retour sans point de depart (CSAR apres ramassage) : le point de depart est ajoute pour que le plan couvre le 1er troncon.
-- 1.5.0 : ANCIEN ALGORITHME SUPPRIME (Custom_Altitude_Old, SHADOW, OLD, Hook2). Custom_Altitude -> DCE_ALTI_Prepare -> nouvel algo.
--         Si le nouvel algo ne peut pas agir : route conservee (NEW_SKIP / NEW_REPLI / ERREUR). MODE = "NEW" ou "OFF".
--         Profils de montee (vz) etendus a 4000 et 5000 m (valeurs extrapolees prudentes).
-- 1.5.1 : (a) groupe cree en vol (point "Spawn") : si aucune unite n'est encore active, Custom_Altitude retente toutes les secondes
--         (10 fois max, log REPORT, puis NEW_SKIP). (b) numero d'appel par groupe : un plan dont le calcul se termine apres le lancement
--         d'un appel plus recent est abandonne (log NEW_SKIP "plan perime") ; evite qu'un retour direct ecrase un detour (CSAR 2e pilote).
-- 1.5.2-diag : VERSION DE MESURE, aucun changement de comportement des vols. DCE_ALTI.PERF_DIAG = true (defaut) ajoute des lignes
--         DIAG dans dcs.log : (a) etapes de reliefInit (dofile avec son message d'erreur, controle, test terrain, bord) pour trouver
--         d'ou viennent les 7,5 s de "lecture" ; (b) a la fin de chaque plan : nombre, duree totale, duree max et nb de lenteurs des
--         appels land.getHeight, cout du decodage des lignes de la grille, duree du tick le plus long, temps par phase.
--         Mettre DCE_ALTI.PERF_DIAG = false pour couper les mesures.
-- 1.5.4 : esquive des tirs. A chaque injection d'un morceau de plan, REACTION_ON_THREAT = EVADE_FIRE est applique au controleur du groupe
--         ET a celui de chaque unite (le controleur d'une unite n'herite pas des options du groupe). DCE_ALTI.EVADE = false pour couper.
-- 1.5.3 : journal lie au mode debug. DCE_ALTI.PROD n'est plus fige a true : non renseigne, il vaut (not campL.debug), decide UNE fois
--         au premier appel (Custom_Altitude ou DCE_ALTI_Start), car campL peut ne pas exister au chargement du fichier.
--         campL.debug vrai  -> journal complet (ROUTE_IN, NEW_WPT, TLM, BILAN...) ; sinon mode production comme avant.
--         Le journal dedie s'ecrit dans PathDCE\Debug_InGame\DCE_ALTI_<date>_<heure>.log (dossier cree si besoin ; repli Logs\ si
--         l'ouverture echoue). Reglage : DCE_ALTI.DEBUG_DIR. DCE_ALTI.PROD = true ou false force le mode quel que soit campL.debug.
-- 1.5.5 : (a) point de depart : le 1er waypoint restant n'est plus ECRASE par la position de l'helico quand il est loin (> DCE_ALTI.DEPART_DIST)
--         et devant lui : la position est AJOUTEE en tete (point DCE_ALTI_DEPART, sans tache ni lien de base). Le waypoint est donc garde
--         (ex. retour CSAR : le point Split n'est plus perdu, plus de retour en ligne droite vers la base). Si le point est proche ou deja
--         derriere l'helico, ou sans numero de tag, il est remplace comme avant. Ligne ROUTE_IN : champ depart=insere/remplace.
--         (b) DCE_ALTI_Prepare : la route lue dans MissGroupByName est maintenant COPIEE (Deepcopy). Avant, elle etait modifiee sur place
--         (points retires) : au 2e appel du meme groupe, les numeros de tag tombaient sur la mauvaise route (Join saute, log du 03/12).
-- 1.5.6 : evitement des menaces sol-air. La recherche de chemin (A*) ajoute un COUT aux cellules couvertes par les SAM et AAA ennemis
--         (campL.groundthreats[camp ennemi], classes SAM et AAA, portee x MENACE_FACTOR plafonnee a MENACE_RMAX). Un cout, pas une
--         interdiction : le pilote a recuperer peut etre dans une zone, il reste atteignable. Les AvoidanceZone (avions) sont ignorees.
--         Coupe par DCE_ALTI.MENACES = false. Si campL.groundthreats est absent ou invalide : comportement identique a la 1.5.5.
--         Ligne de journal NEW_MENACES (mode debug seulement).
-- 1.5.7 : tout SAM est une zone dangereuse pour un helico (un site SAM est presque toujours escorte par de l'AAA ou des MANPADS), quel que
--         soit son type. Rayon d'un SAM = sa portee x MENACE_FACTOR, ramenee entre MENACE_SAM_RMIN et MENACE_SAM_RMAX (un Strela court est
--         agrandi, un SA-5 ou un S-300 est reduit). Une entree SAM sans portee compte quand meme (rayon minimum). Les AAA gardent leur
--         portee (plafond MENACE_RMAX). Poids plus fort (MENACE_W 4 -> 10, MENACE_CAP 8 -> 25) : avec l'ancien poids le detour coutait plus
--         cher que la traversee et la route restait quasi droite (log SAR 1 du 12/12 : helico abattu par un Osa a 7 km du pilote).
--         Lignes de suivi CustomAlti F / F2 / G5 / G6 / G7 : ecrites seulement en mode debug (campL.debug).
-- 1.5.8 : ALERTE_SOL : plus d'alerte au-dessus de l'eau (vol bas normal en mer), et une seule alerte par passage sous ALERT_AGL
--         (rearmee quand l'helico remonte au-dessus de ALERT_AGL + 10 m) au lieu d'une ligne toutes les 30 s.
--         PERTE : un groupe qui disparait EN VOL (dernier etat : plus de 5 m sol ou plus de 5 m/s) compte comme une perte
--         (avant : helico seul abattu = FIN_GROUPE sans PERTE, BILAN pertes=0).
-------------------------------------------------------------------------------------------------------
if not versionDCE then versionDCE = {} end
versionDCE["Mission Scripts/DCE_Altitude.lua"] = "1.5.8"
-------------------------------------------------------------------------------------------------------

env.info("DCE START LOADING DCE_Altitude.lua " .. tostring(versionDCE["Mission Scripts/DCE_Altitude.lua"]))

----------------------------------------------------------------------------------------------------
------------------------------------- Custom_Altitude task -----------------------------------------
----------------------------------------------------------------------------------------------------
-- cache global du relief pour eviter les appels repetes a land.getHeight
TerrainHeightCache = {}

TerrainStats_N = TerrainStats_N or 0
TerrainStats_Cache_N = TerrainStats_Cache_N or 0

-- retourne l'altitude terrain avec mise en cache (precision par pas de 50m)
-- pourquoi: evite des milliers d'appels couteux a land.getHeight
function GetTerrainHeightCached(arg_x, arg_y)
	local qx = math.floor(arg_x / 50)
	local qy = math.floor(arg_y / 50)
	local key = qx .. "_" .. qy

	local cached = TerrainHeightCache[key]
	if cached then
		TerrainStats_Cache_N = TerrainStats_Cache_N + 1
		return cached
	end

	local h = land.getHeight({ x = arg_x, y = arg_y })
    TerrainHeightCache[key] = h

    TerrainStats_N = TerrainStats_N + 1

	return h
end




-- =========================================
-- Cache terrain LOCAL Custom_Altitude
-- Pourquoi : réduire drastiquement les appels land.getHeight
-- Résolution volontairement grossière (hélico)
-- =========================================
-- local terrainCache = {}
-- local terrainCellSize = 100  -- mètres (50–150 ok pour hélico)

-- local function getTerrainCachedLocal(x, y)
-- 	local cx = math.floor(x / terrainCellSize)
-- 	local cy = math.floor(y / terrainCellSize)
-- 	local key = cx .. ":" .. cy

-- 	if terrainCache[key] then
-- 		TerrainStats_Cache_N = TerrainStats_Cache_N + 1
-- 		return terrainCache[key]
-- 	end

-- 	local h = land.getHeight({ x = x, y = y })
-- 	terrainCache[key] = h
-- 	return h
-- end

-- plafonds par type retires (v1.4.1) : table vide = aucune limite, l'ancien algo ne cherche plus de vallee pour cause de plafond.
-- ScriptsMod fournira plus tard les plafonds par type et par chargement.
AltiMaxHeli = {}




------------------------------------------------------------------------------------------------------
-- DCE_ALTI : nouvel algorithme (grille 1 km + sondes en long) et injection du plan de vol
--
-- DCE_ALTI.MODE = "NEW"    : le plan est calcule (etale sur plusieurs ticks) puis INJECTE dans le vol.
--                            Si le calcul echoue ou si la grille du theatre manque : la route en cours est conservee (v1.5.0 :
--                            l'ancien algorithme est supprime).
-- DCE_ALTI.MODE = "OFF"    : aucune route modifiee (journal et telemetrie seuls).
-- DCE_ALTI.NEW_TYPES = nil (tous les types) ou { ["Mi-24P"] = true, ... } pour limiter le nouvel algo a certains types.
--
-- Objectif hors plafond du type (sol + degagement minimal > plafond) : l'helico va aussi loin que possible, fait demi-tour
-- (waypoint DCE_ALTI_DEMITOUR) puis rentre directement au DERNIER waypoint de la route (la base ; au pire, retour au point
-- de depart). Les waypoints sautes et leurs taches sont perdus : ils sont listes dans NEW_PLAN (champ saut=).
--
-- Journal dedie (mode debug : campL.debug vrai) : <PathDCE>\Debug_InGame\DCE_ALTI_<date>_<heure>.log
--   (repli : Saved Games\<serveur>\Logs\ si le dossier ne peut pas etre ecrit). Envoyer ce fichier pour analyse.
--   PERF      cout de l'appel (ms)
--   ROUTE_IN  route recue (avant modification) ; depart=insere (position ajoutee en tete) ou remplace (1er point ecrase)
--   NEW_LEG   une ligne par jambe longue : A*, cellules explorees, ms, ECHEC ou APPROCHE (objectif inatteignable)
--   NEW_HORS  objectif hors plafond : waypoint, sol, plafond, point de demi-tour
--   NEW_PLAN  resume du plan (waypoints, altitude max, AGL moyen, demi-tours, morceaux)
--   NEW_WPT   waypoints du plan : x;z;alt;type (O=origine, D=demi-tour, R=retour, I=intermediaire)
--   NEW_INJ   injection d'un morceau (nb de waypoints, position)
--   NEW_REPLI plan impossible : route en cours conservee (cause)
--   NEW_COUT  cout du calcul (ticks, ms CPU, duree en jeu)
--   NEW_MENACES (1.5.6) menaces SAM/AAA prises en compte : camp ennemi, nombre, cellules touchees, cout max
--   DIAG      (1.5.2-diag) mesures de temps : etapes de reliefInit, getHeight, decodage, ticks, phases
--   TLM       telemetrie de vol : t;groupe;type;x;z;sol;alt;vit.verticale;vit.sol;nb unites vivantes
--
-- A REGARDER EN PREMIER (tous les mots-cles commencent par DCE_ALTI dans le journal, et aussi dans dcs.log) :
--   START       3 s apres le chargement : version, mode, theatre
--   RELIEF_OK   la grille est lue ET verifiee contre le vrai terrain (test = N cellules comparees a land.getHeight)
--   RELIEF_ABSENT / RELIEF_ERREUR   grille introuvable ou qui ne correspond pas au terrain : AUCUNE protection du relief (arreter la mission)
--   BILAN       toutes les 5 min : appels, plans, replis, skips, erreurs, alertes, pertes, hauteur sol mini vue
--   ALERTE_SOL  un helico en vol rapide sous DCE_ALTI.ALERT_AGL m de hauteur sol, hors de l'eau (1 ligne par passage sous la limite)
--   PERTE       une unite du groupe a disparu (ou le groupe entier, en vol) : dernier etat connu et cause probable (SOL? ou COMBAT/AUTRE?, indicatif)
--   FIN_GROUPE  le groupe n'existe plus (detruit, pose puis retire...) : dernier etat connu
------------------------------------------------------------------------------------------------------

if not DCE_ALTI then DCE_ALTI = {} end
local function dflt(k, v) if DCE_ALTI[k] == nil then DCE_ALTI[k] = v end end
dflt("MODE", "NEW")         -- "NEW" ou "OFF"
dflt("LOG", true)           -- journalise route recue, plan, perfs
dflt("LOG_FILE", true)      -- journal dedie DCE_ALTI_<date>.log (false = tout dans dcs.log)
dflt("DEBUG_DIR", "Debug_InGame")   -- v1.5.3 : sous-dossier de PathDCE qui recoit le journal dedie (cree si besoin)
dflt("EVADE", true)         -- v1.5.4 : esquive des tirs (REACTION_ON_THREAT = EVADE_FIRE) a chaque injection
dflt("LOG_PROFIL", false)   -- journalise sol/plancher le long de la trajectoire (lignes PROFIL, volumineuses)
dflt("TLM", true)           -- telemetrie de vol
dflt("TLM_PERIOD", 5)       -- secondes entre deux lignes TLM par groupe
dflt("TLM_MAX_S", 10800)    -- arret de la telemetrie d'un groupe apres ce delai (s)
dflt("W_EXPO", 2)           -- poids d'exposition de la recherche (0 = chemin le plus court)
dflt("MARGE", 150)          -- marge au-dessus du relief (m)
dflt("CLEAR_MIN", 60)       -- degagement minimal tolere quand sol + marge depasse le plafond (m) ; en dessous : demi-tour
dflt("PROBE_STEP", 250)     -- pas des sondes en long (m)
dflt("PROBE_LAT", 100)      -- decalage lateral des sondes (m)
dflt("DP_TOL", 300)         -- tolerance de simplification de la trajectoire (m)
dflt("LEG_MAX", 5000)       -- longueur maximale d'un troncon (m)
dflt("DH_LEG", 150)         -- ecart d'altitude tolere entre le profil et le palier d'un troncon (m)
dflt("BUDGET", 0.008)       -- secondes de calcul maximum par tranche (le calcul est etale sur plusieurs ticks)
dflt("VZ_FACTOR", 0.8)      -- coefficient de prudence sur les taux de montee du tableau
dflt("VDOWN", 5.0)          -- taux de descente suppose (m/s) pour les types sans valeur "vd" dans DCE_ALTI_PROFIL
dflt("SPEED_DEFAUT", 60)    -- vitesse sol supposee si la route n'en donne pas (m/s)
dflt("ASTAR_MIN_DIST", 3000)    -- jambes plus courtes : ligne droite (m)
dflt("ASTAR_MAX_EXP", 120000)   -- cellules explorees au maximum par recherche
dflt("ASTAR_CORR", 2.0)         -- couloir de recherche : detour maximal = CORR x distance directe + 10 km
dflt("CHUNK_MAX", 68)       -- au-dela de ce nombre de waypoints, le plan est injecte par morceaux (limite DCS : 75)
dflt("CHUNK_WPT", 60)       -- taille visee d'un morceau
dflt("TRAIL", false)        -- true : formation en file indienne (trail) a partir du 2e waypoint du plan
dflt("SCREEN", true)        -- message a l'ecran 3 s apres le chargement (version, mode, etat du relief) ; false = journal seul
-- DCE_ALTI.RELIEF_DIR : dossier du fichier de relief ; non defini = Saved Games\DCS\Mods\tech\DCE\ScriptsMod.NG\DATA\
dflt("RELIEF_TEST_N", 30)   -- nombre de cellules de la grille verifiees contre le vrai terrain au demarrage
dflt("BILAN_PERIOD", 300)   -- secondes entre deux lignes BILAN (0 = aucune)
dflt("ALERT_AGL", 20)       -- hauteur sol (m) sous laquelle une ALERTE_SOL est journalisee
dflt("PERF_DIAG", false)     -- v1.5.2-diag : lignes DIAG (mesures de temps) dans dcs.log ; false = aucune mesure
dflt("DEPART_DIST", 1000)   -- v1.5.5 : 1er waypoint restant a plus de cette distance (m) et devant l'helico : position ajoutee en tete
-- v1.5.6 : evitement des menaces sol-air (SAM, AAA ennemis de campL.groundthreats)
dflt("MENACES", true)           -- false = aucun evitement (comportement de la 1.5.5)
dflt("MENACE_W", 10)            -- cout ajoute a une cellule au centre d'une menace (une cellule libre coute environ 1 a 2) ; decroit lineairement jusqu'au bord
dflt("MENACE_CAP", 25)          -- cout maximal ajoute a une cellule (plusieurs menaces qui se recouvrent)
dflt("MENACE_FACTOR", 1.0)      -- coefficient applique a la portee de chaque menace
dflt("MENACE_RMAX", 15000)      -- AAA : portee maximale prise en compte (m)
dflt("MENACE_SAM_RMIN", 6000)   -- v1.5.7 SAM : rayon minimal (m) = zone de l'escorte (AAA, MANPADS) meme pour un SAM de courte portee
dflt("MENACE_SAM_RMAX", 12000)  -- v1.5.7 SAM : rayon maximal (m) : un helico bas n'est pas vu par un radar a 35 km

-- v1.5.3 : mode production / debug.
-- DCE_ALTI.PROD non renseigne : automatique, PROD = (not campL.debug), decide une seule fois quand campL existe.
-- DCE_ALTI.PROD = true / false : force le mode, campL.debug est ignore.
-- Mode production : journal dedie, telemetrie, BILAN et message ecran coupes (dcs.log ne recoit que les lignes PROD_TAGS).
-- En attendant la decision (campL pas encore la), on reste en mode production : silencieux.
local verbose = {   -- reglages du mode debug (valeurs des dflt ci-dessus, eventuellement changees avant le chargement)
	LOG = DCE_ALTI.LOG, LOG_FILE = DCE_ALTI.LOG_FILE, LOG_PROFIL = DCE_ALTI.LOG_PROFIL,
	TLM = DCE_ALTI.TLM, SCREEN = DCE_ALTI.SCREEN, BILAN_PERIOD = DCE_ALTI.BILAN_PERIOD,
}
local prodPending = (DCE_ALTI.PROD == nil)

local function applyProd(p)
	DCE_ALTI.PROD = p
	if p then
		DCE_ALTI.LOG = false
		DCE_ALTI.LOG_FILE = false
		DCE_ALTI.LOG_PROFIL = false
		DCE_ALTI.TLM = false
		DCE_ALTI.SCREEN = false
		DCE_ALTI.BILAN_PERIOD = 0
	else
		for k, v in pairs(verbose) do DCE_ALTI[k] = v end
	end
end

local function resolveProd()
	if not prodPending then return end
	if not campL then return end            -- campL pas encore charge : on reessaiera au prochain appel
	prodPending = false
	applyProd(not campL.debug)
end

applyProd(prodPending or DCE_ALTI.PROD)     -- etat de depart : production tant que rien n'est decide

-- Profil par type : taux de montee (m/s) a 0, 1000, 2000, 3000, 4000, 5000 m, taux de descente "vd" (m/s).
-- Valeurs a 4000 et 5000 m : EXTRAPOLEES (prudentes), a remplacer par la table du ScriptsMod (type + chargement).
-- Mi-24 et SA342 : calcules sur la telemetrie des vols du 21/11/2026 (p90 montee, p10 descente, moins une marge).
-- Autres types : tableau fourni, NON verifie en jeu.
DCE_ALTI_PROFIL = {
	["UH-1H"]         = { vz = { 8.0, 6.2, 4.3, 2.2, 1.0, 1.0 } },
	["AH-64D"]        = { vz = { 12.0, 9.8, 7.4, 4.8, 2.2, 1.0 } },
	["AH-64D_BLK_II"] = { vz = { 12.0, 9.8, 7.4, 4.8, 2.2, 1.0 } },
	["SH-3D"]         = { vz = { 8.0, 6.0, 4.0, 2.0, 1.0, 1.0 } },
	["SA342M"]        = { vz = { 8.0, 8.0, 6.0, 4.0, 2.0, 1.0 }, vd = 4.0 },
	["SA342L"]        = { vz = { 8.0, 8.0, 6.0, 4.0, 2.0, 1.0 }, vd = 4.0 },
	["SA342Minigun"]  = { vz = { 8.0, 8.0, 6.0, 4.0, 2.0, 1.0 }, vd = 4.0 },
	["Mi-8MT"]        = { vz = { 9.0, 7.5, 5.8, 3.8, 2.0, 1.0 } },
	["Mi-24P"]        = { vz = { 16.0, 16.0, 15.0, 14.0, 10.0, 6.0 }, vd = 9.0 },
	["Mi-24V"]        = { vz = { 16.0, 16.0, 15.0, 14.0, 10.0, 6.0 }, vd = 9.0 },
	["Mi-26"]         = { vz = { 8.0, 6.0, 4.0, 2.0, 1.0, 1.0 } },
}
local PROFIL_DEFAUT = { vz = { 8.0, 6.0, 4.0, 2.0, 1.0, 1.0 } }
local PLAFOND_LIBRE = 99999    -- valeur de "cap" quand le profil n'en donne pas : aucune limite

DCE_ALTI_LAST = DCE_ALTI_LAST or {}
DCE_ALTI_PENDING = DCE_ALTI_PENDING or {}
local planCounter = 0

-- Journal dedie : un fichier par lancement de mission, <PathDCE>\Debug_InGame\DCE_ALTI_<date>_<heure>.log (sans pollution de dcs.log).
-- Repli : Logs\DCE_ALTI_<date>_<heure>.log si le dossier Debug_InGame ne peut pas etre utilise.
-- Seules les lignes courtes (ERREUR, PERF, NEW_SKIP, NEW_REPLI, NEW_COUT, FICHIER) sont aussi ecrites dans dcs.log.
-- Si io/lfs sont indisponibles ou si le fichier ne s'ouvre pas, TOUT repart dans dcs.log (lignes "DCE_ALTI|...").
local logFh = nil
local logTried = false
local LOG_COURTS = { ERREUR = true, PERF = true, NEW_SKIP = true, NEW_REPLI = true, NEW_COUT = true, FICHIER = true,
	START = true, RELIEF_OK = true, RELIEF_ABSENT = true, RELIEF_ERREUR = true, BILAN = true, ALERTE_SOL = true,
	PERTE = true, FIN_GROUPE = true, REPORT = true, BORD_ABSENT = true, DIAG = true }
-- en mode PROD, seules ces lignes sont ecrites (dans dcs.log)
local PROD_TAGS = { ERREUR = true, NEW_HORS = true, NEW_SKIP = true, NEW_REPLI = true, REPORT = true, START = true, RELIEF_OK = true,
	RELIEF_ABSENT = true, RELIEF_ERREUR = true, BORD_ABSENT = true }
local tagCount = {}         -- nombre de lignes ecrites par mot-cle (sert au BILAN)

local function logOpen()
	if not DCE_ALTI.LOG_FILE then return end      -- v1.5.3 : logTried reste faux, on reessaiera si le mode passe en debug
	logTried = true
	local ok, fh, name = pcall(function()
		if not (io and lfs and os and os.date) then return nil end
		local stamp = os.date("%Y%m%d_%H%M%S")
		-- 1) dossier Debug_InGame de la campagne (cree s'il n'existe pas ; lfs.mkdir est sans effet s'il existe deja)
		if PathDCE and DCE_ALTI.DEBUG_DIR and DCE_ALTI.DEBUG_DIR ~= "" then
			local dir = PathDCE .. DCE_ALTI.DEBUG_DIR .. "\\"
			lfs.mkdir(dir)
			local nm = dir .. "DCE_ALTI_" .. stamp .. ".log"
			local f = io.open(nm, "a")
			if f then return f, nm end
		end
		-- 2) repli : dossier Logs de Saved Games
		local nm = lfs.writedir() .. "Logs\\DCE_ALTI_" .. stamp .. ".log"
		return io.open(nm, "a"), nm
	end)
	if ok and fh then
		logFh = fh
		env.info("DCE_ALTI|FICHIER|" .. tostring(name))
		fh:write("DCE_ALTI|FICHIER|" .. tostring(name) .. "\n")
		fh:flush()
	else
		env.info("DCE_ALTI|FICHIER|impossible d'ouvrir le journal dedie : tout part dans dcs.log")
	end
end

local function dlog(tag, txt)
	resolveProd()
	tagCount[tag] = (tagCount[tag] or 0) + 1
	if DCE_ALTI.PROD and not PROD_TAGS[tag] then return end
	local line = "DCE_ALTI|" .. tag .. "|" .. txt
	if not logTried then logOpen() end
	if logFh then
		local ok = pcall(function()
			logFh:write(string.format("t=%.0f|", timer.getTime()) .. line .. "\n")
			logFh:flush()
		end)
		if not ok then logFh = nil end
		if LOG_COURTS[tag] or not logFh then env.info(line) end
	else
		env.info(line)
	end
end

-- taux de montee interpole selon l'altitude
local function vzAt(prof, h)
	local t = prof.vz
	local n = #t                      -- valeurs a 0, 1000, 2000 ... (n-1)*1000 m
	local top = (n - 1) * 1000
	local v
	if h <= 0 then
		v = t[1]
	elseif h >= top then
		v = math.max(1.0, t[n] - 1.5 * (h - top) / 1000)
	else
		local k = math.floor(h / 1000)
		local f = (h - k * 1000) / 1000
		v = t[k + 1] + (t[k + 2] - t[k + 1]) * f
	end
	return v * DCE_ALTI.VZ_FACTOR
end

-------------------------------------------------------------------------------------------------------
-- mesures de temps (v1.5.2-diag). curRun : compteurs du calcul (coroutine) en cours de reprise, nil hors calcul.
-- markT : debut du morceau de temps pas encore attribue a une phase. Aucun effet sur les vols.
-------------------------------------------------------------------------------------------------------
local curRun = nil
local markT = 0

-- change de phase : le temps ecoule depuis markT est attribue a la phase qui se termine
local function phaseSet(name)
	local r = curRun
	if r then
		local now = os.clock()
		r.ph[r.cur] = (r.ph[r.cur] or 0) + (now - markT)
		markT = now
		r.cur = name
	end
end

-- land.getHeight chronometre (seulement dans un calcul et si PERF_DIAG) : nombre, total, max, nb de lenteurs (> 5 ms)
local function timedHeight(x, z)
	local r = curRun
	if not r or not DCE_ALTI.PERF_DIAG then return land.getHeight({ x = x, y = z }) end
	local t = os.clock()
	local h = land.getHeight({ x = x, y = z })
	local dt = os.clock() - t
	r.ghN = r.ghN + 1
	r.ghSum = r.ghSum + dt
	if dt > r.ghMax then r.ghMax = dt end
	if dt > 0.005 then r.ghSlow = r.ghSlow + 1 end
	return h
end

-------------------------------------------------------------------------------------------------------
-- grille de relief du theatre : fichier DCE_ReliefData_<theatre>.lua lu sur disque (dossier DATA de ScriptsMod.NG),
-- jamais dans le .miz. Contenu : cell, q, x0, z0, nx, nz, rows (MAX par cellule), rowsMin (MIN, facultatif).
-------------------------------------------------------------------------------------------------------
local relief = nil          -- nil : pas encore cherche ; false : pas de grille utilisable pour ce theatre
local reliefStatus = { tag = "RELIEF_ABSENT", txt = "pas encore cherche" }   -- resume pour START / ecran

-- code hexa (0..255) d'une cellule d'un bloc de lignes (rows ou rowsMin), sans decoder la ligne entiere
local function reliefCode(src, i, j)
	return tonumber(string.sub(src[i], 2 * j + 1, 2 * j + 2), 16)
end

-- la table lue a-t-elle la bonne forme ? (nil si oui, sinon la raison)
local function reliefCheck(d)
	if type(d) ~= "table" then return "table absente" end
	for _, k in ipairs({ "cell", "q", "x0", "z0", "nx", "nz" }) do
		if type(d[k]) ~= "number" then return "champ manquant : " .. k end
	end
	if type(d.rows) ~= "table" or type(d.rows[0]) ~= "string" or type(d.rows[d.nx - 1]) ~= "string" then
		return "bloc rows incomplet"
	end
	if #d.rows[0] ~= 2 * d.nz then return "longueur de ligne inattendue" end
	return nil
end

-- compare quelques cellules au VRAI terrain : au centre d'une cellule, la hauteur doit etre <= MAX (et >= MIN si present).
-- Detecte un mauvais theatre, des axes inverses, un fichier tronque. Retourne ok, ko, ignorees
-- + (v1.5.2-diag) duree du 1er appel land.getHeight, du plus long, somme des appels (secondes).
local function reliefTest(d)
	local ok, ko, skip = 0, 0, 0
	local tFirst, tMax, tSum = nil, 0, 0
	for n = 1, DCE_ALTI.RELIEF_TEST_N do
		local i = math.floor(((n * 0.6180339887) % 1) * d.nx)
		local j = math.floor(((n * 0.7548776662) % 1) * d.nz)
		local vmax = reliefCode(d.rows, i, j)
		if vmax == 255 then
			skip = skip + 1
		else
			local tg = os.clock()
			local h = land.getHeight({ x = d.x0 + (i + 0.5) * d.cell, y = d.z0 + (j + 0.5) * d.cell })
			local dtg = os.clock() - tg
			if not tFirst then tFirst = dtg end
			if dtg > tMax then tMax = dtg end
			tSum = tSum + dtg
			local good = h <= vmax * d.q + 0.5
			if good and type(d.rowsMin) == "table" and d.rowsMin[i] then
				local vmin = reliefCode(d.rowsMin, i, j)
				if h >= 0 and vmin * d.q - 1 > h then good = false end
			end
			if good then ok = ok + 1 else ko = ko + 1 end
		end
	end
	return ok, ko, skip, tFirst or 0, tMax, tSum
end

-- la grille marque-t-elle des cellules interdites "ff" (hors carte) ? Sinon elle date d'avant la v1.4.0 : les bords de carte restent praticables.
local function reliefHasEdge(d)
	for i = 0, d.nx - 1 do
		local s = d.rows[i]
		local p = 1
		while true do
			p = string.find(s, "ff", p, true)
			if not p then break end
			if p % 2 == 1 then return true end   -- aligne sur une paire de caracteres
			p = p + 1
		end
	end
	return false
end

-- cherche, charge et verifie la grille (une seule fois). Resultat dans relief (table ou false) et reliefStatus.
local function reliefInit()
	if relief ~= nil then return relief end
	relief = false
	local th = env and env.mission and env.mission.theatre
	if not th then
		reliefStatus = { tag = "RELIEF_ABSENT", txt = "theatre inconnu" }
		return relief
	end

	local t0 = os.clock()
	local injected = DCE_ReliefData and DCE_ReliefData[th]   -- ancienne injection dans le .miz, s'il y en a une
	local d, source, path, why = nil, nil, nil, nil
	local okLoad, errLoad, tDofile = nil, nil, 0

	-- 1) le fichier du dossier DATA
	if lfs and lfs.writedir then
		local dir = DCE_ALTI.RELIEF_DIR or (lfs.writedir() .. "Mods\\tech\\DCE\\ScriptsMod.NG\\DATA\\")
		path = dir .. "DCE_ReliefData_" .. th .. ".lua"
		local tD = os.clock()
		okLoad, errLoad = pcall(dofile, path)
		tDofile = os.clock() - tD
		if okLoad and DCE_ReliefData and DCE_ReliefData[th] then
			d = DCE_ReliefData[th]
			source = "DATA"
		else
			why = "fichier non lu : " .. tostring(errLoad)
		end
	else
		why = "lfs indisponible"
	end

	-- v1.5.2-diag : le resultat du dofile (et son erreur) meme quand le repli sur l'injection reussit
	if DCE_ALTI.PERF_DIAG then
		dlog("DIAG", string.format("reliefInit|dofile=%.0fms|ok=%s|erreur=%s|injecte_present=%s|chemin=%s", tDofile * 1000,
			tostring(okLoad), tostring(errLoad), tostring(injected ~= nil), tostring(path)))
	end

	-- 2) sinon la table deja chargee par l'ancienne injection
	if not d and injected then
		if not DCE_ReliefData then DCE_ReliefData = {} end
		DCE_ReliefData[th] = injected
		d = injected
		source = "injecte dans le .miz (ancien mode)"
	end

	if not d then
		reliefStatus = { tag = "RELIEF_ABSENT", txt = "theatre=" .. th .. "|" .. tostring(why) .. "|chemin=" .. tostring(path) }
		return relief
	end

	local tC = os.clock()
	local bad = reliefCheck(d)
	local tCheck = os.clock() - tC
	if bad then
		reliefStatus = { tag = "RELIEF_ERREUR", txt = "theatre=" .. th .. "|source=" .. source .. "|fichier invalide : " .. bad }
		return relief
	end

	local tT = os.clock()
	local okT, ok, ko, skip, tgFirst, tgMax, tgSum = pcall(reliefTest, d)
	local tTest = os.clock() - tT
	if not okT then
		reliefStatus = { tag = "RELIEF_ERREUR", txt = "theatre=" .. th .. "|source=" .. source .. "|test impossible : " .. tostring(ok) }
		return relief
	end

	local tE = os.clock()
	local bord = reliefHasEdge(d)
	local tEdge = os.clock() - tE
	local txt = string.format("theatre=%s|source=%s|q=%d|cell=%d|grille=%dx%d|min=%s|bord=%s|test=%d ok %d ko %d ignorees|lecture=%.0fms|chemin=%s",
		th, source, d.q, d.cell, d.nx, d.nz, (type(d.rowsMin) == "table") and "oui" or "non", bord and "oui" or "NON", ok, ko, skip,
		(os.clock() - t0) * 1000, tostring(path))
	if DCE_ALTI.PERF_DIAG then
		dlog("DIAG", string.format("reliefInit|dofile=%.0fms|controle=%.0fms|test=%.0fms (getHeight 1er=%.0fms max=%.0fms somme=%.0fms)|bord=%.0fms|total=%.0fms",
			tDofile * 1000, tCheck * 1000, tTest * 1000, tgFirst * 1000, tgMax * 1000, tgSum * 1000, tEdge * 1000, (os.clock() - t0) * 1000))
	end
	if ko > 0 and ko > (ok + ko) * 0.1 then
		reliefStatus = { tag = "RELIEF_ERREUR", txt = txt .. "|la grille ne correspond pas au terrain : ignoree" }
		return relief
	end

	d.dec = {}
	relief = d
	reliefStatus = { tag = "RELIEF_OK", txt = txt, bord = bord }
	return relief
end

local function reliefGet()
	if relief == nil then reliefInit() end
	return relief
end

-- hauteur MAX de la cellule (i = nord, j = est), en m ; nil si hors grille ou interdite
local function cellAlt(d, i, j)
	if i < 0 or i >= d.nx or j < 0 or j >= d.nz then return nil end
	local row = d.dec[i]
	if not row then
		local tDec = DCE_ALTI.PERF_DIAG and os.clock()
		local s = d.rows[i]
		row = {}
		for k = 0, d.nz - 1 do
			row[k] = tonumber(string.sub(s, 2 * k + 1, 2 * k + 2), 16)
		end
		d.dec[i] = row
		if tDec and curRun then
			curRun.decN = curRun.decN + 1
			curRun.decSum = curRun.decSum + (os.clock() - tDec)
		end
	end
	local v = row[j]
	if v == 255 then return nil end
	return v * d.q
end

-------------------------------------------------------------------------------------------------------
-- v1.5.6 : menaces sol-air (SAM et AAA ennemis). Carte de COUT par cellule de la grille (identifiant i * nz + j),
-- construite une seule fois par camp ennemi puis gardee. Source : campL.groundthreats[camp ennemi], entrees
-- { class = "SAM" ou "AAA", x = nord, y = est, range = portee en m }, memes axes que les routes.
-- Cout d'une cellule = MENACE_W x (1 - distance / rayon) par menace, somme plafonnee a MENACE_CAP.
-- v1.5.7 : rayon d'un SAM = portee bornee entre MENACE_SAM_RMIN et MENACE_SAM_RMAX ; rayon d'une AAA = portee plafonnee a MENACE_RMAX.
-- Un COUT, jamais une interdiction (le pilote a recuperer peut se trouver dans une zone).
-- Pas de pcall autour d'un yield : la construction ne cede pas la main (quelques dizaines de milliers d'operations au plus).
-------------------------------------------------------------------------------------------------------
local menaceCache = {}      -- [camp ennemi] = { cells = { [id] = cout }, n = nb de menaces, nCells = , max = }

local function menaceBuild(d, side)
	local out = { cells = {}, n = 0, nCells = 0, max = 0 }
	local gt = type(campL) == "table" and type(campL.groundthreats) == "table" and campL.groundthreats[side]
	if type(gt) ~= "table" then return out end

	local cell, nx, nz = d.cell, d.nx, d.nz
	local W = tonumber(DCE_ALTI.MENACE_W) or 10
	local CAP = tonumber(DCE_ALTI.MENACE_CAP) or 25
	local FACT = tonumber(DCE_ALTI.MENACE_FACTOR) or 1
	local RMAX = tonumber(DCE_ALTI.MENACE_RMAX) or 15000
	local SAMMIN = tonumber(DCE_ALTI.MENACE_SAM_RMIN) or 6000
	local SAMMAX = tonumber(DCE_ALTI.MENACE_SAM_RMAX) or 12000
	if SAMMAX < SAMMIN then SAMMAX = SAMMIN end
	local cells = out.cells

	for _, t in ipairs(gt) do
		if type(t) == "table" and (t.class == "SAM" or t.class == "AAA") then
			local tx, ty, tr = tonumber(t.x), tonumber(t.y), tonumber(t.range)
			local R
			if t.class == "SAM" then
				-- v1.5.7 : tout SAM compte (escorte). Sans portee valide : rayon minimum.
				R = SAMMIN
				if tr and tr > 0 then R = math.max(SAMMIN, math.min(tr * FACT, SAMMAX)) end
			elseif tr and tr > 0 then
				R = math.min(tr * FACT, RMAX)
			end
			if tx and ty and R then
				local ci, cj = (tx - d.x0) / cell, (ty - d.z0) / cell
				local rc = R / cell
				local i0, i1 = math.max(0, math.floor(ci - rc)), math.min(nx - 1, math.floor(ci + rc))
				local j0, j1 = math.max(0, math.floor(cj - rc)), math.min(nz - 1, math.floor(cj + rc))
				for i = i0, i1 do
					local dx = d.x0 + (i + 0.5) * cell - tx
					for j = j0, j1 do
						local dz = d.z0 + (j + 0.5) * cell - ty
						local dist = math.sqrt(dx * dx + dz * dz)
						if dist < R then
							local id = i * nz + j
							local c = (cells[id] or 0) + W * (1 - dist / R)
							if c > CAP then c = CAP end
							cells[id] = c
						end
					end
				end
				out.n = out.n + 1
			end
		end
	end

	for _, c in pairs(cells) do
		out.nCells = out.nCells + 1
		if c > out.max then out.max = c end
	end
	return out
end

-- camp ennemi d'une coalition DCS (1 = rouge, 2 = bleu). nil si inconnue.
local function menaceEnemySide(coalId)
	local own
	if coalId == 1 then own = "red" elseif coalId == 2 then own = "blue" else return nil end
	local e = type(DCS_ENI_Side) == "table" and DCS_ENI_Side[own]
	if type(e) ~= "string" then e = (own == "red") and "blue" or "red" end
	return e
end

-- retourne la carte de cout (table id -> cout) ou nil si rien a eviter. Ne leve jamais d'erreur.
local function menaceGet(d, coalId, grpName)
	if not DCE_ALTI.MENACES then return nil end
	local side = menaceEnemySide(coalId)
	if not side then return nil end
	local m = menaceCache[side]
	if not m then
		local t0 = os.clock()
		local ok, res = pcall(menaceBuild, d, side)
		if not ok then
			dlog("ERREUR", "menaces " .. tostring(res))
			res = { cells = {}, n = 0, nCells = 0, max = 0 }
		end
		m = res
		menaceCache[side] = m
		dlog("NEW_MENACES", string.format("%s|camp_ennemi=%s|menaces=%d|cellules=%d|coutMax=%.1f|ms=%.0f", tostring(grpName), side, m.n, m.nCells,
			m.max, (os.clock() - t0) * 1000))
	end
	if m.nCells == 0 then return nil end
	return m.cells
end

-------------------------------------------------------------------------------------------------------
-- calcul etale sur plusieurs ticks (coroutine) : jamais plus de BUDGET secondes d'un coup
-------------------------------------------------------------------------------------------------------
local yieldT0 = 0
local function yieldCheck()
	if os.clock() - yieldT0 > DCE_ALTI.BUDGET then
		coroutine.yield()
	end
end

-- fn : travail (peut appeler yieldCheck) ; onEnd(st) : fin normale, hors coroutine ; onErr(err) : erreur dans fn
local function runCoroutine(fn, label, onEnd, onErr)
	local co = coroutine.create(fn)
	local st = { ticks = 0, cpu = 0, t0 = timer.getTime(),
		-- v1.5.2-diag : compteurs de mesure
		ph = {}, cur = "debut", ghN = 0, ghSum = 0, ghMax = 0, ghSlow = 0, decN = 0, decSum = 0,
		maxTick = 0, maxTickPh = "-", slowTicks = 0 }
	local function tick()
		st.ticks = st.ticks + 1
		yieldT0 = os.clock()
		curRun = st
		markT = yieldT0
		local ok, err = coroutine.resume(co)
		local dtTick = os.clock() - yieldT0
		st.cpu = st.cpu + dtTick
		st.ph[st.cur] = (st.ph[st.cur] or 0) + (os.clock() - markT)
		curRun = nil
		if dtTick > st.maxTick then
			st.maxTick = dtTick
			st.maxTickPh = st.cur
		end
		if dtTick > 3 * DCE_ALTI.BUDGET then st.slowTicks = st.slowTicks + 1 end
		if not ok then
			dlog("ERREUR", label .. " " .. tostring(err))
			if onErr then
				local ok2, err2 = pcall(onErr, tostring(err))
				if not ok2 then dlog("ERREUR", label .. " onErr " .. tostring(err2)) end
			end
			return nil
		end
		if coroutine.status(co) == "dead" then
			if onEnd then
				local ok2, err2 = pcall(onEnd, st)
				if not ok2 then dlog("ERREUR", label .. " onEnd " .. tostring(err2)) end
			end
			return nil
		end
		return timer.getTime() + 0.05
	end
	timer.scheduleFunction(tick, nil, timer.getTime() + 0.5)
end

-- v1.5.2-diag : ligne DIAG de fin de plan
local function diagLine(grpName, st)
	local ph = {}
	for k, v in pairs(st.ph) do ph[#ph + 1] = string.format("%s=%.0f", k, v * 1000) end
	table.sort(ph)
	return string.format("%s|getHeight n=%d total=%.0fms max=%.0fms lents(>5ms)=%d|decodage lignes n=%d ms=%.0f|tickMax=%.0fms(phase %s)|ticks>%.0fms=%d/%d|phases(ms) %s",
		grpName, st.ghN, st.ghSum * 1000, st.ghMax * 1000, st.ghSlow, st.decN, st.decSum * 1000, st.maxTick * 1000, st.maxTickPh,
		3 * DCE_ALTI.BUDGET * 1000, st.slowTicks, st.ticks, table.concat(ph, " "))
end

-------------------------------------------------------------------------------------------------------
-- A* sur la grille de 1 km : plus court chemin pondere par l'exposition, cellules > plafond-marge interdites.
-- Recherche limitee a un couloir elliptique autour de la ligne depart-arrivee et a maxExp cellules.
-- v1.5.6 : menace (facultatif) = table id de cellule -> cout ajoute au pas (menaces sol-air).
-- Retour : chemin, cellules explorees, statut, distance restante a l'objectif (m)
--   "ok"       objectif atteint
--   "approche" objectif inatteignable : chemin jusqu'a la cellule accessible la plus proche
--   "echec"    aucun progres possible (chemin = nil)
--   "hors grille" / "hors donnees" : depart ou arrivee hors grille ou en zone masquee (chemin = nil, pas un echec)
-------------------------------------------------------------------------------------------------------
local function astar(d, sx, sz, gx, gz, lim, w, maxExp, corr, menace)
	local cell = d.cell
	local nzc = d.nz
	local si, sj = math.floor((sx - d.x0) / cell), math.floor((sz - d.z0) / cell)
	local gi, gj = math.floor((gx - d.x0) / cell), math.floor((gz - d.z0) / cell)
	if si < 0 or si >= d.nx or sj < 0 or sj >= nzc or gi < 0 or gi >= d.nx or gj < 0 or gj >= nzc then
		return nil, 0, "hors grille", 0
	end
	if not cellAlt(d, si, sj) or not cellAlt(d, gi, gj) then
		return nil, 0, "hors donnees", 0
	end
	local sid, gid = si * nzc + sj, gi * nzc + gj
	local g, prev, closed = {}, {}, {}
	local hp, hid, hn = {}, {}, 0       -- tas binaire : priorite, identifiant

	local function push(f, id)
		hn = hn + 1
		local i = hn
		while i > 1 do
			local p = math.floor(i / 2)
			if hp[p] > f then
				hp[i], hid[i] = hp[p], hid[p]
				i = p
			else
				break
			end
		end
		hp[i], hid[i] = f, id
	end

	local function pop()
		local topf, topid = hp[1], hid[1]
		local lf, lid = hp[hn], hid[hn]
		hp[hn], hid[hn] = nil, nil
		hn = hn - 1
		if hn > 0 then
			local i = 1
			while true do
				local l = 2 * i
				if l > hn then break end
				if l < hn and hp[l + 1] < hp[l] then l = l + 1 end
				if hp[l] < lf then
					hp[i], hid[i] = hp[l], hid[l]
					i = l
				else
					break
				end
			end
			hp[i], hid[i] = lf, lid
		end
		return topf, topid
	end

	local hS = math.sqrt((si - gi) ^ 2 + (sj - gj) ^ 2)
	local maxSum = (corr or 2.0) * hS + 10
	maxExp = maxExp or 120000
	g[sid] = 0
	push(hS, sid)
	local expanded = 0
	local found = false
	local bestId, bestH, bestG = sid, hS, 0
	while hn > 0 do
		local _, id = pop()
		if not closed[id] then
			closed[id] = true
			expanded = expanded + 1
			if id == gid then found = true break end
			if expanded >= maxExp then break end
			if expanded % 64 == 0 then yieldCheck() end
			local i = math.floor(id / nzc)
			local j = id - i * nzc
			local gcur = g[id]
			local hcur = math.sqrt((i - gi) ^ 2 + (j - gj) ^ 2)
			if hcur < bestH - 1e-9 or (hcur < bestH + 1e-9 and gcur < bestG) then
				bestId, bestH, bestG = id, hcur, gcur
			end
			for di = -1, 1 do
				for dj = -1, 1 do
					if di ~= 0 or dj ~= 0 then
						local ni, nj = i + di, j + dj
						local a = cellAlt(d, ni, nj)
						if a then
							local nid = ni * nzc + nj
							if a <= lim or nid == gid then
								local hnew = math.sqrt((ni - gi) ^ 2 + (nj - gj) ^ 2)
								if math.sqrt((ni - si) ^ 2 + (nj - sj) ^ 2) + hnew <= maxSum then
									local step = ((di ~= 0 and dj ~= 0) and 1.41421 or 1) * (1 + w * (a / 1000) ^ 2)
									if menace then
										local mc = menace[nid]
										if mc then step = step + mc end
									end
									local ng = gcur + step
									local old = g[nid]
									if not old or ng < old then
										g[nid] = ng
										prev[nid] = id
										push(ng + hnew, nid)
									end
								end
							end
						end
					end
				end
			end
		end
	end

	local function build(targetId, exactEnd)
		local ids = {}
		local id = targetId
		while id do
			ids[#ids + 1] = id
			if id == sid then break end
			id = prev[id]
		end
		local px, pz = { sx }, { sz }
		for k = #ids - 1, 1, -1 do
			if k > 1 or not exactEnd then
				local i = math.floor(ids[k] / nzc)
				local j = ids[k] - i * nzc
				px[#px + 1] = d.x0 + (i + 0.5) * cell
				pz[#pz + 1] = d.z0 + (j + 0.5) * cell
			end
		end
		if exactEnd then px[#px + 1], pz[#pz + 1] = gx, gz end
		return { x = px, z = pz }
	end

	if found then return build(gid, true), expanded, "ok", 0 end
	if bestId ~= sid and (hS - bestH) >= 1 then
		return build(bestId, false), expanded, "approche", bestH * cell
	end
	return nil, expanded, "echec", hS * cell
end

-------------------------------------------------------------------------------------------------------
-- geometrie : reechantillonnage, lissage, simplification
-------------------------------------------------------------------------------------------------------
local function resample(px, pz, step)
	local n = #px
	local s = { 0 }
	for i = 2, n do
		local dx, dz = px[i] - px[i - 1], pz[i] - pz[i - 1]
		s[i] = s[i - 1] + math.sqrt(dx * dx + dz * dz)
	end
	local total = s[n]
	local rx, rz = {}, {}
	local k = 1
	local t = 0
	while t < total do
		while k < n - 1 and s[k + 1] < t do k = k + 1 end
		local seg = s[k + 1] - s[k]
		local f = (seg > 0) and ((t - s[k]) / seg) or 0
		rx[#rx + 1] = px[k] + (px[k + 1] - px[k]) * f
		rz[#rz + 1] = pz[k] + (pz[k + 1] - pz[k]) * f
		t = t + step
	end
	rx[#rx + 1], rz[#rz + 1] = px[n], pz[n]
	return rx, rz
end

-- moyenne glissante sur k points (impair), extremites conservees exactement
local function smooth(px, pz, k)
	local n = #px
	if n < 3 or k < 3 then return px, pz end
	local pad = math.floor(k / 2)
	local ox, oz = {}, {}
	for i = 1, n do
		local sx, sz = 0, 0
		for m = -pad, pad do
			local idx = math.min(n, math.max(1, i + m))
			sx = sx + px[idx]
			sz = sz + pz[idx]
		end
		ox[i], oz[i] = sx / k, sz / k
	end
	ox[1], oz[1], ox[n], oz[n] = px[1], pz[1], px[n], pz[n]
	return ox, oz
end

-- Douglas-Peucker : indices conserves
local function simplify(px, pz, tol)
	local n = #px
	local keep = { [1] = true, [n] = true }
	local stack = { { 1, n } }
	while #stack > 0 do
		local seg = table.remove(stack)
		local a, b = seg[1], seg[2]
		if b > a + 1 then
			local ax, az = px[a], pz[a]
			local dx, dz = px[b] - ax, pz[b] - az
			local len = math.sqrt(dx * dx + dz * dz)
			local dmax, imax = 0, nil
			for i = a + 1, b - 1 do
				local dd
				if len < 1 then
					dd = math.sqrt((px[i] - ax) ^ 2 + (pz[i] - az) ^ 2)
				else
					dd = math.abs((px[i] - ax) * dz - (pz[i] - az) * dx) / len
				end
				if dd > dmax then dmax, imax = dd, i end
			end
			if imax and dmax > tol then
				keep[imax] = true
				stack[#stack + 1] = { a, imax }
				stack[#stack + 1] = { imax, b }
			end
		end
	end
	local idx = {}
	for i = 1, n do
		if keep[i] then idx[#idx + 1] = i end
	end
	return idx
end

local function percentile(t, p)
	if #t == 0 then return 0 end
	local c = {}
	for i = 1, #t do c[i] = t[i] end
	table.sort(c)
	return c[math.max(1, math.min(#c, math.ceil(#c * p)))]
end

-- statistiques de qualite d'un plan : alt, sol et plancher vrai par echantillon
local function quality(alt, ground, floorRaw)
	local n = #alt
	local agl, sum, neg, minClr = {}, 0, 0, 1e9
	for k = 1, n do
		local a = alt[k] - ground[k]
		agl[k] = a
		sum = sum + a
		local c = alt[k] - floorRaw[k]
		if c < minClr then minClr = c end
		if c < 0 then neg = neg + 1 end
	end
	local over300, over600 = 0, 0
	for k = 1, n do
		if agl[k] > 300 then over300 = over300 + 1 end
		if agl[k] > 600 then over600 = over600 + 1 end
	end
	return string.format("aglMoy=%.0f aglP90=%.0f agl>300=%.0f%% agl>600=%.0f%% degagementMin=%.0f sousLeSol=%d/%d",
		sum / math.max(1, n), percentile(agl, 0.9), 100 * over300 / math.max(1, n), 100 * over600 / math.max(1, n),
		minClr, neg, n)
end

-- liste "chunk" : ecrit des lignes de n elements
local function dlogList(tag, head, items, per)
	local i = 1
	while i <= #items do
		local last = math.min(#items, i + per - 1)
		dlog(tag, head .. "|" .. i .. "|" .. table.concat(items, ",", i, last))
		i = last + 1
	end
	if #items == 0 then dlog(tag, head .. "|0|") end
end

-- liste de taches d'un waypoint sans trous (l'ancien code met des "nil" dans la liste) ; numerotation refaite
local function compactTasks(pt)
	if not (pt.task and pt.task.params and pt.task.params.tasks) then return end
	local src = pt.task.params.tasks
	local keys = {}
	for k, _ in pairs(src) do
		if type(k) == "number" then keys[#keys + 1] = k end
	end
	table.sort(keys)
	local out = {}
	for _, k in ipairs(keys) do
		local tk = src[k]
		if type(tk) == "table" then
			out[#out + 1] = tk
			tk.number = #out
		end
	end
	pt.task.params.tasks = out
end

local function addScriptTask(pt, command)
	if not pt.task then pt.task = { id = "ComboTask", params = { tasks = {} } } end
	if not pt.task.params then pt.task.params = { tasks = {} } end
	if not pt.task.params.tasks then pt.task.params.tasks = {} end
	compactTasks(pt)
	local tasks = pt.task.params.tasks
	tasks[#tasks + 1] = {
		enabled = true,
		auto = false,
		id = "WrappedAction",
		number = #tasks + 1,
		params = { action = { id = "Script", params = { command = command } } },
	}
end

-------------------------------------------------------------------------------------------------------
-- crochet 1 : route recue (apres retrait des points deja passes), memorisee pour le calcul et le journal
-- v1.5.5 : point de depart. Si le 1er point restant est loin (> DCE_ALTI.DEPART_DIST) et devant l'helico, la position
-- est AJOUTEE en tete (le point est garde) ; sinon (proche, deja derriere, ou appel sans numero de tag) il est remplace comme avant.
-- "Derriere" : l'helico est deja plus pres du 2e point que ne l'est le 1er.
-- v1.5.6 : coalId (1 rouge, 2 bleu) memorise pour trouver le camp ennemi (menaces).
-------------------------------------------------------------------------------------------------------
function DCE_ALTI_Hook1(grpName, wptTag, nNext, route, pos, typeName, coalId)
	if not DCE_ALTI.LOG and DCE_ALTI.MODE ~= "NEW" then return end
	local ok, err = pcall(function()
		local last = { tag = wptTag, nNext = nNext, typeName = typeName, coalId = coalId, pts = {}, route = route, t = timer.getTime() }
		local items = {}
		local nmax = math.min(nNext, #route)
		for i = 1, #route do
			local p = route[i]
			local script = "-"
			if p.task and p.task.params and p.task.params.tasks then
				for _, tk in pairs(p.task.params.tasks) do
					local cmd = tk and tk.params and tk.params.action and tk.params.action.params and tk.params.action.params.command
					if cmd then
						local nm = string.match(tostring(cmd), "(Custom_%w+)")
						if nm then script = nm end
					end
				end
			end
			items[#items + 1] = string.format("%d;%.0f;%.0f;%s;%s;%s;%s;%s;%s;%s", i, p.x, p.y, tostring(p.alt),
				tostring(p.alt_type), tostring(p.speed), tostring(p.type), tostring(p.action), script, tostring(p.name))
			if i <= nmax then
				last.pts[#last.pts + 1] = { x = p.x, y = p.y, speed = p.speed, ETA = p.ETA, orig = i, name = p.name }
			end
		end

		-- v1.5.5 : point de depart (inserer ou remplacer)
		local departMode = "-"
		if pos and last.pts[1] then
			local function dist(a, b)
				local ax, ay, bx, by = tonumber(a and a.x), tonumber(a and a.y), tonumber(b and b.x), tonumber(b and b.y)
				if not (ax and ay and bx and by) then return nil end
				return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2)
			end
			local p1, p2 = last.pts[1], last.pts[2]
			local d1 = dist(pos, p1)
			local derriere = false
			if p2 then
				local dPos2, d12 = dist(pos, p2), dist(p1, p2)
				if dPos2 and d12 and dPos2 < d12 then derriere = true end
			end
			if (tonumber(wptTag) or 0) > 0 and d1 and d1 > DCE_ALTI.DEPART_DIST and not derriere then
				table.insert(last.pts, 1, { x = pos.x, y = pos.y, speed = p1.speed, orig = p1.orig, name = "DCE_ALTI_DEPART", depart = true })
				departMode = string.format("insere(%.1fkm)", d1 / 1000)
			else
				p1.x, p1.y = pos.x, pos.y
				departMode = derriere and "remplace(derriere)" or "remplace"
			end
		end

		DCE_ALTI_LAST[grpName] = last
		if DCE_ALTI.LOG then
			dlog("ROUTE_IN", string.format("%s|tag=%s|next=%s|type=%s|n=%d|pos=%.0f;%.0f|t=%.0f|depart=%s", grpName, tostring(wptTag),
				tostring(nNext), tostring(typeName), #route, pos and pos.x or 0, pos and pos.y or 0, timer.getTime(), departMode))
			dlogList("ROUTE_IN", grpName .. "|i;x;z;alt;altType;speed;type;action;script;name", items, 10)
		end
	end)
	if not ok then dlog("ERREUR", "Hook1 " .. tostring(err)) end
end

-------------------------------------------------------------------------------------------------------
-- calcul du nouveau plan (coroutine) : trajectoire, sondes, profil vertical, demi-tour, waypoints, morceaux
-- Retour : plan { R = points de route, chunks, ... } ou nil, cause
-------------------------------------------------------------------------------------------------------
local function planNew(grpName, info, d)
	local prof = DCE_ALTI_PROFIL[info.typeName] or PROFIL_DEFAUT
	local cap = prof.cap or PLAFOND_LIBRE
	local marge = DCE_ALTI.MARGE
	local lim = cap - marge
	local vdown = prof.vd or DCE_ALTI.VDOWN
	local pts = info.pts
	local nP = #pts
	if nP < 2 then return nil, "moins de 2 points" end
	local lat = DCE_ALTI.PROBE_LAT
	local calls = 0
	local st = { astar = 0, fail = 0, approach = 0, exp = 0, turns = 0 }
	local tStart = os.clock()
	local menace = menaceGet(d, info.coalId, grpName)     -- v1.5.6 : nil = rien a eviter

	local function gh(x, z)
		calls = calls + 1
		return timedHeight(x, z)
	end

	local function spd(k)
		local s = tonumber(pts[k].speed)
		if not s or s < 5 then s = DCE_ALTI.SPEED_DEFAUT end
		return s
	end

	local function oname(k)
		local n = pts[k].name
		if n == nil or n == "" then n = "#" .. tostring(pts[k].orig) end
		return tostring(n)
	end

	local function probe(x, z, nx, nz)
		local h0 = gh(x, z)
		local h1 = gh(x + lat * nx, z + lat * nz)
		local h2 = gh(x - lat * nx, z - lat * nz)
		return h0, math.max(h0, h1, h2)
	end

	-- echantillons d'une jambe a -> b (sans le point de depart) ; partial = vrai si b n'est pas atteint
	local function legSamples(ax, az, bx, bz, speed, label)
		local dx, dz = bx - ax, bz - az
		local dist = math.sqrt(dx * dx + dz * dz)
		local px, pz
		local status = "droit"
		local partial = false
		if dist > DCE_ALTI.ASTAR_MIN_DIST then
			local t1 = os.clock()
			phaseSet("astar")
			local path, expanded, why, rest = astar(d, ax, az, bx, bz, lim, DCE_ALTI.W_EXPO, DCE_ALTI.ASTAR_MAX_EXP,
				DCE_ALTI.ASTAR_CORR, menace)
			phaseSet("geometrie")
			st.exp = st.exp + expanded
			if why ~= "hors grille" and why ~= "hors donnees" then st.astar = st.astar + 1 end
			if path then
				px, pz = path.x, path.z
				if why == "ok" then
					status = "A*"
				else
					status = string.format("APPROCHE(reste %.1fkm)", rest / 1000)
					partial = true
					st.approach = st.approach + 1
				end
			elseif why == "hors grille" or why == "hors donnees" then
				status = "droit(" .. why .. ")"
			else
				status = "ECHEC(" .. why .. ")"
				st.fail = st.fail + 1
				dlog("NEW_LEG", string.format("%s|%s|dist=%.1fkm|%s|cellules=%d|ms=%.0f", grpName, label, dist / 1000, status, expanded,
					(os.clock() - t1) * 1000))
				return { n = 0 }, status, true
			end
			dlog("NEW_LEG", string.format("%s|%s|dist=%.1fkm|%s|cellules=%d|ms=%.0f", grpName, label, dist / 1000, status, expanded,
				(os.clock() - t1) * 1000))
		end
		if not px then px, pz = { ax, bx }, { az, bz } end

		phaseSet("geometrie")
		local rx, rz = resample(px, pz, 500)
		rx, rz = smooth(rx, rz, 7)
		local keep = simplify(rx, rz, DCE_ALTI.DP_TOL)
		local sx, sz = {}, {}
		for m = 1, #keep do
			local i = keep[m]
			if m > 1 then
				local ex, ez = rx[i] - sx[#sx], rz[i] - sz[#sz]
				local len = math.sqrt(ex * ex + ez * ez)
				local nn = math.ceil(len / DCE_ALTI.LEG_MAX)
				for q = 1, nn - 1 do
					sx[#sx + 1] = sx[#sx] + ex / nn
					sz[#sz + 1] = sz[#sz] + ez / nn
				end
			end
			sx[#sx + 1], sz[#sz + 1] = rx[i], rz[i]
		end

		phaseSet("sondes")
		local L = { n = 0, x = {}, z = {}, g = {}, fr = {}, isv = {} }
		for m = 1, #sx - 1 do
			local x1, z1, x2, z2 = sx[m], sz[m], sx[m + 1], sz[m + 1]
			local ddx, ddz = x2 - x1, z2 - z1
			local len = math.sqrt(ddx * ddx + ddz * ddz)
			local nn = math.max(1, math.ceil(len / DCE_ALTI.PROBE_STEP))
			local nxn, nzn = 0, 0
			if len > 0 then nxn, nzn = -ddz / len, ddx / len end
			for q = 1, nn do
				local f = q / nn
				local x, z = x1 + ddx * f, z1 + ddz * f
				local h0, fr = probe(x, z, nxn, nzn)
				L.n = L.n + 1
				L.x[L.n], L.z[L.n], L.g[L.n], L.fr[L.n], L.isv[L.n] = x, z, h0, fr, (q == nn)
				yieldCheck()
			end
		end

		-- plafond : premier echantillon dont sol + degagement minimal depasse le plafond
		for i = 1, L.n do
			if L.fr[i] + DCE_ALTI.CLEAR_MIN > cap then
				dlog("NEW_HORS", string.format("%s|%s|sol=%.0f|plafond=%d|x=%.0f z=%.0f|echantillon %d/%d", grpName, label, L.fr[i], cap,
					L.x[i], L.z[i], i, L.n))
				L.n = i - 1
				status = status .. "+TRONQUE"
				partial = true
				break
			end
		end
		return L, status, partial
	end

	-- tableaux d'echantillons du plan complet
	local X, Z, S, G, FR, V, ISV, ORG, TRN, RET = {}, {}, {}, {}, {}, {}, {}, {}, {}, {}
	local function append(L, speed)
		for i = 1, L.n do
			local px, pz = X[#X], Z[#Z]
			local n = #X + 1
			X[n], Z[n] = L.x[i], L.z[i]
			S[n] = S[n - 1] + math.sqrt((L.x[i] - px) ^ 2 + (L.z[i] - pz) ^ 2)
			G[n], FR[n], V[n], ISV[n] = L.g[i], L.fr[i], speed, L.isv[i]
		end
	end

	-- echantillon de depart
	do
		phaseSet("sondes")
		local nx0, nz0 = 0, 0
		local ddx, ddz = pts[2].x - pts[1].x, pts[2].y - pts[1].y
		local ln = math.sqrt(ddx * ddx + ddz * ddz)
		if ln > 0 then nx0, nz0 = -ddz / ln, ddx / ln end
		local h0, fr = probe(pts[1].x, pts[1].y, nx0, nz0)
		X[1], Z[1], S[1], G[1], FR[1], V[1], ISV[1], ORG[1] = pts[1].x, pts[1].y, 0, h0, fr, spd(2), true, 1
	end

	local curx, curz = pts[1].x, pts[1].y
	local j = 2
	local ended = false
	local skipped = {}
	local turns = {}
	while j <= nP and not ended do
		local L, status, partial = legSamples(curx, curz, pts[j].x, pts[j].y, spd(j), "jambe " .. (j - 1) .. ">" .. j)
		if not partial then
			append(L, spd(j))
			ORG[#X] = j
			ISV[#X] = true
			curx, curz = pts[j].x, pts[j].y
			j = j + 1
		else
			-- objectif hors plafond (ou inatteignable) : aller le plus loin possible, puis demi-tour
			if L.n >= 1 then append(L, spd(j)) end
			local T = #X
			TRN[T] = true
			ISV[T] = true
			curx, curz = X[T], Z[T]
			st.turns = st.turns + 1
			skipped[#skipped + 1] = oname(j)
			turns[#turns + 1] = string.format("%.0f;%.0f", curx, curz)
			dlog("NEW_HORS", string.format("%s|objectif %s (wpt %d) inatteignable|statut=%s|demi-tour en %.0f;%.0f", grpName, oname(j), j,
				status, curx, curz))
			-- demi-tour : retour direct au dernier waypoint d'origine (la base), sinon au point de depart
			local found = false
			if j < nP then
				for q = j + 1, nP - 1 do skipped[#skipped + 1] = oname(q) end
				local L2, st2, p2 = legSamples(curx, curz, pts[nP].x, pts[nP].y, spd(nP), "retour>wpt " .. nP)
				if not p2 then
					append(L2, spd(nP))
					ORG[#X] = nP
					ISV[#X] = true
					found = true
				end
			end
			if found then
				j = nP + 1
			else
				local L3 = legSamples(curx, curz, pts[1].x, pts[1].y, spd(2), "retour>depart")
				if L3.n >= 1 then
					append(L3, spd(2))
					RET[#X] = true
					ISV[#X] = true
				end
				ended = true
			end
		end
	end

	local n = #X
	if n < 2 then return nil, "trajectoire vide" end

	-- profil vertical : plancher + marge (limite au plafond), rampes de montee anticipees, descente limitee
	phaseSet("profil")
	local A = {}
	for k = 1, n do A[k] = math.min(FR[k] + marge, cap) end
	for k = n - 1, 1, -1 do
		local need = A[k + 1] - vzAt(prof, A[k + 1]) / V[k + 1] * (S[k + 1] - S[k])
		if need > A[k] then A[k] = need end
	end
	for k = 2, n do
		local low = A[k - 1] - vdown / V[k] * (S[k] - S[k - 1])
		if low > A[k] then A[k] = low end
	end

	-- temps cumule (s) depuis le depart
	local TC = { 0 }
	for k = 2, n do TC[k] = TC[k - 1] + (S[k] - S[k - 1]) / V[k] end

	-- choix des waypoints : sommets obligatoires + coupures quand le profil s'ecarte du palier de plus de DH_LEG
	phaseSet("waypoints")
	local wp = {}                 -- { x, z, alt, idx }
	local planAlt = {}
	local i0 = 1
	while i0 < n do
		local jj = i0 + 1
		local lo, hi = math.min(A[i0], A[jj]), math.max(A[i0], A[jj])
		while jj < n and not ISV[jj] and (S[jj + 1] - S[i0]) <= DCE_ALTI.LEG_MAX do
			local nlo, nhi = math.min(lo, A[jj + 1]), math.max(hi, A[jj + 1])
			if nhi - nlo > DCE_ALTI.DH_LEG then break end
			lo, hi = nlo, nhi
			jj = jj + 1
		end
		wp[#wp + 1] = { x = X[jj], z = Z[jj], alt = hi, idx = jj }
		for k = i0 + 1, jj do planAlt[k] = hi end
		i0 = jj
		yieldCheck()
	end
	planAlt[1] = wp[1].alt

	local maxAlt = 0
	for k = 1, n do
		if planAlt[k] > maxAlt then maxAlt = planAlt[k] end
	end

	-- points de route
	phaseSet("route")
	local t0 = timer.getTime()
	local R = {}
	local function makeInter(x, z, alt, speed, eta, name)
		return {
			speed_locked = true,
			type = "Turning Point",
			action = "Fly Over Point",
			alt_type = "BARO",
			formation_template = "",
			name = name,
			ETA_locked = false,
			task = { id = "ComboTask", params = { tasks = {} } },
			x = x, y = z, alt = alt, speed = speed, ETA = eta,
		}
	end
	local function fromOrig(k, x, z, alt, eta)
		local pt = Deepcopy(info.route[pts[k].orig])
		pt.x, pt.y = x, z
		pt.alt = alt
		pt.alt_type = "BARO"
		pt.ETA = eta
		pt.ETA_locked = false
		if pts[k].depart then
			-- v1.5.5 : point de depart ajoute (position de l'helico) : aucune tache, aucun lien de base / helipad
			pt.task = { id = "ComboTask", params = { tasks = {} } }
			pt.type, pt.action = "Turning Point", "Turning Point"
			pt.name = "DCE_ALTI_DEPART"
			pt.linkUnit, pt.helipadId, pt.airdromeId = nil, nil, nil
		end
		compactTasks(pt)
		return pt
	end
	do
		local pt1 = fromOrig(1, X[1], Z[1], wp[1].alt, t0)
		R[1] = pt1
	end
	local kinds = { "O" }
	for m, w in ipairs(wp) do
		local idx = w.idx
		local eta = t0 + TC[idx]
		local pt
		if ORG[idx] and ORG[idx] >= 2 then
			pt = fromOrig(ORG[idx], w.x, w.z, w.alt, eta)
			kinds[#kinds + 1] = "O"
		elseif TRN[idx] then
			pt = makeInter(w.x, w.z, w.alt, V[idx], eta, "DCE_ALTI_DEMITOUR")
			kinds[#kinds + 1] = "D"
		elseif RET[idx] then
			pt = makeInter(w.x, w.z, w.alt, V[idx], eta, "DCE_ALTI_RETOUR")
			kinds[#kinds + 1] = "R"
		else
			pt = makeInter(w.x, w.z, w.alt, V[idx], eta, "from Cus_tom_Alti_tude")
			kinds[#kinds + 1] = "I"
		end
		R[#R + 1] = pt
	end

	-- option facultative : formation en file indienne (trail) a partir du 2e waypoint
	if DCE_ALTI.TRAIL and R[2] then
		local tp = R[2].task.params.tasks
		tp[#tp + 1] = {
			enabled = true, auto = false, id = "WrappedAction", number = #tp + 1,
			params = { action = { id = "Option", params = { value = 720896, name = 5, formationIndex = 11 } } },
		}
	end

	-- waypoints d'origine apres le prochain script (SAR, etc.) : repris tels quels, comme l'ancien algo
	if info.nNext and info.nNext < #info.route then
		for q = info.nNext + 1, #info.route do
			local pt = Deepcopy(info.route[q])
			compactTasks(pt)
			R[#R + 1] = pt
			kinds[#kinds + 1] = "O"
		end
	end

	-- morceaux (limite DCS 75 waypoints) : le dernier waypoint d'un morceau appelle DCE_ALTI_Relay
	phaseSet("morceaux")
	local chunks = {}
	if #R <= DCE_ALTI.CHUNK_MAX then
		chunks[1] = { s = 1, e = #R }
	else
		local s = 1
		while true do
			local room = DCE_ALTI.CHUNK_WPT - ((#chunks > 0) and 1 or 0)
			local remaining = #R - s + 1 + ((#chunks > 0) and 1 or 0)
			if remaining <= DCE_ALTI.CHUNK_MAX then
				chunks[#chunks + 1] = { s = s, e = #R }
				break
			end
			local e = s + room - 1
			for back = 0, 8 do
				if kinds[e - back] == "I" then e = e - back break end
			end
			chunks[#chunks + 1] = { s = s, e = e }
			s = e + 1
		end
	end

	planCounter = planCounter + 1
	local plan = { id = planCounter, R = R, chunks = chunks, typeName = info.typeName }

	phaseSet("journal")
	local cpuMs = (os.clock() - tStart) * 1000
	dlog("NEW_PLAN", string.format("%s|type=%s|cap=%s|wpt=%d|morceaux=%d|longueur=%.1fkm|altMax=%.0f%s|sondes=%d|A*=%d echec=%d approche=%d cellulesTotal=%d|demitours=%d|saut=%s|%s",
		grpName, tostring(info.typeName), (cap >= PLAFOND_LIBRE) and "libre" or tostring(cap), #R, #chunks, S[n] / 1000, maxAlt, (maxAlt > cap) and "(CAP DEPASSE)" or "", calls, st.astar,
		st.fail, st.approach, st.exp, st.turns, (#skipped > 0) and table.concat(skipped, ",") or "-", quality(planAlt, G, FR)))
	if DCE_ALTI.LOG then
		local items = {}
		for i, pt in ipairs(R) do
			items[#items + 1] = string.format("%.0f;%.0f;%.0f;%s", pt.x, pt.y, tonumber(pt.alt) or 0, kinds[i] or "?")
		end
		dlogList("NEW_WPT", grpName .. "|x;z;alt;type", items, 12)
	end
	if DCE_ALTI.LOG_PROFIL then
		local items = {}
		for k = 1, n do
			items[#items + 1] = string.format("%.0f;%.0f;%.0f;%.0f;%.0f", X[k], Z[k], G[k], FR[k], V[k])
		end
		dlogList("PROFIL", grpName .. "|x;z;sol;plancher;vitesse", items, 30)
	end
	return plan, "ok", { X = X, Z = Z, G = G, FR = FR, planAlt = planAlt, cpuMs = cpuMs }
end

-------------------------------------------------------------------------------------------------------
-- injection d'un morceau du plan (et relais entre morceaux)
-------------------------------------------------------------------------------------------------------
local function findLeader(grpName)
	local flight = Group.getByName(grpName)
	if not flight or not flight:isExist() then return nil, nil, "groupe absent" end
	for _, u in ipairs(flight:getUnits()) do
		if u and u:isExist() and u:isActive() and u:inAir() then return flight, u end
	end
	return nil, nil, "aucune unite en vol"
end

-- v1.5.4 : esquive des tirs sur le groupe et sur chaque unite (valeur DCS 2 = EVADE_FIRE si la constante est absente)
local function applyEvade(flight, ctr)
	if not DCE_ALTI.EVADE then return 0 end
	local idOpt, valOpt = 1, 2
	if AI and AI.Option and AI.Option.Air then
		idOpt = AI.Option.Air.id.REACTION_ON_THREAT or idOpt
		local v = AI.Option.Air.val and AI.Option.Air.val.REACTION_ON_THREAT
		valOpt = (v and v.EVADE_FIRE) or valOpt
	end
	local n = 0
	pcall(function() ctr:setOption(idOpt, valOpt); n = n + 1 end)
	for _, u in ipairs(flight:getUnits()) do
		if u and u:isExist() then
			pcall(function()
				local uc = u:getController()
				if uc then uc:setOption(idOpt, valOpt); n = n + 1 end
			end)
		end
	end
	return n
end

local function injectChunk(grpName, plan, k)
	local flight, leader, why = findLeader(grpName)
	if not leader then return false, why end
	local ctr = flight:getController()
	if not ctr then return false, "pas de controleur" end
	local pos = leader:getPoint()
	local c = plan.chunks[k]
	local R = plan.R
	local points = {}
	if k == 1 then
		local p1 = R[1]
		p1.x, p1.y = pos.x, pos.z
		points[1] = p1
		for i = 2, c.e do points[#points + 1] = R[i] end
	else
		local prevAlt = R[c.s - 1].alt
		points[1] = {
			speed_locked = true, type = "Turning Point", action = "Fly Over Point", alt_type = "BARO",
			formation_template = "", name = "DCE_ALTI_RELAIS", ETA_locked = false,
			task = { id = "ComboTask", params = { tasks = {} } },
			x = pos.x, y = pos.z, alt = prevAlt, speed = R[c.s].speed, ETA = timer.getTime(),
		}
		for i = c.s, c.e do points[#points + 1] = R[i] end
	end
	if k < #plan.chunks then
		local last = points[#points]
		addScriptTask(last, string.format("DCE_ALTI_Relay(%q, %d, %d)", grpName, plan.id, k))
	end
	local mission = { id = "Mission", params = { route = { points = points } } }
	local nEvade = applyEvade(flight, ctr)
	Controller.setTask(ctr, mission)
	if nEvade > 0 then dlog("NEW_EVADE", string.format("%s|plan=%d|morceau=%d|controleurs=%d", grpName, plan.id, k, nEvade)) end
	dlog("NEW_INJ", string.format("%s|plan=%d|morceau=%d/%d|wpt=%d|depart=%.0f;%.0f|alt1=%.0f", grpName, plan.id, k, #plan.chunks, #points,
		pos.x, pos.z, tonumber(points[1].alt) or 0))
	return true
end

-- appele par le script du dernier waypoint d'un morceau
function DCE_ALTI_Relay(grpName, planId, k)
	local pending = DCE_ALTI_PENDING[grpName]
	if not pending or pending.id ~= planId then
		dlog("NEW_SKIP", tostring(grpName) .. "|relais ignore (plan remplace ou absent)")
		return
	end
	timer.scheduleFunction(function()
		local ok, res, why = pcall(injectChunk, grpName, pending, k + 1)
		if not ok then
			dlog("ERREUR", "relais " .. tostring(res))
		elseif not res then
			dlog("NEW_SKIP", tostring(grpName) .. "|relais impossible : " .. tostring(why))
		end
		return nil
	end, nil, timer.getTime() + 0.3)
end

-------------------------------------------------------------------------------------------------------
-- appele par DCE_ALTI_Prepare apres la lecture de la route : lance le nouvel algo si MODE == "NEW"
-- Retour vrai : le nouvel algo prend la main. Faux : rien n'est modifie (la route en cours est conservee).
-------------------------------------------------------------------------------------------------------
local callN = {}                      -- v1.5.1 : numero du dernier calcul lance par groupe
function DCE_ALTI_TryNew(grpName, wptAlti, wptTag)
	if DCE_ALTI.MODE ~= "NEW" then return false end
	local info = DCE_ALTI_LAST[grpName]
	if not info then return false end
	if DCE_ALTI.NEW_TYPES and not DCE_ALTI.NEW_TYPES[info.typeName] then
		dlog("NEW_SKIP", grpName .. "|type non actif pour le nouvel algo : " .. tostring(info.typeName))
		return false
	end
	local d = reliefGet()
	if not d then
		dlog("NEW_SKIP", grpName .. "|pas de grille de relief pour le theatre " .. tostring(env.mission and env.mission.theatre))
		return false
	end
	if #info.pts < 2 then
		dlog("NEW_SKIP", grpName .. "|moins de 2 points")
		return false
	end

	local function fallback(why)
		dlog("NEW_REPLI", grpName .. "|" .. tostring(why) .. "|route en cours conservee")
	end

	callN[grpName] = (callN[grpName] or 0) + 1
	local monN = callN[grpName]
	local res = {}
	runCoroutine(function()
		res.plan, res.why = planNew(grpName, info, d)
	end, "plan " .. grpName, function(st)
		dlog("NEW_COUT", string.format("%s|ticks=%d|cpuMs=%.0f|dureeJeuS=%.1f", grpName, st.ticks, st.cpu * 1000, timer.getTime() - st.t0))
		if DCE_ALTI.PERF_DIAG then dlog("DIAG", diagLine(grpName, st)) end
		if callN[grpName] ~= monN then
			-- un appel plus recent (autre route, ex. detour vers un 2e pilote) a ete lance pendant ce calcul : ce plan est perime
			dlog("NEW_SKIP", grpName .. "|plan perime ignore (appel plus recent n=" .. tostring(callN[grpName]) .. ", ce plan n=" .. tostring(monN) .. ")")
			return
		end
		if not res.plan then
			fallback(res.why)
			return
		end
		DCE_ALTI_PENDING[grpName] = res.plan
		local ok, r, why = pcall(injectChunk, grpName, res.plan, 1)
		if not ok then
			DCE_ALTI_PENDING[grpName] = nil
			fallback("injection : " .. tostring(r))
		elseif not r then
			DCE_ALTI_PENDING[grpName] = nil
			dlog("NEW_SKIP", grpName .. "|injection impossible : " .. tostring(why))
		end
	end, function(err)
		fallback("erreur de calcul : " .. tostring(err))
	end)
	return true
end

-------------------------------------------------------------------------------------------------------
-- telemetrie de vol
-------------------------------------------------------------------------------------------------------
local tlmRun = {}
local tlmLast = {}                    -- dernier etat connu par groupe : sert a PERTE et FIN_GROUPE
local aglMin = { v = nil }            -- plus faible hauteur sol vue depuis le dernier BILAN

local function tlmFmt(L)
	return string.format("dernier_etat t=%.0f agl=%.0f alt=%.0f sol=%.0f vz=%.1f gs=%.0f", L.t, L.agl, L.alt, L.ground, L.vz, L.gs)
end

-- v1.5.8 : groupe disparu alors que son dernier etat etait en vol (pas pose puis retire) : compte comme une perte
local function perteEnVol(grpName, L)
	if L.agl > 5 or L.gs > 5 then
		dlog("PERTE", string.format("%s|vivants=%d->0|%s|cause_probable=%s", grpName, L.alive or 1, tlmFmt(L),
			(L.agl < 40) and "SOL?" or "COMBAT/AUTRE?"))
	end
end

function DCE_ALTI_TlmStart(grpName)
	if not DCE_ALTI.TLM or tlmRun[grpName] then return end
	tlmRun[grpName] = true
	local tEnd = timer.getTime() + DCE_ALTI.TLM_MAX_S
	local function tick()
		local ok, res = pcall(function()
			local now = timer.getTime()
			local L = tlmLast[grpName]
			local g = Group.getByName(grpName)
			if not g or not g:isExist() or now > tEnd then
				if L and now <= tEnd then
					perteEnVol(grpName, L)
					dlog("FIN_GROUPE", grpName .. "|" .. tlmFmt(L))
				end
				return false
			end
			local units = g:getUnits()
			local alive, leader = 0, nil
			for _, u in ipairs(units) do
				if u and u:isExist() then
					alive = alive + 1
					if not leader and u:inAir() then leader = u end
				end
			end
			if alive == 0 then
				if L then
					perteEnVol(grpName, L)
					dlog("FIN_GROUPE", grpName .. "|" .. tlmFmt(L))
				end
				return false
			end
			-- une unite de moins depuis le dernier passage ?
			if L and alive < L.alive then
				dlog("PERTE", string.format("%s|vivants=%d->%d|%s|cause_probable=%s", grpName, L.alive, alive, tlmFmt(L),
					(L.agl < 40) and "SOL?" or "COMBAT/AUTRE?"))
			end
			if leader then
				local p = leader:getPoint()
				local v = leader:getVelocity()
				local ground = land.getHeight({ x = p.x, y = p.z })
				local gs = math.sqrt(v.x * v.x + v.z * v.z)
				local agl = p.y - ground
				dlog("TLM", string.format("%.0f;%s;%s;%.0f;%.0f;%.0f;%.0f;%.1f;%.0f;%d", now, grpName,
					tostring(leader:getTypeName()), p.x, p.z, ground, p.y, v.y, gs, alive))
				-- v1.5.8 : une alerte par passage sous la limite, jamais au-dessus de l'eau
				local alertOn = L and L.alertOn or false
				if alertOn and agl > DCE_ALTI.ALERT_AGL + 10 then
					alertOn = false
				elseif not alertOn and agl < DCE_ALTI.ALERT_AGL and gs > 15 then
					local st = land.getSurfaceType({ x = p.x, y = p.z })
					if st ~= land.SurfaceType.WATER and st ~= land.SurfaceType.SHALLOW_WATER then
						alertOn = true
						dlog("ALERTE_SOL", string.format("%s|agl=%.0f|alt=%.0f|sol=%.0f|vz=%.1f|gs=%.0f", grpName, agl, p.y, ground, v.y, gs))
					end
				end
				if not aglMin.v or agl < aglMin.v then aglMin = { v = agl, g = grpName, t = now } end
				tlmLast[grpName] = { t = now, agl = agl, alt = p.y, ground = ground, vz = v.y, gs = gs, alive = alive, alertOn = alertOn }
			elseif L then
				L.alive = alive
			end
			return true
		end)
		if ok and res then return timer.getTime() + DCE_ALTI.TLM_PERIOD end
		tlmRun[grpName] = nil
		return nil
	end
	timer.scheduleFunction(tick, nil, timer.getTime() + 1)
end

-------------------------------------------------------------------------------------------------------
-- controle au demarrage (3 s apres le chargement) et BILAN periodique :
-- de quoi voir en une minute, sans attendre la fin de la mission, si tout est en place.
-------------------------------------------------------------------------------------------------------
local function bilanLine()
	local n = 0
	for _ in pairs(tlmRun) do n = n + 1 end
	local s = string.format("appels=%d|plans=%d|repli=%d|skip=%d|erreurs=%d|alertes_sol=%d|pertes=%d|groupes_suivis=%d",
		tagCount.PERF or 0, tagCount.NEW_PLAN or 0, tagCount.NEW_REPLI or 0, tagCount.NEW_SKIP or 0, tagCount.ERREUR or 0,
		tagCount.ALERTE_SOL or 0, tagCount.PERTE or 0, n)
	if aglMin.v then
		s = s .. string.format("|agl_min=%.0f(%s t=%.0f)", aglMin.v, tostring(aglMin.g), aglMin.t)
	end
	aglMin = { v = nil }
	return s
end

function DCE_ALTI_Start()
	resolveProd()          -- v1.5.3 : mode production ou debug decide ici au plus tard (campL doit exister)
	if not logTried then logOpen() end     -- ouvre le journal maintenant pour que la ligne START indique journal_dedie=true
	local ver =tostring(versionDCE["Mission Scripts/DCE_Altitude.lua"])
	local th = tostring(env and env.mission and env.mission.theatre)
	local mode = tostring(DCE_ALTI.MODE)
	local types = "tous"
	if DCE_ALTI.NEW_TYPES then
		types = ""
		for k in pairs(DCE_ALTI.NEW_TYPES) do types = types .. k .. "," end
	end
	dlog("START", string.format("version=%s|mode=%s|theatre=%s|types=%s|tlm=%s|journal_dedie=%s|prod=%s|campL.debug=%s|menaces=%s", ver, mode, th, types,
		tostring(DCE_ALTI.TLM), tostring(logFh ~= nil), tostring(DCE_ALTI.PROD), tostring(campL and campL.debug), tostring(DCE_ALTI.MENACES)))

	local msg
	if DCE_ALTI.MODE == "OFF" then
		msg = "DCE_ALTI " .. ver .. " | mode OFF (routes non modifiees, relief non utilise)"
	else
		local okR, errR = pcall(reliefInit)
		if not okR then
			relief = false
			reliefStatus = { tag = "RELIEF_ERREUR", txt = "exception : " .. tostring(errR) }
		end
		dlog(reliefStatus.tag, reliefStatus.txt)
		if reliefStatus.tag == "RELIEF_OK" and reliefStatus.bord == false then
			dlog("BORD_ABSENT", "la grille ne marque aucune cellule hors carte (ff) : les routes peuvent longer le bord de la carte. Utiliser le fichier DCE_ReliefData_" .. th .. ".lua v1.4.0 ou regenerer la grille avec DCE_ScanRelief")
		end
		local jrn = tostring(DCE_ALTI.DEBUG_DIR) .. "\\DCE_ALTI_*.log"
		if reliefStatus.tag == "RELIEF_OK" then
			msg = "DCE_ALTI " .. ver .. " | mode " .. mode .. " | relief OK (" .. th .. ")" .. ((reliefStatus.bord == false) and " | ATTENTION : bord de carte NON interdit (grille ancienne)" or "") .. " | journal : " .. jrn
		else
			msg = "DCE_ALTI ATTENTION : " .. reliefStatus.tag .. " (" .. th .. ") : AUCUNE protection du relief (routes non modifiees). Voir " .. jrn
		end
	end
	if DCE_ALTI.SCREEN then
		pcall(function() trigger.action.outText(msg, 20) end)
	end

	if DCE_ALTI.BILAN_PERIOD and DCE_ALTI.BILAN_PERIOD > 0 then
		timer.scheduleFunction(function()
			pcall(function() dlog("BILAN", bilanLine()) end)
			return timer.getTime() + DCE_ALTI.BILAN_PERIOD
		end, nil, timer.getTime() + 60)
	end
	return nil
end
timer.scheduleFunction(DCE_ALTI_Start, nil, timer.getTime() + 3)


------------------------------------------------------------------------------------------------------
-- Preparation de la route (v1.5.0 : l'ancien algorithme est supprime).
-- Lit la route du groupe, retire les points deja passes (<= wptTag), puis donne la route au nouvel algo.
-- Si le nouvel algo ne peut pas prendre la main (MODE OFF, type non actif, grille absente, calcul en erreur),
-- la route en cours n'est PAS modifiee (raison dans le journal : NEW_SKIP / NEW_REPLI / ERREUR).
-- v1.5.5 : la route lue dans MissGroupByName est COPIEE (avant : modifiee sur place, les tags suivants tombaient faux).
------------------------------------------------------------------------------------------------------
function DCE_ALTI_Prepare(grpName, wptAlti, wptTag)

	if wptTag then
		wptTag = tonumber(wptTag) or 0
	else
		wptTag = 0
	end

	if not wptAlti or wptAlti == nil then
		wptAlti = 1
	end

	local function execute()
		-- current_time = timer.getTime()
		local flight = Group.getByName(grpName)
		if not flight then return "attente" end

		local selectedMember
		local wingman = flight:getUnits()


		for memberN, _unit in ipairs(wingman) do
			if _unit and _unit:isExist() and _unit:isActive() and _unit:inAir() then
				selectedMember = _unit
				break
			end
		end

		if not selectedMember then
			return "attente"          -- v1.5.1 : groupe cree en vol, pas encore actif : Custom_Altitude relancera l'appel
		end

		local ctr = selectedMember:getGroup():getController()
		local actualPositionVec3 = selectedMember:getPoint()
		local actualPositionXY = {
			x = actualPositionVec3.x,
			y = actualPositionVec3.z,
		}

		local str_selectedMember = selectedMember:getTypeName()

		-- local str_selectedMember = selectedMember:getTypeName()
		if type(str_selectedMember) ~= "string" then
			return
		end

		-- v1.5.6 : coalition de l'helico (1 rouge, 2 bleu) pour retrouver le camp ennemi (menaces)
		local okCoal, coalId = pcall(selectedMember.getCoalition, selectedMember)
		if not okCoal then coalId = nil end


		if ctr then
			local gpGid = Group.getID(flight)
			local foundAeronef = false
			local copyRoute = {}

			for tblGrpId, value in pairs(LastInjectFlightPlan) do
				if tblGrpId == gpGid then
					copyRoute = Deepcopy(value.params.route.points)
					foundAeronef = true
					break
				end
			end

			if not foundAeronef then
				local mg = MissGroupByName and MissGroupByName[grpName]
				if not (mg and mg["route"] and mg["route"]["points"]) then
					dlog("ERREUR", "route introuvable (MissGroupByName) pour " .. tostring(grpName) .. " : Custom_Altitude abandonne")
					return
				end
				copyRoute = Deepcopy(mg["route"]["points"])     -- v1.5.5 : copie, le plan d'origine n'est plus modifie
			end

			--enleve le script Custom_Altitude pour eviter de le reinjecter et d avoir une boucle
			if wptTag and wptTag ~= nil then
				for pointN, point in ipairs(copyRoute) do
					if tonumber(pointN) == wptTag then
						copyRoute[tonumber(pointN)].name = "deleteBeforHere"
						if point.task and point.task.params and point.task.params.tasks then
							for Ntask, taskFinal in ipairs(point.task.params.tasks) do
								if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
									if taskFinal.params.action.params and taskFinal.params.action.params.command and string.find(taskFinal.params.action.params.command, "Custom_Altitude") then
										point.task.params.tasks[Ntask] = nil

										-- env.info( "Custom_Altitude, E1_f set name = deleteBeforHere  Npoint "..tostring(Npoint))
									end
								end
							end
						end
					end
				end
			else
				for pointN, point in ipairs(copyRoute) do
					local distance = math.sqrt(math.pow(point.x - actualPositionVec3.x, 2) + math.pow(point.y - actualPositionVec3.z, 2))
					if distance < 1000 then
						if point.task and point.task.params and point.task.params.tasks then
							for Ntask, taskFinal in ipairs(point.task.params.tasks) do
								if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
									if taskFinal.params.action.params and taskFinal.params.action.params.command and string.find(taskFinal.params.action.params.command, "Custom_Altitude") then
										point.task.params.tasks[Ntask] = nil
									end
								end
							end
						end
					end
				end
			end

			if wptTag and wptTag > 0 then
				for i = #copyRoute, 1, -1 do
					if i <= wptTag then
						table.remove(copyRoute, i)
						if campL and campL.debug then env.info("CustomAlti F removing wpt Npoint: " .. tostring(i) .. " wptTag: " .. tostring(wptTag)) end
					end
				end
			end

			-- v1.4.2 : si seul le point d'arrivee (Land) reste apres le retrait, on ajoute en tete la position
			-- de l'helico pour que le trajet position -> arrivee soit calcule (retour par les vallees)
			if wptTag and wptTag > 0 and #copyRoute == 1 and actualPositionXY and actualPositionXY.x then
				local dep = Deepcopy(copyRoute[1])
				dep.x, dep.y = actualPositionXY.x, actualPositionXY.y
				dep.type, dep.action = "Turning Point", "Turning Point"
				dep.task = { id = "ComboTask", params = { tasks = {} } }
				dep.name = ""
				table.insert(copyRoute, 1, dep)
				if campL and campL.debug then env.info("DCE Custom_Altitude F2 point de depart ajoute (v1.4.2)") end
			end

			--cherche la prochaine action pour ne pas trop calculer de wpt intermedaire
			local nWptNextCustom = 9999
			for pointN, point in ipairs(copyRoute) do
				-- env.info("CustomAlti G checking Npoint: " .. tostring(Npoint))
				if point.task and point.task.params and point.task.params.tasks then
					for taskN, taskFinal in ipairs(point.task.params.tasks) do
						if taskFinal and taskFinal.params and taskFinal.params.action and taskFinal.params.action.id == "Script" then
							if taskFinal.params.action.params and taskFinal.params.action.params.command then
                                if campL and campL.debug then print("DCE Custom_Altitude G5 pointN: "..pointN.." command: "..tostring(taskFinal.params.action.params.command)) end
								if (string.find(taskFinal.params.action.params.command, "Custom_SAR")
                                    or string.find(taskFinal.params.action.params.command, "Custom_AddWptSAR")
									or string.find(taskFinal.params.action.params.command, "Custom_Altitude"))
                                then
									if campL and campL.debug then env.info("DCE Custom_Altitude G6 " ) end
									local convertedNpoint = tonumber(pointN) -- Conversion sécurisée
									if convertedNpoint then
                                        nWptNextCustom = convertedNpoint
										if campL and campL.debug then env.info("DCE Custom_Altitude G7 nWptNextCustom: " .. nWptNextCustom) end
									end
								end
							end
						end
					end
				end
			end


			DCE_ALTI_Hook1(grpName, wptTag, nWptNextCustom, copyRoute, actualPositionXY, str_selectedMember, coalId)--mesure
			if DCE_ALTI_TryNew(grpName, wptAlti, wptTag) then return end--NEW (v1.2.0)
			-- (plus rien apres : route inchangee si le nouvel algo n'a pas pris la main)
		end

	end

	return execute()

end



------------------------------------------------------------------------------------------------------
-- Point d'entree appele par les scripts des waypoints : Custom_Altitude(grpName, wptAlti, wptTag)
-- DCE_ALTI.MODE = "NEW" (defaut) : nouvel algo ; "OFF" : aucune modification des routes (journal et telemetrie seuls).
------------------------------------------------------------------------------------------------------
function Custom_Altitude(grpName, wptAlti, wptTag, nbTry)
	resolveProd()          -- v1.5.3 : mode production ou debug decide au plus tard ici (avant de lire DCE_ALTI.LOG / TLM)
	nbTry = nbTry or 0
	-- Groupe present des t=0 : l'index des groupes (MissGroupByName, DCE_RadioF10) n'est pas encore construit -> on reporte de 1 s.
	if nbTry < 5 then
		local connu = MissGroupByName and MissGroupByName[grpName]
		if not connu and LastInjectFlightPlan then
			local okG, grp = pcall(Group.getByName, grpName)
			if okG and grp and LastInjectFlightPlan[Group.getID(grp)] then connu = true end
		end
		if not connu then
			if DCE_ALTI.LOG then dlog("REPORT", tostring(grpName) .. "|essai=" .. tostring(nbTry + 1) .. "|index absent, nouvel essai dans 1 s") end
			timer.scheduleFunction(function()
				Custom_Altitude(grpName, wptAlti, wptTag, nbTry + 1)
				return nil
			end, nil, timer.getTime() + 1)
			return
		end
	end
	local t0 = os.clock()
	local etat = DCE_ALTI_Prepare(grpName, wptAlti, wptTag)
	-- v1.5.1 : groupe cree en vol (point "Spawn") : aucune unite active au moment du script -> on retente toutes les secondes (10 fois max)
	if etat == "attente" then
		if nbTry < 10 then
			if DCE_ALTI.LOG then dlog("REPORT", tostring(grpName) .. "|essai=" .. tostring(nbTry + 1) .. "|aucune unite active en vol, nouvel essai dans 1 s") end
			timer.scheduleFunction(function()
				Custom_Altitude(grpName, wptAlti, wptTag, nbTry + 1)
				return nil
			end, nil, timer.getTime() + 1)
			return
		end
		dlog("NEW_SKIP", tostring(grpName) .. "|aucune unite active en vol apres " .. tostring(nbTry) .. " essais : route conservee")
	end
	if DCE_ALTI.LOG then
		dlog("PERF", string.format("%s|tag=%s|mode=%s|ms=%.0f", tostring(grpName), tostring(wptTag), tostring(DCE_ALTI.MODE),
			(os.clock() - t0) * 1000))
	end
	DCE_ALTI_TlmStart(grpName)
end
