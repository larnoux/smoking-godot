class_name SgMapWorkerNavCheck
extends "res://tools/maps/navgraph_engine_check.gd"
## The navigation-graph engine check as main loop, as in map_bake_loop.gd. Inputs come from the environment:
##     SMOKING_NAV_MAP=<id> SMOKING_NAV_GRAPH=res://<raw graph> SMOKING_NAV_ENGINE_OUT=res://<engine .json> [SMOKING_NAV_DOORS=0]
##     <exe> --headless --
