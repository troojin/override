#pragma once

#import <Foundation/Foundation.h>
#include <stddef.h>
#include <stdint.h>
#include <string>

#include "config/Offsets.h"
#include "runtime/bridge/OverrideLuaAPI.h"

static constexpr uint64_t OVERRIDE_EXECUTOR_CAP_BIT = 1ULL << 63;
static constexpr uint64_t OVERRIDE_FULL_CAPS = 0xFFFFFFFFFFFFFFFFULL;
static constexpr uint8_t OVERRIDE_LUA_OK = 0;
static constexpr uint8_t OVERRIDE_LUA_YIELD = 1;
static constexpr uint8_t OVERRIDE_LUA_BREAK = 6;

struct OverrideTValue {
    uint64_t value;
    uint32_t extra;
    int32_t tt;
};

struct OverrideLuaCallS {
    void *func;
    int nresults;
};

extern OverrideLuaAPI gEnvLua;
extern bool gEnvRegistered;
extern int gGenvRef;
extern int gRenvRef;

bool envHasApi(void);
uintptr_t envAtRva(uintptr_t rva);

int envSafePCall(lua_State *L, int nargs, int nresults, int errfunc);
int envRaiseError(lua_State *L, const char *msg);
int envYieldableCall(lua_State *L, int nargs, int nresults);

void envRegisterFunction(lua_State *L, int tableIdx, const char *name, lua_CFunction fn, lua_Continuation cont = nullptr, int nup = 0);
void envRegisterAliases(lua_State *L, const char *const *paths, size_t count, lua_CFunction fn, lua_Continuation cont = nullptr);
void envEnsureSubtable(lua_State *L, int rootIdx, const char *name);
void envPushValueOrNil(lua_State *L, const OverrideTValue *tv);

bool envIsExecutorThread(lua_State *L);
void envMarkExecutorThread(lua_State *L);
void envMarkExecutorClosure(const void *cl);
bool envIsExecutorClosurePtr(const void *cl);
bool envIsNewCClosurePtr(const void *cl);
void envMarkNewCClosurePtr(const void *cl, int targetRef);
int envGetNewCClosureTargetRef(const void *cl);
void envCopyProtoCapsRecursive(void *proto, const uint64_t *capsPtr);

std::string envHashSHA384Hex(const uint8_t *bytes, size_t len);
NSString *envPersistentHWID(void);
NSString *envAssetRootDirectory(void);

void envRegisterCryptAndCodecLibs(lua_State *L, int envIdx);
void envRegisterFilesystemAndNetworkLibs(lua_State *L, int envIdx);
void envRegisterRobloxAndDrawingLibs(lua_State *L, int envIdx);

void envInstallEngineHooks(void);
void envEnsureLazyLuaHooks(lua_State *L);
void envPumpNetworkingAndDrawingFrame(lua_State *L);
void envResetLibState(void);
void envResetRobloxAndDrawingState(void);
