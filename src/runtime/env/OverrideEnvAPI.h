#pragma once

#include "runtime/bridge/OverrideLuaAPI.h"

void OverrideRegisterEnvAPI(lua_State *L, const OverrideLuaAPI *api);
void OverrideAttachThreadEnv(lua_State *L);
void OverridePumpEnvFrame(lua_State *L);
void OverridePushGenv(lua_State *L);
void OverrideResetEnvAPI(void);
